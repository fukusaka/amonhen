import AmonhenKit
import UIKit

/// サイドバーで選んだいくつものブランチ・タグをまとめて扱う（macOS のサイドバーの複数選択の右クリックと同じ項目と
/// 文言）。
extension RepositoryActions {
    private static let canUndo = L("You can Undo this.")
    private static let cantUndo = L("This can’t be undone.")

    /// いくつかのブランチをまとめて消す前に確かめる。どこにも取り込まれていないコミットのあるものは、それを並べて
    /// Delete Anyway で消す（1 本だけ断られて途中で止まることがない）。Undo は 1 回でまとめて戻す。
    func deleteBranches(_ names: [String]) {
        read("Couldn’t Check the Branches", { [repository] () throws -> [(String, CommitRange)] in
            let refs = try repository.loadRefs()
            return try names.map { name in
                func only(_ base: String) throws -> CommitRange {
                    try repository.info(["op": "between", "base": base, "tip": name, "limit": 30], as: CommitRange.self)
                }
                // git と同じく、今のブランチか上流のどちらかに取り込まれていれば消せる。少ないほうと比べる。
                let item = refs.items.first { $0.kind == .local && $0.name == name }
                let fromHead = try only("HEAD")
                guard fromHead.count > 0, let upstream = item.flatMap({ $0.gone ? nil : $0.detail }) else { return (name, fromHead) }
                let fromUpstream = try only(upstream)
                return (name, fromUpstream.count < fromHead.count ? fromUpstream : fromHead)
            }
        }) { [self] ranges in
            let unmerged = ranges.filter { $0.1.count > 0 }
            let sheet = SyncSheet(title: L("Delete %ld branches?", Int(names.count)), ok: unmerged.isEmpty ? L("Delete") : L("Delete Anyway"), destructive: true)
            sheet.note = names.joined(separator: ", ") + "\n"
                + (unmerged.isEmpty ? "" : "Some commits are on no other branch; they go with the branch. ") + Self.canUndo
            sheet.lists = unmerged.map { (L("Commits only on %@", "\($0.0)"), $0.1) }
            let force = Set(unmerged.map(\.0))
            sheet.completion = { [self] choice, _ in
                guard choice == .ok else { return }
                perform([["op": "deleteBranches", "branches": names.map { ["name": $0, "force": force.contains($0)] as [String: Any] }]],
                        failure: "Couldn’t Delete the Branches")
            }
            if let host { sheet.present(on: host) }
        }
    }

    /// ブランチをまとめてそれぞれの上流へ送る前に確かめる（送ったものは Undo では戻せない）。
    func pushBranches(_ items: [RefItem]) {
        let lines = items.map { "\($0.name) → \($0.detail ?? "") (" + L("%ld commits", Int($0.ahead)) + ")" }
        ask(L("Push %ld branches?", Int(items.count)), lines.joined(separator: "\n") + "\n\n" + Self.cantUndo, actions: [("Push", .default, { [self] in
            perform(items.compactMap { item in
                guard let upstream = item.detail, let slash = upstream.firstIndex(of: "/") else { return nil }
                return ["op": "push", "remote": String(upstream[..<slash]), "branch": item.name,
                        "remoteBranch": String(upstream[upstream.index(after: slash)...]), "force": false, "setUpstream": false]
            }, failure: L("Couldn’t Push"))
        })])
    }

