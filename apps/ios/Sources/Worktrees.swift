import AmonhenKit
import UIKit

/// コアの `worktrees` の 1 つ（`crates/core/src/worktree.rs`。macOS の `WorktreeInfo` と同じ形）。
struct WorktreeInfo: Decodable, Hashable, Sendable {
    let path: String
    let head: String?
    let branch: String?
    let detached: Bool
    let bare: Bool
    let locked: String?
    let prunable: String?
    let main: Bool
    /// 開いているリポジトリの worktree（書き込む先、✎）。
    let current: Bool

    /// 見せる名前: フォルダの名前。同じ名前のものがほかにあれば、見分けがつくところまで親のフォルダを足す。
    var name: String

    private enum CodingKeys: String, CodingKey {
        case path, head, branch, detached, bare, locked, prunable, main, current
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        path = try c.decode(String.self, forKey: .path)
        head = try c.decodeIfPresent(String.self, forKey: .head)
        branch = try c.decodeIfPresent(String.self, forKey: .branch)
        detached = try c.decode(Bool.self, forKey: .detached)
        bare = try c.decode(Bool.self, forKey: .bare)
        locked = try c.decodeIfPresent(String.self, forKey: .locked)
        prunable = try c.decodeIfPresent(String.self, forKey: .prunable)
        main = try c.decode(Bool.self, forKey: .main)
        current = try c.decode(Bool.self, forKey: .current)
        name = path.split(separator: "/").last.map(String.init) ?? path
    }

    /// ✎ 開いている worktree、⌂ メインの作業ツリー、⑂ 追加した worktree（macOS のサイドバーと同じ印）。
    var mark: String { current ? "✎" : main ? "⌂" : "⑂" }

    /// `list` の名前を、重ならないところまで親のフォルダを足して決める（macOS と同じ）。
    static func disambiguate(_ list: [WorktreeInfo]) -> [WorktreeInfo] {
        let parts = list.map { $0.path.split(separator: "/").map(String.init) }
        var depth = Array(repeating: 1, count: list.count)
        func label(_ i: Int) -> String { parts[i].suffix(depth[i]).joined(separator: "/") }
        while true {
            var grew = false
            for (_, members) in Dictionary(grouping: list.indices, by: label) where members.count > 1 {
                for i in members where depth[i] < parts[i].count {
                    depth[i] += 1
                    grew = true
                }
            }
            if !grew { break }
        }
        return list.indices.map { i in
            var w = list[i]
            if !parts[i].isEmpty { w.name = label(i) }
            return w
        }
    }
}

struct WorktreeList: Decodable {
    let worktrees: [WorktreeInfo]
}

/// コアの `worktreeChanges` の答え（worktree ごとの変更のあるファイルの数）。
struct WorktreeChangesList: Decodable {
    struct Entry: Decodable {
        let path: String
        let count: Int?
    }
    let worktrees: [Entry]
}

/// worktree の操作（macOS の Repository > New Worktree… とサイドバーの worktree の右クリック）。
extension RepositoryActions {
    /// worktree の一覧と、ほかの worktree の変更の数を読む（裏のスレッドで）。
    nonisolated static func readWorktrees(_ repository: Repository) -> (list: [WorktreeInfo], changes: [String: Int])? {
        guard let list = try? repository.info(["op": "worktrees"], as: WorktreeList.self).worktrees else { return nil }
        let others = list.filter { !$0.current && $0.prunable == nil && !$0.bare }.map(\.path)
        var changes: [String: Int] = [:]
        if list.count > 1, !others.isEmpty,
           let counted = try? repository.info(["op": "worktreeChanges", "paths": others, "fresh": false], as: WorktreeChangesList.self) {
            for entry in counted.worktrees { changes[entry.path] = entry.count ?? 0 }
        }
        return (WorktreeInfo.disambiguate(list), changes)
    }

