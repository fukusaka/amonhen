import AmonhenKit
import CAmonhen
import QuartzCore
import SwiftUI
import UIKit

/// History の 1 画面。行は表示するときに 256 行ずつコアから受け取る（文字列はコアのメモリを指したまま）。
/// グラフは macOS と同じ `GraphRenderer`（Metal）で、表の左に重ねた層に描く。
final class HistoryViewController: UITableViewController {
    let repository: Repository
    private let location: String
    private let connected: TimeInterval
    var history: History?
    /// History とブランチを読んだとき（サイドバーに出す）。
    var onLoaded: ((Refs) -> Void)?
    /// コミットを選んだとき（20 バイトの ID）。
    var onSelect: ((Data) -> Void)?
    /// 行の長押しのメニューの操作。
    weak var actions: RepositoryActions?
    private let renderer = GraphRenderer()
    private let graphLayer = CAMetalLayer()
    private var graphWidth: CGFloat = 32
    private var animation: CADisplayLink?
    /// 最後にグラフを描いた時刻（スクロールで描いたフレームに、レーンの動きでもう一度描かない）。
    private var lastGraphDraw: CFTimeInterval = 0
    /// 行ごとのブランチ・タグの札（今のブランチ、ローカル、リモート、タグの順）。
    var labels: [Int: [RefLabel]] = [:]
    /// 各 worktree の HEAD の札（ref の札の前に出す。macOS と同じ）。
    private var worktreeLabels: [Data: [RefLabel]] = [:]
    var chunks: [Int: HistoryChunk] = [:]
    var loadingChunks: Set<Int> = []
    private static let chunkRows = 256
    /// 持っておくチャンクの数（見えている所から遠いものは捨てる）。
    private static let maxChunks = 16
    /// shallow clone の History の末尾の帯（取り足すボタン）。
    private let bandState = ShallowBandState()
    private lazy var band: UIHostingController<ShallowHistoryBand> = UIHostingController(
        rootView: ShallowHistoryBand(state: bandState) { [weak self] command in self?.fetchMore(command) })
    /// 検証した署名（コミットの ID ごと）。署名は ref が変わっても変わらないので、読み直しても覚えておく。
    private var verifiedSignatures: [Data: SignatureStatus] = [:]
    /// 検証の中身（印を押したときの吹き出し用）。
    private var signatureChecks: [Data: SignatureCheck] = [:]
    private var verifyingSignatures: Set<Data> = []
    /// 見えている行のうち、まだ検証していない署名（落ち着いてから裏で検証する）。
    private var signaturesToVerify: [Data] = []
    private var verifyWork: DispatchWorkItem?
    /// Verify Signatures Again で増やす（その前に始めた検証の結果は捨てる）。
    private var signatureEpoch = 0
    /// 出す範囲（全ブランチ・今のブランチ・選んだ ref）。
    var scope: HistoryScope = .all
    /// 範囲を変えて読み直した後に選ぶコミット。
    var pendingSelection: Data?
    /// merge のたたみ（macOS と同じくリポジトリごとにコアが覚える）。既定でたたむか、と例外の merge。
    private var foldsByDefault = false
    private var foldExceptions: Set<Data> = []
    private var foldsAny: Bool { foldsByDefault || !foldExceptions.isEmpty }
    /// コアに渡した並び順（nil ならまだ。既定の日付順なら渡さない）。
    private var appliedOrder: HistoryOrder?
    /// 下に引いたとき（Refresh。History だけでなくサイドバー・Working Copy・バーも読み直す）。
    var onRefresh: (() -> Void)?
    // MARK: 検索（macOS の History の検索欄と同じ構文: author: committer: commit: subject: message: path: contents: after: before:）
    let searchController = UISearchController(searchResultsController: nil)
    /// 一致だけを出しているときの、元の History。
    var baseHistory: History?
    /// 最後に読んだブランチ（一致だけの History の札を付け直す）。
    var lastRefs: Refs?
    var searchQuery: String?
    var searchRows: [Int] = []
    var searchRowSet: Set<Int> = []
    var searchIndex: Int?
    var searchRunning = false
    var searchGeneration = 0
    var searchProgress: String?
    /// 一致したコミットだけを出す。
    var matchingOnly = false
    private let dates: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    init(repository: Repository, location: String, connected: TimeInterval) {
        self.repository = repository
        self.location = location
        self.connected = connected
        super.init(style: .plain)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = RepositoryLocation.path(location).split(separator: "/").last.map(String.init) ?? location
        tableView.register(CommitCell.self, forCellReuseIdentifier: "commit")
        tableView.rowHeight = HistoryDisplay.rowHeight
        // 複数のコミットを選ぶ（行の長押しの Select か、2 本指で縦になぞる）。
        tableView.allowsMultipleSelectionDuringEditing = true
        // コミットを運ぶ: 行の間に落とすと並べ替え、行に重ねるとまとめる（Interactive Rebase の一覧で確かめてから）。
        tableView.dragDelegate = self
        tableView.dropDelegate = self
        tableView.dragInteractionEnabled = true
        if let renderer {
            renderer.metrics.rowHeight = Float(HistoryDisplay.rowHeight)
            graphLayer.device = renderer.device
            graphLayer.pixelFormat = .bgra8Unorm
            graphLayer.isOpaque = false
            graphLayer.zPosition = 1
            tableView.layer.addSublayer(graphLayer)
        }
        // 下に引いて読み直す（macOS の Refresh）。
        refreshControl = UIRefreshControl()
        refreshControl?.addAction(UIAction { [weak self] _ in self?.onRefresh?() }, for: .valueChanged)
        setUpSearch()
        // 並び順は読み直し、項目は見えている行の描き直し（macOS の History の表示のメニューと同じ）。
        NotificationCenter.default.addObserver(forName: HistoryDisplay.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.applyRowHeight()
                if HistoryDisplay.order != (self.appliedOrder ?? .date) {
                    self.load()
                } else {
                    // 描き直しても選んだ行はそのまま。
                    let selected = self.tableView.indexPathsForSelectedRows ?? []
                    self.tableView.reloadData()
                    for path in selected { self.tableView.selectRow(at: path, animated: false, scrollPosition: .none) }
                }
                self.updateLineage()
            }
        }
        load()
    }

    /// History とブランチを読み直す（コミットした後など）。
    func reload() {
        guard isViewLoaded else { return }
        load()
    }

    /// History を最初から作り直して出し直す（永続キャッシュを捨てる。SSH 先の daemon の分も）。
    func rebuild(completion: @escaping (Error?) -> Void) {
        load(rebuild: true, completion: completion)
    }

    /// 覚えていた署名の検証の結果を捨て、見えている行を検証し直す（Verify Signatures Again）。
    func forgetSignatures() {
        verifiedSignatures = [:]
        signatureChecks = [:]
        verifyingSignatures = []
        signaturesToVerify = []
        signatureEpoch += 1
        refreshSignatures()
    }

    private func load(rebuild: Bool = false, completion: ((Error?) -> Void)? = nil) {
        let started = Date()
        let order = HistoryDisplay.order
        let applied = appliedOrder
        appliedOrder = order
        // 初めて読むときは、覚えているたたみの状態をコアから読む。
        let fold: (folded: Bool, except: [Data])? = applied == nil ? nil : (foldsByDefault, Array(foldExceptions))
        DispatchQueue.global(qos: .userInitiated).async { [repository, scope] in
            let result = Result { () -> (History, Refs?, Bool, Bool, (folded: Bool, except: [Data])) in
                // 並び順は読む前にコアへ（既定の日付順のままなら何もしない）。
                if order != (applied ?? .date) { try repository.setHistoryOrder(order) }
                let full = try rebuild ? repository.rebuildHistory() : repository.loadHistory()
                let refs = try? repository.loadRefs()
                let state = fold ?? repository.foldState()
                let folds = state.folded || !state.except.isEmpty
                // 絞り込んでいれば、その起点から辿れるコミットだけ。起点がすべてなくなっていたら全ブランチに戻す。
                // merge をたたんでいれば、たたんだ History（macOS と同じ）。
                let tips = scope.tips(in: refs)
                if tips?.isEmpty == true {
                    let all = folds ? try repository.foldedHistory(tips: nil, folded: state.folded, except: state.except) : full
                    return (all, refs, full.isShallow, true, state)
                }
                if folds {
                    return (try repository.foldedHistory(tips: tips, folded: state.folded, except: state.except),
                            refs, full.isShallow, false, state)
                }
                guard let tips else { return (full, refs, full.isShallow, false, state) }
                return (try repository.filteredHistory(tips: tips), refs, full.isShallow, false, state)
            }
            DispatchQueue.main.async { [self] in
                refreshControl?.endRefreshing()
                switch result {
                case let .success((history, refs, shallow, lost, fold)):
                    if lost { self.scope = .all }
                    foldsByDefault = fold.folded
                    foldExceptions = Set(fold.except)
                    let loaded = Date().timeIntervalSince(started)
                    PerformanceLog.record(rebuild ? "History: rebuild" : "History: reload", ms: loaded * 1000)
                    // 読み直したら検索の結果は捨てる（問い合わせは欄に残り、Search で探し直せる）。
                    discardSearchResults()
                    lastRefs = refs
                    self.history = history
                    chunks = [:]
                    loadingChunks = []
                    renderer?.head = refs?.head
                    // 書き換えた後は行が入れ替わるので、選んでいたものは意味がない。
                    if isEditing { setEditing(false, animated: true) }
                    if let refs {
                        labels = Self.labels(refs: refs, history: history)
                        onLoaded?(refs)
                    }
                    print(String(format: "connected in %.2f s, history: %d commits in %.2f s", connected, history.rowCount, loaded))
                    tableView.reloadData()
                    showBand(shallow)
                    showScopeBand()
                    redrawGraph()
                    if let commit = pendingSelection {
                        pendingSelection = nil
                        select(commit: commit)
                    }
                    if ProcessInfo.processInfo.environment["AMONHEN_MEASURE_SCROLL"] == "1" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { ScrollMeasure(tableView: self.tableView).start() }
                    }
                case let .failure(error):
                    // 作り直しの失敗は知らせるだけ（前の History を出したまま）。
                    if let completion { return completion(error) }
                    navigationItem.prompt = "\(error)"
                    print("history failed: \(error)")
                }
                completion?(nil)
            }
        }
    }

    /// shallow clone なら、最後の行の下に取り足す帯を置く。
    private func showBand(_ shown: Bool) {
        guard shown else {
            tableView.tableFooterView = nil
            return
        }
        let view = band.view!
        view.backgroundColor = .clear
        view.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: ShallowHistoryBand.height)
        if band.parent == nil {
            addChild(band)
            band.didMove(toParent: self)
        }
        tableView.tableFooterView = view
    }

    /// 帯のボタン: `deepen`・`unshallow` を Fetch と同じく実行し、終わったら History を読み直す。
    private func fetchMore(_ command: [String: Any]) {
        guard let actions, !bandState.running else { return }
        bandState.running = true
        let failure = command["op"] as? String == "unshallow" ? "Couldn’t Fetch the History" : "Couldn’t Fetch More History"
        actions.perform([command], failure: failure) { [weak self] in self?.bandState.running = false }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        history?.rowCount ?? 0
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "commit", for: indexPath) as! CommitCell
        let row = indexPath.row
        cell.leading.constant = graphWidth
        guard let chunk = chunk(for: row) else {
            // まだ読んでいない（裏で読み、読めたら描き直す）。
            cell.subject.text = nil
            cell.detail.text = nil
            cell.show(labels: allLabels(row: row))
            cell.show(signature: nil)
            cell.show(ci: nil)
            cell.backgroundColor = searchRowSet.contains(row) ? UIColor.systemYellow.withAlphaComponent(0.18) : nil
            return cell
        }
        let items = HistoryDisplay.items
        cell.setOneLine(HistoryDisplay.oneLineRows)
        cell.subject.text = chunk.subject(row: row)
        // 作者・日時の行は、選んだ項目だけ（macOS の History の Items）。
        var meta: [String] = []
        if items.contains(.author) { meta.append(chunk.authorName(row: row)) }
        if items.contains(.date) { meta.append(dates.string(from: chunk.authorTime(row: row))) }
        if items.contains(.id), let id = history?.commitID(row: row) {
            meta.append(id.prefix(4).map { String(format: "%02x", $0) }.joined().prefix(7).description)
        }
        cell.detail.text = meta.joined(separator: " · ")
        cell.show(labels: items.contains(.refs) ? allLabels(row: row) : [], hidden: history?.hiddenCount(row: row) ?? 0)
        if let id = history?.commitID(row: row) { cell.onFoldBadge = { [weak self] in self?.toggleMerge(id) } }
        cell.show(signature: items.contains(.signature) ? signature(row: row, chunk: chunk) : nil)
        cell.show(ci: items.contains(.ci) ? history?.commitID(row: row).flatMap { ciStatus[$0] } : nil)
        cell.backgroundColor = searchRowSet.contains(row) ? UIColor.systemYellow.withAlphaComponent(0.18) : nil
        cell.onCI = { [weak self, weak tableView, weak cell] view in
            guard let self, let cell, let row = tableView?.indexPath(for: cell)?.row,
                  let id = self.history?.commitID(row: row), let ci = self.ciStatus[id] else { return }
            self.onShowChecks?(id, ci, view)
        }
        cell.onLabels = { [weak self, weak tableView, weak cell] view in
            guard let self, let cell, let row = tableView?.indexPath(for: cell)?.row else { return }
            self.showRefs(row: row, from: view)
        }
        cell.onSeal = { [weak self, weak tableView, weak cell] view in
            guard let self, let cell, let row = tableView?.indexPath(for: cell)?.row,
                  let id = self.history?.commitID(row: row) else { return }
            self.showSignature(of: id, from: view)
        }
        return cell
    }

    /// GitHub の CI の状態（コミット → 状態。SSH 先の gh で読めたもの）。行の右に印を出す（macOS と同じ）。
    var ciStatus: [Data: PullRequest.CI] = [:] {
        didSet {
            guard ciStatus != oldValue, isViewLoaded else { return }
            for indexPath in tableView.indexPathsForVisibleRows ?? [] {
                guard let cell = tableView.cellForRow(at: indexPath) as? CommitCell else { continue }
                cell.show(ci: HistoryDisplay.items.contains(.ci) ? history?.commitID(row: indexPath.row).flatMap { ciStatus[$0] } : nil)
            }
        }
    }
    /// CI の印を押した（チェックの一覧の吹き出しを出す）。
    var onShowChecks: ((Data, PullRequest.CI, UIView) -> Void)?

    /// 署名があれば、その検証の結果（まだなら `.pending` にして、裏の検証に回す）。署名がなければ nil。
    private func signature(row: Int, chunk: HistoryChunk) -> SignatureStatus? {
        guard chunk.signature(row: row) != 0, let id = history?.commitID(row: row) else { return nil }
        if let known = verifiedSignatures[id] { return known }
        if !verifyingSignatures.contains(id) {
            signaturesToVerify.append(id)
            verifySoon()
        }
        return .pending
    }

    /// スクロールが落ち着いてから、見えている署名を 8 件ずつ SSH 先で検証し、終わった分から印を替える
    /// （macOS と同じ。gpg・ssh-keygen を 1 件ずつ起動するので、描画では待たない）。
    private func verifySoon() {
        verifyWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let visible = Set((tableView.indexPathsForVisibleRows ?? []).compactMap { self.history?.commitID(row: $0.row) })
            var seen = Set<Data>()
            let pending = signaturesToVerify.filter {
                visible.contains($0) && self.verifiedSignatures[$0] == nil && !self.verifyingSignatures.contains($0) && seen.insert($0).inserted
            }
            signaturesToVerify = []
            guard !pending.isEmpty else { return }
            verifyingSignatures.formUnion(pending)
            let repository = self.repository, epoch = signatureEpoch
            DispatchQueue.global(qos: .utility).async { [weak self] in
                for start in stride(from: 0, to: pending.count, by: 8) {
                    let batch = Array(pending[start..<min(pending.count, start + 8)])
                    let hexes = batch.map { $0.map { String(format: "%02x", $0) }.joined() }
                    let checks = (try? repository.verifySignatures(hexes)) ?? []
                    DispatchQueue.main.async {
                        guard let self, epoch == self.signatureEpoch else { return }
                        for (id, c) in zip(batch, checks) {
                            self.signatureChecks[id] = c
                            self.verifiedSignatures[id] = SignatureStatus(
                                status: c.status, trust: c.trust, emails: c.emails, committerEmail: c.committerEmail,
                                kind: c.signer.contains("<") ? "gpg" : (c.key.hasPrefix("SHA256:") ? "ssh" : "gpg"))
                        }
                        // 読めなかった分は、次に見えたときにもう一度。
                        self.verifyingSignatures.subtract(batch)
                        self.refreshSignatures()
                    }
                }
            }
        }
        verifyWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// 札を押したときの吹き出し: そのコミットのブランチ・タグの名前をすべて、切らずに並べる（macOS と同じ）。
    private func showRefs(row: Int, from view: UIView) {
        let labels = allLabels(row: row)
        guard !labels.isEmpty else { return }
        let controller = UIHostingController(rootView: RefListView(labels: labels))
        controller.preferredContentSize = controller.sizeThatFits(in: CGSize(width: 340, height: CGFloat.greatestFiniteMagnitude))
        controller.modalPresentationStyle = .popover
        controller.popoverPresentationController?.sourceView = view
        controller.popoverPresentationController?.delegate = self
        controller.popoverPresentationController?.permittedArrowDirections = [.up, .down]
        present(controller, animated: true)
    }

    /// 印を押したときの署名の吹き出し（macOS のコミットの詳しい情報の吹き出しと同じ中身）。
    private func showSignature(of id: Data, from view: UIView) {
        guard let status = verifiedSignatures[id], let check = signatureChecks[id] else { return }
        let kind = check.signer.contains("<") ? "gpg" : (check.key.hasPrefix("SHA256:") ? "ssh" : "gpg")
        let controller = UIHostingController(rootView: SignatureDetailView(
            status: status, signature: check, kind: kind, committerEmail: check.committerEmail,
            host: URL(string: location)?.host ?? ""))
        // 折り返す行が多いので、幅を決めて高さを測る（preferredContentSize の自動では低く出て切れる）。
        controller.preferredContentSize = controller.sizeThatFits(in: CGSize(width: 340, height: CGFloat.greatestFiniteMagnitude))
        controller.modalPresentationStyle = .popover
        controller.popoverPresentationController?.sourceView = view
        controller.popoverPresentationController?.delegate = self
        // 横に出すと幅が足りず中身が切れるので、行の上か下に。
        controller.popoverPresentationController?.permittedArrowDirections = [.up, .down]
        present(controller, animated: true)
    }

    /// 見えている行の署名の印だけを替える（行を読み直すと選んだ行が外れるので）。
    private func refreshSignatures() {
        for indexPath in tableView.indexPathsForVisibleRows ?? [] {
            guard let cell = tableView.cellForRow(at: indexPath) as? CommitCell,
                  let chunk = chunk(for: indexPath.row) else { continue }
            cell.show(signature: HistoryDisplay.items.contains(.signature) ? signature(row: indexPath.row, chunk: chunk) : nil)
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if isEditing { return updateSelectionBar() }
        guard let commit = history?.commitID(row: indexPath.row) else { return }
        updateLineage()
        onSelect?(commit)
    }

    /// 選んだコミットの祖先を強調する（グラフのほかの線と点を薄くする。macOS と同じ）。
    func updateLineage() {
        guard let renderer else { return }
        let row = isEditing ? nil : tableView.indexPathForSelectedRow?.row
        guard HistoryDisplay.highlightAncestors, let history, let row, row < history.rowCount else {
            if renderer.lineage != nil {
                renderer.lineage = nil
                redrawGraph()
            }
            return
        }
        if let current = renderer.lineage, current.history === history, current.row == row { return }
        renderer.lineage = history.lineage(of: row)
        redrawGraph()
    }

    override func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        if isEditing { updateSelectionBar() }
        updateLineage()
    }

    override func tableView(_ tableView: UITableView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        true
    }

    override func tableView(_ tableView: UITableView, didBeginMultipleSelectionInteractionAt indexPath: IndexPath) {
        if !isEditing { setEditing(true, animated: true) }
    }

    // MARK: - 複数のコミットを選ぶ

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        navigationController?.setToolbarHidden(!editing && searchQuery == nil, animated: animated)
        if editing { updateSelectionBar() } else { updateSearchBar() }
        // 選ぶ印の分だけ行の中身が右へ動くので、グラフも合わせて描き直す（動き終えてから）。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in self?.redrawGraph() }
    }

    /// 行の長押しの Select: 選ぶ状態にして、その行を選ぶ。
    private func startSelecting(row: Int) {
        setEditing(true, animated: true)
        tableView.selectRow(at: IndexPath(row: row, section: 0), animated: false, scrollPosition: .none)
        updateSelectionBar()
    }

    /// 選んでいる 1 つのコミット（Merge・Rebase の相手の候補。いくつも選ぶモードでは nil）。
    var selectedCommit: (hex: String, subject: String)? {
        guard !isEditing, let row = tableView.indexPathForSelectedRow?.row, let id = history?.commitID(row: row) else { return nil }
        let hex = id.map { String(format: "%02x", $0) }.joined()
        return (hex, chunk(for: row)?.subject(row: row) ?? String(hex.prefix(10)))
    }

    /// 選んだ行（新しい順）とコミット。
    private var selectedCommits: [(row: Int, hex: String, isMerge: Bool)] {
        guard let history else { return [] }
        return (tableView.indexPathsForSelectedRows ?? []).map(\.row).sorted().compactMap { row in
            guard let id = history.commitID(row: row) else { return nil }
            let isMerge = history.withNodes { $0[row].flags & UInt16(AmonhenNode_MERGE) != 0 }
            return (row, id.map { String(format: "%02x", $0) }.joined(), isMerge)
        }
    }

    /// 下の帯: Done・選んだ数・選んだものの操作。
    private func updateSelectionBar() {
        guard isEditing else { return }
        let count = tableView.indexPathsForSelectedRows?.count ?? 0
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.setEditing(false, animated: true) })
        let label = UIBarButtonItem(title: count == 0 ? L("Select Commits") : L("%ld Selected", Int(count)))
        label.isEnabled = false
        let menu = UIBarButtonItem(title: "Actions", image: UIImage(systemName: "ellipsis.circle"),
                                   menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] provide in
                                       provide(self?.selectionMenu().children ?? [])
                                   }]))
        menu.isEnabled = count > 0
        // 2 つ以上なら、まとめた差分（macOS と同じく選び方で取り方が決まる）。
        let diff = UIBarButtonItem(title: "Show Diff", image: UIImage(systemName: "doc.text.magnifyingglass"),
                                   primaryAction: UIAction { [weak self] _ in self?.showSelectionDiff() })
        diff.isEnabled = count >= 2
        toolbarItems = [done, .flexibleSpace(), label, .flexibleSpace(), diff, menu]
    }

    /// 選んだコミットのまとめた差分を開く（右の列。1 列のときはそのページへ）。
    var onShowSelection: ((SelectionDiffViewController) -> Void)?

    private func showSelectionDiff() {
        guard let history, selectedCommits.count >= 2 else { return }
        let commits = selectedCommits.compactMap { commit -> SelectionDiffViewController.Commit? in
            guard let id = Data(hex: commit.hex) else { return nil }
            let subject = chunk(for: commit.row)?.subject(row: commit.row) ?? String(commit.hex.prefix(10))
            return .init(row: commit.row, id: id, subject: subject)
        }
        onShowSelection?(SelectionDiffViewController(history: history, repository: repository, commits: commits))
    }

    /// 選んだコミットの操作（macOS の複数選択の右クリックと同じ並び: ID のコピー、続いていれば 1 つにまとめる、古い順に
    /// cherry-pick、新しい順に revert）。
    private func selectionMenu() -> UIMenu {
        let commits = selectedCommits
        guard let actions, !commits.isEmpty else { return UIMenu() }
        let count = commits.count
        let hexes = commits.map(\.hex)
        let copies = UIMenu(options: .displayInline, children: [
            UIAction(title: count == 1 ? L("Copy Commit ID") : L("Copy Commit IDs"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = hexes.joined(separator: "\n")
            },
            UIAction(title: count == 1 ? L("Copy Short ID") : L("Copy Short IDs")) { _ in
                UIPasteboard.general.string = hexes.map { String($0.prefix(8)) }.joined(separator: " ")
            },
        ])
        // 続いた行で、HEAD から first-parent で辿れる merge でないコミットなら、1 つにまとめられる（並びは開いたときに読む）。
        let rows = commits.map(\.row)
        let contiguous = zip(rows, rows.dropFirst()).allSatisfy { $1 == $0 + 1 }
        var combine: [UIMenuElement] = []
        if count >= 2, contiguous, !commits.contains(where: \.isMerge) {
            combine = [UIDeferredMenuElement.uncached { provide in
                actions.editableLine { line in
                    guard let line, let first = line.firstIndex(where: { $0.oid == hexes[0] }), first + count <= line.count,
                          zip(line[first...], hexes).allSatisfy({ $0.oid == $1 && !$0.merge }) else { return provide([]) }
                    provide([UIAction(title: L("Combine %ld Commits…", Int(count)), image: UIImage(systemName: "arrow.down.to.line")) { _ in
                        actions.combine(hexes, line: line)
                    }])
                }
            }]
        }
        let picks = UIMenu(options: .displayInline, children: [
            UIAction(title: count == 1 ? L("Cherry-pick %@…", "\(hexes[0].prefix(8))") : L("Cherry-pick %ld Commits…", Int(count)),
                     image: UIImage(systemName: "arrow.right.doc.on.clipboard")) { _ in
                actions.pick(commits.reversed().map { ($0.hex, $0.isMerge) }, revert: false)
            },
            UIAction(title: count == 1 ? L("Revert %@…", "\(hexes[0].prefix(8))") : L("Revert %ld Commits…", Int(count)),
                     image: UIImage(systemName: "arrow.uturn.backward.circle")) { _ in
                actions.pick(commits.map { ($0.hex, $0.isMerge) }, revert: true)
            },
        ])
        // 今のコミット以外を、上の行から順に 1 つのコミットで merge する（octopus）。ブランチ・タグがあればその名前で
        // （merge のメッセージが git と同じになる）。
        var merges: [UIMenuElement] = []
        let sources: [MergeSource] = commits.compactMap { commit in
            let isHead = history?.withNodes { $0[commit.row].flags & UInt16(AmonhenNode_HEAD) != 0 } ?? false
            guard !isHead else { return nil }
            guard let label = (labels[commit.row] ?? []).first(where: { !$0.isHead }) else { return MergeSource(rev: commit.hex, kind: .commit) }
            return switch label.kind {
            case .local: MergeSource(rev: label.name, kind: .branch)
            case .remote: MergeSource(rev: label.name, kind: .remoteBranch)
            case .tag: MergeSource(rev: label.name, kind: .tag)
            default: MergeSource(rev: commit.hex, kind: .commit)
            }
        }
        if sources.count > 1 {
            let current = actions.currentBranch
            merges = [UIAction(title: "Merge \(sources.count) into \(current ?? "HEAD")…",
                               image: UIImage(systemName: "arrow.triangle.merge")) { _ in
                actions.mergeSeveral(sources, into: current)
            }]
        }
        // 2 つなら、それぞれを先端とする 2 つの版として比べられる（rebase の前と後など）。
        let compare = UIAction(title: L("Compare as Two Versions (Range Diff)"), image: UIImage(systemName: "rectangle.split.2x1"),
                               attributes: count == 2 ? [] : .disabled) { _ in
            actions.onRangeDiff?(["\(hexes[1])...\(hexes[0])"], nil)
        }
        if count != 2 { compare.subtitle = L("Select exactly two commits.") }
        // マージはパッチにできない（git format-patch は飛ばす）。古い順に書き出す。
        let patch = UIAction(title: count == 1 ? L("Save as Patch…") : L("Save %ld Commits as Patches…", Int(count)),
                             image: UIImage(systemName: "doc.text"),
                             attributes: commits.contains(where: \.isMerge) ? .disabled : []) { _ in
            actions.savePatches(hexes.reversed())
        }
        if commits.contains(where: \.isMerge) { patch.subtitle = L("A merge can’t be saved as a patch.") }
        let diff = UIAction(title: "Show Diff", image: UIImage(systemName: "doc.text.magnifyingglass"),
                            attributes: count >= 2 ? [] : .disabled) { [weak self] _ in self?.showSelectionDiff() }
        return UIMenu(children: [diff, copies, UIMenu(options: .displayInline, children: combine), picks,
                                 UIMenu(options: .displayInline, children: merges),
                                 UIMenu(options: .displayInline, children: [patch, compare])])
    }

    /// コミットの行の長押し（macOS の History の右クリックと同じ並び: コピー・作る・移る・取り込む）。
    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
        -> UIContextMenuConfiguration? {
        let row = indexPath.row
        // 選んでいる間は、選んだ行の長押しで選んだものの操作。
        if isEditing {
            guard tableView.indexPathsForSelectedRows?.contains(indexPath) == true else { return nil }
            return UIContextMenuConfiguration(actionProvider: { [weak self] _ in self?.selectionMenu() })
        }
        guard let actions, let history, let id = history.commitID(row: row) else { return nil }
        let hex = id.map { String(format: "%02x", $0) }.joined()
        let short = String(hex.prefix(8))
        let isMerge = history.withNodes { $0[row].flags & UInt16(AmonhenNode_MERGE) != 0 }
        let names = (labels[row] ?? []).prefix(5)
        return UIContextMenuConfiguration(actionProvider: { _ in
            var copies: [UIMenuElement] = [
                UIAction(title: L("Copy Commit ID"), image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = hex },
            ]
            for label in names {
                let name = label.name
                copies.append(UIAction(title: label.kind == .tag ? L("Copy Tag Name “%@”", "\(name)") : L("Copy Branch Name “%@”", "\(name)")) { _ in
                    UIPasteboard.general.string = name
                })
            }
            return UIMenu(children: [
                UIAction(title: "Select", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                    self?.startSelecting(row: row)
                },
                UIMenu(options: .displayInline, children: copies),
                UIAction(title: L("AI: Explain This Commit"), image: UIImage(systemName: "sparkles")) { [weak self] _ in
                    guard let self else { return }
                    AssistantViewController.explainCommit(id, in: self.repository, from: self)
                },
                // 移る（最初の親・最初の子。macOS の Go to Parent / Go to Child。並びは開いたときに読む）。
                UIMenu(options: .displayInline, children: [UIDeferredMenuElement.uncached { [weak self] provide in
                    guard let self else { return provide([]) }
                    self.related(of: hex) { parent, child in
                        provide([
                            UIAction(title: L("Go to Parent"), image: UIImage(systemName: "arrow.down"),
                                     attributes: parent == nil ? .disabled : []) { [weak self] _ in self?.goTo(parent) },
                            UIAction(title: L("Go to Child"), image: UIImage(systemName: "arrow.up"),
                                     attributes: child == nil ? .disabled : []) { [weak self] _ in self?.goTo(child) },
                        ])
                    }
                }]),
                UIMenu(options: .displayInline, children: [
                    UIAction(title: L("New Branch from %@…", "\(short)"), image: UIImage(systemName: "arrow.triangle.branch")) { _ in
                        actions.newBranch(at: hex)
                    },
                    UIAction(title: L("New Worktree from %@…", "\(short)"), image: UIImage(systemName: "folder.badge.plus")) { _ in
                        actions.newWorktree(from: hex)
                    },
                    UIAction(title: L("New Tag at %@…", "\(short)"), image: UIImage(systemName: "tag")) { _ in actions.newTag(at: hex) },
                ]),
                UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Checkout %@ (Detached)…", "\(short)"), image: UIImage(systemName: "arrow.uturn.right")) { _ in
                        actions.checkoutDetached(hex)
                    },
                    UIAction(title: "Reset \(actions.currentBranch ?? "HEAD") to \(short)…",
                             image: UIImage(systemName: "arrow.counterclockwise")) { _ in actions.reset(to: hex) },
                ]),
                // 書き換え（HEAD から first-parent で辿れる、merge でないコミットだけ。並びは開いたときに読む）。
                UIMenu(options: .displayInline, children: isMerge ? [] : [UIDeferredMenuElement.uncached { provide in
                    actions.editableLine { line in
                        let index = line?.firstIndex { $0.oid == hex }
                        guard line == nil || index != nil else { return provide([]) }
                        var items: [UIMenuElement] = [
                            UIAction(title: L("Edit Message…"), image: UIImage(systemName: "pencil")) { _ in actions.editMessage(hex, line: line) },
                        ]
                        if let line, let index, index + 1 < line.count, !line[index + 1].merge {
                            let parent = line[index + 1].oid
                            items.append(UIAction(title: L("Squash into Previous…"), image: UIImage(systemName: "arrow.down.to.line")) { _ in
                                actions.squashIntoPrevious(hex, parent: parent, line: line)
                            })
                        }
                        items.append(UIAction(title: "Drop…", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                            actions.drop(hex, line: line)
                        })
                        items.append(UIAction(title: L("Interactive Rebase from Here…"), image: UIImage(systemName: "list.bullet.indent")) { _ in
                            InteractiveRebaseViewController.open(from: hex, actions: actions, line: line)
                        })
                        // 分ける（止めてから Working Copy で分けてコミットする）。上に merge があると止められない。
                        if let line, let index, index + 1 < line.count, !line[..<index].contains(where: \.merge) {
                            items.append(UIAction(title: "Split…", image: UIImage(systemName: "scissors")) { _ in
                                actions.split(hex)
                            })
                        }
                        provide(items)
                    }
                }]),
                UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Cherry-pick %@…", "\(short)"), image: UIImage(systemName: "arrow.right.doc.on.clipboard")) { _ in
                        actions.pick(hex, isMerge: isMerge, revert: false)
                    },
                    UIAction(title: L("Revert %@…", "\(short)"), image: UIImage(systemName: "arrow.uturn.backward.circle")) { _ in
                        actions.pick(hex, isMerge: isMerge, revert: true)
                    },
                ]),
                // merge: 取り込んだ側をたたむ・開く（macOS と同じ）。
                UIMenu(options: .displayInline, children: isMerge ? [self.foldAction(id: id, row: row, history: history)] : []),
                // 既定の名前はタグ、なければローカルのブランチ、なければ短い ID（macOS と同じ）。
                UIMenu(options: .displayInline, children: [
                    {
                        let patch = UIAction(title: L("Save as Patch…"), image: UIImage(systemName: "doc.text"),
                                             attributes: isMerge ? .disabled : []) { _ in actions.savePatches([hex]) }
                        if isMerge { patch.subtitle = L("A merge can’t be saved as a patch.") }
                        return patch
                    }(),
                    UIAction(title: L("Export Archive…"), image: UIImage(systemName: "archivebox")) { _ in
                        let label = names.first { $0.kind == .tag } ?? names.first { $0.kind == .local && !$0.worktree }
                        actions.exportArchive(commit: hex, label: label?.name ?? short)
                    },
                ]),
            ])
        })
    }

    /// merge の長押しの、たたむ・開く。
    private func foldAction(id: Data, row: Int, history: History) -> UIAction {
        let hidden = history.hiddenCount(row: row)
        if hidden > 0 {
            return UIAction(title: L("Show %ld Merged Commits", Int(hidden)), image: UIImage(systemName: "chevron.down")) { [weak self] _ in
                self?.toggleMerge(id)
            }
        }
        if isFolded(id) {
            // たたんでいるが、取り込んだコミットはどれもほかの枝から見えている。
            let action = UIAction(title: L("Fold Merged Commits"), image: UIImage(systemName: "chevron.up"), attributes: .disabled) { _ in }
            action.subtitle = L("Every commit this merge brought in is shown on another branch.")
            return action
        }
        return UIAction(title: L("Fold Merged Commits"), image: UIImage(systemName: "chevron.up")) { [weak self] _ in
            self?.toggleMerge(id)
        }
    }

    /// merge がたたまれているか（覚えている状態で。隠すコミットがなくても）。
    private func isFolded(_ id: Data) -> Bool { foldsByDefault != foldExceptions.contains(id) }

    /// merge を開く・たたむ。覚えて、History を作り直す（その merge を選んだまま）。
    func toggleMerge(_ id: Data) {
        if foldExceptions.remove(id) == nil { foldExceptions.insert(id) }
        saveFoldState()
        pendingSelection = id
        load()
    }

    /// すべての merge をたたむ・開く（個々に開いた・たたんだものも忘れる）。
    func setAllMerges(folded: Bool) {
        foldsByDefault = folded
        foldExceptions.removeAll()
        saveFoldState()
        pendingSelection = tableView.indexPathForSelectedRow.flatMap { history?.commitID(row: $0.row) }
        load()
    }

    /// Display のメニューの、すべてたたむ・すべて開く。
    func foldMenu() -> [UIMenuElement] {
        [
            UIAction(title: L("Fold All Merged Commits"), image: UIImage(systemName: "chevron.up")) { [weak self] _ in
                self?.setAllMerges(folded: true)
            },
            UIAction(title: L("Show All Merged Commits"), image: UIImage(systemName: "chevron.down"),
                     attributes: foldsAny ? [] : .disabled) { [weak self] _ in self?.setAllMerges(folded: false) },
        ]
    }

    private func saveFoldState() {
        let repository = repository, folded = foldsByDefault, except = Array(foldExceptions)
        DispatchQueue.global(qos: .utility).async { try? repository.setFoldState(folded: folded, except: except) }
    }

    /// worktree ごとの HEAD と札の文字。書き込む先（このリポジトリ）は `editing`。2 つ以上のときだけ出す。
    func show(worktreeHeads: [(head: Data, name: String, editing: Bool)]) {
        var labels: [Data: [RefLabel]] = [:]
        for w in worktreeHeads {
            labels[w.head, default: []].append(RefLabel(name: w.name, kind: .local, isHead: w.editing, worktree: true))
        }
        guard labels.mapValues({ $0.map(\.name) }) != worktreeLabels.mapValues({ $0.map(\.name) }) else { return }
        worktreeLabels = labels
        guard isViewLoaded else { return }
        for path in tableView.indexPathsForVisibleRows ?? [] {
            (tableView.cellForRow(at: path) as? CommitCell)?.show(
                labels: HistoryDisplay.items.contains(.refs) ? allLabels(row: path.row) : [],
                hidden: history?.hiddenCount(row: path.row) ?? 0)
        }
    }

    private func allLabels(row: Int) -> [RefLabel] {
        let worktree = worktreeLabels.isEmpty ? [] : history?.commitID(row: row).flatMap { worktreeLabels[$0] } ?? []
        return worktree + (labels[row] ?? [])
    }

    /// `hex` の最初の親と最初の子（裏で読む）。
    private func related(of hex: String, done: @escaping (String?, String?) -> Void) {
        let repository = repository
        DispatchQueue.global(qos: .userInitiated).async {
            let parent = (try? repository.commitInfo(oid: hex))?.parents.first
            let child = (try? repository.commitExtras(oid: hex))?.children.first
            DispatchQueue.main.async { done(parent, child) }
        }
    }

    /// そのコミットの行を選ぶ（今の History にない行なら何もしない）。
    private func goTo(_ hex: String?) {
        guard let hex, let id = Data(hex: hex) else { return }
        select(commit: id)
    }

    /// 選んでいる行から、最初の親・最初の子へ（macOS と同じ ⌥⌘↓ / ⌥⌘↑）。
    @objc private func goToParent() { goToRelated(parent: true) }
    @objc private func goToChild() { goToRelated(parent: false) }

    private func goToRelated(parent: Bool) {
        guard !isEditing, let row = tableView.indexPathForSelectedRow?.row, let id = history?.commitID(row: row) else { return }
        related(of: id.map { String(format: "%02x", $0) }.joined()) { [weak self] up, down in
            self?.goTo(parent ? up : down)
        }
    }

    override var keyCommands: [UIKeyCommand]? {
        let parent = UIKeyCommand(title: L("Go to Parent"), action: #selector(goToParent), input: UIKeyCommand.inputDownArrow,
                                  modifierFlags: [.command, .alternate])
        let child = UIKeyCommand(title: L("Go to Child"), action: #selector(goToChild), input: UIKeyCommand.inputUpArrow,
                                 modifierFlags: [.command, .alternate])
        return (super.keyCommands ?? []) + [parent, child]
    }

    /// HEAD のコミットの行を選ぶ（macOS の Go to HEAD）。
    func selectHead() {
        if let head = lastRefs?.head { select(commit: head) }
    }

    /// サイドバーで選んだコミットの行を選び、見える所へ動かす。
    func select(commit: Data) {
        guard let row = history?.row(of: commit) else { return }
        let path = IndexPath(row: row, section: 0)
        tableView.selectRow(at: path, animated: true, scrollPosition: .middle)
        onSelect?(commit)
    }

    static func labels(refs: Refs, history: History) -> [Int: [RefLabel]] {
        var byRow: [Int: [RefLabel]] = [:]
        for item in refs.items {
            guard let target = item.target, [.local, .remote, .tag].contains(item.kind),
                  let row = history.row(of: target) else { continue }
            byRow[row, default: []].append(
                RefLabel(name: item.name, kind: item.kind, isHead: item.kind == .local && item.name == refs.headBranch))
        }
        let order: (RefLabel) -> Int = { $0.isHead ? 0 : [.local: 1, .remote: 2, .tag: 3][$0.kind] ?? 4 }
        return byRow.mapValues { $0.sorted { (order($0), $0.name) < (order($1), $1.name) } }
    }

    override func scrollViewDidScroll(_ scrollView: UIScrollView) {
        redrawGraph()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        redrawGraph()
    }

    /// 見えている範囲のグラフを描く。レーンの位置が動いている間は、止まるまで毎フレーム描き直す。
    /// 1 行・2 行に合わせて、行の高さ（表とグラフで共通）を決める。
    private func applyRowHeight() {
        let height = HistoryDisplay.rowHeight
        guard tableView.rowHeight != height else { return }
        tableView.rowHeight = height
        renderer?.metrics.rowHeight = Float(height)
        DispatchQueue.main.async { [weak self] in self?.redrawGraph() }
    }

    func redrawGraph() {
        guard let renderer, let history else { return }
        // ナビゲーションバーの下から描く（バーの下に透けて重ならないように）。
        let top = tableView.adjustedContentInset.top
        let scrollY = tableView.contentOffset.y + top
        let height = tableView.bounds.height - top
        // 行は表の頭（絞り込みの帯）の下から始まる。グラフの行の位置はそこから数える。
        let rowsY = Float(scrollY - (tableView.tableHeaderView?.frame.height ?? 0))
        let width = CGFloat(renderer.prepareLanes(history: history, scrollY: rowsY, height: Float(height)))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // 層の幅はグラフの列の最大の幅で決めておく（列の幅が動くたびに描き先を作り直さない）。
        // 窓に入るまで画面の倍率は分からない（split の列は viewDidLoad の時点で窓の外）。
        let scale = view.window?.screen.scale ?? traitCollection.displayScale
        if scale > 0, graphLayer.contentsScale != scale { graphLayer.contentsScale = scale }
        let m = renderer.metrics
        let layerWidth = CGFloat(m.leftInset + m.maxWidth + m.rightInset)
        // iPad では表がサイドバーの下まで延びる。行の中身と同じく、安全な領域の内側に置く。
        // 選んでいる間は、行の左の選ぶ印の分だけ右へ。
        let indent = isEditing ? (tableView.visibleCells.first?.contentView.frame.minX ?? 0) : 0
        let frame = CGRect(x: tableView.safeAreaInsets.left + indent, y: scrollY, width: layerWidth, height: height)
        if graphLayer.frame != frame { graphLayer.frame = frame }
        let drawable = CGSize(width: layerWidth * graphLayer.contentsScale, height: height * graphLayer.contentsScale)
        if graphLayer.drawableSize != drawable { graphLayer.drawableSize = drawable }
        CATransaction.commit()
        renderer.draw(history: history, layer: graphLayer, scrollY: rowsY, onPresented: nil)
        lastGraphDraw = CACurrentMediaTime()
        if abs(width - graphWidth) >= 0.5 {
            graphWidth = width
            for case let cell as CommitCell in tableView.visibleCells { cell.leading.constant = width }
        }
        // 祖先の強調は描く行の分だけ求める。残りがあれば次のフレームで続ける。
        let animating = renderer.isAnimating || renderer.lineagePending
        if animating, animation == nil {
            let link = CADisplayLink(target: self, selector: #selector(animate(_:)))
            link.add(to: .main, forMode: .common)
            animation = link
        } else if !animating {
            animation?.invalidate()
            animation = nil
        }
    }

    @objc private func animate(_ link: CADisplayLink) {
        // このフレームはスクロールで描いた。
        if lastGraphDraw >= link.timestamp { return }
        redrawGraph()
    }

    /// 読み終えていれば返す。まだなら裏で読み始め（前後のチャンクも先読みし）、読めたら行を描き直す。
    /// チャンクは SSH 先から受け取るので、メインスレッドでは待たない（macOS と同じ）。
    private func chunk(for row: Int) -> HistoryChunk? {
        let index = row / Self.chunkRows
        prefetch(chunk: index, qos: .userInitiated)
        for i in [index + 1, index - 1] { prefetch(chunk: i, qos: .utility) }
        return chunks[index]
    }

    private func prefetch(chunk index: Int, qos: DispatchQoS.QoSClass) {
        guard let history, index >= 0, index * Self.chunkRows < history.rowCount,
              chunks[index] == nil, !loadingChunks.contains(index) else { return }
        loadingChunks.insert(index)
        let rows = index * Self.chunkRows..<min(history.rowCount, (index + 1) * Self.chunkRows)
        DispatchQueue.global(qos: qos).async {
            let started = CACurrentMediaTime()
            let chunk = try? history.chunk(rows: rows)
            let took = CACurrentMediaTime() - started
            DispatchQueue.main.async { [self] in
                // 読んでいる間に History が変わっていたら捨てる。
                guard self.history === history else { return }
                if ProcessInfo.processInfo.environment["AMONHEN_MEASURE_SCROLL"] == "1" {
                    print(String(format: "chunk %d: %.1f ms", index, took * 1000))
                }
                loadingChunks.remove(index)
                chunks[index] = chunk
                trimChunks()
                let visible = (tableView.indexPathsForVisibleRows ?? []).filter { rows.contains($0.row) }
                if !visible.isEmpty { tableView.reconfigureRows(at: visible) }
            }
        }
    }

    /// 見えている所から遠いチャンクを捨てる（戻ってきたら読み直す）。
    private func trimChunks() {
        guard chunks.count > Self.maxChunks else { return }
        let center = (tableView.indexPathsForVisibleRows?.first?.row ?? 0) / Self.chunkRows
        let keep = Set(chunks.keys.sorted { abs($0 - center) < abs($1 - center) }.prefix(Self.maxChunks))
        for index in Array(chunks.keys) where !keep.contains(index) {
            chunks.removeValue(forKey: index)
        }
    }
}

