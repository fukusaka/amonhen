import AmonhenKit
import AppKit

/// `between` の答え: 片側にだけあるコミット（新しい順）。
nonisolated struct CommitRange: Decodable, Sendable {
    struct Commit: Decodable, Sendable {
        let oid: String
        let subject: String
        let author: String
        let time: Int64
    }

    let count: Int
    let commits: [Commit]

    static let empty = CommitRange(count: 0, commits: [])
}

/// `predictMerge` の答え: マージしたらコンフリクトするファイル。git が古くて調べられなければ nil。
nonisolated struct MergeForecast: Decodable, Sendable {
    /// 取り込むもの 1 つずつの見込み（いくつも取り込むときは、前のものまでを合わせた結果に重ねたもの）。
    struct Step: Decodable, Sendable {
        let rev: String
        let conflicts: [String]
    }

    let conflicts: [String]?
    let steps: [Step]?

    var hasConflicts: Bool { conflicts?.isEmpty == false }

    /// 見せる文。`estimate` なら、rebase の目安だと書き添える（rebase はコミットを 1 つずつ載せ直すので、途中で
    /// 止まることも、最後の結果では重ならないこともある）。
    func text(estimate: Bool) -> String {
        guard let conflicts else { return L("Can’t check for conflicts ahead (needs git 2.38 or newer).") }
        let names = conflicts.prefix(3).joined(separator: ", ") + (conflicts.count > 3 ? ", …" : "")
        let line = conflicts.isEmpty ? L("No conflicts expected.") : L("⚠︎ Conflicts expected in %ld files: %@", conflicts.count, names)
        // コンフリクトするファイルの名前で終わる行は、日本語でも空白で区切る。
        let gap = line.hasSuffix("。") ? sentenceGap : " "
        return estimate ? line + gap + L("Rebase applies the commits one at a time, so this is only an estimate.") : line
    }
}

/// `rewritePreview` の答え: 書き換えで一緒に動くブランチと残るブランチ、push 済みのもの、コンフリクトの見込み。
nonisolated struct RewritePreview: Decodable, Sendable {
    struct Branch: Decodable, Sendable {
        let name: String
        let upstream: String?
        /// 上流が書き換えるコミットを持っている（書き換えた後の push には Force Push が要る）。`moving` だけ。
        var pushed: Bool? = nil
        let reason: String?
        let worktree: String?
    }

    struct Conflict: Decodable, Sendable {
        let oid: String
        let files: [String]
    }

    /// 前と後を描く材料（rebase のとき）。
    struct Drawing: Decodable, Sendable {
        struct Commit: Decodable, Sendable {
            let oid: String
            let subject: String
            /// 分かれたところだけ: 作った日時（Unix 秒）。
            var time: Int64? = nil
            /// どこからも辿れない（Reflog にだけある。Undo で戻る先）。
            var hidden: Bool? = nil
        }

        struct Label: Decodable, Sendable {
            let oid: String
            let name: String
            /// `local`・`remote`。
            let kind: String
        }

        /// 載せ直すコミット（古い順）。
        let picks: [Commit]
        /// 省いた載せ直すコミットの数と、新しい順に並べたときの省いたところ（古いエンジンは送らない）。
        let picksMore: Int?
        let picksMoreAt: Int?
        /// 載せ先で進んだコミット（新しい順、先頭のいくつか）と、ほかにいくつあるか。
        let onto: [Commit]
        let ontoMore: Int
        /// 省いたところ（`onto` の何番目の前か。古いエンジンは送らないので、末尾として扱う）。
        let ontoMoreAt: Int?
        /// 分かれたところ。
        let base: Commit?
        let labels: [Label]
    }

    /// 積み重ねたブランチを動かす git の設定（`configured`）と、git がそれをできるか（`available`、2.38 から）。
    struct UpdateRefs: Decodable, Sendable {
        let configured: Bool
        let available: Bool
    }

    let moving: [Branch]
    let staying: [Branch]
    let current: String?
    let currentUpstream: String?
    /// 今のブランチの上流が書き換えるコミットを持っている（書き換えた後の push には Force Push が要る）。
    var currentPushed: Bool? = nil
    /// 調べられなければ nil。
    let conflicts: [Conflict]?
    let updateRefs: UpdateRefs?
    let drawing: Drawing?
    /// History の編集の前と後（古いエンジンは送らない）。
    var editDrawing: EditDrawing? = nil

    /// History の編集の前と後を描く材料。`before` は書き換わるコミット、`after` はできるコミット（どちらも新しい順、
    /// 長ければ真ん中を省く）。
    struct EditDrawing: Decodable, Sendable {
        struct Step: Decodable, Sendable {
            let oid: String
            let subject: String
            /// git の命令（`pick`・`reword`・`squash`・`fixup`・`drop`・`edit`）。
            let action: String
            /// `after` だけ: まとめたコミットの数。
            var combined: Int? = nil
        }

        let before: [Step]
        let beforeMore: Int
        let beforeMoreAt: Int?
        let after: [Step]
        let afterMore: Int
        let afterMoreAt: Int?
        let base: Drawing.Commit?
        let labels: [Drawing.Label]
    }

    /// 確認とステータスバーに出す行（ブランチ、push 済み、コンフリクト）。
    func lines() -> [String] {
        let names = { (list: [Branch]) in ListFormatter.localizedString(byJoining: list.map(\.name)) }
        var out: [String] = []
        if !moving.isEmpty { out.append(L("Also moves %@.", names(moving))) }
        let stay = { (reason: String) in staying.filter { $0.reason == reason } }
        if !stay("setting").isEmpty { out.append(L("%@ stays where it is (rebase.updateRefs is off).", names(stay("setting")))) }
        if !stay("git").isEmpty { out.append(L("%@ stays where it is (moving it needs git 2.38).", names(stay("git")))) }
        if !stay("checkedOut").isEmpty { out.append(L("%@ stays where it is (checked out in another worktree).", names(stay("checkedOut")))) }
        if !stay("off").isEmpty { out.append(L("%@ stays where it is (not moved this time).", names(stay("off")))) }
        let pushed = ((currentPushed == true ? [current ?? ""] : []) + moving.filter { $0.pushed == true }.map(\.name))
            .filter { !$0.isEmpty }
        if !pushed.isEmpty {
            let list = ListFormatter.localizedString(byJoining: pushed)
            out.append(pushed.count == 1 ? L("%@ is pushed, so pushing afterwards needs Force Push.", list)
                : L("%@ are pushed, so pushing afterwards needs Force Push.", list))
        }
        if let conflicts {
            if let first = conflicts.first {
                let files = first.files.prefix(3).joined(separator: ", ") + (first.files.count > 3 ? ", …" : "")
                out.append(conflicts.count == 1
                    ? L("⚠︎ Conflicts expected at %@: %@", String(first.oid.prefix(Titles.shortIDLength)), files)
                    : L("⚠︎ Conflicts expected at %ld commits, first at %@: %@", conflicts.count,
                        String(first.oid.prefix(Titles.shortIDLength)), files))
            } else {
                out.append(L("No conflicts expected."))
            }
        }
        return out
    }

    var hasConflicts: Bool { conflicts?.isEmpty == false }
}

extension Actions {
    /// 書き換える前の見通しを読む（`edit` は History の編集、`onto` は rebase の先）。読めなければ nil。
    func rewritePreview(edit: [String: Any]? = nil, onto: String? = nil, updateRefs: Bool? = nil) async -> RewritePreview? {
        var command: [String: Any] = ["op": "rewritePreview"]
        if let edit { command["edit"] = edit }
        if let onto { command["onto"] = onto }
        if let updateRefs { command["updateRefs"] = updateRefs }
        let repository = self.repository
        guard let json = try? Repository.json(command) else { return nil }
        return await Task.detached { try? repository.info(json: json, as: RewritePreview.self) }.value
    }
}

/// Push・Pull・Pop・Undo の前の確認。ボタンを押しただけで、外に出たり履歴が変わったりしないように、何が起きるか
/// （送る・取り込むコミット、分岐、作業中の変更）をシートで見せてから実行する。↩ で実行できる。
extension Actions {
    // MARK: - Push