    /// `start` から worktree を作る。`existingBranch` なら、`start`（checkout していないローカルブランチ）をそのまま
    /// checkout する。作ったら、その worktree をリポジトリとして開く。
    func newWorktree(from start: String = "HEAD", existingBranch: Bool = false) {
        let shown = start.count == 40 ? String(start.prefix(8)) : start
        let alert = UIAlertController(
            title: L("New Worktree"),
            message: existingBranch ? L("Checks out %@ in a new folder.", "\(start)")
                : L("Creates a branch from %@ and checks it out in a new folder.", "\(shown)"),
            preferredStyle: .alert)
        // フォルダの既定は、リポジトリの隣の「<名前>-<ブランチ>」（macOS と同じ）。
        let base = repositoryPath
        let parent = base.split(separator: "/").dropLast().joined(separator: "/")
        let repoName = base.split(separator: "/").last.map(String.init) ?? "repo"
        func defaultFolder(_ branch: String) -> String {
            let name = branch.replacingOccurrences(of: "/", with: "-")
            return name.isEmpty ? "" : "/\(parent)/\(repoName)-\(name)"
        }
        alert.addTextField { field in
            field.placeholder = L("Branch name")
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            if existingBranch {
                field.text = start
                field.isEnabled = false
            }
        }
        alert.addTextField { field in
            field.placeholder = existingBranch ? defaultFolder(start) : L("Folder")
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        // 名前を書くと、フォルダの欄の既定（薄い字）も変わる。
        if let branch = alert.textFields?.first, let folder = alert.textFields?.last, !existingBranch {
            branch.addAction(UIAction { _ in
                folder.placeholder = defaultFolder(branch.text?.trimmingCharacters(in: .whitespaces) ?? "")
                if folder.placeholder?.isEmpty ?? true { folder.placeholder = L("Folder") }
            }, for: .editingChanged)
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Create"), style: .default) { [self, weak alert] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !name.isEmpty else { return }
            var path = alert?.textFields?.last?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            if path.isEmpty { path = defaultFolder(name) }
            var command: [String: Any] = ["op": "worktreeAdd", "path": path, "start": start]
            if !existingBranch { command["newBranch"] = name }
            perform([command], failure: "Couldn’t Create the Worktree", succeeded: { [weak self] in
                self?.openCreatedWorktree(path: path, branch: name)
            })
        })
        host?.present(alert, animated: true)
    }

    /// 作った worktree を開く。`~` で始まるパスは SSH 先のホームなので、作ったブランチの worktree を一覧で探す。
    private func openCreatedWorktree(path: String, branch: String) {
        guard path.hasPrefix("~") else { return askToOpen(path) }
        let repository = self.repository
        DispatchQueue.global(qos: .userInitiated).async {
            let list = Self.readWorktrees(repository)?.list
            DispatchQueue.main.async { [weak self] in
                if let found = list?.first(where: { $0.branch == branch })?.path { self?.askToOpen(found) }
            }
        }
    }

