import AmonhenKit
import UIKit

/// Stashes: stash の一覧（新しい順）。押すと中身を右の列（iPhone では次のページ）に出す。左へのスワイプで Drop、
/// 右へのスワイプで Apply・Pop、長押しで Apply・Pop・Drop…・Branch…・Copy Name（macOS の一覧と同じもの）。
final class StashesViewController: UITableViewController {
    /// stash を選んだとき（stash のコミットの ID）。
    var onOpen: ((Data) -> Void)?
    /// 操作（Apply・Pop・Drop・Branch）を行うところ。
    weak var actions: RepositoryActions?
    private let repository: Repository
    private var stashes: [Stash] = []
    private var currentBranch: String?
    /// stash のコミットの情報（日時・親）。ID で引く。
    private var infos: [Data: CommitInfo] = [:]
    /// 土台と HEAD の離れ具合（stash の名前で引く）。
    private var bases: [String: StashBase] = [:]
    private var basesRequest = 0

    /// 一覧の 1 行。
    private struct Stash: Equatable {
        let item: RefItem
        let id: Data
        /// 作ったときのブランチ（メッセージの `WIP on main:`・`On main:` から）。
        let branch: String?
        /// 見出し: `-m` のメッセージ。なければ WIP と、作ったときの HEAD の件名。
        let title: String

        init?(_ item: RefItem) {
            guard let id = item.target else { return nil }
            self.item = item
            self.id = id
            let message = item.detail ?? ""
            let wip = message.hasPrefix("WIP on ")
            if let colon = message.range(of: ": "), wip || message.hasPrefix("On ") {
                branch = String(message[message.index(message.startIndex, offsetBy: wip ? 7 : 3)..<colon.lowerBound])
                let rest = message[colon.upperBound...]
                title = wip ? "WIP · " + (rest.split(separator: " ", maxSplits: 1).dropFirst().first.map(String.init) ?? "") : String(rest)
            } else {
                branch = nil
                title = message
            }
        }

        static func == (a: Stash, b: Stash) -> Bool { a.id == b.id && a.item.name == b.item.name }
    }