    /// Push の前に、送るコミットを見せる（1 つのシート）。上流が先に進んでいれば、同じシートで消えるコミットを見せて
    /// Pull… か Force Push を選ばせる。`force` なら上流から消えるコミットを見せる。Force Push は、シートで見せた上流の
    /// コミットのときだけ置き換える。`branch` を渡せば今のブランチ以外も送れる。送り終えたら `then`（Create Pull
    /// Request の続きなど）。
    func pushWithConfirmation(branch: String? = nil, force: Bool = false, then: (() -> Void)? = nil) {
        Task { @MainActor in
            guard let state = await syncState(branch: branch) else { return }
            // detached HEAD・送るものがないときは、ボタンとメニューを無効にしてある（理由はツールチップ）。
            guard let branch = state.branch else { return NSSound.beep() }
            guard let upstream = state.upstream else { return publishWithConfirmation(branch: branch, then: then) }
            let (outgoing, incoming) = (state.outgoing, state.incoming)
            let diverged = !force && incoming.count > 0
            guard force || diverged || outgoing.count > 0 else { return NSSound.beep() }
            if diverged && outgoing.count == 0 { return NSSound.beep() }
            let title: String
            let message: String
            if diverged {
                title = L("%@ has %ld commits you don’t have", upstream, incoming.count)
                message = L("Pull them first, or force push to replace them. Force Push can’t be undone.")
            } else if force {
                title = L("Force push %@?", branch)
                message = incoming.count > 0
                    ? L("%@ loses %ld commits. This can’t be undone.", upstream, incoming.count)
                    : L("It fails if %@ has moved since you last fetched.", upstream) + sentenceGap + Self.cantUndo
            } else {
                title = L("Push %ld commits to %@?", outgoing.count, upstream)
                message = ""
            }
            let ok = force || diverged ? "Force Push" : "Push"
            // 送った後の形（上流の札が手元の先端へ。Force Push なら上流から消えるコミットを赤で）。
            let replacing = force || diverged
            var drawing: MoveDrawingView?
            if let preview = await movePreview(from: upstream, to: branch), preview.drawing != nil {
                let view = MoveDrawingView(
                    moving: upstream, kind: "remote", afterTitle: replacing ? L("After the force push") : L("After the push"),
                    lostNote: L("removed from %@", upstream), lostColor: .systemRed)
                view.preview = preview
                drawing = view
            }
            let choice: PushSheet.Choice
            // 送るコミットとその中身を、右の欄と同じ表示で読んでから押す（Metal がなければ一覧だけのシート）。
            if let range = state.range, let detail = makeDetailView?(), let window {
                let sheet = PushSheet(
                    title: title, message: sheetMessage(message), warnings: state.warnings, commits: outgoing,
                    lost: force || diverged ? incoming : nil, range: range, detail: detail, ok: ok,
                    destructive: force || diverged, other: diverged ? "Pull…" : nil, drawing: drawing)
                choice = await sheet.present(in: window)
            } else {
                let alert = makeAlert(title, message)
                let lists = Self.commitLists([
                    (L("Commits to send"), outgoing, false),
                    (L("Commits %@ will lose", upstream), force || diverged ? incoming : .empty, true),
                ])
                if let drawing {
                    let stack = NSStackView(views: [drawing, lists])
                    stack.orientation = .vertical
                    stack.alignment = .leading
                    stack.spacing = 10
                    stack.frame.size = stack.fittingSize
                    alert.accessoryView = stack
                } else {
                    alert.accessoryView = lists
                }
                let okButton = alert.addButton(withTitle: ok)
                let cancel = alert.addButton(withTitle: L("Cancel"))
                // Force Push は戻せない（赤く、↩ では押せない。PushSheet と同じ）。
                if force || diverged {
                    okButton.markDestructive()
                    cancel.keyEquivalent = "\r"
                }
                if diverged { alert.addButton(withTitle: "Pull…") }
                choice = switch await present(alert) {
                case .alertFirstButtonReturn: .ok
                case .alertThirdButtonReturn: .other
                default: .cancel
                }
            }
            switch choice {
            case .ok: push(branch: branch, force: force || diverged, expect: state.upstreamTarget, then: then)
            case .other: pullWithConfirmation(mode: .git)
            case .cancel: break
            }
        }
    }

    // MARK: - Pull

