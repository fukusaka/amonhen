import AmonhenKit
import AppKit

/// コンフリクトのあるファイル 1 つを解決するエディタ。左に Current（git の ours）、真ん中に編集できる Result、右に
/// Incoming（git の theirs）。左右は、すべてのコンフリクトをその側にした内容。共通の祖先（diff3）があれば、Base を
/// 左端に出せる。列の見出しは、途中の操作に合わせたブランチやコミットの名前と役割（rebase では Current が載せる先）。
///
/// Result にはマーカーを出さない（`MergeResultText`）。未解決のコンフリクトは枠の置き場で、列の間の帯の丸ボタンを
/// 押すか、左右のコンフリクトをドラッグして入れる。入れた順に下へ並び、入れた行には出どころの色の印と順番が付く。
/// 入れた側の丸は向きが逆になり、押すと外す。✨ Magic Merge は、決まった規則で解けるコンフリクトをまとめて解く。
/// 3 列のスクロールは、コンフリクトの位置で揃える。規則の計算はコア（`magicMerge`）に任せる。
///
/// Working Copy の右に埋め込むほか、別ウィンドウ（`MergeEditorWindowController`）でも開ける。
final class MergeEditorViewController: NSViewController, NSTextViewDelegate {
    let path: String
    private let sides: MergeSides
    private let repository: Repository
    private let actions: Actions
    /// 保存して解決済みにした（埋め込んだ側はエディタを外し、ウィンドウは閉じる）。
    var onResolved: (() -> Void)?
    /// rerere が当てた解決を忘れ、ファイルがコンフリクトのある形に戻った（読み直す）。
    var onReload: (() -> Void)?
    /// 別ウィンドウで開く（埋め込んだときだけ出す）。
    var onPopOut: (() -> Void)? {
        // 別の窓に移すと nil になる。ボタンはもう作ってあるので、ここで隠す。
        didSet { refitBar() }
    }
    private weak var popOutButton: NSButton?
    private weak var barStack: NSStackView?
    /// `fitBar` が合わせた帯の幅。
    private var fittedWidth: CGFloat = -1

    private let current = MergeEditorViewController.textView(editable: false)
    private let incoming = MergeEditorViewController.textView(editable: false)
    private let base = MergeEditorViewController.textView(editable: false)
    private let result = MergeEditorViewController.textView(editable: true)
    private lazy var leftBand = ConflictBand(side: .ours)
    private lazy var rightBand = ConflictBand(side: .theirs)
    private var panes: [NSView] = []
    private var basePane: NSView?
    private let position = NSTextField(labelWithString: "")
    private let previousButton = NSButton()
    private let nextButton = NSButton()
    private let magicButton = NSButton(title: "✨ Magic Merge", target: nil, action: nil)
    /// AI・Base・保存など、帯に並べないもの。
    private let moreButton = NSPopUpButton(frame: .zero, pullsDown: true)
    /// Magic Merge の結果など、直前の操作の知らせ。
    private let note = NSTextField(labelWithString: "")
    /// 帯の右端の表示の設定（History の右の列と同じ形。今はコードの折り返しだけ）。
    private let viewOptions = ViewOptionsPopUp { menu in
        menu.addItem(.sectionHeader(title: L("Code")))
        let wrap = DiffViewController.wrapLinesMenuItem()
        wrap.indentationLevel = 1
        menu.addItem(wrap)
    }

    /// 最初のファイルにあったコンフリクトの両側の中身（添字がコンフリクトの番号。左右の欄の `regions` の添字に当たる）。
    private var originals: [(current: String, incoming: String, base: String?)] = []
    /// コンフリクトごとのマーカーの行（未解決のまま保存するときに書き戻す）。
    private var blocks: [String] = []
    /// 今の Result の中のコンフリクト（`MergeResultText.regions`。中身が変わったら捨てる）。
    private var regionsCache: [MergeResultText.Region]?
    /// 選んでいるコンフリクトの番号。
    private var selected = 0
    private(set) var savedText: String
    private var recolor: DispatchWorkItem?
    /// ほかの欄をスクロールで揃えている間（揃えた結果の通知で揃え返さない）。
    private var syncing = false
    /// 開いたときのコンフリクト（裏で読んである）。
    private let initialRegions: [ConflictRegions.Conflict]
    /// 長い行を欄の幅で折り返すか（`Settings.wrapDiffLines`。差分と同じ設定）。
    private var wrapsLines = Settings.wrapDiffLines
    /// 欄ごとの、各行の先頭の位置（`lineStarts`。中身が変わったら捨てる）。
    private var lineStartsCache: [ObjectIdentifier: [Int]] = [:]
    /// 開き始めた時刻と、組み立て・最初に帯を描くまでの時間（`--measure-merge-scroll`）。
    private var openedAt: CFTimeInterval = 0
    private var buildTime: CFTimeInterval = 0
    fileprivate var firstDrawTime: CFTimeInterval?