    init(repository: Repository) {
        self.repository = repository
        super.init(style: .insetGrouped)
        title = "Stashes"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "stash")
        updateEmpty()
    }

    /// ref の一覧の stash を出す（ref を読み直すたびに）。
    func show(refs: Refs) {
        let next = refs.items.filter { $0.kind == .stash }.compactMap(Stash.init)
        let branchChanged = refs.headBranch != currentBranch
        currentBranch = refs.headBranch
        guard next != stashes || branchChanged else { return reloadBases() }
        stashes = next
        if isViewLoaded {
            tableView.reloadData()
            updateEmpty()
        }
        loadInfos()
        reloadBases()
    }

    private func updateEmpty() {
        guard isViewLoaded else { return }
        if stashes.isEmpty {
            var content = UIContentUnavailableConfiguration.empty()
            content.image = UIImage(systemName: "archivebox")
            content.text = "No Stashes"
            content.secondaryText = "Stashes you make in this repository appear here."
            contentUnavailableConfiguration = content
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    /// 土台と HEAD の離れ具合を読み直す（HEAD が動くと変わる）。
    private func reloadBases() {
        guard !stashes.isEmpty else { return }
        basesRequest += 1
        let request = basesRequest
        let repository = self.repository
        Task {
            let loaded = (try? await Task.detached(priority: .utility) { try repository.stashBases() }.value) ?? []
            guard request == basesRequest else { return }
            let next = Dictionary(loaded.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            guard next != bases else { return }
            bases = next
            if isViewLoaded { tableView.reloadData() }
        }
    }

    /// まだ読んでいない stash のコミットの情報を裏で読む。
    private func loadInfos() {
        let missing = stashes.map(\.id).filter { infos[$0] == nil }
        guard !missing.isEmpty else { return }
        let repository = self.repository
        Task {
            let loaded = await Task.detached(priority: .utility) {
                missing.compactMap { id in
                    (try? repository.commitInfo(oid: id.map { String(format: "%02x", $0) }.joined())).map { (id, $0) }
                }
            }.value
            for (id, info) in loaded { infos[id] = info }
            if isViewLoaded { tableView.reloadData() }
        }
    }

    // MARK: - 一覧

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { stashes.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "stash", for: indexPath)
        let stash = stashes[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        let title = NSMutableAttributedString(string: stash.item.name + "  ", attributes: [
            .foregroundColor: UIColor.secondaryLabel, .font: UIFont.monospacedDigitSystemFont(ofSize: 17, weight: .regular),
        ])
        title.append(NSAttributedString(string: stash.title, attributes: [.foregroundColor: UIColor.label]))
        content.attributedText = title
        content.textProperties.numberOfLines = 1
        // 2 行目: 作ったブランチ・土台と HEAD の関係・いつ・untracked を含むか・土台の短い ID。
        let small = UIFont.preferredFont(forTextStyle: .footnote)
        let sub = NSMutableAttributedString()
        func part(_ text: String, _ color: UIColor = .secondaryLabel) {
            if sub.length > 0 { sub.append(NSAttributedString(string: " · ", attributes: [.font: small, .foregroundColor: UIColor.tertiaryLabel])) }
            sub.append(NSAttributedString(string: text, attributes: [.font: small, .foregroundColor: color]))
        }
        if let branch = stash.branch {
            part(branch, branch == currentBranch ? .secondaryLabel : .tertiaryLabel)
        }
        // 土台が今の HEAD の履歴にない（ほかの系統で作った）と、戻すときに重なりやすい。
        if let b = bases[stash.item.name] {
            if b.behind > 0 {
                part(L("not in HEAD’s history"), .systemOrange)
            } else {
                part(b.ahead == 0 ? L("at HEAD") : L("%ld behind HEAD", Int(b.ahead)))
            }
        }
        if let info = infos[stash.id] {
            part(Self.relative.localizedString(for: Date(timeIntervalSince1970: TimeInterval(info.committerTime)), relativeTo: Date()))
            if info.parents.count > 2 { part(L("with untracked files")) }
            if let base = info.parents.first { part(String(base.prefix(7))) }
        }
        content.secondaryAttributedText = sub
        content.secondaryTextProperties.numberOfLines = 2
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        // 選んだ行は灰色で（色付きの文字が青の上では読めないので）。
        cell.configurationUpdateHandler = { cell, state in
            var background = UIBackgroundConfiguration.listGroupedCell().updated(for: state)
            if state.isSelected || state.isHighlighted { background.backgroundColor = .systemGray4 }
            cell.backgroundConfiguration = background
        }
        return cell
    }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        // 0 秒は「今」（「0 秒後」と出さない）。
        f.dateTimeStyle = .named
        return f
    }()

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        onOpen?(stashes[indexPath.row].id)
        // 1 列（iPhone）では次のページへ進むので、戻ったときに選んだままにしない。
        if splitViewController?.isCollapsed == true { tableView.deselectRow(at: indexPath, animated: true) }
    }

    override func tableView(_ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        let stash = stashes[indexPath.row]
        let pop = UIContextualAction(style: .normal, title: "Pop") { [weak self] _, _, done in
            self?.actions?.applyStash(stash.item.name, message: stash.item.detail, pop: true)
            done(true)
        }
        pop.backgroundColor = .systemBlue
        let apply = UIContextualAction(style: .normal, title: L("Apply")) { [weak self] _, _, done in
            self?.actions?.applyStash(stash.item.name, message: stash.item.detail, pop: false)
            done(true)
        }
        apply.backgroundColor = .systemTeal
        let configuration = UISwipeActionsConfiguration(actions: [pop, apply])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        let stash = stashes[indexPath.row]
        let drop = UIContextualAction(style: .destructive, title: "Drop") { [weak self] _, _, done in
            self?.actions?.dropStash(stash.item.name, message: stash.item.detail)
            done(false)
        }
        let configuration = UISwipeActionsConfiguration(actions: [drop])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
        -> UIContextMenuConfiguration? {
        let stash = stashes[indexPath.row]
        let name = stash.item.name
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            UIMenu(children: [
                UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Apply %@…", "\(name)"), image: UIImage(systemName: "arrow.uturn.down")) { _ in
                        self?.actions?.applyStash(name, message: stash.item.detail, pop: false)
                    },
                    UIAction(title: L("Pop %@…", "\(name)"), image: UIImage(systemName: "tray.and.arrow.up")) { _ in
                        self?.actions?.applyStash(name, message: stash.item.detail, pop: true)
                    },
                    UIAction(title: L("New Branch from %@…", "\(name)"), image: UIImage(systemName: "arrow.triangle.branch")) { _ in
                        self?.actions?.branchFromStash(name)
                    },
                    UIAction(title: L("Drop %@…", "\(name)"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                        self?.actions?.dropStash(name, message: stash.item.detail)
                    },
                ]),
                UIAction(title: L("Copy Name"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = name
                },
            ])
        })
    }
}

extension RepositoryActions {
    /// stash を作業ツリーに戻す前に、どの stash かを見せる。`pop` なら一覧から消す（コンフリクトしたら残す）。
    func applyStash(_ name: String, message: String?, pop: Bool) {
        let what = pop ? L("Applies it to the working tree and removes it from the list.")
            : L("Applies it to the working tree. It stays in the list.")
        ask(pop ? L("Pop %@?", "\(name)") : L("Apply the stash %@?", "\(name)"), (message.map { "“\($0)”\n" } ?? "") + what, actions: [
            (pop ? "Pop" : L("Apply"), .default, { [self] in
                perform([["op": "stashApply", "name": name, "pop": pop]], failure: pop ? "Couldn’t Pop the Stash" : L("Couldn’t Apply the Stash"))
            }),
        ])
    }

    /// stash を戻さずに消す。
    func dropStash(_ name: String, message: String?) {
        ask(L("Drop %@?", "\(name)"), (message.map { "“\($0)”\n" } ?? "") + "The stash is removed without being applied.", actions: [
            ("Drop", .destructive, { [self] in perform([["op": "stashDrop", "name": name]], failure: "Couldn’t Drop the Stash") }),
        ])
    }

    /// `git stash branch`: 土台から新しいブランチを作って切り替え、そこに戻す。
    func branchFromStash(_ name: String) {
        let alert = UIAlertController(
            title: L("New Branch from %@", "\(name)"),
            message: L("Created where the stash was made, checked out, and the stash applied there (then dropped)."),
            preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = L("Name")
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Create"), style: .default) { [self, weak alert] _ in
            let branch = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !branch.isEmpty else { return }
            perform([["op": "stashBranch", "name": name, "branch": branch]], failure: "Couldn’t Create the Branch")
        })
        host?.present(alert, animated: true)
    }
}
