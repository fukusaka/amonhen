import AmonhenKit
import UIKit

/// submodule の様子（コアの `submodules`。macOS と同じ形）。
nonisolated struct SubmoduleState: Decodable, Hashable, Sendable {
    let path: String
    let name: String
    let url: String?
    /// 追うブランチ（`update --remote` で進める先）。
    let branch: String?
    /// 取り出してある。
    let initialized: Bool
    /// 中のリポジトリのデータを自分のフォルダに持っている（`.git/modules` に移せる）。
    var ownGitDir: Bool? = nil
    /// 記録したコミットと違うコミットにいる。
    let moved: Bool
    /// 中に、コミットしていない変更か untracked のファイルがある。
    let changed: Bool
    let conflict: Bool

    /// 行の右端の印（SF Symbols の名前と説明。macOS のサイドバーと同じ）。
    var marks: [(symbol: String, help: String)] {
        if conflict { return [("exclamationmark.triangle", L("In conflict"))] }
        if !initialized { return [("circle.dashed", L("Not checked out (Update checks it out)"))] }
        return [moved ? ("arrow.left.arrow.right", L("At another commit than the one recorded (Update goes back to it)")) : nil,
                changed ? ("pencil", L("Has uncommitted changes inside")) : nil].compactMap { $0 }
    }
}

nonisolated struct SubmoduleList: Decodable, Sendable { let submodules: [SubmoduleState] }

/// submodule を足す・取り出す・外す・URL や追うブランチを変える（macOS の SubmoduleSheet と同じ命令）。
extension RepositoryActions {
    nonisolated static func readSubmodules(_ repository: Repository) -> [SubmoduleState]? {
        try? repository.info(["op": "submodules"], as: SubmoduleList.self).submodules
    }

    /// Update: `paths` が空ならすべて。既定は git と同じ（記録したコミット、中の submodule には入らない）。
    func updateSubmodules(_ paths: [String], recursive: Bool = false, remote: Bool = false) {
        perform([["op": "updateSubmodules", "paths": paths, "recursive": recursive, "remote": remote]],
                failure: "Couldn’t Update Submodules")
    }

    /// Update… の選び方（macOS のシートの 2 つのチェックボックス）を、メニューの項目にしたもの。
    func updateSubmodulesMenu(_ paths: [String], title: String) -> UIMenu {
        UIMenu(title: title, image: UIImage(systemName: "arrow.down.circle"), children: [
            UIAction(title: "Also Inside (--recursive)") { [weak self] _ in self?.updateSubmodules(paths, recursive: true) },
            UIAction(title: "Latest of the Followed Branch (--remote)") { [weak self] _ in self?.updateSubmodules(paths, remote: true) },
            UIAction(title: "Both (--recursive --remote)") { [weak self] _ in
                self?.updateSubmodules(paths, recursive: true, remote: true)
            },
        ])
    }

    func syncSubmoduleURLs() {
        perform([["op": "changeSubmodule", "change": ["kind": "sync", "recursive": true]]], failure: "Couldn’t Sync URLs")
    }

    func absorbSubmodule(_ path: String) {
        perform([["op": "changeSubmodule", "change": ["kind": "absorb", "paths": [path]]]],
                failure: "Couldn’t Move the Repository Data")
    }

    /// submodule を SSH 先の上のリポジトリとして開く（worktree を開くのと同じ）。`newWindow` なら新しい窓で（iPad）。
    func openSubmodule(_ path: String, newWindow: Bool = false) {
        guard !repositoryPath.isEmpty else { return }
        let full = (repositoryPath as NSString).appendingPathComponent(path)
        newWindow ? onOpenInNewWindow?(full) : onOpenWorktree?(full)
    }

