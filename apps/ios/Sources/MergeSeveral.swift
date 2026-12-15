import AmonhenKit
import UIKit

/// merge で取り込むもの 1 つ。種類は merge のメッセージの見本に使う（macOS の `MergeSource`）。
struct MergeSource: Equatable {
    enum Kind { case branch, remoteBranch, tag, commit }
    let rev: String
    let kind: Kind
}

/// いくつものブランチ・タグ・コミットを今のブランチに merge する（`git merge a b c`。1 つのコミットにまとめる
/// octopus）。git は最後のもの以外でコンフリクトすると断るので、前もって調べ、そうなりそうなら、ぶつかるものを
/// 最後に回すか、1 つずつ merge することを勧める（macOS と同じ）。順は初めは選んだ順（上から）で、Change the
/// Order… の一覧でドラッグして並べ替えられる（並べ替えたら、その順で調べ直す）。ぶつかるものが 1 つなら「最後に
/// 回す」も選べる。
extension RepositoryActions {
    func mergeSeveral(_ sources: [MergeSource], into branch: String?) {
        let target = branch ?? "HEAD"
        let revs = sources.map(\.rev)
        read("Couldn’t Check the Merge", { [repository] () -> (OctopusPreview?, MergeForecast?, Int?, MergeForecast?) in
            let octopus = try? repository.info(["op": "octopusPreview", "theirs": revs], as: OctopusPreview.self)
            let forecast = try? repository.info(["op": "predictMerge", "ours": "HEAD", "theirs": revs], as: MergeForecast.self)
            // 最後より前でぶつかるのが 1 つだけなら、それを最後に回したときの見込みも先に読む（選び直すたびに待たせない）。
            let steps = forecast?.steps ?? []
            let early = steps.indices.filter { !steps[$0].conflicts.isEmpty && $0 < revs.count - 1 }
            let conflicting = steps.indices.filter { !steps[$0].conflicts.isEmpty }
            guard early.count == 1, conflicting.count == 1 else { return (octopus, forecast, nil, nil) }
            var moved = revs
            moved.append(moved.remove(at: early[0]))
            let other = try? repository.info(["op": "predictMerge", "ours": "HEAD", "theirs": moved], as: MergeForecast.self)
            return (octopus, forecast, early[0], other)
        }) { [self] octopus, forecast, last, movedForecast in
            if octopus?.upToDate == true {
                return inform(L("Already Up to Date"), L("%@ already has all of them.", target))
            }
            let modes = MergeMode.allCases.filter { $0 != .fastForwardOnly }
            let sheet = SyncSheet(title: L("Merge %@ into %@?", "\(sources.count)", "\(target)"), ok: "Merge", other: "Change the Order…")
            sheet.pickers = [
                .init(title: L("Integrate with"), options: modes.map(\.title)),
                .init(title: L("Commits"), options: ["One Merge Commit", "One by One"]),
            ]
            if let last {
                sheet.pickers.append(.init(title: L("Order"), options: ["As Listed", L("Put %@ Last", "\(revs[last])")]))
            }
            let drawing = octopus?.drawing.map {
                OctopusDrawingView($0, current: target, order: revs, subject: Self.mergeMessage(sources, into: branch))
            }
            // 今の選び方での順。
            let order = { (sheet: SyncSheet) -> [MergeSource] in
                guard let last, sheet.pickers.count > 2, sheet.pickers[2].selected == 1 else { return sources }
                var moved = sources
                moved.append(moved.remove(at: last))
                return moved
            }
            sheet.update = { sheet in
                let mode = modes[sheet.pickers[0].selected]
                let oneByOne = sheet.pickers[1].selected == 1
                let ordered = order(sheet)
                let moved = ordered != sources
                let forecast = moved ? movedForecast : forecast
                drawing?.order = ordered.map(\.rev)
                drawing?.subject = Self.mergeMessage(ordered, into: branch)
                sheet.drawing = mode == .git && !oneByOne ? drawing : nil
                var lines: [String] = []
                let steps = forecast?.steps
                for (i, source) in ordered.enumerated() {
                    var line = "\(i + 1). \(source.rev)"
                    if let steps, steps.indices.contains(i) {
                        let files = steps[i].conflicts
                        line += files.isEmpty ? "  ✓" : "  ⚠︎ " + files.joined(separator: ", ")
                    }
                    lines.append(line)
                }
                if let steps {
                    let early = steps.indices.filter { !steps[$0].conflicts.isEmpty && $0 < ordered.count - 1 }
                    if !early.isEmpty, !oneByOne {
                        let names = early.map { ordered[$0].rev }
                        lines.append(early.count == 1 && last != nil
                            ? L("⚠︎ %@ conflicts, and git stops when one before the last conflicts. Put it last to resolve the conflicts in this merge, or merge them one by one.", "\(names[0])")
                            : L("⚠︎ %@ conflict, and git stops when one before the last conflicts. Merge them one by one instead.", "\(ListFormatter.localizedString(byJoining: names))"))
                    } else if let forecast {
                        lines.append(forecast.text)
                    }
                } else if let forecast {
                    lines.append(forecast.text)
                }
                lines.append(oneByOne
                    ? "A merge commit for each, in this order."
                    : "One merge commit with all of them as parents, as git merge does with several branches.")
                lines.append("Message: " + Self.mergeMessage(ordered, into: branch))
                lines.append(mode.note)
                lines.append("You can Undo this.")
                sheet.note = lines.joined(separator: "\n")
            }
            sheet.completion = { [self] choice, sheet in
                if choice == .other, let host {
                    let page = MergeOrderPage(sources: order(sheet)) { [self] reordered in mergeSeveral(reordered, into: branch) }
                    let navigation = UINavigationController(rootViewController: page)
                    return host.present(navigation, animated: true)
                }
                guard choice == .ok else { return }
                let mode = modes[sheet.pickers[0].selected]
                merge(order(sheet).map(\.rev), oneByOne: sheet.pickers[1].selected == 1, mode: mode)
            }
            if let host { sheet.present(on: host) }
        }
    }