    init(path: String, sides: MergeSides, regions: [ConflictRegions.Conflict], repository: Repository, actions: Actions) {
        self.path = path
        self.sides = sides
        initialRegions = regions
        self.repository = repository
        self.actions = actions
        savedText = sides.result
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 別ウィンドウの鍵（worktree ごとに別。`MergeEditorWindowController`）。
    var windowKey: String { MergeEditorWindowController.key(path: path, repository: repository) }

    /// Result を保存していない変更があるか。
    var hasUnsavedChanges: Bool { isViewLoaded && fileText != savedText }

    /// `path` の中身を読んでエディタを作る（裏で読む）。
    static func load(path: String, repository: Repository, actions: Actions) async throws -> MergeEditorViewController {
        // 最初のコンフリクトも裏で読む（daemon 越しでは往復がかかる）。
        let (sides, regions) = try await Task.detached(priority: .userInitiated) {
            let sides = try repository.info(["op": "mergeSides", "path": path], as: MergeSides.self)
            let regions = try? repository.info(["op": "conflictRegions", "text": sides.result], as: ConflictRegions.self)
            return (sides, regions?.conflicts ?? [])
        }.value
        return MergeEditorViewController(path: path, sides: sides, regions: regions, repository: repository, actions: actions)
    }

    /// 同じファイルを読み直したエディタ。
    func reloaded() async throws -> MergeEditorViewController {
        try await Self.load(path: path, repository: repository, actions: actions)
    }

    // MARK: - 組み立て

    private static func textView(editable: Bool) -> MergeTextView {
        let text = MergeTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        text.isEditable = editable
        text.isRichText = false
        text.allowsUndo = editable
        text.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        text.textContainerInset = NSSize(width: 4, height: 4)
        for flag in [\NSTextView.isAutomaticQuoteSubstitutionEnabled, \.isAutomaticDashSubstitutionEnabled,
                     \.isAutomaticTextReplacementEnabled, \.isAutomaticSpellingCorrectionEnabled, \.isContinuousSpellCheckingEnabled] {
            text[keyPath: flag] = false
        }
        // 既定はコードなので折り返さず、横にスクロールする。折り返すかは `setWraps` で（Wrap Long Lines）。
        text.isHorizontallyResizable = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        text.textContainer?.widthTracksTextView = false
        text.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        return text
    }

    /// 欄の長い行を、欄の幅で折り返す（`wrap`）か、折り返さずに横にスクロールする。スクロールの欄に入れた後で呼ぶ。
    private static func setWraps(_ text: MergeTextView, _ wrap: Bool) {
        guard let scroll = text.enclosingScrollView, let container = text.textContainer else { return }
        let huge = CGFloat.greatestFiniteMagnitude
        scroll.hasHorizontalScroller = !wrap
        text.keepsScrollOnResize = wrap
        // 入れ物の幅は自分で合わせる（`applyWrapWidth`。並べ直しが重ければ、幅が落ち着くまで待つ）。
        container.widthTracksTextView = false
        if wrap {
            text.isHorizontallyResizable = false
            // 文字の欄は見えている幅に合わせ、入れ物はその幅から余白を除いた幅。
            text.setFrameSize(NSSize(width: scroll.contentSize.width, height: text.frame.height))
            applyWrapWidth(text)
            let clip = scroll.contentView
            if clip.bounds.origin.x != 0 {
                clip.scroll(to: NSPoint(x: 0, y: clip.bounds.origin.y))
                scroll.reflectScrolledClipView(clip)
            }
        } else {
            container.containerSize = NSSize(width: huge, height: huge)
            text.isHorizontallyResizable = true
            text.sizeToFit()
        }
    }

    /// 折り返す欄の入れ物の幅を、文字の欄の幅に合わせる（変われば並べ直しになる）。配置で半ポイントほど揺れる
    /// ことがあるので、1 ポイント未満の違いは合わせない。合わせたら true。
    @discardableResult
    private static func applyWrapWidth(_ text: NSTextView) -> Bool {
        guard let container = text.textContainer else { return false }
        let width = max(1, text.bounds.width - 2 * text.textContainerInset.width)
        guard abs(container.containerSize.width - width) >= 1 else { return false }
        container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        return true
    }

    private static let labelHeight: CGFloat = 20

    /// 見出しと、スクロールする文字の欄。
    private func pane(_ title: NSAttributedString, _ text: MergeTextView, toolTip: String? = nil) -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        let label = NSTextField(labelWithAttributedString: title)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = toolTip
        label.frame = NSRect(x: 6, y: 400 - Self.labelHeight + 2, width: 388, height: Self.labelHeight - 4)
        label.autoresizingMask = [.width, .minYMargin]
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 400 - Self.labelHeight))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        text.frame = NSRect(origin: .zero, size: scroll.contentSize)
        text.minSize = NSSize(width: 0, height: scroll.contentSize.height)
        text.isVerticallyResizable = true
        text.autoresizingMask = [.width]
        scroll.documentView = text
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        // 中身が変わったら、行の始まりを求め直す。
        NotificationCenter.default.addObserver(
            self, selector: #selector(textStorageEdited(_:)), name: NSTextStorage.didProcessEditingNotification, object: text.textStorage)
        text.onWidthChange = { [weak self, unowned text] in self?.textWidthChanged(text) }
        if wrapsLines { Self.setWraps(text, true) }
        container.addSubview(label)
        container.addSubview(scroll)
        return container
    }

    /// 列の見出し: 色の印（左右）・名前・役割。
    private static func title(_ name: String, role: String, color: NSColor?) -> NSAttributedString {
        let out = NSMutableAttributedString()
        if let color {
            out.append(NSAttributedString(string: "■ ", attributes: [.foregroundColor: color, .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)]))
        }
        out.append(NSAttributedString(string: name, attributes: [
            .font: NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.labelColor,
        ]))
        if !role.isEmpty {
            out.append(NSAttributedString(string: "  " + role, attributes: [
                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor,
            ]))
        }
        return out
    }

    /// 片側の役割の言い方。
    private static func role(_ label: MergeSides.Label?) -> String {
        switch label?.role {
        case "currentBranch": L("current branch")
        case "onto": L("rebasing onto")
        case "mergedBranch": L("being merged in")
        case "replayedCommit": L("your commit being rebased")
        case "pickedCommit": L("commit being cherry-picked")
        case "revertedCommit": L("commit being reverted")
        case "patch": L("patch being applied")
        default: ""
        }
    }

    /// 片側の名前（なければ Current・Incoming）。
    private func sideName(_ side: ConflictBand.Side) -> String {
        let label = side == .ours ? sides.labels?.current : sides.labels?.incoming
        if let name = label?.name, !name.isEmpty { return name }
        return side == .ours ? L("Current") : L("Incoming")
    }

    fileprivate func sideNameForBand(_ side: ConflictBand.Side) -> String { sideName(side) }

    /// 左右の色: 配色テーマのコンフリクトの色（薄い地の色）と同じ色合いで、印やボタンに使える濃さにしたもの。
    fileprivate static func color(_ side: ConflictBand.Side) -> NSColor {
        let kind: DiffColor = side == .ours ? .current : .incoming
        let tint = (SyntaxColors.diff[kind] ?? kind.standard).usingColorSpace(.sRGB) ?? .systemBlue
        // 色合いのない灰色のテーマなら、標準の色合いにする。
        let hue = tint.saturationComponent < 0.08 ? (side == .ours ? 0.6 : 0.78) : tint.hueComponent
        return NSColor(name: nil) { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hue: hue, saturation: dark ? 0.55 : 0.7, brightness: dark ? 0.95 : 0.75, alpha: 1)
        }
    }

    /// Result の文字の属性（ふつうの行）。
    private var plainAttributes: [NSAttributedString.Key: Any] {
        [.font: result.font ?? NSFont.monospacedSystemFont(ofSize: 12, weight: .regular), .foregroundColor: NSColor.textColor]
    }

    private var placeholderMessage: String { L("Press a circle on the bands, or drag a side here") }

    override func loadView() {
        openedAt = CACurrentMediaTime()
        defer { buildTime = CACurrentMediaTime() - openedAt }
        let hasBase = sides.base != nil
        let labels = sides.labels
        let subjectTip = { (label: MergeSides.Label?) in label?.subject.map { "\(label?.name ?? "") — \($0)" } }
        let currentPane = pane(
            Self.title(sideName(.ours), role: Self.role(labels?.current), color: Self.color(.ours)), current,
            toolTip: subjectTip(labels?.current))
        let resultPane = pane(Self.title(L("Result"), role: L("saved to the file"), color: nil), result)
        let incomingPane = pane(
            Self.title(sideName(.theirs), role: Self.role(labels?.incoming), color: Self.color(.theirs)), incoming,
            toolTip: subjectTip(labels?.incoming))
        if hasBase { basePane = pane(Self.title(L("Base"), role: L("common ancestor"), color: nil), base) }
        panes = [currentPane, resultPane, incomingPane]
        for band in [leftBand, rightBand] {
            band.owner = self
        }
        // 入れた行の印と順番を描くため、Result の左に余白を取る。
        result.textContainerInset = NSSize(width: 22, height: 4)
        result.decorations = { [weak self] in self?.resultDecorations() ?? [] }
        setUpDragging()

        previousButton.image = AppIcons.image(symbol: "chevron.up", label: L("Previous Conflict"))
        previousButton.target = self
        previousButton.action = #selector(selectPrevious)
        previousButton.toolTip = L("Previous Conflict (⌥⌘↑)")
        nextButton.image = AppIcons.image(symbol: "chevron.down", label: L("Next Conflict"))
        nextButton.target = self
        nextButton.action = #selector(selectNext)
        nextButton.toolTip = L("Next Conflict (⌥⌘↓)")
        magicButton.target = self
        magicButton.action = #selector(magicMerge)
        magicButton.toolTip = L(
            "Resolve all conflicts that fixed rules can solve: both sides are the same, only one side changed (diff3), only whitespace differs, or different words on the same line changed (diff3). You can Undo it.")
        moreButton.bezelStyle = .push
        moreButton.controlSize = .small
        (moreButton.cell as? NSPopUpButtonCell)?.arrowPosition = .noArrow
        moreButton.toolTip = L("More")
        rebuildMoreMenu()
        let popOut = NSButton(
            image: AppIcons.image(symbol: "macwindow.on.rectangle", label: L("Open in a Separate Window"))!,
            target: self, action: #selector(popOutClicked))
        popOut.toolTip = L("Open in a Separate Window")
        popOut.isHidden = onPopOut == nil
        popOutButton = popOut
        let resolve = NSButton(title: L("Save & Mark Resolved"), target: self, action: #selector(saveAndResolve))
        // ⌘↩ は handleKeyEquivalent で（ボタンに付けると、埋め込みでは Working Copy の Commit の ⌘↩ と取り合う）。
        resolve.toolTip = L("Save and mark as resolved (⌘↩).")
        for b in [previousButton, nextButton, magicButton, popOut, resolve] {
            b.bezelStyle = .push
            b.controlSize = .small
        }
        position.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        // 狭い窓でも読める（「残り 1 / 3 件」が先に詰められて消えないように）。ボタンより先に縮めない。
        position.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        let bar = NSStackView(
            views: [position, previousButton, nextButton, magicButton, note, NSView(), moreButton, popOut, viewOptions, resolve])
        // Settings > AI で CLI を選び直したら、… の項目を作り直す。
        NotificationCenter.default.addObserver(
            self, selector: #selector(assistantChanged), name: .assistantChanged, object: nil)
        // 配色テーマを変えたら、コンフリクトの色を塗り直す。
        NotificationCenter.default.addObserver(self, selector: #selector(themeChanged), name: .syntaxThemeChanged, object: nil)
        // Wrap Long Lines（⌥Z・差分の帯のボタン）を切り替えたら、欄を折り返す・やめる。
        NotificationCenter.default.addObserver(self, selector: #selector(wrapSettingChanged), name: .diffWrapLinesChanged, object: nil)
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        // 文が長くてもボタンを押し出さないよう、メモの方を切り詰める。
        note.lineBreakMode = .byTruncatingTail
        note.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        barStack = bar

        let root = MergeLayoutView(bar: bar, banner: sides.markers == 0 ? withoutMarkersBanner() : nil)
        root.onLayout = { [weak self] in
            self?.layoutColumns()
            self?.fitBar()
        }
        root.onKeyEquivalent = { [weak self] event in self?.handleKeyEquivalent(event) ?? false }
        root.frame = NSRect(x: 0, y: 0, width: 1200, height: 700)
        for v in [basePane].compactMap({ $0 }) + panes + [leftBand, rightBand] { root.addSubview(v) }
        basePane?.isHidden = true
        view = root
        layoutColumns()

        result.delegate = self
        for text in [current, incoming, base] { text.delegate = self }
        originals = initialRegions.enumerated().map { j, c in (c.current, c.incoming, Self.regionText(sides.base, j)) }
        blocks = initialRegions.map { c in
            let lines = MergeResultText.splitLines(sides.result)
            return c.lines.count == 2 && c.lines[1] <= lines.count ? lines[c.lines[0]..<c.lines[1]].joined() : ""
        }
        result.textStorage?.setAttributedString(MergeResultText.build(
            file: sides.result, conflicts: initialRegions.map(\.lines), message: placeholderMessage, attributes: plainAttributes))
        result.typingAttributes = plainAttributes
        result.undoManager?.removeAllActions()
        current.string = sides.current?.text ?? ""
        incoming.string = sides.incoming?.text ?? ""
        base.string = sides.base?.text ?? ""
        refresh()
        for text in [current, incoming, base, result] { colorSyntax(text) }
    }

    /// 欄 `side` の、コンフリクト j の行の中身。
    private static func regionText(_ side: MergeSides.Side?, _ j: Int) -> String? {
        guard let side, j < side.regions.count, side.regions[j].count == 2 else { return nil }
        let lines = MergeResultText.splitLines(side.text)
        let r = side.regions[j]
        return lines[min(r[0], lines.count)..<min(r[1], lines.count)].joined()
    }

    /// 開いたときの自動の解決はもう済んだ（読み直したエディタでは、Undo で戻したものをまた解かない）。
    var autoApplied = false

    override func viewDidAppear() {
        super.viewDidAppear()
        // 開いたときに、間違えようのないコンフリクト（両側が同じ、片側だけが変えた）を解いておく（設定で切れる）。
        // Undo はウィンドウに入ってからでないと効かないので、最初に出たときにする。
        guard !autoApplied else { return }
        autoApplied = true
        guard Settings.autoMagicMerge else { return }
        applyMagic(safe: true) { [weak self] solved in
            guard let self, solved > 0 else { return }
            colorSyntax(result)
            note.stringValue = L("Resolved %ld when opened (⌘Z to undo).", solved)
            refitBar()
        }
    }

    /// 欄を左から Base（出すとき）・Current・帯・Result・帯・Incoming に並べる。帯は幅を固定し、残りを等分する。
    private func layoutColumns() {
        // 組み立てている途中（`view` を入れる前）に呼ばれたら何もしない（`view` を読むと組み立て直しになる）。
        guard let root = viewIfLoaded as? MergeLayoutView else { return }
        let area = root.contentArea
        // 折り返すときは、幅が変わると行の位置も変わる。Result の一番上の行を覚えておき、欄の幅が変わったら
        // （`textWidthChanged`。幅は後の配置で決まる）その行を残し、ほかの欄はそれに揃え直す。
        if wrapsLines { holdTop(topLine(of: result)) }
        let bandWidth: CGFloat = 40
        let showBase = basePane.map { !$0.isHidden } ?? false
        let columns: [NSView] = (showBase ? [basePane!] : []) + panes
        let gaps = CGFloat(columns.count - 1)
        let width = max(0, (area.width - bandWidth * 2 - (showBase ? 1 : 0)) / CGFloat(columns.count))
        var x = area.minX
        for (i, column) in columns.enumerated() {
            column.frame = NSRect(x: x, y: area.minY, width: width, height: area.height)
            x += width
            if column === panes[0] {
                leftBand.frame = NSRect(x: x, y: area.minY, width: bandWidth, height: area.height - Self.labelHeight)
                x += bandWidth
            } else if column === panes[1] {
                rightBand.frame = NSRect(x: x, y: area.minY, width: bandWidth, height: area.height - Self.labelHeight)
                x += bandWidth
            } else if i < Int(gaps) {
                x += 1
            }
        }
        leftBand.needsDisplay = true
        rightBand.needsDisplay = true
    }

    @objc private func toggleBase() {
        let show = basePane?.isHidden ?? false
        basePane?.isHidden = !show
        layoutColumns()
        rebuildMoreMenu()
        // 隠している間は揃えていないので、出したら Result に揃える。
        if show { syncScroll(from: result) }
    }

    /// Wrap Long Lines を切り替えた: 欄を折り返し直し、Result の一番上の行を同じ位置に残す。
    @objc private func wrapSettingChanged() {
        let on = Settings.wrapDiffLines
        guard on != wrapsLines, isViewLoaded else { return }
        let anchor = topLine(of: result)
        holdTop(anchor)
        wrapsLines = on
        for text in [current, incoming, base, result] { Self.setWraps(text, on) }
        keepTop(anchor)
    }

    /// 幅を変えている間に残す、Result の一番上の行（この回の配置が済んだら捨てる）。
    private var heldTop: CGFloat?

    private func holdTop(_ line: CGFloat) {
        guard heldTop == nil else { return }
        heldTop = line
        DispatchQueue.main.async { [weak self] in self?.heldTop = nil }
    }

    /// 幅が変わるたびに並べ直してよい時間（前に並べ直したときにこれより長くかかった欄は、幅が落ち着いてから
    /// 並べ直す。差分の折り返しと同じ）。
    private static let syncRewrapBudget: CFTimeInterval = 0.004
    /// 欄ごとの、最後に並べ直したときにかかった時間。
    private var rewrapCost: [ObjectIdentifier: CFTimeInterval] = [:]
    private var pendingRewrap: DispatchWorkItem?
    /// 並べ直しを待っている間に残す、Result の一番上の行。
    private var pendingRewrapTop: CGFloat?
    /// 並べ直しにかかった時間（`--measure-merge-scroll`）。
    private var rewrapTimes: [CFTimeInterval] = []

    /// 欄の幅が変わった（折り返すときは並べ直しになる）。軽ければすぐ並べ直して一番上の行を残し、重ければ幅が
    /// 落ち着くまで待つ（その間は前の幅で並べたまま）。
    private func textWidthChanged(_ text: MergeTextView) {
        guard wrapsLines, let layout = text.layoutManager, let container = text.textContainer,
              abs(container.containerSize.width - (text.bounds.width - 2 * text.textContainerInset.width)) >= 1
        else { return }
        // まだ並べていなければ、幅を変えるだけ（並べるのは表示するときで、どのみちかかる）。
        if layout.firstUnlaidCharacterIndex() == 0 {
            Self.applyWrapWidth(text)
            return
        }
        // 並べ直したことがなければ、文字数から見積もる（1 文字 0.5 µs ほど）。
        let length = (text.string as NSString).length
        let cost = rewrapCost[ObjectIdentifier(text)] ?? Double(length) * 0.5e-6
        if pendingRewrap == nil, cost <= Self.syncRewrapBudget {
            rewrap([text])
            if let heldTop { keepTop(heldTop) }
            return
        }
        if pendingRewrapTop == nil { pendingRewrapTop = heldTop ?? topLine(of: result) }
        pendingRewrap?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            pendingRewrap = nil
            let top = pendingRewrapTop
            pendingRewrapTop = nil
            guard wrapsLines else { return }
            rewrap([current, incoming, base, result])
            if let top { keepTop(top) }
        }
        pendingRewrap = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// `texts` を今の幅で並べ直し、かかった時間を覚える。
    private func rewrap(_ texts: [MergeTextView]) {
        for text in texts {
            guard let layout = text.layoutManager, let container = text.textContainer else { continue }
            let start = CACurrentMediaTime()
            // 幅が変わらなければ並べ直さない（かかった時間も覚えない）。
            guard Self.applyWrapWidth(text) else { continue }
            layout.ensureLayout(for: container)
            let cost = CACurrentMediaTime() - start
            rewrapCost[ObjectIdentifier(text)] = cost
            if measurement != nil { rewrapTimes.append(cost) }
        }
    }

    /// Result の一番上を `line` 行目（端数はその行の中の割合）にし、ほかの欄を揃える。
    private func keepTop(_ line: CGFloat) {
        syncing = true
        scroll(result, toY: top(ofFractionalLine: line, in: result))
        syncing = false
        syncScroll(from: result)
        leftBand.needsDisplay = true
        rightBand.needsDisplay = true
    }

    @objc private func popOutClicked() { onPopOut?() }

    // MARK: - 行の位置

    /// 1 行の高さ（文章の外の、ない行の位置を見積もるときだけ使う）。
    private lazy var lineHeight: CGFloat = {
        result.layoutManager?.defaultLineHeight(for: result.font ?? .monospacedSystemFont(ofSize: 12, weight: .regular)) ?? 15
    }()

    @objc private func textStorageEdited(_ notification: Notification) {
        guard let storage = notification.object as? NSTextStorage,
              let text = [result, current, incoming, base].first(where: { $0.textStorage === storage }) else { return }
        lineStartsCache[ObjectIdentifier(text)] = nil
        if text === result { regionsCache = nil }
    }

    /// `text` の各行の先頭の位置（`lineStarts`）。
    private func lineStarts(of text: NSTextView) -> [Int] {
        let key = ObjectIdentifier(text)
        if let starts = lineStartsCache[key] { return starts }
        let starts = Self.lineStarts(text.string)
        lineStartsCache[key] = starts
        return starts
    }

    /// `text` の `line` 行目の上端の、文字の欄の中の y（上の余白を含む）。折り返すと行の高さが揃わないので、並べた
    /// 行の位置から求める。`line` が文章の外なら、1 行の高さで見積もる。
    private func top(ofLine line: Int, in text: NSTextView) -> CGFloat {
        let inset = text.textContainerInset.height
        guard let layout = text.layoutManager else { return CGFloat(line) * lineHeight + inset }
        let starts = lineStarts(of: text)
        let last = starts.count - 1
        if line < 0 { return inset + CGFloat(line) * lineHeight }
        if line > last { return top(ofLine: last, in: text) + CGFloat(line - last) * lineHeight }
        let length = starts[last]
        let location = starts[line]
        if location < length {
            let glyph = layout.glyphIndexForCharacter(at: location)
            return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: false).minY + inset
        }
        // 文章の終わり（改行で終われば、その後の空の行の上端）: 最後の文字の行の下端（全体を並べずに済む）。
        guard length > 0 else { return inset }
        let glyph = layout.glyphIndexForCharacter(at: length - 1)
        return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: false).maxY + inset
    }

    /// 端数のある行（`line` 行目の上端から、その行の高さの割合だけ下）の、文字の欄の中の y。
    private func top(ofFractionalLine line: CGFloat, in text: NSTextView) -> CGFloat {
        let whole = Int(line.rounded(.down))
        let y0 = top(ofLine: whole, in: text)
        let fraction = line - CGFloat(whole)
        guard fraction > 0 else { return y0 }
        return y0 + fraction * (top(ofLine: whole + 1, in: text) - y0)
    }

    /// 文字の欄の中の `y` にある行（端数はその行の中の割合。`top(ofLine:)` の逆）。
    private func line(atY y: CGFloat, in text: NSTextView) -> CGFloat {
        let last = lineStarts(of: text).count - 1
        let first = top(ofLine: 0, in: text)
        if y < first { return (y - first) / lineHeight }
        // 上端が y 以下の最後の行を探す。
        var lo = 0, hi = last
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if top(ofLine: mid, in: text) <= y { lo = mid } else { hi = mid - 1 }
        }
        let y0 = top(ofLine: lo, in: text)
        if lo == last { return CGFloat(lo) + (y - y0) / lineHeight }
        let height = top(ofLine: lo + 1, in: text) - y0
        return CGFloat(lo) + (height > 0 ? min(1, (y - y0) / height) : 0)
    }

    /// `text` の見えている一番上の行。
    private func topLine(of text: NSTextView) -> CGFloat {
        line(atY: text.enclosingScrollView?.contentView.bounds.origin.y ?? 0, in: text)
    }

    /// `text` の `line` 行目の上端の、帯の座標（欄の文字の領域の上端からの距離。見えている範囲の外なら外の値）。
    fileprivate func y(ofLine line: Int, in text: NSTextView) -> CGFloat {
        let scrolled = text.enclosingScrollView?.contentView.bounds.origin.y ?? 0
        return top(ofLine: line, in: text) - scrolled
    }

    /// 今の Result の中のコンフリクト。
    private var regions: [MergeResultText.Region] {
        if let regionsCache { return regionsCache }
        let found = result.textStorage.map(MergeResultText.regions) ?? []
        regionsCache = found
        return found
    }

    /// Result の文字の範囲の行範囲。
    private func lines(of range: NSRange) -> Range<Int> {
        let starts = lineStarts(of: result)
        let first = (starts.lastIndex { $0 <= range.location } ?? 0)
        let end = NSMaxRange(range)
        let last = (starts.firstIndex { $0 >= end } ?? starts.count - 1)
        return first..<max(first + 1, last)
    }

    /// 帯に描くもの: 左右の欄のコンフリクトの行範囲と、Result のその行範囲、選んでいるか、その側を入れているか
    /// （入れていれば、何番目か）。
    fileprivate func bandRegions(_ side: ConflictBand.Side) -> [ConflictBand.Region] {
        let sideRegions = (side == .ours ? sides.current : sides.incoming)?.regions ?? []
        let source: MergePick.Source = side == .ours ? .ours : .theirs
        return regions.compactMap { r in
            let j = r.conflict
            guard j < sideRegions.count, sideRegions[j].count == 2 else { return nil }
            return ConflictBand.Region(
                side: sideRegions[j][0]..<sideRegions[j][1], result: lines(of: r.range), selected: j == selected,
                conflict: j, order: r.sides.firstIndex(of: source))
        }
    }

    fileprivate func sideText(_ side: ConflictBand.Side) -> NSTextView { side == .ours ? current : incoming }
    fileprivate var resultText: NSTextView { result }

    /// Result の行 `line` に当たる、`side` の欄の行（コンフリクトの位置で区切って、間は比例で割り当てる）。
    private func map(_ line: CGFloat, from: [Int], to: [Int]) -> CGFloat {
        // 区切り: (0, 0) と、各コンフリクトの始まり・終わり。
        guard from.count == to.count, !from.isEmpty else { return line }
        if line <= CGFloat(from[0]) { return line - CGFloat(from[0]) + CGFloat(to[0]) }
        for k in 1..<from.count where line <= CGFloat(from[k]) {
            let (f0, f1, t0, t1) = (CGFloat(from[k - 1]), CGFloat(from[k]), CGFloat(to[k - 1]), CGFloat(to[k]))
            return f1 == f0 ? t1 : t0 + (line - f0) * (t1 - t0) / (f1 - f0)
        }
        return line - CGFloat(from.last!) + CGFloat(to.last!)
    }

    /// Result と `side` の欄の、対応する行の区切り（Result の行, 欄の行）。
    private func anchors(_ side: MergeSides.Side?) -> (result: [Int], side: [Int]) {
        var r = [0], s = [0]
        guard let sideRegions = side?.regions else { return (r, s) }
        for region in regions {
            let j = region.conflict
            guard j < sideRegions.count, sideRegions[j].count == 2 else { continue }
            let lines = lines(of: region.range)
            // 前の区切りより後ろのものだけ（順が入れ替わった対応は使わない）。
            guard lines.lowerBound >= r.last!, sideRegions[j][0] >= s.last! else { continue }
            r += [lines.lowerBound, lines.upperBound]
            s += [sideRegions[j][0], sideRegions[j][1]]
        }
        return (r, s)
    }

    /// どれかの欄をスクロールしたら、ほかの欄の一番上の行を揃える。
    @objc private func scrolled(_ notification: Notification) {
        leftBand.needsDisplay = true
        rightBand.needsDisplay = true
        guard !syncing, let clip = notification.object as? NSClipView,
              let source = [result, current, incoming, base].first(where: { $0.enclosingScrollView?.contentView === clip })
        else { return }
        syncScroll(from: source)
    }

    /// `source` の一番上の行に、ほかの欄の一番上の行を揃える。
    private func syncScroll(from source: NSTextView) {
        guard !syncing else { return }
        syncing = true
        defer { syncing = false }
        let topLine = topLine(of: source)
        // 一度 Result の行に直してから、ほかの欄の行にする。
        let pairs: [(NSTextView, MergeSides.Side?)] = [(current, sides.current), (incoming, sides.incoming), (base, sides.base)]
        let resultLine: CGFloat
        if source === result {
            resultLine = topLine
        } else if let side = pairs.first(where: { $0.0 === source })?.1 {
            let a = anchors(side)
            resultLine = map(topLine, from: a.side, to: a.result)
        } else {
            return
        }
        for (text, side) in pairs where text !== source {
            // 隠している Base は揃えない（出したときに、次のスクロールで揃う）。
            if text === base, basePane?.isHidden ?? true { continue }
            let a = anchors(side)
            scroll(text, toY: top(ofFractionalLine: map(resultLine, from: a.result, to: a.side), in: text))
        }
        if source !== result { scroll(result, toY: top(ofFractionalLine: resultLine, in: result)) }
    }

    private func scroll(_ text: NSTextView, toY y: CGFloat) {
        guard let scrollView = text.enclosingScrollView else { return }
        let clip = scrollView.contentView
        let maxY = max(0, text.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(max(0, y), maxY)))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: - コンフリクト

    @objc private func themeChanged() {
        guard isViewLoaded else { return }
        refresh()
    }

    /// 未解決のコンフリクトの数。
    private var unresolvedCount: Int { regions.filter(\.unresolved).count }

    private func refresh() {
        let all = regions
        let left = all.filter(\.unresolved).count
        position.stringValue = originals.isEmpty
            ? L("No conflicts") : left == 0 ? L("✓ All resolved") : L("%ld of %ld left", left, originals.count)
        for b in [previousButton, nextButton] { b.isEnabled = !all.isEmpty }
        magicButton.isEnabled = left > 0
        // 左右の欄: 入れた側は濃く、まだのものは薄く、もう Result にないものはさらに薄く。
        let live = Set(all.map(\.conflict))
        let taken = { (source: MergePick.Source) in Set(all.filter { $0.sides.contains(source) }.map(\.conflict)) }
        let colors = SyntaxColors.diff
        func hue(_ kind: DiffColor) -> NSColor { colors[kind] ?? kind.standard }
        highlight(current, regions: sides.current?.regions ?? [], live: live, taken: taken(.ours), color: hue(.current))
        highlight(incoming, regions: sides.incoming?.regions ?? [], live: live, taken: taken(.theirs), color: hue(.incoming))
        highlight(base, regions: sides.base?.regions ?? [], live: live, taken: taken(.base), color: hue(.base))
        // Result: 入れた行を出どころの色で薄く塗る（印と順番は `resultDecorations`）。
        if let layout = result.layoutManager {
            let whole = NSRange(location: 0, length: (result.string as NSString).length)
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: whole)
            for region in all {
                for group in region.groups {
                    layout.addTemporaryAttribute(
                        .backgroundColor, value: sourceColor(group.source).withAlphaComponent(region.conflict == selected ? 0.16 : 0.08),
                        forCharacterRange: group.range)
                }
            }
        }
        // 置き場の枠: 選んでいるものを濃く。
        result.textStorage?.enumerateAttribute(.attachment, in: NSRange(location: 0, length: result.textStorage?.length ?? 0)) { value, range, _ in
            guard let cell = (value as? NSTextAttachment)?.attachmentCell as? ConflictPlaceholderCell else { return }
            let chosen = cell.conflict == selected
            if cell.isChosen != chosen {
                cell.isChosen = chosen
                result.layoutManager?.invalidateDisplay(forCharacterRange: range)
            }
        }
        result.needsDisplay = true
        leftBand.needsDisplay = true
        rightBand.needsDisplay = true
    }

    private func sourceColor(_ source: MergePick.Source) -> NSColor {
        switch source {
        case .ours: Self.color(.ours)
        case .theirs: Self.color(.theirs)
        case .base: SyntaxColors.diff[.base] ?? DiffColor.base.standard
        case .auto, .ai: .systemGray
        }
    }

    /// Result の左の余白に描く印: 入れた行の出どころの色の線と、2 つ以上入れたときの順番。
    private func resultDecorations() -> [MergeTextView.Decoration] {
        guard let layout = result.layoutManager, let container = result.textContainer else { return [] }
        var out: [MergeTextView.Decoration] = []
        for region in regions {
            let numbered = region.groups.count > 1
            for (n, group) in region.groups.enumerated() {
                let glyphs = layout.glyphRange(forCharacterRange: group.range, actualCharacterRange: nil)
                var rect = layout.boundingRect(forGlyphRange: glyphs, in: container)
                rect.origin.y += result.textContainerInset.height
                out.append(.init(y: rect.minY, height: rect.height, color: sourceColor(group.source), number: numbered ? n + 1 : nil))
            }
        }
        return out
    }

    private func highlight(_ text: NSTextView, regions: [[Int]], live: Set<Int>, taken: Set<Int>, color: NSColor) {
        guard let layout = text.layoutManager else { return }
        let whole = NSRange(location: 0, length: (text.string as NSString).length)
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: whole)
        let starts = lineStarts(of: text)
        for (j, r) in regions.enumerated() where r.count == 2 {
            let alpha: CGFloat = taken.contains(j) ? (j == selected ? 0.4 : 0.3) : live.contains(j) ? (j == selected ? 0.22 : 0.12) : 0.05
            layout.addTemporaryAttribute(
                .backgroundColor, value: color.withAlphaComponent(alpha),
                forCharacterRange: Self.characterRange(lines: r[0]..<r[1], starts: starts))
        }
    }

    /// 欄ごとの、色付けを頼んだ回数（古い結果を捨てるため）。
    private var syntaxGeneration: [ObjectIdentifier: Int] = [:]

    /// 構文の色を、文字の一時的な属性として付ける（中身や取り消しの履歴は変えない）。解析は裏で行う。
    private func colorSyntax(_ text: NSTextView) {
        let key = ObjectIdentifier(text)
        let generation = (syntaxGeneration[key] ?? 0) + 1
        syntaxGeneration[key] = generation
        let string = text.string, path = self.path
        Task {
            let spans = await Task.detached(priority: .utility) { SyntaxSpans.highlight(path: path, text: string) }.value
            // 解析している間に書き換わっていたら、次の色付けに任せる。
            guard let spans, syntaxGeneration[key] == generation, let layout = text.layoutManager else { return }
            let length = (text.string as NSString).length
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: NSRange(location: 0, length: length))
            let palette = SyntaxColors.palette
            spans.withSpans { spans in
                for span in spans where Int(span.end) <= length {
                    layout.addTemporaryAttribute(
                        .foregroundColor, value: palette[Int(span.kind) & 15],
                        forCharacterRange: NSRange(location: Int(span.start), length: Int(span.end - span.start)))
                }
            }
        }
    }

    /// 各行の先頭の位置（UTF-16）。最後に文章の長さを足す。
    private static func lineStarts(_ string: String) -> [Int] {
        var starts = [0]
        let s = string as NSString
        var i = 0
        while i < s.length {
            if s.character(at: i) == 0x0A { starts.append(i + 1) }
            i += 1
        }
        if starts.last != s.length { starts.append(s.length) }
        return starts
    }

    private static func characterRange(lines: Range<Int>, starts: [Int]) -> NSRange {
        let start = starts[min(lines.lowerBound, starts.count - 1)]
        let end = starts[min(lines.upperBound, starts.count - 1)]
        return NSRange(location: start, length: max(0, end - start))
    }

    /// 選んだコンフリクトが Result の上から 3 分の 1 あたりに来るようにスクロールする（ほかの欄は揃う）。
    private func reveal() {
        guard let region = regions.first(where: { $0.conflict == selected }),
              let clip = result.enclosingScrollView?.contentView else { return }
        scroll(result, toY: top(ofLine: lines(of: region.range).lowerBound, in: result) - clip.bounds.height / 3)
    }

    @objc private func assistantChanged() {
        rebuildMoreMenu()
        refitBar()
    }

    /// … の項目（AI・Base・保存）。
    private func rebuildMoreMenu() {
        guard let menu = moreButton.menu else { return }
        menu.removeAllItems()
        // 引き下げのボタンは、最初の項目を題にする。
        let title = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        title.image = AppIcons.image(symbol: "ellipsis.circle", label: L("More"))
        menu.addItem(title)
        if Assistant.isConfigured {
            menu.addItem(withTitle: L("Resolve with AI"), action: #selector(aiResolve), keyEquivalent: "").target = self
            menu.addItem(withTitle: L("Explain with AI"), action: #selector(aiExplain), keyEquivalent: "").target = self
            menu.addItem(.separator())
        }
        if sides.base != nil {
            menu.addItem(withTitle: L("Use Base for This Conflict"), action: #selector(useBase), keyEquivalent: "").target = self
            let column = menu.addItem(withTitle: L("Show Base Column"), action: #selector(toggleBase), keyEquivalent: "")
            column.target = self
            column.state = basePane?.isHidden == false ? .on : .off
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: L("Save"), action: #selector(saveOnly), keyEquivalent: "").target = self
    }

    /// 帯の幅が足りなければ、押し潰さずに後回しのものから隠す（残りの数・∧ ∨・… ・Save & Mark Resolved は残す。
    /// 知らせは先に切り詰まるので、幅に数えるのは少しだけ）。
    private func fitBar() {
        // 帯の幅は制約で後から決まるので、エディタの幅で見る（帯と同じ幅になる）。
        guard let bar = barStack, let width = viewIfLoaded?.bounds.width, width != fittedWidth else { return }
        fittedWidth = width
        var wanted: [(NSView, Bool)] = []
        if let popOutButton { wanted.append((popOutButton, onPopOut != nil)) }
        wanted += [(magicButton, true)]
        for (view, show) in wanted { view.isHidden = !show }
        // 要る幅は足し上げる（`fittingSize` は知らせの全文を数える。知らせはいつ出ても切り詰まるので、少しだけ数える）。
        func needed() -> CGFloat {
            let shown = bar.arrangedSubviews.filter { !$0.isHidden && !($0 === note && note.stringValue.isEmpty) }
            let widths = shown.map { $0 === note ? 40 : max(0, $0.intrinsicContentSize.width) }
            return widths.reduce(0, +) + bar.spacing * CGFloat(max(0, shown.count - 1)) + bar.edgeInsets.left + bar.edgeInsets.right
        }
        for (view, show) in wanted where show && needed() > width {
            view.isHidden = true
        }
    }

    /// 帯に出すものが変わった: 幅に合わせ直す。
    private func refitBar() {
        fittedWidth = -1
        fitBar()
    }

    /// エディタを操作しているか: フォーカスがエディタの中にある（別ウィンドウなら、その窓にいる）。エディタの近道は
    /// このときだけ効かせる（埋め込みでは、ほかの欄の近道やメニューの ⌥⌘↑↓ を奪わない）。
    var hasFocus: Bool {
        guard let window = view.window else { return false }
        if window.contentViewController === self { return true }
        guard let responder = window.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: view)
    }

    /// エディタの近道: ⌥⌘↑・⌥⌘↓ で前・次のコンフリクト、⌥⌘←・⌥⌘→ で選んだコンフリクトに左・右の側を入れる
    /// （入れてあれば外す）、⌘↩ で保存して解決済みに。
    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard hasFocus else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard let key = event.charactersIgnoringModifiers?.unicodeScalars.first else { return false }
        switch (modifiers, Int(key.value)) {
        case ([.command, .option], NSUpArrowFunctionKey): selectPrevious()
        case ([.command, .option], NSDownArrowFunctionKey): selectNext()
        case ([.command, .option], NSLeftArrowFunctionKey): toggle(selected, .ours)
        case ([.command, .option], NSRightArrowFunctionKey): toggle(selected, .theirs)
        case (.command, 0x0d), (.command, 0x03): saveAndResolve()
        default: return false
        }
        return true
    }

    @objc func selectPrevious() { move(by: -1) }
    @objc func selectNext() { move(by: 1) }

    /// 前後のコンフリクトへ（まだ解いていないものを先に回る。すべて解いたら、解いたものを順に）。
    private func move(by step: Int) {
        let all = regions
        guard !all.isEmpty else { return }
        let pool = all.contains(where: \.unresolved) ? all.filter(\.unresolved) : all
        let at = all.firstIndex { $0.conflict == selected } ?? -1
        let positions = pool.compactMap { r in all.firstIndex { $0.conflict == r.conflict } }
        let next = step > 0
            ? positions.first { $0 > at } ?? positions.first!
            : positions.last { $0 < at } ?? positions.last!
        selected = all[next].conflict
        refresh()
        reveal()
    }

    /// 帯の丸を押した。
    fileprivate func toggleFromBand(_ conflict: Int, side: ConflictBand.Side) {
        toggle(conflict, side == .ours ? .ours : .theirs)
    }

    /// コンフリクト `conflict` に、`source` の側を入れる（入れてあれば外す）。入れるときは、今入っている行の下に
    /// 足す。何も入っていなければ置き場に戻す。
    private func toggle(_ conflict: Int, _ source: MergePick.Source) {
        guard let region = regions.first(where: { $0.conflict == conflict }) else { return NSSound.beep() }
        var picks = region.sides
        if let at = picks.firstIndex(of: source) { picks.remove(at: at) } else { picks.append(source) }
        put(conflict, picks: picks, action: picks.contains(source) ? L("Take Side") : L("Remove Side"))
    }

    /// コンフリクト `conflict` を、`picks` の側をこの順に入れた形にする（空なら未解決の置き場）。Undo できる。
    fileprivate func put(_ conflict: Int, picks: [MergePick.Source], action: String) {
        guard let region = regions.first(where: { $0.conflict == conflict }), conflict < originals.count else { return }
        let o = originals[conflict]
        let replacement = NSMutableAttributedString()
        if picks.isEmpty {
            replacement.append(MergeResultText.placeholder(conflict: conflict, message: placeholderMessage, attributes: plainAttributes))
        }
        for source in picks {
            let text = source == .ours ? o.current : source == .theirs ? o.incoming : o.base ?? ""
            replacement.append(MergeResultText.pick(
                text, conflict: conflict, source: source, emptyLabel: L("(no lines from this side)"), attributes: plainAttributes))
        }
        selected = conflict
        replace(region.range, with: replacement, action: action)
        colorSyntax(result)
    }

    /// Result の `range` を `replacement` にする（Undo できる。属性ごと戻る）。
    private func replace(_ range: NSRange, with replacement: NSAttributedString, action: String) {
        guard let storage = result.textStorage,
              result.shouldChangeText(in: range, replacementString: replacement.string) else { return }
        storage.replaceCharacters(in: range, with: replacement)
        result.didChangeText()
        result.undoManager?.setActionName(action)
        result.typingAttributes = plainAttributes
    }

    @objc private func useBase() {
        put(selected, picks: [.base], action: L("Use Base"))
    }

    /// ✨ Magic Merge: 決まった規則で解けるコンフリクトをまとめて解く（Undo で 1 つずつ戻せる）。
    @objc private func magicMerge() {
        applyMagic(safe: false) { [weak self] solved in
            guard let self else { return }
            note.stringValue = solved == 0 ? L("Nothing to resolve") : L("Resolved %ld (⌘Z undoes them one at a time).", solved)
            refitBar()
        }
    }

    /// Magic Merge を、未解決のコンフリクト 1 つずつにかける（それぞれ別の Undo にする）。`safe` なら、間違えようの
    /// ない規則（両側が同じ、片側だけが変えた）だけ。計算は裏で（コンフリクトのマーカーの行だけを送る）。解いた数を
    /// `done` に渡す。
    private func applyMagic(safe: Bool, done: @escaping (Int) -> Void) {
        nonisolated struct Info: Decodable { let text: String; let resolved: Int }
        let markerBlocks = blocks, repository = self.repository
        let targets = regions.filter(\.unresolved).map(\.conflict).filter { $0 < markerBlocks.count }
        Task { [weak self] in
            let solved: [(Int, String)] = await Task.detached(priority: .userInitiated) {
                targets.compactMap { j in
                    guard let json = try? Repository.json(["op": "magicMerge", "text": markerBlocks[j], "safe": safe, "index": 0]),
                          let info = try? repository.info(json: json, as: Info.self), info.resolved > 0 else { return nil }
                    return (j, info.text)
                }
            }.value
            guard let self, let undo = result.undoManager else { return done(0) }
            let wasGrouping = undo.groupsByEvent
            undo.groupsByEvent = false
            defer { undo.groupsByEvent = wasGrouping }
            var count = 0
            for (j, text) in solved {
                // 裏で計算している間に、手で解いたものは残す。
                guard let region = regions.first(where: { $0.conflict == j }), region.unresolved else { continue }
                undo.beginUndoGrouping()
                replace(region.range, with: MergeResultText.pick(
                    text, conflict: j, source: .auto, emptyLabel: L("(no lines)"), attributes: plainAttributes),
                    action: safe ? L("Magic Merge (on open)") : "Magic Merge")
                undo.endUndoGrouping()
                count += 1
            }
            if count > 0 {
                colorSyntax(result)
                if !safe { reveal() }
            }
            done(count)
        }
    }

    // MARK: - ドラッグ

    /// 運ぶもの: `出どころの欄|側|コンフリクトの番号`（欄は `side` か `result`）。
    private static func payload(from: String, _ source: MergePick.Source, _ conflict: Int) -> String {
        "\(from)|\(source.rawValue)|\(conflict)"
    }

    private static func parse(_ payload: String) -> (from: String, source: MergePick.Source, conflict: Int)? {
        let parts = payload.split(separator: "|").map(String.init)
        guard parts.count == 3, let source = MergePick.Source(rawValue: parts[1]), let conflict = Int(parts[2]) else { return nil }
        return (parts[0], source, conflict)
    }

    /// 左右の欄のコンフリクトを Result へ、Result の入れたまとまりを Result の中か欄へドラッグできるようにする。
    private func setUpDragging() {
        for (text, source) in [(current, MergePick.Source.ours), (incoming, .theirs)] {
            text.registerForDraggedTypes([MergeTextView.dragType])
            // 欄のコンフリクトの行の上から、その側を運ぶ。
            text.dragPayload = { [weak self, unowned text] point in
                guard let self, let j = sideConflict(at: point, in: text), regions.contains(where: { $0.conflict == j }) else { return nil }
                return Self.payload(from: "side", source, j)
            }
            // Result から運んだ、この側のまとまりを落とすと外す。
            text.dropTarget = { [weak self, unowned text] payload, point in
                guard let self, let drag = Self.parse(payload), drag.from == "result", drag.source == source,
                      sideConflict(at: point, in: text) == drag.conflict else { return nil }
                return MergeDropIndicator(frame: sideFrame(drag.conflict, in: text), color: Self.color(source == .ours ? .ours : .theirs),
                                          label: "")
            }
            text.onDrop = { [weak self] payload, _ in
                guard let self, let drag = Self.parse(payload),
                      let region = regions.first(where: { $0.conflict == drag.conflict }), region.sides.contains(drag.source) else { return false }
                put(drag.conflict, picks: region.sides.filter { $0 != drag.source }, action: L("Remove Side"))
                return true
            }
        }
        result.registerForDraggedTypes([MergeTextView.dragType])
        // Result の左の余白（色の印）から、入れたまとまりを運ぶ。
        result.dragPayload = { [weak self] point in
            guard let self, point.x < result.textContainerInset.width,
                  let (region, group) = group(at: point), group.source == .ours || group.source == .theirs else { return nil }
            return Self.payload(from: "result", group.source, region.conflict)
        }
        result.dropTarget = { [weak self] payload, point in
            guard let self, let drag = Self.parse(payload),
                  let region = regions.first(where: { $0.conflict == drag.conflict }) else { return nil }
            let color = Self.color(drag.source == .ours ? .ours : .theirs)
            let name = sideName(drag.source == .ours ? .ours : .theirs)
            // 未解決の枠には、上も下もない。
            if region.unresolved {
                guard let frame = resultFrame(region.range), frame.insetBy(dx: 0, dy: -24).contains(point) else { return nil }
                return MergeDropIndicator(frame: frame.insetBy(dx: -2, dy: 1), color: color, label: "")
            }
            guard let (at, y) = insertion(in: region, at: point, moving: drag.source) else { return nil }
            let others = region.sides.filter { $0 != drag.source }.count
            let label = at == 0 ? L("%@ goes above", name) : at >= others ? L("%@ goes below", name) : L("%@ goes between", name)
            return MergeDropIndicator(y: y, color: color, label: label)
        }
        result.onDrop = { [weak self] payload, point in
            guard let self, let drag = Self.parse(payload),
                  let region = regions.first(where: { $0.conflict == drag.conflict }) else { return false }
            var picks = region.sides.filter { $0 != drag.source }
            let at = region.unresolved ? 0 : insertion(in: region, at: point, moving: drag.source)?.index ?? picks.count
            picks.insert(drag.source, at: min(at, picks.count))
            if picks == region.sides { return true }
            put(drag.conflict, picks: picks, action: drag.from == "result" ? L("Reorder Sides") : L("Take Side"))
            return true
        }
    }

    /// 左右の欄の `point` の行が、どのコンフリクトか。
    private func sideConflict(at point: NSPoint, in text: NSTextView) -> Int? {
        let line = Int(self.line(atY: point.y, in: text).rounded(.down))
        let side = text === current ? sides.current : sides.incoming
        return side?.regions.firstIndex { $0.count == 2 && $0[0] <= line && line < max($0[1], $0[0] + 1) }
    }

    /// 左右の欄のコンフリクト j の枠（文字の欄の座標）。
    private func sideFrame(_ j: Int, in text: NSTextView) -> NSRect? {
        let side = text === current ? sides.current : sides.incoming
        guard let regions = side?.regions, j < regions.count, regions[j].count == 2 else { return nil }
        let r = regions[j]
        let y0 = top(ofLine: r[0], in: text), y1 = max(y0 + lineHeight, top(ofLine: r[1], in: text))
        return NSRect(x: 2, y: y0, width: text.bounds.width - 4, height: y1 - y0)
    }

    /// Result の文字の範囲の枠（文字の欄の座標）。
    private func resultFrame(_ range: NSRange) -> NSRect? {
        guard let layout = result.layoutManager, let container = result.textContainer else { return nil }
        var rect = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
        rect.origin.y += result.textContainerInset.height
        rect.origin.x = result.textContainerInset.width - 4
        rect.size.width = max(rect.width, result.bounds.width - rect.minX - 6)
        return rect
    }

    /// Result の `point` にある、入れたまとまり。
    private func group(at point: NSPoint) -> (MergeResultText.Region, MergeResultText.Region.Group)? {
        for region in regions {
            for group in region.groups {
                if let frame = resultFrame(group.range), point.y >= frame.minY, point.y < frame.maxY { return (region, group) }
            }
        }
        return nil
    }

    /// `region` に `moving` を落とす位置（ほかに入っているものの中の順番）と、線を引く y。`point` が `region` から
    /// 離れていれば nil。
    private func insertion(in region: MergeResultText.Region, at point: NSPoint, moving: MergePick.Source) -> (index: Int, y: CGFloat)? {
        let groups = region.groups.filter { $0.source != moving }
        guard let whole = resultFrame(region.range), point.y >= whole.minY - 24, point.y <= whole.maxY + 24 else { return nil }
        let frames = groups.compactMap { resultFrame($0.range) }
        guard !frames.isEmpty else { return (0, whole.minY) }
        for (i, frame) in frames.enumerated() where point.y < frame.midY {
            return (i, frame.minY)
        }
        return (frames.count, frames.last!.maxY)
    }

    // MARK: - AI

    /// 選んだコンフリクトの両側と共通の祖先の中身。
    private func selectedConflictTexts() -> (ours: String, theirs: String, base: String)? {
        guard selected < originals.count, regions.contains(where: { $0.conflict == selected }) else { return nil }
        let o = originals[selected]
        return (o.current, o.incoming, o.base ?? "")
    }

    private var assistantKey: String { repository.workdir ?? "remote" }

    @objc private func aiExplain() {
        // 選んだコンフリクトがなければ鳴らす。AI を使うかの問いで断った・使わない設定なら、黙って戻る（Working Copy の
        // AI のボタンと同じ）。
        guard let texts = selectedConflictTexts() else { return NSSound.beep() }
        guard Assistant.confirm(repository: assistantKey, summary: L("One conflict in %@", path)) else { return }
        let path = self.path, workdir = repository.workdir
        AssistantPanel.show(title: L("Conflict Explanation"), over: view.window, directory: workdir) { useCache, session, onText in
            try await Assistant.run(
                .explainConflict, variables: ["path": path, "ours": texts.ours, "theirs": texts.theirs, "base": texts.base],
                workdir: workdir, useCache: useCache, session: session, onText: onText)
        }
    }

    /// AI の解消の提案（`resolveConflict` の JSON）。
    private struct Proposal: Decodable { let text: String; let reason: String? }

    /// 返事から JSON を取り出して読む（コードの囲みや前後の文は除く）。
    private static func parseProposal(_ raw: String) -> Proposal? {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}") else { return nil }
        return try? JSONDecoder().decode(Proposal.self, from: Data(raw[start...end].utf8))
    }

    @objc private func aiResolve() {
        // 選んだコンフリクトがなければ鳴らす。AI を使うかの問いで断った・使わない設定なら、黙って戻る（Working Copy の
        // AI のボタンと同じ）。
        guard let texts = selectedConflictTexts() else { return NSSound.beep() }
        guard Assistant.confirm(repository: assistantKey, summary: L("One conflict in %@", path)) else { return }
        let conflict = selected
        let path = self.path, workdir = repository.workdir
        /// 返事を読めたら、ここに入れる（「Result に入れる」で使う）。
        final class Box { var proposal: Proposal? }
        let box = Box()
        AssistantPanel.show(
            title: L("Conflict Resolution"), over: view.window, directory: workdir, useTitle: L("Put in Result"),
            onUse: { [weak self] _ in
            guard let self, let proposal = box.proposal else { return }
            applyProposal(proposal.text, to: conflict)
        }) { useCache, session, onText in
            let raw = try await Assistant.run(
                .resolveConflict, variables: ["path": path, "ours": texts.ours, "theirs": texts.theirs, "base": texts.base],
                workdir: workdir, useCache: useCache, session: session, onText: onText)
            guard let proposal = Self.parseProposal(raw) else {
                throw Assistant.Failure(description: L("Couldn’t read the reply (not JSON in the expected shape):") + "\n\n\(raw)")
            }
            let markers = ["<<<<<<<", "=======", ">>>>>>>", "|||||||"]
            if proposal.text.components(separatedBy: "\n").contains(where: { line in markers.contains { line.hasPrefix($0) } }) {
                throw Assistant.Failure(description: L("The suggestion still has conflict markers. Try again.") + "\n\n\(proposal.text)")
            }
            box.proposal = proposal
            return L("Reason: %@", proposal.reason ?? L("(none)")) + "\n\n" + L("── Suggestion ──") + "\n\(proposal.text)"
        }
    }

    /// 提案で、そのコンフリクトを置き換える。Undo で戻せる。
    private func applyProposal(_ text: String, to conflict: Int) {
        guard let region = regions.first(where: { $0.conflict == conflict }) else { return NSSound.beep() }
        selected = conflict
        replace(region.range, with: MergeResultText.pick(
            text, conflict: conflict, source: .ai, emptyLabel: L("(no lines)"), attributes: plainAttributes),
            action: L("Put in Result"))
        colorSyntax(result)
        note.stringValue = L("Put in the AI’s suggestion (⌘Z to undo).")
        refitBar()
    }

    // MARK: - 編集と選択

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        // 打った文字に、前の文字の出どころや置き場の属性を引き継がない（入れた行の続きにしない）。
        if textView === result { textView.typingAttributes = plainAttributes }
        return true
    }

    func textDidChange(_ notification: Notification) {
        guard notification.object as? NSTextView === result else { return }
        regionsCache = nil
        refresh()
        // 打つたびに色付けしないよう、少し待つ。
        recolor?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.colorSyntax(self!.result) }
        recolor = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// 欄でクリックした位置のコンフリクトを選ぶ。
    func textViewDidChangeSelection(_ notification: Notification) {
        guard let text = notification.object as? NSTextView else { return }
        let location = text.selectedRange().location
        var conflict: Int?
        if text === result {
            conflict = regions.first { NSLocationInRange(location, $0.range) }?.conflict
        } else {
            let starts = lineStarts(of: text)
            let line = (starts.lastIndex { $0 <= location } ?? 0)
            let side = text === incoming ? sides.incoming : text === current ? sides.current : sides.base
            conflict = side?.regions.firstIndex(where: { $0.count == 2 && $0[0] <= line && line < max($0[1], $0[0] + 1) })
        }
        if let conflict, conflict != selected {
            selected = conflict
            refresh()
        }
    }

    // MARK: - 保存

    @objc private func saveOnly() { save(stage: false) }

    /// マーカーの残っていないファイル（rerere が解決を当てた、ほかのエディタで直した）の案内。左右には index の
    /// 両側が出るので、Result と見比べて解決済みにする。
    private func withoutMarkersBanner() -> NSView {
        let icon = NSImageView(image: AppIcons.image(symbol: "checkmark.circle") ?? NSImage())
        icon.contentTintColor = .systemOrange
        let text = NSTextField(labelWithString: WorkingCopyViewController.withoutMarkersMessage(rerere: sides.rerere))
        text.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        text.lineBreakMode = .byTruncatingTail
        text.toolTip = text.stringValue
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let resolve = NSButton(title: L("Mark Resolved"), target: self, action: #selector(saveAndResolve))
        resolve.bezelStyle = .push
        resolve.controlSize = .small
        var views: [NSView] = [icon, text, NSView()]
        // rerere が当てた解決が違っていれば、忘れてコンフリクトからやり直せる（Undo でこの形に戻る）。
        if sides.rerere {
            let forget = NSButton(title: L("Forget This Resolution"), target: self, action: #selector(forgetResolution))
            forget.bezelStyle = .push
            forget.controlSize = .small
            forget.toolTip = L("Forgets what git rerere recorded for this file and brings its conflict back (git rerere forget). Undo brings back the file as it is now.")
            views.append(forget)
        }
        views.append(resolve)
        let stack = NSStackView(views: views)
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        stack.wantsLayer = true
        stack.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.14).cgColor
        return stack
    }

    @objc private func forgetResolution() {
        actions.perform(["op": "forgetResolution", "path": path]) { [weak self] _ in self?.onReload?() }
    }

    /// Mark Resolved: Result を保存してから解決済みにする（コンフリクトが残っていれば確かめる）。Working Copy の帯の
    /// Mark Resolved も、保存していない Result があればこれを使う。
    @objc func saveAndResolve() {
        let left = unresolvedCount
        guard left > 0 else { return save(stage: true) }
        Task { @MainActor in
            guard await actions.confirm(
                L("Mark as resolved with %ld conflicts left?", left), message: L("The conflict markers stay in the file."),
                ok: L("Mark Resolved"), in: view.window) else { return }
            save(stage: true)
        }
    }

    /// 保存する形の Result（置き場をマーカーの行に戻す）。
    private var fileText: String {
        result.textStorage.map { MergeResultText.fileText($0, blocks: blocks) } ?? result.string
    }

    private func save(stage: Bool) {
        let text = fileText
        actions.perform(["op": "saveMerge", "path": path, "text": text, "stage": stage]) { [weak self] _ in
            guard let self else { return }
            savedText = text
            if stage { onResolved?() }
        }
    }

    // MARK: - 計測

    fileprivate func noteDrawn() {
        if firstDrawTime == nil { firstDrawTime = CACurrentMediaTime() - openedAt }
    }

    private final class ScrollMeasurement {
        let frames: Int
        let step: CGFloat
        let completion: (String) -> Void
        var frame = 0
        var direction: CGFloat = 1
        /// スクロールして揃えるまで・それに描くまでを足した時間。
        var scrollWork: [CFTimeInterval] = []
        var scrollFrame: [CFTimeInterval] = []
        var resizeFrame: [CFTimeInterval] = []
        var link: CADisplayLink?

        init(frames: Int, step: CGFloat, completion: @escaping (String) -> Void) {
            self.frames = frames
            self.step = step
            self.completion = completion
        }

        static func percentiles(_ values: [CFTimeInterval]) -> String {
            let sorted = values.sorted()
            guard !sorted.isEmpty else { return "-" }
            let at = { (p: Double) in sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] * 1000 }
            return String(format: "p50 %.3f  p95 %.3f  max %.3f ms (%d frames)", at(0.5), at(0.95), sorted.last! * 1000, sorted.count)
        }
    }

    private var measurement: ScrollMeasurement?

    /// `--measure-merge-scroll`: 開くまでの時間と、すべての欄を並べ直す時間を測り、表示のリフレッシュごとに Result を
    /// `rowsPerFrame` 行ずつ `frames` フレーム分スクロールし（端で折り返す。ほかの欄は揃う）、続けて窓の幅を
    /// 120 フレーム変えて、1 フレームの処理（描くまで）の時間を測る。
    func measureScroll(frames: Int, rowsPerFrame: Double, completion: @escaping (String) -> Void) {
        // すべての欄を一から並べ直す時間（開いたときに並べるのと同じ量）。
        let texts = [current, incoming, result] + (basePane?.isHidden == false ? [base] : [])
        let start = CACurrentMediaTime()
        for text in texts {
            guard let layout = text.layoutManager, let container = text.textContainer else { continue }
            let length = (text.string as NSString).length
            layout.invalidateLayout(forCharacterRange: NSRange(location: 0, length: length), actualCharacterRange: nil)
            layout.ensureLayout(for: container)
        }
        let relayout = CACurrentMediaTime() - start
        let lines = texts.map { lineStarts(of: $0).count - 1 }
        let header = String(
            format: "merge editor (wrap %@, lines %@, result column %d pt, document %d pt, scrolled to %.1f pt)\nopen: build %.3f ms, first band drawn %.3f ms after opening, full relayout of all columns %.3f ms",
            wrapsLines ? "on" : "off", lines.map(String.init).joined(separator: "/"), Int(result.bounds.width),
            Int(result.frame.height), result.enclosingScrollView?.contentView.bounds.origin.y ?? 0, buildTime * 1000, (firstDrawTime ?? 0) * 1000, relayout * 1000)
        let m = ScrollMeasurement(frames: frames, step: CGFloat(rowsPerFrame) * lineHeight) { summary in
            completion(header + "\n" + summary)
        }
        measurement = m
        m.link = view.displayLink(target: self, selector: #selector(measureFrame(_:)))
        m.link?.add(to: .main, forMode: .common)
    }

    @objc private func measureFrame(_ link: CADisplayLink) {
        guard let m = measurement else { return link.invalidate() }
        let resizeFrames = 120
        if m.frame >= m.frames + resizeFrames {
            link.invalidate()
            // 幅が落ち着いてからの並べ直しを待つ。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [self] in
                let rewraps = rewrapTimes.map { String(format: "%.1f", $0 * 1000) }.joined(separator: ", ")
                m.completion("""
                    scroll (scroll + sync): \(ScrollMeasurement.percentiles(m.scrollWork))
                    scroll (+ layout and draw): \(ScrollMeasurement.percentiles(m.scrollFrame))
                    resize (+ layout and draw): \(ScrollMeasurement.percentiles(m.resizeFrame))
                    rewraps during resize (per column, ms): \(rewraps.isEmpty ? "-" : rewraps)
                    """)
                measurement = nil
            }
            m.frame += 1
            return
        }
        guard m.frame < m.frames + resizeFrames else { return }
        guard let window = view.window, let clip = result.enclosingScrollView?.contentView else { return }
        let start = CACurrentMediaTime()
        if m.frame < m.frames {
            var y = clip.bounds.origin.y
            let bottom = max(0, result.frame.height - clip.bounds.height)
            if y + m.step * m.direction > bottom { m.direction = -1 }
            if y + m.step * m.direction < 0 { m.direction = 1 }
            y = max(0, min(bottom, y + m.step * m.direction))
            scroll(result, toY: y)
            m.scrollWork.append(CACurrentMediaTime() - start)
            window.displayIfNeeded()
            m.scrollFrame.append(CACurrentMediaTime() - start)
        } else {
            // 幅を 1 フレームごとに 8 pt ずつ変える（ライブリサイズのように）。
            let k = m.frame - m.frames
            var frame = window.frame
            frame.size.width += (k / 15) % 2 == 0 ? -8 : 8
            window.setFrame(frame, display: false)
            window.layoutIfNeeded()
            window.displayIfNeeded()
            m.resizeFrame.append(CACurrentMediaTime() - start)
        }
        m.frame += 1
    }
}

