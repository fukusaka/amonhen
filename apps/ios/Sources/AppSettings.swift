import AmonhenKit
import SwiftUI
import UIKit

/// アプリ全体の設定（macOS の Settings のうち、iOS に当てはまるもの）。値は macOS と同じ名前で UserDefaults に置く
/// （この端末のもの）。
enum AppSettings {
    /// 開いたリポジトリをブックマークに加える（macOS の General > Bookmark repositories you open。既定は入）。
    /// commit-graph を裏で最新にする（macOS の Settings > Performance と同じ。SSH 先の .git に書く）。
    static var writeCommitGraph: Bool {
        get { UserDefaults.standard.bool(forKey: "writeCommitGraph") }
        set { UserDefaults.standard.set(newValue, forKey: "writeCommitGraph") }
    }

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
    /// 開いているリポジトリ（AI の Try で SSH 先の CLI を動かす）。
    var repository: Repository?
    /// そのリポジトリの SSH 先（AI の CLI の場所と版を出す）。
    var repositoryHost: String?
    /// 選んだ AI の CLI の、リポジトリの SSH 先での場所と版（macOS の Settings > AI と同じ）。読んでいなければ nil。
    private var cliInfo: (cli: AssistantCLI, text: String)?
    private enum Row: CaseIterable { case autoBookmark }
    private let general: [Row] = [.autoBookmark]
    /// SSH Hosts の節（macOS の Settings > SSH Hosts の一覧）。
    private var hosts: [String] = []
    /// つながらなかった SSH 先（薄く出す）。
    private var unreachable: Set<String> = []
    private static let hostSection = 4
    /// Theme の節（macOS の Settings > Theme の Color Theme）。
    private static let themeSection = 2

    init() {
        super.init(style: .insetGrouped)
        title = L("Settings")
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

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        reloadHosts()
        checkHosts()
    }

    private func reloadHosts() {
        hosts = SSHHosts.known()
        tableView.reloadSections([Self.hostSection], with: .none)
    }

    /// SSH 先ごとに、つながるかを裏で試す（つながらないものは薄く出す）。
    private func checkHosts() {
        for host in hosts {
            Task.detached {
                let reachable = (try? Session.shared.check(SSHHosts.location(host))) != nil
                await MainActor.run { [weak self] in self?.mark(host, reachable: reachable) }
            }
        }
    }

    private func mark(_ host: String, reachable: Bool) {
        guard reachable == unreachable.contains(host) else { return }
        if reachable { unreachable.remove(host) } else { unreachable.insert(host) }
        if let row = hosts.firstIndex(of: host) {
            tableView.reloadRows(at: [IndexPath(row: row, section: Self.hostSection)], with: .none)
        }
    }

