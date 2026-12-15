import AmonhenKit
import UIKit

/// Interactive Rebase（macOS の History の編集モードを、iPhone では 1 枚の一覧にしたもの）。起点から HEAD までの
/// コミットを新しい順に並べ、行ごとにすること（Keep・Edit Message・Combine・Remove・Stop）を選び、つまみで並べ替える。
/// Apply Changes で前と後の絵を確かめてから、1 回の rebase で書き換える（Undo 1 回で戻る）。
final class InteractiveRebaseViewController: UITableViewController {
    /// 行ですること（git の rebase -i の命令。名前は macOS と同じ）。
    enum Action: String, CaseIterable {
        case pick, reword, squash, fixup, drop, edit

        var title: String {
            switch self {
            case .pick: L("Keep")
            case .reword: L("Edit Message")
            case .squash: L("Combine with Older")
            case .fixup: L("Combine with Older, Keep Its Message")
            case .drop: L("Remove")
            case .edit: L("Stop to Change Files")
            }
        }

        /// 行に出す短い名前。
        var badge: String {
            switch self {
            case .pick: "keep"
            case .reword: "message"
            case .squash: "combine"
            case .fixup: "combine (fixup)"
            case .drop: "remove"
            case .edit: "stop"
            }
        }

        var color: UIColor {
            switch self {
            case .pick: .secondaryLabel
            case .reword, .edit: .systemBlue
            case .squash, .fixup: .systemPurple
            case .drop: .systemRed
            }
        }

        var symbol: String {
            switch self {
            case .pick: "checkmark"
            case .reword: "pencil"
            case .squash, .fixup: "arrow.down.to.line"
            case .drop: "trash"
            case .edit: "pause.circle"
            }
        }
    }

    struct Row {
        let oid: String
        let message: String
        /// merge のコミット（作り直すだけで、することは選べない）。
        var merge = false
        var action: Action = .pick
        /// 直したメッセージ（reword）、またはまとめたコミットのメッセージ（squash）。
        var newMessage: String?

        /// 行に出す件名。まとめる行（squash）のメッセージはまとめたもの全体なので、件名は元のまま。
        var subject: String {
            let text = action == .squash ? message : (newMessage ?? message)
            return String(text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        }
    }

    private let actions: RepositoryActions
    private var rows: [Row]
    private var originalOrder: [String]
    /// HEAD から first-parent で辿った並び（古い側へ広げる先）。
    private let line: [(oid: String, merge: Bool)]
    /// コンフリクトしそうなコミット（行に印）と、一緒に動くブランチなどの見込みの文。
    private var conflicting: [String: [String]] = [:]
    private var previewLines: [String] = []
    /// 見込みを読み直すたびに増やす（古い答えは捨てる）。
    private var previewGeneration = 0
    private var applying = false

