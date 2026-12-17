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
    /// 倍率（押すと実寸と合わせるを替え、長押しで拡大・縮小のメニュー）。
    private let zoomButton = UIButton(type: .system)
    private let baseCaption: String

    /// `top` は上に重なるもの（表の見出しの、見る側の切り替え）の高さ。`decode` は中身を絵にする（SVG は
    /// `SVGPicture.image`）。`notes` は説明の下に添える注意（VectorDrawable の引けなかった色など）。
    init(before: Data?, after: Data?, top: CGFloat = 0, decode: (Data) -> UIImage? = { UIImage(data: $0) }, notes: [String] = []) {
        let old = before.flatMap(decode), new = after.flatMap(decode)
        canvas = ImageCompareCanvas(before: old, after: new)
        baseCaption = L("Before: %@    →    After: %@", Self.describe(before, old), Self.describe(after, new))
            + notes.map { "\n" + $0 }.joined()
        super.init(frame: .zero)
        backgroundColor = .systemBackground
        let items: [(String, String)] = [
            ("rectangle.split.2x1", L("2-Up")), ("rectangle.righthalf.inset.filled", L("Swipe")),
            ("circle.lefthalf.filled", L("Onion Skin")), ("plus.forwardslash.minus", L("Difference")),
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
        zoomButton.titleLabel?.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        zoomButton.accessibilityHint = L("Actual Size (100%) or Zoom to Fit")
        zoomButton.addTarget(self, action: #selector(zoomTapped), for: .touchUpInside)
        zoomButton.menu = UIMenu(children: [
            UIAction(title: L("Zoom In"), image: UIImage(systemName: "plus.magnifyingglass")) { [weak self] _ in self?.canvas.zoom(by: 1.5) },
            UIAction(title: L("Zoom Out"), image: UIImage(systemName: "minus.magnifyingglass")) { [weak self] _ in self?.canvas.zoom(by: 1 / 1.5) },
            UIAction(title: "Actual Size", image: UIImage(systemName: "1.magnifyingglass")) { [weak self] _ in self?.canvas.setZoom(1) },
            UIAction(title: L("Zoom to Fit"), image: UIImage(systemName: "arrow.up.left.and.down.right.magnifyingglass")) { [weak self] _ in
                self?.canvas.setZoom(nil)
            },
        ])
        zoomButton.setContentHuggingPriority(.required, for: .horizontal)
        canvas.onZoom = { [weak self] in self?.updateZoom() }
        let bar = UIStackView(arrangedSubviews: [modes, slider, checker, zoomButton])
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
        guard let data else { return L("None") }
        let bytes = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
        guard let image, let cg = image.cgImage else { return bytes }
        // 描いた絵（SVG）は絵の大きさ（pt）で。
        if image.scale != 1 { return "\(Int(image.size.width.rounded())) × \(Int(image.size.height.rounded())) · \(bytes)" }
        return "\(cg.width) × \(cg.height) px · \(bytes)"
    }

    @objc private func modeChanged() {
        UserDefaults.standard.set(modes.selectedSegmentIndex, forKey: "AMHImageMode")
        apply()
    }

    @objc private func zoomTapped() { canvas.toggleActualSize() }

    private func updateZoom() {
        zoomButton.setTitle(canvas.zoom == nil ? L("Fit") : "\(Int((canvas.scale * 100).rounded()))%", for: .normal)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateZoom()
    }

    @objc private func sliderChanged() { canvas.position = CGFloat(slider.value) }

    @objc private func checkerChanged() {
        canvas.darkChecker.toggle()
        UserDefaults.standard.set(canvas.darkChecker ? "dark" : "light", forKey: "AMHCheckerboard")
        updateChecker()
    }

    private func updateChecker() {
        let title = canvas.darkChecker ? L("Lighten the Checkerboard") : L("Darken the Checkerboard")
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
    /// 倍率（1 ピクセルを何ポイントで描くか）。nil ならページに合わせる。
    private(set) var zoom: CGFloat? { didSet { setNeedsDisplay(); onZoom?() } }
    /// 拡大している間の、絵をずらした量。
    private var pan = CGPoint.zero
    private var zoomStart: CGFloat = 1
    private var panStart = CGPoint.zero
    private var panning = false
    var onZoom: (() -> Void)?
    /// 今の倍率（合わせているならその倍率）。
    var scale: CGFloat { zoom ?? fitScale }
    private lazy var difference: (image: CGImage?, changed: Int, total: Int) = makeDifference()

    init(before: UIImage?, after: UIImage?) {
        self.before = before
        self.after = after
        super.init(frame: .zero)
        backgroundColor = .clear
        contentMode = .redraw
        let drag = UIPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
        let tap = UITapGestureRecognizer(target: self, action: #selector(dragged(_:)))
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleActualSize))
        doubleTap.numberOfTapsRequired = 2
        tap.require(toFail: doubleTap)
        for recognizer in [drag, pinch, tap, doubleTap] as [UIGestureRecognizer] {
            recognizer.delegate = self
            addGestureRecognizer(recognizer)
        }
        let saved = UserDefaults.standard.double(forKey: "AMHImageZoom")
        if saved > 0 { zoom = CGFloat(saved) }
    }

    /// 倍率を決める（nil でページに合わせる）。macOS と同じく覚える。
    func setZoom(_ value: CGFloat?) {
        zoom = value.map { min(32, max(0.05, $0)) }
        if zoom == nil { pan = .zero }
        UserDefaults.standard.set(Double(zoom ?? 0), forKey: "AMHImageZoom")
    }

    func zoom(by factor: CGFloat) { setZoom(scale * factor) }

    /// 実寸（100%）とページに合わせるを替える（ダブルタップも）。
    @objc func toggleActualSize() {
        pan = .zero
        setZoom(zoom == 1 ? nil : 1)
    }

    @objc private func pinched(_ recognizer: UIPinchGestureRecognizer) {
        if recognizer.state == .began { zoomStart = scale }
        setZoom(zoomStart * recognizer.scale)
    }

    /// 絵の領域（見出しの分を除く）。
    private var pictureArea: CGRect {
        let area = bounds.inset(by: UIEdgeInsets(top: 20, left: 0, bottom: 0, right: 0))
        if mode == .twoUp { return CGRect(x: 0, y: area.minY, width: (bounds.width - 12) / 2, height: area.height) }
        return area
    }

    /// 2 枚を収めて描く大きさ（ピクセル）。
    private var pictureSize: CGSize {
        if mode == .difference, let image = difference.image { return CGSize(width: image.width, height: image.height) }
        return CGSize(width: max(size(of: before).width, size(of: after).width),
                      height: max(size(of: before).height, size(of: after).height))
    }

    private var fitScale: CGFloat {
        let size = pictureSize, rect = pictureArea
        guard size.width > 0, size.height > 0, rect.width > 0, rect.height > 0 else { return 1 }
        return min(8, rect.width / size.width, rect.height / size.height)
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
        guard d.total > 0 else { return L("Nothing to compare") }
        return String(format: L("%ld of %ld pixels differ (%.1f%%)"), d.changed, d.total, Double(d.changed) * 100 / Double(d.total))
    }

    @objc private func dragged(_ recognizer: UIGestureRecognizer) {
        // 拡大している間は、並べる・違うピクセルでは 1 本指で、スワイプ・オニオンスキンでは 2 本指で絵を動かす。
        if let drag = recognizer as? UIPanGestureRecognizer, zoom != nil,
           mode == .twoUp || mode == .difference || drag.numberOfTouches >= 2 || drag.state == .ended && panning {
            if drag.state == .began { panStart = pan; panning = true }
            let t = drag.translation(in: self)
            pan = CGPoint(x: panStart.x + t.x, y: panStart.y + t.y)
            if drag.state == .ended || drag.state == .cancelled { panning = false }
            return setNeedsDisplay()
        }
        guard mode == .swipe || mode == .onion, !panning else { return }
        let frame = fitted(pictureSize, in: pictureArea)
        guard frame.width > 0 else { return }
        let value = min(1, max(0, (recognizer.location(in: self).x - frame.minX) / frame.width))
        position = value
        onPosition?(value)
    }

    private func size(of image: UIImage?) -> CGSize {
        guard let cg = image?.cgImage else { return .zero }
        return CGSize(width: cg.width, height: cg.height)
    }

    /// `size` の絵を `rect` の中ほどに今の倍率で置いた枠（合わせているなら収め、小さな絵は 8 倍まで大きくする）。
    private func fitted(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, rect.width > 0, rect.height > 0 else { return .zero }
        let scale = self.scale
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: rect.midX - w / 2 + pan.x, y: rect.midY - h / 2 + pan.y, width: w, height: h).integral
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
        // 大きくしたときはピクセルをぼかさない（違いを見るため。macOS と同じ）。
        if scale > 1 { UIGraphicsGetCurrentContext()?.interpolationQuality = .none }
        switch mode {
        case .twoUp:
            let half = (bounds.width - 12) / 2
            for (i, (image, title)) in [(before, L("Before")), (after, L("After"))].enumerated() {
                let column = CGRect(x: CGFloat(i) * (half + 12), y: 0, width: half, height: bounds.height)
                label(title, at: CGPoint(x: column.minX, y: 0))
                let area = column.inset(by: UIEdgeInsets(top: titleHeight, left: 0, bottom: 0, right: 0))
                if let image, let context = UIGraphicsGetCurrentContext() {
                    let frame = fitted(size(of: image), in: area)
                    context.saveGState()
                    context.clip(to: area)
                    drawChecker(frame)
                    image.draw(in: frame)
                    context.restoreGState()
                } else {
                    label(L("None"), at: CGPoint(x: area.midX - 16, y: area.midY - 8))
                }
            }
        case .swipe, .onion:
            let area = bounds.inset(by: UIEdgeInsets(top: titleHeight, left: 0, bottom: 0, right: 0))
            let frame = fitted(pictureSize, in: area)
            let shown = frame.intersection(area)
            label(L("Before"), at: CGPoint(x: max(0, shown.minX), y: 0))
            let after = L("After") as NSString
            let width = after.size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .caption1)]).width
            label(L("After"), at: CGPoint(x: min(bounds.width, shown.maxX) - width, y: 0))
            UIGraphicsGetCurrentContext()?.clip(to: area)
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
            UIGraphicsGetCurrentContext()?.interpolationQuality = .none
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

extension ImageCompareCanvas: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        gestureRecognizer.view === other.view
    }
}