/// マージエディタの欄。折り返すときは、幅が変わったことを知らせ、そのときに選択を見せようとスクロールしない
/// （一番上の行を残すのはエディタがする）。
private final class MergeTextView: NSTextView {
    /// 左の余白に描く印（入れた行の出どころの色の線と、順番）。y と高さは文字の欄の座標。
    struct Decoration {
        let y: CGFloat
        let height: CGFloat
        let color: NSColor
        let number: Int?
    }

    var decorations: (() -> [Decoration])?
    var onWidthChange: (() -> Void)?

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let decorations = decorations?() else { return }
        let x = textContainerInset.width - 5
        for d in decorations where d.y < rect.maxY && d.y + d.height > rect.minY {
            d.color.setFill()
            NSRect(x: x, y: d.y, width: 3, height: d.height).fill()
            guard let number = d.number else { continue }
            let badge = NSRect(x: x - 15, y: d.y + 1, width: 13, height: 13)
            NSBezierPath(roundedRect: badge, xRadius: 3, yRadius: 3).fill()
            let label = "\(number)" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 9, weight: .bold), .foregroundColor: NSColor.white,
            ]
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: badge.midX - size.width / 2, y: badge.midY - size.height / 2), withAttributes: attributes)
        }
    }

    // MARK: ドラッグ

    /// ドラッグで運ぶもの（`MergeDrag.type` の文字列）。
    static let dragType = NSPasteboard.PasteboardType("io.github.fukusaka.amonhen.merge-side")

    /// `point`（自分の座標）からドラッグを始められれば、運ぶもの。
    var dragPayload: ((NSPoint) -> String?)?
    /// 運んでいるものを `point` に落とせるか。落とせれば、入る位置に引く線（y と色と札）。線を引かないときは nil の y。
    var dropTarget: ((String, NSPoint) -> MergeDropIndicator?)?
    /// 落とした。
    var onDrop: ((String, NSPoint) -> Bool)?
    private var indicator: MergeDropIndicator? {
        didSet { needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let payload = dragPayload?(point), let window else { return super.mouseDown(with: event) }
        // 少し動かしたらドラッグ、動かさずに離したらふつうのクリック（その位置に挿入点を置く）。
        while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            if next.type == .leftMouseUp {
                let index = characterIndexForInsertion(at: point)
                setSelectedRange(NSRange(location: index, length: 0))
                return
            }
            let now = convert(next.locationInWindow, from: nil)
            if hypot(now.x - point.x, now.y - point.y) >= 4 {
                let item = NSPasteboardItem()
                item.setString(payload, forType: Self.dragType)
                let dragging = NSDraggingItem(pasteboardWriter: item)
                dragging.setDraggingFrame(NSRect(x: point.x - 40, y: point.y - 8, width: 80, height: 16), contents: Self.dragImage(payload))
                beginDraggingSession(with: [dragging], event: event, source: self)
                return
            }
        }
    }

    private static func dragImage(_ payload: String) -> NSImage {
        let color = payload.contains("|ours|") ? MergeEditorViewController.color(.ours) : MergeEditorViewController.color(.theirs)
        return NSImage(size: NSSize(width: 80, height: 16), flipped: false) { rect in
            color.withAlphaComponent(0.85).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
            return true
        }
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let payload = sender.draggingPasteboard.string(forType: Self.dragType) else {
            return super.draggingUpdated(sender)
        }
        let point = convert(sender.draggingLocation, from: nil)
        indicator = dropTarget?(payload, point)
        return indicator == nil ? [] : .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        indicator = nil
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        // 文字の欄は自分の読める種類（文字）でなければ断るので、コンフリクトの側は先に受ける。
        guard sender.draggingPasteboard.string(forType: Self.dragType) != nil else {
            return super.prepareForDragOperation(sender)
        }
        return indicator != nil
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let payload = sender.draggingPasteboard.string(forType: Self.dragType) else {
            return super.performDragOperation(sender)
        }
        indicator = nil
        return onDrop?(payload, convert(sender.draggingLocation, from: nil)) ?? false
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        indicator = nil
        super.concludeDragOperation(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let indicator else { return }
        indicator.color.set()
        if let frame = indicator.frame {
            // 未解決の枠に落とす: 枠を囲う。
            let path = NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5)
            path.lineWidth = 2
            path.stroke()
            return
        }
        guard let y = indicator.y else { return }
        let x0 = textContainerInset.width - 6, x1 = bounds.width - 6
        NSRect(x: x0, y: y - 1, width: x1 - x0, height: 2).fill()
        NSBezierPath(ovalIn: NSRect(x: x0 - 4, y: y - 4, width: 8, height: 8)).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white,
        ]
        let size = (indicator.label as NSString).size(withAttributes: attributes)
        let visibleRight = min(x1, visibleRect.maxX - 6)
        let badge = NSRect(x: visibleRight - size.width - 12, y: y + 3, width: size.width + 12, height: size.height + 2)
        NSBezierPath(roundedRect: badge, xRadius: badge.height / 2, yRadius: badge.height / 2).fill()
        (indicator.label as NSString).draw(at: NSPoint(x: badge.minX + 6, y: badge.minY + 1), withAttributes: attributes)
    }

    var keepsScrollOnResize = false
    private var resizing = false

    override func setFrameSize(_ newSize: NSSize) {
        let oldWidth = frame.width
        resizing = true
        super.setFrameSize(newSize)
        resizing = false
        if newSize.width != oldWidth { onWidthChange?() }
    }

    override func scrollToVisible(_ rect: NSRect) -> Bool {
        if resizing, keepsScrollOnResize { return false }
        return super.scrollToVisible(rect)
    }
}

