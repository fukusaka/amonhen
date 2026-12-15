import CryptoKit
import UIKit

/// コミットの作者のアバター（macOS の Avatars と同じ）。SSH 先の gh で GitHub のアバターの URL が分かればそれを、
/// なければ Gravatar（メールアドレスの SHA-256 で引く。送るのはハッシュだけ）。読み終えたら `onLoad` を呼ぶ
/// （描き直すため）。読んだ画像はアプリが動いている間だけ覚える。
@MainActor
final class Avatars {
    static let shared = Avatars()

    /// 画像を読み終えたとき（どのメールアドレスか）。
    var onLoad: [(String) -> Void] = []

    private var images: [String: UIImage] = [:]
    /// GitHub のコミットの作者のアバター（メールアドレス → URL）。Gravatar より優先する。
    private var gitHub: [String: URL] = [:]
    private var loading: Set<String> = []
    /// 取れなかったもの（ネットワークがないなど）。何度も取りに行かない。
    private var failed: Set<String> = []

    /// GitHub で分かったアバターを使う。Gravatar で読んでいたものは読み直す。
    func useGitHub(_ urls: [String: URL]) {
        var changed: [String] = []
        for (key, url) in urls where gitHub[key] != url {
            gitHub[key] = url
            images[key] = nil
            failed.remove(key)
            changed.append(key)
        }
        for key in changed { for f in onLoad { f(key) } }
    }

    /// GitHub のアバターを使うのをやめる（Settings で切ったとき）。Gravatar で読み直す。
    func dropGitHub() {
        let keys = Array(gitHub.keys)
        gitHub = [:]
        for key in keys {
            images[key] = nil
            failed.remove(key)
        }
        for key in keys { for f in onLoad { f(key) } }
    }

    /// 覚えていれば画像を返す。まだなら取りに行き、nil を返す。
    func image(for email: String) -> UIImage? {
        let key = email.trimmingCharacters(in: .whitespaces).lowercased()
        if let image = images[key] { return image }
        guard HistoryDisplay.showAvatars, !key.isEmpty, !loading.contains(key), !failed.contains(key) else { return nil }
        let hash = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        // 高解像度の画面のため大きめに取る。
        guard let url = gitHub[key] ?? URL(string: "https://www.gravatar.com/avatar/\(hash)?s=96&d=identicon") else { return nil }
        loading.insert(key)
        Task {
            let data = try? await URLSession.shared.data(from: url).0
            loading.remove(key)
            guard let data, let image = UIImage(data: data) else {
                failed.insert(key)
                return
            }
            images[key] = image
            for f in onLoad { f(key) }
        }
        return nil
    }

    /// 丸く切り抜いた `size` の大きさの画像。まだ読んでいなければ、名前の頭文字の丸。
    func circle(for email: String, name: String, size: CGFloat) -> UIImage {
        let source = image(for: email)
        let rect = CGRect(x: 0, y: 0, width: size, height: size)
        return UIGraphicsImageRenderer(size: rect.size).image { _ in
            let path = UIBezierPath(ovalIn: rect)
            path.addClip()
            if let source {
                source.draw(in: rect)
            } else {
                UIColor.systemGray.withAlphaComponent(0.35).setFill()
                path.fill()
                let initial = String(name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased()
                let text = NSAttributedString(string: initial, attributes: [
                    .font: UIFont.systemFont(ofSize: size * 0.5, weight: .semibold), .foregroundColor: UIColor.white,
                ])
                let bounds = text.size()
                text.draw(at: CGPoint(x: rect.midX - bounds.width / 2, y: rect.midY - bounds.height / 2))
            }
        }.withRenderingMode(.alwaysOriginal)
    }
}
