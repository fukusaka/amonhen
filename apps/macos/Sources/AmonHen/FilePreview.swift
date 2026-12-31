import AmonhenKit
import AppKit

/// プレビューが読む中身: Markdown の中の画像（リポジトリの根からのパス）と、VectorDrawable の絵（中身、前の版か、
/// 引けない色、暗い外観か）。Working Copy は作業ツリーと HEAD から、History はそのコミットと親から読む。
struct PreviewSource: Sendable {
    let image: @Sendable (String) -> Data?
    let drawable: @Sendable (_ path: String, _ data: Data, _ before: Bool, _ fallback: String, _ dark: Bool) -> VectorDrawablePicture?
}

/// ファイルのプレビュー（Working Copy と History の Changes）: History の「すべてのファイル」と同じ見せ方（整形した
/// Markdown・SVG の絵とモバイル・VectorDrawable の絵）に、変えたファイルの差分のプレビューを足したもの。変えた
/// Markdown は後を整形して変わったブロックに印を付け、変えた SVG・VectorDrawable・Markdown の中の図は前後の絵を
/// 画像と同じ 4 つで比べる。切り替え（Diff と Preview など）の選びは種類ごとに覚える（`UserDefaults`、Working Copy と
/// History で共通）。
@MainActor
final class FilePreview {
    enum Kind { case markdown, svg, drawable }
    enum SVGView: Int { case text, picture, mobile }

    /// プレビューのある種類（`.xml` は中身を見て VectorDrawable のときだけ）。
    static func kind(_ path: String) -> Kind? {
        if MarkdownBlock.isMarkdown(path) { return .markdown }
        if ImageDiffPanel.isSVG(path) { return .svg }
        if (path as NSString).pathExtension.lowercased() == "xml" { return .drawable }
        return nil
    }

    private static let markdownKey = "WorkingCopyMarkdownView"
    private static let drawableKey = "WorkingCopyDrawableView"
    private static let svgKey = "WorkingCopySVGView"

    /// 切り替え（種類ごとに項目が変わる）。
    let control = NSSegmentedControl(labels: [], trackingMode: .selectOne, target: nil, action: nil)
    /// 切り替えを変えた（出し直す）。
    var onChange: (() -> Void)?
    /// 整形した Markdown の中のリポジトリのファイルへのリンクを押した。
    var onOpenPath: ((String) -> Void)?
    /// Markdown の #123・@user をリンクにする先。
    var gitHub: String?
    /// 前後の絵の比べ方（画像の比較と同じものを共有する）。
    var imageMode: ImageDiffPanel.Mode = .twoUp
    var onModeChange: ((ImageDiffPanel.Mode) -> Void)?
    private(set) var kind: Kind?
    private var markdownPreview: Bool
    private var drawablePreview: Bool
    private var svgView: SVGView
    private var mobileRenderer: MobileRenderer = .android
    private let rendererSwitch = NSSegmentedControl(
        labels: ["Android", "iOS", "Flutter", "React Native"], trackingMode: .selectOne, target: nil, action: nil)

    init() {
        let defaults = UserDefaults.standard
        markdownPreview = defaults.string(forKey: Self.markdownKey) != "diff"
        drawablePreview = defaults.string(forKey: Self.drawableKey) != "diff"
        svgView = switch defaults.string(forKey: Self.svgKey) {
        case "text": .text
        case "mobile": .mobile
        default: .picture
        }
        control.controlSize = .small
        control.target = self
        control.action = #selector(controlChanged)
        control.isHidden = true
        rendererSwitch.controlSize = .small
        for (i, renderer) in MobileRenderer.allCases.enumerated() {
            rendererSwitch.setToolTip(String(format: L("How the SVG looks on %@"), renderer.name), forSegment: i)
        }
        rendererSwitch.target = self
        rendererSwitch.action = #selector(rendererChanged)
    }