extension MergeTextView {
    override func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // 欄の文字のドラッグはそのまま。コンフリクトの側のドラッグは、このアプリの中だけ。
        guard session.draggingPasteboard.string(forType: Self.dragType) != nil else {
            return super.draggingSession(session, sourceOperationMaskFor: context)
        }
        return context == .withinApplication ? .move : []
    }
}

/// ドラッグで落とす位置の印: 入る位置の線（`y`）と札、または未解決の枠を囲う（`frame`）。
struct MergeDropIndicator {
    var y: CGFloat?
    var frame: NSRect?
    let color: NSColor
    let label: String
}

/// 上に操作の帯（と、あれば案内の帯）、残りに欄を並べる。
private final class MergeLayoutView: NSView {
    private let bar: NSView
    private let barHeight: CGFloat = 36
    private let bannerHeight: CGFloat
    var onLayout: (() -> Void)?
    /// エディタだけの近道（受けたら true）。
    var onKeyEquivalent: ((NSEvent) -> Bool)?

    init(bar: NSView, banner: NSView? = nil) {
        self.bar = bar
        bannerHeight = banner == nil ? 0 : 30
        super.init(frame: .zero)
        // 幅を制約で決める（frame だと、中身が入りきらないときにスタックがはみ出す）。
        var top = topAnchor
        for (view, height) in [(bar, barHeight), (banner, bannerHeight)] {
            guard let view else { continue }
            addSubview(view)
            view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: top),
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor),
                view.heightAnchor.constraint(equalToConstant: height),
            ])
            top = view.bottomAnchor
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 欄を並べる領域。
    var contentArea: NSRect {
        NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - barHeight - bannerHeight))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        onLayout?()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        onKeyEquivalent?(event) == true || super.performKeyEquivalent(with: event)
    }
}

