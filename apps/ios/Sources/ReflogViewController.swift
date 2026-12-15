import AmonhenKit
import UIKit

/// Reflog: HEAD の reflog（新しい順）。押すとそのコミットの中身を右の列（iPhone では次のページ）に出す。
/// reset・rebase・amend で外れたコミットを見つけて取り戻すのに使う。長押しで macOS の右クリックと同じ操作
/// （New Branch・New Tag・Checkout・Reset・Show in History・コピー）。
final class ReflogViewController: UITableViewController {
    /// 行を選んだとき（コミットの ID）。
    var onOpen: ((Data) -> Void)?
    /// 辿れるコミットを History で選ぶ。
    var onShowInHistory: ((Data) -> Void)?
    weak var actions: RepositoryActions?
    private let repository: Repository
    private var entries: [ReflogEntry] = []
    private var request = 0
    private var loaded = false

    init(repository: Repository) {
        self.repository = repository
        super.init(style: .insetGrouped)
        title = "Reflog"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "reflog")
        refreshControl = UIRefreshControl()
        refreshControl?.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if !loaded {
            loaded = true
            reload()
        }
    }

    /// reflog を読み直す（HEAD が動いたとき）。まだ一度も出していなければ、出すときに読む。
    func reload() {
        guard isViewLoaded, loaded else { return }
        request += 1
        let request = self.request
        let repository = self.repository
        Task {
            let next = (try? await Task.detached(priority: .userInitiated) { try repository.reflog() }.value) ?? []
            guard request == self.request else { return }
            refreshControl?.endRefreshing()
            defer { updateEmpty() }
            guard next != entries else { return }
            entries = next
            tableView.reloadData()
        }
    }

    private func updateEmpty() {
        if entries.isEmpty {
            var content = UIContentUnavailableConfiguration.empty()
            content.image = UIImage(systemName: "clock.arrow.circlepath")
            content.text = "No Reflog"
            content.secondaryText = "Where HEAD has been appears here."
            contentUnavailableConfiguration = content
        } else {
            contentUnavailableConfiguration = nil
        }
    }

    // MARK: - 一覧

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries.count }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "reflog", for: indexPath)
        let entry = entries[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        // 1 行目: 番号と、何をしたか（git reflog と同じ）。
        let title = NSMutableAttributedString(string: entry.selector + "  ", attributes: [
            .foregroundColor: UIColor.secondaryLabel, .font: UIFont.monospacedDigitSystemFont(ofSize: 17, weight: .regular),
        ])
        title.append(NSAttributedString(string: entry.message.isEmpty ? "—" : entry.message, attributes: [.foregroundColor: UIColor.label]))
        content.attributedText = title
        content.textProperties.numberOfLines = 1
        // 2 行目: どのブランチにも残っていないか・いつ・短い ID・件名。
        let small = UIFont.preferredFont(forTextStyle: .footnote)
        let sub = NSMutableAttributedString()
        func part(_ text: String, _ color: UIColor = .secondaryLabel) {
            if sub.length > 0 { sub.append(NSAttributedString(string: " · ", attributes: [.font: small, .foregroundColor: UIColor.tertiaryLabel])) }
            sub.append(NSAttributedString(string: text, attributes: [.font: small, .foregroundColor: color]))
        }
        // ブランチから外れたコミットは、ここからしか辿れない（reflog が切れると gc で消える）。
        if !entry.reachable { part(L("not on any branch"), .systemOrange) }
        // SSH 先と時計がずれていても「…後」と出さない。
        let now = Date()
        part(Self.relative.localizedString(for: min(Date(timeIntervalSince1970: TimeInterval(entry.time)), now), relativeTo: now))
        part(String(entry.new.prefix(7)))
        if !entry.subject.isEmpty { part(entry.subject) }
        content.secondaryAttributedText = sub
        content.secondaryTextProperties.numberOfLines = 1
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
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
        if let id = Data(hex: entries[indexPath.row].new) { onOpen?(id) }
        if splitViewController?.isCollapsed == true { tableView.deselectRow(at: indexPath, animated: true) }
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
        -> UIContextMenuConfiguration? {
        let entry = entries[indexPath.row]
        let hex = entry.new
        let short = String(hex.prefix(8))
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            guard let actions = self?.actions else { return nil }
            var sections: [UIMenuElement] = [UIMenu(options: .displayInline, children: [
                UIAction(title: L("New Branch from %@…", "\(short)"), image: UIImage(systemName: "arrow.triangle.branch")) { _ in
                    actions.newBranch(at: hex)
                },
                UIAction(title: L("New Tag at %@…", "\(short)"), image: UIImage(systemName: "tag")) { _ in actions.newTag(at: hex) },
                UIAction(title: L("Checkout %@ (Detached)…", "\(short)"), image: UIImage(systemName: "arrow.uturn.right")) { _ in
                    actions.checkoutDetached(hex)
                },
                UIAction(title: "Reset \(actions.currentBranch ?? "HEAD") to \(short)…", image: UIImage(systemName: "arrow.counterclockwise")) { _ in
                    actions.reset(to: hex)
                },
            ])]
            // この時点の HEAD と今の HEAD を、同じ一連のコミットの 2 つの版として比べる（今の HEAD は一番上の行）。
            if indexPath.row > 0, let head = self?.entries.first?.new {
                sections.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Compare with Current HEAD (Range Diff)"), image: UIImage(systemName: "rectangle.split.2x1")) { _ in
                        actions.onRangeDiff?(["\(hex)...\(head)"], nil)
                    },
                ]))
            }
            if entry.reachable, let id = Data(hex: hex) {
                sections.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Show in History"), image: UIImage(systemName: "clock")) { _ in self?.onShowInHistory?(id) },
                ]))
            }
            sections.append(UIMenu(options: .displayInline, children: [
                UIAction(title: L("Copy Commit ID"), image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = hex },
                UIAction(title: L("Copy Name"), image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = entry.selector },
            ]))
            return UIMenu(children: sections)
        })
    }
}

