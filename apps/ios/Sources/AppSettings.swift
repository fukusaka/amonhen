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

    // MARK: GitHub（macOS の Accounts > GitHub と同じ名前。SSH 先の gh で読む。変えたら `gitHubChanged` を知らせる）

    static let gitHubChanged = Notification.Name("gitHubSettingsChanged")

    private static func bool(_ key: String, _ value: Bool) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? value }

    private static func set(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: gitHubChanged, object: nil)
    }

    /// History のコミットごとに CI の状態を読んで出すか（既定は出す）。
    static var gitHubCIStatus: Bool {
        get { bool("gitHubCIStatus", true) }
        set { set(newValue, "gitHubCIStatus") }
    }

    /// コミットの作者の GitHub のアバターを使うか（既定は使う。使わなければ Gravatar だけ）。
    static var gitHubAvatars: Bool {
        get { bool("gitHubAvatars", true) }
        set { set(newValue, "gitHubAvatars") }
    }

    /// CI を読むブランチに、既定のブランチも含めるか（既定は含める。外すと今のブランチだけ）。
    static var gitHubCIDefaultBranch: Bool {
        get { bool("gitHubCIDefaultBranch", true) }
        set { set(newValue, "gitHubCIDefaultBranch") }
    }

    /// ブランチごとに読む直近のコミットの数（既定は 100）。
    static var gitHubCICommits: Int {
        get { [30, 50, 100].contains(UserDefaults.standard.integer(forKey: "gitHubCICommits")) ? UserDefaults.standard.integer(forKey: "gitHubCICommits") : 100 }
        set { set(newValue, "gitHubCICommits") }
    }

    /// アバターの URL は、リポジトリを開いて最初の 1 回だけ読むか（既定はそうする。2 回目からは CI の状態だけ）。
    static var gitHubAvatarsOnce: Bool {
        get { bool("gitHubAvatarsOnce", true) }
        set { set(newValue, "gitHubAvatarsOnce") }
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

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        // History（macOS の Appearance の History）: 並び順の 1 行と、行の項目。GitHub は macOS の Accounts。
        [general.count, 3 + HistoryDisplay.entries.count, 5][section]
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        ["General", "History", "GitHub"][section]
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        [
            "Repositories you open are added to Bookmarks on the Repositories screen.",
            "Also in Display in the menu of a long press on the branch name.",
            "Read with gh on the SSH host, signed in there.",
        ][section]
    }

    /// GitHub の節の行（macOS の Accounts > GitHub と同じ並び）。
    private func gitHubCell(_ cell: UITableViewCell, _ content: inout UIListContentConfiguration, row: Int) {
        let reading = AppSettings.gitHubCIStatus || AppSettings.gitHubAvatars
        func toggle(_ title: String, _ value: Bool, enabled: Bool = true, _ set: @escaping (Bool) -> Void) {
            content.text = title
            content.textProperties.color = enabled ? .label : .secondaryLabel
            let toggle = UISwitch()
            toggle.isOn = value
            toggle.isEnabled = enabled
            toggle.addAction(UIAction { [weak self] action in
                set((action.sender as? UISwitch)?.isOn ?? value)
                self?.tableView.reloadSections([2], with: .none)
            }, for: .valueChanged)
            cell.accessoryView = toggle
        }
        func menu(_ title: String, _ choices: [(String, Bool)], _ pick: @escaping (Int) -> Void) {
            content.text = title
            content.textProperties.color = reading ? .label : .secondaryLabel
            let button = UIButton(configuration: .plain())
            button.showsMenuAsPrimaryAction = true
            button.changesSelectionAsPrimaryAction = true
            button.isEnabled = reading
            button.menu = UIMenu(children: choices.enumerated().map { index, choice in
                UIAction(title: choice.0, state: choice.1 ? .on : .off) { _ in pick(index) }
            })
            button.sizeToFit()
            cell.accessoryView = button
        }
        switch row {
        case 0: toggle("Show each commit’s CI status in History", AppSettings.gitHubCIStatus) { AppSettings.gitHubCIStatus = $0 }
        case 1: toggle("Use commit authors’ GitHub avatars", AppSettings.gitHubAvatars) { AppSettings.gitHubAvatars = $0 }
        case 2:
            menu("Branches to read CI for", [("Current and default branch", AppSettings.gitHubCIDefaultBranch),
                                             ("Current branch only", !AppSettings.gitHubCIDefaultBranch)]) {
                AppSettings.gitHubCIDefaultBranch = $0 == 0
            }
        case 3:
            let counts = [100, 50, 30]
            menu("Commits to read per branch", counts.map { ("Last \($0)", $0 == AppSettings.gitHubCICommits) }) {
                AppSettings.gitHubCICommits = counts[$0]
            }
        default:
            toggle("Read avatar URLs only once per repository", AppSettings.gitHubAvatarsOnce, enabled: AppSettings.gitHubAvatars) {
                AppSettings.gitHubAvatarsOnce = $0
            }
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        cell.selectionStyle = .none
        cell.accessoryView = nil
        cell.accessoryType = .none
        if indexPath.section == 2 {
            gitHubCell(cell, &content, row: indexPath.row)
            cell.contentConfiguration = content
            return cell
        }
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
