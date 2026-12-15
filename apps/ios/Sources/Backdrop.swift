import CryptoKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

extension Notification.Name {
    /// 窓の背景（背景画像・ツールバーの色）の設定が変わった。
    static let backdropChanged = Notification.Name("backdropChanged")
}

/// 窓の背景の設定。アプリの設定（Settings > Theme）と、リポジトリごとの上書き（ブックマーク）で同じ形（macOS の
/// `BackdropSettings` のうち iOS にあるもの。iOS では窓の後ろを透かせないので、透過とぼかしはない）。
struct BackdropSettings: Codable, Hashable {
    /// 背景画像の名前（アプリの中に写したもの。アプリの設定とリポジトリごとで置き場所が違う。`Backdrop.imageURL`）。
    var image: String?
    var imagePlacement = Backdrop.Placement.fill
    /// 背景画像の透過率（0.5〜0.95。macOS と同じ）。
    var imageTransparency = 0.85
    /// ツールバーに敷く色（`#rrggbb`。nil なら敷かない）。
    var toolbarColor: String?
    var toolbarOpacity = 0.35

    init() {}

    /// 後から足した項目がない記録も読めるように、なければ既定の値。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BackdropSettings()
        image = try c.decodeIfPresent(String.self, forKey: .image)
        imagePlacement = (try? c.decodeIfPresent(Backdrop.Placement.self, forKey: .imagePlacement)) ?? d.imagePlacement
        imageTransparency = try c.decodeIfPresent(Double.self, forKey: .imageTransparency) ?? d.imageTransparency
        toolbarColor = try c.decodeIfPresent(String.self, forKey: .toolbarColor)
        toolbarOpacity = try c.decodeIfPresent(Double.self, forKey: .toolbarOpacity) ?? d.toolbarOpacity
    }
}

/// 窓の背景（macOS の Settings > Theme の背景画像とツールバーの色、リポジトリの一覧の Window Background…）。
enum Backdrop {
    /// 背景画像の置き方（macOS と同じ）。
    enum Placement: String, CaseIterable, Codable {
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

    /// アプリの設定（Settings > Theme）。
    static var app: BackdropSettings {
        var s = BackdropSettings()
        s.image = defaults.string(forKey: "backdropImage").flatMap { $0.isEmpty ? nil : $0 }
        s.imagePlacement = defaults.string(forKey: "backdropImagePlacement").flatMap(Placement.init(rawValue:)) ?? .fill
        if defaults.object(forKey: "backdropImageTransparency") != nil { s.imageTransparency = defaults.double(forKey: "backdropImageTransparency") }
        s.toolbarColor = defaults.string(forKey: "backdropToolbarColor").flatMap { $0.isEmpty ? nil : $0 }
        if defaults.object(forKey: "backdropToolbarOpacity") != nil { s.toolbarOpacity = defaults.double(forKey: "backdropToolbarOpacity") }
        return s
    }

    /// `location` の窓で使う設定（リポジトリの上書きがあればそれ）と、その背景画像。
    static func resolved(for location: String) -> (settings: BackdropSettings, image: URL?) {
        if let own = Bookmarks.shared.bookmark(location)?.backdrop {
            return (own, imageURL(own, location: location))
        }
        let app = app
        return (app, imageURL(app, location: nil))
    }

