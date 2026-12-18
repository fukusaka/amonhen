import UIKit

/// ツールバーに置ける項目（名前は macOS のツールバーと同じく英語のまま。macOS のツールバーに置ける項目のうち、iOS にあるもの。
/// Sidebar は分割の画面がいつも出すもの、Terminal・Editor・Finder は手元のアプリなので More のメニューにだけある）。
/// 並べるものとその順は Customize Toolbar… で選び、UserDefaults に置く（どの窓・どのリポジトリでも同じ。macOS と同じくアプリで 1 つ）。
enum ToolbarTool: String, CaseIterable {
    case branch, repository, repositories, search, undo, fetch, pull, push, merge, rebase, stash, pop, newBranch, activity, refresh
    case assistant, more
    /// 間を空ける（macOS のツールバーのスペース。iOS 26 ではボタンのまとまりを分ける）。いくつでも置ける。
    case space
    /// 伸びる間（macOS のフレキシブルスペース）。バーの左と右を分け、前のものは左に、後のものは右に寄せる。いくつでも置ける。
    case flexibleSpace

    static let changed = Notification.Name("toolbarToolsChanged")
    private static let key = "toolbarTools"
    /// 既定の並び（左から。今までのツールバーと同じ）。
    static let defaults: [ToolbarTool] = [.branch, .flexibleSpace, .undo, .fetch, .pull, .push, .assistant]

    /// いくつでも置けるもの。
    var repeats: Bool { self == .space || self == .flexibleSpace }

