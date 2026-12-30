import AmonhenKit
import AppKit

/// 整形した Markdown の見出し 1 つ（目次の行）。
struct MarkdownHeading {
    /// 文書の中の見出しの番号（閉じた `<details>` の中・消したものも数える。`.amonhenHeading` の値）。
    let index: Int
    let level: Int
    let title: String
    /// リンクの先としての名前（`#install` の install）。
    let anchor: String?
    /// この見出しを包む `<details>` の番号（外から順。飛ぶときに開く）。
    let details: [Int]

    /// 文書の順の見出し。差分のプレビューなら、消したブロックの見出しは除く（今の文書にない）。
    static func list(_ blocks: [MarkdownBlock], marks: [MarkdownDiffEntry]?) -> [MarkdownHeading] {
        var headings: [MarkdownHeading] = []
        var index = 0, detailsIndex = 0
        func visit(_ blocks: [MarkdownBlock], details: [Int], removed: Bool) {
            for block in blocks {
                switch block {
                case .heading(let level, let runs, _, let anchor):
                    if !removed {
                        headings.append(MarkdownHeading(
                            index: index, level: level, title: title(runs), anchor: anchor, details: details))
                    }
                    index += 1
                case .quote(_, let inner), .footnote(_, let inner): visit(inner, details: details, removed: removed)
                case .list(_, let items): for item in items { visit(item.blocks, details: details, removed: removed) }
                case .details(_, _, let inner):
                    let own = detailsIndex
                    detailsIndex += 1
                    visit(inner, details: details + [own], removed: removed)
                default: break
                }
            }
        }
        for (i, block) in blocks.enumerated() { visit([block], details: [], removed: marks?[i].change == .removed) }
        return headings
    }

    /// 見出しの文字（絵だけなら代わりの文）。
    private static func title(_ runs: [MarkdownBlock.Run]) -> String {
        func joined(_ runs: [MarkdownBlock.Run]) -> String {
            runs.map { $0.lineBreak == true ? " " : $0.text }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let text = joined(runs.filter { $0.image == nil && $0.footnote == nil })
        return text.isEmpty ? joined(runs.filter { $0.footnote == nil }) : text
    }
}

/// 本文の右上の目盛り: 目次のアイコンの下に、見出し 1 つに線 1 本（深いほど短い）を並べ、読んでいる見出しの線に色を
/// 付ける。どこに乗せればよいか分かるように地を付け、いつも上端から始める。マウスを乗せると、目次の一覧が開く。線を
/// 押すとその見出しへ飛び、アイコンを押すと一覧を固定する・外す（固定しても
/// 目盛りは残る）。
@MainActor
final class MarkdownOutlineRail: NSView {
    /// 本文の右に取る幅（目盛りと、その左右の余白）。
    static let room: CGFloat = 34
    static let width: CGFloat = 26
    private static let iconHeight: CGFloat = 26
    private let levels: [Int]
    private var lines: (shown: [Int], step: CGFloat) = ([], 0)
    private let icon = AppIcons.image(symbol: "list.bullet.indent", size: 15)
    /// 読んでいる見出し。
    var current: Int? { didSet { if current != oldValue { needsDisplay = true } } }
    /// 一覧を開いている（地を濃くする）。
    var isOpen = false { didSet { if isOpen != oldValue { needsDisplay = true } } }
    /// マウスを乗せている線の見出し。
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    /// マウスが乗った（一覧を開く）。
    var onOpen: (() -> Void)?
    /// 線を押した（`headings` の中の位置）。
    var onChoose: ((Int) -> Void)?
    /// アイコンを押した。
    var onIcon: (() -> Void)?
    /// マウスが離れた。
    var onLeave: (() -> Void)?