    /// 帯の切り替えを `kind` の項目にする（nil なら隠す）。`changed` は変えたファイルか（テキストの項目の名前）。
    func configure(_ kind: Kind?, changed: Bool) {
        self.kind = kind
        guard let kind else {
            control.isHidden = true
            return
        }
        let text = changed ? L("Diff") : L("Text")
        let labels: [(String, String)] = switch kind {
        case .markdown: [(text, L("Show the Markdown source")), (L("Preview"), L("Show the Markdown formatted"))]
        case .drawable: [(text, L("Show the XML source")), (L("Picture"), L("Draw the VectorDrawable"))]
        case .svg: [
                (text, L("Show the SVG source")), (L("Picture"), L("Draw the SVG")),
                (L("Mobile"), L("Check for mobile: list what breaks on Android, iOS, Flutter and React Native")),
            ]
        }
        control.segmentCount = labels.count
        for (i, label) in labels.enumerated() {
            control.setLabel(label.0, forSegment: i)
            control.setToolTip(label.1, forSegment: i)
            control.setWidth(0, forSegment: i)
        }
        control.selectedSegment = switch kind {
        case .markdown: markdownPreview ? 1 : 0
        case .drawable: drawablePreview ? 1 : 0
        case .svg: svgView.rawValue
        }
        control.isHidden = false
    }

    /// `kind` の覚えた選びがテキスト（差分・中身）か（History の Changes で、欄を出すかを決める）。
    static func wantsText(_ kind: Kind) -> Bool {
        let defaults = UserDefaults.standard
        return switch kind {
        case .markdown: defaults.string(forKey: markdownKey) == "diff"
        case .drawable: defaults.string(forKey: drawableKey) == "diff"
        case .svg: defaults.string(forKey: svgKey) == "text"
        }
    }

    /// `kind` の選びをプレビュー（絵）にする（History の Changes の見出しのメニュー）。
    static func showPreview(_ kind: Kind) {
        let defaults = UserDefaults.standard
        switch kind {
        case .markdown: defaults.set("preview", forKey: markdownKey)
        case .drawable: defaults.set("picture", forKey: drawableKey)
        case .svg: defaults.set("picture", forKey: svgKey)
        }
    }

    /// 今の選びでは、プレビューでなくテキスト（差分・中身）を見せるか。
    var wantsText: Bool {
        switch kind {
        case .markdown: !markdownPreview
        case .drawable: !drawablePreview
        case .svg: svgView == .text
        case nil: true
        }
    }

    @objc private func controlChanged() {
        let index = control.selectedSegment
        switch kind {
        case .markdown:
            markdownPreview = index == 1
            UserDefaults.standard.set(markdownPreview ? "preview" : "diff", forKey: Self.markdownKey)
        case .drawable:
            drawablePreview = index == 1
            UserDefaults.standard.set(drawablePreview ? "picture" : "diff", forKey: Self.drawableKey)
        case .svg:
            svgView = SVGView(rawValue: index) ?? .picture
            UserDefaults.standard.set(["text", "picture", "mobile"][svgView.rawValue], forKey: Self.svgKey)
        case nil: return
        }
        onChange?()
    }

    @objc private func rendererChanged() {
        mobileRenderer = MobileRenderer(rawValue: UInt8(clamping: rendererSwitch.selectedSegment)) ?? .android
        onChange?()
    }

    /// プレビューを作る。`before` は変える前の中身（変えていない・足したファイルなら nil）、`after` は今の中身（消した
    /// ファイルなら nil）、`changed` は差分のプレビューにするか。描けなければ nil（テキストで見せる）。`window` は
    /// Markdown の中の図を比べるシートを出す窓。
    func view(
        path: String, before: Data?, after: Data?, changed: Bool, source: PreviewSource,
        appearance: NSAppearance, window: @escaping () -> NSWindow?
    ) async -> NSView? {
        switch kind {
        case .markdown: return await markdown(path: path, before: before, after: after, changed: changed, source: source, window: window)
        case .svg: return await svg(before: before, after: after, changed: changed)
        case .drawable:
            return await drawable(path: path, before: before, after: after, changed: changed, source: source, appearance: appearance)
        case nil: return nil
        }
    }