    /// ボタンの出し方（macOS のツールバーの Show。iOS のバーはアイコンと文字を並べないので、どちらか）。
    static var textOnly: Bool {
        get { UserDefaults.standard.bool(forKey: "toolbarTextOnly") }
        set {
            UserDefaults.standard.set(newValue, forKey: "toolbarTextOnly")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// 並べるもの（左から）。
    static var chosen: [ToolbarTool] {
        get {
            guard let names = UserDefaults.standard.stringArray(forKey: key) else { return defaults }
            let tools = names.compactMap(ToolbarTool.init(rawValue:))
            // ブランチが左に決まっていたころの並び（右のボタンだけ）は、その左にブランチと伸びる間を足す。
            if !tools.contains(.branch) && !tools.contains(.flexibleSpace) { return [.branch, .flexibleSpace] + tools }
            return tools
        }
        set {
            if newValue == defaults {
                UserDefaults.standard.removeObject(forKey: key)
            } else {
                UserDefaults.standard.set(newValue.map(\.rawValue), forKey: key)
            }
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    var title: String {
        switch self {
        case .branch: "Branch"
        case .repository: "Repository"
        case .repositories: "Repositories"
        case .search: L("Search")
        case .undo: L("Undo")
        case .fetch: "Fetch"
        case .pull: "Pull"
        case .push: "Push"
        case .merge: "Merge"
        case .rebase: "Rebase"
        case .stash: "Stash"
        case .pop: "Pop"
        case .newBranch: "Branch"
        case .activity: "Activity"
        case .refresh: L("Refresh")
        case .assistant: "AI"
        case .more: L("More")
        case .space: L("Space")
        case .flexibleSpace: L("Flexible Space")
        }
    }

    var symbol: String {
        switch self {
        case .branch: "arrow.triangle.branch"
        case .repository: "chevron.down"
        case .repositories: "square.grid.2x2"
        case .search: "magnifyingglass"
        case .undo: "arrow.uturn.backward"
        case .fetch: "arrow.trianglehead.2.clockwise"
        case .pull: "arrow.down"
        case .push: "arrow.up"
        case .merge: "arrow.triangle.merge"
        case .rebase: "arrow.triangle.branch"
        case .stash: "archivebox"
        case .pop: "archivebox.circle"
        case .newBranch: "plus.square.on.square"
        case .activity: "waveform.path.ecg"
        case .refresh: "arrow.clockwise"
        case .assistant: "sparkles"
        case .more: "line.3.horizontal"
        case .space: "space"
        case .flexibleSpace: "arrow.left.and.right"
        }
    }

    /// 選ぶ画面の説明（macOS のツールバーの項目のツールチップと同じ中身）。
    var detail: String {
        switch self {
        case .branch: L("Switch Branch")
        case .repository: L("Switch Repository")
        case .repositories: L("Show the Repositories page")
        case .search: L("Find in History")
        case .undo: L("Undo the last operation")
        case .fetch: L("Fetch all remotes")
        case .pull: L("Review the incoming commits and how to integrate them")
        case .push: L("Review the commits to send")
        case .merge: L("Merge a branch, tag or the selected commit into the current branch")
        case .rebase: L("Rebase the current branch onto a branch, tag or the selected commit")
        case .stash: L("Stash your uncommitted changes")
        case .pop: L("Apply the latest stash and remove it")
        case .newBranch: L("New branch from HEAD")
        case .activity: L("Git and commands run, and the operation log")
        case .refresh: L("Reload History, branches and Working Copy")
        case .assistant: L("Show the AI conversations (when an AI is chosen in Settings)")
        case .more: L("Worktrees, pull requests, History, settings")
        case .space: L("Separates the buttons on either side")
        case .flexibleSpace: L("Puts what comes before it on the left of the bar and what comes after on the right")
        }
    }
}

/// Customize Toolbar…（macOS のツールバーのカスタマイズのシート）。iOS ではシートの裏の窓のバーにドラッグできないので、
/// Windows 版と同じく、上の段にツールバーの並びを出してそこで編集する（窓のバーも変えるたびに同じになる）。
/// パレットの項目や既定のセットを上の段にドラッグして置き、段の中のドラッグで並べ替え、段の外（パレットやほかの場所）に
/// ドラッグすると外す。下に Show（Icon Only・Text Only）と Done。
final class ToolbarCustomizationController: UIViewController {
    /// ドラッグで運ぶもの。
    private enum Payload {
        /// パレットの項目。
        case palette(ToolbarTool)
        /// 上の段の、この位置の項目。
        case placed(Int)
        /// 既定のセット。
        case defaults
    }

    private var chosen = ToolbarTool.chosen
    private var strip: UICollectionView!
    private var palette: UICollectionView!
    /// 上の段から運び出した項目が、上の段に落ちたか（落ちなければ外す。macOS のツールバーの外へのドラッグと同じ）。
    private var droppedInStrip = false
    /// 既定のセットの見本（上の段と同じ出し方）。
    private weak var defaultSet: UIStackView?

    init() {
        super.init(nibName: nil, bundle: nil)
        title = L("Customize Toolbar")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemGroupedBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })

        // 上の段: ツールバーの並び（左から。バーと同じ出し方）。
        let stripLayout = UICollectionViewFlowLayout()
        stripLayout.scrollDirection = .horizontal
        stripLayout.minimumInteritemSpacing = 4
        stripLayout.minimumLineSpacing = 4
        stripLayout.sectionInset = UIEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        strip = UICollectionView(frame: .zero, collectionViewLayout: stripLayout)
        strip.backgroundColor = .secondarySystemGroupedBackground
        strip.layer.cornerRadius = 12
        strip.layer.borderWidth = 1
        strip.layer.borderColor = UIColor.separator.cgColor
        strip.showsHorizontalScrollIndicator = false
        strip.accessibilityLabel = L("Toolbar")

        // パレット: 置けるものすべて（アイコンと名前。スペースはいくつでも置ける）。
        let paletteLayout = UICollectionViewFlowLayout()
        paletteLayout.itemSize = CGSize(width: 92, height: 64)
        paletteLayout.minimumInteritemSpacing = 6
        paletteLayout.minimumLineSpacing = 6
        paletteLayout.sectionInset = UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        palette = UICollectionView(frame: .zero, collectionViewLayout: paletteLayout)
        palette.backgroundColor = .clear

        for collection in [strip!, palette!] {
            collection.register(ToolCell.self, forCellWithReuseIdentifier: "tool")
            collection.dataSource = self
            collection.delegate = self
            collection.dragDelegate = self
            collection.dropDelegate = self
            collection.dragInteractionEnabled = true
        }

        // 既定のセット（ひとまとまりでドラッグする）。
        let defaults = UIStackView()
        defaults.spacing = 4
        defaultSet = defaults
        showDefaultSet()
        let defaultsBox = UIView()
        defaultsBox.backgroundColor = .secondarySystemGroupedBackground
        defaultsBox.layer.cornerRadius = 12
        defaults.translatesAutoresizingMaskIntoConstraints = false
        defaultsBox.addSubview(defaults)
        NSLayoutConstraint.activate([
            defaults.leadingAnchor.constraint(equalTo: defaultsBox.leadingAnchor, constant: 10),
            defaults.trailingAnchor.constraint(lessThanOrEqualTo: defaultsBox.trailingAnchor, constant: -10),
            defaults.topAnchor.constraint(equalTo: defaultsBox.topAnchor, constant: 8),
            defaults.bottomAnchor.constraint(equalTo: defaultsBox.bottomAnchor, constant: -8),
        ])
        defaultsBox.addInteraction(UIDragInteraction(delegate: self))
        defaultsBox.isAccessibilityElement = true
        defaultsBox.accessibilityLabel = L("…or drag the default set into the toolbar.")
        defaultsBox.accessibilityCustomActions = [UIAccessibilityCustomAction(name: L("Restore Defaults")) { [weak self] _ in
            self?.update(ToolbarTool.defaults)
            return true
        }]

        // Show（macOS のシートの左下。iOS のバーはアイコンと文字を並べないので、どちらか）。
        let show = UISegmentedControl(items: [L("Icon Only"), L("Text Only")])
        show.selectedSegmentIndex = ToolbarTool.textOnly ? 1 : 0
        show.addAction(UIAction { [weak self, weak show] _ in
            ToolbarTool.textOnly = show?.selectedSegmentIndex == 1
            self?.strip.reloadData()
            self?.showDefaultSet()
        }, for: .valueChanged)
        let showLabel = UILabel()
        showLabel.text = L("Show")
        let showRow = UIStackView(arrangedSubviews: [showLabel, show, UIView()])
        showRow.spacing = 8

        func caption(_ text: String) -> UILabel {
            let label = UILabel()
            label.text = text
            label.font = .preferredFont(forTextStyle: .subheadline)
            label.textColor = .secondaryLabel
            label.numberOfLines = 0
            return label
        }
        let stack = UIStackView(arrangedSubviews: [
            strip, caption(L("Drag your favorite items into the toolbar…")), palette,
            caption(L("…or drag the default set into the toolbar.")), defaultsBox, showRow,
        ])
        stack.axis = .vertical
        stack.spacing = 10
        stack.setCustomSpacing(16, after: strip)
        stack.setCustomSpacing(16, after: defaultsBox)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let margins = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            strip.heightAnchor.constraint(equalToConstant: 60),
            defaultsBox.heightAnchor.constraint(equalToConstant: 60),
        ])
    }