    private init(actions: RepositoryActions, rows: [Row], line: [(oid: String, merge: Bool)]) {
        self.actions = actions
        self.rows = rows
        self.line = line
        originalOrder = rows.map(\.oid)
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// History でコミットを運んで落としたときの、開いた直後の変え方（macOS の編集モードと同じ）。
    enum Change {
        /// `oid` を並びの `to` 番目（新しい順）へ動かす（行の間に落とした）。
        case move(String, to: Int)
        /// `oid` を `onto` のすぐ上へ動かし、`onto` にまとめる（行に重ねて落とした）。
        case squash(String, onto: String)
    }

    /// `start` から HEAD までを読んで開く。`start` が HEAD の first-parent の並びになければ知らせる。`change` があれば、
    /// それを済ませた並びで開く（Apply までは変えない）。
    static func open(from start: String, actions: RepositoryActions, line: [(oid: String, merge: Bool)]?, change: Change? = nil) {
        guard let line, let end = line.firstIndex(where: { $0.oid == start }) else {
            actions.inform("Couldn’t Start Interactive Rebase", L("Only commits on HEAD’s first-parent line can be edited."))
            return
        }
        actions.read("Couldn’t Start Interactive Rebase", { [repository = actions.repository] in
            try readRows(line[...end], repository)
        }) { rows in
            let editor = InteractiveRebaseViewController(actions: actions, rows: rows, line: line)
            if let change, !editor.apply(change) {
                actions.inform("Couldn’t Move the Commit", "Commits can’t be moved across a merge.")
                return
            }
            let navigation = UINavigationController(rootViewController: editor)
            navigation.modalPresentationStyle = .formSheet
            navigation.isModalInPresentation = true
            actions.host?.present(navigation, animated: true)
        }
    }

    nonisolated private static func readRows(_ commits: ArraySlice<(oid: String, merge: Bool)>, _ repository: Repository) throws -> [Row] {
        try commits.map { commit in
            let message = try repository.run(["op": "commitMessage", "oid": commit.oid]).text ?? ""
            return Row(oid: commit.oid, message: message.trimmingCharacters(in: .whitespacesAndNewlines), merge: commit.merge)
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Interactive Rebase"
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: L("Apply"), primaryAction: UIAction { [weak self] _ in
            self?.applyClicked()
        })
        navigationItem.rightBarButtonItem?.style = .done
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.isEditing = true
        tableView.allowsSelectionDuringEditing = true
        update()
    }

    // MARK: - 表

    private enum Section: Int, CaseIterable { case rows, range }

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .rows: rows.count
        case .range: 2
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .rows: L("%ld commits, newest first", rows.count)
        case .range: nil
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard Section(rawValue: section) == .rows else { return nil }
        // 要約と見込み（一緒に動くブランチ・Force Push・コンフリクト）。
        return ([summary()] + previewLines).joined(separator: " ")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        if Section(rawValue: indexPath.section) == .range {
            content = .cell()
            let older = indexPath.row == 0
            content.text = older ? "Include an Older Commit" : "Leave Out the Oldest Commit"
            content.image = UIImage(systemName: older ? "plus.circle" : "minus.circle")
            let enabled = older ? canGrow : canShrink
            content.textProperties.color = enabled ? .tintColor : .tertiaryLabel
            content.imageProperties.tintColor = enabled ? .tintColor : .tertiaryLabel
            cell.contentConfiguration = content
            cell.accessoryType = .none
            return cell
        }
        let row = rows[indexPath.row]
        content.text = row.subject
        content.textProperties.numberOfLines = 2
        if row.action == .drop {
            content.textProperties.color = .secondaryLabel
            content.attributedText = NSAttributedString(string: row.subject, attributes: [
                .strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: UIColor.secondaryLabel,
            ])
        }
        var secondary = "\(row.oid.prefix(8))  \(row.merge ? "merge, rebuilt" : row.action.badge)"
        if let files = conflicting[row.oid] {
            secondary += "  ⚠︎ " + files.prefix(2).joined(separator: ", ") + (files.count > 2 ? ", …" : "")
        }
        content.secondaryText = secondary
        content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        content.secondaryTextProperties.color = conflicting[row.oid] != nil ? .systemOrange : row.action.color
        content.image = UIImage(systemName: row.merge ? "arrow.triangle.merge" : row.action.symbol)
        content.imageProperties.tintColor = row.action.color
        cell.contentConfiguration = content
        return cell
    }

    // 並べ替えだけで、消す印は出さない（消すのは Remove）。
    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }
    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool {
        // merge をまたいで並べ替えると、何をどこへ動かすかが一意でない（macOS と同じ）。
        Section(rawValue: indexPath.section) == .rows && reorderable
    }

    override func tableView(
        _ tableView: UITableView, targetIndexPathForMoveFromRowAt source: IndexPath, toProposedIndexPath proposed: IndexPath
    ) -> IndexPath {
        proposed.section == Section.rows.rawValue ? proposed : IndexPath(row: rows.count - 1, section: Section.rows.rawValue)
    }

    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        rows.insert(rows.remove(at: source.row), at: destination.row)
        fixOldest()
        // 動かした行のほか、いちばん古い行の印が変わることがある。
        DispatchQueue.main.async { [self] in
            tableView.reloadSections([Section.rows.rawValue], with: .none)
            update()
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if Section(rawValue: indexPath.section) == .range {
            indexPath.row == 0 ? grow() : shrink()
            return
        }
        chooseAction(at: indexPath)
    }