    /// Working Copy の読む元: 画像は作業ツリーから、VectorDrawable の前は HEAD の資源、後は作業ツリーの資源で描く。
    static func workingCopySource(_ repository: Repository) -> PreviewSource {
        PreviewSource(
            image: { repository.worktreeFile($0) },
            drawable: { path, data, before, fallback, dark in
                guard let head = (try? repository.resolveCommit("HEAD")).flatMap({ Data(hex: $0) }) else { return nil }
                return before
                    ? try? repository.vectorDrawable(commit: head, path: path, data: data, fallback: fallback, dark: dark)
                    : try? repository.vectorDrawableInWorktree(head: head, path: path, data: data, fallback: fallback, dark: dark)
            })
    }

    private func markdown(
        path: String, before: Data?, after: Data?, changed: Bool, source: PreviewSource, window: @escaping () -> NSWindow?
    ) async -> NSView? {
        let old = String(decoding: before ?? Data(), as: UTF8.self)
        let new = String(decoding: after ?? Data(), as: UTF8.self)
        let gitHub = self.gitHub, zone = Settings.ganttZone
        let read = source.image
        let image: (String) -> NSImage? = { link in
            guard !link.contains("://"), let target = MarkdownView.resolve(link, from: path) else { return nil }
            return read(target).flatMap(NSImage.init(data:))
        }
        let view: MarkdownView
        if changed {
            let entries = await Task.detached {
                MarkdownBlock.diff(before: old, after: new, gitHub: gitHub, timeZone: zone, path: path, image: read)
            }.value
            view = MarkdownView(diff: entries, path: path, image: image)
            view.onCompareDiagram = { [weak self] index in
                guard let self, index < entries.count else { return }
                compareDiagram(entries[index], window: window())
            }
        } else {
            let blocks = await Task.detached {
                MarkdownBlock.parse(new, gitHub: gitHub, timeZone: zone, path: path, image: read)
            }.value
            view = MarkdownView(blocks: blocks, path: path, image: image)
        }
        view.onOpenPath = { [weak self] in self?.onOpenPath?($0) }
        view.offersOutline = true
        return view
    }

