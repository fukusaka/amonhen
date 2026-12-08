import AmonhenKit
import UIKit

/// 1 つのリポジトリの窓。広い画面（iPad）では macOS と同じく、左にサイドバー、真ん中に History、
/// 右にコミットの詳細を並べる。狭い画面（iPhone）では History から詳細へ進む 1 列になる。
final class RepositoryViewController: UISplitViewController, UISplitViewControllerDelegate {
    let repository: Repository
    private let sidebar: SidebarViewController
    private let history: HistoryViewController
    private let details = CommitDetailViewController()

    init(repository: Repository, location: String, connected: TimeInterval, close: @escaping () -> Void) {
        self.repository = repository
        sidebar = SidebarViewController(close: close)
        history = HistoryViewController(repository: repository, location: location, connected: connected)
        super.init(style: .tripleColumn)
        details.repository = repository
        preferredDisplayMode = .twoBesideSecondary
        preferredSplitBehavior = .tile
        preferredPrimaryColumnWidth = 240
        minimumSupplementaryColumnWidth = 460
        maximumSupplementaryColumnWidth = 900
        preferredSupplementaryColumnWidthFraction = 0.5
        setViewController(sidebar, for: .primary)
        setViewController(history, for: .supplementary)
        setViewController(UINavigationController(rootViewController: details), for: .secondary)
        delegate = self
        sidebar.title = RepositoryLocation.path(location).split(separator: "/").last.map(String.init) ?? location
        history.onLoaded = { [weak self] refs in self?.sidebar.show(refs: refs) }
        history.onSelect = { [weak self] commit in self?.select(commit) }
        sidebar.onSelect = { [weak self] target in self?.history.select(commit: target) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func select(_ commit: Data) {
        details.show(commit: commit)
        // 前のコミットのファイルの差分を開いていたら、詳細に戻す。
        if !isCollapsed { details.navigationController?.popToViewController(details, animated: false) }
        // 1 列のときは詳細の画面へ進む。3 列のときは右の列を出す（隠れていれば）。
        show(.secondary)
    }

    func splitViewController(_ svc: UISplitViewController,
                             topColumnForCollapsingToProposedTopColumn proposedTopColumn: UISplitViewController.Column)
        -> UISplitViewController.Column {
        // 1 列に畳むときは History を上に（詳細はコミットを選んでから）。
        .supplementary
    }
}

/// 左の列。Workspace（History）と、ブランチ・リモート・タグ。押すとそのコミットを History で選ぶ。
final class SidebarViewController: UICollectionViewController {
    enum Section: Int, CaseIterable {
        case workspace, branches, remotes, tags

        var title: String {
            switch self {
            case .workspace: "Workspace"
            case .branches: "Branches"
            case .remotes: "Remotes"
            case .tags: "Tags"
            }
        }
    }

    struct Item: Hashable {
        let section: Section
        let name: String
        let target: Data?
        let isHead: Bool
        let detail: String?
    }

    var onSelect: ((Data) -> Void)?
    private let close: () -> Void
    private var data: UICollectionViewDiffableDataSource<Section, Item>!

    init(close: @escaping () -> Void) {
        self.close = close
        var layout = UICollectionLayoutListConfiguration(appearance: .sidebar)
        layout.headerMode = .firstItemInSection
        super.init(collectionViewLayout: UICollectionViewCompositionalLayout.list(using: layout))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "xmark"), primaryAction: UIAction { [weak self] _ in self?.close() })
        let header = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { cell, _, item in
            var content = UIListContentConfiguration.sidebarHeader()
            content.text = item.name
            cell.contentConfiguration = content
            cell.accessories = [.outlineDisclosure()]
        }
        let row = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { cell, _, item in
            var content = UIListContentConfiguration.sidebarCell()
            content.text = item.name
            content.secondaryText = item.detail
            content.image = UIImage(systemName: Self.symbol(item))
            if item.isHead {
                content.textProperties.font = .preferredFont(forTextStyle: .headline)
            }
            cell.contentConfiguration = content
        }
        data = UICollectionViewDiffableDataSource(collectionView: collectionView) { view, path, item in
            path.item == 0
                ? view.dequeueConfiguredReusableCell(using: header, for: path, item: item)
                : view.dequeueConfiguredReusableCell(using: row, for: path, item: item)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections(Section.allCases)
        data.apply(snapshot, animatingDifferences: false)
        apply(section: .workspace, [Item(section: .workspace, name: "History", target: nil, isHead: false, detail: nil)])
    }

    private static func symbol(_ item: Item) -> String {
        switch item.section {
        case .workspace: "clock"
        case .branches: item.isHead ? "checkmark.circle.fill" : "arrow.triangle.branch"
        case .remotes: "network"
        case .tags: "tag"
        }
    }

    func show(refs: Refs) {
        func items(_ kind: RefKind, _ section: Section) -> [Item] {
            refs.items.filter { $0.kind == kind }.map { ref in
                var detail: String?
                if ref.ahead > 0 || ref.behind > 0 { detail = "↑\(ref.ahead) ↓\(ref.behind)" }
                return Item(section: section, name: ref.name, target: ref.target,
                            isHead: kind == .local && ref.name == refs.headBranch, detail: detail)
            }
        }
        apply(section: .branches, items(.local, .branches))
        apply(section: .remotes, items(.remote, .remotes))
        apply(section: .tags, items(.tag, .tags), expanded: false)
    }

    private func apply(section: Section, _ items: [Item], expanded: Bool = true) {
        var snapshot = NSDiffableDataSourceSectionSnapshot<Item>()
        let header = Item(section: section, name: section.title, target: nil, isHead: false, detail: nil)
        snapshot.append([header])
        snapshot.append(items, to: header)
        if expanded || section == .workspace { snapshot.expand([header]) }
        data.apply(snapshot, to: section, animatingDifferences: false)
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = data.itemIdentifier(for: indexPath) else { return }
        if let target = item.target { onSelect?(target) }
    }
}

/// 右の列。コミットの見出し（件名・作者・日時・ID・親）、メッセージ、変わったファイル。
final class CommitDetailViewController: UITableViewController {
    var repository: Repository?
    private var commit: Data?
    private var info: CommitInfo?
    private var changes: CommitChanges?
    private var failure: String?
    private let dates: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        updateTitle()
    }