    /// Pull の前に、取り込むコミットと取り込み方を見せる（1 つのシート）。取り込み方はシートの中で選ぶ（既定は
    /// `mode`）。上流がなければ、同じシートで取り込み元のリモートのブランチを選び、それを上流にして取り込む。
    func pullWithConfirmation(mode: PullMode) {
        Task { @MainActor in
            guard let state = await syncState() else { return }
            // detached HEAD では、ボタンとメニューを無効にしてある。
            guard let branch = state.status.branch else { return NSSound.beep() }
            let repository = self.repository
            // 上流がなければ、取り込み元を選ぶ（同じ名前のリモートのブランチを先に）。
            var sources: [String] = []
            if state.upstream == nil {
                let refs = await Task.detached { try? repository.loadRefs() }.value
                let remotes = refs?.items.filter { $0.kind == .remote && !$0.name.hasSuffix("/HEAD") }.map(\.name) ?? []
                sources = remotes.filter { $0.split(separator: "/", maxSplits: 1).last.map(String.init) == branch }
                    + remotes.filter { $0.split(separator: "/", maxSplits: 1).last.map(String.init) != branch }
                guard !sources.isEmpty else {
                    return await inform(L("No remote branch to pull from"), L("Fetch, or add a remote in Repository Settings."))
                }
            }
            let upstream = state.upstream
            let (outgoing, incoming) = (state.outgoing, state.incoming)
            let changed = state.status.items.filter { $0.kind != .untracked }.count
            // git の設定（pull.rebase・pull.ff）が決める取り込み方。「git の設定に従う」の中身として見せる。
            struct Defaults: Decodable { let pull: String; let pullRefuses: String? }
            let defaults = await Task.detached { try? repository.info(["op": "syncDefaults"], as: Defaults.self) }.value
            let byGit = defaults.flatMap { PullMode(rawValue: $0.pull) } ?? .merge
            // 取り込み方を何も決めていなければ、git（2.33.1 から）は分かれたブランチの pull を断る（2.34.1 からは
            // 両方に新しいコミットがあるときだけ。それまでは手元だけが進んでいても）。設定は書かず、この pull だけの
            // 取り込み方を選んでもらう。
            let unset = defaults?.pullRefuses != nil
            let refused = upstream != nil && outgoing.count > 0
                && (incoming.count > 0 || defaults?.pullRefuses == "notFastForward")
                && unset
            // 選んだ取り込み方が実際に行うこと（.git なら git の設定が決める方）。
            let method = { (m: PullMode) -> PullMode in m == .git ? byGit : m }
            let title = upstream.map {
                incoming.count > 0 ? L("Pull %ld commits from %@?", incoming.count, $0) : L("Pull from %@?", $0)
            } ?? L("Pull into %@?", branch)
            let alert = makeAlert(title, "")
            alert.addButton(withTitle: "Pull")
            alert.addButton(withTitle: L("Cancel"))
            let pullButton = alert.buttons[0]

            let source = NSPopUpButton(frame: .zero, pullsDown: false)
            source.addItems(withTitles: sources)
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            for m in PullMode.allCases {
                popup.addItem(withTitle: m == .git ? L("%@ (%@)", m.title, unset ? L("not set") : byGit.title) : m.title)
                popup.lastItem?.representedObject = m.rawValue
                popup.lastItem?.toolTip = switch m {
                case .merge: L("Brings the upstream commits in. When both sides have new commits, a merge commit joins them.")
                case .rebase: L("Puts your local commits on top of the upstream commits, keeping the History in one line.")
                case .fastForwardOnly: L("Only moves the branch forward. Stops without changing anything if you have local commits too.")
                case .git: L("Uses this repository’s pull.rebase and pull.ff, as git pull in a terminal does.")
                }
            }
            popup.selectItem(at: PullMode.allCases.firstIndex(of: mode) ?? 0)
            let chosen = { PullMode(rawValue: popup.selectedItem?.representedObject as? String ?? "") ?? mode }
            let note = NSTextField(wrappingLabelWithString: "")
            note.preferredMaxLayoutWidth = 440
            note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            note.textColor = .secondaryLabelColor
            // 今の状態で、選んだ取り込み方が何をするか（1 行）と、作業中の変更、Undo。押せないときは、その理由も。
            let describe = { (m: PullMode) -> (String, String?) in
                var lines: [String] = []
                var blocked: String?
                if upstream == nil {
                    lines.append(L("Sets %@ as the upstream, then pulls.", source.titleOfSelectedItem ?? ""))
                } else if m == .git && refused {
                    blocked = L("git won’t pull: the branches have diverged, and neither pull.rebase nor pull.ff says how to reconcile them. Choose Merge or Rebase for this pull (your settings stay as they are).")
                } else if incoming.count == 0 {
                    lines.append(L("Nothing new as of the last Fetch (Pull fetches first)."))
                } else if outgoing.count == 0 {
                    lines.append(L("Moves %@ forward (fast-forward).", branch))
                } else {
                    switch method(m) {
                    case .merge: lines.append(L("You have %ld local commits, so this makes a merge commit.", outgoing.count))
                    case .rebase: lines.append(L("Your %ld local commits are replayed on top (their IDs change).", outgoing.count))
                    case .fastForwardOnly:
                        blocked = L("Fast-Forward Only can’t pull these: you have %ld local commits. Choose Merge or Rebase.", outgoing.count)
                    case .git: break
                    }
                }
                if changed > 0 { lines.append(L("%ld files have uncommitted changes. Pull stops if the incoming changes touch them.", changed)) }
                // 押せないときは、戻すものもない。
                if blocked == nil { lines.append(L("You can Undo this (⌥⌘Z).")) }
                return (lines.joined(separator: "\n"), blocked)
            }
            // 両方に新しいコミットがあるときだけ、取り込むとコンフリクトするかを裏で調べる（fast-forward なら重ならない）。
            // Fast-Forward Only はマージしないので出さない。rebase は最後の結果での目安。
            let forecastLabel = upstream != nil && incoming.count > 0 && outgoing.count > 0 ? Self.forecastLabel() : nil
            final class Answer { var forecast: MergeForecast?; var done = false }
            let answer = Answer()
            let showForecast = {
                guard let forecastLabel else { return }
                let m = method(chosen())
                if m == .fastForwardOnly || (chosen() == .git && refused) {
                    forecastLabel.stringValue = ""
                } else if answer.done {
                    Self.show(answer.forecast, estimate: m == .rebase, in: forecastLabel)
                } else {
                    forecastLabel.stringValue = L("Checking for conflicts…")
                }
            }
            showForecast()
            // 取り込み方ごとの前と後の絵（読んでからシートを出す）。選び直すと絵も替わる。高さはいちばん高い絵に
            // 合わせておく（シートの大きさを変えない）。
            var drawings: [PullMode: NSView] = [:]
            var nowDrawing: NSView?
            if let upstream, incoming.count > 0 {
                if outgoing.count == 0 {
                    // 手元に新しいコミットがなければ、どの取り込み方でも先へ進めるだけ。
                    if let preview = await movePreview(from: "HEAD", to: upstream, branch: branch), preview.drawing != nil {
                        let view = MoveDrawingView(moving: branch, kind: "local", afterTitle: L("After the pull"),
                                                   lostNote: "", lostColor: nil)
                        view.preview = preview
                        for m in PullMode.allCases { drawings[m] = view }
                    }
                } else {
                    let merge = await mergePreview(theirs: upstream, ffSetting: "pull.ff")
                    drawings[.merge] = mergeDrawing(merge, theirs: upstream, afterTitle: L("After the pull"))
                    // 押せない取り込み方（Fast-Forward Only、断られる git の設定）では、左に今だけを描く。
                    nowDrawing = mergeDrawing(merge, theirs: upstream, afterTitle: L("After the pull"), nowOnly: true)
                    if let preview = await rewritePreview(onto: upstream), preview.drawing != nil {
                        let view = RewriteDrawingView()
                        view.preview = preview
                        drawings[.rebase] = view
                    }
                }
            }
            let now = nowDrawing
            let drawingBox = NSView()
            let shownDrawings = Array(Set(drawings.values.map(ObjectIdentifier.init))).compactMap { id in
                drawings.values.first { ObjectIdentifier($0) == id }
            } + (now.map { [$0] } ?? [])
            for view in shownDrawings {
                view.translatesAutoresizingMaskIntoConstraints = false
                drawingBox.addSubview(view)
                NSLayoutConstraint.activate([
                    view.topAnchor.constraint(equalTo: drawingBox.topAnchor),
                    view.leadingAnchor.constraint(equalTo: drawingBox.leadingAnchor),
                ])
            }
            // 押せない理由は、絵の場所に「Pull できません」と出す（絵がなければ説明に）。
            let hasDrawings = !shownDrawings.isEmpty
            let noteText = { (m: PullMode) -> String in
                let (text, blocked) = describe(m)
                guard let blocked, !hasDrawings else { return text }
                return (["⚠︎ " + blocked] + (text.isEmpty ? [] : [text])).joined(separator: "\n")
            }
            // 説明の高さは、いちばん長い取り込み方に合わせて決めておく（選び直してもシートの大きさを変えない）。
            let height = PullMode.allCases.map { m -> CGFloat in
                note.stringValue = noteText(m)
                return note.fittingSize.height
            }.max() ?? 0
            note.heightAnchor.constraint(equalToConstant: height).isActive = true
            let blockedTitle = NSTextField(labelWithString: L("Can’t pull"))
            blockedTitle.font = .boldSystemFont(ofSize: 15)
            let blockedIcon = NSImageView(image: AppIcons.image(symbol: "exclamationmark.triangle.fill")
                ?? NSImage())
            blockedIcon.symbolConfiguration = .init(pointSize: 15, weight: .regular)
            blockedIcon.contentTintColor = .systemYellow
            let blockedReason = NSTextField(wrappingLabelWithString: "")
            // 今の絵があれば、その右（後の絵の場所）に。
            blockedReason.preferredMaxLayoutWidth = now == nil ? 440 : GraphDrawingView.columnWidth - 8
            blockedReason.textColor = .secondaryLabelColor
            let blockedHeading = NSStackView(views: [blockedIcon, blockedTitle])
            blockedHeading.spacing = 6
            let blockedView = NSStackView(views: [blockedHeading, blockedReason])
            blockedView.orientation = .vertical
            blockedView.alignment = .leading
            blockedView.spacing = 6
            let update = {
                let blocked = describe(chosen()).1
                note.stringValue = noteText(chosen())
                blockedReason.stringValue = blocked ?? ""
                pullButton.isEnabled = blocked == nil
            }
            update()
            var boxSize = shownDrawings.reduce(NSSize.zero) {
                NSSize(width: max($0.width, $1.fittingSize.width), height: max($0.height, $1.fittingSize.height))
            }
            if !shownDrawings.isEmpty {
                // 押せないときは、後の絵の代わりに「Pull できません」と理由を。
                blockedView.translatesAutoresizingMaskIntoConstraints = false
                drawingBox.addSubview(blockedView)
                NSLayoutConstraint.activate([
                    blockedView.leadingAnchor.constraint(equalTo: drawingBox.leadingAnchor,
                                                         constant: now == nil ? 4 : GraphDrawingView.columnWidth + 28),
                    // 今の絵があれば右の見出し（Pull の後）の下から、なければ真ん中の高さに。
                    now == nil ? blockedView.centerYAnchor.constraint(equalTo: drawingBox.centerYAnchor)
                        : blockedView.topAnchor.constraint(equalTo: drawingBox.topAnchor, constant: 26),
                ])
                boxSize.height = max(boxSize.height, blockedView.fittingSize.height)
            }
            drawingBox.translatesAutoresizingMaskIntoConstraints = false
            drawingBox.widthAnchor.constraint(equalToConstant: boxSize.width).isActive = true
            drawingBox.heightAnchor.constraint(equalToConstant: boxSize.height).isActive = true
            let showDrawing = {
                let m = chosen() == .git ? byGit : chosen()
                let blocked = describe(chosen()).1 != nil
                let shown = blocked ? now : drawings[m]
                for view in shownDrawings { view.isHidden = view !== shown }
                blockedView.isHidden = !blocked
            }
            showDrawing()
            let target = ClosureTarget {
                update()
                showForecast()
                showDrawing()
            }
            for p in [popup, source] {
                p.target = target
                p.action = #selector(ClosureTarget.fire)
            }
            if forecastLabel != nil, let upstream {
                Task { @MainActor in
                    answer.forecast = await predictMerge(theirs: upstream)
                    answer.done = true
                    showForecast()
                }
            }
            let grid = NSGridView(views: (sources.isEmpty ? [] : [[NSTextField(labelWithString: L("From")), source]])
                + [[NSTextField(labelWithString: L("Integrate with")), popup]])
            grid.rowSpacing = 6
            grid.column(at: 0).xPlacement = .trailing
            let stack = NSStackView(views: [grid] + (shownDrawings.isEmpty ? [] : [drawingBox]) + [note]
                + (forecastLabel.map { [$0] } ?? []))
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 8
            if incoming.count > 0 || outgoing.count > 0 {
                stack.addArrangedSubview(Self.commitLists([
                    (L("Commits to pull"), incoming, false), (L("Commits only here"), outgoing, false),
                ]))
            }
            stack.layoutSubtreeIfNeeded()
            stack.frame.size = stack.fittingSize
            alert.accessoryView = stack
            let response = await present(alert)
            withExtendedLifetime(target) {}
            guard response == .alertFirstButtonReturn else { return }
            let pull: [String: Any] = ["op": "pull", "mode": chosen().rawValue]
            guard let picked = source.titleOfSelectedItem, upstream == nil, let slash = picked.firstIndex(of: "/") else {
                return perform(pull)
            }
            perform(sequence: [
                ["op": "configSet", "key": "branch.\(branch).remote", "value": String(picked[..<slash])],
                ["op": "configSet", "key": "branch.\(branch).merge",
                 "value": "refs/heads/" + String(picked[picked.index(after: slash)...])],
                pull,
            ])
        }
    }