    /// 行を押したら、することを選ぶ（いま選んでいるものに印）。
    private func chooseAction(at indexPath: IndexPath) {
        let i = indexPath.row
        guard !rows[i].merge else { return }
        let sheet = UIAlertController(title: rows[i].subject, message: nil, preferredStyle: .actionSheet)
        for action in choices(at: i) {
            let title = (rows[i].action == action ? "✓ " : "") + action.title + (action == .reword || action == .squash ? "…" : "")
            sheet.addAction(UIAlertAction(title: title, style: action == .drop ? .destructive : .default) { [weak self] _ in
                self?.choose(action, at: i)
            })
        }
        if rows[i].action == .squash || rows[i].action == .reword {
            sheet.addAction(UIAlertAction(title: "Change the Message…", style: .default) { [weak self] _ in
                self?.editMessage(at: i)
            })
        }
        sheet.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        if let popover = sheet.popoverPresentationController, let cell = tableView.cellForRow(at: indexPath) {
            popover.sourceView = cell
            popover.sourceRect = cell.bounds
        }
        present(sheet, animated: true)
    }

    // MARK: - 編集（macOS の HistoryEditController と同じ決まり）

    /// History から運んだ変え方を済ませる。並べ替えられない（merge をまたぐ）などでできなければ false。
    private func apply(_ change: Change) -> Bool {
        switch change {
        case let .move(oid, to):
            guard reorderable, let from = rows.firstIndex(where: { $0.oid == oid }), rows.indices.contains(to) else { return false }
            rows.insert(rows.remove(at: from), at: to)
        case let .squash(oid, target):
            guard oid != target, let from = rows.firstIndex(where: { $0.oid == oid }), !rows[from].merge,
                  let at = rows.firstIndex(where: { $0.oid == target }), !rows[at].merge,
                  from + 1 == at || reorderable else { return false }
            let row = rows.remove(at: from)
            let to = from < at ? at - 1 : at
            rows.insert(row, at: to)
            set(.squash, at: to)
            rows[to].newMessage = nil
        }
        fixOldest()
        return true
    }

    private var reorderable: Bool { !rows.contains(where: \.merge) }

    /// 行で選べること。いちばん古い行と merge のすぐ上の行は、まとめる相手がない。
    private func choices(at i: Int) -> [Action] {
        if rows[i].merge { return [.pick] }
        let noOlder = i == rows.count - 1 || rows[i + 1].merge
        return Action.allCases.filter { !(noOlder && [.squash, .fixup].contains($0)) }
    }

    private func choose(_ action: Action, at i: Int) {
        guard choices(at: i).contains(action) else { return }
        if action == .reword || action == .squash {
            editMessage(at: i, as: action)
            return
        }
        set(action, at: i)
        reloadRows()
    }

    private func set(_ action: Action, at i: Int) {
        rows[i].action = action
        if [.pick, .drop, .fixup, .edit].contains(action) { rows[i].newMessage = nil }
    }

    /// メッセージを書くシートを出す。まとめる行なら、まとめたコミットのメッセージ（最初は古い順につないだもの）。
    private func editMessage(at i: Int, as action: Action? = nil) {
        let action = action ?? rows[i].action
        let combining = action == .squash
        let initial: String
        if combining {
            // まだ squash でなければ、squash にしたとしてつなぐ。
            var trial = rows
            trial[i].action = .squash
            if rows[i].action != .squash { trial[i].newMessage = nil }
            initial = trial[i].newMessage ?? Self.combinedMessage(trial, endingAt: i)
        } else {
            initial = rows[i].newMessage ?? rows[i].message
        }
        let sheet = SyncSheet(title: combining ? L("Message of the Combined Commit") : L("Edit Message"), ok: L("Change"))
        sheet.message = initial
        sheet.completion = { [weak self] choice, sheet in
            guard let self, choice == .ok, rows.indices.contains(i) else { return }
            set(action, at: i)
            rows[i].newMessage = sheet.messageText
            reloadRows()
        }
        sheet.present(on: navigationController ?? self)
    }