    /// Add Submodule…: URL・場所・追うブランチ（なくてもよい）。場所が空なら URL から決める（git の既定）。
    func addSubmodule() {
        let alert = UIAlertController(
            title: L("Add Submodule"),
            message: L("Clones the repository into a folder of this one and records it in .gitmodules (git submodule add). Commit to keep it."),
            preferredStyle: .alert)
        for placeholder in [L("Repository URL"), "Folder (from the URL if empty)", L("Branch to follow (optional)")] {
            alert.addTextField { field in
                field.placeholder = placeholder
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
                if placeholder == L("Repository URL") { field.keyboardType = .URL }
            }
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Add"), style: .default) { [weak self, weak alert] _ in
            let values = (alert?.textFields ?? []).map { $0.text?.trimmingCharacters(in: .whitespaces) ?? "" }
            guard let self, values.count == 3, !values[0].isEmpty else { return }
            let path = values[1].isEmpty ? Self.defaultSubmodulePath(for: values[0]) : values[1]
            guard !path.isEmpty else { return }
            perform([["op": "changeSubmodule",
                      "change": ["kind": "add", "url": values[0], "path": path,
                                 "branch": values[2].isEmpty ? NSNull() : values[2]] as [String: Any]]],
                    failure: "Couldn’t Add the Submodule")
        })
        host?.present(alert, animated: true)
    }

    /// URL の最後の部分から `.git` を除いたもの（git が submodule の場所の既定にするもの）。
    nonisolated static func defaultSubmodulePath(for url: String) -> String {
        var last = url.trimmingCharacters(in: .whitespaces)
        while last.hasSuffix("/") { last.removeLast() }
        last = String(last.split(whereSeparator: { $0 == "/" || $0 == ":" }).last ?? "")
        return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
    }

    /// 1 行の入力を聞く（空も許すかを選べる）。
    func askText(_ title: String, _ message: String, initial: String, placeholder: String, button: String,
                         allowEmpty: Bool, done: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = initial
            field.placeholder = placeholder
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: button, style: .default) { [weak alert] _ in
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard allowEmpty || !text.isEmpty else { return }
            done(text)
        })
        host?.present(alert, animated: true)
    }

    /// Edit URL…: `.gitmodules` の URL を変え、このリポジトリの設定にも写す。
    func editSubmoduleURL(_ submodule: SubmoduleState) {
        askText(L("Edit URL of %@", "\(submodule.path)"),
                L("Changes the URL in .gitmodules and copies it to this repository’s settings (git submodule set-url). Commit .gitmodules to share it."),
                initial: submodule.url ?? "", placeholder: L("Repository URL"), button: L("Save"), allowEmpty: false) { [weak self] url in
            self?.perform([["op": "changeSubmodule", "change": ["kind": "setUrl", "path": submodule.path, "url": url]]],
                          failure: "Couldn’t Change the URL")
        }
    }

    /// Branch to Follow…: 空なら既定（リモートの HEAD）。
    func setSubmoduleBranch(_ submodule: SubmoduleState) {
        askText(L("Branch to Follow for %@", "\(submodule.path)"),
                L("Updating with “the latest commit of the branch it follows” moves to this branch’s latest commit. Leave it empty for the remote’s default branch."),
                initial: submodule.branch ?? "", placeholder: L("Default branch"), button: L("Save"), allowEmpty: true) { [weak self] branch in
            self?.perform([["op": "changeSubmodule",
                            "change": ["kind": "setBranch", "path": submodule.path,
                                       "branch": branch.isEmpty ? NSNull() : branch] as [String: Any]]],
                          failure: "Couldn’t Change the Branch to Follow")
        }
    }

    /// Run in Each Submodule…: それぞれの submodule の中で、シェルで命令を動かす。出力は終わってから見せる。
    func runInEachSubmodule() {
        askText(L("Run in Each Submodule"), "Runs the command with the shell in each submodule’s folder (git submodule foreach).",
                initial: "", placeholder: L("Command"), button: L("Run"), allowEmpty: false) { [weak self] command in
            self?.perform([["op": "changeSubmodule", "change": ["kind": "foreach", "command": command, "recursive": false]]],
                          failure: "Couldn’t Run the Command", finished: { [weak self] result in
                if let text = result.text, !text.isEmpty { self?.inform("Output", text) }
            })
        }
    }

    /// Remove…: 作業ツリーと `.gitmodules` から外す。`.git/modules/<name>` は git の既定どおり残すか、消すかを選ぶ。
    func removeSubmodule(_ submodule: SubmoduleState) {
        let remove = { [weak self] (deleteGitDir: Bool) in
            self?.perform([["op": "changeSubmodule",
                            "change": ["kind": "remove", "path": submodule.path, "deleteGitDir": deleteGitDir] as [String: Any]]],
                          failure: "Couldn’t Remove the Submodule")
        }
        ask(L("Remove %@?", "\(submodule.path)"),
            "Removes the folder and its entry in .gitmodules, and stages that. Commit to keep it. This can’t be undone.\n\n"
                + L("Keeping its repository data (.git/modules/%@) brings back the submodule’s commits and stashes when you add it again, including ones not pushed.", submodule.name),
            actions: [(L("Remove Submodule"), .destructive, { remove(false) }),
                      ("Remove and Delete Its Repository Data", .destructive, { remove(true) })])
    }
}