    init(headings: [MarkdownHeading]) {
        let top = headings.map(\.level).min() ?? 1
        levels = headings.map { $0.level - top }
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(L("Table of Contents"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeInActiveApp], owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseEntered(with event: NSEvent) {
        // 文字を選ぶドラッグの途中では開かない。
        if NSEvent.pressedMouseButtons == 0 { onOpen?() }
    }
    override func mouseMoved(with event: NSEvent) {
        NSCursor.pointingHand.set()
        hovered = heading(at: convert(event.locationInWindow, from: nil).y)
    }
    override func mouseExited(with event: NSEvent) {
        hovered = nil
        onLeave?()
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        if let heading = heading(at: convert(event.locationInWindow, from: nil).y) { onChoose?(heading) } else { onIcon?() }
    }
    override func accessibilityPerformPress() -> Bool {
        onIcon?()
        return true
    }

    /// 上から `y` の所の線の見出し。アイコンの所なら nil。
    func heading(at y: CGFloat) -> Int? {
        guard y >= Self.iconHeight, !lines.shown.isEmpty, lines.step > 0 else { return nil }
        return lines.shown[min(Int((y - Self.iconHeight) / lines.step), lines.shown.count - 1)]
    }

    /// 線を引く見出しと、線の間隔。高さに入りきらなければ、深い見出しの線から省く。
    static func lines(levels: [Int], height: CGFloat) -> (shown: [Int], step: CGFloat) {
        let room = max(0, height)
        var shown = Array(levels.indices)
        var deepest = levels.max() ?? 0
        while deepest > 0, CGFloat(shown.count) * 5 > room {
            shown.removeAll { levels[$0] >= deepest }
            deepest -= 1
        }
        return (shown, shown.isEmpty ? 0 : min(10, room / CGFloat(shown.count)))
    }

    /// `height` までに収まるように線を決め、要る高さを返す。
    func fit(height: CGFloat) -> CGFloat {
        lines = Self.lines(levels: levels, height: height - Self.iconHeight - 6)
        needsDisplay = true
        return min(height, Self.iconHeight + 6 + CGFloat(lines.shown.count) * lines.step)
    }

    override func draw(_ dirtyRect: NSRect) {
        let back = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7, yRadius: 7)
        (isOpen ? NSColor.tertiarySystemFill : .quaternarySystemFill).setFill()
        back.fill()
        NSColor.separatorColor.setStroke()
        back.stroke()
        if let icon {
            let ink = isOpen ? NSColor.controlAccentColor : .labelColor
            let tinted = NSImage(size: icon.size, flipped: false) { rect in
                icon.draw(in: rect)
                ink.set()
                rect.fill(using: .sourceIn)
                return true
            }
            tinted.draw(
                in: NSRect(x: (bounds.width - icon.size.width) / 2, y: (Self.iconHeight - icon.size.height) / 2 + 1, width: icon.size.width, height: icon.size.height),
                from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let (shown, step) = lines
        // 省いた見出しを読んでいるときは、その前の、線のある見出しに付ける。
        let marked = current.flatMap { current in shown.last { $0 <= current } }
        var y = Self.iconHeight + step / 2
        for index in shown {
            let width = max(5, 16 - CGFloat(levels[index]) * 4), on = index == marked
            (on ? NSColor.controlAccentColor : index == hovered ? .labelColor : .secondaryLabelColor).setFill()
            let height: CGFloat = on || index == hovered ? 3 : 2
            NSBezierPath(
                roundedRect: NSRect(x: bounds.width - 5 - width, y: (y - 1).rounded(), width: width, height: height), xRadius: 1, yRadius: 1
            ).fill()
            y += step
        }
    }
}

/// 浮かせた一覧の地: 後ろの本文を、設定の透過率とぼかしで透かす。OS の素材（ガラスなど）はぼかしの強さを変えられない
/// ので、後ろにフィルターをかけて薄い地を重ねる。「透明度を下げる」では透かさない。
@MainActor
private final class OutlineBackground: NSView {
    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        update()
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: .outlineLookChanged, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(update), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { update() }

    @objc private func update() {
        guard let layer else { return }
        let opaque = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        layer.cornerRadius = 9
        layer.masksToBounds = true
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(opaque ? 1 : 1 - Settings.outlineTransparency).cgColor
        }
        let radius = opaque ? 0 : Settings.outlineBlur * 16
        guard radius > 0, let blur = CIFilter(name: "CIGaussianBlur") else { return backgroundFilters = [] }
        blur.setDefaults()
        blur.setValue(radius, forKey: kCIInputRadiusKey)
        backgroundFilters = [blur]
    }
}

/// 目次の一覧。ふだんは目盛りから開き、本文に重ねるので、後ろが透ける地にする。「固定」のメニューで、重ねたまま
/// 出しておくか、本文と目盛りの間の列にする（`isDocked`）かを選ぶ。
@MainActor
final class MarkdownOutlineCard: NSView, NSMenuDelegate {
    private let list: MarkdownOutlineList
    /// マウスが離れた。
    var onLeave: (() -> Void)?
    var current: Int? { didSet { if current != oldValue { list.select(current) } } }
    let fittingWidth: CGFloat
    var contentHeight: CGFloat { Self.headerHeight + list.contentHeight }
    private static let headerHeight: CGFloat = 32
    private let title = NSTextField(labelWithString: L("Table of Contents"))
    private let pin = NSPopUpButton(frame: .zero, pullsDown: true)
    /// 浮いているときの地。一覧の中に置くと、後ろのぼかしが一覧の中にしか効かないので、持ち主が一覧のすぐ後ろに並べる。
    let background: NSView = OutlineBackground()
    /// 浮いているときの影。一覧の地は透けるので、外側だけに描く。
    private let outerShadow = CALayer()
    override var frame: NSRect { didSet { background.frame = frame.insetBy(dx: 1, dy: 1) } }
    override var isHidden: Bool { didSet { background.isHidden = isHidden || isDocked } }
    /// 「固定」のメニューを開いている（マウスが外に出ても一覧を閉じない）。
    private(set) var isMenuOpen = false
    /// 本文の右の列にしているか。
    var isDocked = false {
        didSet {
            guard isDocked != oldValue else { return }
            updateLook()
        }
    }
    /// 列にする幅があるか（なければ「本文の横に固定」を選べない）。
    var canDock = true

    static let pinChanged = Notification.Name("MarkdownOutlinePinChanged")
    /// 一覧の固定のしかた: しない・本文に重ねる・本文の横の列。
    enum Pin: String { case none, over, beside }
    private static let pinKey = "MarkdownOutlinePin"
    private static let lastPinKey = "MarkdownOutlineLastPin"
    /// 今の固定のしかた（どの画面でも同じ選びで、覚える）。
    static var pinned: Pin {
        get { UserDefaults.standard.string(forKey: pinKey).flatMap(Pin.init) ?? .none }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: pinKey)
            if newValue != .none { UserDefaults.standard.set(newValue.rawValue, forKey: lastPinKey) }
            NotificationCenter.default.post(name: pinChanged, object: nil)
        }
    }
    /// 前に選んだ固定のしかた（目盛りのアイコンで固定するときに使う。初めは本文の横）。
    static var lastPin: Pin { UserDefaults.standard.string(forKey: lastPinKey).flatMap(Pin.init) ?? .beside }

