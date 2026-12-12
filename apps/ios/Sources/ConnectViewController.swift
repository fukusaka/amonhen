import AmonhenKit
import UIKit

/// SSH 先の場所を入れて開く画面。知らない SSH 先なら指紋を見せ、確かめたら覚える。
final class ConnectViewController: UIViewController {
    private let location = UITextField()
    private let open = UIButton(configuration: .filled())
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    /// つないでいる間の Cancel（macOS のつなぐ途中のタブと同じ）。つなぐ処理は止められないので、答えを捨てる。
    private let cancel = UIButton(configuration: .gray())
    /// 何回目のつなぎか。Cancel したら進め、前のつなぎの答えを捨てる。
    private var attempt = 0
    /// 開いたらすぐつなぐ場所（この窓が前に開いていたもの、新しい窓で開くよう頼まれたもの）。
    private let initial: String?

    init(initial: String? = nil) {
        self.initial = initial
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Amon Hen"
        view.backgroundColor = .systemBackground
        location.placeholder = "ssh://user@host/path/to/repo"
        location.borderStyle = .roundedRect
        location.autocapitalizationType = .none
        location.autocorrectionType = .no
        location.keyboardType = .URL
        location.text = ProcessInfo.processInfo.environment["AMONHEN_LOCATION"]
            ?? UserDefaults.standard.string(forKey: "location")
        open.setTitle("Open", for: .normal)
        open.addAction(UIAction { [weak self] _ in self?.connect() }, for: .touchUpInside)
        cancel.setTitle("Cancel", for: .normal)
        cancel.isHidden = true
        cancel.addAction(UIAction { [weak self] _ in self?.cancelConnecting() }, for: .touchUpInside)
        status.numberOfLines = 0
        status.font = .preferredFont(forTextStyle: .footnote)
        status.textColor = .secondaryLabel
        let stack = UIStackView(arrangedSubviews: [location, open, cancel, spinner, status])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: view.readableContentGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.readableContentGuide.trailingAnchor),
        ])
        if let open = initial {
            // 前に開いたまま終えたリポジトリ（窓ごと）か、新しい窓で開くもの。つなげなければこの画面に残る（Open で
            // やり直せる）。
            location.text = open
            connect()
        } else if ProcessInfo.processInfo.environment["AMONHEN_LOCATION"] != nil {
            connect()
        }
    }

    private func connect() {
        guard let text = location.text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
        UserDefaults.standard.set(text, forKey: "location")
        setBusy(true, "Connecting to \(URL(string: text)?.host ?? text)…")
        let started = Date()
        attempt += 1
        let attempt = attempt
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Session.shared.open(text) }
            DispatchQueue.main.async { [self] in
                // Cancel した後に届いた答え（つながっていても使わない。リポジトリは捨てると閉じる）。
                guard attempt == self.attempt else { return }
                setBusy(false, "")
                switch result {
                case let .success(repository):
                    let connected = Date().timeIntervalSince(started)
                    // リポジトリの窓に替える。閉じたらこの画面に戻る。
                    guard let window = view.window else { return }
                    let connect = window.rootViewController
                    let scene = window.windowScene?.delegate as? SceneDelegate
                    scene?.openLocation = text
                    window.rootViewController = RepositoryViewController(
                        repository: repository, location: text, connected: connected,
                        close: { [weak window] in
                            UserDefaults.standard.removeObject(forKey: "openLocation")
                            scene?.openLocation = nil
                            window?.rootViewController = connect
                        })
                case let .failure(error):
                    failed(error, location: text)
                }
            }
        }
    }

    private func cancelConnecting() {
        attempt += 1
        setBusy(false, "Canceled.")
        open.setTitle("Try Again", for: .normal)
    }

    private func failed(_ error: Error, location text: String) {
        let message = (error as? AmonhenError)?.description ?? "\(error)"
        print("open failed: \(message)")
        guard message.contains("SHA256:") else {
            status.text = message
            // 同じ場所でやり直す（macOS のつなぐ途中のタブの Try Again）。場所を直してから押してもよい。
            open.setTitle("Try Again", for: .normal)
            return
        }
        // 知らない SSH 先。指紋を見せ、確かめたら覚えてつなぎ直す。
        let alert = UIAlertController(title: "Unknown SSH Host", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Trust", style: .default) { [self] _ in
            do {
                _ = try Session.shared.ssh().trustHost(location: text)
                connect()
            } catch {
                status.text = "\(error)"
            }
        })
        if ProcessInfo.processInfo.environment["AMONHEN_TRUST"] == "1" {
            // 試しの自動化: 聞かずに覚える。
            _ = try? Session.shared.ssh().trustHost(location: text)
            connect()
            return
        }
        present(alert, animated: true)
    }

    private func setBusy(_ busy: Bool, _ text: String) {
        open.isEnabled = !busy
        open.isHidden = busy
        cancel.isHidden = !busy
        if busy { open.setTitle("Open", for: .normal) }
        busy ? spinner.startAnimating() : spinner.stopAnimating()
        status.text = text
    }
}

/// アプリに 1 つの SSH と、そのファイルの置き場所。
final class Session: @unchecked Sendable {
    static let shared = Session()
    private var native: NativeSSH?
    private let lock = NSLock()