    /// 作った worktree を今開くか聞く（開くと、このリポジトリの画面はその worktree の画面に替わる）。
    private func askToOpen(_ path: String) {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        let alert = UIAlertController(title: L("Open the Worktree “%@”?", name),
                                      message: "The worktree is created. You can open it now, or later from the sidebar.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Not Now", style: .cancel))
        alert.addAction(UIAlertAction(title: L("Open"), style: .default) { [weak self] _ in self?.onOpenWorktree?(path) })
        host?.present(alert, animated: true)
    }

    /// worktree を消す（変更が残っていれば、それも捨てると確かめてから --force）。開いている worktree とメインは消せない。
    func removeWorktree(_ info: WorktreeInfo) {
        guard !info.main, !info.current else { return }
        // 消すと戻せないので、今の数を数えて確かめる。
        let repository = self.repository
        DispatchQueue.global(qos: .userInitiated).async {
            let fresh = try? repository.info(["op": "worktreeChanges", "paths": [info.path], "fresh": true], as: WorktreeChangesList.self)
            let changes = fresh?.worktrees.first?.count ?? 0
            DispatchQueue.main.async { [weak self] in self?.confirmRemoveWorktree(info, changes: changes) }
        }
    }

    private func confirmRemoveWorktree(_ info: WorktreeInfo, changes: Int) {
        var message = changes > 0
            ? L("%@ has uncommitted changes in %ld files. They are lost with the folder. The branch stays.", info.path, changes) + sentenceGap + L("This can’t be undone.")
            : L("Removes the folder %@. The branch stays.", info.path) + sentenceGap + L("This can’t be undone.")
        if let reason = info.locked {
            message = (reason.isEmpty ? L("This worktree is locked.") : L("This worktree is locked: “%@”.", "\(reason)"))
                + " Removing it unlocks it first. " + message
        }
        let alert = UIAlertController(title: L("Remove the worktree “%@”?", "\(info.name)"), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: info.locked != nil ? L("Unlock and Remove") : L("Remove Worktree"), style: .destructive) { [self] _ in
            perform([["op": "worktreeRemove", "path": info.path, "force": changes > 0 || info.locked != nil]],
                    failure: "Couldn’t Remove the Worktree")
        })
        host?.present(alert, animated: true)
    }

    /// worktree をロックする（git が prune・remove・move で消したり移したりしない）。理由は git の記録に残る。
    func lockWorktree(_ info: WorktreeInfo) {
        let alert = UIAlertController(
            title: L("Lock the Worktree “%@”?", "\(info.name)"),
            message: L("git then won’t prune, remove or move it, for example while it is on a disk that isn’t always connected (git worktree lock)."),
            preferredStyle: .alert)
        alert.addTextField { $0.placeholder = L("Reason (optional)") }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Lock"), style: .default) { [self, weak alert] _ in
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            perform([["op": "worktreeLock", "path": info.path, "reason": text.isEmpty ? NSNull() : text] as [String: Any]],
                    failure: "Couldn’t Lock the Worktree")
        })
        host?.present(alert, animated: true)
    }

    func unlockWorktree(_ info: WorktreeInfo) {
        perform([["op": "worktreeUnlock", "path": info.path]], failure: "Couldn’t Unlock the Worktree")
    }

    /// worktree のフォルダを移す（git worktree move）。開いている worktree は移せない（画面が古いパスを指したままになる）。
    func moveWorktree(_ info: WorktreeInfo) {
        guard !info.current else { return }
        askFolder(title: L("Move the Worktree “%@”", "\(info.name)"), message: L("Moves the folder and tells git where it is now (git worktree move)."),
                  initial: info.path, button: L("Move")) { [self] to in
            perform([["op": "worktreeMove", "path": info.path, "to": to]], failure: "Couldn’t Move the Worktree")
        }
    }

    /// フォルダが見つからない worktree: 手で移した先を教えて、つながりを直す（git worktree repair）。
    func locateWorktree(_ info: WorktreeInfo) {
        askFolder(title: L("Locate the Worktree “%@”", "\(info.name)"),
                  message: L("If you moved its folder yourself, give where it is now, and git reconnects it (git worktree repair)."),
                  initial: info.path, button: L("Reconnect")) { [self] to in
            perform([["op": "worktreeRepair", "paths": [to]]], failure: "Couldn’t Reconnect the Worktree")
        }
    }

    /// フォルダがなくなった worktree の記録を片付ける。
    func pruneWorktrees() {
        perform([["op": "worktreePrune"]], failure: "Couldn’t Prune Worktrees")
    }

    private func askFolder(title: String, message: String, initial: String, button: String, done: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = initial
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: button, style: .default) { [weak alert] _ in
            let path = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !path.isEmpty, path != initial else { return }
            done(path)
        })
        host?.present(alert, animated: true)
    }
}
