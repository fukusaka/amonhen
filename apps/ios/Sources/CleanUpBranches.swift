import AmonhenKit
import UIKit

/// 片付けてよいブランチ（エンジンの `branchCleanup` の答え）。
struct BranchCleanup: Decodable, Sendable {
    struct Branch: Decodable, Sendable {
        let name: String
        /// merged（既定のブランチに取り込み済み）・pullRequest（プルリクエストでマージ済み）・gone（上流が消えた）。
        let reason: String
        let force: Bool
        /// 初めから選んでおくか（上流が消えただけのものは選ばない）。
        let checked: Bool
        let pullRequest: Int?
        let upstream: String?
    }
    let base: String?
    let branches: [Branch]
}

extension RepositoryActions {
    /// 片付けてよいブランチ（既定のブランチに取り込み済み・上流が消えた）を並べ、選んだものをまとめて消す（Undo は 1 回で
    /// まとめて戻す）。macOS と同じ。iOS では gh を使えないので、プルリクエストで（squash・rebase で）マージしたものは
    /// 探さない。
    func cleanUpBranches() {
        read("Couldn’t List the Branches to Clean Up", { [repository] in
            try repository.info(["op": "branchCleanup", "pullRequests": [] as [Any]], as: BranchCleanup.self)
        }) { [self] cleanup in
            let base = cleanup.base ?? "main"
            guard !cleanup.branches.isEmpty else {
                return inform("No Branches to Clean Up", "No branch is merged into \(base) or left without its upstream.")
            }
            let sheet = CleanUpBranchesSheet(cleanup: cleanup) { [self] chosen in
                perform([["op": "deleteBranches", "branches": chosen.map { ["name": $0.name, "force": $0.force] as [String: Any] }]],
                        failure: "Couldn’t Delete the Branches")
            }
            let navigation = UINavigationController(rootViewController: sheet)
            navigation.modalPresentationStyle = .formSheet
            navigation.sheetPresentationController?.detents = [.medium(), .large()]
            navigation.sheetPresentationController?.prefersGrabberVisible = true
            host?.present(navigation, animated: true)
        }
    }
}

/// Clean Up Branches のシート。理由ごとの見出しの下にブランチを並べ、押して選ぶ（✓）。
final class CleanUpBranchesSheet: UITableViewController {
    private let groups: [(title: String, branches: [BranchCleanup.Branch])]
    private var chosen: Set<String>
    private let onDelete: ([BranchCleanup.Branch]) -> Void

    init(cleanup: BranchCleanup, onDelete: @escaping ([BranchCleanup.Branch]) -> Void) {
        let base = cleanup.base ?? "main"
        let titles: [(String, String)] = [
            ("merged", "Merged into \(base)"),
            ("pullRequest", "Merged by a pull request (squash or rebase)"),
            ("gone", "Upstream gone, not merged (their own commits go with them)"),
        ]
        groups = titles.compactMap { reason, title in
            let branches = cleanup.branches.filter { $0.reason == reason }
            return branches.isEmpty ? nil : (title, branches)
        }
        chosen = Set(cleanup.branches.filter(\.checked).map(\.name))
        self.onDelete = onDelete
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Clean Up Branches"
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "branch")
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        updateButton()
    }

    private func updateButton() {
        let count = chosen.count
        let button = UIBarButtonItem(title: count == 1 ? "Delete 1 Branch" : "Delete \(count) Branches", primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            let branches = groups.flatMap(\.branches).filter { self.chosen.contains($0.name) }
            dismiss(animated: true) { self.onDelete(branches) }
        })
        if #available(iOS 26.0, *) { button.style = .prominent }
        button.tintColor = .systemRed
        button.isEnabled = count > 0
        navigationItem.rightBarButtonItem = button
    }

    override func numberOfSections(in tableView: UITableView) -> Int { groups.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { groups[section].branches.count }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? { groups[section].title }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        // 説明は最後の節の下に 1 回だけ（macOS のダイアログの本文）。
        section == groups.count - 1
            ? "Deletes the checked branches. The current branch, favorites and branches used by a worktree aren’t listed. You can Undo this." : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "branch", for: indexPath)
        let branch = groups[indexPath.section].branches[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = branch.name
        content.image = UIImage(systemName: chosen.contains(branch.name) ? "checkmark.circle.fill" : "circle")
        content.imageProperties.tintColor = chosen.contains(branch.name) ? .tintColor : .tertiaryLabel
        if let number = branch.pullRequest {
            content.secondaryText = "#\(number)"
        } else if branch.reason == "gone", let upstream = branch.upstream {
            content.secondaryText = upstream
        }
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let name = groups[indexPath.section].branches[indexPath.row].name
        if chosen.contains(name) { chosen.remove(name) } else { chosen.insert(name) }
        tableView.reloadRows(at: [indexPath], with: .none)
        updateButton()
    }
}
