import AmonhenKit
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// 画像の変更の比較（macOS の差分の画像の比較と同じ）: 並べる（2-Up）・スワイプ・オニオンスキン・違うピクセル。
/// 透ける絵の後ろはチェッカーボードで、明暗は絵の色から決め（macOS と同じくコアが決める）、ボタンで替える。
/// 選んだ見方と明暗は覚える（macOS と同じ鍵）。
final class ImageCompareView: UIView {
    enum Mode: Int, CaseIterable { case twoUp, swipe, onion, difference }

    /// 比べられる画像の拡張子（SVG・PDF は除く。SVG は文字の差分で見せる）。
    static let imageExtensions: Set<String> = {
        var set: Set<String> = []
        for id in (CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [] {
            guard let type = UTType(id), !type.conforms(to: .pdf) else { continue }
            set.formUnion(type.tags[.filenameExtension] ?? [])
        }
        set.subtract(["pdf", "ai", "eps", "svg"])
        return set
    }()

    static func isImage(_ path: String) -> Bool { imageExtensions.contains((path as NSString).pathExtension.lowercased()) }

    private let canvas: ImageCompareCanvas
    private let modes = UISegmentedControl()
    private let slider = UISlider()
    private let checker = UIButton(type: .system)
    private let caption = UILabel()
    private let baseCaption: String

    /// `top` は上に重なるもの（表の見出しの、見る側の切り替え）の高さ。
    init(before: Data?, after: Data?, top: CGFloat = 0) {
        let old = before.flatMap(UIImage.init(data:)), new = after.flatMap(UIImage.init(data:))
        canvas = ImageCompareCanvas(before: old, after: new)
        baseCaption = "Before: \(Self.describe(before, old))    →    After: \(Self.describe(after, new))"
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        let items: [(String, String)] = [
            ("rectangle.split.2x1", "2-Up"), ("rectangle.righthalf.inset.filled", "Swipe"),
            ("circle.lefthalf.filled", "Onion Skin"), ("plus.forwardslash.minus", "Difference"),
        ]
        for (i, item) in items.enumerated() {
            let image = UIImage(systemName: item.0)
            image?.accessibilityLabel = item.1
            modes.insertSegment(with: image, at: i, animated: false)
        }
        modes.selectedSegmentIndex = UserDefaults.standard.integer(forKey: "AMHImageMode")
        modes.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        slider.value = 0.5
        slider.addTarget(self, action: #selector(sliderChanged), for: .valueChanged)
        let tone = canvas.checkerDefault()
        switch UserDefaults.standard.string(forKey: "AMHCheckerboard") {
        case "dark": canvas.darkChecker = true
        case "light": canvas.darkChecker = false
        default: canvas.darkChecker = tone.dark
        }
        checker.isHidden = !tone.transparent
        checker.addTarget(self, action: #selector(checkerChanged), for: .touchUpInside)
        updateChecker()
        caption.font = .preferredFont(forTextStyle: .footnote)
        caption.textColor = .secondaryLabel
        caption.numberOfLines = 0
        canvas.onPosition = { [weak self] value in self?.slider.value = Float(value) }
        let bar = UIStackView(arrangedSubviews: [modes, slider, checker])
        bar.spacing = 12
        bar.alignment = .center
        for v in [bar, canvas, caption] as [UIView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let guide = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: guide.topAnchor, constant: 8 + top),
            bar.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            bar.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            canvas.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 8),
            canvas.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            canvas.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            caption.topAnchor.constraint(equalTo: canvas.bottomAnchor, constant: 8),
            caption.leadingAnchor.constraint(equalTo: guide.leadingAnchor, constant: 16),
            caption.trailingAnchor.constraint(equalTo: guide.trailingAnchor, constant: -16),
            caption.bottomAnchor.constraint(equalTo: guide.bottomAnchor, constant: -12),
        ])
        apply()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private static func describe(_ data: Data?, _ image: UIImage?) -> String {
        guard let data else { return "None" }
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        guard let cg = image?.cgImage else { return bytes }
        return "\(cg.width) × \(cg.height) px · \(bytes)"
    }

    @objc private func modeChanged() {
        UserDefaults.standard.set(modes.selectedSegmentIndex, forKey: "AMHImageMode")
        apply()
    }

    @objc private func sliderChanged() { canvas.position = CGFloat(slider.value) }

    @objc private func checkerChanged() {
        canvas.darkChecker.toggle()
        UserDefaults.standard.set(canvas.darkChecker ? "dark" : "light", forKey: "AMHCheckerboard")
        updateChecker()
    }

    private func updateChecker() {
        let title = canvas.darkChecker ? "Lighten the Checkerboard" : "Darken the Checkerboard"
        checker.accessibilityLabel = title
        checker.toolTip = title
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(systemName: "checkerboard.rectangle")
        configuration.baseForegroundColor = canvas.darkChecker ? .white : .tintColor
        configuration.background.backgroundColor = canvas.darkChecker ? .tintColor : .clear
        configuration.background.cornerRadius = 8
        checker.configuration = configuration
    }

    private func apply() {
        let mode = Mode(rawValue: modes.selectedSegmentIndex) ?? .twoUp
        canvas.mode = mode
        canvas.position = CGFloat(slider.value)
        slider.isHidden = mode == .twoUp || mode == .difference
        caption.text = mode == .difference ? canvas.differenceSummary : baseCaption
    }
}

/// 比べる 2 枚を描く面。スワイプ・オニオンスキンは面のドラッグでも境（濃さ）を動かす。
final class ImageCompareCanvas: UIView {
    private let before: UIImage?
    private let after: UIImage?
    var mode: ImageCompareView.Mode = .twoUp { didSet { setNeedsDisplay() } }
    var position: CGFloat = 0.5 { didSet { setNeedsDisplay() } }
    var darkChecker = false { didSet { setNeedsDisplay() } }
    var onPosition: ((CGFloat) -> Void)?
    private lazy var difference: (image: CGImage?, changed: Int, total: Int) = makeDifference()