    /// SSH 先を加える（macOS の SSH Hosts の ＋）。
    private func addHost() {
        let alert = UIAlertController(title: "Add an SSH Host", message: "Write it as user@host:port.", preferredStyle: .alert)
        alert.addTextField {
            $0.placeholder = "user@host"
            $0.autocapitalizationType = .none
            $0.autocorrectionType = .no
            $0.keyboardType = .URL
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Add"), style: .default) { [weak self, weak alert] _ in
            guard let host = SSHHosts.normalize(alert?.textFields?.first?.text ?? "") else { return }
            if !SSHHosts.added.contains(host) { SSHHosts.added.append(host) }
            self?.reloadHosts()
            self?.checkHosts()
        })
        present(alert, animated: true)
    }

    /// SSH 先を忘れる（macOS の SSH Hosts の −）。リポジトリや探すフォルダがあれば、外してよいか聞く。
    private func removeHost(_ host: String) {
        let (repositories, folders) = SSHHosts.uses(of: host)
        guard !repositories.isEmpty || !folders.isEmpty else {
            SSHHosts.forget(host)
            reloadHosts()
            return
        }
        var parts: [String] = []
        if !repositories.isEmpty { parts.append(L("%ld repositories", repositories.count)) }
        if !folders.isEmpty { parts.append(L("%ld folders to scan", folders.count)) }
        let alert = UIAlertController(
            title: L("Forget %@?", host),
            message: "Its \(parts.joined(separator: " and ")) will be removed from Repositories. Nothing on the host is changed.",
            preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: "Forget", style: .destructive) { [weak self] _ in
            SSHHosts.forget(host)
            self?.reloadHosts()
        })
        present(alert, animated: true)
    }

    /// SSH 先につないで、そのページの一覧を出す。
    private func openHost(_ host: String) {
        let waiting = UIAlertController(title: L("Connecting to %@…", "\(host)"), message: nil, preferredStyle: .alert)
        present(waiting, animated: true)
        Task.detached {
            let result = Result { try Session.shared.check(SSHHosts.location(host)) }
            await MainActor.run { [weak self] in
                waiting.dismiss(animated: true) {
                    guard let self else { return }
                    switch result {
                    case let .success(repository):
                        self.mark(host, reachable: true)
                        self.navigationController?.pushViewController(HostSettingsViewController(host: host, repository: repository), animated: true)
                    case let .failure(error):
                        self.mark(host, reachable: false)
                        let alert = UIAlertController(title: L("Couldn’t Connect to %@", host), message: "\(error)", preferredStyle: .alert)
                        alert.addAction(UIAlertAction(title: "OK", style: .default))
                        self.present(alert, animated: true)
                    }
                }
            }
        }
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 8 }

    /// AI の節（macOS の Settings > AI）。
    static let aiSection = 7

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        // History（macOS の Appearance の History）: 並び順の 1 行と、行の項目。GitHub は macOS の Accounts。
        [general.count, 3 + HistoryDisplay.entries.count, 4 + SyntaxTheme.imported.count + Self.backdropRows, 5, hosts.count + 2, 1, 2, aiRows.count][section]
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        [L("General"), L("History"), L("Theme"), "GitHub", "SSH Hosts", L("Performance"), L("Caches"), "AI"][section]
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        [
            "Repositories you open are added to Bookmarks on the Repositories screen.",
            "Also in Display in the menu of a long press on the branch name.",
            "Colors for syntax and diffs, a theme for each appearance. Swipe an imported theme to remove it. The background image is laid thinly over the window.",
            "Read with gh on the SSH host, signed in there.",
            "Hosts of the repositories and folders on Repositories, and those added here. Tap one for its connection and git settings.",
            "Writes to .git on the SSH host when a repository opens and after Fetch and Pull, except in repositories git maintenance looks after.",
            nil,
            aiFooter,
        ][section]
    }

    /// AI の節の説明: 選んだものが使えなければその理由。CLI ならリポジトリの SSH 先での場所と版も。
    private var aiFooter: String {
        let current = AssistSettings.assistant
        switch current {
        case .none: return L("Explains commits, hunks and conflicts, and suggests commit messages.")
        case .apple: return AppleModel.unavailableReason ?? L("Runs on this device; nothing is sent out.")
        case .claude, .codex:
            let about = L("Runs the CLI on the repository’s SSH host, signed in there. The repository’s content goes to the service the CLI uses.")
            guard let info = cliInfo, info.cli == current else {
                loadCLIInfo()
                return about
            }
            return about + "\n\n" + info.text
        }
    }

    /// 選んだ CLI を、開いているリポジトリの SSH 先で探し、場所と版を読む（macOS の Settings > AI の場所と版）。
    /// リポジトリの外から開いた Settings では読まない（どの SSH 先かが決まらない）。
    private var loadingCLI: AssistantCLI?
    private func loadCLIInfo() {
        let cli = AssistSettings.assistant
        guard let repository, cli == .claude || cli == .codex, loadingCLI != cli else { return }
        loadingCLI = cli
        let host = repositoryHost ?? "SSH host"
        Task { [weak self] in
            let text = await Task.detached { HostConnectionView.describe(cli, on: repository) }.value
            guard let self else { return }
            self.loadingCLI = nil
            self.cliInfo = (cli, "\(host): " + text)
            self.tableView.reloadSections([Self.aiSection], with: .none)
        }
    }

    /// AI の節の行。会話の出し方は iPad だけ（iPhone はいつもシート）。
    private enum AIRow { case assistant, model, translation, language, prompts, layout, forget, deleteConversations }
    private var aiRows: [AIRow] {
        [.assistant, .model, .translation, .language, .prompts] + (traitCollection.userInterfaceIdiom == .pad ? [.layout] : [])
            + [.forget, .deleteConversations]
    }

    /// AI の節の行: 使うもの・モデル・言語・プロンプト・会話の出し方・リポジトリごとの許可・残した会話。
    private func aiCell(_ cell: UITableViewCell, _ content: inout UIListContentConfiguration, row: Int) {
        func menu(_ title: String, _ choices: [(String, Bool)], enabled: Bool = true, _ pick: @escaping (Int) -> Void) {
            content.text = title
            content.textProperties.color = enabled ? .label : .secondaryLabel
            let button = UIButton(configuration: .plain())
            button.showsMenuAsPrimaryAction = true
            button.changesSelectionAsPrimaryAction = true
            button.isEnabled = enabled
            button.menu = UIMenu(children: choices.enumerated().map { index, choice in
                UIAction(title: choice.0, state: choice.1 ? .on : .off) { [weak self] _ in
                    pick(index)
                    self?.tableView.reloadSections([Self.aiSection], with: .none)
                }
            })
            button.sizeToFit()
            cell.accessoryView = button
        }
        let current = AssistSettings.assistant
        func action(_ title: String) {
            content.text = title
            content.textProperties.color = tableView.tintColor
            cell.selectionStyle = .default
        }
        switch aiRows[row] {
        case .assistant:
            menu(L("AI"), AssistantCLI.allCases.map { ($0.title, $0 == current) }) { AssistSettings.assistant = AssistantCLI.allCases[$0] }
        case .model:
            let models = current.models
            if models.isEmpty {
                menu(L("Model"), [(L("Default"), true)], enabled: false) { _ in }
            } else {
                let chosen = AssistSettings.model(current)
                menu(L("Model"), models.map { ($0.title, $0.id == chosen) }) { AssistSettings.setModel(models[$0].id, for: current) }
            }
        case .translation:
            // メッセージの翻訳に使うもの（macOS の Settings > AI の Translation）。
            let engines = TranslationEngine.allCases
            let chosen = AssistSettings.translationEngine
            menu(L("Translate messages with"), engines.map { ($0.title, $0 == chosen) }) { AssistSettings.translationEngine = engines[$0] }
            if chosen == .ai, !Translator.aiAvailable {
                content.secondaryText = L("No AI is available. Apple Translation is used instead.")
                content.secondaryTextProperties.color = .systemRed
            }
        case .language:
            let languages = ["日本語", "English"]
            menu(L("Language for translations and explanations"), languages.map { ($0, $0 == AssistSettings.language) }) { AssistSettings.language = languages[$0] }
        case .prompts:
            content.text = L("Prompts")
            cell.accessoryType = .disclosureIndicator
            cell.selectionStyle = .default
        case .layout:
            let layouts = AssistantLayout.allCases
            menu(L("Show conversations in"), layouts.map { ($0.title, $0 == AssistSettings.layout) }) { AssistSettings.layout = layouts[$0] }
        case .forget:
            action(L("Forget Per-Repository Permissions"))
        case .deleteConversations:
            action(L("Delete Saved Conversations"))
        }
    }

    /// Theme の節の行（macOS の Settings > Theme の Color Theme と同じ並び）。読み込んだテーマはその後ろに。
    private func themeCell(_ cell: UITableViewCell, _ content: inout UIListContentConfiguration, row: Int) {
        func menu(_ title: String, dark: Bool, current: String, _ pick: @escaping (String) -> Void) {
            content.text = title
            let button = UIButton(configuration: .plain())
            button.showsMenuAsPrimaryAction = true
            button.changesSelectionAsPrimaryAction = true
            // macOS と同じく System、合う外観のテーマ、ほかの外観のテーマを区切って並べる。
            let themes = SyntaxTheme.builtIn + SyntaxTheme.imported
            func actions(_ list: [SyntaxTheme]) -> UIMenu {
                UIMenu(options: .displayInline, children: list.map { theme in
                    UIAction(title: theme.name, state: theme.name == current ? .on : .off) { _ in pick(theme.name) }
                })
            }
            button.menu = UIMenu(children: [actions([.system]), actions(themes.filter { $0.dark == dark }),
                                            actions(themes.filter { $0.dark != dark })])
            button.sizeToFit()
            cell.accessoryView = button
        }
        switch row {
        case 0: menu(L("Light appearance"), dark: false, current: ThemeSettings.syntaxThemeLight) { ThemeSettings.syntaxThemeLight = $0 }
        case 1: menu(L("Dark appearance"), dark: true, current: ThemeSettings.syntaxThemeDark) { ThemeSettings.syntaxThemeDark = $0 }
        case 2:
            content.text = L("Use standard colors for diffs")
            let toggle = UISwitch()
            toggle.isOn = ThemeSettings.diffStandardColors
            toggle.addAction(UIAction { action in
                ThemeSettings.diffStandardColors = (action.sender as? UISwitch)?.isOn ?? false
            }, for: .valueChanged)
            cell.accessoryView = toggle
        case 3:
            content.text = L("Import VSCode Theme…")
            content.textProperties.color = tableView.tintColor
            cell.selectionStyle = .default
        case let row where row >= 4 + SyntaxTheme.imported.count:
            backdropCell(cell, &content, row: row - 4 - SyntaxTheme.imported.count)
        default:
            let theme = SyntaxTheme.imported[row - 4]
            content.text = theme.name
            content.secondaryText = theme.dark ? L("Dark") : L("Light")
            content.prefersSideBySideTextAndSecondaryText = true
        }
    }

    /// 背景の行の数（画像・置き方・画像の透過率・ツールバーの色・ツールバーの不透明度）。
    private static let backdropRows = 5

    /// 窓の背景の行（macOS の Settings > Theme の背景画像とツールバーの色。iOS は窓の後ろを透かせないので透過はない）。
    private func backdropCell(_ cell: UITableViewCell, _ content: inout UIListContentConfiguration, row: Int) {
        func slider(_ title: String, _ value: Double, _ range: ClosedRange<Float>, enabled: Bool, _ set: @escaping (Double) -> Void) {
            content.text = title
            content.textProperties.color = enabled ? .label : .secondaryLabel
            let slider = UISlider(frame: CGRect(x: 0, y: 0, width: 200, height: 30))
            slider.minimumValue = range.lowerBound
            slider.maximumValue = range.upperBound
            slider.value = Float(value)
            slider.isEnabled = enabled
            slider.addAction(UIAction { action in set(Double((action.sender as? UISlider)?.value ?? 0)) }, for: .valueChanged)
            cell.accessoryView = slider
        }
        let image = Backdrop.image
        switch row {
        case 0:
            content.text = L("Background Image")
            content.secondaryText = image?.lastPathComponent ?? L("None")
            content.prefersSideBySideTextAndSecondaryText = true
            cell.selectionStyle = .default
            if image != nil {
                let clear = UIButton(type: .close)
                clear.addAction(UIAction { [weak self] _ in
                    try? Backdrop.setImage(from: nil)
                    self?.tableView.reloadSections([Self.themeSection], with: .none)
                }, for: .touchUpInside)
                clear.sizeToFit()
                cell.accessoryView = clear
            }
        case 1:
            content.text = "Image Placement"
            content.textProperties.color = image != nil ? .label : .secondaryLabel
            let button = UIButton(configuration: .plain())
            button.showsMenuAsPrimaryAction = true
            button.changesSelectionAsPrimaryAction = true
            button.isEnabled = image != nil
            button.menu = UIMenu(children: Backdrop.Placement.allCases.map { placement in
                UIAction(title: placement.title, state: placement == Backdrop.placement ? .on : .off) { _ in Backdrop.placement = placement }
            })
            button.sizeToFit()
            cell.accessoryView = button
        case 2:
            slider("Image Transparency", Backdrop.imageTransparency, 0.5...0.95, enabled: image != nil) { Backdrop.imageTransparency = $0 }
        case 3:
            content.text = "Toolbar Color"
            let well = UIColorWell()
            well.supportsAlpha = false
            well.selectedColor = Backdrop.toolbarColor.flatMap(Backdrop.color(hex:))
            well.addAction(UIAction { [weak self] action in
                Backdrop.toolbarColor = (action.sender as? UIColorWell)?.selectedColor.map(Backdrop.hex)
                self?.tableView.reloadSections([Self.themeSection], with: .none)
            }, for: .valueChanged)
            var views: [UIView] = [well]
            if Backdrop.toolbarColor != nil {
                let clear = UIButton(type: .close)
                clear.addAction(UIAction { [weak self] _ in
                    Backdrop.toolbarColor = nil
                    self?.tableView.reloadSections([Self.themeSection], with: .none)
                }, for: .touchUpInside)
                views.insert(clear, at: 0)
            }
            let stack = UIStackView(arrangedSubviews: views)
            stack.spacing = 12
            stack.alignment = .center
            stack.frame.size = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            cell.accessoryView = stack
        default:
            slider("Toolbar Opacity", Backdrop.toolbarOpacity, 0.05...1, enabled: Backdrop.toolbarColor != nil) { Backdrop.toolbarOpacity = $0 }
        }
    }

    /// 背景画像を選ぶ（ファイル App から。写して使う）。
    private var pickingBackdrop = false

    private func chooseBackdropImage() {
        pickingBackdrop = true
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
        picker.delegate = self
        present(picker, animated: true)
    }

    /// VSCode のテーマ（JSON）をファイルから読み込む（macOS の Import VSCode Theme…）。
    private func importTheme() {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.json, .item], asCopy: true)
        picker.allowsMultipleSelection = true
        picker.delegate = self
        present(picker, animated: true)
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
                self?.tableView.reloadSections([3], with: .none)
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
        case 0: toggle(L("Show each commit’s CI status in History"), AppSettings.gitHubCIStatus) { AppSettings.gitHubCIStatus = $0 }
        case 1: toggle(L("Use commit authors’ GitHub avatars"), AppSettings.gitHubAvatars) { AppSettings.gitHubAvatars = $0 }
        case 2:
            menu(L("Branches to read CI for"), [(L("Current and default branch"), AppSettings.gitHubCIDefaultBranch),
                                             (L("Current branch only"), !AppSettings.gitHubCIDefaultBranch)]) {
                AppSettings.gitHubCIDefaultBranch = $0 == 0
            }
        case 3:
            let counts = [100, 50, 30]
            menu(L("Commits to read per branch"), counts.map { (L("Last %ld", Int($0)), $0 == AppSettings.gitHubCICommits) }) {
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
        if indexPath.section == Self.hostSection {
            if indexPath.row == hosts.count {
                content.text = "Add an SSH Host…"
                content.textProperties.color = tableView.tintColor
                cell.selectionStyle = .default
            } else if indexPath.row == hosts.count + 1 {
                content.text = L("This Device’s SSH Keys")
                cell.accessoryType = .disclosureIndicator
                cell.selectionStyle = .default
            } else {
                let host = hosts[indexPath.row]
                let dimmed = unreachable.contains(host)
                content.text = host
                content.textProperties.color = dimmed ? .secondaryLabel : .label
                content.secondaryText = dimmed ? "unreachable" : nil
                cell.accessoryType = .disclosureIndicator
                cell.selectionStyle = .default
            }
            cell.contentConfiguration = content
            return cell
        }
        if indexPath.section == 5 {
            content.text = L("Write commit-graph automatically")
            let toggle = UISwitch()
            toggle.isOn = AppSettings.writeCommitGraph
            toggle.addAction(UIAction { [weak toggle] _ in AppSettings.writeCommitGraph = toggle?.isOn ?? false }, for: .valueChanged)
            cell.accessoryView = toggle
            cell.contentConfiguration = content
            return cell
        }
        if indexPath.section == Self.themeSection {
            themeCell(cell, &content, row: indexPath.row)
            cell.contentConfiguration = content
            return cell
        }
        if indexPath.section == 6 {
            // キャッシュ（macOS の Performance > Caches の History と AI Results）: 名前と説明、右に大きさと Clear。
            let ai = indexPath.row == 1
            let bytes = ai ? Assistant.cacheSize() : HistoryCache.size()
            content = UIListContentConfiguration.subtitleCell()
            content.text = ai ? L("AI Results") : L("History")
            content.secondaryText = ai
                ? L("Answers the same question again without asking the AI.")
                : L("Opens History right away next time. Cleared, it is read from git again.")
            content.secondaryTextProperties.color = .secondaryLabel
            let format = ByteCountFormatter()
            format.countStyle = .file
            format.allowsNonnumericFormatting = false  // 0 も「Zero KB」でなく数で（macOS と同じ）
            let size = UILabel()
            size.text = format.string(fromByteCount: bytes)
            size.textColor = .secondaryLabel
            size.font = .preferredFont(forTextStyle: .body)
            let clear = UIButton(configuration: .plain(), primaryAction: UIAction(title: L("Clear")) { [weak self] _ in
                do {
                    if ai { Assistant.clearCache() } else { try HistoryCache.clear() }
                } catch {
                    let alert = UIAlertController(title: L("Couldn’t clear the cache"), message: error.localizedDescription, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    self?.present(alert, animated: true)
                }
                self?.tableView.reloadSections([6], with: .none)
            })
            clear.isEnabled = bytes > 0
            let accessory = UIStackView(arrangedSubviews: [size, clear])
            accessory.spacing = 8
            accessory.alignment = .center
            accessory.frame.size = accessory.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            cell.accessoryView = accessory
            cell.contentConfiguration = content
            return cell
        }
        if indexPath.section == Self.aiSection {
            aiCell(cell, &content, row: indexPath.row)
            cell.contentConfiguration = content
            return cell
        }
        if indexPath.section == 3 {
            gitHubCell(cell, &content, row: indexPath.row)
            cell.contentConfiguration = content
            return cell
        }
        if indexPath.section == 1 {
            if indexPath.row == 0 {
                content.text = L("Order")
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
                content.text = L("One Line per Commit")
                let toggle = UISwitch()
                toggle.isOn = HistoryDisplay.oneLine
                toggle.addAction(UIAction { action in
                    HistoryDisplay.oneLine = (action.sender as? UISwitch)?.isOn ?? false
                }, for: .valueChanged)
                cell.accessoryView = toggle
            } else if indexPath.row == 2 {
                // 詳細の作者のアバター（macOS の Show Avatars。切ると Gravatar・GitHub に取りに行かない）。
                content.text = L("Show Avatars")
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
            content.text = L("Bookmark repositories you open")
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
        if indexPath.section == Self.hostSection {
            if indexPath.row == hosts.count {
                addHost()
            } else if indexPath.row == hosts.count + 1 {
                navigationController?.pushViewController(UIHostingController(rootView: DeviceKeysView()), animated: true)
            } else {
                openHost(hosts[indexPath.row])
            }
            return
        }
        if indexPath.section == Self.themeSection, indexPath.row == 3 { return importTheme() }
        if indexPath.section == Self.aiSection {
            switch aiRows[indexPath.row] {
            case .prompts:
                let prompts = PromptsViewController()
                prompts.repository = repository
                navigationController?.pushViewController(prompts, animated: true)
            case .forget:
                Assistant.forgetRepositoryDecisions()
                Toast.show(L("Forgot the per-repository permissions."), in: view)
            case .deleteConversations:
                let alert = UIAlertController(title: L("Delete Saved Conversations"),
                                              message: L("Conversations are kept on this device per repository (the latest 20)."),
                                              preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
                alert.addAction(UIAlertAction(title: L("Delete"), style: .destructive) { _ in AssistantStore.removeAll() })
                present(alert, animated: true)
            default: break
            }
            return
        }
        if indexPath.section == Self.themeSection, indexPath.row == 4 + SyntaxTheme.imported.count { return chooseBackdropImage() }
        guard indexPath.section == 1, indexPath.row > 2 else { return }
        HistoryDisplay.items.formSymmetricDifference(HistoryDisplay.entries[indexPath.row - 3].0)
        tableView.reloadRows(at: [indexPath], with: .none)
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        indexPath.section == Self.hostSection && indexPath.row < hosts.count
            || indexPath.section == Self.themeSection && indexPath.row > 3 && indexPath.row < 4 + SyntaxTheme.imported.count
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath) -> UISwipeActionsConfiguration? {
        if indexPath.section == Self.themeSection, indexPath.row > 3, indexPath.row < 4 + SyntaxTheme.imported.count {
            let name = SyntaxTheme.imported[indexPath.row - 4].name
            return UISwipeActionsConfiguration(actions: [UIContextualAction(style: .destructive, title: L("Remove")) { [weak self] _, _, done in
                SyntaxTheme.imported.removeAll { $0.name == name }
                self?.tableView.reloadSections([Self.themeSection], with: .automatic)
                done(true)
            }])
        }
        guard indexPath.section == Self.hostSection, indexPath.row < hosts.count else { return nil }
        let host = hosts[indexPath.row]
        return UISwipeActionsConfiguration(actions: [UIContextualAction(style: .destructive, title: "Forget") { [weak self] _, _, done in
            self?.removeHost(host)
            done(true)
        }])
    }
}

/// History の永続キャッシュ（SSH 先のリポジトリの History を次に開いたときすぐ出す）。置き場所はアプリの Caches の中。
enum HistoryCache {
    static var directory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("history")
    }

    /// 中のファイルの大きさの合計。
    static func size() -> Int64 {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: Array(keys))?.compactMap { $0 as? URL } ?? []
        return files.reduce(0) { sum, file in
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { return sum }
            return sum + Int64(values.fileSize ?? 0)
        }
    }

    /// 中を消す（フォルダは残す。開いているリポジトリは次に書くときに作り直す）。
    static func clear() throws {
        for url in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            try FileManager.default.removeItem(at: url)
        }
    }
}

