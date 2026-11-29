import AmonhenKit
import AppKit

/// Working Copy のファイルのプレビュー: History の「すべてのファイル」と同じ見せ方（整形した Markdown・SVG の絵と
/// モバイル・VectorDrawable の絵）に、変えたファイルの差分のプレビューを足したもの。変えた Markdown は後を整形して
/// 変わったブロックに印を付け、変えた SVG・VectorDrawable・Markdown の中の図は前後の絵を画像と同じ 4 つで比べる。
/// 帯の切り替え（Diff と Preview など）の選びは覚える（`UserDefaults`）。
@MainActor
final class WorkingPreview {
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
        path: String, before: Data?, after: Data?, changed: Bool, repository: Repository,
        appearance: NSAppearance, window: @escaping () -> NSWindow?
    ) async -> NSView? {
        switch kind {
        case .markdown: return await markdown(path: path, before: before, after: after, changed: changed, repository: repository, window: window)
        case .svg: return await svg(before: before, after: after, changed: changed)
        case .drawable:
            return await drawable(
                path: path, before: before, after: after, changed: changed, repository: repository, appearance: appearance)
        case nil: return nil
        }
    }

    private func markdown(
        path: String, before: Data?, after: Data?, changed: Bool, repository: Repository, window: @escaping () -> NSWindow?
    ) async -> NSView? {
        let old = String(decoding: before ?? Data(), as: UTF8.self)
        let new = String(decoding: after ?? Data(), as: UTF8.self)
        let gitHub = self.gitHub, zone = Settings.ganttZone
        // 画像・図の中の画像は作業ツリーから（なければ HEAD から読めないので出さない）。
        let read: @Sendable (String) -> Data? = { repository.worktreeFile($0) }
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
        path: String, before: Data?, after: Data?, changed: Bool, repository: Repository, appearance: NSAppearance
    ) async -> NSView? {
        guard let shown = after ?? before, Repository.isVectorDrawable(path: path, data: shown) else { return nil }
        // 引けない色は今の外観の文字の色で、暗い外観なら values-night などを先に引く。
        var fallback = ""
        appearance.performAsCurrentDrawingAppearance { fallback = DiagramPicture.hex(.labelColor) }
        let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let pictures = await Task.detached(priority: .userInitiated) { [fallback] () -> (VectorDrawablePicture?, VectorDrawablePicture?) in
            guard let head = (try? repository.resolveCommit("HEAD")).flatMap({ Data(hex: $0) }) else { return (nil, nil) }
            // 前は HEAD の資源（色・参照した drawable）で、今は作業ツリーの資源で描く。
            let old = changed ? before.flatMap {
                try? repository.vectorDrawable(commit: head, path: path, data: $0, fallback: fallback, dark: dark)
            } : nil
            let new = after.flatMap {
                try? repository.vectorDrawableInWorktree(head: head, path: path, data: $0, fallback: fallback, dark: dark)
            }
            return (old, new)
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

extension NSWindow {
    /// シートの「完了」: 親の窓からシートを下ろす。
    @objc func endSheetFromButton(_ sender: Any?) {
        sheetParent?.endSheet(self)
    }
}