struct RefLabel {
    let name: String
    let kind: RefKind
    /// 今のブランチ。
    let isHead: Bool
    /// worktree の HEAD の札（名前と変更の数）。
    var worktree = false

    /// 札の色（macOS と同じ。ローカルは青、リモートは紫、タグは橙、今のブランチは濃く）。
    var colors: (fill: UIColor, ink: UIColor) {
        // worktree の札は緑（macOS と同じ）。
        let base: UIColor = if worktree { .systemGreen } else {
            switch kind {
            case .local: .systemBlue
            case .remote: .systemPurple
            default: .systemOrange
            }
        }
        return isHead ? (base.withAlphaComponent(0.85), .white) : (base.withAlphaComponent(0.22), .label)
    }
}

final class CommitCell: UITableViewCell {
    let subject = UILabel()
    let detail = UILabel()
    /// 署名の状態のアイコン（作者・日時の右。macOS と同じ形と色）。
    private let seal = SealView()
    /// 印を押したとき（吹き出しを開く）。
    var onSeal: ((UIView) -> Void)?
    /// GitHub の CI の印（行の右端。押すとチェックの一覧）。
    private let ci = UIButton(type: .system)
    var onCI: ((UIView) -> Void)?
    /// グラフの列の右に文字を置く（列の幅は見えているレーンで変わる）。
    private(set) var leading: NSLayoutConstraint!
    private let line = UIStackView()
    /// 件名の行と作者・日時の行（1 行の表示では横に並べる）。
    private let stack = UIStackView()
    /// 札は 3 つまで、残りは「+N」（macOS と同じ）。
    private static let names = 3

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        subject.font = .preferredFont(forTextStyle: .body)
        subject.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.font = .preferredFont(forTextStyle: .caption1)
        detail.textColor = .secondaryLabel
        line.axis = .horizontal
        line.spacing = 4
        line.alignment = .center
        line.addArrangedSubview(subject)
        seal.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .caption2)
        seal.contentMode = .center
        seal.setContentCompressionResistancePriority(.required, for: .horizontal)
        seal.isHidden = true
        seal.isUserInteractionEnabled = true
        seal.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(sealTapped)))
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let meta = UIStackView(arrangedSubviews: [detail, seal])
        meta.axis = .horizontal
        meta.spacing = 4
        meta.alignment = .center
        stack.addArrangedSubview(line)
        stack.addArrangedSubview(meta)
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        ci.isHidden = true
        ci.translatesAutoresizingMaskIntoConstraints = false
        ci.setPreferredSymbolConfiguration(UIImage.SymbolConfiguration(textStyle: .caption1), forImageIn: .normal)
        ci.addAction(UIAction { [weak self] _ in
            if let self { onCI?(ci) }
        }, for: .primaryActionTriggered)
        contentView.addSubview(ci)
        NSLayoutConstraint.activate([
            ci.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            ci.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            ci.widthAnchor.constraint(equalToConstant: 28),
            ci.heightAnchor.constraint(equalToConstant: 28),
        ])
        trailingToCI = stack.trailingAnchor.constraint(lessThanOrEqualTo: ci.leadingAnchor, constant: -4)
        leading = stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 32)
        NSLayoutConstraint.activate([
            leading,
            stack.trailingAnchor.constraint(lessThanOrEqualTo: contentView.layoutMarginsGuide.trailingAnchor),
            line.trailingAnchor.constraint(lessThanOrEqualTo: contentView.layoutMarginsGuide.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    @objc private func sealTapped() { onSeal?(seal) }

    /// 1 行の表示（作者・日時を件名の右に並べる。macOS の One Line per Commit）。
    func setOneLine(_ on: Bool) {
        stack.axis = on ? .horizontal : .vertical
        stack.alignment = on ? .firstBaseline : .leading
        stack.spacing = on ? 8 : 2
    }

    /// 札を押したとき（すべての名前の吹き出しを開く）。
    var onLabels: ((UIView) -> Void)?

    @objc private func labelTapped(_ gesture: UITapGestureRecognizer) {
        gesture.view.map { onLabels?($0) }
    }

    private var trailingToCI: NSLayoutConstraint!

    /// CI の状態の印（macOS と同じ記号と色）。なければ隠す。
    func show(ci status: PullRequest.CI?) {
        ci.isHidden = status == nil
        trailingToCI.isActive = status != nil
        guard let status else { return }
        let (symbol, color, label): (String, UIColor, String) = switch status {
        case .passing: ("checkmark.circle.fill", .systemGreen, L("CI: passed"))
        case .failing: ("xmark.circle.fill", .systemRed, L("CI: failed"))
        case .pending: ("circle.fill", .systemOrange, L("CI: running"))
        case .none: ("circle", .secondaryLabel, L("No CI"))
        }
        ci.setImage(UIImage(systemName: symbol), for: .normal)
        ci.tintColor = color
        ci.accessibilityLabel = label
    }

    func show(signature: SignatureStatus?) {
        seal.isHidden = signature == nil
        guard let signature else { return }
        seal.image = UIImage(systemName: signature.symbol)
        seal.tintColor = signature.color
        seal.accessibilityLabel = signature.label
    }

    /// たたんだ merge の札を押したとき（開く）。
    var onFoldBadge: (() -> Void)?

    @objc private func foldBadgeTapped() { onFoldBadge?() }

    func show(labels: [RefLabel], hidden: Int = 0) {
        for view in line.arrangedSubviews where view !== subject { view.removeFromSuperview() }
        // たたんだ merge は、隠したコミットの数の札を先に（押すと開く。macOS と同じ）。
        if hidden > 0 {
            let badge = UILabel()
            badge.text = "  +\(hidden)  "
            badge.font = .preferredFont(forTextStyle: .caption1)
            badge.textColor = .secondaryLabel
            badge.layer.borderColor = UIColor.secondaryLabel.cgColor
            badge.layer.borderWidth = 1
            badge.layer.cornerRadius = 9
            badge.heightAnchor.constraint(equalToConstant: 18).isActive = true
            badge.isUserInteractionEnabled = true
            badge.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(foldBadgeTapped)))
            badge.accessibilityLabel = L("Show %ld Merged Commits", Int(hidden))
            line.insertArrangedSubview(badge, at: 0)
        }
        let offset = hidden > 0 ? 1 : 0
        var chips = labels.prefix(Self.names).map { Self.chip($0.name, colors: $0.colors) }
        if labels.count > Self.names {
            chips.append(Self.chip("+\(labels.count - Self.names)", colors: (UIColor.systemGray.withAlphaComponent(0.25), .label)))
        }
        for (i, chip) in chips.enumerated() {
            chip.isUserInteractionEnabled = true
            chip.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(labelTapped(_:))))
            line.insertArrangedSubview(chip, at: i + offset)
        }
    }

    private static func chip(_ text: String, colors: (fill: UIColor, ink: UIColor)) -> UIView {
        let label = PaddedLabel()
        label.text = text
        label.font = .preferredFont(forTextStyle: .caption1)
        label.textColor = colors.ink
        label.backgroundColor = colors.fill
        label.layer.cornerRadius = 4
        label.layer.masksToBounds = true
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 160).isActive = true
        return label
    }
}