    /// 設定の背景画像の場所（`location` が nil ならアプリの設定のもの）。なければ nil。
    static func imageURL(_ settings: BackdropSettings, location: String?) -> URL? {
        guard let name = settings.image, !name.isEmpty else { return nil }
        let url = directory(for: location).appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// 背景画像（アプリの設定のもの）。
    static var image: URL? { imageURL(app, location: nil) }

    static var placement: Placement {
        get { app.imagePlacement }
        set { defaults.set(newValue.rawValue, forKey: "backdropImagePlacement"); changed() }
    }

    /// 背景画像の透過率（0.5〜0.95。macOS と同じ）。
    static var imageTransparency: Double {
        get { app.imageTransparency }
        set { defaults.set(min(0.95, max(0.5, newValue)), forKey: "backdropImageTransparency"); changed() }
    }

    /// ツールバーに敷く色（`#rrggbb`。nil なら敷かない）。
    static var toolbarColor: String? {
        get { app.toolbarColor }
        set { defaults.set(newValue, forKey: "backdropToolbarColor"); changed() }
    }

    static var toolbarOpacity: Double {
        get { app.toolbarOpacity }
        set { defaults.set(min(1, max(0.05, newValue)), forKey: "backdropToolbarOpacity"); changed() }
    }

    /// 背景画像の置き場所。アプリの設定は `backdrop`、リポジトリごとは `backdrop-repositories/<場所のハッシュ>`。
    private static func directory(for location: String?) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        guard let location else { return support.appendingPathComponent("backdrop") }
        let hash = SHA256.hash(data: Data(location.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return support.appendingPathComponent("backdrop-repositories").appendingPathComponent(hash)
    }

    /// 選んだ画像をアプリの中に写し、その名前を返す（ファイル App の場所はアプリを閉じると読めなくなる）。前の画像は消す。
    /// `source` が nil なら消すだけ。
    @discardableResult
    static func copyImage(from source: URL?, for location: String?) throws -> String? {
        let fm = FileManager.default
        let directory = directory(for: location)
        try? fm.removeItem(at: directory)
        guard let source else { return nil }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = source.lastPathComponent
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        try fm.copyItem(at: source, to: directory.appendingPathComponent(name))
        guard UIImage(contentsOfFile: directory.appendingPathComponent(name).path) != nil else {
            try? fm.removeItem(at: directory)
            throw CocoaError(.fileReadCorruptFile)
        }
        return name
    }

    /// アプリの設定の背景画像を選ぶ（nil なら外す）。
    static func setImage(from source: URL?) throws {
        let name = try copyImage(from: source, for: nil)
        defaults.set(name, forKey: "backdropImage")
        changed()
    }

    /// `location` の窓の背景を上書きする（nil ならアプリの設定に従う）。上書きをやめたら、写した画像も消す。
    static func setRepository(_ location: String, _ settings: BackdropSettings?) {
        if settings == nil { try? FileManager.default.removeItem(at: directory(for: location)) }
        Bookmarks.shared.update(location) { $0.backdrop = settings }
        changed()
    }

    /// 上書きを始めるときの設定（アプリの設定を写す。背景画像もリポジトリの置き場所に写す）。
    static func startRepository(_ location: String) -> BackdropSettings {
        var settings = app
        settings.image = try? copyImage(from: image, for: location)
        return settings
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
    private var placement = Backdrop.Placement.fill

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        addSubview(imageView)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(_ settings: BackdropSettings, image url: URL?) {
        if url != loaded {
            loaded = url
            imageView.image = url.flatMap { UIImage(contentsOfFile: $0.path) }
        }
        isHidden = imageView.image == nil
        alpha = 1 - settings.imageTransparency
        placement = settings.imagePlacement
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let image = imageView.image else { return }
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
    func applyBackdropToolbar(_ settings: BackdropSettings) {
        let appearance = UINavigationBarAppearance()
        if let hex = settings.toolbarColor, let color = Backdrop.color(hex: hex) {
            appearance.configureWithTransparentBackground()
            appearance.backgroundColor = color.withAlphaComponent(settings.toolbarOpacity)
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

/// このリポジトリの窓の背景（リポジトリの一覧の長押し「Window Background…」。macOS と同じ）。アプリの設定を使うか、
/// 上書きするか。上書きの欄は Settings > Theme の背景と同じ。
struct RepositoryBackdropView: View {
    let location: String
    let title: String
    let onClose: () -> Void
    @State private var override: Bool
    @State private var settings: BackdropSettings
    @State private var choosing = false
    @State private var failure: String?

    init(location: String, title: String, onClose: @escaping () -> Void) {
        self.location = location
        self.title = title
        self.onClose = onClose
        let own = Bookmarks.shared.bookmark(location)?.backdrop
        _override = State(initialValue: own != nil)
        _settings = State(initialValue: own ?? Backdrop.app)
    }

    var body: some View {
        Form {
            Section {
                Toggle(L("Use a different background for %@", title), isOn: Binding(get: { override }, set: { on in
                    override = on
                    if on { settings = Backdrop.startRepository(location) }
                    Backdrop.setRepository(location, on ? settings : nil)
                }))
            } footer: {
                Text(L("Otherwise this window follows Settings > Theme."))
            }
            if override {
                Section {
                    LabeledContent(L("Background Image")) {
                        HStack {
                            Text(settings.image ?? L("None")).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Button(L("Choose…")) { choosing = true }
                            if settings.image != nil {
                                Button {
                                    settings.image = try? Backdrop.copyImage(from: nil, for: location)
                                } label: { Image(systemName: "xmark.circle.fill") }
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(L("Remove"))
                            }
                        }
                        .buttonStyle(.borderless)
                    }
                    Picker("Image Placement", selection: $settings.imagePlacement) {
                        ForEach(Backdrop.Placement.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    .disabled(settings.image == nil)
                    Percent("Image Transparency", value: $settings.imageTransparency, in: 0.5...0.95)
                        .disabled(settings.image == nil)
                }
                Section {
                    LabeledContent("Toolbar Color") {
                        HStack(spacing: 12) {
                            if settings.toolbarColor != nil {
                                Button {
                                    settings.toolbarColor = nil
                                } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.borderless)
                                .foregroundStyle(.secondary)
                                .accessibilityLabel(L("Remove"))
                            }
                            ColorPicker("", selection: Binding(
                                get: { Color(uiColor: settings.toolbarColor.flatMap(Backdrop.color(hex:)) ?? .clear) },
                                set: { settings.toolbarColor = Backdrop.hex(UIColor($0)) }), supportsOpacity: false)
                                .labelsHidden()
                        }
                    }
                    Percent("Toolbar Opacity", value: $settings.toolbarOpacity, in: 0.05...1)
                        .disabled(settings.toolbarColor == nil)
                }
            }
        }
        .navigationTitle(L("Window Background"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button(L("Done")) { onClose() } }
        }
        .onChange(of: settings) { if override { Backdrop.setRepository(location, settings) } }
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            do {
                settings.image = try Backdrop.copyImage(from: url, for: location)
            } catch {
                failure = error.localizedDescription
            }
        }
        .alert("Couldn’t use the image", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: {
            Text(failure ?? "")
        }
    }
}

/// 割合の滑り棒（右に % を出す。macOS と同じ）。
private struct Percent: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>

    init(_ title: String, value: Binding<Double>, in range: ClosedRange<Double>) {
        self.title = title
        _value = value
        self.range = range
    }

    var body: some View {
        LabeledContent(title) {
            HStack {
                Slider(value: $value, in: range, step: 0.05).frame(maxWidth: 240)
                Text("\(Int((value * 100).rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing)
            }
        }
    }
}