    /// Markdown の中の変えた図の、前後の絵をシートで比べる。
    private func compareDiagram(_ entry: MarkdownDiffEntry, window: NSWindow?) {
        guard let window, case .diagram(_, _, let afterSVG, let afterConfig, _, _) = entry.block,
              case .diagram(_, _, let beforeSVG, let beforeConfig, _, _)? = entry.before else { return }
        let old = beforeSVG.flatMap { DiagramPicture.image($0, own: beforeConfig) }
        let new = afterSVG.flatMap { DiagramPicture.image($0, own: afterConfig) }
        let panel = ImageDiffPanel(
            before: old, after: new, titles: (L("Before"), L("After")), caption: "", svg: false, mode: imageMode,
            position: 0.5, single: false)
        panel.onModeChange = { [weak self] mode in
            self?.imageMode = mode
            self?.onModeChange?(mode)
        }
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: min(1100, window.frame.width - 80), height: min(760, window.frame.height - 80)),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        let close = NSButton(title: L("Done"), target: nil, action: nil)
        close.keyEquivalent = "\r"
        let content = NSView()
        for v in [panel, close] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            panel.topAnchor.constraint(equalTo: content.topAnchor),
            panel.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: close.topAnchor, constant: -12),
            close.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -16),
            close.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
        ])
        sheet.contentView = content
        close.target = sheet
        close.action = #selector(NSWindow.endSheetFromButton)
        window.beginSheet(sheet)
    }

    private func svg(before: Data?, after: Data?, changed: Bool) async -> NSView? {
        if svgView == .mobile, let after {
            let image = NSImage(data: after)
            let renderer = mobileRenderer
            let (issues, preview) = await Task.detached { (SVGIssue.lint(after), renderer.preview(after)) }.value
            rendererSwitch.selectedSegment = Int(mobileRenderer.rawValue)
            rendererSwitch.removeFromSuperview()
            let bytes = ByteCountFormatter.string(fromByteCount: Int64(after.count), countStyle: .file)
            let size = image.map { "\(Int($0.size.width)) × \(Int($0.size.height)) pt · \(bytes)" } ?? bytes
            return ImageDiffPanel(
                before: image, after: preview.svg.flatMap(NSImage.init(data:)), titles: (L("Original"), preview.title),
                caption: size + "    " + preview.caption, svg: false, mode: .twoUp, position: 0.5, single: false,
                notes: CommitFilesBrowser.mobileNotes(issues, preview: preview), accessory: rendererSwitch)
        }
        let panel = ImageDiffPanel(
            before: changed ? before : nil, after: after, svg: false, mode: imageMode, position: 0.5, single: !changed)
        panel.onModeChange = { [weak self] mode in
            self?.imageMode = mode
            self?.onModeChange?(mode)
        }
        return panel
    }

    private func drawable(
        path: String, before: Data?, after: Data?, changed: Bool, source: PreviewSource, appearance: NSAppearance
    ) async -> NSView? {
        guard let shown = after ?? before, Repository.isVectorDrawable(path: path, data: shown) else { return nil }
        // 引けない色は今の外観の文字の色で、暗い外観なら values-night などを先に引く。
        var fallback = ""
        appearance.performAsCurrentDrawingAppearance { fallback = DiagramPicture.hex(.labelColor) }
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let pictures = await Task.detached(priority: .userInitiated) { [fallback] () -> (VectorDrawablePicture?, VectorDrawablePicture?) in
            (changed ? before.flatMap { source.drawable(path, $0, true, fallback, dark) } : nil,
             after.flatMap { source.drawable(path, $0, false, fallback, dark) })
        }.value
        let (old, new) = pictures
        let oldImage = old.flatMap { NSImage(data: $0.svg) }, newImage = new.flatMap { NSImage(data: $0.svg) }
        guard oldImage != nil || newImage != nil else { return nil }
        let size = { (image: NSImage?) in image.map { "\(Int($0.size.width)) × \(Int($0.size.height)) dp" } ?? "—" }
        let caption = changed ? L("Before") + ": " + size(oldImage) + "    →    " + L("After") + ": " + size(newImage)
            : size(newImage) + " · " + ByteCountFormatter.string(fromByteCount: Int64(shown.count), countStyle: .file)
        let panel = ImageDiffPanel(
            before: changed ? oldImage : nil, after: newImage, titles: changed ? (L("Before"), L("After")) : ("", ""),
            caption: caption, svg: false, mode: changed ? imageMode : .twoUp, position: 0.5, single: !changed,
            footnote: (new ?? old)?.notes ?? [])
        panel.onModeChange = { [weak self] mode in
            self?.imageMode = mode
            self?.onModeChange?(mode)
        }
        return panel
    }
}