    // MARK: - 相手の決まった取り込み（右クリック・ドラッグ）

    /// 相手の決まった Merge・Rebase・Cherry-pick・Revert の前に確かめる。`ours` に `theirs` を取り込んだらコンフリクト
    /// するかを裏で調べて見せる（`estimate` なら rebase のように 1 つずつ載せるので目安）。`commands` を順に実行する。
    func integrateWithConfirmation(_ title: String, ok: String, ours: String = "HEAD", theirs: [String], estimate: Bool = false,
                                   commands: [[String: Any]]) {
        Task { @MainActor in
            let alert = makeAlert(title, Self.canUndo)
            alert.addButton(withTitle: ok)
            alert.addButton(withTitle: L("Cancel"))
            // 今のブランチの rebase なら、前と後の絵、積み重ねたブランチ、コミットごとの見込みと、この操作だけ
            // 積み重ねたブランチを動かすかを出す。
            var panel: RewritePreviewPanel?
            let merging = commands.contains { ["merge", "mergeInto"].contains($0["op"] as? String) }
            var modePopup: NSPopUpButton?
            var modeTarget: ClosureTarget?
            if estimate, ours == "HEAD", let rev = theirs.first {
                let p = RewritePreviewPanel(actions: self)
                p.onUpdate = { [weak alert] in alert?.layout() }
                p.frame.size = p.fittingSize
                alert.accessoryView = p
                p.load(onto: rev)
                panel = p
            } else {
                let label = Self.forecastLabel()
                // 1 つを merge するなら、前と後の絵（読んでからシートを出す）。
                var drawing: NSView?
                if !estimate, theirs.count == 1, let rev = theirs.first {
                    drawing = mergeDrawing(await mergePreview(theirs: rev, ours: ours), theirs: rev, into: ours)
                }
                // merge なら取り込み方を選べる。絵は git の設定のとおりのときの形なので、ほかを選んだら隠す。
                if merging {
                    let (row, popup) = Self.mergeModeRow(single: theirs.count == 1)
                    modePopup = popup
                    let stack = NSStackView(views: [row] + (drawing.map { [$0] } ?? []) + [label])
                    stack.orientation = .vertical
                    stack.alignment = .leading
                    stack.spacing = 10
                    stack.frame.size = stack.fittingSize
                    alert.accessoryView = stack
                    // 隠したら詰め、シートの大きさを合わせる。
                    modeTarget = ClosureTarget { [weak drawing, weak stack, weak alert] in
                        drawing?.isHidden = Self.mergeMode(popup) != .git
                        stack?.layoutSubtreeIfNeeded()
                        if let stack { stack.frame.size = stack.fittingSize }
                        alert?.layout()
                    }
                    popup.target = modeTarget
                    popup.action = #selector(ClosureTarget.fire)
                } else if let drawing {
                    let stack = NSStackView(views: [drawing, label])
                    stack.orientation = .vertical
                    stack.alignment = .leading
                    stack.spacing = 10
                    stack.frame.size = stack.fittingSize
                    alert.accessoryView = stack
                } else {
                    label.frame.size = label.fittingSize
                    alert.accessoryView = label
                }
                Task { @MainActor in
                    Self.show(await predictMerge(ours: ours, theirs: theirs), estimate: estimate || theirs.count > 1, in: label)
                }
            }
            guard await present(alert) == .alertFirstButtonReturn else { return }
            withExtendedLifetime(modeTarget) {}
            var commands = modePopup.map { Self.withMergeMode(commands, Self.mergeMode($0)) } ?? commands
            if let updateRefs = panel?.updateRefs, let i = commands.lastIndex(where: { $0["op"] as? String == "rebase" }) {
                commands[i]["updateRefs"] = updateRefs
            }
            perform(sequence: commands)
        }
    }

    func mergeWithConfirmation(_ rev: String, into current: String) {
        integrateWithConfirmation(L("Merge %@ into %@?", rev, current), ok: "Merge", theirs: [rev],
                                  commands: [["op": "merge", "rev": rev]])
    }

    func rebaseWithConfirmation(_ current: String, onto rev: String) {
        integrateWithConfirmation(L("Rebase %@ onto %@?", current, rev), ok: "Rebase", theirs: [rev], estimate: true,
                                  commands: [["op": "rebase", "onto": rev]])
    }

    /// サイドバーにドラッグしたブランチを、上流でないリモートのブランチに送る前に確かめる。上流なら Push のシート。
    /// `force` なら、そのリモートのブランチが最後の Fetch の時点のコミットのときだけ置き換える。送り終えたら `then`
    /// （fork へ送ってからの Create Pull Request の続き）。
    func pushWithConfirmation(branch: String, remote: String, remoteBranch: String, force: Bool, setUpstream: Bool,
                              then: (() -> Void)? = nil) {
        let repository = self.repository
        Task { @MainActor in
            let refs = await Task.detached { try? repository.loadRefs() }.value
            let target = "\(remote)/\(remoteBranch)"
            let local = refs?.items.first { $0.kind == .local && $0.name == branch }
            if local?.detail == target, local?.gone == false {
                return pushWithConfirmation(branch: branch, force: force, then: then)
            }
            let there = refs?.items.first { $0.kind == .remote && $0.name == target }?.target
                .map { $0.map { String(format: "%02x", $0) }.joined() }
            let title = force ? L("Force push %@ to %@?", branch, target) : L("Push %@ to %@?", branch, target)
            let message = force ? L("%@ loses the commits %@ doesn’t have.", target, branch) + sentenceGap + Self.cantUndo
                : there == nil ? L("Creates %@.", target) : ""
            guard await confirm(title, message: message, ok: force ? "Force Push" : "Push", destructive: force) else { return }
            var command: [String: Any] = ["op": "push", "remote": remote, "branch": branch, "remoteBranch": remoteBranch,
                                          "force": force, "setUpstream": setUpstream]
            if force, let there { command["expect"] = there }
            perform(command) { _ in then?() }
        }
    }

    // MARK: - Fetch・Checkout・Cherry-pick・Revert

