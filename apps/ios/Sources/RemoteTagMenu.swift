import AmonhenKit
import SwiftUI
import UIKit

/// サイドバーのリモートの長押しのメニューの操作（macOS のサイドバーの Remotes の右クリックと同じ項目と文言）。
extension RepositoryActions {
    private static let cantUndo = "This can’t be undone."

    // MARK: - リモート

    nonisolated private struct RemoteList: Decodable { let remotes: [RemoteEntry] }

    /// `name` のリモート（名前・URL）を裏で読んで `then` に。
    private func remote(_ name: String, then: @escaping (RemoteEntry) -> Void) {
        read("Couldn’t Read the Remote", { [repository] in
            try repository.info(["op": "remotes"], as: RemoteList.self).remotes.first { $0.name == name }
        }) { [self] entry in
            guard let entry else { return inform("Couldn’t Read the Remote", "\(name) isn’t a remote any more.") }
            then(entry)
        }
    }

    /// そのリモートだけから取る（macOS のサイドバーの Fetch <remote> と同じく、聞かずに）。
    func fetch(remote: String) {
        perform([["op": "fetch", "remote": remote]], failure: "Couldn’t Fetch")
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
        ask("Prune \(name)?",
            "Removes the remote-tracking branches whose branches are gone from \(name) (git remote prune). \(Self.cantUndo)",
            actions: [("Prune", .destructive, { [self] in
                perform([["op": "changeRemote", "change": ["kind": "prune", "name": name]]], failure: "Couldn’t Prune")
            })])
    }

    func removeRemote(_ name: String) {
        ask("Remove \(name)?",
            "This removes the remote’s settings and its remote-tracking branches (\(name)/…). The remote repository isn’t touched. \(Self.cantUndo)",
            actions: [("Remove Remote", .destructive, { [self] in
                perform([["op": "changeRemote", "change": ["kind": "remove", "name": name]]], failure: "Couldn’t Remove the Remote")
            })])
    }
}