    init(headings: [MarkdownHeading], onChoose: @escaping (MarkdownHeading) -> Void) {
        list = MarkdownOutlineList(headings: headings, onChoose: onChoose)
        _ = list.view // 一覧を作って、大きさを決める
        fittingWidth = list.fittingWidth
        super.init(frame: .zero)
        isHidden = true
        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        title.textColor = .secondaryLabelColor
        pin.bezelStyle = .accessoryBarAction
        pin.controlSize = .small
        pin.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        pin.imagePosition = .imageLeading
        pin.autoenablesItems = false
        pin.toolTip = L("Keep the table of contents open")
        pin.menu?.delegate = self
        for v in [title, pin, list.view] as [NSView] { addSubview(v) }
        wantsLayer = true
        layer?.masksToBounds = false
        outerShadow.shadowRadius = 8
        outerShadow.shadowOffset = CGSize(width: 0, height: -3)
        outerShadow.shadowColor = .black
        outerShadow.shadowOpacity = 0.3
        let mask = CAShapeLayer()
        mask.fillRule = .evenOdd
        outerShadow.mask = mask
        layer?.insertSublayer(outerShadow, at: 0)
        updateLook()
    }

    static func togglePin() { pinned = pinned == .none ? lastPin : .none }

    /// 選びが変わったので、ボタンの文字とメニューを合わせる。
    func pinChanged() { updateLook() }

    @objc private func choosePin(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let choice = Pin(rawValue: raw) { Self.pinned = choice }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items where item.representedObject as? String == Pin.beside.rawValue { item.isEnabled = canDock }
    }
    func menuWillOpen(_ menu: NSMenu) { isMenuOpen = true }
    func menuDidClose(_ menu: NSMenu) {
        isMenuOpen = false
        onLeave?()
    }