    private func showDefaultSet() {
        guard let defaultSet else { return }
        defaultSet.arrangedSubviews.forEach { $0.removeFromSuperview() }
        ToolbarTool.defaults.forEach { defaultSet.addArrangedSubview(ToolCell.preview($0, text: ToolbarTool.textOnly)) }
    }

    /// 並びを変えて覚え、窓のバーにも出す。
    private func update(_ tools: [ToolbarTool]) {
        chosen = tools
        ToolbarTool.chosen = tools
        strip.reloadData()
    }

    /// 上の段の `index` に `tool` を置く（いくつも置けないものがもうあれば、そこから動かす）。
    private func place(_ tool: ToolbarTool, at index: Int) {
        var tools = chosen
        var index = index
        if !tool.repeats, let old = tools.firstIndex(of: tool) {
            tools.remove(at: old)
            if old < index { index -= 1 }
        }
        tools.insert(tool, at: min(max(index, 0), tools.count))
        update(tools)
    }

    private func payload(_ session: UIDragDropSession) -> Payload? {
        session.items.first?.localObject as? Payload
    }
}

extension ToolbarCustomizationController: UICollectionViewDataSource, UICollectionViewDelegateFlowLayout {
    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        collectionView === strip ? chosen.count : ToolbarTool.allCases.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "tool", for: indexPath) as! ToolCell
        if collectionView === strip {
            cell.show(chosen[indexPath.item], style: ToolbarTool.textOnly ? .text : .icon)
        } else {
            cell.show(ToolbarTool.allCases[indexPath.item], style: .palette)
        }
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, layout: UICollectionViewLayout, sizeForItemAt indexPath: IndexPath) -> CGSize {
        guard collectionView === strip else { return CGSize(width: 92, height: 64) }
        return ToolCell.stripSize(chosen[indexPath.item], text: ToolbarTool.textOnly)
    }

    // ドラッグのほか、長押しのメニューでも足し外しできる（VoiceOver やドラッグしにくいとき）。
    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let index = indexPaths.first?.item else { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            guard let self else { return nil }
            if collectionView === self.strip {
                return UIMenu(children: [UIAction(title: L("Remove"), image: UIImage(systemName: "minus.circle"), attributes: .destructive) { _ in
                    var tools = self.chosen
                    tools.remove(at: index)
                    self.update(tools)
                }])
            }
            let tool = ToolbarTool.allCases[index]
            return UIMenu(children: [UIAction(title: L("Add to Toolbar"), image: UIImage(systemName: "plus.circle")) { _ in
                self.place(tool, at: self.chosen.count)
            }])
        })
    }
}

