import UIKit

extension Notification.Name {
    /// 窓の背景（背景画像・ツールバーの色）の設定が変わった。
    static let backdropChanged = Notification.Name("backdropChanged")
}

/// 窓の背景（macOS の Settings > Theme の背景画像とツールバーの色）。iOS では窓の後ろを透かせないので、透過とぼかしはない。
enum Backdrop {
    /// 背景画像の置き方（macOS と同じ）。
    enum Placement: String, CaseIterable {
        case fill, topLeft, topRight, bottomLeft, bottomRight

        var title: String {
            switch self {
            case .fill: L("Fill the Window")
            case .topLeft: L("Top Left")
            case .topRight: L("Top Right")
            case .bottomLeft: L("Bottom Left")
            case .bottomRight: L("Bottom Right")
            }
        }
    }

    private static var defaults: UserDefaults { .standard }

    /// 背景画像（アプリの中に写したもの）。
    static var image: URL? {
        guard let name = defaults.string(forKey: "backdropImage"), !name.isEmpty else { return nil }
        let url = directory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static var placement: Placement {
        get { defaults.string(forKey: "backdropImagePlacement").flatMap(Placement.init(rawValue:)) ?? .fill }
        set { defaults.set(newValue.rawValue, forKey: "backdropImagePlacement"); changed() }
    }

    /// 背景画像の透過率（0.5〜0.95。macOS と同じ）。
    static var imageTransparency: Double {
        get { defaults.object(forKey: "backdropImageTransparency") == nil ? 0.85 : defaults.double(forKey: "backdropImageTransparency") }
        set { defaults.set(min(0.95, max(0.5, newValue)), forKey: "backdropImageTransparency"); changed() }
    }

    /// ツールバーに敷く色（`#rrggbb`。nil なら敷かない）。
    static var toolbarColor: String? {
        get { defaults.string(forKey: "backdropToolbarColor").flatMap { $0.isEmpty ? nil : $0 } }
        set { defaults.set(newValue, forKey: "backdropToolbarColor"); changed() }
    }

    static var toolbarOpacity: Double {
        get { defaults.object(forKey: "backdropToolbarOpacity") == nil ? 0.35 : defaults.double(forKey: "backdropToolbarOpacity") }
        set { defaults.set(min(1, max(0.05, newValue)), forKey: "backdropToolbarOpacity"); changed() }
    }

    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("backdrop")
    }

    /// 選んだ画像をアプリの中に写して使う（ファイル App の場所はアプリを閉じると読めなくなる）。
    static func setImage(from source: URL?) throws {
        let fm = FileManager.default
        try? fm.removeItem(at: directory)
        guard let source else {
            defaults.removeObject(forKey: "backdropImage")
            return changed()
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = source.lastPathComponent
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try fm.copyItem(at: source, to: directory.appendingPathComponent(name))
        guard UIImage(contentsOfFile: directory.appendingPathComponent(name).path) != nil else {
            try? fm.removeItem(at: directory)
            throw CocoaError(.fileReadCorruptFile)
        }
        defaults.set(name, forKey: "backdropImage")
        changed()
    }

    private static func changed() {
        NotificationCenter.default.post(name: .backdropChanged, object: nil)
    }

    static func color(hex: String) -> UIColor? {
        var text = hex.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = UInt32(text, radix: 16) else { return nil }
        return UIColor(red: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                       blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }

    static func hex(_ color: UIColor) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.resolvedColor(with: .current).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ v: CGFloat) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(r), byte(g), byte(b))
    }
}

/// 窓の中身の上に薄く重ねる背景画像（macOS と同じく、触れたものは下に通す）。
final class BackdropOverlay: UIView {
    private let imageView = UIImageView()
    private var loaded: URL?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update() {
        let url = Backdrop.image
        if url != loaded {
            loaded = url
            imageView.image = url.flatMap { UIImage(contentsOfFile: $0.path) }
        }
        isHidden = imageView.image == nil
        alpha = 1 - Backdrop.imageTransparency
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image = imageView.image else { return }
        let placement = Backdrop.placement
        if placement == .fill {
            imageView.contentMode = .scaleAspectFill
            imageView.frame = bounds
            return
        }
        // 元の大きさで隅に置く（窓より大きければ収まるまで縮める）。
        imageView.contentMode = .scaleAspectFit
        let scale = min(1, bounds.width / max(1, image.size.width), bounds.height / max(1, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let x = placement == .topLeft || placement == .bottomLeft ? 0 : bounds.width - size.width
        let y = placement == .topLeft || placement == .topRight ? 0 : bounds.height - size.height
        imageView.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
    }
}

extension UINavigationController {
    /// ツールバー（ナビゲーションバー）に、設定の色を敷く（なければ標準）。
    func applyBackdropToolbar() {
        let appearance = UINavigationBarAppearance()
        if let hex = Backdrop.toolbarColor, let color = Backdrop.color(hex: hex) {
            appearance.configureWithTransparentBackground()
            appearance.backgroundColor = color.withAlphaComponent(Backdrop.toolbarOpacity)
            navigationBar.standardAppearance = appearance
            navigationBar.scrollEdgeAppearance = appearance
            navigationBar.compactAppearance = appearance
        } else {
            navigationBar.standardAppearance = UINavigationBarAppearance()
            navigationBar.scrollEdgeAppearance = nil
            navigationBar.compactAppearance = nil
        }
    }
}