    /// Fetch の前に、どこから取るかを見せる（↩ で実行）。自動の Fetch は聞かない。
    func fetchWithConfirmation() {
        let repository = self.repository
        Task { @MainActor in
            nonisolated struct Remotes: Decodable { struct Remote: Decodable { let name: String }; let remotes: [Remote] }
            nonisolated struct Entries: Decodable { struct Entry: Decodable { let key: String; let value: String }; let entries: [Entry] }
            let (remotes, entries) = await Task.detached {
                ((try? repository.info(["op": "remotes"], as: Remotes.self))?.remotes.map(\.name) ?? [],
                 (try? repository.info(["op": "configList"], as: Entries.self))?.entries ?? [])
            }.value
            guard !remotes.isEmpty else { return NSSound.beep() }
            let value = { (key: String) in entries.last { $0.key.lowercased() == key.lowercased() }?.value.lowercased() }
            // 片づけるかは git と同じく、リモートの remote.<name>.prune、なければ fetch.prune。
            // 効いている設定の名前（片づけないなら nil）。
            let pruneKey = { (remote: String) -> String? in
                let key = value("remote.\(remote).prune") != nil ? "remote.\(remote).prune" : "fetch.prune"
                return value(key) == "true" ? key : nil
            }
            let pruneLine = { (chosen: [String]) -> String in
                let names = chosen.filter { pruneKey($0) != nil }
                guard !names.isEmpty else { return "" }
                var keys: [String] = []
                for key in names.compactMap(pruneKey) where !keys.contains(key) { keys.append(key) }
                let settings = ListFormatter.localizedString(byJoining: keys)
                return names.count == chosen.count ? L("Remote branches deleted there are removed here too (%@).", settings)
                    : L("Remote branches deleted on %1$@ are removed here too (%2$@).",
                        ListFormatter.localizedString(byJoining: names), settings)
            }
            let alert = makeAlert(remotes.count == 1 ? L("Fetch from %@?", remotes[0]) : L("Fetch?"), pruneLine(remotes))
            alert.addButton(withTitle: "Fetch")
            alert.addButton(withTitle: L("Cancel"))
            // リモートがいくつもあれば、どこから取るかを選ぶ（最初はすべて。git fetch --all と同じ）。
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            var target: ClosureTarget?
            if remotes.count > 1 {
                popup.addItem(withTitle: L("All Remotes (%@)", ListFormatter.localizedString(byJoining: remotes)))
                popup.menu?.addItem(.separator())
                popup.addItems(withTitles: remotes)
                let chosen = { popup.indexOfSelectedItem == 0 ? remotes : [popup.titleOfSelectedItem ?? ""] }
                let message = { [weak self] (text: String) in self?.sheetMessage(text) ?? text }
                target = ClosureTarget { [weak alert] in
                    // 文の行数が変わったら sheet の高さも合わせ直す。worktree の行は残す。
                    alert?.informativeText = message(pruneLine(chosen()))
                    alert?.layout()
                }
                popup.target = target
                popup.action = #selector(ClosureTarget.fire)
                let row = NSStackView(views: [NSTextField(labelWithString: L("From")), popup])
                row.spacing = 6
                row.frame.size = row.fittingSize
                alert.accessoryView = row
            }
            let response = await present(alert)
            withExtendedLifetime(target) {}
            guard response == .alertFirstButtonReturn else { return }
            fetch(remote: remotes.count > 1 && popup.indexOfSelectedItem > 0 ? popup.titleOfSelectedItem : nil)
        }
    }

    /// 切り替える先。
    enum CheckoutTarget {
        case branch(String)
        /// リモートのブランチを追跡するローカルブランチを作って切り替える。
        case track(String)
        /// コミットを detached HEAD で。`name` はシートに出す名前（タグなど。なければ短い ID）。
        case detach(String, name: String? = nil)
    }

    /// Checkout の前に、何が起きるか（作業中の変更はそのまま持って行く、追跡ブランチを作る、detached になる）を見せる。
    func checkoutWithConfirmation(_ target: CheckoutTarget) {
        let repository = self.repository
        Task { @MainActor in
            let changed = await Task.detached {
                (try? repository.loadStatus())?.items.filter { $0.kind != .untracked }.count ?? 0
            }.value
            let (title, command, line): (String, [String: Any], String) = switch target {
            case let .branch(name): (L("Checkout %@?", name), ["op": "checkout", "branch": name], "")
            case let .track(remote):
                (L("Checkout %@?", remote), ["op": "track", "remoteBranch": remote],
                 L("Creates %@ tracking %@.", String(remote.split(separator: "/", maxSplits: 1).last ?? ""), remote))
            case let .detach(oid, name):
                (L("Checkout %@?", name ?? String(oid.prefix(8))), ["op": "detach", "oid": oid], L("HEAD is detached (on no branch)."))
            }
            let lines = [line, changed > 0 ? L("%ld files with uncommitted changes come along.", changed) : ""]
                .filter { !$0.isEmpty }
            let alert = makeAlert(title, lines.joined(separator: " "))
            alert.addButton(withTitle: "Checkout")
            alert.addButton(withTitle: L("Cancel"))
            if await present(alert) == .alertFirstButtonReturn { perform(command) }
        }
    }

    /// Cherry-pick・Revert の前に確かめる。`commits` は（16 進, merge か）を、実行する順に。
    func pickWithConfirmation(revert: Bool, _ commits: [(hex: String, isMerge: Bool)]) {
        Task { @MainActor in
            let what = commits.count == 1 ? String(commits[0].hex.prefix(8)) : L("%ld commits", commits.count)
            let onto = currentBranch ?? "HEAD"
            let title = revert ? L("Revert %@ on %@?", what, onto) : L("Cherry-pick %@ onto %@?", what, onto)
            let message = (revert ? L("Adds commits that undo them.") : L("Adds copies of them.")) + sentenceGap + Self.canUndo
            // 前と後の絵（今の先端の上に、作るコミット）。読んでからシートを出す。
            let drawing = pickDrawing(await pickPreview(oids: commits.map(\.hex), revert: revert), kind: revert ? .revert : .cherryPick)
            let alert = makeAlert(title, message)
            alert.addButton(withTitle: revert ? "Revert" : "Cherry-pick")
            alert.addButton(withTitle: L("Cancel"))
            if let drawing {
                drawing.frame.size = drawing.fittingSize
                alert.accessoryView = drawing
            }
            guard await present(alert) == .alertFirstButtonReturn else { return }
            // 1 つの命令で（git cherry-pick A B C と同じく、コンフリクトで止まったら残りは git が覚えていて、Continue・
            // Skip で続く。1 つずつ実行すると、止まったところで残りが黙って落ちる）。
            perform(["op": revert ? "revert" : "cherryPick", "oids": commits.map(\.hex),
                     "isMerge": commits.contains(where: \.isMerge)])
        }
    }

    // MARK: - Stash・Undo

    /// stash を戻して消す前に、どの stash かを見せる。
    /// stash を作業ツリーに戻す前に、どの stash かを見せる。`pop` なら一覧から消す（コンフリクトしたら残す）。
    func popWithConfirmation(name: String, message: String?, pop: Bool = true) {
        Task { @MainActor in
            let what = pop ? L("Applies it to the working tree and removes it from the list.")
                : L("Applies it to the working tree. It stays in the list.")
            let alert = makeAlert(pop ? L("Pop %@?", name) : L("Apply the stash %@?", name),
                                  (message.map { "“\($0)”\n" } ?? "") + what + sentenceGap + Self.canUndo)
            alert.addButton(withTitle: pop ? "Pop" : "Apply")
            alert.addButton(withTitle: L("Cancel"))
            if await present(alert) == .alertFirstButtonReturn {
                perform(["op": "stashApply", "name": name, "pop": pop])
            }
        }
    }

    /// チェックアウトしていないブランチを上流まで進める前に確かめる（前と後の絵つき）。
    func fastForwardWithConfirmation(_ name: String, to upstream: String) {
        fastForwardWithConfirmation(name, to: upstream, pull: false)
    }

    /// `pull` なら、Pull として（ほかのブランチの Pull で、進めるだけで済むとき）。
    private func fastForwardWithConfirmation(_ name: String, to upstream: String, pull: Bool) {
        Task { @MainActor in
            let alert = makeAlert(pull ? L("Pull %@ from %@?", name, upstream) : L("Fast-forward %@ to %@?", name, upstream),
                                  (pull ? L("Moves %@ forward (fast-forward).", name) + sentenceGap : "") + Self.canUndo, named: false)
            alert.addButton(withTitle: pull ? "Pull" : "Fast-Forward")
            alert.addButton(withTitle: L("Cancel"))
            if let preview = await movePreview(from: name, to: upstream, branch: name), preview.drawing != nil {
                let drawing = MoveDrawingView(moving: name, kind: "local", afterTitle: pull ? L("After the pull") : L("After the fast-forward"),
                                              lostNote: "", lostColor: nil)
                drawing.preview = preview
                drawing.frame.size = drawing.fittingSize
                alert.accessoryView = drawing
            }
            if await present(alert) == .alertFirstButtonReturn { perform(["op": "fastForward", "branch": name]) }
        }
    }