    /// いくつものタグの push と削除の項目。リモートごとに、まだないものだけ Push、別のタグがあるものだけ Replace、
    /// あるものだけ「… から削除」（読んでいないリモートには全部）。名前を並べて確かめる。
    func severalTagsMenu(_ names: [String], remotes: [String], tagRemotes: TagRemotes?) -> [UIMenuElement] {
        let list = names.joined(separator: "\n") + "\n\n"
        var pushes: [UIMenuElement] = []
        var deletes: [UIMenuElement] = [
            UIAction(title: L("Delete %ld Tags…", Int(names.count)), image: UIImage(systemName: "trash")) { [weak self] _ in
                self?.ask(L("Delete %ld tags?", Int(names.count)), list + "The remotes keep theirs. " + Self.canUndo, actions: [(L("Delete"), .default, {
                    self?.perform(names.map { ["op": "deleteTag", "name": $0] }, failure: "Couldn’t Delete the Tags")
                })])
            },
        ]
        for remote in remotes {
            let checked = tagRemotes?.checked(remote) != nil
            let state = { (name: String) in tagRemotes?.state(of: name, on: remote) }
            let toPush = checked ? names.filter { state($0) == .missing } : names
            let toReplace = checked ? names.filter { state($0) == .different } : []
            let onRemote = checked ? names.filter { state($0) != .missing } : names
            let lines = { (tags: [String]) in tags.joined(separator: "\n") + "\n\n" }
            if !toPush.isEmpty {
                pushes.append(UIAction(title: toPush.count == 1 ? L("Push %@ to %@…", "\(toPush[0])", "\(remote)") : L("Push %ld Tags to %@…", Int(toPush.count), "\(remote)"), image: UIImage(systemName: "arrow.up")) { [weak self] _ in
                    self?.ask(toPush.count == 1 ? L("Push %@ to %@?", "\(toPush[0])", "\(remote)") : L("Push %ld tags to %@?", Int(toPush.count), "\(remote)"), lines(toPush) + L("Everyone who fetches from %@ gets them.", remote) + sentenceGap + Self.cantUndo,
                              actions: [("Push", .default, {
                        self?.perform([["op": "pushTags", "remote": remote, "names": toPush]], failure: L("Couldn’t Push"))
                    })])
                })
            }
            if !toReplace.isEmpty {
                pushes.append(UIAction(title: toReplace.count == 1 ? L("Replace %@ on %@…", "\(toReplace[0])", "\(remote)") : L("Replace %ld Tags on %@…", Int(toReplace.count), "\(remote)"), image: UIImage(systemName: "arrow.up.square")) { [weak self] _ in
                    self?.ask(toReplace.count == 1 ? L("Replace %@ on %@?", "\(toReplace[0])", "\(remote)") : L("Replace %ld tags on %@?", Int(toReplace.count), "\(remote)"),
                              lines(toReplace) + L("%@ has different tags with these names; yours replace them for everyone who fetches.", remote) + sentenceGap + Self.cantUndo,
                              actions: [(L("Replace"), .destructive, {
                        self?.perform([["op": "pushTags", "remote": remote, "names": toReplace, "force": true]], failure: L("Couldn’t Push"))
                    })])
                })
            }
            if !onRemote.isEmpty {
                deletes.append(UIAction(title: onRemote.count == 1 ? L("Delete %@ from %@…", "\(onRemote[0])", "\(remote)") : L("Delete %ld Tags from %@…", Int(onRemote.count), "\(remote)"), image: UIImage(systemName: "icloud.slash"),
                                        attributes: .destructive) { [weak self] _ in
                    var message = lines(onRemote) + L("Everyone who fetches from %@ loses them; yours stay.", remote) + sentenceGap + Self.cantUndo
                    if !checked { message += sentenceGap + L("Whether %@ has them hasn’t been checked yet (Fetch reads it).", remote) }
                    self?.ask(onRemote.count == 1 ? L("Delete %@ from %@?", "\(onRemote[0])", "\(remote)") : L("Delete %ld tags from %@?", Int(onRemote.count), "\(remote)"), message, actions: [(L("Delete"), .destructive, {
                        self?.perform([["op": "pushTags", "remote": remote, "names": onRemote, "delete": true]], failure: L("Couldn’t Push"))
                    })])
                })
            }
        }
        var menu: [UIMenuElement] = []
        if !pushes.isEmpty { menu.append(UIMenu(options: .displayInline, children: pushes)) }
        menu.append(UIMenu(options: .displayInline, children: deletes))
        return menu
    }
}
