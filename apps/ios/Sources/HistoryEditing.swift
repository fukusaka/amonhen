import AmonhenKit
import UIKit

/// History の編集の確認の絵（macOS の `EditDrawingView` を UIKit に移したもの）。今は書き換わるコミットで、drop する
/// ものは中を抜いた点、まとめる・メッセージを変えるものには、そうと添える。後はできるコミット（′ 付き。まとめたものは
/// 1 行、メッセージを変えたものは新しい件名）。どちらも 1 本の線で、下に書き換えないコミット。
final class EditDrawingView: GraphDrawingView {
    private let drawing: RewritePreview.EditDrawing
    private let current: String?
    /// 後の件名を、シートで書いているメッセージの 1 行目にする（エンジンの見込みは書く前のメッセージで読んだもの）。
    var afterSubject: (oid: String, subject: String)? {
        didSet { setNeedsDisplay() }
    }

    init(_ drawing: RewritePreview.EditDrawing, current: String?) {
        self.drawing = drawing
        self.current = current
        super.init(afterTitle: L("After the edit"))
    }

    override func column(after: Bool, width: CGFloat, measure: Bool) -> CGFloat {
        let d = drawing
        let labels = Dictionary(grouping: d.labels, by: \.oid)
        let steps = after ? d.after : d.before
        let more = after ? d.afterMore : d.beforeMore
        let at = more > 0 ? ((after ? d.afterMoreAt : d.beforeMoreAt) ?? steps.count) : -1
        var y = Self.top
        var rows: [GraphRow] = []
        var gaps: [Gap] = []
        for (i, step) in steps.enumerated() {
            if i == at { gaps.append(Gap(lane: 0, y: y, count: more)); y += Self.rowHeight }
            var subject = step.subject
            if after, let afterSubject, afterSubject.oid == step.oid, !afterSubject.subject.isEmpty { subject = afterSubject.subject }
            var row = GraphRow(commit: DrawingCommit(oid: step.oid, subject: after ? subject + "′" : subject),
                               lane: 0, dim: !after, y: y)
            if after {
                if let n = step.combined, n > 0 { row.note = L("%ld commits in one", Int(n + 1)) }
            } else {
                switch step.action {
                case "drop":
                    row.hollow = true
                    row.note = L("dropped")
                    row.noteColor = .systemRed
                case "squash", "fixup": row.note = L("combined with the one below")
                case "reword": row.note = L("new message")
                case "edit": row.note = L("stops here")
                default: break
                }
            }
            rows.append(row)
            y += Self.rowHeight
        }
        if at == steps.count { gaps.append(Gap(lane: 0, y: y, count: more)); y += Self.rowHeight }
        // 後にコミットが残らなければ（drop だけ）、今のブランチの札は下の書き換えないコミットに。
        let top = steps.first?.oid ?? d.base?.oid
        return drawColumn(width: width, measure: measure, rows: rows, baseY: y, base: d.base, gaps: gaps,
                          highlightTop: after ? steps.count : 0) { oid in
            // 今のブランチの札は、今と後とも一番上に。ほかの札は今（書き換える前）と、下の書き換えないコミットに。
            var out: [(String, String, Bool)] = []
            if oid == top, let current = self.current { out.append((current, "local", true)) }
            if !after || oid == d.base?.oid {
                out += (labels[oid] ?? []).filter { $0.name != self.current }.map { ($0.name, $0.kind, false) }
            }
            return out
        }
    }
}

/// History の行の長押しからのコミットの編集（Edit Message・Squash into Previous・Drop・Split）。macOS では編集モードを開く
/// 近道だが、iPhone では 1 つの編集を、前と後の絵のシートで確かめてから行う（1 回の rebase、Undo 1 回で戻る）。
extension RepositoryActions {
    /// HEAD から first-parent で辿ったコミット（新しい順、merge を越えて）と、merge かどうか。読めなければ nil。
    func editableLine(_ done: @escaping ([(oid: String, merge: Bool)]?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [repository] in
            let text = try? repository.run(["op": "editableCommits", "throughMerges": true]).text
            let line = text.map { text in
                text.split(separator: "\n").map { line in
                    let parts = line.split(separator: " ")
                    return (oid: String(parts[0]), merge: parts.count > 1)
                }
            }
            DispatchQueue.main.async { done(line) }
        }
    }