// MARK: - コミットへの操作（Reflog と History で使う）

extension RepositoryActions {
    /// 名前を聞いて、`start` にブランチを作って切り替える。
    func newBranch(at start: String) {
        askName(L("New Branch from %@", "\(String(start.prefix(8)))"), L("Name of the branch. It is checked out."), ok: L("Create")) { [self] name in
            perform([["op": "createBranch", "name": name, "start": start, "checkout": true]], failure: "Couldn’t Create the Branch")
        }
    }

    /// 名前を聞いて、`target` にタグを作る。
    func newTag(at target: String) {
        askName(L("New Tag at %@", "\(String(target.prefix(8)))"), L("Name of the tag."), ok: L("Create")) { [self] name in
            perform([["op": "createTag", "name": name, "target": target]], failure: "Couldn’t Create the Tag")
        }
    }

    /// コミットを detached HEAD で checkout する前に、何が起きるかを見せる。
    func checkoutDetached(_ oid: String) {
        read(L("Couldn’t Checkout"), { [repository] in
            (try? repository.loadStatus())?.items.filter { $0.kind != .untracked }.count ?? 0
        }) { [self] changed in
            let lines = [L("HEAD is detached (on no branch).")] + [carryNote(changed)].compactMap { $0 }
            ask(L("Checkout %@?", "\(String(oid.prefix(8)))"), lines.joined(separator: " "), actions: [
                ("Checkout", .default, { [self] in perform([["op": "detach", "oid": oid]], failure: L("Couldn’t Checkout")) }),
            ])
        }
    }