/// 札の文字の左右に余白をとるラベル。
final class PaddedLabel: UILabel {
    private let inset = UIEdgeInsets(top: 1, left: 5, bottom: 1, right: 5)

    override func drawText(in rect: CGRect) {
        super.drawText(in: rect.inset(by: inset))
    }

    override var intrinsicContentSize: CGSize {
        let size = super.intrinsicContentSize
        return CGSize(width: size.width + inset.left + inset.right, height: size.height + inset.top + inset.bottom)
    }
}

/// 一定の速さでスクロールし、フレームの間隔を数える（macOS の `--measure-scroll` に当たるもの）。
final class ScrollMeasure: NSObject {
    private let tableView: UITableView
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private var intervals: [Double] = []
    private var expected: Double = 0
    /// 1 秒に進む距離（pt）。
    private let speed: CGFloat = 4000
    private let duration: CFTimeInterval = 5
    private var started: CFTimeInterval = 0
    private var retain: ScrollMeasure?

    init(tableView: UITableView) {
        self.tableView = tableView
    }

    func start() {
        retain = self
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func tick(_ link: CADisplayLink) {
        if started == 0 {
            started = link.timestamp
            last = link.timestamp
            return
        }
        expected = link.targetTimestamp - link.timestamp
        intervals.append(link.timestamp - last)
        let dt = link.timestamp - last
        last = link.timestamp
        let maxY = tableView.contentSize.height - tableView.bounds.height
        var y = tableView.contentOffset.y + speed * dt
        if y > maxY { y = 0 }
        tableView.contentOffset.y = y
        if link.timestamp - started >= duration {
            link.invalidate()
            report()
            retain = nil
        }
    }

    private func report() {
        let sorted = intervals.sorted()
        func ms(_ p: Double) -> Double { sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] * 1000 }
        let frame = expected > 0 ? expected : 1.0 / 60
        let dropped = intervals.filter { $0 > frame * 1.5 }.count
        print(String(format: "scroll: %d frames in %.1f s, frame %.1f ms, p50 %.1f ms, p99 %.1f ms, max %.1f ms, over 1.5 frames %d",
                     intervals.count, duration, frame * 1000, ms(0.5), ms(0.99), (sorted.last ?? 0) * 1000, dropped))
    }
}

