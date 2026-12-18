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

/// Customize Toolbar…（macOS のツールバーのカスタマイズのシート）。上が並べるもの（ドラッグで並べ替え、−で外す）、
/// 下がほかに置けるもの（＋で足す）。変えるとすぐ窓のツールバーに出る。
final class ToolbarCustomizationController: UITableViewController {
    private var chosen = ToolbarTool.chosen
    /// ほかに置けるもの（スペースはいくつでも置けるので、いつも出す）。
    private var others: [ToolbarTool] { ToolbarTool.allCases.filter { $0.repeats || !chosen.contains($0) } }

    init() {
        super.init(style: .insetGrouped)
        title = L("Customize Toolbar")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: L("Restore Defaults"), primaryAction: UIAction { [weak self] _ in
                self?.chosen = ToolbarTool.defaults
                self?.save()
                self?.tableView.reloadData()
            })
        tableView.isEditing = true
        tableView.allowsSelectionDuringEditing = true
    }

    private func save() {
        ToolbarTool.chosen = chosen
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        [chosen.count, others.count, 2][section]
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        [L("Toolbar"), L("More Items"), L("Show")][section]
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 0 ? L("Drag to reorder. The toolbar shows them from left to right; a flexible space pushes what follows it to the right.") : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 2 {
            // 出し方（macOS の Show: Icon Only・Text Only）。
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = cell.defaultContentConfiguration()
            let text = indexPath.row == 1
            content.text = text ? L("Text Only") : L("Icon Only")
            cell.contentConfiguration = content
            // 表は編集中なので、印は編集中の付属品に置く。
            cell.editingAccessoryType = text == ToolbarTool.textOnly ? .checkmark : .none
            return cell
        }
        let tool = indexPath.section == 0 ? chosen[indexPath.row] : others[indexPath.row]
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = tool.title
        content.secondaryText = tool.detail
        content.secondaryTextProperties.color = .secondaryLabel
        content.image = UIImage(systemName: tool.symbol)
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, editingStyleForRowAt indexPath: IndexPath) -> UITableViewCell.EditingStyle {
        [.delete, .insert, .none][indexPath.section]
    }

    override func tableView(_ tableView: UITableView, shouldIndentWhileEditingRowAt indexPath: IndexPath) -> Bool {
        indexPath.section != 2
    }

    override func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        indexPath.section == 2 ? indexPath : nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        ToolbarTool.textOnly = indexPath.row == 1
        tableView.reloadSections([2], with: .none)
    }

    override func tableView(_ tableView: UITableView, titleForDeleteConfirmationButtonForRowAt indexPath: IndexPath) -> String? {
        L("Remove")
    }

    override func tableView(
        _ tableView: UITableView, commit editingStyle: UITableViewCell.EditingStyle, forRowAt indexPath: IndexPath
    ) {
        switch editingStyle {
        case .delete:
            chosen.remove(at: indexPath.row)
        case .insert:
            chosen.append(others[indexPath.row])
        default:
            return
        }
        save()
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, canMoveRowAt indexPath: IndexPath) -> Bool { indexPath.section == 0 }

    override func tableView(
        _ tableView: UITableView, targetIndexPathForMoveFromRowAt source: IndexPath, toProposedIndexPath proposed: IndexPath
    ) -> IndexPath {
        // 並べ替えは上の区切りの中だけ。
        proposed.section == 0 ? proposed : IndexPath(row: chosen.count - 1, section: 0)
    }

    override func tableView(_ tableView: UITableView, moveRowAt source: IndexPath, to destination: IndexPath) {
        let tool = chosen.remove(at: source.row)
        chosen.insert(tool, at: destination.row)
        save()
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