    func show(commit: Data) {
        guard commit != self.commit, let repository else { return }
        self.commit = commit
        info = nil
        changes = nil
        failure = nil
        updateTitle()
        tableView?.reloadData()
        let oid = commit.map { String(format: "%02x", $0) }.joined()
        DispatchQueue.global(qos: .userInitiated).async {
            let info = Result { try repository.commitInfo(oid: oid) }
            let changes = Result { try repository.changes(of: commit) }
            DispatchQueue.main.async { [self] in
                guard self.commit == commit else { return }
                self.info = try? info.get()
                self.changes = try? changes.get()
                if case let .failure(error) = info { failure = "\(error)" }
                updateTitle()
                tableView.reloadData()
            }
        }
    }

    private func updateTitle() {
        guard isViewLoaded else { return }
        title = info.map { String($0.oid.prefix(10)) } ?? (commit == nil ? "No Commit Selected" : nil)
    }

    private var subject: String { info.map { $0.message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? "" } ?? "" }

    private var body: String? {
        guard let message = info?.message else { return nil }
        let parts = message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count > 1 else { return nil }
        let text = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private enum Section: Int, CaseIterable { case header, message, files }

    override func numberOfSections(in tableView: UITableView) -> Int {
        info == nil ? (failure == nil ? 0 : 1) : Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let info else { return 1 }
        switch Section(rawValue: section)! {
        case .header: return 3 + info.parents.count
        case .message: return body == nil ? 0 : 1
        case .files: return changes?.items.count ?? 0
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard info != nil else { return nil }
        switch Section(rawValue: section)! {
        case .header: return nil
        case .message: return body == nil ? nil : "Message"
        case .files: return changes.map { "\($0.items.count) Changed Files" }
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.selectionStyle = .none
        cell.accessoryType = .none
        var content = UIListContentConfiguration.valueCell()
        guard let info else {
            content = .cell()
            content.text = failure
            cell.contentConfiguration = content
            return cell
        }
        switch Section(rawValue: indexPath.section)! {
        case .header:
            switch indexPath.row {
            case 0:
                content = .cell()
                content.text = subject
                content.textProperties.font = .preferredFont(forTextStyle: .headline)
            case 1:
                content = .subtitleCell()
                content.text = info.author
                content.secondaryText = "\(info.authorEmail) · \(dates.string(from: Date(timeIntervalSince1970: TimeInterval(info.authorTime))))"
                content.image = UIImage(systemName: "person.crop.circle")
            case 2:
                content.text = "Commit"
                content.secondaryText = info.oid
                content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            default:
                content.text = "Parent"
                content.secondaryText = String(info.parents[indexPath.row - 3].prefix(10))
                content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            }
        case .message:
            content = .cell()
            content.text = body
            content.textProperties.font = .preferredFont(forTextStyle: .callout)
        case .files:
            let item = changes!.items[indexPath.row]
            cell.selectionStyle = .default
            cell.accessoryType = .disclosureIndicator
            content = .cell()
            content.text = item.label
            content.textProperties.numberOfLines = 1
            content.textProperties.lineBreakMode = .byTruncatingHead
            let (symbol, color) = Self.mark(item.kind)
            content.image = UIImage(systemName: symbol)
            content.imageProperties.tintColor = color
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        guard info != nil, Section(rawValue: indexPath.section) == .files, let changes else { return }
        tableView.deselectRow(at: indexPath, animated: true)
        navigationController?.pushViewController(DiffViewController(changes: changes, index: indexPath.row), animated: true)
    }

    /// 変わり方の印（macOS と同じ色: 足したら緑、消したら赤、変えたら橙、名前を変えたら青）。
    private static func mark(_ kind: ChangeKind) -> (String, UIColor) {
        switch kind {
        case .added: ("plus.square.fill", .systemGreen)
        case .deleted: ("minus.square.fill", .systemRed)
        case .modified: ("pencil.circle.fill", .systemOrange)
        case .renamed: ("arrow.right.square.fill", .systemBlue)
        case .copied: ("doc.on.doc.fill", .systemBlue)
        }
    }
}
