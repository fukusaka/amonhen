import AmonhenKit
import AppKit

/// コンフリクトのあるファイル 1 つを解決するエディタ。左に Current、真ん中に編集できる Result（今の作業ツリーの
/// 内容から始める）、右に Incoming（左右は、すべてのコンフリクトをその側にした内容）。共通の祖先（diff3）が
/// あれば、Base を左端に出せる。
///
/// 列の間の帯は、左右の欄のコンフリクトと Result のコンフリクトをつなぎ、≫・≪ を押すとその側で解決する。
/// ✨ Magic Merge は、決まった規則で解けるコンフリクトをまとめて解く。3 列のスクロールは、コンフリクトの位置で
/// 揃える。解決の計算はコア（`resolveText`・`conflictRegions`・`magicMerge`）に任せる。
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
    private var acceptButtons: [NSButton] = []
    private let magicButton = NSButton(title: "✨ Magic Merge", target: nil, action: nil)
    private let baseToggle = NSButton(checkboxWithTitle: "Base", target: nil, action: nil)
    /// Magic Merge の結果など、直前の操作の知らせ。
    private let note = NSTextField(labelWithString: "")
    /// AI: 選んだコンフリクトの解消の提案と解説。
    private let aiResolveButton = NSButton(title: L("Resolve with AI"), target: nil, action: nil)
    private let aiExplainButton = NSButton(title: L("Explain with AI"), target: nil, action: nil)
    /// 帯の右端の表示の設定（History の右の列と同じ形。今はコードの折り返しだけ）。
    private let viewOptions = ViewOptionsPopUp { menu in
        menu.addItem(.sectionHeader(title: L("Code")))
        let wrap = DiffViewController.wrapLinesMenuItem()
        wrap.indentationLevel = 1
        menu.addItem(wrap)
    }

    /// 最初の Result に入っていたコンフリクト（両側の中身）。添字が左右の欄の `regions` の添字に当たる。
    private var originals: [(current: String, incoming: String)] = []
    /// 今の Result に残っているコンフリクトと、それぞれが `originals` の何番目か（わからなければ nil）。
    private var conflicts: [ConflictRegions.Conflict] = []
    private var originalOf: [Int?] = []
    /// 選んでいるコンフリクト（`conflicts` の添字）。
    private var selected = 0
    private(set) var savedText: String
    private var reparse: DispatchWorkItem?
    /// ほかの欄をスクロールで揃えている間（揃えた結果の通知で揃え返さない）。
    private var syncing = false
    /// 開いたときのコンフリクト（裏で読んである）。
    private let initialRegions: [ConflictRegions.Conflict]
    /// 読み直しの番号（読んでいる間に次の読み直しが来たら、前のは捨てる）。
    private var conflictsRequest = 0
    /// 解決を当ててから、コンフリクトを読み直し終えるまで（この番号以降の読み直しが終わるまで）。その間の
    /// `conflicts` は古い Result のもので、番号が合わない。
    private var settleRequest: Int?
    private var settling = false
    /// 読み直し終えたら続ける操作（その間に押したボタン）。
    private var afterSettling: [() -> Void] = []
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
    var hasUnsavedChanges: Bool { result.string != savedText }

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
    private func pane(_ title: String, _ text: MergeTextView) -> NSView {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
        let label = NSTextField(labelWithString: title)
        label.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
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

    override func loadView() {
        openedAt = CACurrentMediaTime()
        defer { buildTime = CACurrentMediaTime() - openedAt }
        let hasBase = sides.base != nil
        let currentPane = pane(L("Current (your branch)"), current)
        let resultPane = pane(L("Result (editable)"), result)
        let incomingPane = pane(L("Incoming (being merged in)"), incoming)
        if hasBase { basePane = pane(L("Base (common ancestor)"), base) }
        panes = [currentPane, resultPane, incomingPane]
        for band in [leftBand, rightBand] {
            band.owner = self
        }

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
        var accepts: [(String, String)] = [(L("Accept Current"), "ours"), (L("Accept Incoming"), "theirs"), (L("Accept Both"), "both")]
        if hasBase { accepts.append((L("Accept Base"), "base")) }
        acceptButtons = accepts.map { title, choice in
            let b = NSButton(title: title, target: self, action: #selector(accept(_:)))
            b.identifier = .init(choice)
            return b
        }
        baseToggle.target = self
        baseToggle.action = #selector(toggleBase)
        baseToggle.isHidden = !hasBase
        baseToggle.toolTip = L("Show the common ancestor on the left.")
        let popOut = NSButton(
            image: AppIcons.image(symbol: "macwindow.on.rectangle", label: L("Open in a Separate Window"))!,
            target: self, action: #selector(popOutClicked))
        popOut.toolTip = L("Open in a Separate Window")
        popOut.isHidden = onPopOut == nil
        popOutButton = popOut
        let save = NSButton(title: L("Save"), target: self, action: #selector(saveOnly))
        let resolve = NSButton(title: L("Save & Mark Resolved"), target: self, action: #selector(saveAndResolve))
        // ⌘↩ は handleKeyEquivalent で（ボタンに付けると、埋め込みでは Working Copy の Commit の ⌘↩ と取り合う）。
        resolve.toolTip = L("Save and mark as resolved (⌘↩).")
        for b in [previousButton, nextButton, magicButton] + acceptButtons + [popOut, save, resolve] {
            b.bezelStyle = .push
            b.controlSize = .small
        }
        position.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        // 狭い窓でも読める（「コンフリクト 1 / 3」が先に詰められて消えないように）。ボタンより先に縮めない。
        position.setContentCompressionResistancePriority(.defaultHigh + 1, for: .horizontal)
        let bar = NSStackView(
            views: [position, previousButton, nextButton, magicButton, aiResolveButton, aiExplainButton, note] + acceptButtons
                + [baseToggle, NSView(), popOut, save, resolve, viewOptions])
        aiResolveButton.target = self
        aiResolveButton.action = #selector(aiResolve)
        aiResolveButton.toolTip = L("AI: Suggest a resolution for the selected conflict (Result doesn’t change until you accept it).")
        aiExplainButton.target = self
        aiExplainButton.action = #selector(aiExplain)
        aiExplainButton.toolTip = L("AI: Explain what each side of the selected conflict is trying to do.")
        for b in [aiResolveButton, aiExplainButton] {
            b.bezelStyle = .push
            b.controlSize = .small
        }
        updateAssistantButtons()
        // Settings > AI で CLI を選び直したら、開いたままのエディタでも出す・隠す。
        NotificationCenter.default.addObserver(
            self, selector: #selector(updateAssistantButtons), name: .assistantChanged, object: nil)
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
        result.string = sides.result
        result.undoManager?.removeAllActions()
        current.string = sides.current?.text ?? ""
        incoming.string = sides.incoming?.text ?? ""
        base.string = sides.base?.text ?? ""
        originals = initialRegions.map { ($0.current, $0.incoming) }
        show(conflicts: initialRegions, initial: true)
        for text in [current, incoming, base, result] { colorSyntax(text) }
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
        basePane?.isHidden = baseToggle.state != .on
        layoutColumns()
        // 隠している間は揃えていないので、出したら Result に揃える。
        if baseToggle.state == .on { syncScroll(from: result) }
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

    /// 帯に描くもの: 左右の欄のコンフリクトの行範囲と、Result のコンフリクトの行範囲（選んでいるか）。
    fileprivate func bandRegions(_ side: ConflictBand.Side) -> [(side: Range<Int>, result: Range<Int>, selected: Bool, index: Int)] {
        let regions = (side == .ours ? sides.current : sides.incoming)?.regions ?? []
        return conflicts.indices.compactMap { i in
            guard let j = originalOf[i], j < regions.count, regions[j].count == 2 else { return nil }
            let lines = conflicts[i].lines
            return (regions[j][0]..<regions[j][1], lines[0]..<lines[1], i == selected, i)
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
        guard let regions = side?.regions else { return (r, s) }
        for i in conflicts.indices {
            guard let j = originalOf[i], j < regions.count, regions[j].count == 2 else { continue }
            let lines = conflicts[i].lines
            // 前の区切りより後ろのものだけ（順が入れ替わった対応は使わない）。
            guard lines[0] >= r.last!, regions[j][0] >= s.last! else { continue }
            r += [lines[0], lines[1]]
            s += [regions[j][0], regions[j][1]]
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

    /// Result を読み直して、残っているコンフリクトと左右の欄との対応を決め、強調し直す。
    /// 裏で読む（daemon 越しでは Result 全体を送って往復する）。読み終えたら `then`。
    private func updateConflicts(settle: Bool = false, then: (() -> Void)? = nil) {
        // 最初のどのコンフリクトに当たるか（手で書き換えたものも、前後と片側からコアが結ぶ）。
        let command: [String: Any] = ["op": "conflictRegions", "text": result.string,
                                      "originals": originals.map { [$0.current, $0.incoming] }]
        guard let json = try? Repository.json(command) else { return settle ? settled() : () }
        let repository = self.repository
        conflictsRequest += 1
        let request = conflictsRequest
        if settle { settleRequest = request }
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                (try? repository.info(json: json, as: ConflictRegions.self))?.conflicts ?? []
            }.value
            guard let self, request == conflictsRequest else { return }
            show(conflicts: found, initial: false)
            if let settleRequest, request >= settleRequest { settled() }
            then?()
        }
    }

    /// 解決を当てたあとのコンフリクトを読み終えた（当てられなかった）。待たせていた操作を続ける。
    private func settled() {
        settling = false
        settleRequest = nil
        let pending = afterSettling
        afterSettling = []
        for action in pending { action() }
    }

    /// 解決を当ててからコンフリクトを読み直し終えるまでは待ってから `action`（古い番号で解かない）。
    private func whenSettled(_ action: @escaping () -> Void) {
        if settling { afterSettling.append(action) } else { action() }
    }

    private func show(conflicts found: [ConflictRegions.Conflict], initial: Bool) {
        conflicts = found
        originalOf = initial ? found.indices.map { Optional($0) } : found.map(\.original)
        selected = min(selected, max(0, conflicts.count - 1))
        refresh()
    }

    @objc private func themeChanged() {
        guard isViewLoaded else { return }
        refresh()
    }

    private func refresh() {
        position.stringValue = conflicts.isEmpty ? L("No conflicts") : L("Conflict %ld of %ld", selected + 1, conflicts.count)
        for b in [previousButton, nextButton, magicButton] + acceptButtons { b.isEnabled = !conflicts.isEmpty }
        // 共通の祖先は、対応のわかるコンフリクトでだけ選べる。
        if let baseIndex = acceptButtons.firstIndex(where: { $0.identifier?.rawValue == "base" }) {
            acceptButtons[baseIndex].isEnabled = !conflicts.isEmpty && originalOf[selected] != nil
        }
        // 解決済み（Result に残っていない）のコンフリクトは、左右の欄で薄くする。
        let live = Set(originalOf.compactMap { $0 })
        let chosen = conflicts.isEmpty ? nil : originalOf[selected]
        // 色合いは配色テーマの差分の色から（濃さはここで決める）。Result のコンフリクトは削除の色。
        let colors = SyntaxColors.diff
        func hue(_ kind: DiffColor) -> NSColor { colors[kind] ?? kind.standard }
        highlight(current, regions: sides.current?.regions ?? [], live: live, selected: chosen, color: hue(.current))
        highlight(incoming, regions: sides.incoming?.regions ?? [], live: live, selected: chosen, color: hue(.incoming))
        highlight(base, regions: sides.base?.regions ?? [], live: live, selected: chosen, color: hue(.base))
        highlight(result, regions: conflicts.map(\.lines), live: nil, selected: conflicts.isEmpty ? nil : selected, color: hue(.removed))
        leftBand.needsDisplay = true
        rightBand.needsDisplay = true
    }

    private func highlight(_ text: NSTextView, regions: [[Int]], live: Set<Int>?, selected: Int?, color: NSColor) {
        guard let layout = text.layoutManager else { return }
        let whole = NSRange(location: 0, length: (text.string as NSString).length)
        layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: whole)
        let starts = lineStarts(of: text)
        for (i, r) in regions.enumerated() where r.count == 2 {
            let alpha: CGFloat = i == selected ? 0.35 : live.map { $0.contains(i) ? 0.16 : 0.05 } ?? 0.16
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
        guard !conflicts.isEmpty, let clip = result.enclosingScrollView?.contentView else { return }
        let line = conflicts[selected].lines[0]
        scroll(result, toY: top(ofLine: line, in: result) - clip.bounds.height / 3)
    }

    @objc private func updateAssistantButtons() {
        for b in [aiResolveButton, aiExplainButton] { b.isHidden = !Assistant.isConfigured }
        refitBar()
    }

    /// 帯の幅が足りなければ、押し潰さずに後回しのものから隠す（位置・∧ ∨・Save・Mark Resolved は残す。知らせは先に
    /// 切り詰まるので、幅に数えるのは少しだけ）。
    private func fitBar() {
        // 帯の幅は制約で後から決まるので、エディタの幅で見る（帯と同じ幅になる）。
        guard let bar = barStack, let width = viewIfLoaded?.bounds.width, width != fittedWidth else { return }
        fittedWidth = width
        var wanted: [(NSView, Bool)] = [(aiExplainButton, Assistant.isConfigured), (aiResolveButton, Assistant.isConfigured)]
        if let popOutButton { wanted.append((popOutButton, onPopOut != nil)) }
        wanted += [(magicButton, true), (baseToggle, sides.base != nil)]
        wanted += acceptButtons.map { ($0, true) }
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

    /// エディタの近道: ⌥⌘↑・⌥⌘↓ で前・次のコンフリクト、⌘↩ で保存して解決済みに。
    private func handleKeyEquivalent(_ event: NSEvent) -> Bool {
        guard hasFocus else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard let key = event.charactersIgnoringModifiers?.unicodeScalars.first else { return false }
        switch (modifiers, Int(key.value)) {
        case ([.command, .option], NSUpArrowFunctionKey): selectPrevious()
        case ([.command, .option], NSDownArrowFunctionKey): selectNext()
        case (.command, 0x0d), (.command, 0x03): saveAndResolve()
        default: return false
        }
        return true
    }

    @objc func selectPrevious() { move(by: -1) }
    @objc func selectNext() { move(by: 1) }

    private func move(by step: Int) {
        guard !conflicts.isEmpty else { return }
        selected = (selected + step + conflicts.count) % conflicts.count
        refresh()
        reveal()
    }

    @objc private func accept(_ sender: NSButton) {
        guard let choice = sender.identifier?.rawValue else { return }
        whenSettled { [weak self] in
            guard let self else { return }
            resolve(selected, choice)
        }
    }

    /// 帯の ≫・≪ を押した。読み直している間の帯は古い Result のものなので、押しても当てない。
    fileprivate func acceptFromBand(_ index: Int, side: ConflictBand.Side) {
        guard !settling else { return NSSound.beep() }
        resolve(index, side == .ours ? "ours" : "theirs")
    }

    /// `index` 番目のコンフリクトを `choice` で解決する。Result の変わった部分だけを置き換えて、Undo できるようにする。
    private func resolve(_ index: Int, _ choice: String) {
        guard index < conflicts.count else { return }
        let old = result.string
        guard let json = try? Repository.json(["op": "resolveText", "text": old, "index": index, "choice": choice]) else { return }
        let repository = self.repository
        settling = true
        Task { [weak self] in
            // 裏で計算する（daemon 越しでは Result 全体を送って往復する）。
            let answer = await Task.detached(priority: .userInitiated) {
                Result { try repository.run(json: json).text }
            }.value
            // 読んでいる間に Result が変わったら、番号も中身も古いので当てない。
            guard let self else { return }
            guard result.string == old else { return settled() }
            switch answer {
            case let .success(text):
                guard let text else { return settled() }
                selected = index
                replace(old: old, with: text)
                updateConflicts(settle: true) { [weak self] in self?.reveal() }
            case let .failure(error):
                settled()
                Actions.showFailure(L("Couldn’t resolve the conflict"), error, in: view.window)
            }
        }
    }

    /// ✨ Magic Merge: 決まった規則で解けるコンフリクトをまとめて解く（Undo でまとめて戻せる）。
    @objc private func magicMerge() {
        applyMagic(safe: false) { [weak self] solved in
            guard let self else { return }
            note.stringValue = solved == 0 ? L("Nothing to resolve") : L("Resolved %ld (⌘Z undoes them one at a time).", solved)
            refitBar()
        }
    }

    /// Magic Merge をコンフリクト 1 つずつかける（それぞれ別の Undo にする）。後ろから解くので、前の番号は変わらない。
    /// `safe` なら、間違えようのない規則（両側が同じ、片側だけが変えた）だけ。計算は裏で（daemon 越しでは Result 全体を
    /// 送って往復する）。解いた数を `done` に渡す。
    private func applyMagic(safe: Bool, done: @escaping (Int) -> Void) {
        nonisolated struct Info: Decodable { let text: String; let resolved: Int }
        let start = result.string, repository = self.repository
        let indices = Array(conflicts.indices.reversed())
        Task { [weak self] in
            // 1 つ解くごとの Result。
            let steps: [String] = await Task.detached(priority: .userInitiated) {
                var text = start
                var steps: [String] = []
                for index in indices {
                    guard let json = try? Repository.json(["op": "magicMerge", "text": text, "safe": safe, "index": index]),
                          let info = try? repository.info(json: json, as: Info.self),
                          info.resolved > 0 else { continue }
                    text = info.text
                    steps.append(text)
                }
                return steps
            }.value
            // 読んでいる間に Result が変わったら、古いので当てない。
            guard let self, let undo = result.undoManager, result.string == start else { return done(0) }
            let wasGrouping = undo.groupsByEvent
            undo.groupsByEvent = false
            defer { undo.groupsByEvent = wasGrouping }
            for step in steps {
                let old = result.string
                undo.beginUndoGrouping()
                replace(old: old, with: step)
                undo.setActionName(safe ? L("Magic Merge (on open)") : "Magic Merge")
                undo.endUndoGrouping()
            }
            done(steps.count)
            if !steps.isEmpty { updateConflicts { [weak self] in if !safe { self?.reveal() } } }
        }
    }

    private func replace(old: String, with new: String) {
        let a = Array((old as NSString as String).utf16), b = Array(new.utf16)
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix, a[a.count - 1 - suffix] == b[b.count - 1 - suffix] {
            suffix += 1
        }
        let range = NSRange(location: prefix, length: a.count - prefix - suffix)
        let replacement = String(utf16CodeUnits: Array(b[prefix..<(b.count - suffix)]), count: b.count - prefix - suffix)
        guard result.shouldChangeText(in: range, replacementString: replacement) else { return }
        result.textStorage?.replaceCharacters(in: range, with: replacement)
        result.didChangeText()
    }

    // MARK: - AI

    /// 選んだコンフリクトの両側と共通の祖先の中身。
    private func selectedConflictTexts() -> (ours: String, theirs: String, base: String)? {
        guard !conflicts.isEmpty else { return nil }
        let c = conflicts[selected]
        var base = ""
        if let j = originalOf[selected], let side = sides.base, j < side.regions.count, side.regions[j].count == 2 {
            let lines = side.text.components(separatedBy: "\n")
            let r = side.regions[j]
            base = lines[min(r[0], lines.count)..<min(r[1], lines.count)].joined(separator: "\n")
        }
        return (c.current, c.incoming, base)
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
        let index = selected
        let original = conflicts[index]
        let path = self.path, workdir = repository.workdir
        /// 返事を読めたら、ここに入れる（「Result に入れる」で使う）。
        final class Box { var proposal: Proposal? }
        let box = Box()
        AssistantPanel.show(
            title: L("Conflict Resolution"), over: view.window, directory: workdir, useTitle: L("Put in Result"),
            onUse: { [weak self] _ in
            guard let self, let proposal = box.proposal else { return }
            applyProposal(proposal.text, to: original)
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

    /// 提案で、そのコンフリクト（マーカーを含む行）を置き換える。Undo で戻せる。コンフリクトが動いていれば
    /// 中身で探し直す。
    private func applyProposal(_ text: String, to original: ConflictRegions.Conflict) {
        guard let c = conflicts.first(where: { $0.current == original.current && $0.incoming == original.incoming })
            ?? conflicts.first(where: { $0.lines == original.lines })
        else { return NSSound.beep() }
        let old = result.string
        var lines = old.components(separatedBy: "\n")
        let start = min(c.lines[0], lines.count), end = min(c.lines[1], lines.count)
        var replacement = text.components(separatedBy: "\n")
        if replacement.last == "" { replacement.removeLast() }
        lines.replaceSubrange(start..<end, with: replacement)
        replace(old: old, with: lines.joined(separator: "\n"))
        updateConflicts()
        note.stringValue = L("Put in the AI’s suggestion (⌘Z to undo).")
        refitBar()
    }

    // MARK: - 編集と選択

    func textDidChange(_ notification: Notification) {
        guard notification.object as? NSTextView === result else { return }
        // 打つたびに解析しないよう、少し待ってから読み直す。
        reparse?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            updateConflicts()
            colorSyntax(result)
        }
        reparse = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    /// 欄でクリックした位置のコンフリクトを選ぶ。
    func textViewDidChangeSelection(_ notification: Notification) {
        guard let text = notification.object as? NSTextView, !conflicts.isEmpty else { return }
        let location = text.selectedRange().location
        let starts = lineStarts(of: text)
        let line = (starts.lastIndex { $0 <= location } ?? 0)
        var index: Int?
        if text === result {
            index = conflicts.firstIndex { $0.lines[0] <= line && line < $0.lines[1] }
        } else {
            let side = text === incoming ? sides.incoming : text === current ? sides.current : sides.base
            if let j = side?.regions.firstIndex(where: { $0[0] <= line && line < max($0[1], $0[0] + 1) }) {
                index = originalOf.firstIndex { $0 == j }
            }
        }
        if let index, index != selected {
            selected = index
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
        // 解決を当てた直後なら、残りの数を読み直してから確かめる。
        guard !settling else { return whenSettled { [weak self] in self?.saveAndResolve() } }
        guard !conflicts.isEmpty else { return save(stage: true) }
        Task { @MainActor in
            guard await actions.confirm(
                L("Mark as resolved with %ld conflicts left?", conflicts.count), message: L("The conflict markers stay in the file."),
                ok: L("Mark Resolved"), in: view.window) else { return }
            save(stage: true)
        }
    }

    private func save(stage: Bool) {
        let text = result.string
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
    var onWidthChange: (() -> Void)?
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

/// 左右の欄と Result の間の帯。コンフリクトごとに、欄の行範囲と Result の行範囲を曲線でつなぎ、欄の側に
/// その側で解決する矢印（≫・≪）を出す。
private final class ConflictBand: NSView {
    enum Side { case ours, theirs }
    let side: Side
    weak var owner: MergeEditorViewController?
    /// 矢印の押せる範囲と、そのコンフリクト。
    private var arrows: [(NSRect, Int)] = []

    init(side: Side) {
        self.side = side
        super.init(frame: .zero)
        // 上下にはみ出したコンフリクトの曲線を、見出しや操作の帯の上に描かない。
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // 読む面と同じ色（窓に 1 枚の地を敷いていれば塗らない）。
        BackdropSettings.of(window).paneColor.setFill()
        bounds.fill(using: .copy)
        arrows.removeAll()
        guard let owner else { return }
        owner.noteDrawn()
        let sideText = owner.sideText(side), result = owner.resultText
        let color = SyntaxColors.diff[side == .ours ? .current : .incoming] ?? (side == .ours ? DiffColor.current : .incoming).standard
        for region in owner.bandRegions(side) {
            let s0 = owner.y(ofLine: region.side.lowerBound, in: sideText)
            let s1 = max(s0 + 2, owner.y(ofLine: region.side.upperBound, in: sideText))
            let r0 = owner.y(ofLine: region.result.lowerBound, in: result)
            let r1 = owner.y(ofLine: region.result.upperBound, in: result)
            // 左の帯は左が欄・右が Result、右の帯はその逆。
            let (l0, l1, rr0, rr1) = side == .ours ? (s0, s1, r0, r1) : (r0, r1, s0, s1)
            guard max(l1, rr1) >= 0, min(l0, rr0) <= bounds.height else { continue }
            let w = bounds.width
            let path = NSBezierPath()
            path.move(to: NSPoint(x: 0, y: l0))
            path.curve(to: NSPoint(x: w, y: rr0), controlPoint1: NSPoint(x: w / 2, y: l0), controlPoint2: NSPoint(x: w / 2, y: rr0))
            path.line(to: NSPoint(x: w, y: rr1))
            path.curve(to: NSPoint(x: 0, y: l1), controlPoint1: NSPoint(x: w / 2, y: rr1), controlPoint2: NSPoint(x: w / 2, y: l1))
            path.close()
            color.withAlphaComponent(region.selected ? 0.35 : 0.16).setFill()
            path.fill()
            color.withAlphaComponent(0.5).setStroke()
            path.lineWidth = 1
            path.stroke()
            // 欄の側の上端に、その側で解決する矢印。
            let arrow = side == .ours ? "≫" : "≪"
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: color,
            ]
            let size = (arrow as NSString).size(withAttributes: attrs)
            let x = side == .ours ? 2 : w - size.width - 2
            let rect = NSRect(x: x, y: s0, width: size.width, height: size.height)
            (arrow as NSString).draw(at: rect.origin, withAttributes: attrs)
            arrows.append((rect.insetBy(dx: -4, dy: -2), region.index))
        }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let hit = arrows.first(where: { $0.0.contains(point) }) else { return }
        owner?.acceptFromBand(hit.1, side: side)
    }

    override func resetCursorRects() {
        for (rect, _) in arrows { addCursorRect(rect, cursor: .pointingHand) }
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