    init(before: UIImage?, after: UIImage?) {
        self.before = before
        self.after = after
        super.init(frame: .zero)
        backgroundColor = .clear
        contentMode = .redraw
        addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragged(_:))))
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(dragged(_:))))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// チェッカーボードの明暗の既定（暗いか）と、透けるところがあるか。どちらもコアが絵の色から決める。
    func checkerDefault() -> (dark: Bool, transparent: Bool) {
        let images = [before, after].compactMap { $0?.cgImage }
        guard !images.isEmpty else { return (false, false) }
        let cell = 256
        let width = cell * images.count
        var bytes = [UInt8](repeating: 0, count: width * cell * 4)
        return bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: cell, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return (false, false) }
            for (i, image) in images.enumerated() {
                context.draw(image, in: CGRect(x: i * cell, y: 0, width: cell, height: cell))
            }
            return checkerTone(pixels: buffer.bindMemory(to: UInt8.self).baseAddress, width: width, height: cell, stride: width * 4)
        }
    }

    var differenceSummary: String {
        let d = difference
        guard d.total > 0 else { return "Nothing to compare" }
        return String(format: "%ld of %ld pixels differ (%.1f%%)", d.changed, d.total, Double(d.changed) * 100 / Double(d.total))
    }

    @objc private func dragged(_ recognizer: UIGestureRecognizer) {
        guard mode == .swipe || mode == .onion else { return }
        let frame = fitted(size(of: after ?? before), in: bounds)
        guard frame.width > 0 else { return }
        let value = min(1, max(0, (recognizer.location(in: self).x - frame.minX) / frame.width))
        position = value
        onPosition?(value)
    }

    private func size(of image: UIImage?) -> CGSize {
        guard let cg = image?.cgImage else { return .zero }
        return CGSize(width: cg.width, height: cg.height)
    }

    /// `size` の絵を `rect` に収めた枠（小さな絵は 8 倍まで大きくする）。
    private func fitted(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, rect.width > 0, rect.height > 0 else { return .zero }
        let scale = min(8, rect.width / size.width, rect.height / size.height)
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h).integral
    }

    private func drawChecker(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let light = darkChecker ? UIColor(white: 0.22, alpha: 1) : UIColor(white: 1, alpha: 1)
        let dark = darkChecker ? UIColor(white: 0.32, alpha: 1) : UIColor(white: 0.85, alpha: 1)
        context.saveGState()
        context.clip(to: rect)
        light.setFill()
        context.fill(rect)
        dark.setFill()
        let side: CGFloat = 8
        var y = rect.minY, row = 0
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : side)
            while x < rect.maxX {
                context.fill(CGRect(x: x, y: y, width: side, height: side))
                x += side * 2
            }
            y += side
            row += 1
        }
        context.restoreGState()
    }

    private func label(_ text: String, at point: CGPoint) {
        (text as NSString).draw(at: point, withAttributes: [
            .font: UIFont.preferredFont(forTextStyle: .caption1), .foregroundColor: UIColor.secondaryLabel,
        ])
    }

    override func draw(_ rect: CGRect) {
        let titleHeight: CGFloat = 20
        switch mode {
        case .twoUp:
            let half = (bounds.width - 12) / 2
            for (i, (image, title)) in [(before, "Before"), (after, "After")].enumerated() {
                let column = CGRect(x: CGFloat(i) * (half + 12), y: 0, width: half, height: bounds.height)
                label(title, at: CGPoint(x: column.minX, y: 0))
                let area = column.inset(by: UIEdgeInsets(top: titleHeight, left: 0, bottom: 0, right: 0))
                if let image {
                    let frame = fitted(size(of: image), in: area)
                    drawChecker(frame)
                    image.draw(in: frame)
                } else {
                    label("None", at: CGPoint(x: area.midX - 16, y: area.midY - 8))
                }
            }
        case .swipe, .onion:
            let area = bounds.inset(by: UIEdgeInsets(top: titleHeight, left: 0, bottom: 0, right: 0))
            let both = CGSize(width: max(size(of: before).width, size(of: after).width),
                              height: max(size(of: before).height, size(of: after).height))
            let frame = fitted(both, in: area)
            label("Before", at: CGPoint(x: frame.minX, y: 0))
            let after = "After" as NSString
            label("After", at: CGPoint(x: frame.maxX - after.size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .caption1)]).width, y: 0))
            drawChecker(frame)
            if mode == .onion {
                before?.draw(in: frame)
                self.after?.draw(in: frame, blendMode: .normal, alpha: position)
            } else {
                let split = frame.minX + frame.width * position
                guard let context = UIGraphicsGetCurrentContext() else { return }
                context.saveGState()
                context.clip(to: CGRect(x: frame.minX, y: frame.minY, width: split - frame.minX, height: frame.height))
                before?.draw(in: frame)
                context.restoreGState()
                context.saveGState()
                context.clip(to: CGRect(x: split, y: frame.minY, width: frame.maxX - split, height: frame.height))
                self.after?.draw(in: frame)
                context.restoreGState()
                UIColor.tintColor.setFill()
                context.fill(CGRect(x: split - 1, y: frame.minY, width: 2, height: frame.height))
            }
        case .difference:
            guard let image = difference.image else { return }
            let frame = fitted(CGSize(width: image.width, height: image.height), in: bounds)
            UIImage(cgImage: image).draw(in: frame)
        }
    }

    private func pixels(_ image: UIImage?, _ width: Int, _ height: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height * 4)
        guard let cg = image?.cgImage else { return out }
        out.withUnsafeMutableBytes { buffer in
            let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            // 左上にそろえて置く（大きさの違う 2 枚は、はみ出た分が違うピクセルになる）。
            context?.draw(cg, in: CGRect(x: 0, y: height - cg.height, width: cg.width, height: cg.height))
        }
        return out
    }

    /// 違うピクセルを赤紫に、同じピクセルを後の絵の暗い灰色にした絵（macOS と同じ）。
    private func makeDifference() -> (CGImage?, Int, Int) {
        let w = Int(max(size(of: before).width, size(of: after).width))
        let h = Int(max(size(of: before).height, size(of: after).height))
        guard w > 0, h > 0 else { return (nil, 0, 0) }
        let a = pixels(before, w, h), b = pixels(after, w, h)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        var changed = 0
        for i in stride(from: 0, to: out.count, by: 4) {
            if a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2] || a[i + 3] != b[i + 3] {
                changed += 1
                out[i] = 255; out[i + 1] = 0; out[i + 2] = 200; out[i + 3] = 255
            } else {
                let gray = UInt8((Int(b[i]) + Int(b[i + 1]) + Int(b[i + 2])) / 3 / 3)
                out[i] = gray; out[i + 1] = gray; out[i + 2] = gray; out[i + 3] = 255
            }
        }
        let image = CGDataProvider(data: Data(out) as CFData).flatMap {
            CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                    provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        }
        return (image, changed, w * h)
    }
}