    /// `i` の行（squash）までのまとまりのメッセージを、古い順につないだもの（git の squash の既定と同じ）。
    private static func combinedMessage(_ rows: [Row], endingAt i: Int) -> String {
        var j = i
        while j + 1 < rows.count, rows[j].action == .squash || rows[j].action == .fixup { j += 1 }
        return rows[i...j].reversed().filter { $0.action != .fixup }.map { $0.newMessage ?? $0.message }
            .joined(separator: "\n\n")
    }

    /// いちばん古い行には、まとめる相手がない。
    private func fixOldest() {
        if let last = rows.indices.last, [.squash, .fixup].contains(rows[last].action) { set(.pick, at: last) }
    }

    private var canGrow: Bool { rows.count < line.count }

    /// 外す行（いちばん古い行）がそのまま（Keep で、元の位置）のときだけ狭められる。
    private var canShrink: Bool {
        guard rows.count > 1, let last = rows.last else { return false }
        return last.oid == line[rows.count - 1].oid && last.action == .pick
    }

    private func grow() {
        guard canGrow else { return }
        let adding = line[rows.count...rows.count]
        actions.read("Couldn’t Read the Commit", { [repository = actions.repository] in try Self.readRows(adding, repository) }) { [weak self] more in
            guard let self else { return }
            rows += more
            originalOrder += more.map(\.oid)
            reloadRows()
        }
    }

    private func shrink() {
        guard canShrink else { return }
        rows.removeLast()
        originalOrder.removeLast()
        fixOldest()
        reloadRows()
    }

    private func reloadRows() {
        tableView.reloadData()
        update()
    }

    // MARK: - 要約・見込み・実行

    private var hasChanges: Bool {
        rows.map(\.oid) != originalOrder || rows.contains { $0.action != .pick }
    }

    private func summary() -> String {
        let count = { (a: Action) in self.rows.filter { $0.action == a }.count }
        var parts: [String] = []
        if rows.map(\.oid) != originalOrder { parts.append("reordered") }
        if count(.reword) > 0 { parts.append(L("%ld messages", Int(count(.reword)))) }
        if count(.squash) + count(.fixup) > 0 { parts.append(L("%ld combined", Int(count(.squash) + count(.fixup)))) }
        if count(.drop) > 0 { parts.append(L("%ld removed", Int(count(.drop)))) }
        if count(.edit) > 0 { parts.append(L("%ld to change files", Int(count(.edit)))) }
        guard !parts.isEmpty else { return "Tap a commit to choose what to do with it; drag the handles to reorder." }
        return "Changes: \(parts.joined(separator: ", ")). You can Undo this."
    }

