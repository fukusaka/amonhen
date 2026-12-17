import AmonhenKit
import UIKit

/// 移るときに持っていく変更の数の一文（なければ nil）。
func carryNote(_ changed: Int) -> String? {
    switch changed {
    case 0: nil
    case 1: "1 file with uncommitted changes comes along."
    default: L("%ld files with uncommitted changes come along.", Int(changed))
    }
}

/// サイドバーのブランチ・リモートブランチ・タグの長押しのメニューの操作（macOS のサイドバーの右クリックの
/// Checkout・Rename…・Delete…）。
extension RepositoryActions {
    enum CheckoutTarget {
        /// 手元のブランチへ移る。
        case branch(String)
        /// リモートのブランチを追うブランチを作って移る。
        case track(String)
        /// コミットへ detached HEAD で（タグ）。
        case detach(oid: String, name: String)
    }

    /// 移る前に確かめる。持っていく変更があれば、その数を書く。
    func checkout(_ target: CheckoutTarget) {
        read("Couldn’t Read the Status", { [repository] in try repository.loadStatus() }) { [self] status in
            let (title, command, lead): (String, [String: Any], String?) = switch target {
            case let .branch(name): (L("Checkout %@?", "\(name)"), ["op": "checkout", "branch": name], nil)
            case let .track(remote):
                (L("Checkout %@?", "\(remote)"), ["op": "track", "remoteBranch": remote],
                 L("Creates %@ tracking %@.", String(remote.split(separator: "/", maxSplits: 1).last ?? ""), remote))
            case let .detach(oid, name):
                (L("Checkout %@?", "\(name)"), ["op": "detach", "oid": oid], L("HEAD is detached (on no branch)."))
            }
            let changed = status.items.filter { $0.kind != .untracked }.count
            let message = [lead, carryNote(changed)].compactMap { $0 }.joined(separator: "\n")
            ask(title, message.isEmpty ? nil : message, actions: [("Checkout", .default, { [self] in
                perform([command], failure: L("Couldn’t Checkout"))
            })])
        }
    }

    /// ブランチの名前を変える（Undo で前の名前に戻る）。
    func renameBranch(_ name: String) {
        let alert = UIAlertController(title: L("Rename %@", "\(name)"), message: L("New name of the branch."), preferredStyle: .alert)
        alert.addTextField { field in
            field.text = name
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Rename"), style: .default) { [self, weak alert] _ in
            let to = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !to.isEmpty, to != name else { return }
            perform([["op": "renameBranch", "from": name, "to": to]], failure: "Couldn’t Rename the Branch")
        })
        host?.present(alert, animated: true)
    }

    /// ブランチを消す前に確かめる。今のブランチにも上流にも取り込まれていないコミットがあれば（git は `-d` を
    /// 断る）、それと前と後の絵を見せ、Delete Anyway（`-D`）で消す。どちらも Undo で戻せる。
    func deleteBranch(_ name: String) {
        read("Couldn’t Check the Branch", { [repository] () throws -> (CommitRange, MovePreview?) in
            func only(_ base: String) throws -> CommitRange {
                try repository.info(["op": "between", "base": base, "tip": name, "limit": 30], as: CommitRange.self)
            }
            // git と同じく、今のブランチか上流のどちらかに取り込まれていれば消せる。少ないほうと比べる。
            let item = try repository.loadRefs().items.first { $0.kind == .local && $0.name == name }
            var range = try only("HEAD")
            var against = "HEAD"
            if range.count > 0, let upstream = item.flatMap({ $0.gone ? nil : $0.detail }) {
                let fromUpstream = try only(upstream)
                if fromUpstream.count < range.count { (range, against) = (fromUpstream, upstream) }
            }
            let preview = range.count > 0
                ? try? repository.info(["op": "deletePreview", "branch": name, "against": against], as: MovePreview.self) : nil
            return (range, preview)
        }) { [self] range, preview in
            let unmerged = range.count > 0
            let sheet = SyncSheet(title: L("Delete %@?", "\(name)"), ok: unmerged ? L("Delete Anyway") : L("Delete"), destructive: true)
            sheet.note = (unmerged ? "Some commits are on no other branch; they go with the branch. " : "") + "You can Undo this."
            if let drawing = preview?.drawing {
                sheet.drawing = MoveDrawingView(drawing, moving: name, kind: "local", afterTitle: L("After deleting"),
                                                lostNote: L("goes with the branch"), lostColor: .systemRed, removes: true)
            }
            if unmerged { sheet.lists = [(L("Commits only on %@", "\(name)"), range)] }
            sheet.completion = { [self] choice, _ in
                guard choice == .ok else { return }
                perform([["op": "deleteBranch", "name": name, "force": unmerged]], failure: L("Couldn’t Delete the Branch"))
            }
            if let host { sheet.present(on: host) }
        }
    }
}