/// 署名の印。小さいので、押せる範囲を周りに広げる。
private final class SealView: UIImageView {
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: -12, dy: -12).contains(point)
    }
}

// MARK: - コミットを運ぶ（macOS の History のドラッグと同じ: 行の間で並べ替え、行に重ねて squash）

extension HistoryViewController: UITableViewDragDelegate, UITableViewDropDelegate {
    private static func hex(_ id: Data) -> String { id.map { String(format: "%02x", $0) }.joined() }

    func tableView(_ tableView: UITableView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        // 選んでいる間（複数選択）と、検索や範囲で絞った History では運ばない（並びが HEAD の並びと合わない）。
        guard actions != nil, !tableView.isEditing, history === baseHistory || baseHistory == nil,
              let id = history?.commitID(row: indexPath.row) else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider())
        item.localObject = Self.hex(id)
        return [item]
    }

    func tableView(_ tableView: UITableView, dragPreviewParametersForRowAt indexPath: IndexPath) -> UIDragPreviewParameters? {
        let parameters = UIDragPreviewParameters()
        if let cell = tableView.cellForRow(at: indexPath) {
            parameters.visiblePath = UIBezierPath(roundedRect: cell.bounds.insetBy(dx: 4, dy: 2), cornerRadius: 10)
        }
        return parameters
    }

    func tableView(_ tableView: UITableView, canHandle session: UIDropSession) -> Bool {
        // 表がドロップを受けると窓の受け口（PatchDrop）まで届かないので、外から運んだファイルもここで受ける。
        (session.localDragSession != nil && session.items.first?.localObject is String) || PatchDrop.accepts(session)
    }

    func tableView(
        _ tableView: UITableView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destination: IndexPath?
    ) -> UITableViewDropProposal {
        guard session.localDragSession != nil else {
            // 外からのファイルはパッチとして当てる（窓に落としたときと同じ）。行の位置は関係ない。
            return UITableViewDropProposal(operation: PatchDrop.accepts(session) ? .copy : .forbidden)
        }
        // 行の間なら並べ替え、行の上ならまとめる（どちらになるかは表が指の位置で決める）。
        return UITableViewDropProposal(operation: .move, intent: .automatic)
    }

    func tableView(_ tableView: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        if coordinator.session.localDragSession == nil {
            PatchDrop.apply(coordinator.items.map(\.dragItem), actions: actions)
            return
        }
        guard let actions, let history, let dragged = coordinator.items.first?.dragItem.localObject as? String else { return }
        let onto = coordinator.proposal.intent == .insertIntoDestinationIndexPath
        // 行の間に落としたとき、表が返す位置は運んだ行を抜いた後の位置なので、抜く前の位置に直す。
        let source = coordinator.items.first?.sourceIndexPath?.row
        var row = coordinator.destinationIndexPath?.row ?? history.rowCount
        if !onto, let source, coordinator.destinationIndexPath != nil, row >= source { row += 1 }
        let target = onto ? history.commitID(row: row).map(Self.hex) : nil
        // 落とした位置の下にあるコミット（いちばん下なら、なし）。
        let below = row < history.rowCount ? history.commitID(row: row).map(Self.hex) : nil
        actions.editableLine { line in
            guard let line else { return }
            let chain = line.map(\.oid)
            guard let from = chain.firstIndex(of: dragged) else {
                actions.inform("Couldn’t Move the Commit", "Only commits on HEAD’s first-parent line can be moved.")
                return
            }
            if onto {
                guard let target, target != dragged else { return }
                guard let to = chain.firstIndex(of: target) else {
                    actions.inform("Couldn’t Combine the Commits", "Only commits on HEAD’s first-parent line can be combined.")
                    return
                }
                // 範囲は、2 つの古い方から HEAD まで。
                InteractiveRebaseViewController.open(from: chain[max(from, to)], actions: actions, line: line,
                                                     change: .squash(dragged, onto: target))
                return
            }
            var to: Int
            if let below {
                guard let index = chain.firstIndex(of: below) else {
                    actions.inform("Couldn’t Move the Commit", "Only commits on HEAD’s first-parent line can be moved.")
                    return
                }
                to = from < index ? index - 1 : index
            } else {
                to = chain.count - 1
            }
            if from == to { return }
            // 並べ替えも一覧で確かめてから。範囲は、動かす 2 か所の古い方から HEAD まで。
            InteractiveRebaseViewController.open(from: chain[max(from, to)], actions: actions, line: line,
                                                 change: .move(dragged, to: to))
        }
    }
}

extension HistoryViewController: UIPopoverPresentationControllerDelegate {
    /// iPhone でも吹き出しのまま（全画面のシートにしない）。
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }
}

/// 札を押したときの吹き出しの中身: 見出しと、1 行に 1 つの名前（札と同じ色の印。名前は切らずに折り返し、選んで
/// コピーできる。macOS と同じ）。
struct RefListView: View {
    let labels: [RefLabel]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Branches and Tags").font(.subheadline.weight(.semibold)).padding(.bottom, 2)
            ForEach(Array(labels.enumerated()), id: \.offset) { _, label in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color(label.colors.fill.withAlphaComponent(1)))
                        .frame(width: 8, height: 8)
                    Text(label.name)
                        .font(.footnote.weight(label.isHead ? .semibold : .regular))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
