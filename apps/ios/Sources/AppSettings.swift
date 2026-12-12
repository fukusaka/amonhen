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

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { general.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { "General" }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "Repositories you open are added to Bookmarks on the Repositories screen."
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = cell.defaultContentConfiguration()
        cell.selectionStyle = .none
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
}
