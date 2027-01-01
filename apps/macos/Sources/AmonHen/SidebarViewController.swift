import AmonhenKit
import AppKit

/// サイドバー: Workspace（Working Copy・History・Conflicts・Stashes・Reflog・Pull Requests・Settings）/ Tags / Branches /
/// Remotes / Subtrees / Submodules。Workspace の行は、メインの画面を切り替える（Stashes は stash の画面、Reflog は HEAD の reflog
/// の画面を開く）。
final class SidebarViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSMenuDelegate,
    NSPopoverDelegate
{
    /// 項目を選んだとき（指すコミットがあれば History でその行を選ぶ）。
    var onSelect: ((RefItem) -> Void)?
    /// ブランチ・タグを複数選んだとき（それぞれから辿れる履歴をまとめて出す）。
    var onSelectMany: (([RefItem]) -> Void)?
    var actions: Actions?
    /// チェックアウト中のブランチ。
    private var headBranch: String?
    /// サブモジュールを新しいウィンドウで開く（作業ツリーからのパス）。
    var onOpenSubmodule: ((String) -> Void)?
    /// Working Copy・History・Stashes・Reflog を選んだとき。
    var onSelectPage: ((Page) -> Void)?
    /// プルリクエストの右クリック: チェックアウト（gh pr checkout）。
    var onCheckoutPullRequest: ((PullRequest) -> Void)?
    /// ローカルブランチからプルリクエストを作る（右クリックと、印の吹き出しから）。
    var onCreatePullRequest: ((String) -> Void)?
    /// ブランチの右クリックの「… の上流を設定…」。
    var onSetUpstream: ((String) -> Void)?
    /// 「新規 > worktree…」: 始まり（ref か HEAD）と、それがそのまま checkout するローカルブランチか。
    var onNewWorktree: ((String, Bool) -> Void)?
    /// Pull Requests の行の右クリック。
    enum PullRequestsAction { case reload, openList }
    var onPullRequestsAction: ((PullRequestsAction) -> Void)?
    /// GitHub のリポジトリで gh が使える（プルリクエストを作れる）。
    var canCreatePullRequest = false
    /// origin が fork で、プルリクエストを元のリポジトリへ出す（既定のブランチからも出せる）。
    var createsPullRequestsFromDefaultBranch = false

    /// `branch` からプルリクエストを作れるか。既定のブランチからは作らない（fork から元のリポジトリへ出すときを除く）。
    func canCreatePullRequest(from branch: String) -> Bool {
        canCreatePullRequest && (createsPullRequestsFromDefaultBranch || branch != defaultBranchName)
    }

    /// 既定のブランチの、手元のブランチとしての名前（コアの `base` は `origin/main` のようにリモートのものもある）。
    var defaultBranchName: String? {
        branchGroups?.base.map { Self.localName(ofBase: $0, locals: Set(branchFacts.keys)) }
    }

    /// `base` が手元のブランチならそのまま、リモートのもの（`origin/main`）ならリモートの名前を外したもの。
    nonisolated static func localName(ofBase base: String, locals: Set<String>) -> String {
        locals.contains(base) ? base : String(base.split(separator: "/", maxSplits: 1).last ?? "")
    }
    /// プルリクエストの行の右端の CI の印を押した（詳細の吹き出しを、その印の下に）。
    var onClickPullRequestCI: ((PullRequest, NSView) -> Void)?

    enum Page {
        case workingCopy, history, stashes, rangeDiff, reflog, settings
    }

    /// ローカルブランチの右クリックの「Compare with Previous Version」（最後に書き換える前の版と比べる）。
    var onCompareWithPrevious: ((String) -> Void)?

    private final class Node {
        var title: String
        var item: RefItem?
        var page: Page?
        /// Remotes の下のリモートそのもの（ブランチを落とすと push する）。
        var remote: String?
        var children: [Node]
        var isHead: Bool
        /// 右に薄く出す数（Working Copy の変更の数）。
        var badge: String?
        /// Pull Requests の下のプルリクエスト。
        var pullRequest: PullRequest?
        /// Working Copy の下の worktree。
        var worktree: WorktreeInfo?
        /// 変更のない worktree をまとめる行。
        var isCleanWorktrees = false
        /// Branches の下の分け方のフォルダ（`inactive`・`archived`）。開いているかを覚えるのに使う。
        var branchGroup: String?
        /// ほかのブランチの上に積んだブランチなら、その土台のブランチ（行は土台の下に入れ子で、↳ の印）。
        var stackedOn: String?
        /// お気に入り（Branches の一番上に、決めた順で出す）。
        var isPinned = false
        /// Subtrees の下の subtree。
        var subtree: SubtreeInfo?
        /// Workspace の Pull Requests の行（開くとプルリクエストが並ぶ）。
        var isPullRequests = false

        init(title: String, item: RefItem? = nil, page: Page? = nil, children: [Node] = [], isHead: Bool = false) {
            self.title = title
            self.item = item
            self.page = page
            self.children = children
            self.isHead = isHead
        }

        /// 作り直した木で同じ行かどうかの鍵（同じ親の下で比べる）。
        var key: String {
            [item.map { "\($0.kind):\($0.name)" } ?? "t:" + title, page.map { "\($0)" } ?? "", remote ?? "",
             pullRequest.map { "#\($0.number)" } ?? "", worktree?.path ?? "", branchGroup ?? "", subtree?.dir ?? "",
             isCleanWorktrees ? "c" : "", isPullRequests ? "p" : "", isPinned ? "*" : ""].joined(separator: "\u{1F}")
        }

        /// 作り直した行の中身（子のほか）を写す。
        func take(_ other: Node) {
            title = other.title
            item = other.item
            page = other.page
            remote = other.remote
            isHead = other.isHead
            badge = other.badge
            pullRequest = other.pullRequest
            worktree = other.worktree
            isCleanWorktrees = other.isCleanWorktrees
            branchGroup = other.branchGroup
            stackedOn = other.stackedOn
            isPinned = other.isPinned
            subtree = other.subtree
            isPullRequests = other.isPullRequests
        }
    }

    private let workingCopyNode = Node(title: "Working Copy", page: .workingCopy)
    private let historyNode = Node(title: "History", page: .history)
    /// コンフリクトがあるときだけ出す。選ぶと Working Copy で最初のコンフリクトのファイルを開く。
    private let conflictsNode = Node(title: L("Conflicts"), page: .workingCopy)
    /// stash があるときだけ、数を添えて出す。選ぶと Stashes の画面を開く。
    private let stashesNode = Node(title: "Stashes", page: .stashes)
    /// Range Diff を開いている間だけ出す。
    private let rangeDiffNode = Node(title: "Range Diff", page: .rangeDiff)
    /// Range Diff を開いている（Workspace に行を出す）。
    private var showsRangeDiff = false
    /// いつも Workspace の最後に出す。選ぶと Reflog の画面を開く。
    private let reflogNode = Node(title: "Reflog", page: .reflog)
    /// いつも Workspace の一番最後に出す。選ぶとリポジトリの設定の画面を開く。
    private let settingsNode = Node(title: "Settings", page: .settings)
    /// 開いているプルリクエストがあるときだけ、Settings の上に出す（絞り込み中は出さない）。
    private let pullRequestsNode: Node = {
        let node = Node(title: "Pull Requests")
        node.isPullRequests = true
        return node
    }()
    /// Pull Requests の行を開いている（作り直した後に開き直す）。
    private var pullRequestsOpen = false
    private lazy var workspace = Node(title: "Workspace", children: [workingCopyNode, historyNode, reflogNode, settingsNode])
    /// Conflicts を選んだ（最初のコンフリクトのファイルを開く）。
    var onSelectConflicts: (() -> Void)?

    /// Workspace の中身: Working Copy・History と、あるときだけ Conflicts・Stashes・Range Diff、Reflog、あるときだけ
    /// Pull Requests、最後に Settings。
    private func workspaceChildren() -> [Node] {
        var nodes = [workingCopyNode, historyNode]
        if conflictsNode.badge != nil { nodes.append(conflictsNode) }
        if stashesNode.badge != nil { nodes.append(stashesNode) }
        if showsRangeDiff { nodes.append(rangeDiffNode) }
        nodes.append(reflogNode)
        if filterWords.isEmpty, !pullRequestsNode.children.isEmpty { nodes.append(pullRequestsNode) }
        nodes.append(settingsNode)
        return nodes
    }

    /// Workspace の子を読み直した後に、開いていた行を開き直す（子を読み直すと畳まれる。畳んであったものは畳んだまま）。
    private func reloadWorkspace() {
        let workingCopyOpen = isWorkingCopyOpen
        let cleanOpen = outline.isItemExpanded(cleanWorktreesNode)
        let pullRequestsWereOpen = outline.isItemExpanded(pullRequestsNode)
        workspace.children = workspaceChildren()
        let wasRebuilding = rebuilding
        rebuilding = true
        outline.reloadItem(workspace, reloadChildren: true)
        rebuilding = wasRebuilding
        if workingCopyOpen { outline.expandItem(workingCopyNode) }
        if cleanOpen { outline.expandItem(cleanWorktreesNode) }
        if pullRequestsWereOpen { outline.expandItem(pullRequestsNode) }
    }

    /// Range Diff の行を出す・消す。
    func setRangeDiffShown(_ shown: Bool) {
        guard shown != showsRangeDiff else { return }
        showsRangeDiff = shown
        reloadWorkspace()
    }

    /// コンフリクトのファイルの数（0 なら Conflicts を出さない）。
    func setConflictCount(_ count: Int) {
        let shown = workspace.children.contains { $0 === conflictsNode }
        conflictsNode.badge = count > 0 ? "\(count)" : nil
        if (count > 0) != shown {
            reloadWorkspace()
        } else if shown {
            outline.reloadItem(conflictsNode)
        }
    }

    private let outline = SidebarOutlineView()
    /// リモートブランチのあるリモートの名前（タグの様子をまだ読んでいないときの、タグの送り先）。
    private var branchRemotes: [String] = []
    /// タグがどのリモートにあるか（fetch のときにコアが読んで覚えたもの）。
    private var tagRemotes: TagRemotes?
    /// タグの push・削除の送り先（すべてのリモート）。
    private var remoteNames: [String] { tagRemotes?.remotes.map(\.name) ?? branchRemotes }

    /// タグの署名を確かめるのに使う（RepositoryWindow が渡す）。
    var repository: Repository?
    /// タグの署名の検証の結果（名前 → 状態と、吹き出しに出す中身。署名のないタグ・軽量タグは状態が nil）と、それを
    /// 確かめたときの refs の番号。refs が変わったら（タグを付け直したかもしれない）、見えている行から確かめ直す
    /// （コアが ID で覚えているので速い）。
    private var tagSignatures: [String: (status: SignatureStatus?, tag: TagSignature, epoch: Int)] = [:]
    /// 確かめられなかったタグと、そのときの ref の代（ref が変わるまで確かめ直さない）。
    private var tagSignaturesFailed: [String: Int] = [:]
    /// 作り直した後に選び直している間（選んだ知らせで History を絞り直さない）。
    private var reselecting = false
    /// 署名を検証した場所（吹き出しに出す。RepositoryWindow が渡す）。
    var signaturePlace = SignaturePlace(local: true, detail: L("the repository is on this Mac"))
    private var tagSignatureEpoch = 0
    /// 検証する側を変えたら進める（前の結果は捨て、変える前に始めた検証の結果は使わない）。
    private var tagSignatureGeneration = 0
    private var tagsToVerify: Set<String> = []
    private var verifyingTags: Set<String> = []
    private var verifyTagsWork: DispatchWorkItem?

    /// 検証する側が変わったので、タグの署名の結果を捨てて確かめ直す。
    func forgetSignatures() {
        tagSignatureGeneration += 1
        verifyTagsWork?.cancel()
        tagSignatures.removeAll()
        tagsToVerify.removeAll()
        verifyingTags.removeAll()
        reloadTagRows { _ in true }
    }

    /// タグの行の右端の署名の印（SF Symbols の名前, ツールチップ, 色）。署名がなければ nil。結果がない（古い）
    /// ときは、確かめる予定に入れる（見えている行だけが呼ぶので、見えているタグだけを確かめる）。
    private func tagSignatureMark(_ name: String) -> (String, String, NSColor)? {
        let known = tagSignatures[name]
        if known?.epoch != tagSignatureEpoch, tagSignaturesFailed[name] != tagSignatureEpoch { verifyTagsSoon(name) }
        guard let status = known?.status else { return nil }
        return (status.symbol, "\(status.label) — \(status.explanation(tag: true))", status.color)
    }

    /// スクロールが落ち着いてから、見えているタグの署名を 8 件ずつ裏で確かめ、終わった分から印を出す
    /// （タグごとに git と gpg を起動するので 1 件 25 ms ほど。History の署名の印と同じ）。
    private func verifyTagsSoon(_ name: String) {
        guard !verifyingTags.contains(name) else { return }
        tagsToVerify.insert(name)
        verifyTagsWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let repository else { return }
            // まだ見えている行のタグだけ（スクロールで外れたものは、また見えたときに確かめる）。
            let rows = outline.rows(in: outline.visibleRect)
            let visible = Set((rows.location..<rows.location + rows.length)
                .compactMap { (self.outline.item(atRow: $0) as? Node)?.item }
                .filter { $0.kind == .tag }.map(\.name))
            let pending = tagsToVerify.intersection(visible).sorted()
            tagsToVerify.removeAll()
            guard !pending.isEmpty else { return }
            verifyingTags.formUnion(pending)
            let generation = tagSignatureGeneration, epoch = tagSignatureEpoch
            Task {
                for start in stride(from: 0, to: pending.count, by: 8) {
                    let batch = Array(pending[start..<min(pending.count, start + 8)])
                    let found = await Task.detached(priority: .utility) {
                        (try? repository.tagSignatures(batch)) ?? []
                    }.value
                    guard generation == tagSignatureGeneration else { return }
                    // 確かめられなかったものは、ref が変わるまで確かめ直さない（描き直しのたびに git を動かさない）。
                    let answered = Set(found.map(\.name))
                    for name in batch where !answered.contains(name) { tagSignaturesFailed[name] = epoch }
                    for tag in found {
                        let status = tag.signed.map { kind in
                            tag.signature.map {
                                SignatureStatus(status: $0.status, trust: $0.trust, emails: $0.emails,
                                                committerEmail: tag.taggerEmail ?? "", kind: kind)
                            } ?? .noKey
                        }
                        tagSignatures[tag.name] = (status, tag, epoch)
                    }
                    verifyingTags.subtract(batch)
                    let names = Set(batch)
                    reloadTagRows { names.contains($0) }
                }
            }
        }
        verifyTagsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// タグの行のうち `matches` に合うものを描き直す（作り直さない）。
    private func reloadTagRows(_ matches: (String) -> Bool) {
        let rows = IndexSet((0..<outline.numberOfRows).filter {
            guard let item = (outline.item(atRow: $0) as? Node)?.item else { return false }
            return item.kind == .tag && matches(item.name)
        })
        if !rows.isEmpty { outline.reloadData(forRowIndexes: rows, columnIndexes: [0]) }
    }

    func show(tagRemotes: TagRemotes) {
        guard tagRemotes != self.tagRemotes else { return }
        self.tagRemotes = tagRemotes
        // 変わるのはタグの行の印とツールチップだけなので、作り直さずにその行だけを描き直す。
        let rows = IndexSet((0..<outline.numberOfRows).filter { (outline.item(atRow: $0) as? Node)?.item?.kind == .tag })
        outline.reloadData(forRowIndexes: rows, columnIndexes: [0])
    }
    private var groups: [Node] = []
    private var generation: UInt64?
    /// ブランチ名の絞り込みの欄（サイドバーの上）。
    private let filterField = NSSearchField()
    /// 絞り込みの語（空白で区切る。小文字。名前がすべてを含む行だけ出す）。空なら絞り込まない。
    private var filterWords: [String] = []
    /// 絞り込みを始める前に開いていた見出し（絞り込みが開いた見出しは覚えず、やめたらこの開き方に戻す）。
    private var unfilteredExpanded: Set<String>?

    override func loadView() {
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowSizeStyle = .default
        outline.floatsGroupRows = false
        outline.dataSource = self
        outline.delegate = self
        // 見出しは、押せば開く・閉じる（既定ではカーソルを載せたときの「表示」でしか開けず、閉じた見出しが空に見える）。
        outline.target = self
        outline.action = #selector(outlineClicked)
        outline.allowsTypeSelect = true
        // ブランチ・タグは複数選べる（まとめて履歴を見る、まとめて消す・アーカイブする）。
        outline.allowsMultipleSelection = true
        let menu = NSMenu()
        menu.delegate = self
        outline.menu = menu
        outline.registerForDraggedTypes([.branchName])
        outline.setDraggingSourceOperationMask([.move, .copy], forLocal: true)

        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        // 絞り込みの欄は表の上に。打つたびに絞り込む（Esc で消す）。
        filterField.placeholderString = L("Filter branches")
        filterField.controlSize = .small
        filterField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        filterField.sendsSearchStringImmediately = true
        filterField.sendsWholeSearchString = false
        filterField.target = self
        filterField.action = #selector(filterChanged)
        filterField.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(filterField)
        container.addSubview(scroll)
        NSLayoutConstraint.activate([
            filterField.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor, constant: 6),
            filterField.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 10),
            filterField.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: filterField.bottomAnchor, constant: 4),
            scroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        view = container
    }

    @objc private func filterChanged() {
        let words = filterField.stringValue.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard words != filterWords else { return }
        filterWords = words
        rebuild(first: false)
    }

    /// 絞り込みの語を入れる（`--filter-sidebar` の確認用。見出しが開くので、タグの印も見える）。
    func filter(_ text: String) {
        filterField.stringValue = text
        filterChanged()
    }

    /// Navigate > Filter Branches…: 絞り込みの欄にカーソルを移す。
    func focusFilter() {
        view.window?.makeFirstResponder(filterField)
    }

    private func matchesFilter(_ name: String) -> Bool {
        let lower = name.lowercased()
        return filterWords.allSatisfy { lower.contains($0) }
    }

    private var refs: Refs?
    /// ローカルブランチの分け方（まだ求めていなければ nil。そのときは名前のフォルダだけ）。
    private var branchGroups: BranchGroups?
    /// 開いている分け方のフォルダ（Merged・Inactive・Archived。初めはすべて畳む）。
    private var openBranchGroups: Set<String> = []
    /// お気に入りのブランチ（上から順）。ドラッグで並べ替える。
    private var pinnedOrder: [String] = []

    /// 分け方のフォルダの説明（ツールチップ）。
    private static func branchGroupHelp(_ key: String) -> String? {
        switch key {
        case "inactive": L("Branches with no new commit for 90 days. Folded.")
        case "archived": L("Branches you archived from their menu. Folded. Archiving is kept in git’s config, so it follows a rename.")
        default: nil
        }
    }

    /// ブランチの名前 → 分け方（行を描くときに引く）。
    private var branchFacts: [String: BranchGroups.Branch] = [:]

    /// ローカルブランチの分け方が変わった。
    func show(branchGroups: BranchGroups) {
        guard branchGroups != self.branchGroups else { return }
        self.branchGroups = branchGroups
        branchFacts = Dictionary(branchGroups.branches.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        actions?.mergedByPullRequest = branchGroups.branches.reduce(into: [:]) { $0[$1.name] = $1.pullRequest }
        rebuild(first: false)
    }
    private var pullRequests: [PullRequest] = []
    private var worktrees: [WorktreeInfo] = []
    /// 書き込む先の worktree のパス。
    private var editingWorktree: String?
    private var editingInfo: WorktreeInfo?
    /// ほかの worktree が checkout しているブランチ。
    private var branchesElsewhere: [String: WorktreeInfo] = [:]
    private var worktreeChanges: [String: Int] = [:]
    /// worktree を選んだ（書き込む先にする）。
    var onSelectWorktree: ((String) -> Void)?
    enum WorktreeAction { case reveal, terminal, editor, newWindow, remove, prune, lock, unlock, move, locate }
    var onWorktreeAction: ((String, WorktreeAction) -> Void)?
    /// worktree のフォルダがこの Mac にあるか（SSH 先・daemon 越しなら、Finder・ターミナルでは開けないので出さない）。
    var worktreesAreLocal = true
    /// Remotes の組の文脈メニューの「リモートを追加…」（name は nil）と、リモートの「名前を変更…」「URL を編集…」「削除…」。
    enum RemoteAction { case add, edit, remove, copyURL }
    var onRemoteAction: ((String?, RemoteAction) -> Void)?
    /// Submodules の組の文脈メニュー（path は nil）と、submodule の行の文脈メニュー。
    enum SubmoduleAction { case add, update, sync, setURL, setBranch, remove, absorb, foreach }
    var onSubmoduleAction: ((String?, SubmoduleAction) -> Void)?
    /// Subtrees の組の文脈メニュー（dir は nil）と、subtree の行の文脈メニュー。
    enum SubtreeAction { case add, pull, push, split }
    var onSubtreeAction: ((String?, SubtreeAction) -> Void)?
    /// Branches の組の「Clean Up Branches…」。
    var onCleanUpBranches: (() -> Void)?
    /// subtree（`git subtree` で取り込んだフォルダ。git に subtree がなければ空）。
    private var subtrees: [SubtreeInfo] = []

    func show(subtrees: [SubtreeInfo]) {
        guard subtrees != self.subtrees else { return }
        self.subtrees = subtrees
        rebuild(first: false)
    }

    /// submodule の様子（場所 → 様子。まだ読んでいなければ空）。
    private var submoduleStates: [String: SubmoduleState] = [:]

    /// submodule の様子が変わった（取り出してあるか・記録と違うコミットか・中の変更）。
    func show(submodules: [SubmoduleState]) {
        let states = Dictionary(submodules.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        guard states != submoduleStates else { return }
        submoduleStates = states
        outline.reloadData()
    }

    /// 行の右端に出す、submodule の様子の印（SF Symbols の名前, ツールチップ, 色）。
    private func submoduleMarks(_ state: SubmoduleState) -> [(String, String, NSColor)] {
        if state.conflict { return [("exclamationmark.triangle", L("In conflict"), .systemRed)] }
        if !state.initialized { return [("circle.dashed", L("Not checked out (Update checks it out)"), .tertiaryLabelColor)] }
        return [state.moved ? ("arrow.left.arrow.right", L("At another commit than the one recorded (Update goes back to it)"), .systemOrange) : nil,
                state.changed ? ("pencil", L("Has uncommitted changes inside"), .secondaryLabelColor) : nil]
            .compactMap { $0 }
    }

    /// リポジトリの worktree（2 つ以上あるときだけ Worktrees に出す）。
    func show(worktrees: [WorktreeInfo], editing: String) {
        let changed = worktrees != self.worktrees || editing != editingWorktree
        self.worktrees = worktrees
        editingWorktree = editing
        // 行を描くたびに探さないよう、ブランチ → それを checkout しているほかの worktree を先に作っておく。
        let editingKey = WorktreeInfo.canonical(editing)
        editingInfo = worktrees.count > 1 ? worktrees.first { WorktreeInfo.canonical($0.path) == editingKey } : nil
        branchesElsewhere = worktrees.count > 1 ? Dictionary(
            worktrees.filter { WorktreeInfo.canonical($0.path) != editingKey }.compactMap { w in w.branch.map { ($0, w) } },
            uniquingKeysWith: { a, _ in a }) : [:]
        if changed { rebuild(first: false) }
    }

    /// `branch` を checkout している、書き込む先以外の worktree。
    private func otherWorktree(using branch: String) -> WorktreeInfo? {
        branchesElsewhere[branch]
    }

    /// リモートブランチ `remoteBranch`（`origin/x`）と同じ名前のローカルブランチ（なければ nil）。リモートの名前に `/` が
    /// あってもよいよう、いちばん長く合うリモートの名前を外す。
    private func localBranch(of remoteBranch: String) -> String? {
        guard let local = remoteNames.filter({ remoteBranch.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count })
            .map({ String(remoteBranch.dropFirst($0.count + 1)) }) else { return nil }
        return refs?.items.contains { $0.kind == .local && $0.name == local } == true ? local : nil
    }

    /// worktree ごとの変更の数。
    func setWorktreeChanges(_ changes: [String: Int]) {
        // パスの書き方の違い（/tmp と /private/tmp など）をなくして引けるよう、リンクを解いた形で持つ。
        let changes = Dictionary(changes.map { (WorktreeInfo.canonical($0.key), $0.value) }, uniquingKeysWith: { a, _ in a })
        guard changes != worktreeChanges else { return }
        worktreeChanges = changes
        // 変更のある・ないが入れ替わったら並べ直す。数だけなら行を描き直す。
        if !arrangeWorktrees() {
            for row in 0..<outline.numberOfRows {
                if let node = outline.item(atRow: row) as? Node, node.worktree != nil { outline.reloadItem(node) }
            }
        }
    }

    /// 変更のない worktree をまとめる行（「変更なし N」。初めは畳んでおく）。
    private let cleanWorktreesNode: Node = {
        let node = Node(title: L("No changes"))
        node.isCleanWorktrees = true
        return node
    }()

    /// Working Copy の下に並べる worktree: メインの作業ツリー（変更がなくてもいつも出す）、書き込む先、変更のあるもの、
    /// フォルダが消えた・ロックしたもの（メインの
    /// 作業ツリーを先に、残りは名前の順。w2 は w10 より前）と、「変更なし」にまとめるもの（2 つ以上あるときだけ
    /// まとめる）。worktree が 1 つなら出さない。
    private func worktreeLayout() -> (shown: [WorktreeInfo], clean: [WorktreeInfo]) {
        guard worktrees.count > 1 else { return ([], []) }
        let ordered = worktrees.sorted {
            $0.main != $1.main ? $0.main : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        var shown: [WorktreeInfo] = [], clean: [WorktreeInfo] = []
        for w in ordered {
            let changes = worktreeChanges[WorktreeInfo.canonical(w.path)] ?? 0
            let always = w.main || w == editingInfo || w.prunable != nil || w.locked != nil
            if always || changes > 0 { shown.append(w) } else { clean.append(w) }
        }
        return clean.count < 2 ? (ordered, []) : (shown, clean)
    }

    /// Working Copy の行を開いておくか: 利用者が畳んでいなければ。worktree が 1 つで子がなかったときは開く
    /// （worktree が増えたら、その並びを見せる）。子を読み直す前に調べる。
    private var isWorkingCopyOpen: Bool {
        workingCopyNode.children.isEmpty || outline.isItemExpanded(workingCopyNode)
    }

    private func setWorktreeNodes(_ layout: (shown: [WorktreeInfo], clean: [WorktreeInfo])) {
        func node(_ w: WorktreeInfo) -> Node {
            let node = Node(title: w.name, isHead: w == editingInfo)
            node.worktree = w
            return node
        }
        cleanWorktreesNode.children = layout.clean.map(node)
        workingCopyNode.children = layout.shown.map(node) + (layout.clean.isEmpty ? [] : [cleanWorktreesNode])
    }

    /// 変更の数が変わったときに並べ直す（変更のある・ないが入れ替わったときだけ）。並べ直したら `true`。
    private func arrangeWorktrees() -> Bool {
        let layout = worktreeLayout()
        let current = workingCopyNode.children.compactMap { $0.worktree?.path }
        guard layout.shown.map(\.path) != current || layout.clean.map(\.path) != cleanWorktreesNode.children.compactMap({ $0.worktree?.path })
        else { return false }
        let cleanOpen = outline.isItemExpanded(cleanWorktreesNode)
        let workingCopyOpen = isWorkingCopyOpen
        let selected = (outline.item(atRow: outline.selectedRow) as? Node)?.worktree?.path
        setWorktreeNodes(layout)
        outline.reloadItem(workingCopyNode, reloadChildren: true)
        if workingCopyOpen { outline.expandItem(workingCopyNode) }
        if cleanOpen { outline.expandItem(cleanWorktreesNode) }
        if let selected, let row = (0..<outline.numberOfRows).first(where: {
            (outline.item(atRow: $0) as? Node)?.worktree?.path == selected
        }) {
            outline.selectRowIndexes([row], byExtendingSelection: false)
        }
        return true
    }

    func show(_ refs: Refs) {
        guard refs.generation != generation else { return }
        let first = generation == nil
        generation = refs.generation
        self.refs = refs
        tagSignatureEpoch += 1
        rebuild(first: first)
    }

    /// 開いているプルリクエスト（GitHub のリポジトリで gh があるときだけ）。
    func show(pullRequests: [PullRequest]) {
        guard pullRequests != self.pullRequests else { return }
        self.pullRequests = pullRequests
        rebuild(first: false)
    }

    private func rebuild(first: Bool) {
        guard let refs else { return }
        // 前の木（行ごとの子）。作り直した木の同じ行に使い回し、表には増えた・減った・動いた行だけを伝える。
        let before: SidebarSnapshot? = !first && filterWords.isEmpty && builtUnfiltered ? snapshotSidebar() : nil
        builtUnfiltered = filterWords.isEmpty
        // 作り直しの間に届く「閉じた」の知らせで、開いていたフォルダの覚えを消さない。
        rebuilding = true
        defer { rebuilding = false }
        // 今のブランチは、書き込む先の worktree のもの（worktree が 1 つなら開いたリポジトリの HEAD）。
        headBranch = editingInfo.map(\.branch) ?? refs.headBranch
        let head = headBranch
        var expanded = Set(groups.filter { outline.isItemExpanded($0) }.map(\.title))
        // 絞り込んでいる間に開いた見出しは覚えない（絞り込みをやめたら、前の開き方に戻す）。
        if filterWords.isEmpty {
            if let before = unfilteredExpanded { expanded = before }
            unfilteredExpanded = nil
        } else if unfilteredExpanded == nil {
            unfilteredExpanded = expanded
        }
        // Workspace と Working Copy は、畳んであれば畳んだまま（初めは開く）。
        let workspaceOpen = first || expanded.contains(workspace.title)
        let workingCopyOpen = isWorkingCopyOpen
        let selectedTitle = (outline.item(atRow: outline.selectedRow) as? Node).map { ($0.title, $0.page) }
        let selectedRefs = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Node)?.item }

        func items(_ kind: RefKind) -> [RefItem] { refs.items.filter { $0.kind == kind } }
        // stash は Workspace の History（と Conflicts）の下の 1 行に、数だけ（絞り込み中も）。
        let stashCount = items(.stash).count
        stashesNode.badge = stashCount > 0 ? "\(stashCount)" : nil
        pullRequestsNode.children = pullRequests.map { pr in
            let node = Node(title: "#\(pr.number) \(pr.title)")
            node.pullRequest = pr
            node.badge = [pr.isDraft ? "draft" : nil, pr.ciMark.isEmpty ? nil : pr.ciMark].compactMap { $0 }.joined(separator: " ")
            return node
        }
        pullRequestsNode.badge = pullRequests.isEmpty ? nil : "\(pullRequests.count)"
        workspace.children = workspaceChildren()
        // 絞り込み中は、合うブランチ・タグを名前のまま平らに（フォルダや積み重ねにはしない）、見出しは開いて出す。
        if !filterWords.isEmpty {
            var groups: [Node] = []
            for (kind, title) in [(RefKind.tag, "Tags"), (.local, "Branches"), (.remote, "Remotes")] {
                let matched = items(kind).filter { matchesFilter($0.name) }.sorted { $0.name < $1.name }
                guard !matched.isEmpty else { continue }
                groups.append(Node(title: title, children: matched.map {
                    Node(title: $0.name, item: $0, isHead: $0.kind == .local && $0.name == head)
                }))
            }
            setWorktreeNodes(worktreeLayout())
            self.groups = [workspace] + groups
            outline.reloadData()
            if workspaceOpen { outline.expandItem(workspace) }
            if workingCopyOpen { outline.expandItem(workingCopyNode) }
            groups.forEach { outline.expandItem($0) }
            if let (_, page) = selectedTitle, let page { select(page: page) }
            reselect(selectedRefs)
            return
        }
        var groups: [Node] = []
        // feature/x・backup/x のような名前はフォルダにまとめる（ブランチとタグ）。
        func folders(_ title: String, _ list: [RefItem]) -> Node {
            let root = Node(title: title)
            for item in list {
                var parent = root
                let parts = item.name.split(separator: "/").map(String.init)
                for folder in parts.dropLast() {
                    if let existing = parent.children.first(where: { $0.item == nil && $0.title == folder }) {
                        parent = existing
                    } else {
                        let node = Node(title: folder)
                        parent.children.append(node)
                        parent = node
                    }
                }
                parent.children.append(Node(title: parts.last ?? item.name, item: item,
                                            isHead: item.kind == .local && item.name == head))
            }
            return root
        }
        let tagRoot = folders("Tags", items(.tag))
        if !tagRoot.children.isEmpty { groups.append(tagRoot) }
        let branchRoot = branchesNode(items(.local), head: head, folders: folders)
        if !branchRoot.children.isEmpty { groups.append(branchRoot) }

        // worktree は Working Copy の下に並べる（1 つだけなら出さない）。
        let cleanOpen = outline.isItemExpanded(cleanWorktreesNode)
        setWorktreeNodes(worktreeLayout())

        // リモートごとにまとめる（origin/main → origin の下の main）。
        var remotes: [String: [Node]] = [:]
        for item in items(.remote) {
            let parts = item.name.split(separator: "/", maxSplits: 1).map(String.init)
            remotes[parts[0], default: []].append(Node(title: parts.count > 1 ? parts[1] : item.name, item: item))
        }
        branchRemotes = remotes.keys.sorted()
        if !remotes.isEmpty {
            groups.append(Node(title: "Remotes", children: remotes.keys.sorted().map {
                let node = Node(title: $0, children: remotes[$0]!)
                node.remote = $0
                return node
            }))
        }
        let subtreeNodes = subtrees.map { info in
            let node = Node(title: info.dir)
            node.subtree = info
            return node
        }
        if !subtreeNodes.isEmpty { groups.append(Node(title: "Subtrees", children: subtreeNodes)) }
        let submodules = items(.submodule).map { Node(title: $0.name, item: $0) }
        if !submodules.isEmpty { groups.append(Node(title: "Submodules", children: submodules)) }


        if let before, patchSidebar(from: before, groups: [workspace] + groups) {
            // 印・数・名前は、行を作り直さずに描き直す。
            outline.reloadData(forRowIndexes: IndexSet(integersIn: 0..<outline.numberOfRows), columnIndexes: [0])
        } else {
            self.groups = [workspace] + groups
            outline.reloadData()
        }
        if workspaceOpen { outline.expandItem(workspace) }
        if workingCopyOpen { outline.expandItem(workingCopyNode) }
        if cleanOpen { outline.expandItem(cleanWorktreesNode) }
        // Pull Requests は初めて出すときは開いておき、後は開いていれば開き直す。
        if !pullRequests.isEmpty {
            if pullRequestsFirstShown { pullRequestsOpen = true }
            pullRequestsFirstShown = false
        }
        if pullRequestsOpen { outline.expandItem(pullRequestsNode) }
        // 使い回した行を開く（`groups` は作り直した行で、表にはないことがある）。
        for group in self.groups.dropFirst() {
            let open = expanded.contains(group.title) || (first && group.title == "Branches")
            if open { outline.expandItem(group) }
        }
        expandBranchGroups()
        expandFolders()
        // 作り直す前に選んでいた Working Copy・History を選び直す。
        if let (_, page) = selectedTitle, let page { select(page: page) }
        reselect(selectedRefs)
    }

    /// 前の作り直しが絞り込みなしだった（絞り込みの木とは形が違うので、使い回さない）。
    private var builtUnfiltered = false

    /// 作り直す前の木: 行ごとの子（表が知っている並び）。
    private struct SidebarSnapshot {
        var root: [Node]
        var children: [ObjectIdentifier: [Node]] = [:]
    }

    private func snapshotSidebar() -> SidebarSnapshot {
        // 足し引きの前に表の並びを確かめるので、まだ読んでいない行を前の木のうちに読ませておく。
        outline.loadRows()
        var snapshot = SidebarSnapshot(root: groups)
        var stack = groups
        while let node = stack.popLast() {
            snapshot.children[ObjectIdentifier(node)] = node.children
            stack.append(contentsOf: node.children)
        }
        return snapshot
    }

    /// 作り直した木 `fresh` の行を、前の木の同じ行（同じ親の下で鍵が同じもの）に置き換え、表には増えた・減った・
    /// 動いた行だけを伝える。作り直すと開いていた行をすべて開き直して開閉ボタンを作り直すので、ref の変わり続ける
    /// リポジトリでは macOS 27 でそのボタンが解放されずに残り続けた。見出しの並びが食い違えば false（作り直す）。
    private func patchSidebar(from before: SidebarSnapshot, groups fresh: [Node]) -> Bool {
        func merge(_ old: [Node], _ new: [Node]) -> [Node] {
            let same = Set(old.map(ObjectIdentifier.init)).intersection(new.map(ObjectIdentifier.init))
            var pool: [String: [Node]] = [:]
            for node in old where !same.contains(ObjectIdentifier(node)) { pool[node.key, default: []].append(node) }
            return new.map { node in
                var target = node
                if !same.contains(ObjectIdentifier(node)), let reused = pool[node.key]?.first {
                    pool[node.key]?.removeFirst()
                    reused.take(node)
                    target = reused
                }
                target.children = merge(before.children[ObjectIdentifier(target)] ?? [], node.children)
                return target
            }
        }
        let merged = merge(before.root, fresh)
        guard merged.elementsEqual(before.root, by: ===) else { return false }
        groups = merged

        var steps: [(parent: Node, removed: IndexSet, moves: [(Int, Int)], inserted: IndexSet)] = []
        var reload: [Node] = []
        var queue: [(node: Node, hidden: Node?)] = merged.map { ($0, nil) }
        while let (node, hidden) = queue.popLast() {
            let old = before.children[ObjectIdentifier(node)] ?? []
            let new = node.children
            let oldIDs = Set(old.map(ObjectIdentifier.init))
            let newIDs = Set(new.map(ObjectIdentifier.init))
            let removed = IndexSet(old.indices.filter { !newIDs.contains(ObjectIdentifier(old[$0])) })
            let inserted = IndexSet(new.indices.filter { !oldIDs.contains(ObjectIdentifier(new[$0])) })
            // 残った行を新しい並びにする動き（消した後、足す前の位置で）。
            var current = old.filter { newIDs.contains(ObjectIdentifier($0)) }
            let target = new.filter { oldIDs.contains(ObjectIdentifier($0)) }
            var moves: [(Int, Int)] = []
            for i in target.indices where current[i] !== target[i] {
                guard let j = current.firstIndex(where: { $0 === target[i] }) else { continue }
                moves.append((j, i))
                current.insert(current.remove(at: j), at: i)
            }
            let hiddenHere = hidden ?? (outline.isItemExpanded(node) ? nil : node)
            let changed = !removed.isEmpty || !inserted.isEmpty || !moves.isEmpty
            if let hiddenHere {
                // 畳んである行の中は見えていない。中が変わったら、いちばん外の畳んだ行ごと読み直す。
                if changed { reload.append(hiddenHere) }
            } else if changed {
                steps.append((node, removed, moves, inserted))
            }
            for child in target { queue.append((child, hiddenHere)) }
        }
        // 表の知っている並びが前の木と食い違っていれば、足し引きせずに作り直す（例外で落ちないように）。
        let expected = steps.map { ($0.parent as AnyObject?, (before.children[ObjectIdentifier($0.parent)] ?? []) as [AnyObject]) }
        guard outline.showsChildren(expected, in: "Sidebar", describe: { ($0 as? Node)?.key ?? "?" }) else { return false }
        outline.beginUpdates()
        for step in steps {
            if !step.removed.isEmpty { outline.removeItems(at: step.removed, inParent: step.parent, withAnimation: []) }
            for (from, to) in step.moves { outline.moveItem(at: from, inParent: step.parent, to: to, inParent: step.parent) }
            if !step.inserted.isEmpty { outline.insertItems(at: step.inserted, inParent: step.parent, withAnimation: []) }
        }
        outline.endUpdates()
        var reloaded = Set<ObjectIdentifier>()
        for node in reload where reloaded.insert(ObjectIdentifier(node)).inserted {
            outline.reloadItem(node, reloadChildren: true)
        }
        return true
    }

    /// 作り直す前に選んでいたブランチ・タグを選び直す（History はそれに絞ったままなので、知らせない）。
    private func reselect(_ refs: [RefItem]) {
        guard !refs.isEmpty else { return }
        var rows = IndexSet()
        for ref in refs {
            let row = (0..<outline.numberOfRows).first {
                guard let item = (outline.item(atRow: $0) as? Node)?.item else { return false }
                return item.kind == ref.kind && item.name == ref.name
            }
            if let row { rows.insert(row) }
        }
        guard !rows.isEmpty else { return }
        reselecting = true
        outline.selectRowIndexes(rows, byExtendingSelection: false)
        reselecting = false
    }

    /// Inactive とみなす日数（最後のコミットからこれだけ経ったブランチ）。
    private static let staleDays: Int64 = 90

    /// Branches の中身。分け方が分かっていれば、上から順に:
    /// - お気に入り（★。決めた順。ドラッグで並べ替える。積んだブランチでも入れ子にせず、ここに平らに出す）
    /// - 今のブランチ（その積み重ねの根元ごと）と既定のブランチ
    /// - 動いているブランチ（新しい順。`/` の名前はフォルダ。既定のブランチに取り込み済みなら、gone と同じく
    ///   行の右端に merged の印）
    /// - Inactive（最後のコミットから 90 日以上。畳んでおく）
    /// - Archived（手でアーカイブしたもの。畳んでおく）
    /// ほかのブランチの上に積んだブランチは、その土台のブランチの行の下に入れ子で出す（↳ の印）。見出しは
    /// Branches・Remotes と同じく英語のまま。ほかの worktree が checkout しているブランチは、Merged・Inactive に入れない。
    private func branchesNode(_ locals: [RefItem], head: String?, folders: (String, [RefItem]) -> Node) -> Node {
        guard let groups = branchGroups else { return folders("Branches", locals) }
        let facts = Dictionary(groups.branches.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let baseName = groups.base.map { Self.localName(ofBase: $0, locals: Set(locals.map(\.name))) }
        let now = Int64(Date().timeIntervalSince1970)
        func newest(_ a: RefItem, _ b: RefItem) -> Bool { (facts[a.name]?.time ?? 0) > (facts[b.name]?.time ?? 0) }
        func isArchived(_ item: RefItem) -> Bool { facts[item.name]?.archived == true }
        func isPinned(_ item: RefItem) -> Bool { facts[item.name]?.pinned != nil }
        // 今のブランチがほかのブランチの上に積んであれば、その積み重ねの根元ごと一番上に出す（積み重ねを切らない）。
        var stackRoot = head
        var seen: Set<String> = []
        while let name = stackRoot, let parent = facts[name]?.parent, !seen.contains(parent),
              locals.contains(where: { $0.name == parent && !isArchived($0) }) {
            seen.insert(name)
            stackRoot = parent
        }
        // 根元がお気に入りなら、そのお気に入りの下に入れ子で出す（お気に入りはもう一番上にある）。
        func isTop(_ item: RefItem) -> Bool { (item.name == stackRoot && !isPinned(item)) || item.name == baseName }
        // 土台のブランチ → その上に積んだブランチ（土台がアーカイブ済みなら、積んだほうは自分の場所に出す。
        // お気に入りは入れ子にしない）。
        let byName = Dictionary(locals.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        var stacked: [String: [RefItem]] = [:]
        var nested: Set<String> = []
        for item in locals where !isTop(item) && !isArchived(item) && !isPinned(item) {
            guard let parent = facts[item.name]?.parent, let under = byName[parent], !isArchived(under) else { continue }
            stacked[parent, default: []].append(item)
            nested.insert(item.name)
        }
        // 積んだブランチを、土台の行の下に（さらに積んだものはその下に）付ける。名前のフォルダの中の行は
        // 名前の最後の部分だけだが、積んだブランチの行は土台とは別の名前なので、名前を全部出す。
        func attach(_ node: Node) {
            if let item = node.item {
                node.children = (stacked[item.name] ?? []).sorted(by: newest).map { tree($0, on: item.name) }
            } else {
                node.children.forEach(attach)
            }
        }
        func tree(_ item: RefItem, on parent: String? = nil) -> Node {
            let node = Node(title: item.name, item: item, isHead: item.name == head)
            node.stackedOn = parent
            attach(node)
            return node
        }
        var pinned: [RefItem] = [], top: [RefItem] = [], active: [RefItem] = []
        var inactive: [RefItem] = [], archived: [RefItem] = []
        for item in locals where !nested.contains(item.name) {
            let f = facts[item.name]
            if isPinned(item) {
                pinned.append(item)
            } else if isTop(item) {
                top.append(item)
            } else if isArchived(item) {
                archived.append(item)
            } else if let f, otherWorktree(using: item.name) == nil,
                      f.time.map({ now - $0 > Self.staleDays * 86_400 }) ?? false {
                inactive.append(item)
            } else {
                active.append(item)
            }
        }
        func group(_ key: String, _ title: String, _ list: [RefItem]) -> Node? {
            guard !list.isEmpty else { return nil }
            let node = Node(title: title, children: list.map { tree($0) })
            node.branchGroup = key
            node.badge = "\(list.count)"
            return node
        }
        // お気に入りは決めた順（順位が同じなら名前順）。積んだブランチでも平らに出し、土台は行の右に書く。
        pinned.sort { (facts[$0.name]?.pinned ?? 0, $0.name) < (facts[$1.name]?.pinned ?? 0, $1.name) }
        pinnedOrder = pinned.map(\.name)
        let stars: [Node] = pinned.map { item in
            let node = Node(title: item.name, item: item, isHead: item.name == head)
            node.isPinned = true
            node.stackedOn = facts[item.name]?.parent.flatMap { byName[$0] }.map(\.name)
            // お気に入りの上に積んだブランチは、お気に入りの下に入れ子で出す。
            attach(node)
            return node
        }
        // 動いているブランチは新しい順。`/` のフォルダは、中でいちばん新しいブランチの位置に出る。
        let named = folders("", active.sorted(by: newest)).children
        named.forEach(attach)
        let root = Node(title: "Branches")
        var children: [Node] = stars + top.sorted { a, _ in a.name == stackRoot }.map { tree($0) } + named
        if let node = group("inactive", "Inactive", inactive.sorted(by: newest)) { children.append(node) }
        if let node = group("archived", "Archived", archived.sorted { $0.name < $1.name }) { children.append(node) }
        root.children = children
        return root
    }

    private var statusPopover: NSPopover?
    /// 吹き出しを出していたブランチと、閉じた時刻。同じアイコンをもう一度押したら、閉じるだけにする（押した
    /// 瞬間に transient の吹き出しが閉じ、すぐ出し直すと、閉じられないように見える）。
    private var statusClosed: (name: String, at: CFTimeInterval)?

    /// 行の右端の印（取り込み済み・gone・ほかの worktree・↑↓・✎）の詳細の吹き出し（印の下に出す）。
    private func showBranchStatus(
        _ item: RefItem, isHead: Bool, otherWorktree: WorktreeInfo? = nil, editing: Bool = false, from view: NSView
    ) {
        // 出ている間にもう一度押した（transient の吹き出しが閉じるのは、この後）: 閉じるだけ。
        if let shown = statusPopover, shown.isShown, statusShown == item.name {
            shown.close()
            return
        }
        // 押した瞬間に閉じた直後なら、出し直さない。
        if let closed = statusClosed, closed.name == item.name, CACurrentMediaTime() - closed.at < 0.3 {
            statusClosed = nil
            return
        }
        var facts = BranchStatusPopover.Facts(item: item, branch: branchFacts[item.name], base: branchGroups?.base, isHead: isHead)
        facts.otherWorktree = otherWorktree
        facts.editing = editing
        facts.pullRequest = openPullRequest(for: item.name)
        facts.canCreatePullRequest = canCreatePullRequest(from: item.name)
        if let base = branchGroups?.base, let actions {
            facts.predictMergeIntoBase = { [weak actions] in await actions?.predictMerge(ours: base, theirs: item.name) }
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = BranchStatusPopover(
            facts: facts,
            onDelete: { [weak self] in self?.actions?.deleteBranchWithConfirmation(item) },
            onArchive: { [weak self] in
                self?.actions?.perform(["op": "configSet", "key": "branch.\(item.name).amonhenArchived", "value": "true"])
            },
            onOpenWorktree: { [weak self] path in self?.onSelectWorktree?(path) },
            onCreatePullRequest: { [weak self] in self?.onCreatePullRequest?(item.name) })
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        statusPopover = popover
        statusShown = item.name
    }

    private var statusShown: String?

    /// Branches のローカルブランチ `name` の行まで開いてスクロールし、しばらく光らせる（選びはしない。History の
    /// 絞り込みを変えずに、どこにあるかだけ見せる）。
    func revealBranch(_ name: String) {
        func path(in node: Node) -> [Node]? {
            if let item = node.item, item.kind == .local, item.name == name { return [node] }
            for child in node.children {
                if let found = path(in: child) { return [node] + found }
            }
            return nil
        }
        func find() -> [Node]? {
            // お気に入りにも同じブランチが出るので、Branches の下を先に探す。
            let ordered = groups.filter { $0.title == "Branches" } + groups.filter { $0.title != "Branches" && $0 !== workspace }
            return ordered.lazy.compactMap(path(in:)).first
        }
        // 絞り込みで隠れているなら、黙って何もしないより、絞り込みを解いて見せる。
        var found = find()
        if found == nil, !filterWords.isEmpty {
            filter("")
            found = find()
        }
        guard let found, let target = found.last else { return }
        for ancestor in found.dropLast() { outline.expandItem(ancestor) }
        let row = outline.row(forItem: target)
        guard row >= 0, let clip = outline.enclosingScrollView?.contentView else { return }
        // 端に張り付かないよう、行を見える範囲の真ん中に（一覧の端を越えない範囲で）。
        let rect = outline.rect(ofRow: row)
        let visible = clip.bounds.height
        let maxY = max(0, outline.frame.height - visible)
        let destination = NSPoint(x: clip.bounds.origin.x, y: min(max(0, rect.midY - visible / 2), maxY))
        let glow = { [weak self] in
            guard let self, let rowView = outline.rowView(atRow: row, makeIfNecessary: false) else { return }
            Self.glow(rowView)
        }
        // 動いた向きが分かるよう、滑らかに。視差効果を減らす設定なら、すぐ跳ぶ。
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || abs(destination.y - clip.bounds.origin.y) < 1 {
            clip.scroll(to: destination)
            outline.enclosingScrollView?.reflectScrolledClipView(clip)
            glow()
        } else {
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                clip.animator().setBoundsOrigin(destination)
            }, completionHandler: { [weak self] in
                if let clip = self?.outline.enclosingScrollView?.contentView {
                    self?.outline.enclosingScrollView?.reflectScrolledClipView(clip)
                }
                // スクロールが止まってから光らせる（動いている間に光りの時間を使い切らない）。
                glow()
            })
        }
        view.window?.makeFirstResponder(outline)
    }

    /// 行をしばらく光らせて消す（`revealBranch`）。
    private static func glow(_ rowView: NSTableRowView) {
        rowView.wantsLayer = true
        let layer = CALayer()
        layer.frame = rowView.bounds.insetBy(dx: 4, dy: 1)
        layer.cornerRadius = 5
        layer.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.3).cgColor
        layer.opacity = 0
        rowView.layer?.addSublayer(layer)
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0.35, 1, 0]
        fade.keyTimes = [0, 0.1, 0.35, 0.5, 0.65, 1]
        fade.duration = 1.6
        CATransaction.begin()
        CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
        layer.add(fade, forKey: "reveal")
        CATransaction.commit()
    }

    /// worktree の詳細の吹き出し（行の右端の ⓘ）。
    private func showWorktreeDetails(_ w: WorktreeInfo, editing: Bool, from view: NSView) {
        let key = "worktree:" + w.path
        if let shown = statusPopover, shown.isShown, statusShown == key {
            shown.close()
            return
        }
        if let closed = statusClosed, closed.name == key, CACurrentMediaTime() - closed.at < 0.3 {
            statusClosed = nil
            return
        }
        var facts = WorktreePopover.Facts(worktree: w, editing: editing)
        facts.branch = w.branch.flatMap { name in refs?.items.first { $0.kind == .local && $0.name == name } }
        facts.changes = worktreeChanges[WorktreeInfo.canonical(w.path)]
        facts.isLocal = worktreesAreLocal
        let path = w.path
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = WorktreePopover(
            facts: facts,
            // 吹き出しの `dismiss` では閉じないので（表示したのは `show`）、押したらここで閉じてから動く。
            onSwitch: { [weak self] in
                self?.statusPopover?.close()
                self?.onSelectWorktree?(path)
                self?.onSelectPage?(.workingCopy)
            },
            onAction: { [weak self] action in
                self?.statusPopover?.close()
                self?.onWorktreeAction?(path, action)
            },
            onRevealBranch: { [weak self] name in
                self?.statusPopover?.close()
                self?.revealBranch(name)
            })
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        statusPopover = popover
        statusShown = key
    }

    /// `branch` から開いているプルリクエスト。
    private func openPullRequest(for branch: String) -> PullRequest? {
        pullRequests.first { $0.headRefName == branch }
    }

    func popoverDidClose(_ notification: Notification) {
        guard notification.object as? NSPopover === statusPopover else { return }
        if let name = statusShown { statusClosed = (name, CACurrentMediaTime()) }
        statusShown = nil
        statusPopover = nil
    }

    /// お気に入りの順を書く（`branch.<name>.amonhenPinned` に 1 から順に）。
    private func savePinnedOrder(_ names: [String]) {
        guard let actions else { return }
        actions.perform(sequence: names.enumerated().map { i, name in
            ["op": "configSet", "key": "branch.\(name).amonhenPinned", "value": "\(i + 1)"]
        })
    }

    /// 畳んだ、積んだブランチのあるブランチ（初めはすべて開いておく）。
    private var foldedStacks: Set<String> = []

    /// Branches の下の分け方のフォルダを、前と同じように開く。
    private func expandBranchGroups() {
        // 積んだブランチのある行は、畳んだもののほかは開く（分け方のフォルダの中も）。
        func expandStacks(_ node: Node) {
            for child in node.children {
                if let item = child.item, !child.children.isEmpty, !foldedStacks.contains(item.name) {
                    outline.expandItem(child)
                }
                expandStacks(child)
            }
        }
        for group in groups where group.title == "Branches" {
            for node in group.children where node.branchGroup.map(openBranchGroups.contains) == true {
                outline.expandItem(node)
            }
            expandStacks(group)
        }
    }

    /// 開いているフォルダ（ブランチ・タグの `/` のフォルダと、Remotes の下のリモート）。fetch・push などで ref が
    /// 変わるとサイドバーを作り直すので、見出しからの道筋で覚えておき、作り直した後に開き直す（初めは畳む）。
    private var openFolders: Set<String> = []
    private var rebuilding = false

    /// 名前のまとまりだけの行（ブランチ・タグ・ページ・分け方のフォルダ・worktree などではない）。
    private func isFolder(_ node: Node) -> Bool {
        node.item == nil && node.page == nil && node.branchGroup == nil && node.worktree == nil
            && node.pullRequest == nil && !node.isPullRequests && !node.isCleanWorktrees && !groups.contains { $0 === node }
    }

    /// 見出しからの道筋（名前に入らない文字でつなぐ）。
    private static let pathSeparator = "\u{1F}"

    private func path(of node: Node) -> String {
        var parts = [node.title]
        var parent = outline.parent(forItem: node) as? Node
        while let p = parent {
            parts.insert(p.title, at: 0)
            parent = outline.parent(forItem: p) as? Node
        }
        return parts.joined(separator: Self.pathSeparator)
    }

    /// 作り直した後に、開いていたフォルダを開き直す（親から順に）。
    private func expandFolders() {
        guard !openFolders.isEmpty else { return }
        func walk(_ node: Node, _ path: String) {
            for child in node.children where !child.children.isEmpty {
                let childPath = path + Self.pathSeparator + child.title
                if isFolder(child), openFolders.contains(childPath) { outline.expandItem(child) }
                walk(child, childPath)
            }
        }
        for group in groups { walk(group, group.title) }
    }

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node else { return }
        if let key = node.branchGroup { openBranchGroups.insert(key) }
        if let item = node.item, item.kind == .local { foldedStacks.remove(item.name) }
        if isFolder(node) { openFolders.insert(path(of: node)) }
        if node.isPullRequests { pullRequestsOpen = true }
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard let node = notification.userInfo?["NSObject"] as? Node else { return }
        if let key = node.branchGroup { openBranchGroups.remove(key) }
        if let item = node.item, item.kind == .local { foldedStacks.insert(item.name) }
        if isFolder(node), !rebuilding { openFolders.remove(path(of: node)) }
        if node.isPullRequests, !rebuilding { pullRequestsOpen = false }
    }

    /// Pull Requests の行を初めて出すときは開いておく。
    private var pullRequestsFirstShown = true

    // MARK: - NSOutlineViewDataSource

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        (item as? Node)?.children.count ?? groups.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        (item as? Node)?.children[index] ?? groups[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        !((item as? Node)?.children.isEmpty ?? true)
    }

    // MARK: - NSOutlineViewDelegate

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        groups.contains { $0 === item as? Node }
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        (item as? Node).map { $0.item != nil || $0.page != nil || $0.pullRequest != nil || $0.worktree != nil } ?? false
    }

    /// 見出しの下の項目の数（リモートはブランチの数）。ほかのブランチを積んだブランチは、それ自身も数える。
    private static func leafCount(_ node: Node) -> Int {
        node.children.isEmpty ? 1 : (node.item != nil ? 1 : 0) + node.children.reduce(0) { $0 + leafCount($1) }
    }

    @objc private func outlineClicked() {
        let row = outline.clickedRow
        // 見出しと、選べない行（ブランチ・タグのフォルダ、リモート、「変更なし」）は、押せば開く・閉じる。
        guard row >= 0, let node = outline.item(atRow: row) as? Node, !node.children.isEmpty,
              groups.contains(where: { $0 === node }) || !outlineView(outline, shouldSelectItem: node) else { return }
        if outline.isItemExpanded(node) { outline.animator().collapseItem(node) } else { outline.animator().expandItem(node) }
    }

    /// リポジトリの形（History の行に shallow clone・partial clone、Working Copy の行に sparse checkout の印）。
    private var form: RepositoryForm?

    func setRepositoryForm(_ form: RepositoryForm) {
        guard form != self.form else { return }
        self.form = form
        outline.reloadItem(historyNode)
        outline.reloadItem(workingCopyNode)
    }

    /// 行の右端に出す、リポジトリの形の印（SF Symbols の名前, ツールチップ, 色）。
    private func formMarks(_ node: Node) -> [(String, String, NSColor)] {
        guard let form else { return [] }
        if node === historyNode {
            return [form.shallow ? ("scissors", L("Shallow clone: older history isn’t fetched"), .tertiaryLabelColor) : nil,
                    form.partial.map { ("icloud.and.arrow.down", L("Partial clone: file contents are fetched when you ask for them or an operation needs them (%@)", $0.filter ?? "?"), .tertiaryLabelColor) }]
                .compactMap { $0 }
        }
        if node === workingCopyNode, let sparse = form.sparse {
            return [("folder.badge.minus", RepositoryForm.sparseHelp(sparse), .tertiaryLabelColor)]
        }
        return []
    }

    /// 右端の、アイコンの後に数などの文字を続けたもの（アイコンは文字に添付して並べる。間だけを空ける）。
    private func badgeText(_ marks: [(String, String, NSColor)], _ badge: String, font: NSFont?) -> NSAttributedString {
        let text = NSMutableAttributedString()
        for (index, (symbol, _, color)) in marks.enumerated() {
            let attachment = NSTextAttachment()
            let small = NSFont.smallSystemFontSize
            attachment.image = AppIcons.image(symbol: symbol, pointSize: small, config: .init(pointSize: small, weight: .regular))
                .map { AppIcons.bySymbol[symbol] == nil ? $0 : CommitHeaderRenderer.tinted($0, color) }
            let icon = NSMutableAttributedString(attachment: attachment)
            icon.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: icon.length))
            text.append(icon)
            if index < marks.count - 1 || !badge.isEmpty { text.append(NSAttributedString(string: " ")) }
        }
        text.append(NSAttributedString(string: badge, attributes: [
            .font: font ?? .systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]))
        return text
    }

    /// Working Copy の変更の数を表示する。
    func setWorkingCopyCount(_ count: Int) {
        workingCopyNode.badge = count > 0 ? "\(count)" : nil
        outline.reloadItem(workingCopyNode)
    }

    func select(page: Page) {
        let node = switch page {
        case .workingCopy: workingCopyNode
        case .history: historyNode
        case .stashes: stashesNode
        case .rangeDiff: rangeDiffNode
        case .reflog: reflogNode
        case .settings: settingsNode
        }
        if groups.isEmpty {
            groups = [workspace]
            outline.reloadData()
            outline.expandItem(workspace)
        }
        let row = outline.row(forItem: node)
        guard row >= 0 else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        let isGroup = groups.contains { $0 === node }
        if isGroup {
            let cell = outlineView.makeView(withIdentifier: .init("group"), owner: nil) as? NSTableCellView
                ?? SidebarCell(identifier: .init("group"), hasIcon: false)
            // 閉じていても中身があると分かるよう、数を添える（Workspace は除く）。
            let count = node === workspace ? 0 : Self.leafCount(node)
            if count > 0, let field = cell.textField {
                let text = NSMutableAttributedString(string: node.title)
                text.append(NSAttributedString(string: "  \(count)", attributes: [
                    .foregroundColor: NSColor.tertiaryLabelColor,
                    .font: field.font ?? NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                ]))
                field.attributedStringValue = text
            } else {
                cell.textField?.stringValue = node.title
            }
            return cell
        }
        let cell = outlineView.makeView(withIdentifier: .init("item"), owner: nil) as? SidebarCell
            ?? SidebarCell(identifier: .init("item"), hasIcon: true)
        cell.textField?.stringValue = node.title
        cell.textField?.font = .systemFont(ofSize: NSFont.systemFontSize)
        cell.textField?.textColor = node === cleanWorktreesNode ? .secondaryLabelColor : .labelColor
        cell.imageView?.image = AppIcons.image(symbol: Self.symbol(for: node))
        cell.imageView?.contentTintColor = node.isHead ? .controlAccentColor : .secondaryLabelColor
        // 今のブランチ（HEAD）は、塗った丸に枝の専用の形で示す（色だけだと、選んだ行や色の見分けにくい人には
        // 分からない。名前はほかの行と同じ色にして、選んだ行のアクセントカラーとぶつけない。GTK4 版と同じ）。
        cell.isCurrentBranch = node.isHead && node.item?.kind == .local
        cell.onLeadingMarkClick = nil
        var badge = node.badge ?? ""
        /// 右端のアイコン（SF Symbols の名前, ツールチップ）。
        var marks: [(String, String, NSColor)] = []
        // ほかの worktree が checkout している（git はここでは checkout させない）。ほかのブランチと同じ印（↑↓・
        // 取り込み済み・gone）の後ろに、メインの作業ツリーは ⌂、追加した worktree は ⑂（緑）を添える。worktree の名前は
        // 長いことが多いので、ツールチップに（ブランチ名を隠さない）。
        let other = node.item.flatMap { $0.kind == .local ? otherWorktree(using: $0.name) : nil }
        if let other, !other.main { cell.imageView?.contentTintColor = .systemGreen }
        if let item = node.item, item.kind == .local {
            if !item.gone {
                badge = [item.ahead > 0 ? "↑\(item.ahead)" : nil, item.behind > 0 ? "↓\(item.behind)" : nil]
                    .compactMap { $0 }.joined(separator: " ")
            }
            // 取り込み済み（既定のブランチの先端と同じ、作ったばかりのものは除く）と gone は、文字でなくアイコンで
            // （行の右端。意味はツールチップ）。
            // squash・rebase でマージされたプルリクエストのブランチも、取り込み済みと同じ印で（意味はツールチップ）。
            let pullRequest = branchFacts[item.name]?.pullRequest
            // ほかのブランチ（積んだ土台）に取り込み済みのものも、同じ印で（その土台の下に出る）。
            let mergedInto = branchFacts[item.name]?.mergedInto
            let merged = branchFacts[item.name].map { ($0.merged && !$0.atBase) || $0.pullRequest != nil || $0.mergedInto != nil } ?? false
                && !node.isHead && item.name != defaultBranchName
            let mergedTip = pullRequest.map { L("Merged by pull request #%ld", $0) }
                ?? L("Merged into %@", mergedInto ?? branchGroups?.base ?? "main")
            marks = [merged ? ("arrow.triangle.merge", mergedTip, .secondaryLabelColor) : nil,
                     item.gone ? ("icloud.slash", L("Its upstream %@ no longer exists on the remote", item.detail ?? ""), .secondaryLabelColor) : nil]
                .compactMap { $0 }
            // worktree が 2 つ以上なら、今のブランチ（書き込む先のもの）に ✎ を添える。
            if node.isHead, editingInfo != nil {
                badge = badge.isEmpty ? "✎" : "✎ " + badge
            }
            // お気に入りに出した積んだブランチは入れ子にならないので、↳ を右に添える（土台はツールチップ）。
            // サイドバーは狭いので、土台の名前は行に出さない（名前が隠れる）。
            if node.isPinned, node.stackedOn != nil {
                badge = badge.isEmpty ? "↳" : "↳ " + badge
            }
        }
        // タグは、署名の印と、リモートにない・違うタグがあるの印。
        let tagRemoteMark = node.item.flatMap { $0.kind == .tag ? tagMark($0.name) : nil }
        if let item = node.item, item.kind == .tag {
            marks = [tagSignatureMark(item.name), tagRemoteMark].compactMap { $0 }
        }
        let submodule = node.item.flatMap { $0.kind == .submodule ? submoduleStates[$0.name] : nil }
        if let submodule {
            marks = submoduleMarks(submodule)
            if !submodule.initialized { cell.textField?.textColor = .secondaryLabelColor }
        }
        // リポジトリの形の印は添え物なので、名前が切れるほど狭ければ出さない（ツールチップには残す）。
        let optionalMarks = formMarks(node)
        let requiredMarks = marks
        marks += optionalMarks
        if node === cleanWorktreesNode { badge = "\(node.children.count)" }
        if let w = node.worktree {
            badge = w.prunable != nil ? L("missing") : w.locked != nil ? L("locked")
                : (worktreeChanges[WorktreeInfo.canonical(w.path)]).flatMap { $0 > 0 ? "\($0)" : nil } ?? ""
        }
        cell.badge.textColor = .secondaryLabelColor
        if let other {
            // worktree の印だけ色を変えるので、いつも飾った文字で出す。
            let mark = NSAttributedString(string: other.main ? "⌂" : "⑂", attributes: [
                .font: cell.badge.font ?? .systemFont(ofSize: NSFont.smallSystemFontSize),
                .foregroundColor: other.main ? NSColor.secondaryLabelColor : NSColor.systemGreen,
            ])
            func withMark(_ text: NSAttributedString) -> NSAttributedString {
                let result = NSMutableAttributedString(attributedString: text)
                if result.length > 0 { result.append(NSAttributedString(string: " ")) }
                result.append(mark)
                return result
            }
            cell.setBadge(full: withMark(badgeText(marks, badge, font: cell.badge.font)),
                          compact: optionalMarks.isEmpty ? nil : withMark(badgeText(requiredMarks, badge, font: cell.badge.font)),
                          plain: "")
        } else {
            cell.setBadge(full: marks.isEmpty ? nil : badgeText(marks, badge, font: cell.badge.font),
                          compact: optionalMarks.isEmpty ? nil : badgeText(requiredMarks, badge, font: cell.badge.font),
                          plain: badge)
        }
        // worktree の行はフォルダの名前だけなので、右端に ⓘ を添え、押すと詳細（ブランチ・パスなど）の吹き出し。
        if node.worktree != nil {
            let text = NSMutableAttributedString(attributedString: badgeText([], badge, font: cell.badge.font))
            if text.length > 0 { text.append(NSAttributedString(string: " ")) }
            text.append(badgeText([("info.circle", "", .tertiaryLabelColor)], "", font: cell.badge.font))
            cell.setBadge(full: text, compact: nil, plain: badge)
        }
        cell.toolTip = node === cleanWorktreesNode ? L("Worktrees with no changes (click to show)")
            : node.branchGroup.flatMap(Self.branchGroupHelp)
            ?? node.stackedOn.map { parent in
                node.item.flatMap { branchFacts[$0.name]?.mergedInto } == parent
                    ? L("Merged into %@", parent) : L("Built on %@ (its commits are on top of that branch)", parent)
            }
            ?? node.item?.detail
        if let subtree = node.subtree {
            cell.toolTip = [subtree.url.map { [$0, subtree.ref].compactMap { $0 }.joined(separator: " ") },
                            subtree.squashed ? L("Squashed when last pulled") : nil]
                .compactMap { $0 }.joined(separator: "\n")
        }
        if let submodule {
            cell.toolTip = [submodule.url, submodule.branch.map { L("Follows %@", $0) }].compactMap { $0 }.joined(separator: "\n")
        }
        // 右端のアイコンの意味は、ツールチップの先頭に（上流の名前はその後ろに残す）。右端に何か出ているローカル
        // ブランチは、押すと詳細の吹き出し。
        cell.onBadgeClick = nil
        if let other {
            cell.toolTip = ([L("Checked out in the worktree “%@” (%@)", other.name, other.path)] + [cell.toolTip].compactMap { $0 })
                .joined(separator: "\n")
        }
        if !marks.isEmpty {
            cell.toolTip = (marks.map(\.1) + [cell.toolTip].compactMap { $0 }).joined(separator: "\n")
        }
        if let item = node.item, item.kind == .local, !marks.isEmpty || !badge.isEmpty || other != nil {
            let editing = node.isHead && editingInfo != nil
            cell.onBadgeClick = { [weak self, weak cell] in
                guard let self, let cell else { return }
                showBranchStatus(item, isHead: node.isHead, otherWorktree: other, editing: editing, from: cell.badge)
            }
        }
        // タグは、どのリモートにあるかをツールチップに（手元の ref からは分からないので、fetch のときに読んだもの）。
        if let item = node.item, item.kind == .tag {
            cell.toolTip = (marks.map(\.1) + remoteNames.map { tagStateText(item.name, on: $0) })
                .joined(separator: "\n")
            // 署名の印（左）を押すとコミットの署名と同じ吹き出し、リモートの印（右）を押すとリモートの様子。
            if tagSignatures[item.name]?.status != nil {
                // 印が 1 つだけなら、後ろの空白はない。
                let shown = cell.badge.attributedStringValue
                let icon = shown.attributedSubstring(from: NSRange(location: 0, length: min(2, shown.length)))
                cell.leadingMarkWidth = icon.size().width
                cell.onLeadingMarkClick = { [weak self, weak cell] in
                    guard let self, let cell else { return }
                    showTagSignature(item, from: cell.badge)
                }
            }
            if tagRemoteMark != nil {
                cell.onBadgeClick = { [weak self, weak cell] in
                    guard let self, let cell else { return }
                    showTagStatus(item, from: cell.badge)
                }
            }
        }
        if let w = node.worktree {
            cell.toolTip = [w.path, w.branch.map { L("Branch: %@", $0) } ?? L("detached HEAD"),
                            node.isHead ? L("Editing this worktree") : L("Click to edit this worktree"),
                            w.locked.map { $0.isEmpty ? L("Locked") : L("Locked: %@", $0) },
                            w.prunable.map { L("Its folder is gone (Prune removes it): %@", $0) }]
                .compactMap { $0 }.joined(separator: "\n")
            let editing = node.isHead
            cell.onBadgeClick = { [weak self, weak cell] in
                guard let self, let cell else { return }
                showWorktreeDetails(w, editing: editing, from: cell.badge)
            }
        }
        if let pr = node.pullRequest {
            let ci = switch pr.ci {
            case .passing: L("CI: passed")
            case .failing: L("CI: failed")
            case .pending: L("CI: running")
            case .none: L("No CI")
            }
            let review = switch pr.reviewDecision {
            case "APPROVED": L("Approved")
            case "CHANGES_REQUESTED": L("Changes requested")
            case "REVIEW_REQUIRED": L("Review required")
            default: ""
            }
            cell.toolTip = ["#\(pr.number) \(pr.title)", "\(pr.author.login) · \(pr.headRefName) → \(pr.baseRefName)",
                            [ci, review].filter { !$0.isEmpty }.joined(separator: " · ")].joined(separator: "\n")
            cell.badge.textColor = pr.ci == .failing ? .systemRed : pr.ci == .passing ? .systemGreen : .secondaryLabelColor
            // CI の印は押せる（History の行の印と同じ吹き出し）。
            if pr.ci != .none, pr.headRefOid != nil {
                cell.onBadgeClick = { [weak self, weak cell] in
                    guard let self, let cell else { return }
                    onClickPullRequestCI?(pr, cell.badge)
                }
            }
        }
        return cell
    }

    private static func symbol(for node: Node) -> String {
        if node.title == L("Conflicts"), node.page != nil { return "exclamationmark.triangle" }
        if let page = node.page {
            switch page {
            case .workingCopy: return "square.and.pencil"
            case .history: return "clock"
            case .stashes: return "tray.2"
            case .rangeDiff: return "arrow.left.arrow.right"
            case .reflog: return "clock.arrow.circlepath"
            case .settings: return "gearshape"
            }
        }
        if node.pullRequest != nil || node.isPullRequests { return "arrow.triangle.pull" }
        if node.isCleanWorktrees { return "amonhen.clean" }
        if let w = node.worktree { return node.isHead ? "pencil.circle" : w.main ? "house" : "arrow.triangle.branch" }
        if node.subtree != nil { return "square.stack.3d.down.right" }
        if node.remote != nil { return "network" }
        if node.isPinned { return "star.fill" }
        if node.stackedOn != nil { return "arrow.turn.down.right" }
        switch node.item?.kind {
        case .local?, .remote?: return "arrow.triangle.branch"
        case .tag?: return "tag"
        case .stash?: return "tray"
        case .submodule?: return "shippingbox"
        case nil: return "folder"
        }
    }

    // MARK: - ドラッグ＆ドロップ: merge・rebase・push

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> (any NSPasteboardWriting)? {
        guard let node = item as? Node, let ref = node.item, [.local, .remote, .tag].contains(ref.kind) else { return nil }
        let p = NSPasteboardItem()
        // 種類も渡す（ローカルブランチの名前にも / は入りうる）。
        p.setString("\(ref.kind == .local ? "local" : "other"):\(ref.name)", forType: .branchName)
        return p
    }

    func outlineView(
        _ outlineView: NSOutlineView, validateDrop info: any NSDraggingInfo, proposedItem item: Any?,
        proposedChildIndex index: Int
    ) -> NSDragOperation {
        guard let (isLocal, dragged) = draggedBranch(info), let node = item as? Node else { return [] }
        // お気に入りのブランチは、Branches の直下のお気に入りの間に落として並べ替える（絞り込み中は、名前順に
        // 平らに並べていてお気に入りの行がないので、並べ替えない）。
        if isLocal, filterWords.isEmpty, pinnedOrder.contains(dragged), node.title == "Branches", groups.contains(where: { $0 === node }),
           index != NSOutlineViewDropOnItemIndex, index <= pinnedOrder.count {
            return .move
        }
        // ブランチの上に落とす（間に落とすのではない）。
        outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
        if let ref = node.item, ref.kind == .local, ref.name != dragged { return .move }
        // push できるのはローカルブランチだけ。
        if isLocal, node.remote != nil || node.item?.kind == .remote { return .copy }
        return []
    }

    func outlineView(
        _ outlineView: NSOutlineView, acceptDrop info: any NSDraggingInfo, item: Any?, childIndex index: Int
    ) -> Bool {
        guard let actions, let (isLocal, dragged) = draggedBranch(info), let node = item as? Node else { return false }
        if isLocal, filterWords.isEmpty, index != NSOutlineViewDropOnItemIndex, let from = pinnedOrder.firstIndex(of: dragged) {
            var order = pinnedOrder
            order.remove(at: from)
            order.insert(dragged, at: min(index > from ? index - 1 : index, order.count))
            if order != pinnedOrder { savePinnedOrder(order) }
            return true
        }
        let menu = NSMenu()
        func add(_ title: String, _ action: @escaping () -> Void) {
            menu.addItem(ClosureMenuItem(title: title, action: action))
        }
        if let ref = node.item, ref.kind == .local {
            let target = ref.name
            // 落とした先が今のブランチでなければ、先にチェックアウトする。
            let checkout: [[String: Any]] = target == headBranch ? [] : [["op": "checkout", "branch": target]]
            if let other = otherWorktree(using: target) {
                // ほかの worktree が checkout しているブランチは、ここでは checkout できず、fast-forward でも動かせない
                // （その作業ツリーとずれる）。その worktree で行う。
                add(L("Open the Worktree of %@ to Merge or Rebase", target)) { [weak self] in self?.onSelectWorktree?(other.path) }
            } else {
                // checkout していなくても、fast-forward で済むならブランチだけ進める。
                add(Titles.merge(dragged, into: target)) {
                    actions.integrateWithConfirmation(L("Merge %@ into %@?", dragged, target), ok: "Merge", ours: target,
                                                      theirs: [dragged], commands: [["op": "mergeInto", "target": target, "rev": dragged]])
                }
                add(Titles.rebase(target, onto: dragged)) {
                    actions.integrateWithConfirmation(L("Rebase %@ onto %@?", target, dragged), ok: "Rebase", ours: target,
                                                      theirs: [dragged], estimate: true,
                                                      commands: checkout + [["op": "rebase", "onto": dragged]])
                }
            }
        } else if isLocal, let remote = node.remote ?? node.item.map({ String($0.name.split(separator: "/")[0]) }) {
            let remoteBranch = node.item.map { String($0.name.dropFirst(remote.count + 1)) } ?? dragged
            add(Titles.push(dragged, to: "\(remote)/\(remoteBranch)")) {
                actions.pushWithConfirmation(branch: dragged, remote: remote, remoteBranch: remoteBranch, force: false,
                                             setUpstream: node.item == nil)
            }
            add(Titles.forcePush(dragged, to: "\(remote)/\(remoteBranch)")) {
                actions.pushWithConfirmation(branch: dragged, remote: remote, remoteBranch: remoteBranch, force: true,
                                             setUpstream: false)
            }
        }
        guard !menu.items.isEmpty else { return false }
        menu.addItem(.separator())
        menu.addItem(withTitle: L("Cancel"), action: nil, keyEquivalent: "")
        menu.popUp(positioning: nil, at: outlineView.convert(info.draggingLocation, from: nil), in: outlineView)
        return true
    }

    /// ドラッグしているブランチ（ローカルか, 名前）。
    private func draggedBranch(_ info: any NSDraggingInfo) -> (Bool, String)? {
        guard let value = info.draggingPasteboard.string(forType: .branchName),
              let colon = value.firstIndex(of: ":") else { return nil }
        return (value[..<colon] == "local", String(value[value.index(after: colon)...]))
    }

    // MARK: - 右クリックメニュー

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func copy(_ text: String) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
        let clicked = outline.item(atRow: outline.clickedRow) as? Node
        // Finder・ターミナル・エディタ（この Mac にある worktree だけ。SSH 先・daemon 越しなら開けない）。
        func addOpenItems(_ path: String) {
            guard worktreesAreLocal else { return }
            menu.addItem(ClosureMenuItem(title: L("Show in Finder")) { [weak self] in self?.onWorktreeAction?(path, .reveal) })
            menu.addItem(ClosureMenuItem(title: L("Open in Terminal")) { [weak self] in self?.onWorktreeAction?(path, .terminal) })
            let editor = ClosureMenuItem(title: L("Open in Editor")) { [weak self] in self?.onWorktreeAction?(path, .editor) }
            editor.toolTip = ExternalEditor.toolTip
            menu.addItem(editor)
        }
        if let w = clicked?.worktree {
            let path = w.path
            menu.addItem(ClosureMenuItem(title: Titles.copyPath) { copy(path) })
            if w.prunable == nil {
                menu.addItem(.separator())
                // 今編集している worktree なら、切り替える先がない。
                if editingWorktree.map(WorktreeInfo.canonical) != WorktreeInfo.canonical(path) {
                    menu.addItem(ClosureMenuItem(title: L("Switch to This Worktree")) { [weak self] in self?.onSelectWorktree?(path) })
                }
                if worktreesAreLocal {
                    menu.addItem(ClosureMenuItem(title: L("Open in New Window")) { [weak self] in self?.onWorktreeAction?(path, .newWindow) })
                }
                addOpenItems(path)
            }
            if !w.main {
                menu.addItem(.separator())
                if w.prunable != nil {
                    // フォルダを手で移したなら、つながりを直せる（git worktree repair）。
                    menu.addItem(ClosureMenuItem(title: L("Locate Moved Folder…")) { [weak self] in self?.onWorktreeAction?(path, .locate) })
                    menu.addItem(ClosureMenuItem(title: L("Prune Worktrees")) { [weak self] in self?.onWorktreeAction?(path, .prune) })
                } else {
                    // ロックしていると、git は prune・remove・move で消したり移したりしない。
                    if w.locked != nil {
                        menu.addItem(ClosureMenuItem(title: L("Unlock")) { [weak self] in self?.onWorktreeAction?(path, .unlock) })
                    } else {
                        menu.addItem(ClosureMenuItem(title: L("Lock…")) { [weak self] in self?.onWorktreeAction?(path, .lock) })
                        menu.addItem(ClosureMenuItem(title: L("Move…")) { [weak self] in self?.onWorktreeAction?(path, .move) })
                    }
                    menu.addItem(.separator())
                    // ロックを外さずに消せるように見せない（シートでロックの理由を見せて、外してから消す）。
                    let remove = w.locked != nil ? L("Unlock and Remove Worktree…") : L("Remove Worktree…")
                    menu.addItem(ClosureMenuItem(title: remove) { [weak self] in self?.onWorktreeAction?(path, .remove) })
                }
            }
            return
        }
        if let pr = clicked?.pullRequest {
            menu.addItem(ClosureMenuItem(title: Titles.copyBranchName) { copy(pr.headRefName) })
            menu.addItem(ClosureMenuItem(title: L("Copy URL")) { copy(pr.url) })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: "Checkout #\(pr.number)…") { [weak self] in self?.onCheckoutPullRequest?(pr) })
            menu.addItem(ClosureMenuItem(title: L("Open in Browser")) {
                if let url = URL(string: pr.url) { NSWorkspace.shared.open(url) }
            })
            return
        }
        // Workspace の行。
        if let clicked, clicked.page == .workingCopy, let path = editingWorktree {
            menu.addItem(ClosureMenuItem(title: Titles.copyPath) { copy(path) })
            menu.addItem(.separator())
            addOpenItems(path)
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: L("Stash Changes…")) { [weak self] in self?.actions?.stash() })
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem(title: L("New Worktree…")) { [weak self] in self?.onNewWorktree?("HEAD", false) })
            if worktrees.contains(where: { $0.prunable != nil }) {
                menu.addItem(ClosureMenuItem(title: L("Prune Worktrees")) { [weak self] in self?.onWorktreeAction?(path, .prune) })
            }
            return
        }
        if let clicked, clicked.isPullRequests {
            menu.addItem(ClosureMenuItem(title: L("Reload")) { [weak self] in self?.onPullRequestsAction?(.reload) })
            menu.addItem(ClosureMenuItem(title: L("Open in Browser")) { [weak self] in self?.onPullRequestsAction?(.openList) })
            return
        }
        // Remotes の組とその下のリモート（docs/ux.md の 4.5 のリモート: 設定のページと同じ操作をここにも）。
        if let actions, let node = clicked, node.item == nil, node.worktree == nil {
            // 見出しそのもの（`Remotes/x` のようなブランチのフォルダは、同じ名前でも見出しではない）。
            let isGroup = groups.contains { $0 === node }
            if let remote = node.remote {
                menu.addItem(ClosureMenuItem(title: L("Copy URL")) { [weak self] in self?.onRemoteAction?(remote, .copyURL) })
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem(title: "Fetch \(remote)") { actions.fetch(remote: remote) })
                // 名前も URL も同じシートで変える（設定のリモートの行と同じ 1 項目）。
                menu.addItem(ClosureMenuItem(title: L("Edit…")) { [weak self] in self?.onRemoteAction?(remote, .edit) })
                menu.addItem(ClosureMenuItem(title: "Prune…") { [weak self] in
                    // Prune もリモートと話す（消えたブランチを読む）ので、先に聞く。
                    self?.confirmDestructive(
                        L("Prune %@?", remote),
                        message: L("Removes the remote-tracking branches whose branches are gone from %@ (git remote prune).", remote)
                            + sentenceGap + Actions.cantUndo,
                        ok: "Prune"
                    ) {
                        actions.perform(["op": "changeRemote", "change": ["kind": "prune", "name": remote]])
                    }
                })
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem(title: L("Remove…")) { [weak self] in self?.onRemoteAction?(remote, .remove) })
                return
            }
            if isGroup, node.title == "Remotes" {
                menu.addItem(ClosureMenuItem(title: L("Fetch All Remotes")) { actions.fetch() })
                menu.addItem(ClosureMenuItem(title: L("Add Remote…")) { [weak self] in self?.onRemoteAction?(nil, .add) })
                return
            }
            if let subtree = node.subtree {
                let dir = subtree.dir
                menu.addItem(ClosureMenuItem(title: Titles.copyPath) { copy(dir) })
                if let url = subtree.url {
                    menu.addItem(ClosureMenuItem(title: L("Copy URL")) { copy(url) })
                }
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem(title: "Pull…") { [weak self] in self?.onSubtreeAction?(dir, .pull) })
                menu.addItem(ClosureMenuItem(title: "Push…") { [weak self] in self?.onSubtreeAction?(dir, .push) })
                menu.addItem(ClosureMenuItem(title: "Split…") { [weak self] in self?.onSubtreeAction?(dir, .split) })
                return
            }
            if isGroup, node.title == "Branches", node.branchGroup == nil {
                menu.addItem(ClosureMenuItem(title: L("New Branch…")) { actions.newBranch(at: "HEAD") })
                menu.addItem(ClosureMenuItem(title: L("Clean Up Branches…")) { [weak self] in self?.onCleanUpBranches?() })
                return
            }
            if isGroup, node.title == "Tags" {
                menu.addItem(ClosureMenuItem(title: L("New Tag…")) { actions.newTag(at: "HEAD") })
                return
            }
            if isGroup, node.title == "Subtrees" {
                menu.addItem(ClosureMenuItem(title: L("Add Subtree…")) { [weak self] in self?.onSubtreeAction?(nil, .add) })
                return
            }
            if isGroup, node.title == "Submodules" {
                menu.addItem(ClosureMenuItem(title: L("Update All")) { actions.perform(["op": "updateSubmodules", "paths": [String]()]) })
                menu.addItem(ClosureMenuItem(title: L("Update with Options…")) { [weak self] in self?.onSubmoduleAction?(nil, .update) })
                menu.addItem(ClosureMenuItem(title: L("Sync URLs")) { [weak self] in self?.onSubmoduleAction?(nil, .sync) })
                menu.addItem(ClosureMenuItem(title: L("Run in Each Submodule…")) { [weak self] in self?.onSubmoduleAction?(nil, .foreach) })
                menu.addItem(.separator())
                menu.addItem(ClosureMenuItem(title: L("Add Submodule…")) { [weak self] in self?.onSubmoduleAction?(nil, .add) })
                return
            }
            // ブランチのフォルダ（feature/ や Inactive・Archived）: 中をまとめて開く・たたむ。
            if !isGroup, !node.children.isEmpty {
                menu.addItem(ClosureMenuItem(title: L("Expand All")) { [weak self] in self?.outline.expandItem(node, expandChildren: true) })
                menu.addItem(ClosureMenuItem(title: L("Collapse All")) { [weak self] in self?.outline.collapseItem(node, collapseChildren: true) })
                return
            }
        }
        guard let actions, let node = outline.item(atRow: outline.clickedRow) as? Node, let item = node.item else { return }
        let name = item.name
        func add(_ title: String, _ action: @escaping () -> Void) {
            menu.addItem(ClosureMenuItem(title: title, action: action))
        }
        // 複数選んだ行の上で開いたら、選んだものをまとめて扱う（名前をコピー。ローカルブランチだけなら、まとめて
        // お気に入り・アーカイブ・削除も）。
        let selected = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Node)?.item }
        if selected.count > 1, outline.selectedRowIndexes.contains(outline.clickedRow) {
            let names = selected.map(\.name)
            add(L("Copy %ld Names", names.count)) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(names.joined(separator: "\n"), forType: .string)
            }
            // 今のブランチ以外を、選んだ順（上から）に 1 つのコミットで merge する（octopus）。
            let sources: [MergeSource] = selected.compactMap { item in
                switch item.kind {
                case .local where item.name != headBranch: MergeSource(rev: item.name, kind: .branch)
                case .remote: MergeSource(rev: item.name, kind: .remoteBranch)
                case .tag: MergeSource(rev: item.name, kind: .tag)
                default: nil
                }
            }
            if sources.count > 1 {
                let current = headBranch
                add(L("Merge %ld into %@…", sources.count, current ?? "HEAD")) {
                    actions.mergeSeveralWithConfirmation(sources, into: current)
                }
            }
            // ブランチ・タグだけなら、まとめて bundle に。
            let refs = selected.compactMap(Self.fullRef)
            if refs.count == selected.count {
                add(L("Save %ld as Bundle…", refs.count)) {
                    actions.saveBundle(refs: refs, names: selected.map(\.name), label: selected[0].name)
                }
            }
            let locals = selected.filter { $0.kind == .local }.map(\.name)
            if locals.count == selected.count {
                menu.addItem(.separator())
                // お気に入りは、全部入っていれば外す、そうでなければ（まだのものを）入れる。
                let allPinned = locals.allSatisfy { pinnedOrder.contains($0) }
                add(allPinned ? L("Remove %ld from Favorites", locals.count) : L("Add %ld to Favorites", locals.count)) { [weak self] in
                    guard let self else { return }
                    if allPinned {
                        savePinnedOrder(pinnedOrder.filter { !locals.contains($0) })
                        actions.perform(sequence: locals.map {
                            ["op": "configSet", "key": "branch.\($0).amonhenPinned", "value": NSNull()]
                        })
                    } else {
                        savePinnedOrder(pinnedOrder + locals.filter { !pinnedOrder.contains($0) })
                    }
                }
                let allArchived = locals.allSatisfy { branchFacts[$0]?.archived == true }
                add(allArchived ? L("Unarchive %ld Branches", locals.count) : L("Archive %ld Branches", locals.count)) {
                    actions.perform(sequence: locals.map {
                        ["op": "configSet", "key": "branch.\($0).amonhenArchived", "value": allArchived ? NSNull() : "true"]
                    })
                }
                // 上流より先にだけあるブランチは、まとめて上流へ Push する（1 つの確認で、名前と数を並べる）。
                let items = selected.filter { $0.kind == .local }
                if items.allSatisfy({ $0.detail != nil && $0.ahead > 0 && $0.behind == 0 && RepositoryWindow.isPublished($0) }) {
                    add(L("Push %ld Branches…", items.count)) { [weak self] in self?.confirmPushBranches(items, actions: actions) }
                }
                // 今のブランチと、ほかの worktree が checkout しているブランチは消せない（git が断る）。
                if locals.allSatisfy({ $0 != headBranch && otherWorktree(using: $0) == nil }) {
                    add(L("Delete %ld Branches…", locals.count)) { actions.deleteBranchesWithConfirmation(locals) }
                }
            }
            let tags = selected.filter { $0.kind == .tag }.map(\.name)
            if tags.count == selected.count {
                menu.addItem(.separator())
                addTagItems(tags, to: menu, actions: actions)
            }
            return
        }
        if item.kind == .stash { return }
        if item.kind == .submodule {
            let url = submoduleStates[name]?.url
            add(Titles.copyPath) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(name, forType: .string)
            }
            if let url {
                add(L("Copy URL")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url, forType: .string)
                }
            }
            menu.addItem(.separator())
            // Update は git の既定（記録したコミット、中の submodule には入らない）。Update with Options… で
            // 変えられる（見出しのメニューと同じ文言）。
            add(L("Update %@", name)) { actions.perform(["op": "updateSubmodules", "paths": [name]]) }
            add(L("Update with Options…")) { [weak self] in self?.onSubmoduleAction?(name, .update) }
            if submoduleStates[name]?.initialized != false {
                add(L("Open in New Window")) { [weak self] in self?.onOpenSubmodule?(name) }
            }
            menu.addItem(.separator())
            add(L("Edit URL…")) { [weak self] in self?.onSubmoduleAction?(name, .setURL) }
            add(L("Branch to Follow…")) { [weak self] in self?.onSubmoduleAction?(name, .setBranch) }
            // 自分のフォルダにリポジトリのデータを持っていれば（手で clone して足したなど）、.git/modules に移せる。
            if submoduleStates[name]?.ownGitDir == true {
                add(L("Move Repository Data into .git/modules")) { [weak self] in self?.onSubmoduleAction?(name, .absorb) }
            }
            menu.addItem(.separator())
            add(L("Remove…")) { [weak self] in self?.onSubmoduleAction?(name, .remove) }
            return
        }
        let current = headBranch ?? "HEAD"
        // コミットを指す ref の ID（16 進。Reset と detached の Checkout に渡す）。
        let hex = item.target.map { $0.map { String(format: "%02x", $0) }.joined() }
        // docs/ux.md の並び（コピー・移る・今のブランチに・上流と・新規・書き出す・管理・消す）。ブランチ・リモートブランチ・
        // タグで同じ形にし、git でできないものだけを出さない。よく使うものは見出しを付けて上に、あまり使わないものは
        // サブメニューに。
        let copyTitle = switch item.kind {
        case .local, .remote: Titles.copyBranchName
        case .tag: Titles.copyTagName
        default: L("Copy Name")
        }
        add(copyTitle) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(name, forType: .string)
        }
        // ローカルブランチ `branch` へ移る項目。ほかの worktree が checkout しているブランチは checkout できない（git が
        // 断る）ので、その worktree を開く。その worktree のフォルダがなければ開けないので、移ったフォルダを探す。
        func addCheckout(_ branch: String) {
            guard branch != headBranch else { return }
            if let other = otherWorktree(using: branch) {
                if other.prunable != nil {
                    add(L("Locate Moved Folder of Worktree %@…", other.name)) { [weak self] in
                        self?.onWorktreeAction?(other.path, .locate)
                    }
                } else {
                    add(L("Open Worktree %@", other.name)) { [weak self] in self?.onSelectWorktree?(other.path) }
                }
            } else {
                add(Titles.checkout(branch)) { actions.checkoutWithConfirmation(.branch(branch)) }
            }
        }
        // サブメニュー（見出しの下に字下げなしで入れる）。
        func submenu(_ title: String, _ build: (NSMenu) -> Void) {
            let sub = NSMenu(title: title)
            build(sub)
            guard !sub.items.isEmpty else { return }
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = sub
            menu.addItem(item)
        }
        func addTo(_ sub: NSMenu, _ title: String, _ action: @escaping () -> Void) {
            sub.addItem(ClosureMenuItem(title: title, action: action))
        }
        // 移る。
        let movable: Bool
        switch item.kind {
        case .local:
            movable = name != headBranch
        case .remote:
            // 同じ名前のローカルブランチが今のブランチなら、移る先がない。
            movable = localBranch(of: name).map { $0 != headBranch } ?? true
        default:
            movable = item.kind == .tag
        }
        if movable {
            menu.addItem(.separator())
            switch item.kind {
            case .local:
                addCheckout(name)
            case .remote:
                // 同じ名前のローカルブランチがあれば作れない（git が断る）ので、そのブランチへ移る。
                if let local = localBranch(of: name) {
                    addCheckout(local)
                } else {
                    add(Titles.checkout(name)) { actions.checkoutWithConfirmation(.track(name)) }
                }
            default:
                // タグは detached HEAD で（シートでそう断る）。
                if let hex { add(Titles.checkout(name)) { actions.checkoutWithConfirmation(.detach(hex, name: name)) } }
            }
        }
        // 今のブランチに: この ref で今のブランチを書き換える。
        if item.kind != .local || name != headBranch {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: L("Current Branch (%@)", current)))
            add(Titles.merge(name, into: current)) { actions.mergeWithConfirmation(name, into: current) }
            add(Titles.rebase(current, onto: name)) { actions.rebaseWithConfirmation(current, onto: name) }
            if let hex { add(Titles.reset(current, to: name)) { actions.reset(to: hex, label: name) } }
        }
        // この ref を今のブランチで書き換える（ローカルブランチだけ。checkout していなくても、ドラッグと同じく
        // fast-forward で済めばブランチだけ進め、そうでなければ先に checkout する）。
        if item.kind == .local, name != headBranch, let head = headBranch {
            submenu(L("Rewrite %@", name)) { sub in
                if let other = otherWorktree(using: name) {
                    addTo(sub, L("Open the Worktree of %@ to Merge or Rebase", name)) { [weak self] in
                        if other.prunable != nil { self?.onWorktreeAction?(other.path, .locate) } else { self?.onSelectWorktree?(other.path) }
                    }
                    return
                }
                addTo(sub, Titles.merge(head, into: name)) {
                    actions.integrateWithConfirmation(L("Merge %@ into %@?", head, name), ok: "Merge", ours: name,
                                                      theirs: [head], commands: [["op": "mergeInto", "target": name, "rev": head]])
                }
                addTo(sub, Titles.rebase(name, onto: head)) {
                    actions.integrateWithConfirmation(L("Rebase %@ onto %@?", name, head), ok: "Rebase", ours: name,
                                                      theirs: [head], estimate: true,
                                                      commands: [["op": "checkout", "branch": name], ["op": "rebase", "onto": head]])
                }
            }
        }
        // 上流と（ローカルブランチ）。Pull と Push はどのブランチでも同じシート。上流がなければ Publish。
        if item.kind == .local {
            menu.addItem(.separator())
            menu.addItem(.sectionHeader(title: L("Upstream")))
            if let upstream = item.detail, RepositoryWindow.isPublished(item) {
                // ほかの worktree が checkout しているブランチは、ここでは動かせない（その作業ツリーとずれる）。上の
                // Open Worktree から。
                if item.behind > 0, otherWorktree(using: name) == nil {
                    add(L("Pull %@ from %@…", name, upstream)) { actions.pullBranchWithConfirmation(name) }
                }
                if item.ahead > 0 {
                    add(Titles.push(name, to: upstream)) { actions.pushWithConfirmation(branch: name) }
                }
            } else if !remoteNames.isEmpty {
                // リモートがなければ Publish の先がないので出さない（docs/ux.md: することがないものはダイアログにしない）。
                add(L("Publish %@…", name)) { actions.publishWithConfirmation(branch: name) }
            }
            if !remoteNames.isEmpty {
                add(L("Set Upstream of %@…", name)) { [weak self] in self?.onSetUpstream?(name) }
            }
            // プルリクエスト: 既定のブランチ以外から（fork なら既定のブランチからも）。開いているものがあれば作らずに
            // それを開く。
            if canCreatePullRequest(from: name) {
                if let pr = openPullRequest(for: name) {
                    add(L("Open Pull Request #%ld", pr.number)) { if let url = URL(string: pr.url) { NSWorkspace.shared.open(url) } }
                } else {
                    add(L("Create Pull Request…")) { [weak self] in self?.onCreatePullRequest?(name) }
                }
            }
        }
        menu.addItem(.separator())
        // 新規。
        submenu(L("New")) { sub in
            addTo(sub, Titles.newBranch(from: name)) { actions.newBranch(at: name) }
            if item.kind != .tag { addTo(sub, Titles.newTag(at: name)) { actions.newTag(at: name) } }
            // worktree: checkout していないローカルブランチはそのまま、それ以外は新しいブランチを作って。
            if item.kind != .local || (name != headBranch && otherWorktree(using: name) == nil) {
                addTo(sub, L("New Worktree from %@…", name)) { [weak self] in self?.onNewWorktree?(name, item.kind == .local) }
            }
        }
        // 書き出す。
        if let ref = Self.fullRef(item) {
            submenu(L("Export")) { sub in
                addTo(sub, L("Export Archive…")) { actions.exportArchive(rev: ref, label: name) }
                addTo(sub, L("Save as Bundle…")) { actions.saveBundle(refs: [ref], names: [name], label: name) }
            }
        }
        switch item.kind {
        case .local:
            // 管理。お気に入りとアーカイブは git の設定に書く（ブランチを消せば一緒に消え、名前を変えればついていく）。
            menu.addItem(.separator())
            add(L("Compare with Previous Version")) { [weak self] in self?.onCompareWithPrevious?(name) }
            let pinned = pinnedOrder.contains(name)
            add(pinned ? L("Remove from Favorites") : L("Add to Favorites")) { [weak self] in
                guard let self else { return }
                savePinnedOrder(pinned ? pinnedOrder.filter { $0 != name } : pinnedOrder + [name])
                if pinned { actions.perform(["op": "configSet", "key": "branch.\(name).amonhenPinned", "value": NSNull()]) }
            }
            let archived = branchGroups?.branches.first { $0.name == name }?.archived ?? false
            add(archived ? L("Unarchive") : L("Archive")) {
                actions.perform(["op": "configSet", "key": "branch.\(name).amonhenArchived",
                                 "value": archived ? NSNull() : "true"])
            }
            add(L("Rename…")) { actions.renameBranch(name) }
            // ほかの worktree が checkout しているブランチは、git が消すのを断る（まとめて消すときと同じ）。
            if name != headBranch, otherWorktree(using: name) == nil {
                menu.addItem(.separator())
                add(L("Delete %@…", name)) { actions.deleteBranchWithConfirmation(item) }
            }
        case .tag:
            menu.addItem(.separator())
            addTagItems([name], to: menu, actions: actions)
        case .remote:
            // リモートからブランチを消す（みんなから消え、戻せない）。見せたときのコミットのときだけ消す。
            if let remote = remoteNames.filter({ name.hasPrefix($0 + "/") }).max(by: { $0.count < $1.count }) {
                let branch = String(name.dropFirst(remote.count + 1))
                menu.addItem(.separator())
                add(L("Delete %@ from %@…", branch, remote)) { [weak self] in
                    self?.confirmDestructive(
                        L("Delete %@ from %@?", branch, remote),
                        message: L("Everyone who fetches from %@ loses it; your branches stay.", remote) + sentenceGap + Actions.cantUndo
                    ) {
                        var command: [String: Any] = ["op": "deleteRemoteBranch", "remote": remote, "branch": branch]
                        if let hex { command["expect"] = hex }
                        actions.perform(command)
                    }
                }
            }
        case .stash, .submodule:
            break
        }
    }

    /// bundle に入れる、行の ref の名前（ブランチ・リモートブランチ・タグ）。ほかの行は nil。
    nonisolated static func fullRef(_ item: RefItem) -> String? {
        switch item.kind {
        case .local: "refs/heads/\(item.name)"
        case .remote: "refs/remotes/\(item.name)"
        case .tag: "refs/tags/\(item.name)"
        default: nil
        }
    }

    /// タグの push と削除。fetch のときに読んだリモートの様子に合わせて、まだないリモートにだけ Push、同じ名前の別の
    /// タグがあるリモートには Replace（置き換え）、あるリモートにだけ「… から削除」を出す。まだ読んでいないリモートには
    /// 全部出し、そう断る。手元の削除は Undo できる。リモートでの置き換え・削除は戻せない（もう一度 push する
    /// しかない）ので、名前を並べて確かめる。
    private func addTagItems(_ names: [String], to menu: NSMenu, actions: Actions) {
        let list = { (names: [String]) in names.joined(separator: "\n") + "\n\n" }
        func add(_ title: String, _ action: @escaping () -> Void) {
            menu.addItem(ClosureMenuItem(title: title, action: action))
        }
        var pushes: [(String, [String])] = []
        var replaces: [(String, [String])] = []
        var deletes: [(String, [String])] = []
        for remote in remoteNames {
            let checked = tagRemotes?.checked(remote) != nil
            let state = { (name: String) in self.tagRemotes?.state(of: name, on: remote) }
            let toPush = checked ? names.filter { state($0) == .missing } : names
            let toReplace = checked ? names.filter { state($0) == .different } : []
            let onRemote = checked ? names.filter { state($0) != .missing } : names
            if !toPush.isEmpty { pushes.append((remote, toPush)) }
            if !toReplace.isEmpty { replaces.append((remote, toReplace)) }
            if !onRemote.isEmpty { deletes.append((remote, onRemote)) }
        }
        for (remote, tags) in pushes {
            add(tags.count == 1 ? Titles.push(tags[0], to: remote) : L("Push %ld Tags to %@…", tags.count, remote)) { [weak self] in
                self?.confirmPushTags(tags, to: remote)
            }
        }
        for (remote, tags) in replaces {
            add(tags.count == 1 ? L("Replace %@ on %@…", tags[0], remote) : L("Replace %ld Tags on %@…", tags.count, remote)) { [weak self] in
                self?.confirmReplace(tags, on: remote, actions: actions)
            }
        }
        if !pushes.isEmpty || !replaces.isEmpty { menu.addItem(.separator()) }
        add(names.count == 1 ? L("Delete %@…", names[0]) : L("Delete %ld Tags…", names.count)) { [weak self] in
            self?.confirmDestructive(
                names.count == 1 ? L("Delete tag %@?", names[0]) : L("Delete %ld tags?", names.count),
                message: list(names) + L("The remotes keep theirs.") + sentenceGap + Actions.canUndo, destructive: false
            ) {
                actions.perform(sequence: names.map { ["op": "deleteTag", "name": $0] })
            }
        }
        for (remote, tags) in deletes {
            let unchecked = tagRemotes?.checked(remote) == nil
            add(tags.count == 1 ? L("Delete %@ from %@…", tags[0], remote) : L("Delete %ld Tags from %@…", tags.count, remote)) { [weak self] in
                self?.confirmDestructive(
                    tags.count == 1 ? L("Delete %@ from %@?", tags[0], remote) : L("Delete %ld tags from %@?", tags.count, remote),
                    message: list(tags) + L("Everyone who fetches from %@ loses them; yours stay.", remote) + sentenceGap + Actions.cantUndo
                        + (unchecked ? sentenceGap + L("Whether %@ has them hasn’t been checked yet (Fetch reads it).", remote) : "")
                ) {
                    actions.perform(["op": "pushTags", "remote": remote, "names": tags, "delete": true])
                }
            }
        }
    }

    /// ブランチをまとめてそれぞれの上流へ送る前に確かめる（送ったものは Undo では戻せない）。
    private func confirmPushBranches(_ items: [RefItem], actions: Actions) {
        let lines = items.map { L("%@ → %@ (%@)", $0.name, $0.detail ?? "", L("%ld commits", $0.ahead)) }
        confirmDestructive(
            L("Push %ld branches?", items.count),
            message: lines.joined(separator: "\n") + "\n\n" + Actions.cantUndo,
            ok: "Push", destructive: false
        ) {
            actions.perform(sequence: items.compactMap { item in
                guard let upstream = item.detail, let slash = upstream.firstIndex(of: "/") else { return nil }
                return ["op": "push", "remote": String(upstream[..<slash]), "branch": item.name,
                        "remoteBranch": String(upstream[upstream.index(after: slash)...]), "force": false, "setUpstream": false]
            })
        }
    }

    /// タグをリモートへ送る前に確かめる（リモートと話す操作は先に聞く。送ったものは Undo では戻せない）。
    private func confirmPushTags(_ tags: [String], to remote: String) {
        confirmDestructive(
            tags.count == 1 ? L("Push %@ to %@?", tags[0], remote) : L("Push %ld tags to %@?", tags.count, remote),
            message: tags.joined(separator: "\n") + "\n\n"
                + L("Everyone who fetches from %@ gets them.", remote) + sentenceGap + Actions.cantUndo,
            ok: "Push"
        ) { [weak self] in
            self?.actions?.perform(["op": "pushTags", "remote": remote, "names": tags])
        }
    }

    /// リモートにある同じ名前の別のタグを、手元のもので置き換える前に確かめる。
    private func confirmReplace(_ tags: [String], on remote: String, actions: Actions) {
        confirmDestructive(
            tags.count == 1 ? L("Replace %@ on %@?", tags[0], remote) : L("Replace %ld tags on %@?", tags.count, remote),
            message: tags.joined(separator: "\n") + "\n"
                + L("%@ has a different tag with this name; yours replaces it for everyone who fetches.", remote) + sentenceGap + Actions.cantUndo,
            ok: L("Replace")
        ) {
            actions.perform(["op": "pushTags", "remote": remote, "names": tags, "force": true])
        }
    }

    /// タグの行の右端の印: どの（読んだ）リモートにもない、または、どれかのリモートに同じ名前の別のタグがある。
    private func tagMark(_ name: String) -> (String, String, NSColor)? {
        guard let tagRemotes else { return nil }
        let checked = tagRemotes.remotes.filter { $0.checked != nil }.map(\.name)
        guard !checked.isEmpty else { return nil }
        let different = checked.filter { tagRemotes.state(of: name, on: $0) == .different }
        if !different.isEmpty {
            return ("exclamationmark.icloud", L("A different tag with this name is on %@", different.joined(separator: ", ")), .systemOrange)
        }
        if checked.allSatisfy({ tagRemotes.state(of: name, on: $0) == .missing }) {
            return ("icloud.slash", L("Not on any remote (as of the last fetch)"), .secondaryLabelColor)
        }
        return nil
    }

    /// タグの、リモート 1 つでの様子の一文（ツールチップ・吹き出し）。
    private func tagStateText(_ name: String, on remote: String) -> String {
        guard tagRemotes?.checked(remote) != nil else { return L("%@: not checked yet (Fetch reads it)", remote) }
        return switch tagRemotes?.state(of: name, on: remote) {
        case .same?: L("%@: has it", remote)
        case .different?: L("%@: has a different tag with this name", remote)
        case .missing?, nil: L("%@: doesn’t have it", remote)
        }
    }

    /// タグの行の右端の印を押したときの吹き出し（リモートごとの様子と、push・置き換え）。
    /// タグの署名の吹き出し（詳細の欄の署名の印と同じもの）。
    private func showTagSignature(_ item: RefItem, from view: NSView) {
        let key = "signature:" + item.name
        if let shown = statusPopover, shown.isShown, statusShown == key {
            shown.close()
            return
        }
        if let closed = statusClosed, closed.name == key, CACurrentMediaTime() - closed.at < 0.3 {
            statusClosed = nil
            return
        }
        guard let known = tagSignatures[item.name], let status = known.status else { return }
        let tag = known.tag
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = SignaturePopover(
            status: status, signature: tag.signature, kind: tag.signed ?? "gpg", committerEmail: tag.taggerEmail ?? "",
            place: signaturePlace, tag: .init(name: item.name, message: tag.message ?? ""))
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        statusPopover = popover
        statusShown = key
    }

    private func showTagStatus(_ item: RefItem, from view: NSView) {
        let key = "tag:" + item.name
        if let shown = statusPopover, shown.isShown, statusShown == key {
            shown.close()
            return
        }
        if let closed = statusClosed, closed.name == key, CACurrentMediaTime() - closed.at < 0.3 {
            statusClosed = nil
            return
        }
        guard let actions, let mark = tagMark(item.name) else { return }
        let rows: [TagStatusPopover.Row] = remoteNames.map { remote in
            TagStatusPopover.Row(
                remote: remote, state: tagRemotes?.state(of: item.name, on: remote),
                checked: tagRemotes?.checked(remote).map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) })
        }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = TagStatusPopover(
            item: item, mark: mark, rows: rows,
            onPush: { [weak self] remote in self?.confirmPushTags([item.name], to: remote) },
            onReplace: { [weak self] remote in self?.confirmReplace([item.name], on: remote, actions: actions) })
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        statusPopover = popover
        statusShown = key
    }

    /// 消す・置き換える操作の前に、シートで確かめる（元に戻せないものはボタンが赤く、↩ では押せない）。
    private func confirmDestructive(_ title: String, message: String, ok: String = L("Delete"), destructive: Bool = true,
                                    then perform: @escaping () -> Void) {
        guard let actions else { return }
        Task { @MainActor in
            if await actions.confirm(title, message: message, ok: ok, destructive: destructive) { perform() }
        }
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !reselecting else { return }
        // ブランチ・タグを複数選んだら、それぞれから辿れる履歴をまとめて出す。
        if outline.selectedRowIndexes.count > 1 {
            let selected = outline.selectedRowIndexes.compactMap { (outline.item(atRow: $0) as? Node)?.item }
                .filter { [.local, .remote, .tag].contains($0.kind) && $0.target != nil }
            if selected.count > 1 {
                onSelectPage?(.history)
                onSelectMany?(selected)
                return
            }
        }
        guard let node = outline.item(atRow: outline.selectedRow) as? Node else { return }
        if node === conflictsNode {
            onSelectPage?(.workingCopy)
            onSelectConflicts?()
        } else if let page = node.page {
            onSelectPage?(page)
        } else if let item = node.item {
            onSelectPage?(.history)
            onSelect?(item)
        } else if let w = node.worktree {
            // 選んだ worktree を書き込む先にして、その変更を見せる。
            guard w.prunable == nil else { return }
            onSelectWorktree?(w.path)
            onSelectPage?(.workingCopy)
        } else if let pr = node.pullRequest,
                  let branch = refs?.items.first(where: { $0.kind == .remote && $0.name.hasSuffix("/" + pr.headRefName) })
                    ?? refs?.items.first(where: { $0.kind == .local && $0.name == pr.headRefName }) {
            // プルリクエストのブランチが手元にあれば、その履歴に絞り込む。
            onSelectPage?(.history)
            onSelect?(branch)
        }
    }
}

