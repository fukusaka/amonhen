import AmonhenKit
import UIKit

/// アプリ全体の設定（macOS の Settings のうち、iOS に当てはまるもの）。値は macOS と同じ名前で UserDefaults に置く
/// （この端末のもの）。
enum AppSettings {
    /// 開いたリポジトリをブックマークに加える（macOS の General > Bookmark repositories you open。既定は入）。
    static var autoBookmark: Bool {
        get { UserDefaults.standard.object(forKey: "autoBookmark") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoBookmark") }
    }
}

/// Settings の画面（リポジトリの一覧の ⚙︎）。macOS の Settings の窓のページを節にする。
final class AppSettingsViewController: UITableViewController {
    private enum Row: CaseIterable { case autoBookmark }
    private let general: [Row] = [.autoBookmark]

    init() {
        super.init(style: .insetGrouped)
        title = "Settings"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        // History（macOS の Appearance の History）: 並び順の 1 行と、行の項目。
        section == 0 ? general.count : 3 + HistoryDisplay.entries.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? "General" : "History"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 0
            ? "Repositories you open are added to Bookmarks on the Repositories screen."
            : "Also in Display in the menu of a long press on the branch name."
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        cell.selectionStyle = .none
        cell.accessoryView = nil
        cell.accessoryType = .none
        if indexPath.section == 1 {
            if indexPath.row == 0 {
                content.text = "Order"
                let button = UIButton(configuration: .plain())
                button.showsMenuAsPrimaryAction = true
                button.changesSelectionAsPrimaryAction = true
                button.menu = UIMenu(children: [HistoryOrder.date, .topo].map { order in
                    UIAction(title: order.title, state: order == HistoryDisplay.order ? .on : .off) { [weak self] _ in
                        HistoryDisplay.order = order
                        // 題の幅が変わるので、行ごと作り直す。
                        self?.tableView.reloadRows(at: [indexPath], with: .none)
                    }
                })
                button.sizeToFit()
                cell.accessoryView = button
            } else if indexPath.row == 1 {
                content.text = "One Line per Commit"
                let toggle = UISwitch()
                toggle.isOn = HistoryDisplay.oneLine
                toggle.addAction(UIAction { action in
                    HistoryDisplay.oneLine = (action.sender as? UISwitch)?.isOn ?? false
                }, for: .valueChanged)
                cell.accessoryView = toggle
            } else if indexPath.row == 2 {
                // 詳細の作者のアバター（macOS の Show Avatars。切ると Gravatar・GitHub に取りに行かない）。
                content.text = "Show Avatars"
                let toggle = UISwitch()
                toggle.isOn = HistoryDisplay.showAvatars
                toggle.addAction(UIAction { action in
                    HistoryDisplay.showAvatars = (action.sender as? UISwitch)?.isOn ?? true
                }, for: .valueChanged)
                cell.accessoryView = toggle
            } else {
                let (item, title) = HistoryDisplay.entries[indexPath.row - 3]
                content.text = title
                cell.selectionStyle = .default
                cell.accessoryType = HistoryDisplay.items.contains(item) ? .checkmark : .none
            }
            cell.contentConfiguration = content
            return cell
        }
        switch general[indexPath.row] {
        case .autoBookmark:
            content.text = "Bookmark repositories you open"
            let toggle = UISwitch()
            toggle.isOn = AppSettings.autoBookmark
            toggle.addAction(UIAction { action in
                AppSettings.autoBookmark = (action.sender as? UISwitch)?.isOn ?? true
            }, for: .valueChanged)
            cell.accessoryView = toggle
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1, indexPath.row > 2 else { return }
        HistoryDisplay.items.formSymmetricDifference(HistoryDisplay.entries[indexPath.row - 3].0)
        tableView.reloadRows(at: [indexPath], with: .none)
    }
}
