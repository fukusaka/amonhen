import UIKit

/// Stash のシート（macOS の Stash Changes のシートを iOS の形にしたもの）。メッセージ、何を stash するか（すべて・
/// stage した変更だけ）、stage した変更を残すか、untracked のファイルを含めるか。既定は git と同じく、追跡している
/// ファイルの変更をすべて。
final class StashSheet: UITableViewController, UIAdaptivePresentationControllerDelegate {
    /// 選んだ答え（`stashPush` の命令）。Cancel なら nil。
    var completion: (([String: Any]?) -> Void)?
    private let paths: [String]
    private var onlyStaged = false
    private let field = UITextField()
    // スイッチは行ごとに作る（同じ UISwitch を作り直した行にも付けると、行の配置が終わらなくなる）。
    private var keepIndex = false
    private var untracked = false
    private var answered = false

    /// `paths` があれば、そのファイルの変更だけ。`untrackedChosen` なら untracked を最初から含める（含めないと git が断る）。
    init(paths: [String] = [], untrackedChosen: Bool = false) {
        self.paths = paths
        super.init(style: .insetGrouped)
        title = paths.isEmpty ? L("Stash Changes")
            : paths.count == 1 ? L("Stash Changes in %@", "\((paths[0] as NSString).lastPathComponent)") : L("Stash Changes in %ld Files", Int(paths.count))
        untracked = untrackedChosen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.finish(nil) })
        let button = UIBarButtonItem(title: "Stash", primaryAction: UIAction { [weak self] _ in self?.finish(self?.command) })
        button.style = .done
        navigationItem.rightBarButtonItem = button
        // ファイル名が入ると長くなるので、iPhone の幅でも切れないよう 2 行まで折り返して縮める（Pull・Push のシートと同じ）。
        let heading = UILabel()
        heading.text = title
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.numberOfLines = 2
        heading.textAlignment = .center
        heading.adjustsFontSizeToFitWidth = true
        heading.minimumScaleFactor = 0.8
        navigationItem.titleView = heading
        field.placeholder = L("Message (optional)")
        field.clearButtonMode = .whileEditing
        field.returnKeyType = .done
        field.addAction(UIAction { [weak self] _ in self?.field.resignFirstResponder() }, for: .editingDidEndOnExit)
    }

    private var command: [String: Any] {
        var command: [String: Any] = [
            "op": "stashPush", "includeUntracked": untracked, "keepIndex": keepIndex, "staged": onlyStaged,
            "paths": paths,
        ]
        let message = field.text?.trimmingCharacters(in: .whitespaces) ?? ""
        if !message.isEmpty { command["message"] = message }
        return command
    }

    private func finish(_ command: [String: Any]?) {
        guard !answered else { return }
        answered = true
        view.endEditing(true)
        dismiss(animated: true) { [self] in completion?(command) }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard !answered else { return }
        answered = true
        completion?(nil)
    }

    /// `host` の上にシートとして出す。
    func present(on host: UIViewController) {
        let navigation = UINavigationController(rootViewController: self)
        navigation.modalPresentationStyle = .formSheet
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        navigation.sheetPresentationController?.prefersGrabberVisible = true
        navigation.presentationController?.delegate = self
        host.present(navigation, animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 3 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { section == 0 ? 1 : 2 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? "Stash" : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 2 && onlyStaged ? "Only the staged changes can’t be combined with these." : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        switch indexPath.section {
        case 0:
            cell.selectionStyle = .none
            field.frame = cell.contentView.bounds.insetBy(dx: 20, dy: 0)
            field.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cell.contentView.addSubview(field)
            return cell
        case 1:
            content.text = indexPath.row == 0 ? L("All changes") : L("Only the staged changes")
            cell.accessoryType = (indexPath.row == 1) == onlyStaged ? .checkmark : .none
        default:
            cell.selectionStyle = .none
            content.text = indexPath.row == 0 ? L("Keep the staged changes in the working tree (--keep-index)") : L("Include untracked files")
            content.textProperties.numberOfLines = 0
            let toggle = UISwitch()
            toggle.isOn = indexPath.row == 0 ? keepIndex : untracked
            toggle.addAction(UIAction { [weak self, weak toggle] _ in
                guard let self, let toggle else { return }
                if indexPath.row == 0 { keepIndex = toggle.isOn } else { untracked = toggle.isOn }
            }, for: .valueChanged)
            // stage した変更だけのときは、ほかの選び方は git が受けない。
            toggle.isEnabled = !onlyStaged
            content.textProperties.color = onlyStaged ? .secondaryLabel : .label
            cell.accessoryView = toggle
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 1 else { return }
        onlyStaged = indexPath.row == 1
        if onlyStaged {
            keepIndex = false
            untracked = false
        }
        tableView.reloadSections([1, 2], with: .none)
    }
}

extension RepositoryActions {
    /// 作業中の変更を stash する（シートで選んでから）。`paths` があれば、そのファイルの変更だけ。
    func stash(paths: [String] = [], untrackedChosen: Bool = false) {
        guard let host else { return }
        let sheet = StashSheet(paths: paths, untrackedChosen: untrackedChosen)
        sheet.completion = { [weak self] command in
            guard let command else { return }
            self?.perform([command], failure: L("Couldn’t Stash"))
        }
        sheet.present(on: host)
    }

    /// 最新の stash（`stash@{0}`）を戻して消す（どの stash かを見せてから）。
    func popLatestStash() {
        read("Couldn’t Read Stashes", { [repository] in
            try repository.loadRefs().items.first { $0.kind == .stash }.map { ($0.name, $0.detail) }
        }) { [self] latest in
            guard let (name, message) = latest else { return inform("No Stashes", "There’s no stash to pop.") }
            applyStash(name, message: message, pop: true)
        }
    }
}