    /// 今のブランチ（detached なら HEAD）を `target` に動かす。動かし方（soft・mixed・hard）はシートで選び、前と後の絵と、
    /// 今との違いがどこへ行くか、上流が外れるコミットを持つなら Push に Force Push が要ることを出す。`label` は題に出す
    /// 名前（ブランチ・タグ。なければ短い ID）。
    func reset(to target: String, label: String? = nil) {
        read("Couldn’t Reset", { [repository] in
            let branch = try repository.loadStatus().branch
            var command: [String: Any] = ["op": "movePreview", "from": "HEAD", "to": target]
            if let branch { command["branch"] = branch }
            // History にないコミット（どのブランチにもない）は見込みが読めないので、絵なしで聞く（macOS と同じ）。
            return (branch, try? repository.info(command, as: MovePreview.self))
        }) { [self] branch, preview in
            let name = branch ?? "HEAD"
            let sheet = SyncSheet(title: L("Reset %@ to %@?", "\(name)", "\(label ?? String(target.prefix(8)))"), ok: "Reset")
            let modes = ["soft", "mixed", "hard"]
            sheet.pickers = [SyncSheet.Picker(title: "Mode", options: [
                L("Soft: keep the changes staged"),
                L("Mixed: keep the changes in the working tree"),
                "Hard: match the commit",
            ], selected: 1)]
            let files = preview?.files ?? 0
            let warning = preview.flatMap { p in
                p.upstream.flatMap { (p.upstreamHas ?? 0) > 0 ? "⚠︎ " + L("%@ has commits this takes off, so pushing afterwards needs Force Push.", $0) : nil }
            }
            sheet.update = { sheet in
                let what: String = switch modes[sheet.pickers[0].selected] {
                case "soft": L("The difference from now (%ld files) stays staged.", Int(files))
                case "hard": L("Uncommitted changes are stashed first. The working tree matches the commit; the difference from now (%ld files) goes away.", Int(files))
                default: L("The difference from now (%ld files) stays in the working tree.", Int(files))
                }
                sheet.note = ([files > 0 ? what : nil, L("Commits taken off stay in Reflog."), warning].compactMap { $0 }).joined(separator: "\n\n")
            }
            if let drawing = preview?.drawing {
                sheet.drawing = MoveDrawingView(drawing, moving: name, kind: "local", afterTitle: L("After the reset"),
                                                lostNote: L("taken off"), lostColor: nil)
            }
            sheet.completion = { [self] choice, sheet in
                guard choice == .ok else { return }
                perform([["op": "reset", "oid": target, "mode": modes[sheet.pickers[0].selected]]], failure: "Couldn’t Reset")
            }
            if let host { sheet.present(on: host) }
        }
    }

    /// コミットを今のブランチに cherry-pick・revert する前に、前と後の絵で確かめる。
    func pick(_ oid: String, isMerge: Bool, revert: Bool) {
        pick([(oid, isMerge)], revert: revert)
    }

    /// 1 つの命令で（`git cherry-pick A B C` と同じく、コンフリクトで止まったら残りは git が覚えていて Continue・Skip で
    /// 続く）。並びは渡した順（cherry-pick は古い順、revert は新しい順）。
    func pick(_ commits: [(hex: String, isMerge: Bool)], revert: Bool) {
        let failure = revert ? L("Couldn’t Revert") : L("Couldn’t Cherry-pick")
        let oids = commits.map(\.hex)
        read(failure, { [repository] in
            let command: [String: Any] = ["op": "pickPreview", "oids": oids, "revert": revert]
            return (try repository.loadStatus().branch, try? repository.info(command, as: PickPreview.self))
        }) { [self] branch, preview in
            let onto = branch ?? "HEAD"
            let what = commits.count == 1 ? String(oids[0].prefix(8)) : L("%ld commits", Int(commits.count))
            let sheet = SyncSheet(title: revert ? L("Revert %@ on %@?", "\(what)", "\(onto)") : L("Cherry-pick %@ onto %@?", "\(what)", "\(onto)"),
                                  ok: revert ? "Revert" : "Cherry-pick")
            let one = commits.count == 1
            sheet.note = (revert ? (one ? "Adds a commit that undoes it." : L("Adds commits that undo them."))
                : (one ? "Adds a copy of it." : L("Adds copies of them."))) + " You can Undo this."
            if let drawing = preview?.drawing {
                sheet.drawing = PickDrawingView(drawing, current: onto, revert: revert)
            }
            sheet.completion = { [self] choice, _ in
                guard choice == .ok else { return }
                perform([["op": revert ? "revert" : "cherryPick", "oids": oids, "isMerge": commits.contains(where: \.isMerge)]],
                        failure: failure)
            }
            if let host { sheet.present(on: host) }
        }
    }

    /// 名前を 1 つ聞く（空なら何もしない）。
    private func askName(_ title: String, _ message: String, ok: String, then: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = L("Name")
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: ok, style: .default) { [weak alert] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            if !name.isEmpty { then(name) }
        })
        host?.present(alert, animated: true)
    }
}