extension ToolbarCustomizationController: UICollectionViewDragDelegate, UICollectionViewDropDelegate {
    func collectionView(_ collectionView: UICollectionView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        let payload: Payload, tool: ToolbarTool
        if collectionView === strip {
            tool = chosen[indexPath.item]
            payload = .placed(indexPath.item)
            droppedInStrip = false
        } else {
            tool = ToolbarTool.allCases[indexPath.item]
            payload = .palette(tool)
        }
        let item = UIDragItem(itemProvider: NSItemProvider(object: tool.title as NSString))
        item.localObject = payload
        return [item]
    }

    /// 1 つずつ運ぶ（足すのは 1 つずつ）。
    func collectionView(_ collectionView: UICollectionView, itemsForAddingTo session: UIDragSession, at indexPath: IndexPath, point: CGPoint) -> [UIDragItem] { [] }

    func collectionView(_ collectionView: UICollectionView, dragSessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool { true }

    func collectionView(_ collectionView: UICollectionView, dragSessionDidEnd session: UIDragSession) {
        // 上の段から運び出して、上の段に落とさなかったものは外す。
        guard collectionView === strip, case .placed(let index)? = payload(session), !droppedInStrip, chosen.indices.contains(index) else { return }
        var tools = chosen
        tools.remove(at: index)
        update(tools)
    }

    func collectionView(_ collectionView: UICollectionView, canHandle session: UIDropSession) -> Bool {
        payload(session) != nil
    }

    func collectionView(
        _ collectionView: UICollectionView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?
    ) -> UICollectionViewDropProposal {
        guard let payload = payload(session) else { return UICollectionViewDropProposal(operation: .forbidden) }
        if collectionView === strip {
            if case .placed = payload { return UICollectionViewDropProposal(operation: .move, intent: .insertAtDestinationIndexPath) }
            if case .defaults = payload { return UICollectionViewDropProposal(operation: .copy, intent: .unspecified) }
            return UICollectionViewDropProposal(operation: .copy, intent: .insertAtDestinationIndexPath)
        }
        // パレットに戻すと外れる。
        if case .placed = payload { return UICollectionViewDropProposal(operation: .move, intent: .unspecified) }
        return UICollectionViewDropProposal(operation: .cancel)
    }

    func collectionView(_ collectionView: UICollectionView, performDropWith coordinator: UICollectionViewDropCoordinator) {
        guard collectionView === strip, let payload = coordinator.session.items.first?.localObject as? Payload else { return }
        let destination = coordinator.destinationIndexPath?.item ?? chosen.count
        let dragItem = coordinator.items.first?.dragItem
        switch payload {
        case .placed(let index):
            droppedInStrip = true
            guard chosen.indices.contains(index) else { return }
            // 段の中の並べ替えは、collection view の動きに合わせて動かす（作り直すと、運んでいる札の跡が残る）。
            let target = min(destination, chosen.count - 1)
            collectionView.performBatchUpdates {
                let tool = chosen.remove(at: index)
                chosen.insert(tool, at: target)
                collectionView.moveItem(at: IndexPath(item: index, section: 0), to: IndexPath(item: target, section: 0))
            }
            ToolbarTool.chosen = chosen
            if let dragItem { coordinator.drop(dragItem, toItemAt: IndexPath(item: target, section: 0)) }
        case .palette(let tool) where tool.repeats || !chosen.contains(tool):
            let target = min(destination, chosen.count)
            collectionView.performBatchUpdates {
                chosen.insert(tool, at: target)
                collectionView.insertItems(at: [IndexPath(item: target, section: 0)])
            }
            ToolbarTool.chosen = chosen
            if let dragItem { coordinator.drop(dragItem, toItemAt: IndexPath(item: target, section: 0)) }
        case .palette(let tool):
            place(tool, at: destination)
        case .defaults:
            update(ToolbarTool.defaults)
        }
    }
}

extension ToolbarCustomizationController: UIDragInteractionDelegate {
    /// 既定のセットをひとまとまりで運ぶ。
    func dragInteraction(_ interaction: UIDragInteraction, itemsForBeginning session: UIDragSession) -> [UIDragItem] {
        let item = UIDragItem(itemProvider: NSItemProvider(object: L("Default Set") as NSString))
        item.localObject = Payload.defaults
        return [item]
    }

