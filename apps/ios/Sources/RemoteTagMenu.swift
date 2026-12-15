import AmonhenKit
import SwiftUI
import UIKit

/// サイドバーのリモート・タグの長押しのメニューの操作（macOS のサイドバーの Remotes の右クリック・タグの右クリックと
/// 同じ項目と文言）。
extension RepositoryActions {
    private static let canUndo = L("You can Undo this.")
    private static let cantUndo = L("This can’t be undone.")

    // MARK: - リモート

    nonisolated private struct RemoteList: Decodable { let remotes: [RemoteEntry] }

    /// `name` のリモート（名前・URL）を裏で読んで `then` に。
    private func remote(_ name: String, then: @escaping (RemoteEntry) -> Void) {
        read(L("Couldn’t Read the Remote"), { [repository] in
            try repository.info(["op": "remotes"], as: RemoteList.self).remotes.first { $0.name == name }
        }) { [self] entry in
            guard let entry else { return inform(L("Couldn’t Read the Remote"), L("%@ isn’t a remote any more.", name)) }
            then(entry)
        }
    }

    /// そのリモートだけから取る（macOS のサイドバーの Fetch <remote> と同じく、聞かずに）。
    func fetch(remote: String) {
        perform([["op": "fetch", "remote": remote]], failure: L("Couldn’t Fetch"))
    }

    func copyURL(of name: String) {
        remote(name) { UIPasteboard.general.string = $0.fetchUrl }
    }

    /// Add Remote…（`name` が nil）と Edit…: 設定の Remotes のページと同じシート。
    func editRemote(_ name: String?) {
        guard let name else { return presentRemoteSheet(nil) }
        remote(name) { [self] in presentRemoteSheet($0) }
    }

    private func presentRemoteSheet(_ entry: RemoteEntry?) {
        guard let host, let settings else { return }
        let sheet = UIHostingController(rootView: RemoteSheetView(
            model: settings, remote: entry,
            apply: { [weak self] changes, failure in
                guard !changes.isEmpty else { return }
                self?.perform(changes.map { ["op": "changeRemote", "change": $0] }, failure: failure)
            },
            remove: { [weak self] name in self?.afterDismissal { self?.removeRemote(name) } }))
        host.present(sheet, animated: true)
    }

    /// 出ているシートが閉じきってから続ける（閉じている途中には次の確認を出せない）。
    private func afterDismissal(_ next: @escaping () -> Void) {
        if let coordinator = host?.transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { _ in next() }
        } else {
            DispatchQueue.main.async(execute: next)
        }
    }

    /// Prune もリモートと話す（消えたブランチを読む）ので、先に聞く。
    func pruneRemote(_ name: String) {
        ask(L("Prune %@?", "\(name)"),
            L("Removes the remote-tracking branches whose branches are gone from %@ (git remote prune).", name) + sentenceGap + Self.cantUndo,
            actions: [("Prune", .destructive, { [self] in
                perform([["op": "changeRemote", "change": ["kind": "prune", "name": name]]], failure: "Couldn’t Prune")
            })])
    }

    func removeRemote(_ name: String) {
        ask(L("Remove %@?", "\(name)"),
            L("This removes the remote’s settings and its remote-tracking branches (%@/…). The remote repository isn’t touched.", name) + sentenceGap + Self.cantUndo,
            actions: [(L("Remove Remote"), .destructive, { [self] in
                perform([["op": "changeRemote", "change": ["kind": "remove", "name": name]]], failure: "Couldn’t Remove the Remote")
            })])
    }

    // MARK: - タグ

    /// タグの push と削除の項目。fetch のときに読んだリモートの様子に合わせて、まだないリモートにだけ Push、同じ名前の
    /// 別のタグがあるリモートには Replace、あるリモートにだけ「… から削除」を出す。まだ読んでいないリモートには全部出し、
    /// そう断る。手元の削除は Undo できる。リモートでの置き換え・削除は戻せない。
    func tagMenu(_ name: String, remotes: [String], tagRemotes: TagRemotes?) -> [UIMenuElement] {
        var pushes: [UIMenuElement] = []
        var deletes: [UIMenuElement] = [
            UIAction(title: L("Delete %@…", "\(name)"), image: UIImage(systemName: "trash")) { [weak self] _ in self?.deleteTag(name) },
        ]
        for remote in remotes {
            let checked = tagRemotes?.checked(remote) != nil
            let state = tagRemotes?.state(of: name, on: remote)
            if !checked || state == .missing {
                pushes.append(UIAction(title: L("Push %@ to %@…", "\(name)", "\(remote)"), image: UIImage(systemName: "arrow.up")) { [weak self] _ in
                    self?.pushTag(name, to: remote)
                })
            }
            if checked, state == .different {
                pushes.append(UIAction(title: L("Replace %@ on %@…", "\(name)", "\(remote)"), image: UIImage(systemName: "arrow.up.square")) { [weak self] _ in
                    self?.replaceTag(name, on: remote)
                })
            }
            if !checked || state != .missing {
                deletes.append(UIAction(title: L("Delete %@ from %@…", "\(name)", "\(remote)"), image: UIImage(systemName: "icloud.slash"),
                                        attributes: .destructive) { [weak self] _ in
                    self?.deleteTag(name, from: remote, unchecked: !checked)
                })
            }
        }
        var menu: [UIMenuElement] = []
        if !pushes.isEmpty { menu.append(UIMenu(options: .displayInline, children: pushes)) }
        menu.append(UIMenu(options: .displayInline, children: deletes))
        return menu
    }

    func pushTag(_ name: String, to remote: String) {
        ask(L("Push %@ to %@?", "\(name)", "\(remote)"), L("Everyone who fetches from %@ gets it.", remote) + sentenceGap + Self.cantUndo, actions: [("Push", .default, { [self] in
            perform([["op": "pushTags", "remote": remote, "names": [name]]], failure: L("Couldn’t Push"))
        })])
    }

    func replaceTag(_ name: String, on remote: String) {
        ask(L("Replace %@ on %@?", "\(name)", "\(remote)"),
            L("%@ has a different tag with this name; yours replaces it for everyone who fetches.", remote) + sentenceGap + Self.cantUndo,
            actions: [(L("Replace"), .destructive, { [self] in
                perform([["op": "pushTags", "remote": remote, "names": [name], "force": true]], failure: L("Couldn’t Push"))
            })])
    }

    private func deleteTag(_ name: String) {
        ask(L("Delete tag %@?", "\(name)"), L("The remotes keep theirs.") + sentenceGap + Self.canUndo, actions: [(L("Delete"), .default, { [self] in
            perform([["op": "deleteTag", "name": name]], failure: "Couldn’t Delete the Tag")
        })])
    }

    private func deleteTag(_ name: String, from remote: String, unchecked: Bool) {
        var message = L("Everyone who fetches from %@ loses it; yours stays.", remote) + sentenceGap + Self.cantUndo
        if unchecked { message += sentenceGap + L("Whether %@ has it hasn’t been checked yet (Fetch reads it).", remote) }
        ask(L("Delete %@ from %@?", "\(name)", "\(remote)"), message, actions: [(L("Delete"), .destructive, { [self] in
            perform([["op": "pushTags", "remote": remote, "names": [name], "delete": true]], failure: L("Couldn’t Push"))
        })])
    }
}