/// 右端の文字（数・アイコン）。クリックはセルに渡す（セルが、押されたのが右端かを見る）。
private final class BadgeLabel: NSTextField {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// サイドバーの行: アイコン、名前、右に薄い数（ahead・behind や変更の数）。
final class SidebarCell: NSTableCellView {
    let badge: NSTextField = BadgeLabel(labelWithString: "")
    /// 今のブランチの行か。アイコンを塗った丸に枝にし、選んで強調した行では丸を白、枝をアクセントカラーにする。
    var isCurrentBranch = false {
        didSet { applyCurrentBranchIcon() }
    }
    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyCurrentBranchIcon() }
    }
    private func applyCurrentBranchIcon() {
        guard isCurrentBranch, let imageView else { return }
        let emphasized = backgroundStyle == .emphasized
        imageView.image = Self.branchDisc(disc: emphasized ? .white : .controlAccentColor,
                                          branch: emphasized ? .controlAccentColor : .white)
        imageView.contentTintColor = nil
    }
    /// 今のブランチの印（共通のアイコンの current-branch、Branch とチェック）を `disc` の色で。`branch` は前の形
    /// （塗った丸の中の枝）の枝の色で、今は使わない。
    static func branchDisc(disc: NSColor, branch: NSColor) -> NSImage {
        let base = AppIcons.image("current-branch", size: 16, label: L("Current branch")) ?? NSImage()
        let image = CommitHeaderRenderer.tinted(base, disc)
        image.accessibilityDescription = L("Current branch")
        return image
    }
    /// 右端のアイコンを押した（取り込み済み・gone の詳細の吹き出し）。なければ押しても何も起きない。
    var onBadgeClick: (() -> Void)?
    /// 右端の先頭のアイコン（幅 `leadingMarkWidth`）だけ別の吹き出しを出すとき（タグの署名の印）。
    var onLeadingMarkClick: (() -> Void)?
    var leadingMarkWidth: CGFloat = 0
    /// 右端の全部（`full`）と、名前が切れるときに出す、添え物の印を除いたもの（`compact`）。`compact` がなければ、
    /// いつも `full`。
    private var fullBadge: NSAttributedString?
    private var compactBadge: NSAttributedString?
    private var showingCompact = false

    init(identifier: NSUserInterfaceItemIdentifier, hasIcon: Bool) {
        super.init(frame: .zero)
        self.identifier = identifier
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = false
        badge.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        badge.textColor = .secondaryLabelColor
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(field)
        addSubview(badge)
        textField = field
        var leading = leadingAnchor
        if hasIcon {
            let icon = NSImageView()
            icon.translatesAutoresizingMaskIntoConstraints = false
            icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
            addSubview(icon)
            imageView = icon
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
                icon.centerYAnchor.constraint(equalTo: centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 18),
            ])
            leading = icon.trailingAnchor
        }
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: leading, constant: hasIcon ? 4 : 2),
            field.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: field.trailingAnchor, constant: 6),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 右端を決める。`full` が nil なら `plain` の文字だけ。`compact` があれば、幅に合わせて `layout` で選ぶ。
    func setBadge(full: NSAttributedString?, compact: NSAttributedString?, plain: String) {
        fullBadge = full
        compactBadge = compact
        showingCompact = false
        if let full { badge.attributedStringValue = full } else { badge.stringValue = plain }
        if compact != nil { needsLayout = true }
    }

    /// 添え物の印まで出すと名前が切れるなら、印を除いた形にする（名前の幅は、切らない文字の幅で測る）。
    override func layout() {
        super.layout()
        guard let full = fullBadge, let compact = compactBadge, let field = textField else { return }
        let room = bounds.width - field.frame.minX - 6 - 6
        let tight = field.intrinsicContentSize.width + full.size().width > room
        guard tight != showingCompact else { return }
        showingCompact = tight
        badge.attributedStringValue = tight ? compact : full
    }

    /// `point`（セルの座標）が右端のアイコンの上か。小さなアイコンなので、少し広めに当てる。
    func hitsBadge(_ point: NSPoint) -> Bool {
        (onBadgeClick != nil || onLeadingMarkClick != nil) && badge.frame.insetBy(dx: -6, dy: -6).contains(point)
    }

    /// 右端のアイコンを押した: 先頭のアイコンの上（とその左）なら `onLeadingMarkClick`、ほかは `onBadgeClick`。
    func clickBadge(at point: NSPoint) {
        if let leading = onLeadingMarkClick, onBadgeClick == nil || point.x < badge.frame.minX + leadingMarkWidth + 2 {
            leading()
        } else {
            onBadgeClick?()
        }
    }
}

/// サイドバーの表。行の右端のアイコン（取り込み済み・gone）の上で押したら、行を選ばずに吹き出しを出す。
/// セルの mouseDown では拾えない（表が先に受けて、行の選択とドラッグにする）ので、表で見る。
final class SidebarOutlineView: NSOutlineView {
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0, let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? SidebarCell,
           cell.hitsBadge(cell.convert(event.locationInWindow, from: nil)) {
            cell.clickBadge(at: cell.convert(event.locationInWindow, from: nil))
            return
        }
        super.mouseDown(with: event)
    }
}

/// 選んだら閉包を呼ぶメニュー項目を作る。
func ClosureMenuItem(title: String, action handler: @escaping () -> Void) -> NSMenuItem {
    let target = MenuAction(handler)
    let item = NSMenuItem(title: title, action: #selector(MenuAction.fire), keyEquivalent: "")
    item.target = target
    // target は弱参照なので、項目に持たせて生かしておく。
    item.representedObject = target
    return item
}

final class MenuAction: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func fire() {
        handler()
    }
}

extension NSPasteboard.PasteboardType {
    static let branchName = NSPasteboard.PasteboardType("io.github.fukusaka.amonhen.branch")
}