    private func updateLook() {
        let pinned = Self.pinned
        pin.removeAllItems()
        // 1 つ目の項目はボタンの見た目になる。
        pin.addItem(withTitle: pinned == .none ? L("Pin") : L("Pinned"))
        pin.item(at: 0)?.image = AppIcons.image(symbol: pinned == .none ? "pin" : "pin.fill", size: 13)
        for (choice, title) in [
            (Pin.none, L("Don't Pin")), (.over, L("Pin over the Text")), (.beside, L("Pin beside the Text")),
        ] {
            let item = NSMenuItem(title: title, action: #selector(choosePin), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.rawValue
            item.state = choice == pinned ? .on : .off
            pin.menu?.addItem(item)
        }
        background.isHidden = isHidden || isDocked
        outerShadow.isHidden = isDocked
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outerShadow.frame = bounds
        let edge = CGPath(roundedRect: bounds, cornerWidth: 10, cornerHeight: 10, transform: nil)
        outerShadow.shadowPath = edge
        let outside = CGMutablePath()
        outside.addRect(bounds.insetBy(dx: -30, dy: -30))
        outside.addPath(edge)
        (outerShadow.mask as? CAShapeLayer)?.path = outside
        CATransaction.commit()
        let top = bounds.height - Self.headerHeight
        list.view.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, top))
        title.sizeToFit()
        title.frame.origin = NSPoint(x: 14, y: top + (Self.headerHeight - title.frame.height) / 2 - 2)
        pin.sizeToFit()
        pin.frame.origin = NSPoint(x: bounds.width - pin.frame.width - 10, y: top + (Self.headerHeight - pin.frame.height) / 2 - 2)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        if isDocked {
            NSColor.separatorColor.setFill()
            return NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        }
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        NSColor.separatorColor.setStroke()
        path.stroke()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self))
    }

    override func mouseExited(with event: NSEvent) { onLeave?() }
    // 一覧の行のない所を押しても、後ろの本文に渡さない。
    override func mouseDown(with event: NSEvent) {}
}

/// 目次の一覧: 見出しを深さで字下げして並べ、今読んでいる見出しを選んでおく。クリックで飛ぶ。
@MainActor
final class MarkdownOutlineList: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    private let headings: [MarkdownHeading]
    private let onChoose: (MarkdownHeading) -> Void
    /// 一番浅い見出しの深さ（ここを字下げなしにする）。
    private let topLevel: Int
    private let table = NSTableView()
    private static let step: CGFloat = 14
    /// すべての行を出す高さと、一番長い見出しに合わせた幅（広がりすぎない。長すぎる見出しは後ろを省く）。
    private(set) var contentHeight: CGFloat = 0
    private(set) var fittingWidth: CGFloat = 0

    init(headings: [MarkdownHeading], onChoose: @escaping (MarkdownHeading) -> Void) {
        self.headings = headings
        self.onChoose = onChoose
        topLevel = headings.map(\.level).min() ?? 1
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func font(_ heading: MarkdownHeading) -> NSFont {
        .systemFont(ofSize: NSFont.systemFontSize, weight: heading.level == topLevel ? .semibold : .regular)
    }

    private func indent(_ heading: MarkdownHeading) -> CGFloat { CGFloat(heading.level - topLevel) * Self.step }

    override func loadView() {
        let column = NSTableColumn(identifier: .init("heading"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.backgroundColor = .clear
        table.rowHeight = 24
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(choose)
        table.setAccessibilityLabel(L("Table of Contents"))
        let scroll = OutlineScroll()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        view = scroll
        let widest = headings.map { indent($0) + ($0.title as NSString).size(withAttributes: [.font: font($0)]).width }.max() ?? 0
        fittingWidth = min(max(ceil(widest) + 56, 180), 360)
        // 高さは行の分と、表の見た目（inset）が行の上に空ける分を、下にも同じだけ。
        table.reloadData()
        if !headings.isEmpty { contentHeight = table.rect(ofRow: headings.count - 1).maxY + table.rect(ofRow: 0).minY }
    }

    func select(_ row: Int?) {
        guard let row else { return table.deselectAll(nil) }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func choose() {
        if headings.indices.contains(table.clickedRow) { onChoose(headings[table.clickedRow]) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { headings.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let heading = headings[row]
        let label = NSTextField(labelWithString: heading.title)
        label.font = font(heading)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = heading.title
        label.translatesAutoresizingMaskIntoConstraints = false
        let cell = NSTableCellView()
        cell.textField = label
        cell.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2 + indent(heading)),
            label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }

    /// すべて見えていれば、ホイールを外（History の差分）に渡す。
    private final class OutlineScroll: NSScrollView {
        override func scrollWheel(with event: NSEvent) {
            if (documentView?.frame.height ?? 0) <= contentSize.height {
                nextResponder?.scrollWheel(with: event)
            } else {
                super.scrollWheel(with: event)
            }
        }
    }
}
