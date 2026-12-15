import AmonhenKit
import UIKit

/// SVG の絵（macOS の NSImage(data:) が SVG を読むのと同じ）。UIKit は SVG を読めないので、システムの CoreSVG を
/// 名前で引いて描く（WebKit は使わない）。読めなければ nil。
enum SVGPicture {
    /// ファイルの拡張子が SVG か。
    static func isSVG(_ path: String) -> Bool { (path as NSString).pathExtension.lowercased() == "svg" }

    private typealias Create = @convention(c) (CFData, CFDictionary?) -> OpaquePointer?
    private typealias CanvasSize = @convention(c) (OpaquePointer) -> CGSize
    private typealias Draw = @convention(c) (CGContext, OpaquePointer) -> Void
    private typealias Release = @convention(c) (OpaquePointer) -> Void

    private struct Functions {
        let create: Create
        let size: CanvasSize
        let draw: Draw
        let release: Release
    }

    nonisolated(unsafe) private static let functions: Functions? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/CoreSVG.framework/CoreSVG", RTLD_NOW),
              let create = dlsym(handle, "CGSVGDocumentCreateFromData"),
              let size = dlsym(handle, "CGSVGDocumentGetCanvasSize"),
              let draw = dlsym(handle, "CGContextDrawSVGDocument"),
              let release = dlsym(handle, "CGSVGDocumentRelease") else { return nil }
        return Functions(
            create: unsafeBitCast(create, to: Create.self), size: unsafeBitCast(size, to: CanvasSize.self),
            draw: unsafeBitCast(draw, to: Draw.self), release: unsafeBitCast(release, to: Release.self))
    }()

    /// `data` の SVG を、絵の大きさ（pt）の `scale` 倍のピクセルで描いた画像（画素を比べられるようにビットマップに
    /// する）。大きさのない絵は 300 × 150（ブラウザの既定）。
    /// `size` を渡せば、その大きさ（pt）に伸ばして描く（数式）。
    static func image(_ data: Data, scale: CGFloat = 2, size target: CGSize? = nil) -> UIImage? {
        guard let functions, let document = functions.create(data as CFData, nil) else { return nil }
        defer { functions.release(document) }
        var canvas = functions.size(document)
        if !(canvas.width > 0 && canvas.height > 0) || !canvas.width.isFinite || !canvas.height.isFinite {
            canvas = CGSize(width: 300, height: 150)
        }
        let size = target.flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } ?? canvas
        // 大きすぎる絵はピクセルを抑える（1 辺 4096 px まで）。
        // 小さな絵（アイコンなど）は拡大して見るので、長い辺が 1024 ピクセルになるまで細かく描く。
        let scale = target == nil ? max(scale, min(1024 / max(size.width, size.height), 32)) : scale
        let pixels = max(size.width, size.height) * scale
        let format = UIGraphicsImageRendererFormat()
        format.scale = pixels > 4096 ? scale * 4096 / pixels : scale
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            // CoreSVG は CG の向き（下が原点）で描くので、上下を返す。
            let cg = context.cgContext
            cg.translateBy(x: 0, y: size.height)
            cg.scaleBy(x: size.width / canvas.width, y: -size.height / canvas.height)
            functions.draw(cg, document)
        }
    }
}

/// SVG のモバイル向けの確認（macOS の Mobile）: 元の絵と、選んだ描画部品（Android・iOS・Flutter・React Native）
/// での見え方を並べ、部品ごとに崩れる機能を下に並べる。選んだ部品は覚える。
final class MobileCheckView: UIView {
    private static let rendererKey = "AMHMobileRenderer"
    private let data: Data
    private let original: UIImage?
    private let renderers = UISegmentedControl(items: ["Android", "iOS", "Flutter", "React Native"])
    private let left = UIImageView(), right = UIImageView()
    private let leftTitle = UILabel(), rightTitle = UILabel()
    private let caption = UILabel()
    private let notes = UITextView()
    private var request = 0

