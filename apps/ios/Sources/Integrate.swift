import AmonhenKit
import UIKit

/// merge の取り込み方（`crates/model` の `MergeMode`。macOS の `MergeMode`）。
enum MergeMode: String, CaseIterable {
    /// git の設定（`merge.ff`）に任せる。端末の `git merge` と同じ。
    case git
    case fastForwardOnly, noFastForward, squash

    var title: String {
        switch self {
        case .git: L("Follow git’s settings")
        case .fastForwardOnly: "Fast-Forward Only"
        case .noFastForward: L("Always Create a Merge Commit")
        case .squash: L("Squash into One Commit")
        }
    }

    /// 選んだときの説明（macOS ではポップアップの項目のツールチップ）。
    var note: String {
        switch self {
        case .git: L("Uses merge.ff, as git merge in a terminal does: fast-forward when possible, otherwise a merge commit.")
        case .fastForwardOnly: L("Only moves the branch forward; stops if the branches have diverged (git merge --ff-only).")
        case .noFastForward: L("Makes a merge commit even when the branch could move forward (git merge --no-ff).")
        case .squash: L("Makes one ordinary commit with all the changes (git merge --squash, then commit). The branch isn’t marked as merged.")
        }
    }
}

/// `predictMerge` の答え: マージしたらコンフリクトするファイル（調べられなければ nil）。
nonisolated struct MergeForecast: Decodable, Sendable {
    /// 取り込むもの 1 つずつの見込み（いくつも取り込むときは、前のものまでを合わせた結果に重ねたもの）。
    struct Step: Decodable, Sendable {
        let rev: String
        let conflicts: [String]
    }

    let conflicts: [String]?
    let steps: [Step]?

    var text: String {
        guard let conflicts else { return L("Can’t check for conflicts ahead (needs git 2.38 or newer).") }
        guard !conflicts.isEmpty else { return L("No conflicts expected.") }
        let names = conflicts.prefix(3).joined(separator: ", ") + (conflicts.count > 3 ? ", …" : "")
        return "⚠︎ Conflicts expected in \(conflicts.count) \(conflicts.count == 1 ? "file" : "files"): \(names)"
    }
}

/// 今のブランチにほかの ref を取り込む Merge・Rebase（macOS のサイドバーの右クリックの「Current Branch」の項目）。
extension RepositoryActions {
    /// `rev` を今のブランチ `current` に merge する前に、取り込み方、前と後の絵、コンフリクトの見込みを見せる。
    func merge(_ rev: String, into current: String) {
        read("Couldn’t Check the Merge", { [repository] () -> (MergePreview?, MergeForecast?) in
            (try? repository.info(["op": "mergePreview", "theirs": rev, "ours": "HEAD", "ffSetting": "merge.ff"], as: MergePreview.self),
             try? repository.info(["op": "predictMerge", "ours": "HEAD", "theirs": rev], as: MergeForecast.self))
        }) { [self] preview, forecast in
            // 絵は git の設定のとおりのときの形なので、ほかの取り込み方を選んだら出さない（macOS と同じ）。
            var drawing: GraphDrawingView?
            if let preview {
                if preview.fastForward == true, let move = preview.move?.drawing {
                    drawing = MoveDrawingView(move, moving: current, kind: "local", afterTitle: L("After the merge"), lostNote: "", lostColor: nil)
                } else if let merge = preview.drawing {
                    drawing = MergeDrawingView(merge, current: current, afterTitle: L("After the merge"))
                }
            }
            let modes = MergeMode.allCases
            let sheet = SyncSheet(title: L("Merge %@ into %@?", "\(rev)", "\(current)"), ok: "Merge")
            sheet.pickers = [.init(title: L("Integrate with"), options: modes.map(\.title))]
            sheet.update = { sheet in
                let mode = modes[sheet.pickers[0].selected]
                sheet.drawing = mode == .git ? drawing : nil
                sheet.note = [mode.note, forecast?.text, "You can Undo this."].compactMap { $0 }.joined(separator: "\n")
            }
            sheet.completion = { [self] choice, sheet in
                guard choice == .ok else { return }
                var command: [String: Any] = ["op": "merge", "rev": rev]
                let mode = modes[sheet.pickers[0].selected]
                if mode != .git { command["mode"] = mode.rawValue }
                perform([command], failure: L("Couldn’t Merge"))
            }
            if let host { sheet.present(on: host) }
        }
    }

    /// 今のブランチ `current` を `rev` の上に載せ直す前に、前と後の絵、一緒に動くブランチ、コミットごとの見込みを
    /// 見せる。積み重ねたブランチがあれば、この rebase で一緒に動かすかを選べる（git の `--update-refs`）。
    func rebase(_ current: String, onto rev: String) {
        read("Couldn’t Check the Rebase", { [repository] () -> (RewritePreview?, RewritePreview?) in
            let first = try? repository.info(["op": "rewritePreview", "onto": rev], as: RewritePreview.self)
            // 選べるなら、設定と逆にしたときの見通しも先に読んでおく（選び直すたびに待たせない）。
            guard let first, first.offersStacked, let configured = first.updateRefs?.configured else { return (first, nil) }
            let other = try? repository.info(["op": "rewritePreview", "onto": rev, "updateRefs": !configured], as: RewritePreview.self)
            return (first, other)
        }) { [self] first, other in
            let configured = first?.updateRefs?.configured ?? false
            let sheet = SyncSheet(title: L("Rebase %@ onto %@?", "\(current)", "\(rev)"), ok: "Rebase")
            if other != nil {
                sheet.pickers = [.init(title: "Stacked", options: ["Move Them Too", "Leave Them"],
                                       selected: configured ? 0 : 1)]
            }
            // 動かすか（選べなければ設定のとおり）。
            let moves = { (sheet: SyncSheet) in sheet.pickers.isEmpty ? configured : sheet.pickers[0].selected == 0 }
            let drawings = [first, other].map { preview in
                preview.flatMap { $0.drawing == nil ? nil : RewriteDrawingView($0, afterTitle: L("After the rebase")) }
            }
            sheet.update = { sheet in
                let index = moves(sheet) == configured ? 0 : 1
                let preview = [first, other][index]
                sheet.drawing = drawings[index]
                sheet.note = ((preview?.lines() ?? []) + ["You can Undo this."]).joined(separator: "\n")
            }
            sheet.completion = { [self] choice, sheet in
                guard choice == .ok else { return }
                var command: [String: Any] = ["op": "rebase", "onto": rev]
                if moves(sheet) != configured { command["updateRefs"] = moves(sheet) }
                perform([command], failure: L("Couldn’t Rebase"))
            }
            if let host { sheet.present(on: host) }
        }
    }
}