/// 左右の欄と Result の間の帯。コンフリクトごとに、欄の行範囲と Result の行範囲を曲線でつなぎ、真ん中に丸い
/// ボタンを出す。まだ入れていなければ Result を向いた矢印で、押すとその側を Result に入れる。入れていれば丸を
/// 塗って矢印を欄に向け、押すと外す。
private final class ConflictBand: NSView {
    enum Side { case ours, theirs }

    struct Region {
        let side: Range<Int>
        let result: Range<Int>
        let selected: Bool
        let conflict: Int
        /// その側を入れていれば、Result の中で何番目か。
        let order: Int?
    }

    let side: Side
    weak var owner: MergeEditorViewController?
    /// 丸の押せる範囲と、そのコンフリクト。
    private var buttons: [(NSRect, Int)] = []
    private var hovered: Int?
    private static let diameter: CGFloat = 22

    init(side: Side) {
        self.side = side
        super.init(frame: .zero)
        // 上下にはみ出したコンフリクトの曲線を、見出しや操作の帯の上に描かない。
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let hit = buttons.first { $0.0.contains(point) }?.1
        if hit != hovered {
            hovered = hit
            toolTip = hit.map { tip(for: $0) }
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hovered != nil {
            hovered = nil
            needsDisplay = true
        }
    }

    private func tip(for conflict: Int) -> String {
        guard let owner, let r = owner.bandRegions(side).first(where: { $0.conflict == conflict }) else { return "" }
        let name = owner.sideNameForBand(side)
        return r.order == nil ? L("Put %@ in Result", name) : L("Take %@ back out of Result", name)
    }

    override func draw(_ dirtyRect: NSRect) {
        // 読む面と同じ色（窓に 1 枚の地を敷いていれば塗らない）。
        BackdropSettings.of(window).paneColor.setFill()
        bounds.fill(using: .copy)
        buttons.removeAll()
        guard let owner else { return }
        owner.noteDrawn()
        let sideText = owner.sideText(side), result = owner.resultText
        let color = MergeEditorViewController.color(side)
        let toResult = side == .ours
        for region in owner.bandRegions(side) {
            let s0 = owner.y(ofLine: region.side.lowerBound, in: sideText)
            let s1 = max(s0 + 2, owner.y(ofLine: region.side.upperBound, in: sideText))
            let r0 = owner.y(ofLine: region.result.lowerBound, in: result)
            let r1 = max(r0 + 2, owner.y(ofLine: region.result.upperBound, in: result))
            // 左の帯は左が欄・右が Result、右の帯はその逆。
            let (l0, l1, rr0, rr1) = toResult ? (s0, s1, r0, r1) : (r0, r1, s0, s1)
            guard max(l1, rr1) >= 0, min(l0, rr0) <= bounds.height else { continue }
            let w = bounds.width
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 0, y: l0))
            path.curve(to: NSPoint(x: w, y: rr0), controlPoint1: NSPoint(x: w / 2, y: l0), controlPoint2: NSPoint(x: w / 2, y: rr0))
            path.line(to: NSPoint(x: w, y: rr1))
            path.curve(to: NSPoint(x: 0, y: l1), controlPoint1: NSPoint(x: w / 2, y: rr1), controlPoint2: NSPoint(x: w / 2, y: l1))
            path.close()
            let taken = region.order != nil
            color.withAlphaComponent(taken ? 0.22 : region.selected ? 0.16 : 0.09).setFill()
            path.fill()
            // 丸: 帯の真ん中の高さ（見えている範囲に収める）。
            let d = Self.diameter
            let mid = ((l0 + l1) / 2 + (rr0 + rr1) / 2) / 2
            let y = min(max(mid - d / 2, max(l0, rr0) - d / 2, 2), bounds.height - d - 2)
            let circle = NSRect(x: (w - d) / 2, y: y, width: d, height: d)
            let hover = hovered == region.conflict
            let oval = NSBezierPath(ovalIn: circle)
            if taken {
                color.withAlphaComponent(hover ? 0.85 : 1).setFill()
                oval.fill()
            } else {
                (hover ? color.withAlphaComponent(0.9) : NSColor.textBackgroundColor).setFill()
                oval.fill()
                color.setStroke()
                oval.lineWidth = 1.5
                oval.stroke()
            }
            // 矢印: 入れる前は Result へ、入れた後は欄へ。
            let pointsRight = toResult != taken
            let chevron = NSBezierPath()
            let cx = circle.midX, cy = circle.midY, a: CGFloat = 3.5
            if pointsRight {
                chevron.move(to: NSPoint(x: cx - a / 2, y: cy - a))
                chevron.line(to: NSPoint(x: cx + a / 2, y: cy))
                chevron.line(to: NSPoint(x: cx - a / 2, y: cy + a))
            } else {
                chevron.move(to: NSPoint(x: cx + a / 2, y: cy - a))
                chevron.line(to: NSPoint(x: cx - a / 2, y: cy))
                chevron.line(to: NSPoint(x: cx + a / 2, y: cy + a))
            }
            chevron.lineWidth = 2
            chevron.lineCapStyle = .round
            chevron.lineJoinStyle = .round
            (taken || hover ? NSColor.white : color).setStroke()
            chevron.stroke()
            buttons.append((circle.insetBy(dx: -3, dy: -3), region.conflict))
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let hit = buttons.first(where: { $0.0.contains(point) }) else { return }
        owner?.toggleFromBand(hit.1, side: side)
    }