    /// 要約を書き直し、一緒に動くブランチとコンフリクトの見込みを読み直す。
    private func update() {
        navigationItem.rightBarButtonItem?.isEnabled = hasChanges && !applying
        refreshFooter()
        previewGeneration += 1
        let generation = previewGeneration
        guard hasChanges else {
            previewLines = []
            if !conflicting.isEmpty {
                conflicting = [:]
                tableView.reloadSections([Section.rows.rawValue], with: .none)
            }
            refreshFooter()
            return
        }
        let edit: [String: Any] = ["kind": "plan", "steps": planSteps()]
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.3) { [weak self, repository = actions.repository] in
            let answer = try? repository.info(["op": "rewritePreview", "edit": edit], as: RewritePreview.self)
            DispatchQueue.main.async { [weak self] in
                guard let self, generation == previewGeneration else { return }
                previewLines = answer.map { $0.lines() } ?? []
                let marks = Dictionary((answer?.conflicts ?? []).map { ($0.oid, $0.files) }, uniquingKeysWith: { a, _ in a })
                if marks.keys.sorted() != conflicting.keys.sorted() {
                    conflicting = marks
                    tableView.reloadSections([Section.rows.rawValue], with: .none)
                }
                refreshFooter()
            }
        }
    }

    private func refreshFooter() {
        UIView.performWithoutAnimation {
            tableView.footerView(forSection: Section.rows.rawValue)?.textLabel?.text =
                tableView(tableView, titleForFooterInSection: Section.rows.rawValue)
            tableView.footerView(forSection: Section.rows.rawValue)?.sizeToFit()
            tableView.beginUpdates()
            tableView.endUpdates()
        }
    }

    /// コアに渡す並び（古い順）。まとまり（squash を含む）の最後の squash に、まとめたメッセージを付ける。
    private func planSteps() -> [[String: Any]] {
        var steps: [[String: Any]] = []
        let ordered = Array(rows.reversed())
        for (i, row) in ordered.enumerated() {
            var step: [String: Any] = ["oid": row.oid, "action": row.action.rawValue]
            switch row.action {
            case .reword: step["message"] = row.newMessage ?? row.message
            case .squash:
                let lastSquash = !ordered[(i + 1)...].prefix { $0.action == .squash || $0.action == .fixup }
                    .contains { $0.action == .squash }
                if lastSquash || i + 1 == ordered.count {
                    step["message"] = row.newMessage ?? Self.combinedMessage(rows, endingAt: rows.count - 1 - i)
                }
            default: break
            }
            steps.append(step)
        }
        return steps
    }

    /// 前と後の絵のシートで確かめてから書き換える。書き換えたら閉じる。積み重ねたブランチがあれば、この編集で一緒に
    /// 動かすかを選べる（macOS の Also move the stacked branches、git の `--update-refs`。最初は rebase.updateRefs の
    /// とおり）。書き換えられなければ一覧に残る（macOS の編集モードと同じく、直してやり直せる）。
    private func applyClicked() {
        guard hasChanges, !applying else { return }
        let steps = planSteps()
        let edit: [String: Any] = ["kind": "plan", "steps": steps]
        let count = rows.count
        applying = true
        navigationItem.rightBarButtonItem?.isEnabled = false
        actions.read("Couldn’t Edit the Commits", { [repository = actions.repository] () -> (RewritePreview?, RewritePreview?) in
            let first = try? repository.info(["op": "rewritePreview", "edit": edit], as: RewritePreview.self)
            // 選べるなら、設定と逆にしたときの見通しも先に読んでおく（選び直すたびに待たせない）。
            guard let first, first.offersStacked, let configured = first.updateRefs?.configured else { return (first, nil) }
            let other = try? repository.info(["op": "rewritePreview", "edit": edit, "updateRefs": !configured],
                                             as: RewritePreview.self)
            return (first, other)
        }) { [weak self] first, other in
            guard let self else { return }
            let configured = first?.updateRefs?.configured ?? false
            let sheet = SyncSheet(title: L("Apply These Changes?"), ok: L("Apply Changes"))
            if other != nil {
                sheet.pickers = [.init(title: L("Stacked Branches"), options: ["Move Them Too", "Leave Them"],
                                       selected: configured ? 0 : 1)]
            }
            let moves = { (sheet: SyncSheet) in sheet.pickers.isEmpty ? configured : sheet.pickers[0].selected == 0 }
            let drawings = [first, other].map { preview in
                preview.flatMap { $0.editDrawing.map { EditDrawingView($0, current: preview?.current) } }
            }
            sheet.update = { sheet in
                let index = moves(sheet) == configured ? 0 : 1
                sheet.drawing = drawings[index]
                sheet.note = (([first, other][index].map { $0.lines() } ?? []) + ["You can Undo this."]).joined(separator: " ")
            }
            sheet.completion = { [weak self] choice, sheet in
                guard let self else { return }
                guard choice == .ok else {
                    applying = false
                    navigationItem.rightBarButtonItem?.isEnabled = hasChanges
                    return
                }
                var command: [String: Any] = ["op": "rewrite", "label": L("Edit %ld Commits", Int(count)), "edit": edit]
                if moves(sheet) != configured { command["updateRefs"] = moves(sheet) }
                actions.perform([command], failure: "Couldn’t Edit the Commits", succeeded: { [weak self] in
                    self?.dismiss(animated: true)
                }, recover: { [weak self] error in
                    // 一覧に残して、その上に理由を出す。
                    guard let self else { return false }
                    applying = false
                    navigationItem.rightBarButtonItem?.isEnabled = hasChanges
                    let alert = UIAlertController(title: "Couldn’t Edit the Commits",
                                                  message: (error as? AmonhenError)?.description ?? "\(error)",
                                                  preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .cancel))
                    present(alert, animated: true)
                    return true
                })
            }
            sheet.present(on: navigationController ?? self)
        }
    }
}
