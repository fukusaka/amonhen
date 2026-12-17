import AmonhenKit
import UIKit

/// subtree（コアの `subtrees`。macOS と同じ形）。
nonisolated struct SubtreeInfo: Decodable, Hashable, Sendable {
    let dir: String
    /// 最後に記録した取り込みが squash だった。
    let squashed: Bool
    /// 前に使った相手（このリポジトリの設定に覚えたもの）。
    let url: String?
    let ref: String?
    let pushRef: String?
    let squash: Bool?
}

/// subtree の一覧と、`git subtree` が使えるか。
nonisolated struct SubtreeList: Decodable, Sendable {
    let available: Bool
    let subtrees: [SubtreeInfo]
}

/// subtree の Add・Pull・Push・Split（macOS の SubtreeSheet と同じ命令）。squash はチェックボックスの代わりに
/// ボタンで選ぶ（前の選び方のほうを先に）。
extension RepositoryActions {
    nonisolated static func readSubtrees(_ repository: Repository) -> SubtreeList? {
        try? repository.info(["op": "subtrees"], as: SubtreeList.self)
    }

    private func subtreeAlert(_ title: String, _ message: String, fields: [(placeholder: String, value: String)]) -> UIAlertController {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        for field in fields {
            alert.addTextField { text in
                text.placeholder = field.placeholder
                text.text = field.value
                text.autocapitalizationType = .none
                text.autocorrectionType = .no
            }
        }
        return alert
    }

    private static func values(_ alert: UIAlertController?) -> [String] {
        (alert?.textFields ?? []).map { $0.text?.trimmingCharacters(in: .whitespaces) ?? "" }
    }

    private func runSubtree(_ action: [String: Any], failure: String) {
        perform([["op": "subtree", "action": action]], failure: failure)
    }

    /// Add Subtree…: 別のリポジトリの ref を、このリポジトリのフォルダに取り込む。フォルダが空なら URL から決める。
    func addSubtree() {
        let alert = subtreeAlert(
            L("Add Subtree"),
            L("Brings another repository’s branch into a folder of this one as a commit (git subtree add). Pull and Push later use the same repository and branch."),
            fields: [(L("Repository URL"), ""), (L("Branch or tag"), ""), ("Folder (from the URL if empty)", "")])
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        for squash in [false, true] {
            alert.addAction(UIAlertAction(title: squash ? "Add Squashed (--squash)" : L("Add"), style: .default) { [weak self, weak alert] _ in
                let v = Self.values(alert)
                guard let self, v.count == 3, !v[0].isEmpty, !v[1].isEmpty else { return }
                let dir = v[2].isEmpty ? Self.defaultSubmodulePath(for: v[0]) : v[2]
                guard !dir.isEmpty else { return }
                runSubtree(["kind": "add", "dir": dir, "url": v[0], "ref": v[1], "squash": squash], failure: "Couldn’t Add the Subtree")
            })
        }
        host?.present(alert, animated: true)
    }

    /// Pull…（`push` なら Push…）: 前に使った相手を入れておく。Pull の squash は前の選び方を先に出す。
    func pullOrPushSubtree(_ subtree: SubtreeInfo, push: Bool) {
        let alert = subtreeAlert(
            push ? L("Push %@", "\(subtree.dir)") : L("Pull %@", "\(subtree.dir)"),
            push ? L("Sends the commits that changed this folder to the repository’s branch, as that repository’s own history (git subtree push).")
                : L("Merges the repository’s branch into this folder (git subtree pull). Conflicts stop it like a merge."),
            fields: [(L("Repository URL"), subtree.url ?? ""), (L("Branch or tag"), (push ? subtree.pushRef ?? subtree.ref : subtree.ref) ?? "")])
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        let choices: [Bool?] = push ? [nil] : (subtree.squash == true ? [true, false] : [false, true])
        for squash in choices {
            let title = push ? "Push" : squash == true ? "Pull Squashed (--squash)" : "Pull"
            alert.addAction(UIAlertAction(title: title, style: .default) { [weak self, weak alert] _ in
                let v = Self.values(alert)
                guard let self, v.count == 2, !v[0].isEmpty, !v[1].isEmpty else { return }
                var action: [String: Any] = ["kind": push ? "push" : "pull", "dir": subtree.dir, "url": v[0], "ref": v[1]]
                if let squash { action["squash"] = squash }
                runSubtree(action, failure: push ? "Couldn’t Push the Subtree" : "Couldn’t Pull the Subtree")
            })
        }
        host?.present(alert, animated: true)
    }

    /// Split…: このフォルダの履歴だけのブランチを作る。名前が空なら `<フォルダ>-split`。
    func splitSubtree(_ subtree: SubtreeInfo) {
        let fallback = (subtree.dir as NSString).lastPathComponent + "-split"
        let alert = subtreeAlert(L("Split %@", "\(subtree.dir)"),
                                 L("Creates a branch with only the history of this folder, its files at the top (git subtree split)."),
                                 fields: [(fallback, "")])
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Create"), style: .default) { [weak self, weak alert] _ in
            let name = Self.values(alert).first ?? ""
            self?.runSubtree(["kind": "split", "dir": subtree.dir, "branch": name.isEmpty ? fallback : name],
                             failure: "Couldn’t Split the Subtree")
        })
        host?.present(alert, animated: true)
    }
}