    override func resetCursorRects() {
        for (rect, _) in buttons { addCursorRect(rect, cursor: .pointingHand) }
    }
}

extension Notification.Name {
    /// 別ウィンドウのマージエディタを、解決せずに閉じた（`userInfo["key"]` はその `windowKey`）。
    static let mergeWindowClosed = Notification.Name("mergeWindowClosed")
}

/// マージエディタを別ウィンドウで開く。worktree とパスごとに 1 つ（worktree が違えば同じパスでも別のファイル）。
final class MergeEditorWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [String: MergeEditorWindowController] = [:]
    private var editor: MergeEditorViewController
    private let actions: Actions
    /// 開いたリポジトリの窓（背景をそれに合わせる）。
    private weak var source: NSWindow?

    /// `open` の鍵: 作業ツリー（SSH 先などで分からなければリポジトリそのもの）とパス。
    static func key(path: String, repository: Repository) -> String {
        let place = repository.workdir ?? "\(ObjectIdentifier(repository).hashValue)"
        return place + "\0" + path
    }

    /// `repository` の `path` のマージエディタを別ウィンドウで開いているか。
    static func isOpen(path: String, repository: Repository) -> Bool {
        open[key(path: path, repository: repository)] != nil
    }

    /// `repository` の `path` を別ウィンドウで開いているエディタ。
    static func editor(path: String, repository: Repository) -> MergeEditorViewController? {
        open[key(path: path, repository: repository)]?.editor
    }

    /// `repository` の `path` の別ウィンドウを、聞かずに閉じる（片側のファイルを取って、Result を捨てると確かめた
    /// 後。残しておくと、後で Save したときに取ったファイルを上書きしてしまう）。
    static func discard(path: String, repository: Repository) {
        guard let controller = open[key(path: path, repository: repository)] else { return }
        controller.discardConfirmed = true
        controller.resolved = true
        controller.close()
    }

    static func show(path: String, repository: Repository, actions: Actions, from source: NSWindow?) {
        if let existing = open[key(path: path, repository: repository)] {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        Task {
            do {
                show(try await MergeEditorViewController.load(path: path, repository: repository, actions: actions),
                     actions: actions, from: source)
            } catch {
                Actions.showFailure(L("Couldn’t open %@ in the merge editor", path), error, in: source)
            }
        }
    }

    /// 埋め込んでいたエディタを、編集中の内容のまま別ウィンドウに移す。
    static func show(_ editor: MergeEditorViewController, actions: Actions, from source: NSWindow?) {
        let controller = MergeEditorWindowController(editor: editor, actions: actions, source: source)
        open[editor.windowKey] = controller
        controller.showWindow(nil)
    }

    /// 開いているエディタの画像（`--snapshot` と `--merge-editor` の確認用）。
    static func snapshot() -> NSBitmapImageRep? {
        guard let view = open.values.first?.window?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    private init(editor: MergeEditorViewController, actions: Actions, source: NSWindow?) {
        self.editor = editor
        self.actions = actions
        self.source = source
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1300, height: 820),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "Merge — \(editor.path)"
        super.init(window: window)
        adopt(editor)
        window.contentViewController = Self.host(editor)
        window.setContentSize(NSSize(width: 1300, height: 820))
        window.center()
        window.delegate = self
        applyBackdrop()
        NotificationCenter.default.addObserver(
            self, selector: #selector(sourceBackdropApplied), name: .backdropApplied, object: source)
    }

    @objc private func sourceBackdropApplied() { applyBackdrop() }

    /// 窓の背景を、開いたリポジトリの窓に合わせる（その窓を閉じた後は、そのときのまま）。
    private func applyBackdrop() {
        guard let window, let host = window.contentViewController as? BackdropHostController else { return }
        let settings = source.map { BackdropSettings.of($0) } ?? BackdropSettings.of(window)
        BackdropSettings.set(settings, for: window)
        host.apply(settings)
        editor.view.wantsLayer = true
        editor.view.layer?.backgroundColor = settings.paneColor.cgColor
        Backdrop.clearBackgrounds(in: editor.view, clear: true)
        func redraw(_ view: NSView) {
            view.needsDisplay = true
            view.subviews.forEach(redraw)
        }
        redraw(editor.view)
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 窓の中身。ツールバーのない窓なので、タイトル（Merge — パス）を出し、中身はタイトルバーの下から。
    private static func host(_ editor: MergeEditorViewController) -> BackdropHostController {
        let host = BackdropHostController(content: editor)
        host.hidesTitle = false
        host.insetsContent = true
        return host
    }

    /// `editor` をこのウィンドウのエディタにする。
    private func adopt(_ editor: MergeEditorViewController) {
        self.editor = editor
        editor.onPopOut = nil
        editor.onResolved = { [weak self] in
            self?.resolved = true
            self?.close()
        }
        editor.onReload = { [weak self] in self?.reload() }
    }

    /// rerere の解決を忘れたら、読み直したエディタに替える（古い Result のまま解決済みにしないように）。
    private func reload() {
        Task { @MainActor in
            do {
                let next = try await editor.reloaded()
                let frame = window?.frame
                adopt(next)
                window?.contentViewController = Self.host(next)
                if let frame { window?.setFrame(frame, display: true) }
                applyBackdrop()
            } catch {
                Actions.showFailure(L("Couldn’t reload %@", editor.path), error, in: window)
            }
        }
    }

    /// 保存していない変更があれば、捨てて閉じてよいかをシートで確かめる（確かめたら閉じ直す）。
    private var discardConfirmed = false

    /// Result を保存していない、別ウィンドウのマージエディタのウィンドウ（終える前に確かめる）。
    static var unsavedWindow: NSWindow? {
        open.values.first { $0.editor.hasUnsavedChanges }?.window
    }

    /// 保存していない Result を捨てて閉じてよいかを、`window` のシートで確かめる（別ウィンドウのマージエディタを
    /// 閉じるときと同じ文とボタン。戻せないので赤く、↩ は Cancel）。
    @MainActor
    static func confirmDiscarding(in window: NSWindow) async -> Bool {
        let alert = NSAlert()
        alert.messageText = L("Close without saving?")
        alert.informativeText = L("Your changes to Result are lost.")
        let close = alert.addButton(withTitle: L("Close"))
        close.markDestructive()
        alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\r"
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard editor.hasUnsavedChanges, !discardConfirmed else { return true }
        Task { @MainActor in
            guard await actions.confirm(
                L("Close without saving?"), message: L("Your changes to Result are lost."), ok: L("Close"),
                destructive: true, in: sender) else { return }
            discardConfirmed = true
            sender.performClose(nil)
        }
        return false
    }

    /// 解決済みにして閉じた。
    private var resolved = false

    func windowWillClose(_ notification: Notification) {
        Self.open[editor.windowKey] = nil
        // 解決せずに閉じたら知らせる（Working Copy が、そのファイルを出していれば埋め込み直す）。
        if !resolved {
            NotificationCenter.default.post(name: .mergeWindowClosed, object: nil, userInfo: ["key": editor.windowKey])
        }
    }
}