    /// ローカルブランチ `name` に上流を Pull する。今のブランチなら Pull のシート（取り込み方を選ぶ）。ほかのブランチは、
    /// 先に Fetch して、進めるだけで済めば checkout せずに進める（作業ツリーがないので merge・rebase はできない）。両方に
    /// 新しいコミットがあれば、checkout してから Pull のシートで取り込み方を選ぶ（ドラッグの Merge と同じく先に
    /// checkout する。そう断ってから）。
    func pullBranchWithConfirmation(_ name: String) {
        guard name != currentBranch else { return pullWithConfirmation(mode: .git) }
        Task { @MainActor in
            guard let before = await syncState(branch: name), let upstream = before.upstream,
                  let slash = upstream.firstIndex(of: "/") else { return NSSound.beep() }
            perform(["op": "fetch", "remote": String(upstream[..<slash])]) { [weak self] result in
                guard result.outcome == nil || result.outcome == .done else { return }
                Task { @MainActor in
                    guard let self, let state = await self.syncState(branch: name) else { return }
                    if state.incoming.count == 0 {
                        return await self.inform(L("%@ is up to date with %@", name, upstream), "")
                    }
                    if state.outgoing.count == 0 {
                        return self.fastForwardWithConfirmation(name, to: upstream, pull: true)
                    }
                    let alert = self.makeAlert(
                        L("Checkout %@ to Pull?", name),
                        L("%@ and %@ both have new commits. Merging or rebasing them needs %@ checked out; Pull then asks how.",
                          name, upstream, name),
                        named: false)
                    alert.addButton(withTitle: "Checkout")
                    alert.addButton(withTitle: L("Cancel"))
                    guard await self.present(alert) == .alertFirstButtonReturn else { return }
                    self.perform(["op": "checkout", "branch": name]) { [weak self] result in
                        guard result.outcome == nil || result.outcome == .done else { return }
                        self?.pullWithConfirmation(mode: .git)
                    }
                }
            }
        }
    }

    /// Undo の前に、何を戻すかを見せる（ツールバーのボタンでは名前がツールチップにしか出ないため）。
    func undoWithConfirmation() {
        let repository = self.repository
        Task { @MainActor in
            let peek = (try? await Task.detached { try repository.undoPeek() }.value) ?? nil
            // 戻すものがなければ、ボタンとメニューを無効にしてある。
            guard let peek else { return NSSound.beep() }
            // 何を戻すかは記録による（ファイルだけを戻す記録は、HEAD とブランチに触らない）。
            let what = switch peek.kind {
            case "files": L("Puts the files back as they were. HEAD and the index stay.")
            case "stash": L("Brings back the dropped stash.")
            case "rename": L("Gives the branch its earlier name back.")
            default: L("Returns HEAD and the branches to where they were.")
            }
            let alert = makeAlert(L("Undo “%@”?", peek.label), what)
            alert.addButton(withTitle: "Undo")
            alert.addButton(withTitle: L("Cancel"))
            // ブランチが戻るなら、前と後の絵（今のブランチを先に。作られた・消されたブランチは描かない）。
            let move = peek.moves.first { $0.name == peek.head && $0.from != nil && $0.to != nil }
                ?? peek.moves.first { $0.from != nil && $0.to != nil }
            if let move, let from = move.from, let to = move.to,
               let preview = await movePreview(from: from, to: to), preview.drawing != nil {
                let drawing = MoveDrawingView(moving: move.name, kind: "local", afterTitle: L("After the undo"),
                                              lostNote: L("taken off"), lostColor: nil)
                drawing.preview = preview
                drawing.frame.size = drawing.fittingSize
                alert.accessoryView = drawing
            }
            if await present(alert) == .alertFirstButtonReturn { undo() }
        }
    }

    // MARK: - 部品

    /// `theirs` を `ours` にマージしたらコンフリクトするか（裏で `predictMerge`。作業ツリーと index には触らない）。
    /// 調べられなければ nil。
    func predictMerge(ours: String = "HEAD", theirs: String) async -> MergeForecast? {
        await predictMerge(ours: ours, theirs: [theirs])
    }

    /// `theirs` を順に `ours` へ 1 つのコミットでマージしたら（octopus）、それぞれがコンフリクトするか。
    func predictMerge(ours: String = "HEAD", theirs: [String]) async -> MergeForecast? {
        let repository = self.repository
        let theirs: Any = theirs.count == 1 ? theirs[0] : theirs
        guard let json = try? Repository.json(["op": "predictMerge", "ours": ours, "theirs": theirs]) else { return nil }
        return await Task.detached {
            try? repository.info(json: json, as: MergeForecast.self)
        }.value
    }

    /// シートに出す、コンフリクトの見込みの行。最初は「調べています」で、答えが来たら `show` で書き換える。高さは
    /// 3 行分に決めておく（答えが来てもシートの大きさを変えないため）。
    @MainActor
    /// Merge の確認に出す取り込み方のポップアップ（「取り込み方:」の行）。Fast-Forward Only は取り込むものが 1 つの
    /// ときだけ（octopus は fast-forward できない）。最初は git の設定のとおり。
    static func mergeModeRow(single: Bool) -> (row: NSView, popup: NSPopUpButton) {
        let popup = NSPopUpButton()
        for mode in MergeMode.allCases where single || mode != .fastForwardOnly {
            popup.addItem(withTitle: mode.title)
            popup.lastItem?.representedObject = mode.rawValue
            popup.lastItem?.toolTip = mode.toolTip
        }
        let row = NSStackView(views: [NSTextField(labelWithString: L("Integrate with")), popup])
        row.spacing = 6
        return (row, popup)
    }

    /// ポップアップで選んだ取り込み方。
    static func mergeMode(_ popup: NSPopUpButton) -> MergeMode {
        (popup.selectedItem?.representedObject as? String).flatMap(MergeMode.init(rawValue:)) ?? .git
    }

    /// merge・mergeInto の命令に取り込み方を添える（git の設定のとおりなら何も足さない）。
    static func withMergeMode(_ commands: [[String: Any]], _ mode: MergeMode) -> [[String: Any]] {
        guard mode != .git else { return commands }
        return commands.map { command in
            guard ["merge", "mergeInto"].contains(command["op"] as? String) else { return command }
            var command = command
            command["mode"] = mode.rawValue
            return command
        }
    }