    private var support: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 鍵は Application Support の `id_ed25519` があればそれ、なければ ssh-agent（シミュレータで試す用）。
    func ssh() throws -> NativeSSH {
        lock.lock()
        defer { lock.unlock() }
        if let native { return native }
        let key = try? String(contentsOf: support.appendingPathComponent("id_ed25519"), encoding: .utf8)
        let user = ProcessInfo.processInfo.environment["AMONHEN_USER"] ?? "git"
        let made = try NativeSSH(key: key, knownHosts: support.appendingPathComponent("known_hosts"), user: user)
        native = made
        return made
    }

    func open(_ location: String) throws -> Repository {
        let engines = Bundle.main.bundleURL.appendingPathComponent("Engines").path
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("history")
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let attempt = { (options: String?) in
            try Repository(location: location, ssh: self.ssh(), daemons: engines, cacheDirectory: cache, hostOptions: options)
        }
        // SSH 先にエンジンを送る前は聞く（macOS の EngineConsent と同じ）。「いつも送る」は SSH 先ごとに覚える。
        do {
            return try attempt(Self.hostOptions(for: location))
        } catch {
            guard let consent = EngineConsent.find(in: "\(error)") else { throw error }
            // 同じ SSH 先を続けて開いても、聞くのは 1 回。
            asking.lock()
            defer { asking.unlock() }
            do {
                return try attempt(Self.hostOptions(for: location))
            } catch {
                guard let consent = EngineConsent.find(in: "\(error)") ?? Optional(consent) else { throw error }
                switch EngineConsent.ask(consent) {
                case .dontSend:
                    throw AmonhenError(description: "Amon Hen didn’t send its engine to \(consent.host), so the repository can’t be opened. Open it again to be asked again, or install amonhen on the host’s PATH.")
                case .always:
                    UserDefaults.standard.set(true, forKey: Self.pushKey(consent.host))
                    return try attempt(Self.hostOptions(for: location))
                case .once:
                    return try attempt(#"{"sendEngine":"\#(consent.hash)"}"#)
                }
            }
        }
    }

    private let asking = NSLock()

    /// SSH 先ごとの「聞かずに送る」の鍵（`user@host:port`）。
    static func pushKey(_ host: String) -> String { "sendEngineWithoutAsking." + host }

    /// `location` の SSH 先の選択（JSON）。聞かずに送ると答えた SSH 先なら `push`、ほかは聞く（nil）。
    static func hostOptions(for location: String) -> String? {
        guard let url = URL(string: location), let host = url.host else { return nil }
        let user = url.user ?? ProcessInfo.processInfo.environment["AMONHEN_USER"] ?? "git"
        let authority = "\(user)@\(host)" + (url.port.map { ":\($0)" } ?? "")
        // 試験用: 聞かずに送る（AMONHEN_PUSH）・SSH 先のこのエンジンを使う（AMONHEN_ENGINE。偽の gh を渡す包みなど）。
        let environment = ProcessInfo.processInfo.environment
        if let engine = environment["AMONHEN_ENGINE"], !engine.isEmpty,
           let data = try? JSONSerialization.data(withJSONObject: ["engine": engine, "push": true]) {
            return String(decoding: data, as: UTF8.self)
        }
        if environment["AMONHEN_PUSH"] == "1" { return #"{"push":true}"# }
        return UserDefaults.standard.bool(forKey: pushKey(authority)) ? #"{"push":true}"# : nil
    }
}

/// SSH 先にエンジンを送る前の、利用者の承認（コアの `EngineConsent`）。コアは送ってよいかを決めていない SSH 先には
/// 送らず、エラーの文の終わりに `[amonhen:send-engine {JSON}]` を載せて返す。
struct EngineConsent: Decodable {
    let host: String
    let platform: String
    let size: UInt64
    let hash: String
    /// 前に送ったエンジンを新しい版に入れ替える。
    let update: Bool

    static func find(in message: String) -> EngineConsent? {
        guard let start = message.range(of: "[amonhen:send-engine ")?.upperBound,
              let end = message[start...].firstIndex(of: "}") else { return nil }
        return try? JSONDecoder().decode(EngineConsent.self, from: Data(message[start...end].utf8))
    }

    enum Answer { case once, always, dontSend }

    /// 利用者に聞く（いちばん上の画面に出す）。裏のスレッドから呼び、答えるまで待つ。
    static func ask(_ consent: EngineConsent) -> Answer {
        let done = DispatchSemaphore(value: 0)
        var answer = Answer.dontSend
        DispatchQueue.main.async {
            let size = String(format: "%.1f", Double(consent.size) / 1e6)
            let alert = UIAlertController(
                title: consent.update ? "Send a new version of the engine to \(consent.host)?" : "Send the engine to \(consent.host)?",
                message: "To open repositories on this host, Amon Hen puts its engine (amonhen, \(size) MB, \(consent.platform)) on the host and runs it there.",
                preferredStyle: .alert)
            let finish = { (chosen: Answer) in answer = chosen; done.signal() }
            alert.addAction(UIAlertAction(title: "Send", style: .default) { _ in finish(.once) })
            alert.addAction(UIAlertAction(title: "Always Send to This Host", style: .default) { _ in finish(.always) })
            alert.addAction(UIAlertAction(title: "Don’t Send", style: .cancel) { _ in finish(.dontSend) })
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            var top = scene?.keyWindow?.rootViewController
            while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
            guard let top else { return finish(.dontSend) }
            top.present(alert, animated: true)
        }
        done.wait()
        return answer
    }
}
