import AppKit

/// AI の会話の出し方（Settings の AI と、欄のメニューで選ぶ。アプリの設定）。
enum AssistantLayout: String, CaseIterable, Identifiable {
    /// 窓の右の列。
    case column
    /// 中身の上に浮くカード（動かせる・大きさを変えられる・たためる）。
    case card

    var id: String { rawValue }
    var title: String { self == .column ? L("Right Column") : L("Floating Card") }
}

extension Notification.Name {
    /// AI の会話の出し方が変わった。
    static let assistantLayoutChanged = Notification.Name("assistantLayoutChanged")
}

extension Settings {
    static var assistantLayout: AssistantLayout {
        get { UserDefaults.standard.string(forKey: "assistantLayout").flatMap(AssistantLayout.init) ?? .column }
        set {
            guard newValue != assistantLayout else { return }
            UserDefaults.standard.set(newValue.rawValue, forKey: "assistantLayout")
            NotificationCenter.default.post(name: .assistantLayoutChanged, object: nil)
        }
    }
}

/// AI に問い合わせて、窓の AI の欄に会話として出す。
@MainActor enum AssistantPanel {
    /// `work` を実行して返事を出す。`useTitle` と `onUse` を渡すと「使う」ボタンを出す（結果を画面に入れる）。
    /// `directory`（手元のリポジトリ）を渡すと、AI がそこのファイルを読め、Claude Code に引き継げる。
    static func show(
        title: String, over window: NSWindow?, directory: String?, useTitle: String? = nil, onUse: ((String) -> Void)? = nil,
        work: @escaping AssistantChat.Work
    ) {
        let chat = AssistantChat(title: title, directory: directory, useTitle: useTitle, onUse: onUse, work: work)
        AssistantDock.forWindow(window).add(chat)
    }
}

/// 窓ごとの AI の欄。会話をいくつか持ち（履歴のメニューで切り替える）、1 つを見せる。リポジトリの窓では、設定に
/// 合わせて右の列（`column`）か、中身の上に浮くカード（`card`）に出す。右の列のときは、ツールバーをその境で区切り、
/// 列の上に会話の名前・履歴・新しい会話を出す。リポジトリの窓でなければ（Settings の試しなど）、小さな窓に出す。
@MainActor final class AssistantDock: NSObject {
    private static var docks: [ObjectIdentifier: AssistantDock] = [:]
    /// 1 つの欄に残す会話の数（古いものから外す）。
    private static let keep = 10

    private weak var window: NSWindow?
    /// 右の列を置く分割（窓の外側の分割）。
    private weak var split: NSSplitViewController?
    /// カードを載せるビュー（窓の中身。ステータスバーを含む）。
    private weak var overlay: NSView?
    /// 列の上に会話の操作を出すツールバー。
    private weak var toolbar: MainToolbar?
    /// 手元のリポジトリ（新しい会話で AI に読ませる場所）。
    private let directory: String?
    private let pane = AssistantPane()
    private var chats: [AssistantChat] = []
    private var current: AssistantChat?
    /// 右の列（窓にいつも置き、隠すときはたたむ）と、その中身の入れ物。
    private var columnItem: NSSplitViewItem?
    private let columnHost = NSViewController()
    private var card: AssistantCard?
    private var pill: AssistantPill?
    /// カードの置き場所（`overlay` の中）。窓ごとに覚える。
    private var cardFrame: NSRect?
    private var collapsed = false
    /// リポジトリの窓でないときの小さな窓。
    private var panel: NSPanel?

    /// リポジトリの窓の欄を作る（窓を組み立てたとき）。右の列は、たたんだまま分割に足しておく。
    static func register(window: NSWindow, split: NSSplitViewController, overlay: NSView, toolbar: MainToolbar, directory: String?) {
        let dock = AssistantDock(window: window, split: split, overlay: overlay, toolbar: toolbar, directory: directory)
        docks[ObjectIdentifier(window)] = dock
        toolbar.assistantDock = dock
    }

    /// `window` の欄。リポジトリの窓でなければ、小さな窓に出す欄を作る。
    static func forWindow(_ window: NSWindow?) -> AssistantDock {
        docks = docks.filter { $0.value.window != nil }
        if let window, let dock = docks[ObjectIdentifier(window)] { return dock }
        return AssistantDock(window: nil, split: nil, overlay: nil, toolbar: nil, directory: nil)
    }