    /// `top` は上に重なるもの（表の見出し）の高さ。
    init(svg: Data, top: CGFloat = 0) {
        data = svg
        original = SVGPicture.image(svg)
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        let saved = UserDefaults.standard.string(forKey: Self.rendererKey)
        renderers.selectedSegmentIndex = Int((MobileRenderer.allCases.first { $0.key == saved } ?? .android).rawValue)
        renderers.addAction(UIAction { [weak self] _ in self?.rendererChanged() }, for: .valueChanged)
        for (view, label) in [(left, leftTitle), (right, rightTitle)] {
            view.contentMode = .scaleAspectFit
            view.backgroundColor = .secondarySystemBackground
            view.layer.cornerRadius = 8
            view.clipsToBounds = true
            label.font = .preferredFont(forTextStyle: .caption1)
            label.textColor = .secondaryLabel
            label.textAlignment = .center
            // 見出しは字の高さのまま、残りを絵に。
            label.setContentHuggingPriority(.required, for: .vertical)
            label.setContentCompressionResistancePriority(.required, for: .vertical)
            view.setContentHuggingPriority(.defaultLow, for: .vertical)
            view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        }
        leftTitle.text = L("Original")
        left.image = original
        caption.font = .preferredFont(forTextStyle: .footnote)
        caption.textColor = .secondaryLabel
        caption.numberOfLines = 0
        notes.isEditable = false
        notes.backgroundColor = .clear
        notes.textContainerInset = .zero
        let pictures = UIStackView(arrangedSubviews: [column(left, leftTitle), column(right, rightTitle)])
        pictures.distribution = .fillEqually
        pictures.spacing = 12
        let stack = UIStackView(arrangedSubviews: [renderers, pictures, caption, notes])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        let guide = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8 + top),
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12),
            pictures.heightAnchor.constraint(equalTo: guide.heightAnchor, multiplier: 0.4),
        ])
        rendererChanged()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func column(_ view: UIView, _ label: UILabel) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: [label, view])
        stack.axis = .vertical
        stack.spacing = 4
        return stack
    }

    private func rendererChanged() {
        let renderer = MobileRenderer(rawValue: UInt8(clamping: renderers.selectedSegmentIndex)) ?? .android
        UserDefaults.standard.set(renderer.key, forKey: Self.rendererKey)
        request += 1
        let request = request, data = data
        DispatchQueue.global(qos: .userInitiated).async {
            let (issues, preview) = (SVGIssue.lint(data), renderer.preview(data))
            let picture = preview.svg.flatMap { SVGPicture.image($0) }
            DispatchQueue.main.async { [self] in
                guard request == self.request else { return }
                rightTitle.text = preview.title
                right.image = picture
                let bytes = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
                let size = original.map { "\(Int($0.size.width.rounded())) × \(Int($0.size.height.rounded())) pt · \(bytes)" } ?? bytes
                caption.text = size + "    " + preview.caption
                notes.attributedText = Self.notes(issues, preview: preview)
            }
        }
    }

    /// 部品ごとの、崩れる機能の一覧（macOS の `mobileNotes` と同じ）。上に、見ている部品が読めなかった理由と警告。
    static func notes(_ issues: [SVGIssue], preview: MobilePreview) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: UIFont.preferredFont(forTextStyle: .subheadline), .foregroundColor: UIColor.label]
        let head: [NSAttributedString.Key: Any] = [
            .font: UIFont.preferredFont(forTextStyle: .subheadline).withTraits(.traitBold), .foregroundColor: UIColor.label,
        ]
        let mono: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedSystemFont(ofSize: 13, weight: .regular), .foregroundColor: UIColor.secondaryLabel,
        ]
        if let error = preview.error {
            out.append(NSAttributedString(string: error + "\n", attributes: [.font: head[.font]!, .foregroundColor: UIColor.systemRed]))
        }
        if !preview.messages.isEmpty {
            out.append(NSAttributedString(string: L("What %@ reports", preview.title) + "\n", attributes: head))
            for message in preview.messages { out.append(NSAttributedString(string: "    " + message + "\n", attributes: mono)) }
        }
        if out.length > 0 { out.append(NSAttributedString(string: "\n", attributes: body)) }
        guard !issues.isEmpty else {
            out.append(NSAttributedString(
                string: L("Nothing known to break on Android VectorDrawable, iOS (CoreSVG), flutter_svg or react-native-svg."),
                attributes: body))
            return out
        }
        for renderer in MobileRenderer.allCases {
            let own = issues.filter { $0.targets.contains(renderer.key) }
            out.append(NSAttributedString(string: "\(renderer.name)\n", attributes: head))
            if own.isEmpty { out.append(NSAttributedString(string: "    Nothing known to break\n", attributes: body)) }
            for issue in own {
                out.append(NSAttributedString(string: "    " + issue.feature + (issue.count > 1 ? " ×\(issue.count)" : ""), attributes: mono))
                out.append(NSAttributedString(string: "  " + issue.message + "\n", attributes: body))
            }
        }
        return out
    }
}

private extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: pointSize) } ?? self
    }
}