extension AppSettingsViewController: UIDocumentPickerDelegate {
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { pickingBackdrop = false }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if pickingBackdrop {
            pickingBackdrop = false
            do {
                try Backdrop.setImage(from: urls.first)
            } catch {
                let alert = UIAlertController(title: "Couldn’t use the image", message: error.localizedDescription, preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "OK", style: .default))
                present(alert, animated: true)
            }
            tableView.reloadSections([Self.themeSection], with: .none)
            return
        }
        // macOS と同じく、同じ名前は置き換え、読み込んだテーマをその外観で使う。
        var failures: [String] = []
        for url in urls {
            do {
                let theme = try SyntaxTheme.importVSCode(url)
                SyntaxTheme.imported = SyntaxTheme.imported.filter { $0.name != theme.name } + [theme]
                if theme.dark { ThemeSettings.syntaxThemeDark = theme.name } else { ThemeSettings.syntaxThemeLight = theme.name }
            } catch {
                failures.append(L("Couldn’t read %@: %@", "\(url.lastPathComponent)", "\(error.localizedDescription)"))
            }
        }
        tableView.reloadSections([Self.themeSection], with: .automatic)
        guard !failures.isEmpty else { return }
        let alert = UIAlertController(title: "Couldn’t import the theme", message: failures.joined(separator: "\n"), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}