    /// `line` は `editableLine` の並び（前と後の絵に使う。なければ絵なし）。
    func editMessage(_ oid: String, line: [(oid: String, merge: Bool)]?) {
        let short = String(oid.prefix(8))
        editWithSheet(
            title: L("Edit Message of %@", short), ok: L("Change"), label: L("Reword %@", short), failure: L("Couldn’t Edit the Message"),
            message: { repository in try Self.commitMessage(oid, repository) }, subjectOID: oid,
            preview: { Self.plan(line, oldest: oid, oid: oid, action: "reword", message: $0) }
        ) { message in ["kind": "reword", "oid": oid, "message": message ?? ""] }
    }

    /// `oid` を一つ古いコミット `parent` にまとめる。メッセージは最初、古い順につないだもの（git の squash の既定）。
    func squashIntoPrevious(_ oid: String, parent: String, line: [(oid: String, merge: Bool)]?) {
        let short = String(oid.prefix(8))
        editWithSheet(
            title: L("Squash %@ into %@?", short, String(parent.prefix(8))), ok: "Squash", label: L("Squash %@", short), failure: L("Couldn’t Squash"),
            message: { repository in
                try [parent, oid].map { try Self.commitMessage($0, repository) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            }, subjectOID: parent,
            preview: { Self.plan(line, oldest: parent, oid: oid, action: "squash", message: $0) }
        ) { message in ["kind": "squash", "oid": oid, "message": message ?? ""] }
    }

    func drop(_ oid: String, line: [(oid: String, merge: Bool)]?) {
        let short = String(oid.prefix(8))
        editWithSheet(title: L("Drop %@?", "\(short)"), ok: "Drop", destructive: true, label: L("Drop %@", short), failure: L("Couldn’t Drop"),
                      message: nil, subjectOID: nil,
                      preview: { _ in Self.plan(line, oldest: oid, oid: oid, action: "drop", message: nil) }
        ) { _ in ["kind": "drop", "oid": oid] }
    }

    /// 続いた `oids`（新しい順）を、いちばん古いものに 1 つにまとめる（macOS の Combine N Commits）。メッセージは最初、
    /// 古い順につないだもの（git の squash の既定）。`line` は `editableLine` の並びで、`oids` を含むこと。
    func combine(_ oids: [String], line: [(oid: String, merge: Bool)]) {
        guard let oldest = oids.last else { return }
        let count = oids.count
        editWithSheet(
            title: L("Combine %ld Commits?", Int(count)), ok: L("Combine"), label: L("Combine %ld commits", Int(count)), failure: L("Couldn’t Combine"),
            message: { repository in
                try oids.reversed().map { try Self.commitMessage($0, repository) }.filter { !$0.isEmpty }.joined(separator: "\n\n")
            }, subjectOID: oldest,
            preview: { Self.combinePlan(line, oids: oids, message: $0) }
        ) { message in Self.combinePlan(line, oids: oids, message: message) ?? [:] }
    }

    /// `oid` で止め、その変更を作業ツリーに戻す。分けてコミットしてから、窓の下の帯の Continue で続ける。
    func split(_ oid: String) {
        let short = String(oid.prefix(8))
        editWithSheet(title: L("Split %@?", "\(short)"), ok: "Split", label: L("Split %@", "\(short)"), failure: "Couldn’t Split",
                      lead: L("Its changes go back to the working tree; commit them in parts, then Continue."),
                      message: nil, subjectOID: nil,
                      // 絵は出さない（いくつに分けるかは後で決まるので、後の絵が描けない。macOS も確かめだけ）。
                      preview: { _ in nil }
        ) { _ in ["kind": "split", "oid": oid] }
    }

    /// 前と後の絵を読むための編集（エンジンは編集モードの `plan` のときだけ絵を返す）。`oldest` から HEAD までを古い順に
    /// 並べ、`oid` だけを `action` にする。
    nonisolated private static func plan(
        _ line: [(oid: String, merge: Bool)]?, oldest: String, oid: String, action: String, message: String?
    ) -> [String: Any]? {
        guard let line, let end = line.firstIndex(where: { $0.oid == oldest }) else { return nil }
        let steps: [[String: Any]] = line[...end].reversed().map { commit in
            var step: [String: Any] = ["oid": commit.oid, "action": commit.oid == oid ? action : "pick"]
            if commit.oid == oid, let message { step["message"] = message }
            return step
        }
        return ["kind": "plan", "steps": steps]
    }

    /// `oids`（新しい順）のいちばん古いものから HEAD までを古い順に並べ、ほかの `oids` を squash にする。まとめた
    /// メッセージは、まとまりの最後（いちばん新しいもの）に付ける。
    nonisolated private static func combinePlan(
        _ line: [(oid: String, merge: Bool)], oids: [String], message: String?
    ) -> [String: Any]? {
        guard let oldest = oids.last, let newest = oids.first, let end = line.firstIndex(where: { $0.oid == oldest }) else { return nil }
        let squashed = Set(oids.dropLast())
        let steps: [[String: Any]] = line[...end].reversed().map { commit in
            var step: [String: Any] = ["oid": commit.oid, "action": squashed.contains(commit.oid) ? "squash" : "pick"]
            if commit.oid == newest, let message { step["message"] = message }
            return step
        }
        return ["kind": "plan", "steps": steps]
    }

    nonisolated private static func commitMessage(_ oid: String, _ repository: Repository) throws -> String {
        (try repository.run(["op": "commitMessage", "oid": oid]).text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// メッセージ（あれば）と見込みを読んでシートを出し、押されたら書き換える。`edit` は書いたメッセージからの編集。
    private func editWithSheet(
        title: String, ok: String, destructive: Bool = false, label: String, failure: String, lead: String? = nil,
        message: ((Repository) throws -> String)?, subjectOID: String?, preview: @escaping (String?) -> [String: Any]?,
        edit: @escaping (String?) -> [String: Any]
    ) {
        read(failure, { [repository] in
            let initial = try message?(repository)
            let preview = preview(initial).flatMap {
                try? repository.info(["op": "rewritePreview", "edit": $0], as: RewritePreview.self)
            }
            return (initial, preview)
        }) { [self] initial, preview in
            let sheet = SyncSheet(title: title, ok: ok, destructive: destructive)
            sheet.message = initial
            var notes: [String] = lead.map { [$0] } ?? []
            if let moving = preview?.moving, !moving.isEmpty {
                notes.append("Also moves \(moving.map(\.name).joined(separator: ", ")).")
            }
            if preview?.currentPushed == true, let current = preview?.current {
                notes.append(L("%@ is pushed, so pushing afterwards needs Force Push.", "\(current)"))
            }
            notes.append("You can Undo this.")
            sheet.note = notes.joined(separator: " ")
            if let drawing = preview?.editDrawing {
                let view = EditDrawingView(drawing, current: preview?.current)
                sheet.drawing = view
                if let subjectOID {
                    sheet.update = { sheet in
                        let first = sheet.messageText.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
                        view.afterSubject = (subjectOID, first)
                    }
                }
            }
            sheet.completion = { [self] choice, sheet in
                guard choice == .ok else { return }
                let text = initial == nil ? nil : sheet.messageText
                perform([["op": "rewrite", "label": label, "edit": edit(text)]], failure: failure)
            }
            if let host { sheet.present(on: host) }
        }
    }
}
