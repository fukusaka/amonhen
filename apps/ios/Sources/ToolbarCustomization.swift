import UIKit

/// ツールバーに置けるボタン（名前は macOS のツールバーと同じく英語のまま。macOS のツールバーに置ける項目のうち、iOS にあるもの）。並べるものとその順は
/// Customize Toolbar… で選び、UserDefaults に置く（どの窓・どのリポジトリでも同じ。macOS と同じくアプリで 1 つ）。
enum ToolbarTool: String, CaseIterable {
    case undo, fetch, pull, push, merge, rebase, stash, pop, newBranch, assistant

    static let changed = Notification.Name("toolbarToolsChanged")
    private static let key = "toolbarTools"
    /// 既定の並び（左から。今までのツールバーと同じ）。
    static let defaults: [ToolbarTool] = [.undo, .fetch, .pull, .push, .assistant]

    /// 並べるボタン（左から）。
    static var chosen: [ToolbarTool] {
        get {
            guard let names = UserDefaults.standard.stringArray(forKey: key) else { return defaults }
            return names.compactMap(ToolbarTool.init(rawValue:))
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
        case .undo: L("Undo")
        case .fetch: "Fetch"
        case .pull: "Pull"
        case .push: "Push"
        case .merge: "Merge"
        case .rebase: "Rebase"
        case .stash: "Stash"
        case .pop: "Pop"
        case .newBranch: "Branch"
        case .assistant: "AI"
        }
    }

    var symbol: String {
        switch self {
        case .undo: "arrow.uturn.backward"
        case .fetch: "arrow.trianglehead.2.clockwise"
        case .pull: "arrow.down"
        case .push: "arrow.up"
        case .merge: "arrow.triangle.merge"
        case .rebase: "arrow.triangle.branch"
        case .stash: "archivebox"
        case .pop: "archivebox.circle"
        case .newBranch: "plus.square.on.square"
        case .assistant: "sparkles"
        }
    }

    /// 選ぶ画面の説明（macOS のツールバーの項目のツールチップと同じ中身）。
    var detail: String {
        switch self {
        case .undo: L("Undo the last operation")
        case .fetch: L("Fetch all remotes")
        case .pull: L("Review the incoming commits and how to integrate them")
        case .push: L("Review the commits to send")
        case .merge: L("Merge a branch into the current branch")
        case .rebase: L("Rebase the current branch onto a branch")
        case .stash: L("Stash your uncommitted changes")
        case .pop: L("Apply the latest stash and remove it")
        case .newBranch: L("New branch from HEAD")
        case .assistant: L("Show the AI conversations (when an AI is chosen in Settings)")
        }
    }
}

/// Customize Toolbar…（macOS のツールバーのカスタマイズのシート）。上が並べるもの（ドラッグで並べ替え、−で外す）、
/// 下がほかに置けるもの（＋で足す）。変えるとすぐ窓のツールバーに出る。
final class ToolbarCustomizationController: UITableViewController {
    private var chosen = ToolbarTool.chosen
    private var others: [ToolbarTool] { ToolbarTool.allCases.filter { !chosen.contains($0) } }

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
        tableView.allowsSelectionDuringEditing = false
    }

    private func save() {
        ToolbarTool.chosen = chosen
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? chosen.count : others.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? L("Toolbar") : L("More Items")
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 0 ? L("Drag to reorder. The toolbar shows them from left to right.") : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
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
        indexPath.section == 0 ? .delete : .insert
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