    static func forecastLabel(width: CGFloat = 440) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "\n\n")
        label.preferredMaxLayoutWidth = width
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor
        label.maximumNumberOfLines = 3
        label.cell?.truncatesLastVisibleLine = true
        label.heightAnchor.constraint(equalToConstant: label.fittingSize.height).isActive = true
        label.stringValue = L("Checking for conflicts…")
        return label
    }

    /// 見込みの行に、書き換えの見通し（動く・残るブランチ、push 済み、コンフリクト）を書く。
    @MainActor
    static func show(_ preview: RewritePreview, in label: NSTextField) {
        label.stringValue = preview.lines().joined(separator: "\n")
        label.toolTip = label.stringValue
        label.textColor = preview.hasConflicts ? .systemOrange : .secondaryLabelColor
    }

    /// 見込みの行に答えを書く（調べられなかったら空にする）。
    @MainActor
    static func show(_ forecast: MergeForecast?, estimate: Bool, in label: NSTextField) {
        label.stringValue = forecast?.text(estimate: estimate) ?? ""
        label.textColor = forecast?.hasConflicts == true ? .systemOrange : .secondaryLabelColor
    }

    // MARK: - Publish

    /// 上流のないブランチを初めて送る（Publish）。送り先のリモートとそこでの名前を選ばせ、送ったらそれを上流にする。
    /// リモートの初期値は、git の push と同じく branch.<name>.pushRemote・remote.pushDefault の順で、なければ
    /// リモートが 1 つならそれ、いくつもあれば origin。
    func publishWithConfirmation(branch: String, then: (() -> Void)? = nil) {
        let repository = self.repository
        Task { @MainActor in
            nonisolated struct Remotes: Decodable { struct Remote: Decodable { let name: String }; let remotes: [Remote] }
            nonisolated struct Entries: Decodable { struct Entry: Decodable { let key: String; let value: String }; let entries: [Entry] }
            let (remotes, entries, refs) = await Task.detached {
                ((try? repository.info(["op": "remotes"], as: Remotes.self))?.remotes.map(\.name) ?? [],
                 (try? repository.info(["op": "configList"], as: Entries.self))?.entries ?? [],
                 try? repository.loadRefs())
            }.value
            guard !remotes.isEmpty else {
                return await inform(L("Can’t Publish"), L("This repository has no remotes. Add one in Repository > Add Remote…."))
            }
            let value = { (key: String) in entries.last { $0.key.lowercased() == key.lowercased() }?.value }
            let preferred = [value("branch.\(branch).pushRemote"), value("remote.pushDefault"),
                             remotes.count == 1 ? remotes[0] : "origin"].compactMap { $0 }.first { remotes.contains($0) }
            let popup = NSPopUpButton(frame: .zero, pullsDown: false)
            popup.addItems(withTitles: remotes)
            popup.selectItem(withTitle: preferred ?? remotes[0])
            let field = NSTextField(string: branch)
            field.widthAnchor.constraint(equalToConstant: 240).isActive = true
            let grid = NSGridView(views: [[NSTextField(labelWithString: L("Remote")), popup],
                                          [NSTextField(labelWithString: L("Name there")), field]])
            grid.rowSpacing = 8
            grid.column(at: 0).xPlacement = .trailing
            grid.frame.size = grid.fittingSize
            let alert = makeAlert(L("Publish %@?", branch),
                                  L("This creates the branch on the remote and makes it the upstream (where Pull and Push go from now on)."))
            alert.accessoryView = grid
            let publish = alert.addButton(withTitle: "Publish")
            alert.addButton(withTitle: L("Cancel"))
            alert.window.initialFirstResponder = popup
            // 名前が空なら押せない（黙って閉じない）。
            let typing = NotificationCenter.default.addObserver(
                forName: NSControl.textDidChangeNotification, object: field, queue: .main
            ) { _ in
                MainActor.assumeIsolated {
                    publish.isEnabled = !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
                }
            }
            defer { NotificationCenter.default.removeObserver(typing) }
            guard await present(alert) == .alertFirstButtonReturn, let remote = popup.titleOfSelectedItem else { return }
            let remoteBranch = field.stringValue.trimmingCharacters(in: .whitespaces)
            guard !remoteBranch.isEmpty else { return }
            let target = "\(remote)/\(remoteBranch)"
            // その名前のブランチがもうリモートにある（最後の Fetch の時点）。作るのではなく、それを上流にして送る。
            if refs?.items.contains(where: { $0.kind == .remote && $0.name == target }) == true {
                let (outgoing, incoming) = await Task.detached {
                    func range(_ base: String, _ tip: String) -> Int {
                        (try? repository.info(["op": "between", "base": base, "tip": tip, "limit": 1], as: CommitRange.self))?.count ?? 0
                    }
                    return (range(target, branch), range(branch, target))
                }.value
                if incoming > 0 {
                    let alert = makeAlert(L("%@ already exists", target),
                                          L("It has %ld commits that %@ doesn’t (as of the last Fetch), so pushing would be refused. Make it the upstream and Pull first.", incoming, branch))
                    alert.addButton(withTitle: L("Set Upstream"))
                    alert.addButton(withTitle: L("Cancel"))
                    if await present(alert) == .alertFirstButtonReturn {
                        perform(sequence: [
                            ["op": "configSet", "key": "branch.\(branch).remote", "value": remote],
                            ["op": "configSet", "key": "branch.\(branch).merge", "value": "refs/heads/\(remoteBranch)"],
                        ])
                    }
                    return
                }
                let alert = makeAlert(L("%@ already exists", target),
                                      outgoing > 0 ? L("This pushes %ld commits to it and makes it the upstream.", outgoing)
                                                   : L("It is the same as %@. This makes it the upstream.", branch))
                alert.addButton(withTitle: outgoing > 0 ? "Push" : L("Set Upstream"))
                alert.addButton(withTitle: L("Cancel"))
                guard await present(alert) == .alertFirstButtonReturn else { return }
            }
            perform(["op": "push", "remote": remote, "branch": branch, "remoteBranch": remoteBranch,
                     "force": false, "setUpstream": true]) { _ in then?() }
        }
    }

    private struct SyncState {
        let status: WorkingStatus
        /// 送るブランチとその上流（ref から。上流が消えていれば nil。ref になければ status のもの）。
        var branch: String?
        var upstream: String?
        /// 上流になくて手元にある（push で送る）。
        let outgoing: CommitRange
        /// 上流にあって手元にない（pull で取り込む）。
        let incoming: CommitRange
        /// 送る範囲の両端（上流のコミットと HEAD）。送るものがなければ nil。
        var range: (base: Data, tip: Data)? = nil
        /// 上流のコミット（16 進、最後の Fetch の時点）。Force Push はリモートがこれのときだけ置き換える。
        var upstreamTarget: String? = nil
        /// Push の前に目を向けてほしいこと（既定のブランチへ直接、整理し忘れのコミット、秘密らしきファイルの追加など）。
        var warnings: [String] = []
    }

    /// シートの説明文（worktree が 2 つ以上なら、どの worktree かを先頭に）。
    func sheetMessage(_ message: String) -> String {
        worktreeName.map { L("In the worktree “%@”.", $0) + (message.isEmpty ? "" : "\n" + message) } ?? message
    }

    /// Push の前の注意。送るコミットの件名と、送る範囲で足すファイルから。
    nonisolated private static func pushWarnings(upstream: String, outgoing: CommitRange, changes: CommitChanges) -> [String] {
        var out: [String] = []
        let remoteBranch = upstream.split(separator: "/", maxSplits: 1).last.map(String.init) ?? upstream
        if ["main", "master", "trunk", "develop"].contains(remoteBranch) {
            out.append(L("This pushes straight to %@.", upstream))
        }
        let unfinished = outgoing.commits.filter { c in
            let s = c.subject.lowercased()
            return s.hasPrefix("fixup!") || s.hasPrefix("squash!") || s.hasPrefix("amend!") || s.hasPrefix("wip") || s.contains(" wip ") || s.hasSuffix(" wip")
        }
        if !unfinished.isEmpty {
            out.append(L("%ld commits look unfinished (fixup!, squash! or WIP).", unfinished.count))
        }
        let added = changes.items.filter { $0.kind == .added }
        let secretLike = added.map(\.path).filter { path in
            let name = (path as NSString).lastPathComponent.lowercased()
            return name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".pem") || name.hasSuffix(".key")
                || name.hasSuffix(".p12") || name.hasSuffix(".pfx") || name.hasPrefix("id_rsa") || name.hasPrefix("id_ed25519")
                || name.contains("credential") || name.contains("secret")
        }
        if !secretLike.isEmpty {
            out.append(L("Adds files that may hold secrets: %@", secretLike.prefix(3).joined(separator: ", ")))
        }
        // バイナリの追加（画像や成果物をうっかり入れたとき）。数えるのに blob を読むので、先頭の 100 ファイルまで。
        var binaries = 0
        for (i, item) in changes.items.prefix(100).enumerated() where item.kind == .added {
            if let diff = try? changes.diff(at: i), diff.isBinary { binaries += 1 }
        }
        if binaries > 0 { out.append(L("Adds %ld binary files.", binaries)) }
        return out
    }

    @MainActor
    /// `branch` が nil なら今のブランチ（HEAD）。ほかのブランチは ref の一覧から上流と先端を取る。
    private func syncState(branch: String? = nil) async -> SyncState? {
        let repository = self.repository
        let result = await Task.detached { () -> Result<SyncState, Error> in
            Result {
                let status = try repository.loadStatus()
                let refs = try repository.loadRefs()
                let local = branch.flatMap { name in refs.items.first { $0.kind == .local && $0.name == name } }
                let name = local?.name ?? status.branch
                // 上流が消えた（gone）ブランチは、今のブランチでも上流なしとして扱う（Publish・Pull で取り込み元を選ぶ）。
                // status は git と同じく、消えた上流もそのまま返す。
                let entry = local ?? name.flatMap { name in refs.items.first { $0.kind == .local && $0.name == name } }
                let upstream = entry.map { $0.gone ? nil : $0.detail } ?? status.upstream
                let tipRef = local?.name ?? "HEAD"
                guard let upstream else {
                    return SyncState(status: status, branch: name, upstream: nil, outgoing: .empty, incoming: .empty)
                }
                func range(_ base: String, _ tip: String) throws -> CommitRange {
                    try repository.info(["op": "between", "base": base, "tip": tip, "limit": 500], as: CommitRange.self)
                }
                var state = SyncState(
                    status: status, branch: name, upstream: upstream, outgoing: try range(upstream, tipRef),
                    incoming: try range(tipRef, upstream))
                state.upstreamTarget = refs.items.first { $0.kind == .remote && $0.name == upstream }?.target
                    .map { $0.map { String(format: "%02x", $0) }.joined() }
                // 送るものがあれば、その範囲の両端（シートの「送る変更すべて」の差分）と、注意を求める。
                // 上流が先に進んでいれば、起点は分かれたところ（いちばん古い送るコミットの親）。上流の先から比べると、
                // 上流にしかない変更まで「送る変更」に見えてしまう。
                let forked = state.incoming.count > 0 && state.outgoing.count == state.outgoing.commits.count
                let forkPoint = forked ? state.outgoing.commits.last.flatMap { oldest in
                    (try? repository.run(["op": "resolveCommit", "rev": "\(oldest.oid)^"]))?.text.flatMap { Data(hex: $0) }
                } : nil
                if state.outgoing.count > 0, let tip = local?.target ?? refs.head,
                   let base = forkPoint ?? refs.items.first(where: { $0.kind == .remote && $0.name == upstream })?.target {
                    state.range = (base, tip)
                    let changes = try repository.changes(from: base, to: tip)
                    state.warnings = Self.pushWarnings(upstream: upstream, outgoing: state.outgoing, changes: changes)
                }
                return state
            }
        }.value
        switch result {
        case let .success(state): return state
        case let .failure(error):
            await inform(L("Can’t read the status"), "\(error)")
            return nil
        }
    }

    // MARK: - Delete branch

    /// ブランチを消す前に確かめる。今のブランチにも上流にも取り込まれていないコミットがあれば（git は `-d` を断る）、
    /// それを並べて見せ、Delete Anyway（`-D`）で消す。どちらも Undo で戻せる。
    func deleteBranchWithConfirmation(_ item: RefItem) {
        deleteBranchesWithConfirmation([item.name])
    }

    /// いくつかのブランチをまとめて消す前に確かめる。どこにも取り込まれていないコミットのあるものは、それを並べて
    /// Delete Anyway で消す（1 本だけ断られて途中で止まることがない）。
    func deleteBranchesWithConfirmation(_ names: [String]) {
        let repository = self.repository
        // プルリクエストでマージされたもの（中身は既定のブランチにある）は、コミットを並べずに -D で消す。
        let byPullRequest = names.compactMap { name in mergedByPullRequest[name].map { (name, $0) } }
        let others = names.filter { mergedByPullRequest[$0] == nil }
        Task { @MainActor in
            // それぞれのブランチにしかないコミット。git と同じく、今のブランチか上流のどちらかに取り込まれていれば消せる。
            let result = await Task.detached { () -> Result<[(String, CommitRange, String)], Error> in
                Result {
                    let refs = try repository.loadRefs()
                    return try others.map { name in
                        func only(_ base: String) throws -> CommitRange {
                            try repository.info(["op": "between", "base": base, "tip": name, "limit": 30], as: CommitRange.self)
                        }
                        let item = refs.items.first { $0.kind == .local && $0.name == name }
                        let upstream = item.flatMap { $0.gone ? nil : $0.detail }
                        let fromHead = try only("HEAD")
                        guard fromHead.count > 0, let upstream else { return (name, fromHead, "HEAD") }
                        let fromUpstream = try only(upstream)
                        return fromUpstream.count < fromHead.count ? (name, fromUpstream, upstream) : (name, fromHead, "HEAD")
                    }
                }
            }.value
            let unique: [(String, CommitRange)]
            // 1 本を消して、ほかにないコミットがあれば、それが外れる前と後の絵（どこに取り込まれているかと比べて）。
            var drawing: NSView?
            switch result {
            case let .failure(error): return await inform(L("Couldn’t check the branches"), "\(error)")
            case let .success(ranges):
                unique = ranges.map { ($0.0, $0.1) }
                if names.count == 1, let (name, range, against) = ranges.first, range.count > 0,
                   let preview = await deletePreview(branch: name, against: against), preview.drawing != nil {
                    let view = MoveDrawingView(moving: name, kind: "local", afterTitle: L("After deleting"),
                                               lostNote: L("goes with the branch"), lostColor: .systemRed, removes: true)
                    view.preview = preview
                    drawing = view
                }
            }
            let unmerged = unique.filter { $0.1.count > 0 }
            let title = names.count == 1 ? L("Delete %@?", names[0]) : L("Delete %ld branches?", names.count)
            let list = names.count == 1 ? "" : names.joined(separator: ", ") + "\n"
            let merged = byPullRequest.map { names.count == 1 ? L("Pull request #%ld merged its changes.", $0.1) : "\($0.0) (#\($0.1))" }
            let prNote = merged.isEmpty ? "" : (names.count == 1 ? merged[0] : L("Merged by pull request: %@", merged.joined(separator: ", "))) + sentenceGap
            let message = list + prNote + (unmerged.isEmpty ? "" : L("Some commits are on no other branch; they go with the branch.") + sentenceGap) + Self.canUndo
            let alert = makeAlert(title, message)
            if !unmerged.isEmpty {
                let lists = Self.commitLists(unmerged.map { (L("Commits only on %@", $0.0), $0.1, true) })
                if let drawing {
                    let stack = NSStackView(views: [drawing, lists])
                    stack.orientation = .vertical
                    stack.alignment = .leading
                    stack.spacing = 10
                    stack.frame.size = stack.fittingSize
                    alert.accessoryView = stack
                } else {
                    alert.accessoryView = lists
                }
            }
            alert.addButton(withTitle: unmerged.isEmpty ? L("Delete") : L("Delete Anyway"))
            alert.addButton(withTitle: L("Cancel"))
            guard await present(alert) == .alertFirstButtonReturn else { return }
            perform(sequence: unique.map { ["op": "deleteBranch", "name": $0.0, "force": $0.1.count > 0] }
                + byPullRequest.map { ["op": "deleteBranch", "name": $0.0, "force": true] })
        }
    }

    /// `named` が false なら worktree を書かない（作業ツリーによらない ref の操作。チェックアウトしていないブランチの
    /// fast-forward など）。
    @MainActor
    func makeAlert(_ title: String, _ message: String, named: Bool = true) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = title
        // worktree が 2 つ以上あれば、どの worktree に対する操作かを書く（docs/ux.md の「Worktrees」）。
        alert.informativeText = named ? sheetMessage(message) : message
        return alert
    }

    @MainActor
    func present(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        if let window { return await alert.beginSheetModal(for: window) }
        return alert.runModal()
    }

    @MainActor
    func inform(_ title: String, _ message: String) async {
        let alert = makeAlert(title, message)
        alert.addButton(withTitle: "OK")
        _ = await present(alert)
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    /// コミットの一覧（見出しと、短い ID・件名・作者・いつ）。空の一覧は出さない。`warn` は消えるもの（赤）。
    @MainActor
    static func commitLists(_ lists: [(String, CommitRange, Bool)]) -> NSView {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        for (title, range, warn) in lists where range.count > 0 {
            let header = NSTextField(labelWithString: "\(title) (\(range.count))")
            header.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
            header.textColor = warn ? .systemRed : .labelColor
            stack.addArrangedSubview(header)
            let text = NSMutableAttributedString()
            let mono = NSFont.monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            let body = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
            for (i, c) in range.commits.enumerated() {
                if i > 0 { text.append(NSAttributedString(string: "\n")) }
                text.append(NSAttributedString(string: String(c.oid.prefix(8)) + "  ",
                                               attributes: [.font: mono, .foregroundColor: NSColor.secondaryLabelColor]))
                text.append(NSAttributedString(string: c.subject, attributes: [
                    .font: body, .foregroundColor: warn ? NSColor.systemRed : NSColor.labelColor,
                ]))
                let when = relativeFormatter.localizedString(for: Date(timeIntervalSince1970: TimeInterval(c.time)), relativeTo: Date())
                text.append(NSAttributedString(string: "  \(c.author) · \(when)",
                                               attributes: [.font: body, .foregroundColor: NSColor.tertiaryLabelColor]))
            }
            if range.count > range.commits.count {
                text.append(NSAttributedString(string: "\n" + L("and %ld more", range.count - range.commits.count),
                                               attributes: [.font: body, .foregroundColor: NSColor.secondaryLabelColor]))
            }
            let lines = min(range.commits.count + (range.count > range.commits.count ? 1 : 0), 8)
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 440, height: CGFloat(lines) * 17 + 8))
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let view = NSTextView(frame: scroll.bounds)
            view.isEditable = false
            view.drawsBackground = false
            view.textContainerInset = NSSize(width: 2, height: 4)
            view.textContainer?.lineFragmentPadding = 2
            view.textContainer?.widthTracksTextView = false
            view.textContainer?.containerSize = NSSize(width: 2000, height: CGFloat.greatestFiniteMagnitude)
            view.isHorizontallyResizable = true
            view.autoresizingMask = [.width]
            view.textStorage?.setAttributedString(text)
            scroll.documentView = view
            scroll.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                scroll.widthAnchor.constraint(equalToConstant: 440),
                scroll.heightAnchor.constraint(equalToConstant: scroll.frame.height),
            ])
            stack.addArrangedSubview(scroll)
        }
        stack.layoutSubtreeIfNeeded()
        stack.frame.size = stack.fittingSize
        return stack
    }
}