/// History の Changes の、ファイルの見出しの下に差分の代わりに出すプレビューの欄。上に切り替え、下にプレビュー
/// （整形した Markdown は中身の高さまで伸ばし、絵は画像の比較と同じ高さ）。
@MainActor
final class PreviewPanel: NSView {
    let preview = FilePreview()
    private let bar = NSStackView()
    private let loading = NSTextField(labelWithString: L("Loading the diff…"))
    private var content: NSView?
    /// 整形した Markdown の見出しへ飛ぶ: この欄の上から `y` の所を、見えている範囲の一番上に出す。
    var onScroll: ((CGFloat) -> Void)?
    private var fittedWidth: CGFloat = 0
    private static let barHeight: CGFloat = 30
    private static let pictureHeight: CGFloat = 300
    /// 読み終える前の高さ（帯と「差分を読んでいます…」）。
    static let initialHeight: CGFloat = barHeight + 60
    /// 切り替えだけの帯の高さ（テキストで見ているときに差分の上に出す）。
    static let textOnlyHeight: CGFloat = barHeight
    /// 高さが変わった（差分の行の位置を直す）。
    var onHeightChange: (() -> Void)?
    /// 切り替えだけの帯（中身はテキストの差分で、この欄の下に続く）。
    let textOnly: Bool
    override var isFlipped: Bool { true }

    init(kind: FilePreview.Kind, textOnly: Bool = false) {
        self.textOnly = textOnly
        super.init(frame: NSRect(x: 0, y: 0, width: 600, height: textOnly ? Self.textOnlyHeight : Self.initialHeight))
        preview.configure(kind, changed: true)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for v in [spacer, preview.control] { bar.addArrangedSubview(v) }
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        loading.textColor = .secondaryLabelColor
        addSubview(bar)
        if !textOnly { addSubview(loading) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// プレビューを読む。描けなければ `fallback`（テキストの差分に戻す）。
    func load(
        path: String, before: Data?, after: Data?, source: PreviewSource, window: @escaping () -> NSWindow?,
        fallback: @escaping () -> Void
    ) {
        let appearance = effectiveAppearance
        Task {
            guard let made = await preview.view(
                path: path, before: before, after: after, changed: true, source: source, appearance: appearance, window: window)
            else { return fallback() }
            loading.removeFromSuperview()
            if let markdown = made as? MarkdownView {
                markdown.fitsContent = true
                markdown.onScroll = { [weak self] y in self?.onScroll?(Self.barHeight + y) }
                markdown.onHeightChange = { [weak self] in
                    self?.fittedWidth = 0
                    self?.needsLayout = true
                    self?.layoutSubtreeIfNeeded()
                }
            }
            content = made
            addSubview(made)
            fittedWidth = 0
            needsLayout = true
            if !(made is MarkdownView) { setHeight(Self.barHeight + Self.pictureHeight) }
        }
    }

    /// 差分をスクロールした・欄を置き直した（目次の目盛りを見えている範囲に留める）。
    func visibleRangeChanged() { (content as? MarkdownView)?.scrolled() }

    private func setHeight(_ height: CGFloat) {
        guard abs(frame.height - height) > 0.5 else { return }
        frame.size.height = height
        needsLayout = true
        onHeightChange?()
    }

    override func layout() {
        super.layout()
        let barHeight = Self.barHeight
        // 整形した Markdown は、幅が変わったら中身の高さに合わせ直す（先に高さを決めてから並べる）。
        if let markdown = content as? MarkdownView, bounds.width > 0, abs(bounds.width - fittedWidth) > 0.5 {
            fittedWidth = bounds.width
            setHeight(barHeight + markdown.contentHeight(width: bounds.width))
        }
        bar.frame = NSRect(x: 0, y: 0, width: bounds.width, height: barHeight)
        let rest = NSRect(x: 0, y: barHeight, width: bounds.width, height: max(0, bounds.height - barHeight))
        loading.sizeToFit()
        loading.frame.origin = NSPoint(x: 16, y: rest.midY - loading.frame.height / 2)
        content?.frame = rest
        if let markdown = content as? MarkdownView {
            // 伸ばした分も描き直す。
            markdown.layoutSubtreeIfNeeded()
            markdown.text.needsDisplay = true
        }
    }
}

extension NSWindow {
    /// シートの「完了」: 親の窓からシートを下ろす。
    @objc func endSheetFromButton(_ sender: Any?) {
        sheetParent?.endSheet(self)
    }
}