    /// リポジトリの窓の欄（なければ nil）。
    static func existing(for window: NSWindow?) -> AssistantDock? {
        window.flatMap { docks[ObjectIdentifier($0)] }
    }

    private init(window: NSWindow?, split: NSSplitViewController?, overlay: NSView?, toolbar: MainToolbar?, directory: String?) {
        self.window = window
        self.split = split
        self.overlay = overlay
        self.toolbar = toolbar
        self.directory = directory
        super.init()
        pane.dock = self
        columnHost.view = NSView()
        if let split {
            let item = NSSplitViewItem(inspectorWithViewController: columnHost)
            item.minimumThickness = 280
            item.maximumThickness = 640
            item.canCollapse = true
            item.isCollapsed = true
            // 窓の大きさを変えたとき、列の幅は保ち、中身の側を伸び縮みさせる。
            item.holdingPriority = .init(260)
            split.addSplitViewItem(item)
            columnItem = item
        }
        if let window {
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: window)
        }
        if let overlay {
            overlay.postsFrameChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(overlayResized), name: NSView.frameDidChangeNotification, object: overlay)
        }
        NotificationCenter.default.addObserver(
            self, selector: #selector(layoutChanged), name: .assistantLayoutChanged, object: nil)
    }

    /// 今の出し方（リポジトリの窓でなければ小さな窓）。
    private enum Placement { case column, card, panel }
    private var placement: Placement {
        guard overlay != nil else { return .panel }
        return Settings.assistantLayout == .column && split != nil ? .column : .card
    }

    /// 欄が見えている（カードをたたんでいるときは見えていない）。
    var isShown: Bool {
        switch placement {
        case .column: columnItem.map { !$0.isCollapsed } ?? false
        case .card: card != nil && !collapsed
        case .panel: panel?.isVisible ?? false
        }
    }

    var currentChat: AssistantChat? { current }
    var canUseColumn: Bool { split != nil }

    /// ✨ の会話を足して見せ、問い合わせる。中身のない新しい会話は外す。
    func add(_ chat: AssistantChat) {
        insert(chat)
        show()
        chat.start()
    }

    private func insert(_ chat: AssistantChat) {
        chat.onFinish = { [weak self] chat in self?.remove(chat) }
        chat.onTitleChange = { [weak self] _ in self?.updateTitle() }
        chats.removeAll { $0.isBlank && $0 !== chat }
        chats.append(chat)
        while chats.count > Self.keep, let old = chats.first, old !== chat {
            old.cancel()
            chats.removeFirst()
        }
        select(chat)
    }

    /// 新しい会話（空）を始める。今の会話がまだ空なら、それに入る。
    func newConversation() {
        if let current, current.isBlank {
            show()
            return
        }
        insert(AssistantChat(blankIn: directory))
        show()
    }

    func select(_ chat: AssistantChat) {
        current = chat
        pane.show(chat)
        updateTitle()
        chat.focusInput()
    }

    /// 会話を外す（「使う」を押した・閉じた）。残りがなければ欄を閉じる。
    func remove(_ chat: AssistantChat) {
        chat.cancel()
        chats.removeAll { $0 === chat }
        if current === chat {
            current = chats.last
            pane.show(current)
            updateTitle()
        }
        if chats.isEmpty { hide() }
    }

    func toggle() {
        if isShown { hide() } else { show() }
    }

    /// 欄を出す（カードをたたんでいれば開く）。会話がなければ新しい会話を始める。
    func show() {
        if chats.isEmpty {
            let chat = AssistantChat(blankIn: directory)
            chat.onTitleChange = { [weak self] _ in self?.updateTitle() }
            chats.append(chat)
            current = chat
            pane.show(chat)
        }
        switch placement {
        case .column:
            removeCard()
            showColumn()
        case .card:
            hideColumn(animated: false)
            collapsed = false
            showCard()
        case .panel:
            showPanel()
        }
        updateTitle()
        current?.focusInput()
    }

    /// 欄を隠す（会話は残す）。
    func hide() {
        switch placement {
        case .column: hideColumn(animated: true)
        case .card: removeCard()
        case .panel: panel?.close()
        }
        updateToolbar()
    }

    /// 欄の名前（今の会話の名前）を、見出しとツールバーに出す。
    private func updateTitle() {
        pane.title = current?.title ?? "AI"
        updateToolbar()
    }

    /// 右の列が見えている間だけ、ツールバーの列の上に会話の操作を出す。
    private func updateToolbar() {
        let shown = placement == .column && (columnItem.map { !$0.isCollapsed } ?? false)
        toolbar?.setAssistantSection(shown: shown, title: current?.title ?? "AI")
    }

    /// カードをたたんで札にする。
    func collapse() {
        guard placement == .card, let card, let overlay else { return }
        cardFrame = card.frame
        card.removeFromSuperview()
        self.card = nil
        collapsed = true
        let pill = AssistantPill()
        pill.onOpen = { [weak self] in self?.expand() }
        pill.onMoved = { [weak self] in self?.pillMoved() }
        overlay.addSubview(pill)
        let size = pill.fittingSize
        let anchor = cardFrame ?? overlay.bounds
        pill.frame = clamp(NSRect(x: anchor.maxX - size.width, y: anchor.minY, width: size.width, height: size.height), in: overlay)
        self.pill = pill
    }

    private func expand() {
        guard let pill else { return show() }
        // 札の右下にカードの右下を合わせる。
        if let frame = cardFrame {
            cardFrame = NSRect(x: pill.frame.maxX - frame.width, y: pill.frame.minY, width: frame.width, height: frame.height)
        }
        show()
    }

    private func pillMoved() {
        guard let pill, let frame = cardFrame else { return }
        cardFrame = NSRect(x: pill.frame.maxX - frame.width, y: pill.frame.minY, width: frame.width, height: frame.height)
    }

    @objc private func layoutChanged() {
        guard overlay != nil else { return }
        let shown = card != nil || pill != nil || (columnItem.map { !$0.isCollapsed } ?? false)
        removeCard()
        hideColumn(animated: false)
        if shown { show() } else { updateToolbar() }
    }

    // MARK: 右の列

    private func showColumn() {
        guard let item = columnItem, let split else { return }
        pane.hostedIn = .column
        host(pane, in: columnHost.view)
        guard item.isCollapsed else { return updateToolbar() }
        item.isCollapsed = false
        let width = UserDefaults.standard.object(forKey: "assistantColumnWidth") as? Double ?? 360
        let index = split.splitViewItems.count - 2
        split.splitView.setPosition(split.splitView.bounds.width - CGFloat(width) - split.splitView.dividerThickness, ofDividerAt: index)
        updateColumnBackground()
        updateToolbar()
    }

    /// 窓の後ろを透かすか（窓の背景の設定。リポジトリの窓が当てるたびに渡す）。
    private var clearsBackground = false

    /// 窓の背景を当てた。透かすときは、右の列（インスペクタ）の面も透かす。
    func applyBackdrop(clear: Bool) {
        clearsBackground = clear
        updateColumnBackground()
    }

    /// インスペクタは中身をガラスの面（macOS 26）で包む。透かすときは、そのガラスを透明なもの（`.clear`）にする。
    private func updateColumnBackground() {
        guard #available(macOS 26.0, *) else { return }
        var v: NSView? = columnHost.view
        while let view = v, !(view is NSSplitView) {
            if let glass = view as? NSGlassEffectView {
                glass.style = clearsBackground ? .clear : .regular
            }
            v = view.superview
        }
    }

    private func hideColumn(animated: Bool) {
        guard let item = columnItem, !item.isCollapsed else { return }
        UserDefaults.standard.set(Double(columnHost.view.frame.width), forKey: "assistantColumnWidth")
        if animated { item.animator().isCollapsed = true } else { item.isCollapsed = true }
        // 列の分の幅を中身に戻してから、カードの置き場所を決める。
        if !animated { split?.view.layoutSubtreeIfNeeded() }
        updateToolbar()
    }

    /// 欄の中身を `container` いっぱいに置く。
    private func host(_ pane: AssistantPane, in container: NSView) {
        guard pane.view.superview !== container else { return }
        pane.view.removeFromSuperview()
        pane.view.translatesAutoresizingMaskIntoConstraints = true
        pane.view.autoresizingMask = [.width, .height]
        pane.view.frame = container.bounds
        container.addSubview(pane.view)
    }

    // MARK: 浮くカード

    private func showCard() {
        guard let overlay else { return }
        pill?.removeFromSuperview()
        pill = nil
        pane.hostedIn = .card
        if card == nil {
            pane.view.removeFromSuperview()
            let card = AssistantCard(content: pane.view)
            card.onChanged = { [weak self, weak card] in
                guard let self, let card else { return }
                cardFrame = card.frame
                UserDefaults.standard.set(NSStringFromSize(card.frame.size), forKey: "assistantCardSize")
            }
            overlay.addSubview(card)
            card.frame = clamp(cardFrame ?? defaultCardFrame(in: overlay), in: overlay)
            cardFrame = card.frame
            self.card = card
        }
        pane.header.dragTarget = card
        updateToolbar()
    }

    private func removeCard() {
        if let card {
            cardFrame = card.frame
            card.removeFromSuperview()
        }
        card = nil
        pill?.removeFromSuperview()
        pill = nil
        pane.header.dragTarget = nil
        collapsed = false
    }

    /// 右下に、前に使った大きさで。
    private func defaultCardFrame(in overlay: NSView) -> NSRect {
        var size = NSSize(width: 380, height: 480)
        if let saved = UserDefaults.standard.string(forKey: "assistantCardSize") {
            let s = NSSizeFromString(saved)
            if s.width >= AssistantCard.minimumSize.width, s.height >= AssistantCard.minimumSize.height { size = s }
        }
        let area = Self.area(of: overlay)
        let y = overlay.isFlipped ? area.maxY - size.height - 16 : area.minY + 16
        return NSRect(x: area.maxX - size.width - 16, y: y, width: size.width, height: size.height)
    }

    /// カード・札を置ける範囲（ツールバーの下）。
    static func area(of overlay: NSView) -> NSRect {
        let top = overlay.safeAreaInsets.top
        var rect = overlay.bounds
        rect.size.height -= top
        if overlay.isFlipped { rect.origin.y += top }
        return rect
    }

    /// 範囲の中に収める（大きすぎれば縮める）。
    func clamp(_ frame: NSRect, in overlay: NSView) -> NSRect {
        let area = Self.area(of: overlay)
        var f = frame
        f.size.width = min(f.width, area.width)
        f.size.height = min(f.height, area.height)
        f.origin.x = min(max(f.minX, area.minX), area.maxX - f.width)
        f.origin.y = min(max(f.minY, area.minY), area.maxY - f.height)
        return f.integral
    }

    @objc private func overlayResized() {
        guard let overlay else { return }
        if let card {
            let size = AssistantCard.minimumSize
            var f = card.frame
            f.size.width = max(f.width, min(size.width, overlay.bounds.width))
            f.size.height = max(f.height, min(size.height, overlay.bounds.height))
            card.frame = clamp(f, in: overlay)
        }
        if let pill { pill.frame = clamp(pill.frame, in: overlay) }
    }

    // MARK: 小さな窓（リポジトリの窓でないとき）

    private func showPanel() {
        pane.hostedIn = .panel
        if panel == nil {
            let panel = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
                styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
            panel.isReleasedWhenClosed = false
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.contentViewController = pane
            panel.setContentSize(NSSize(width: 520, height: 560))
            if let key = NSApp.keyWindow {
                panel.setFrameOrigin(NSPoint(x: key.frame.midX - 260, y: key.frame.midY - 280))
            } else {
                panel.center()
            }
            NotificationCenter.default.addObserver(
                self, selector: #selector(windowWillClose), name: NSWindow.willCloseNotification, object: panel)
            self.panel = panel
            // 小さな窓の欄は、閉じるまで自分で残る。
            Self.floating.append(self)
        }
        panel?.makeKeyAndOrderFront(nil)
    }

    private static var floating: [AssistantDock] = []

    @objc private func windowWillClose(_ note: Notification) {
        for chat in chats { chat.cancel() }
        chats.removeAll()
        current = nil
        if let window = note.object as? NSWindow { Self.docks[ObjectIdentifier(window)] = nil }
        Self.floating.removeAll { $0 === self }
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: 会話のメニュー

    /// 会話の一覧（新しいものが上）、新しい会話、出し方、今の会話を閉じる。
    func menu() -> NSMenu {
        let menu = NSMenu()
        if overlay != nil {
            let new = NSMenuItem(title: L("New Conversation"), action: #selector(newFromMenu), keyEquivalent: "")
            new.target = self
            new.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: nil)
            menu.addItem(new)
        }
        let shown = chats.filter { !$0.isBlank || $0 === current }
        if !shown.isEmpty {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .short
            for chat in shown.reversed() {
                let item = NSMenuItem(title: chat.title ?? "", action: #selector(selectChat(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = chat
                item.state = chat === current ? .on : .off
                item.subtitle = formatter.localizedString(for: chat.started, relativeTo: Date())
                menu.addItem(item)
            }
        }
        if overlay != nil {
            menu.addItem(.separator())
            for layout in AssistantLayout.allCases {
                let item = NSMenuItem(title: layout.title, action: #selector(chooseLayout(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = layout.rawValue
                item.state = Settings.assistantLayout == layout ? .on : .off
                if layout == .column, split == nil { item.action = nil }
                menu.addItem(item)
            }
        }
        if let current, !current.isBlank {
            menu.addItem(.separator())
            let close = NSMenuItem(title: L("Close Conversation"), action: #selector(closeCurrent), keyEquivalent: "")
            close.target = self
            menu.addItem(close)
        }
        return menu
    }

    @objc private func newFromMenu() { newConversation() }

    @objc private func selectChat(_ sender: NSMenuItem) {
        if let chat = sender.representedObject as? AssistantChat { select(chat) }
    }

    @objc private func chooseLayout(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let layout = AssistantLayout(rawValue: raw) {
            Settings.assistantLayout = layout
        }
    }

    @objc private func closeCurrent() {
        if let current { remove(current) }
    }

    /// 見出しの右のボタン（カードはたたむ、列は隠す、小さな窓は閉じる）。
    func hideFromHeader() {
        if placement == .card { collapse() } else { hide() }
    }
}

/// 欄の中身: 見出し（会話の名前・履歴・新しい会話・隠す）と、今の会話。右の列では、見出しの代わりにツールバーの
/// 列の上に同じものを出すので、見出しは隠す。
final class AssistantPane: NSViewController {
    enum Host { case column, card, panel }

    weak var dock: AssistantDock?
    let header = AssistantHeader()
    private let titleLabel = NSTextField(labelWithString: "AI")
    private let historyButton = NSButton()
    private let newButton = NSButton()
    private let hideButton = NSButton()
    private let body = NSView()
    private weak var shown: AssistantChat?
    private var headerHeight: NSLayoutConstraint!

    var hostedIn: Host = .column {
        didSet { updateHeader() }
    }

    override var title: String? {
        didSet { if isViewLoaded { titleLabel.stringValue = title ?? "AI" } }
    }

    override func loadView() {
        let view = NSView()
        let icon = NSImageView(image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .controlAccentColor
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (b, symbol, tip) in [
            (historyButton, "clock.arrow.circlepath", L("Conversations and Layout")),
            (newButton, "square.and.pencil", L("New Conversation")),
            (hideButton, "minus", L("Collapse")),
        ] {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)
            b.isBordered = false
            b.contentTintColor = .secondaryLabelColor
            b.target = self
            b.toolTip = tip
        }
        historyButton.action = #selector(showMenu(_:))
        newButton.action = #selector(newConversation)
        hideButton.action = #selector(hide)
        let row = NSStackView(views: [icon, titleLabel, NSView(), historyButton, newButton, hideButton])
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(row)
        header.clipsToBounds = true
        for v in [header, body] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        headerHeight = header.heightAnchor.constraint(equalToConstant: 34)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            headerHeight,
            row.leadingAnchor.constraint(equalTo: header.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            row.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            body.topAnchor.constraint(equalTo: header.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        self.view = view
        titleLabel.stringValue = title ?? "AI"
        updateHeader()
    }

    /// 会話を出す。
    func show(_ chat: AssistantChat?) {
        _ = view
        if let shown, shown !== chat {
            shown.view.removeFromSuperview()
            shown.removeFromParent()
        }
        shown = chat
        if let chat, chat.view.superview !== body {
            addChild(chat)
            chat.view.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(chat.view)
            NSLayoutConstraint.activate([
                chat.view.topAnchor.constraint(equalTo: body.topAnchor),
                chat.view.leadingAnchor.constraint(equalTo: body.leadingAnchor),
                chat.view.trailingAnchor.constraint(equalTo: body.trailingAnchor),
                chat.view.bottomAnchor.constraint(equalTo: body.bottomAnchor),
            ])
        }
    }

    private func updateHeader() {
        guard isViewLoaded else { return }
        // 右の列では、ツールバーの列の上に同じものを出す。
        header.isHidden = hostedIn == .column
        headerHeight.constant = hostedIn == .column ? 0 : 34
        newButton.isHidden = hostedIn == .panel
        switch hostedIn {
        case .card:
            hideButton.image = NSImage(systemSymbolName: "minus", accessibilityDescription: L("Collapse"))
            hideButton.toolTip = L("Collapse")
        case .column:
            hideButton.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: L("Hide AI"))
            hideButton.toolTip = L("Hide AI") + " (⌥⌘0)"
        case .panel:
            hideButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: L("Close"))
            hideButton.toolTip = L("Close")
        }
    }

    @objc private func showMenu(_ sender: NSButton) {
        guard let menu = dock?.menu() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func newConversation() { dock?.newConversation() }

    @objc private func hide() { dock?.hideFromHeader() }
}

/// 欄の見出し。カードのときは、つかんでカードを動かす。
final class AssistantHeader: NSView {
    weak var dragTarget: AssistantCard?

    override func mouseDown(with event: NSEvent) {
        guard let dragTarget else { return super.mouseDown(with: event) }
        dragTarget.trackMove(from: event)
    }

    override func resetCursorRects() {
        if dragTarget != nil { addCursorRect(bounds, cursor: .openHand) }
    }
}

/// 中身の上に浮くカード。見出しで動かし、ふちで大きさを変える。
final class AssistantCard: NSView {
    /// つかんだふち。
    struct Edges: OptionSet {
        let rawValue: Int
        static let minX = Edges(rawValue: 1), maxX = Edges(rawValue: 2), minY = Edges(rawValue: 4), maxY = Edges(rawValue: 8)
    }

    static let minimumSize = NSSize(width: 260, height: 220)
    /// 動かした・大きさを変えた。
    var onChanged: (() -> Void)?
    private let effect = NSVisualEffectView()
    private let grip: CGFloat = 5

    init(content: NSView) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.shadowOpacity = 0.22
        layer?.shadowRadius = 12
        layer?.shadowOffset = NSSize(width: 0, height: -4)
        effect.material = .popover
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 12
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.5
        effect.autoresizingMask = [.width, .height]
        addSubview(effect)
        content.translatesAutoresizingMaskIntoConstraints = true
        content.autoresizingMask = [.width, .height]
        content.frame = effect.bounds
        effect.addSubview(content)
        updateBorder()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        effect.frame = bounds
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 12, cornerHeight: 12, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            effect.layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    /// ふちに当たるところ（大きさを変える）。
    private func edges(at point: NSPoint) -> Edges {
        var set: Edges = []
        if point.x < grip { set.insert(.minX) }
        if point.x > bounds.width - grip { set.insert(.maxX) }
        if point.y < grip { set.insert(.minY) }
        if point.y > bounds.height - grip { set.insert(.maxY) }
        return set
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, frame.contains(point) else { return super.hitTest(point) }
        let local = convert(point, from: superview)
        return edges(at: local).isEmpty ? super.hitTest(point) : self
    }

    override func resetCursorRects() {
        let w = bounds.width, h = bounds.height
        addCursorRect(NSRect(x: 0, y: grip, width: grip, height: h - 2 * grip), cursor: .resizeLeftRight)
        addCursorRect(NSRect(x: w - grip, y: grip, width: grip, height: h - 2 * grip), cursor: .resizeLeftRight)
        addCursorRect(NSRect(x: grip, y: 0, width: w - 2 * grip, height: grip), cursor: .resizeUpDown)
        addCursorRect(NSRect(x: grip, y: h - grip, width: w - 2 * grip, height: grip), cursor: .resizeUpDown)
    }

    override func mouseDown(with event: NSEvent) {
        let set = edges(at: convert(event.locationInWindow, from: nil))
        guard !set.isEmpty else { return super.mouseDown(with: event) }
        track(event) { start, dx, dy in
            var f = start
            if set.contains(.minX) { f.origin.x += dx; f.size.width -= dx }
            if set.contains(.maxX) { f.size.width += dx }
            if set.contains(.minY) { f.origin.y += dy; f.size.height -= dy }
            if set.contains(.maxY) { f.size.height += dy }
            // 小さくしすぎたら、動かしているふちのほうで止める。
            let m = Self.minimumSize
            if f.width < m.width {
                if set.contains(.minX) { f.origin.x = start.maxX - m.width }
                f.size.width = m.width
            }
            if f.height < m.height {
                if set.contains(.minY) { f.origin.y = start.maxY - m.height }
                f.size.height = m.height
            }
            return f
        }
    }

    /// 見出しをつかんで動かす。
    func trackMove(from event: NSEvent) {
        NSCursor.closedHand.push()
        defer { NSCursor.pop() }
        track(event) { start, dx, dy in start.offsetBy(dx: dx, dy: dy) }
    }

    /// 放すまで追う。`apply` は元の枠と動いた量（親の座標の向き）から、新しい枠を返す。
    private func track(_ event: NSEvent, apply: (NSRect, CGFloat, CGFloat) -> NSRect) {
        guard let window, let superview else { return }
        let start = event.locationInWindow
        let startFrame = frame
        let flip: CGFloat = superview.isFlipped ? -1 : 1
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let dx = e.locationInWindow.x - start.x, dy = (e.locationInWindow.y - start.y) * flip
            frame = clampInParent(apply(startFrame, dx, dy))
            if e.type == .leftMouseUp { break }
        }
        window.invalidateCursorRects(for: self)
        onChanged?()
    }

    private func clampInParent(_ f: NSRect) -> NSRect {
        guard let superview else { return f }
        let area = AssistantDock.area(of: superview)
        var f = f
        f.size.width = min(f.width, area.width)
        f.size.height = min(f.height, area.height)
        f.origin.x = min(max(f.minX, area.minX), area.maxX - f.width)
        f.origin.y = min(max(f.minY, area.minY), area.maxY - f.height)
        return f.integral
    }
}

/// たたんだカードの札。押すと開き、つかんで動かせる。
final class AssistantPill: NSView {
    var onOpen: (() -> Void)?
    var onMoved: (() -> Void)?
    private let effect = NSVisualEffectView()

    init() {
        super.init(frame: .zero)
        // カードと同じ面（浮いていると分かるよう、縁と影を付ける）。
        effect.material = .popover
        effect.blendingMode = .withinWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.5
        let icon = NSImageView(image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) ?? NSImage())
        icon.contentTintColor = .controlAccentColor
        let label = NSTextField(labelWithString: "AI")
        label.font = .systemFont(ofSize: 12, weight: .medium)
        let row = NSStackView(views: [icon, label])
        row.spacing = 4
        for v in [effect, row] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        addSubview(effect)
        effect.addSubview(row)
        NSLayoutConstraint.activate([
            effect.topAnchor.constraint(equalTo: topAnchor),
            effect.bottomAnchor.constraint(equalTo: bottomAnchor),
            effect.leadingAnchor.constraint(equalTo: leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: trailingAnchor),
            effect.heightAnchor.constraint(equalToConstant: 28),
            row.centerYAnchor.constraint(equalTo: effect.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -12),
        ])
        wantsLayer = true
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 6
        layer?.shadowOffset = NSSize(width: 0, height: -2)
        updateBorder()
        toolTip = L("Show AI") + " (⌥⌘0)"
        setAccessibilityRole(.button)
        setAccessibilityLabel(L("Show AI"))
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 14, cornerHeight: 14, transform: nil)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorder()
    }

    private func updateBorder() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            effect.layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func mouseDown(with event: NSEvent) {
        guard let window, let superview else { return }
        let start = event.locationInWindow
        let startFrame = frame
        let flip: CGFloat = superview.isFlipped ? -1 : 1
        var moved = false
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let dx = e.locationInWindow.x - start.x, dy = (e.locationInWindow.y - start.y) * flip
            if abs(dx) + abs(dy) > 3 { moved = true }
            if moved {
                let area = AssistantDock.area(of: superview)
                var f = startFrame.offsetBy(dx: dx, dy: dy)
                f.origin.x = min(max(f.minX, area.minX), area.maxX - f.width)
                f.origin.y = min(max(f.minY, area.minY), area.maxY - f.height)
                frame = f.integral
            }
            if e.type == .leftMouseUp { break }
        }
        if moved { onMoved?() } else { onOpen?() }
    }
}