    /// `revs` を merge する。1 つのコミットにまとめるのを git が断ったら（何も変わっていない）、1 つずつ merge
    /// するかを尋ねる。1 つずつの merge がコンフリクトで止まったら、まだ merge していないものを知らせる。
    private func merge(_ revs: [String], oneByOne: Bool, mode: MergeMode) {
        var command: [String: Any] = ["op": "merge", "rev": revs]
        if oneByOne { command["oneByOne"] = true }
        if mode != .git { command["mode"] = mode.rawValue }
        perform([command], failure: L("Couldn’t Merge"), recover: { [self] error in
            guard !oneByOne, (error as? AmonhenError)?.kind == "octopus" else { return false }
            ask(L("Can’t Merge Them in One Commit"),
                "git stopped because one of them conflicts before the last, and nothing was changed. Merge them one by one instead? Each makes its own merge commit, and you resolve conflicts as they come. You can Undo them all.",
                actions: [(L("Merge One by One"), .default, { [self] in merge(revs, oneByOne: true, mode: mode) })])
            return true
        }, finished: { [self] result in
            guard !result.remaining.isEmpty else { return }
            inform(L("Not merged yet: %@", "\(ListFormatter.localizedString(byJoining: result.remaining))"),
                   L("Merge them again after resolving these conflicts."))
        })
    }

    /// git が付ける merge のメッセージ（`git fmt-merge-msg` と同じ形。macOS の `Actions.mergeMessage`）。
    static func mergeMessage(_ sources: [MergeSource], into branch: String?) -> String {
        func joined(_ names: [String]) -> String {
            let quoted = names.map { "'\($0)'" }
            guard let last = quoted.last, quoted.count > 1 else { return quoted.first ?? "" }
            return quoted.dropLast().joined(separator: ", ") + " and " + last
        }
        let kinds: [(MergeSource.Kind, String, String)] = [
            (.branch, "branch", "branches"), (.remoteBranch, "remote-tracking branch", "remote-tracking branches"),
            (.tag, "tag", "tags"),
        ]
        var groups: [String] = []
        for (kind, one, many) in kinds {
            let names = sources.filter { $0.kind == kind }.map(\.rev)
            if !names.isEmpty { groups.append((names.count == 1 ? one : many) + " " + joined(names)) }
        }
        var text = "Merge " + groups.joined(separator: ", ")
        let commits = sources.filter { $0.kind == .commit }.map(\.rev)
        if !commits.isEmpty {
            text += (groups.isEmpty ? "" : "; ") + (commits.count == 1 ? "commit " : "commits ") + joined(commits)
        }
        if branch != "main", branch != "master" { text += " into " + (branch ?? "HEAD") }
        return text
    }
}

/// merge する順を並べ替える一覧（macOS のシートの一覧をドラッグするのと同じ）。上から merge する。
final class MergeOrderPage: UITableViewController {
    private var sources: [MergeSource]
    private let done: ([MergeSource]) -> Void

    init(sources: [MergeSource], done: @escaping ([MergeSource]) -> Void) {
        self.sources = sources
        self.done = done
        super.init(style: .insetGrouped)
        title = "Merge Order"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        tableView.isEditing = true
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let button = UIBarButtonItem(title: L("Done"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            let sources = self.sources
            dismiss(animated: true) { self.done(sources) }
        })
        button.style = .done
        navigationItem.rightBarButtonItem = button
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sources.count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "They are merged from the top. git stops when one before the last conflicts, so put the one that conflicts last."
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.text = "\(indexPath.row + 1). \(sources[indexPath.row].rev)"
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle { .none }
    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool { false }
    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { true }

    override func tableView(_ tableView: UITableView, moveRowAt from: IndexPath, to: IndexPath) {
        sources.insert(sources.remove(at: from.row), at: to.row)
        // 番号を付け直す。
        DispatchQueue.main.async { tableView.reloadData() }
    }
}