    func dragInteraction(_ interaction: UIDragInteraction, sessionIsRestrictedToDraggingApplication session: UIDragSession) -> Bool { true }
}

/// ツールバーの項目の札（上の段はバーと同じ出し方、パレットはアイコンと名前）。
private final class ToolCell: UICollectionViewCell {
    enum Style { case icon, text, palette }

    private let image = UIImageView()
    private let label = UILabel()
    private let stack = UIStackView()
    private let dashed = CAShapeLayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        image.contentMode = .scaleAspectFit
        image.tintColor = .label
        image.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .body)
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.8
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 4
        stack.addArrangedSubview(image)
        stack.addArrangedSubview(label)
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.trailingAnchor, constant: -2),
        ])
        dashed.fillColor = nil
        dashed.strokeColor = UIColor.tertiaryLabel.cgColor
        dashed.lineDashPattern = [4, 3]
        contentView.layer.addSublayer(dashed)
        contentView.layer.cornerRadius = 8
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        dashed.path = UIBezierPath(roundedRect: contentView.bounds.insetBy(dx: 1, dy: 4), cornerRadius: 6).cgPath
    }

    func show(_ tool: ToolbarTool, style: Style) {
        let isSpace = tool == .space || tool == .flexibleSpace
        dashed.isHidden = !isSpace
        image.image = UIImage(systemName: tool.symbol)
        label.text = tool.title
        switch style {
        case .palette:
            image.isHidden = false
            label.isHidden = false
            label.font = .preferredFont(forTextStyle: .caption2)
            label.textColor = .secondaryLabel
            label.numberOfLines = 2
            contentView.backgroundColor = .secondarySystemGroupedBackground
        case .icon, .text:
            // バーと同じく、アイコンか文字のどちらか（スペースは点線の枠だけ、伸びる間は ↔）。
            image.isHidden = style == .text && !isSpace || tool == .space
            label.isHidden = style == .icon || isSpace
            label.font = .preferredFont(forTextStyle: .body)
            label.textColor = .tintColor
            label.numberOfLines = 1
            image.tintColor = isSpace ? .tertiaryLabel : .tintColor
            contentView.backgroundColor = .clear
        }
        isAccessibilityElement = true
        accessibilityLabel = tool.title
        accessibilityHint = style == .palette ? tool.detail : nil
    }

    /// 上の段での大きさ（伸びる間は広く、スペースは狭く、文字だけなら文字の幅）。
    static func stripSize(_ tool: ToolbarTool, text: Bool) -> CGSize {
        switch tool {
        case .flexibleSpace: return CGSize(width: 64, height: 48)
        case .space: return CGSize(width: 20, height: 48)
        default:
            guard text else { return CGSize(width: 40, height: 48) }
            let width = (tool.title as NSString).size(withAttributes: [.font: UIFont.preferredFont(forTextStyle: .body)]).width
            return CGSize(width: ceil(width) + 16, height: 48)
        }
    }

    /// 既定のセットの見本の札。
    static func preview(_ tool: ToolbarTool, text: Bool) -> UIView {
        let size = stripSize(tool, text: text)
        let cell = ToolCell(frame: CGRect(origin: .zero, size: size))
        cell.show(tool, style: text ? .text : .icon)
        cell.isAccessibilityElement = false
        cell.widthAnchor.constraint(equalToConstant: size.width).isActive = true
        cell.heightAnchor.constraint(equalToConstant: 40).isActive = true
        return cell
    }
}

extension RepositoryActions {
    /// Customize Toolbar… のシートを出す。
    func customizeToolbar() {
        let navigation = UINavigationController(rootViewController: ToolbarCustomizationController())
        navigation.modalPresentationStyle = .formSheet
        navigation.sheetPresentationController?.prefersGrabberVisible = true
        host?.present(navigation, animated: true)
    }
}
