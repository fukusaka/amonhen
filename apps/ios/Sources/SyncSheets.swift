import AmonhenKit
import UIKit

/// `between` の答え: 片側にだけあるコミット（新しい順）。
struct CommitRange: Decodable, Sendable {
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

/// pull での上流の取り込み方（`crates/model` の `PullMode`）。
enum PullMode: String, CaseIterable {
    /// git の設定（`pull.rebase`・`pull.ff`）に任せる。端末の `git pull` と同じ。
    case git
    case merge, rebase, fastForwardOnly

    var title: String {
        switch self {
        case .git: L("Follow git’s settings")
        case .merge: L("Merge")
        case .rebase: L("Rebase")
        case .fastForwardOnly: "Fast-Forward Only"
        }
    }
}

/// Fetch・Pull・Push の確認のシート（macOS のシートを iOS の形にしたもの）。上に選ぶもの（取り込み元・取り込み方・
/// 名前）と説明、その下に送る・取り込むコミットの一覧。右上のボタンで実行し、左上の Cancel で閉じる。
final class SyncSheet: UITableViewController {
    struct Picker {
        let title: String
        let options: [String]
        var selected = 0
    }

    enum Choice { case ok, other, cancel }

    var pickers: [Picker] = []
    /// 名前を入れる欄（Publish の「Name there」）。
    var field: (title: String, text: String)?
    /// コミットのメッセージの欄（複数行。Edit Message・Squash）。
    var message: String?
    /// 説明（選んだものに合わせて `update` で書き直す）。
    var note = ""
    /// 押せない理由。あれば右上のボタンを押せなくする。
    var blocked: String?
    var lists: [(title: String, range: CommitRange)] = []
    /// 目を向けてほしいこと（Push の前の注意。macOS と同じく橙で、選ぶものの下に並べる）。
    var warnings: [String] = []
    /// あれば、コミットの行を押すとその詳細を開く（macOS の Push のシートの右の欄）。
    var repository: Repository?
    /// 最初の一覧の先頭に「送る変更すべて」の行を置き、押すとその範囲の変わったファイルを開く。
    var allChanges: (title: String, base: Data, tip: Data)?
    /// 前と後の絵（選んだものに合わせて `update` で替えてよい）。説明の下、コミットの一覧の上に出す。
    var drawing: GraphDrawingView?
    private var shownDrawing: GraphDrawingView?
    /// 選んだもの・入れた名前が変わったとき。`note`・`blocked` を書き直す。
    var update: ((SyncSheet) -> Void)?
    var completion: ((Choice, SyncSheet) -> Void)?
    private let ok: String
    private let destructive: Bool
    private let other: String?
    private var answered = false
    private let textField = UITextField()
    private let messageView = UITextView()

    init(title: String, ok: String, destructive: Bool = false, other: String? = nil) {
        self.ok = ok
        self.destructive = destructive
        self.other = other
        super.init(style: .insetGrouped)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var fieldText: String { textField.text?.trimmingCharacters(in: .whitespaces) ?? "" }
    var messageText: String { messageView.text.trimmingCharacters(in: .whitespacesAndNewlines) }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "row")
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.finish(.cancel) })
        let button = UIBarButtonItem(title: ok, primaryAction: UIAction { [weak self] _ in self?.finish(.ok) })
        button.style = .done
        if destructive { button.tintColor = .systemRed }
        navigationItem.rightBarButtonItem = button
        // 題は長くなる（ブランチ名・数）ので、iPhone の幅でも切れないよう 2 行まで折り返して縮める。
        let heading = UILabel()
        heading.text = title
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.numberOfLines = 2
        heading.textAlignment = .center
        heading.adjustsFontSizeToFitWidth = true
        heading.minimumScaleFactor = 0.8
        navigationItem.titleView = heading
        if let other {
            toolbarItems = [.flexibleSpace(), UIBarButtonItem(title: other, primaryAction: UIAction { [weak self] _ in
                self?.finish(.other)
            }), .flexibleSpace()]
            navigationController?.isToolbarHidden = false
        }
        textField.text = field?.text
        textField.clearButtonMode = .whileEditing
        textField.autocapitalizationType = .none
        textField.autocorrectionType = .no
        textField.addAction(UIAction { [weak self] _ in self?.changed() }, for: .editingChanged)
        messageView.text = message
        messageView.font = .preferredFont(forTextStyle: .body)
        messageView.backgroundColor = .clear
        messageView.autocorrectionType = .no
        messageView.delegate = self
        changed()
    }

    private func changed() {
        update?(self)
        if drawing !== shownDrawing, isViewLoaded, tableView.window != nil {
            shownDrawing = drawing
            UIView.performWithoutAnimation { tableView.reloadSections([1], with: .none) }
        }
        shownDrawing = drawing
        navigationItem.rightBarButtonItem?.isEnabled = blocked == nil && (field == nil || !fieldText.isEmpty)
            && (message == nil || !messageText.isEmpty)
        // 説明の段（最初の節の脚注）だけを書き直す（選ぶものの行は作り直さない）。
        if let footer = tableView.footerView(forSection: 0) {
            var content = footer.defaultContentConfiguration()
            content.text = footerText
            footer.contentConfiguration = content
            UIView.performWithoutAnimation { tableView.performBatchUpdates(nil) }
        }
    }

    private var footerText: String { [blocked, note].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n") }

    private func finish(_ choice: Choice) {
        guard !answered else { return }
        answered = true
        view.endEditing(true)
        dismiss(animated: true) { [self] in completion?(choice, self) }
    }

    /// 節: 0 は選ぶもの、1 は絵、2 から先はコミットの一覧。
    override func numberOfSections(in tableView: UITableView) -> Int { 2 + lists.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return pickers.count + (field == nil ? 0 : 1) + (message == nil ? 0 : 1) + warnings.count }
        if section == 1 { return drawing == nil ? 0 : 1 }
        let range = lists[section - 2].range
        return max(range.commits.count, 1) + (range.count > range.commits.count ? 1 : 0) + allChangesRows(section)
    }

    /// 「送る変更すべて」の行の数（最初の一覧の先頭だけ）。
    private func allChangesRows(_ section: Int) -> Int { section == 2 && allChanges != nil ? 1 : 0 }

    /// 一覧の行のコミット（「送る変更すべて」「ほか N 件」の行は nil）。
    private func commit(at indexPath: IndexPath) -> CommitRange.Commit? {
        guard indexPath.section >= 2 else { return nil }
        let row = indexPath.row - allChangesRows(indexPath.section)
        let commits = lists[indexPath.section - 2].range.commits
        return commits.indices.contains(row) ? commits[row] : nil
    }

    override func tableView(_ tableView: UITableView, shouldHighlightRowAt indexPath: IndexPath) -> Bool {
        repository != nil && indexPath.section >= 2
            && (commit(at: indexPath) != nil || indexPath.row < allChangesRows(indexPath.section))
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let repository else { return }
        if indexPath.row < allChangesRows(indexPath.section), let all = allChanges {
            let page = ChangesPage(title: all.title, repository: repository, range: (all.base, all.tip)) {
                try repository.changes(from: all.base, to: all.tip)
            }
            return navigationController?.pushViewController(page, animated: true) ?? ()
        }
        guard let commit = commit(at: indexPath), let id = Data(hex: commit.oid) else { return }
        let page = CommitDetailViewController()
        page.repository = repository
        navigationController?.pushViewController(page, animated: true)
        page.show(commit: id)
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section < 2 ? nil : "\(lists[section - 2].title) (\(lists[section - 2].range.count))"
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 0 ? footerText : nil
    }

    override func tableView(_ tableView: UITableView, heightForHeaderInSection section: Int) -> CGFloat {
        // 最初の節には見出しがないので、上に空きを作らない。
        switch section {
        case 0: 8
        case 1: drawing == nil ? .leastNonzeroMagnitude : 8
        default: UITableView.automaticDimension
        }
    }

    override func tableView(_ tableView: UITableView, heightForFooterInSection section: Int) -> CGFloat {
        section == 1 && drawing == nil ? .leastNonzeroMagnitude : UITableView.automaticDimension
    }

    /// 絵の行の中の、絵の幅（inset grouped の行の幅から、左右の余白を引いたもの）。
    private var drawingWidth: CGFloat {
        tableView.bounds.width - tableView.layoutMargins.left - tableView.layoutMargins.right - 24
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        if indexPath.section == 0, isMessageRow(indexPath.row) { return 150 }
        guard indexPath.section == 1, let drawing else { return UITableView.automaticDimension }
        return drawing.height(for: drawingWidth) + 20
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        // 幅が変われば、絵は左右と上下で並べ替わり、高さも変わる。
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.tableView.reloadSections([1], with: .none) }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: nil)
        cell.selectionStyle = .none
        if indexPath.section == 0 {
            var content = UIListContentConfiguration.valueCell()
            let warning = indexPath.row - (pickers.count + (field == nil ? 0 : 1) + (message == nil ? 0 : 1))
            if warning >= 0 {
                var content = cell.defaultContentConfiguration()
                content.image = UIImage(systemName: "exclamationmark.triangle.fill")
                content.imageProperties.tintColor = .systemOrange
                content.text = warnings[warning]
                content.textProperties.font = .preferredFont(forTextStyle: .subheadline)
                content.textProperties.color = .systemOrange
                cell.contentConfiguration = content
                return cell
            }
            if isMessageRow(indexPath.row) {
                messageView.removeFromSuperview()
                messageView.frame = cell.contentView.bounds.insetBy(dx: 12, dy: 4)
                messageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                cell.contentView.addSubview(messageView)
                return cell
            }
            if indexPath.row < pickers.count {
                let index = indexPath.row
                content.text = pickers[index].title
                content.textProperties.numberOfLines = 1
                let button = UIButton(configuration: .plain())
                button.menu = UIMenu(children: pickers[index].options.enumerated().map { option in
                    UIAction(title: option.element, state: option.offset == pickers[index].selected ? .on : .off) { [weak self] _ in
                        self?.pickers[index].selected = option.offset
                        self?.changed()
                    }
                })
                button.showsMenuAsPrimaryAction = true
                button.changesSelectionAsPrimaryAction = true
                button.configuration?.titleLineBreakMode = .byTruncatingTail
                button.sizeToFit()
                // 選んだものの名前が長いときは、見出しの分を残して末尾を切る。
                button.frame.size.width = min(button.frame.width, max(tableView.bounds.width - 190, 120))
                cell.accessoryView = button
            } else if let field {
                content.text = field.title
                textField.frame.size = CGSize(width: 220, height: 34)
                textField.textAlignment = .right
                cell.accessoryView = textField
            }
            cell.contentConfiguration = content
            return cell
        }
        if indexPath.section == 1, let drawing {
            drawing.removeFromSuperview()
            drawing.frame = cell.contentView.bounds.insetBy(dx: 12, dy: 10)
            drawing.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cell.contentView.addSubview(drawing)
            return cell
        }
        let range = lists[indexPath.section - 2].range
        var content = cell.defaultContentConfiguration()
        let row = indexPath.row - allChangesRows(indexPath.section)
        if row < 0, let all = allChanges {
            content.text = all.title
            content.secondaryText = "From the upstream to the tip, all files"
            content.secondaryTextProperties.color = .secondaryLabel
            cell.accessoryType = .disclosureIndicator
        } else if range.commits.isEmpty {
            content.text = L("None")
            content.textProperties.color = .secondaryLabel
        } else if row < range.commits.count {
            let commit = range.commits[row]
            if repository != nil { cell.accessoryType = .disclosureIndicator }
            content.text = commit.subject
            content.textProperties.numberOfLines = 1
            let date = Date(timeIntervalSince1970: TimeInterval(commit.time))
            content.secondaryText = "\(commit.oid.prefix(8)) · \(commit.author) · \(date.formatted(date: .abbreviated, time: .shortened))"
            content.secondaryTextProperties.color = .secondaryLabel
        } else {
            content.text = L("and %ld more", range.count - range.commits.count)
            content.textProperties.color = .secondaryLabel
        }
        cell.contentConfiguration = content
        return cell
    }

    /// 最初の節の最後の行がメッセージの欄。
    private func isMessageRow(_ row: Int) -> Bool {
        message != nil && row == pickers.count + (field == nil ? 0 : 1)
    }

    /// `host` の上にシートとして出す。
    func present(on host: UIViewController) {
        let navigation = UINavigationController(rootViewController: self)
        navigation.modalPresentationStyle = .formSheet
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        navigation.sheetPresentationController?.prefersGrabberVisible = true
        // 外を押して閉じたときも Cancel と同じに扱う。
        navigation.presentationController?.delegate = self
        host.present(navigation, animated: true)
    }
}

extension SyncSheet: UITextViewDelegate {
    func textViewDidChange(_ textView: UITextView) { changed() }
}

extension SyncSheet: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard !answered else { return }
        answered = true
        completion?(.cancel, self)
    }
}

/// ツールバーの操作（ブランチの切り替え・Fetch・Pull・Push）。History と Working Copy のバーに同じボタンを出す。
/// 状態は SSH 先から読むので、読むのも実行するのも裏のスレッドで行う。
@MainActor
final class RepositoryActions {
    let repository: Repository
    /// シートを出す先。
    weak var host: UIViewController?
    /// 設定（リモートのシートが接続の確認に使う）。
    weak var settings: RepositorySettingsModel?
    /// 操作でリポジトリが変わったとき（History・Working Copy・サイドバーを読み直す）。
    var onChanged: (() -> Void)?
    /// merge・rebase などの途中かどうかと、残っているコンフリクトの数が変わったかもしれない（窓の下の帯に出す）。
    /// `withoutMarkers` はマーカーの残っていないコンフリクトのファイル（rerere・ほかのエディタが解いた）。
    var onSequence: ((_ sequence: SequenceInfo?, _ conflicts: Int, _ withoutMarkers: [String]) -> Void)?
    /// 上流より進んでいる・遅れているコミットの数が分かった（題に出す）。
    var onTracking: ((_ ahead: Int, _ behind: Int) -> Void)?
    /// AI の欄を開け閉めする（AI を使う設定のときだけ、バーの右端にボタンを出す）。
    var onShowAssistant: (() -> Void)? {
        didSet { bars.compactMap(\.item).forEach(layout) }
    }
    /// Fetch の長押しの Refresh・Rebuild History・Verify Signatures Again（macOS の Refresh の ▾）。
    var onRefresh: (() -> Void)?
    var onRebuildHistory: (() -> Void)?
    var onVerifySignaturesAgain: (() -> Void)?
    /// 開いたリポジトリの SSH 先の上のパス（New Worktree のフォルダの既定に使う）。
    var repositoryPath = ""
    /// 開いたリポジトリの場所（最近切り替えたブランチを覚える鍵）。
    var location = ""
    /// 最後に読んだ worktree の一覧（サイドバーに出す）。
    var worktrees: [WorktreeInfo] = []
    /// origin（なければ最初のリモート）が GitHub なら、そのリポジトリとリモートの名前、プルリクエストを出す先
    /// （SSH 先の gh で読めたとき）。GitHub の操作（Open on GitHub・Create Pull Request…）に使う。
    var gitHub: GitHubLink?
    /// GitHub を読み直す（プルリクエストを作った後。30 秒待たずに）。
    var onReloadGitHub: (() -> Void)?
    /// worktree をリポジトリとして開く（SSH 先の上のパス）。
    var onOpenWorktree: ((String) -> Void)?
    /// SSH 先のそのパスのリポジトリを新しい窓で開く（iPad）。
    var onOpenInNewWindow: ((String) -> Void)?
    /// SSH 先のそのパスのリポジトリを開き、この画面と替える（clone したもの）。
    var onOpenRepository: ((String) -> Void)?
    /// History に切り替えて HEAD のコミットを選ぶ（ブランチの名前の長押し）。
    var onGoToHead: (() -> Void)?
    /// History の範囲の選択（今のブランチのボタンの長押しに足す）。
    var historyScopeMenu: (() -> [UIMenuElement])?
    /// History で選んでいるコミット（Merge・Rebase の相手の候補。History を出していなければ nil）。
    var selectedCommit: (() -> (hex: String, subject: String)?)?
    /// Display のメニューの、merge をすべてたたむ・開く。
    var historyFoldMenu: (() -> [UIMenuElement])?
    /// Working Copy を出す（失敗の「Open Working Copy」）。
    var onShowWorkingCopy: (() -> Void)?
    /// Range Diff を開く（範囲で比べる。nil ならブランチ（nil は今のブランチ）を前の版と）。
    var onRangeDiff: ((_ ranges: [String]?, _ previousOf: String?) -> Void)?
    private var running = 0
    /// commit-graph を書いている・書いている間にもう一度呼ばれた。
    private var commitGraphUpdate: (running: Bool, again: Bool) = (false, false)

    /// Settings で選ばれていれば、commit-graph を裏で最新にする（なければ書き出し、あれば増えた分だけ書き足す。
    /// macOS と同じ）。開いたときと fetch・pull の後に呼ぶ。書いている間に呼ばれたら、終わってからもう一度。
    func updateCommitGraph() {
        guard AppSettings.writeCommitGraph else { return }
        guard !commitGraphUpdate.running else {
            commitGraphUpdate.again = true
            return
        }
        commitGraphUpdate = (true, false)
        DispatchQueue.global(qos: .utility).async { [repository] in
            let result = Result { try repository.updateCommitGraph() }
            DispatchQueue.main.async { [self] in
                switch result {
                case let .success(written): if written { NSLog("commit-graph を書き出した") }
                case let .failure(error): NSLog("commit-graph を書き出せない: \(error)")
                }
                let again = commitGraphUpdate.again
                commitGraphUpdate = (false, false)
                if again { updateCommitGraph() }
            }
        }
    }
    private var status: WorkingStatus?
    /// 今のブランチ（detached HEAD なら nil。最後に読んだ状態）。
    var currentBranch: String? { status?.branch }
    /// 次に Undo される操作の名前（なければ nil）。
    private var undoLabel: String?
    private var outgoing = 0
    private var incoming = 0
    private var bars: [WeakItem] = []

    private struct WeakItem { weak var item: UINavigationItem? }

    init(repository: Repository) {
        self.repository = repository
        // ほかの窓で選び直しても並べ直す。
        NotificationCenter.default.addObserver(forName: ToolbarTool.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.bars.compactMap(\.item).forEach { self?.layout($0) } }
        }
    }

    /// `item` のバーにボタンを置く（今の状態は `refresh` で入れる）。
    func install(on item: UINavigationItem) {
        bars.append(WeakItem(item: item))
        item.leftItemsSupplementBackButton = true
        layout(item)
    }

    /// 今のブランチと、送る・取り込むコミットの数を読み直してボタンに出す。
    func refresh() {
        DispatchQueue.global(qos: .utility).async { [repository] in
            let status = try? repository.loadStatus()
            let sequence = (try? repository.sequence()) ?? nil
            let withoutMarkers = Self.conflictsWithoutMarkers(repository, status: status)
            let undo = (try? repository.undoPeek())??.label
            var counts = (0, 0)
            if let upstream = status?.upstream {
                func count(_ base: String, _ tip: String) -> Int {
                    (try? repository.info(["op": "between", "base": base, "tip": tip, "limit": 1], as: CommitRange.self))?.count ?? 0
                }
                counts = (count(upstream, "HEAD"), count("HEAD", upstream))
            }
            DispatchQueue.main.async { [self] in
                self.status = status
                if let branch = status?.branch { rememberBranch(branch) }
                undoLabel = undo
                (outgoing, incoming) = counts
                onTracking?(outgoing, incoming)
                bars.compactMap(\.item).forEach(layout)
                onSequence?(sequence, status?.items.filter { $0.kind == .unmerged }.count ?? 0, withoutMarkers)
            }
        }
    }

    /// コンフリクトのファイルのうち、マーカーの残っていないもの（macOS の帯の Mark … Resolved の元）。コンフリクトが
    /// なければ聞かない。裏のスレッドで呼ぶ。
    nonisolated static func conflictsWithoutMarkers(_ repository: Repository, status: WorkingStatus?) -> [String] {
        let conflicted = Set(status?.items.filter { $0.kind == .unmerged }.map(\.path) ?? [])
        guard !conflicted.isEmpty else { return [] }
        struct State: Decodable { let path: String; let markers: Int }
        struct Files: Decodable { let files: [State] }
        let files = (try? repository.info(["op": "conflictFiles"], as: Files.self))?.files ?? []
        return files.filter { $0.markers == 0 && conflicted.contains($0.path) }.map(\.path).sorted()
    }

    /// マーカーの残っていないコンフリクトのファイルを解決済みにする（stage する。macOS の帯のボタン）。
    func markResolved(_ paths: [String]) {
        DispatchQueue.global(qos: .userInitiated).async { [repository] in
            let result = Result { try repository.stage(paths: paths) }
            DispatchQueue.main.async { [self] in
                if case let .failure(error) = result { inform("Couldn’t Mark Resolved", "\(error)") }
                refresh()
                onChanged?()
            }
        }
    }

    /// 途中の操作だけを読み直す（Working Copy で stage してコンフリクトを解いたときなど）。
    func refreshSequence() {
        DispatchQueue.global(qos: .utility).async { [repository] in
            let status = try? repository.loadStatus()
            let sequence = (try? repository.sequence()) ?? nil
            let withoutMarkers = Self.conflictsWithoutMarkers(repository, status: status)
            DispatchQueue.main.async { [self] in
                onSequence?(sequence, status?.items.filter { $0.kind == .unmerged }.count ?? 0, withoutMarkers)
            }
        }
    }

    private func layout(_ item: UINavigationItem) {
        // 今のブランチの名前（macOS のツールバーのブランチの切り替えと同じく、名前そのものを押す）。
        let branch = UIBarButtonItem(
            title: status.map { $0.branch ?? "Detached HEAD" } ?? "…",
            primaryAction: UIAction { [weak self] _ in self?.switchBranch() },
            menu: UIMenu(children: [
                UIAction(title: L("Go to HEAD"), image: UIImage(systemName: "scope")) { [weak self] _ in self?.onGoToHead?() },
                UIDeferredMenuElement.uncached { [weak self] provide in
                    provide([UIMenu(title: "History", options: .displayInline, children: self?.historyScopeMenu?() ?? [])])
                },
                // History の並び順と行の項目（macOS の History の上の表示のボタン）。
                UIDeferredMenuElement.uncached { [weak self] provide in
                    provide([HistoryDisplay.menu(folds: self?.historyFoldMenu?() ?? [])])
                },
            ]))
        // 長押しで、読み直しの 3 つ（macOS の Refresh の ▾。iOS は Refresh のボタンを置く場所がないので）。
        let fetch = UIBarButtonItem(
            title: "Fetch", image: UIImage(systemName: "arrow.trianglehead.2.clockwise"),
            primaryAction: UIAction { [weak self] _ in self?.fetch() },
            menu: UIMenu(children: [
                UIAction(title: L("Refresh"), image: UIImage(systemName: "arrow.clockwise")) { [weak self] _ in self?.onRefresh?() },
                UIAction(title: L("Rebuild History"), image: UIImage(systemName: "arrow.triangle.2.circlepath")) { [weak self] _ in
                    self?.onRebuildHistory?()
                },
                UIAction(title: L("Verify Signatures Again"), image: UIImage(systemName: "checkmark.seal")) { [weak self] _ in
                    self?.onVerifySignaturesAgain?()
                },
                // bundle（macOS の Repository > Save Repository as Bundle…。iOS はメニューバーがないのでここに置く）。
                UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Save Repository as Bundle…"), image: UIImage(systemName: "shippingbox")) { [weak self] _ in
                        self?.saveBundle(refs: [], names: [], label: "all")
                    },
                    UIAction(title: L("Fetch from Bundle…"), image: UIImage(systemName: "shippingbox.and.arrow.backward")) { [weak self] _ in
                        self?.fetchFromBundle()
                    },
                ]),
                // clone（macOS の File > Clone…。今の SSH 先に clone する）。
                UIMenu(options: .displayInline, children: [
                    UIAction(title: "Clone…", image: UIImage(systemName: "square.and.arrow.down.on.square")) { [weak self] _ in
                        self?.cloneRepository()
                    },
                ]),
                // パッチ（macOS の Repository › Apply Patch…）。
                UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Apply Patch…"), image: UIImage(systemName: "doc.badge.plus")) { [weak self] _ in
                        self?.chooseAndApplyPatches()
                    },
                ]),
                // ツールバーのボタンを選ぶ（macOS の View > Customize Toolbar…。タッチではここから）。
                UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Customize Toolbar…"), image: UIImage(systemName: "slider.horizontal.3")) { [weak self] _ in
                        self?.customizeToolbar()
                    },
                ]),
            ]))
        // detached HEAD では Pull・Push はできない。macOS は押せなくして理由をツールチップに出すが、タッチでは
        // 押せないボタンの理由を読めないので、薄く描いたまま押せるようにし、押したら理由を言う。
        let detached = status != nil && status?.branch == nil
        let detachedReason = "HEAD is detached. Switch to a branch first."
        let pull = UIBarButtonItem(
            title: "Pull", image: UIImage(systemName: "arrow.down"), primaryAction: UIAction { [weak self] _ in
                detached ? self?.inform(L("Can’t Pull"), detachedReason) : self?.pull()
            })
        let push = UIBarButtonItem(
            title: "Push", image: UIImage(systemName: "arrow.up"), primaryAction: UIAction { [weak self] _ in
                detached ? self?.inform("Can’t Push", detachedReason) : self?.push()
            })
        if detached {
            pull.tintColor = .tertiaryLabel
            push.tintColor = .tertiaryLabel
        }
        if #available(iOS 26.0, *) {
            pull.badge = incoming > 0 ? .count(incoming) : nil
            push.badge = outgoing > 0 ? .count(outgoing) : nil
        }
        // 最後の操作を戻す（macOS のツールバーの Undo と同じ。戻すものがなければ押せない）。
        let undo = UIBarButtonItem(
            title: L("Undo"), image: UIImage(systemName: "arrow.uturn.backward"),
            primaryAction: UIAction { [weak self] _ in self?.undoWithConfirmation() })
        // 戻すものがないときも同じく、薄く描いて押したら「Nothing to Undo」と言う（undoWithConfirmation が言う）。
        undo.isEnabled = running == 0
        if undoLabel == nil { undo.tintColor = .tertiaryLabel }
        undo.accessibilityHint = undoLabel.map { L("Undo: %@", $0) } ?? L("Nothing to Undo")
        func tool(_ title: String, _ symbol: String, _ label: String, _ action: @escaping () -> Void) -> UIBarButtonItem {
            let tool = UIBarButtonItem(title: title, image: UIImage(systemName: symbol), primaryAction: UIAction { _ in action() })
            tool.accessibilityLabel = label
            return tool
        }
        let host = host as? RepositoryViewController
        // 実行中の印（macOS の Activity の回るもの）。2 つ以上なら回るものの横に数も出す。
        func spinner(_ button: UIButton?) -> UIBarButtonItem {
            let spinner = UIActivityIndicatorView(style: .medium)
            spinner.startAnimating()
            let stack = UIStackView(arrangedSubviews: [spinner])
            stack.spacing = 4
            if running > 1 {
                let count = UILabel()
                count.text = "\(running)"
                count.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .semibold)
                count.textColor = .secondaryLabel
                stack.addArrangedSubview(count)
            }
            if let button { stack.addArrangedSubview(button) }
            stack.isAccessibilityElement = button == nil
            stack.accessibilityLabel = L("%ld operations running", Int(running))
            return UIBarButtonItem(customView: stack)
        }
        // Activity（macOS と同じく、実行中は回るものを添え、押すと Activity の画面）。
        let activity: UIBarButtonItem
        if running > 0 {
            var configuration = UIButton.Configuration.plain()
            if ToolbarTool.textOnly { configuration.title = "Activity" } else { configuration.image = UIImage(systemName: ToolbarTool.activity.symbol) }
            let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in host?.keyActivity() })
            button.accessibilityLabel = L("%ld operations running (click for Activity)", Int(running))
            activity = spinner(button)
        } else {
            activity = tool("Activity", ToolbarTool.activity.symbol, "Activity") { host?.keyActivity() }
        }
        // Refresh（押せば読み直し、長押しで History を作り直すか、署名を検証し直す。macOS の Refresh の ▾）。
        let refresh = UIBarButtonItem(
            title: L("Refresh"), image: UIImage(systemName: ToolbarTool.refresh.symbol),
            primaryAction: UIAction { [weak self] _ in self?.onRefresh?() },
            menu: UIMenu(children: [
                UIAction(title: L("Rebuild History"), image: UIImage(systemName: "arrow.triangle.2.circlepath")) { [weak self] _ in
                    self?.onRebuildHistory?()
                },
                UIAction(title: L("Verify Signatures Again"), image: UIImage(systemName: "checkmark.seal")) { [weak self] _ in
                    self?.onVerifySignaturesAgain?()
                },
            ]))
        // More（macOS の More と同じ並びの、どこからでも届く操作。iOS にあるものだけ）。
        let more = UIBarButtonItem(title: L("More"), image: UIImage(systemName: ToolbarTool.more.symbol), menu: Self.moreMenu(host))
        // 今のリポジトリ（macOS と同じく押すとほかのリポジトリに切り替える。History の題の名前と同じメニュー）。
        let repository = UIBarButtonItem(
            title: host?.repositoryName ?? "Repository", menu: host?.repositorySwitcherMenu)
        repository.accessibilityHint = L("Switch Repository")
        var tools: [ToolbarTool: UIBarButtonItem] = [
            .branch: branch, .repository: repository,
            .repositories: tool("Repositories", ToolbarTool.repositories.symbol, "Repositories") { host?.keyRepositories() },
            .search: tool(L("Search"), ToolbarTool.search.symbol, L("Find in History")) { host?.keyFindInHistory() },
            .undo: undo, .fetch: fetch, .pull: pull, .push: push,
            .merge: tool(ToolbarTool.merge.title, ToolbarTool.merge.symbol, L("Merge into the Current Branch")) { [weak self] in
                self?.chooseAndIntegrate(rebase: false)
            },
            .rebase: tool(ToolbarTool.rebase.title, ToolbarTool.rebase.symbol, L("Rebase the Current Branch")) { [weak self] in
                self?.chooseAndIntegrate(rebase: true)
            },
            .stash: tool(ToolbarTool.stash.title, ToolbarTool.stash.symbol, L("Stash Changes…")) { [weak self] in self?.stash() },
            .pop: tool(ToolbarTool.pop.title, ToolbarTool.pop.symbol, L("Pop Latest Stash")) { [weak self] in self?.popLatestStash() },
            .newBranch: tool(ToolbarTool.newBranch.title, ToolbarTool.newBranch.symbol, L("New Branch…")) { [weak self] in
                self?.newBranch()
            },
            .activity: activity, .refresh: refresh, .more: more,
        ]
        if let onShowAssistant, AssistSettings.assistant != .none {
            let ai = UIBarButtonItem(title: "AI", image: UIImage(systemName: "sparkles"), primaryAction: UIAction { _ in onShowAssistant() })
            ai.accessibilityLabel = L("Show AI")
            tools[.assistant] = ai
        }
        // Text Only なら文字だけ（タイトルはどのボタンにもある）。
        if ToolbarTool.textOnly { tools.values.forEach { $0.image = nil } }
        // 並べるものとその順は Customize Toolbar… で選ぶ（macOS のツールバーのカスタマイズと同じ。どの窓でも同じ）。
        // 最初の伸びる間の前はバーの左、後は右に寄せる（右は右から並ぶので逆にする）。スペースは置くたびに新しく作る。
        let chosen = ToolbarTool.chosen
        let split = chosen.firstIndex(of: .flexibleSpace)
        func items(_ part: ArraySlice<ToolbarTool>) -> [UIBarButtonItem] {
            part.compactMap { $0 == .space ? .fixedSpace(12) : $0 == .flexibleSpace ? .flexibleSpace() : tools[$0] }
        }
        var left = items(chosen[..<(split ?? chosen.endIndex)])
        var right = Array(items(split.map { chosen[($0 + 1)...] } ?? []).reversed())
        // Activity を置いていなければ、実行中の印は右のいちばん左（なければ左の終わり）に出す。
        if running > 0, !chosen.contains(.activity) {
            if split == nil { left.append(spinner(nil)) } else { right.append(spinner(nil)) }
        }
        item.leftBarButtonItems = left
        item.rightBarButtonItems = right
    }

    /// More のメニュー（macOS の More と同じ並び。iOS にある操作だけ、ショートカットのメニューと同じ名前で）。
    private static func moreMenu(_ host: RepositoryViewController?) -> UIMenu {
        let table: [CommandTable.Entry?] = [
            CommandTable.newWorktree, CommandTable.pruneWorktrees, nil,
            CommandTable.createPullRequest, CommandTable.openOnGithub, nil,
            CommandTable.openInTerminal, CommandTable.openInEditor, CommandTable.revealInFiles, nil,
            CommandTable.rebuildHistory, CommandTable.verifySignaturesAgain, nil,
            CommandTable.repositorySettings, CommandTable.activity, CommandTable.settings,
        ]
        var sections: [[UIMenuElement]] = [[]]
        for entry in table {
            guard let entry else { sections.append([]); continue }
            guard let selector = AppDelegate.commandActions[entry.id], let host, host.responds(to: selector),
                  host.canPerformAction(selector, withSender: nil) else { continue }
            sections[sections.count - 1].append(UIAction(title: entry.localized ? L(entry.title) : entry.title) { [weak host] _ in
                UIApplication.shared.sendAction(selector, to: host, from: nil, for: nil)
            })
        }
        return UIMenu(title: L("More"), children: sections.filter { !$0.isEmpty }.map { UIMenu(options: .displayInline, children: $0) })
    }

    /// Merge・Rebase のボタンとメニュー（⌥⌘M・⌥⌘R）: 取り込むブランチを選んでから、それぞれの確認に進む（macOS のツールバーの
    /// Merge・Rebase。iOS で選べるのはブランチ）。
    func chooseAndIntegrate(rebase: Bool) {
        guard let current = status?.branch else {
            return inform(rebase ? "Can’t Rebase" : "Can’t Merge", "HEAD is detached. Switch to a branch first.")
        }
        read("Couldn’t Read Branches", { [repository] in try repository.loadRefs() }) { [self] refs in
            let picker = BranchPicker(
                refs: refs, recent: recentBranches, title: rebase ? L("Rebase %@ onto", current) : L("Merge into %@", "\(current)"), offersNew: false,
                selectedCommit: selectedCommit?())
            picker.onPick = { [self] target in
                switch target {
                case let .local(name), let .remote(name), let .revision(name):
                    rebase ? self.rebase(current, onto: name) : merge(name, into: current)
                case .new, .create:
                    break
                }
            }
            let navigation = UINavigationController(rootViewController: picker)
            navigation.modalPresentationStyle = .formSheet
            navigation.sheetPresentationController?.detents = [.medium(), .large()]
            navigation.sheetPresentationController?.prefersGrabberVisible = true
            host?.present(navigation, animated: true)
        }
    }

    // MARK: - 実行

    /// 命令を順に実行し、終わったら読み直す。失敗すれば `failure` を題にして知らせる。
    /// `succeeded` は成功したときだけ（続けて読み直してから聞くときなど）。
    /// `recover` は失敗を引き受けたら true を返す（知らせない）。`finished` は成功したときの最後の命令の答え。
    func perform(_ commands: [[String: Any]], failure: String, done: (() -> Void)? = nil, succeeded: (() -> Void)? = nil,
                 recover: ((Error) -> Bool)? = nil, finished: ((CommandResult) -> Void)? = nil) {
        guard let json = try? commands.map(Repository.json) else { return }
        running += 1
        bars.compactMap(\.item).forEach(layout)
        DispatchQueue.global(qos: .userInitiated).async { [repository] in
            // 失敗した命令（「Try Again」で同じものを実行する）。
            var failed: Int?
            let result = Result { () -> CommandResult? in
                var last: CommandResult?
                for (i, command) in json.enumerated() {
                    failed = i
                    last = try repository.run(json: command)
                }
                failed = nil
                return last
            }
            DispatchQueue.main.async { [self] in
                running -= 1
                if case let .failure(error) = result, recover?(error) != true {
                    showFailure(OperationFailure(error, command: failed.map { commands[$0] }), title: failure)
                }
                done?()
                if case let .success(last) = result {
                    if let command = commands.last { operationSucceeded(command) }
                    if commands.contains(where: { ["fetch", "pull"].contains($0["op"] as? String) }) { updateCommitGraph() }
                    succeeded?()
                    if let last { finished?(last) }
                }
                onChanged?()
                refresh()
            }
        }
    }

    /// 裏で読んでから、表で続ける。読めなければ知らせる。
    func read<T>(_ failure: String, _ work: @escaping () throws -> T, then: @escaping (T) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result(catching: work)
            DispatchQueue.main.async { [self] in
                switch result {
                case let .success(value): then(value)
                case let .failure(error): inform(failure, "\(error)")
                }
            }
        }
    }

    /// 操作が終わった: 何をしたかを一言、数秒だけ出す（macOS のステータスバーと同じ。知らせる値打ちのある操作だけ）。
    private func operationSucceeded(_ command: [String: Any]) {
        let s = { (key: String) in command[key] as? String ?? "" }
        let branch = currentBranch ?? "HEAD"
        let text: String? = switch s("op") {
        case "fetch": L("Fetched")
        case "pull": L("Pulled into %@", "\(branch)")
        case "push": "Pushed \(s("branch")) to \(s("remote"))/\(s("remoteBranch"))"
        case "merge": L("Merged into %@", "\(branch)")
        case "mergeInto": "Merged \(s("rev")) into \(s("target"))"
        case "rebase": "Rebased onto \(s("onto"))"
        case "checkout": "Checked out \(s("branch"))"
        case "track": "Checked out \(s("remoteBranch"))"
        case "stashPush": L("Stashed the changes")
        case "stashApply": "Applied \(s("name"))"
        case "deleteBranch": "Deleted \(s("name"))"
        case "undo": L("Undone")
        default: nil
        }
        guard let text, let view = (host?.navigationController ?? host)?.view else { return }
        Toast.show(text, in: view)
    }

    /// 操作の失敗を知らせる（macOS の失敗の帯と同じ中身）。何が失敗したか（題）、なぜか（要点）、次にできること
    /// （ボタン）。git の全文とどうすればよいかは Details。取り消したときは短く。
    func showFailure(_ failure: OperationFailure, title: String) {
        if CoreLanguage.isCancelled(failure.message) {
            return Toast.show(L("Operation Cancelled"), symbol: "stop.circle", in: (host?.navigationController ?? host)?.view ?? UIView())
        }
        let alert = UIAlertController(title: title, message: failure.summary, preferredStyle: .alert)
        for remedy in failure.remedies(local: false) {
            alert.addAction(UIAlertAction(title: remedy.title, style: .default) { [weak self] _ in self?.run(remedy, failure, title: title) })
        }
        alert.addAction(UIAlertAction(title: L("Details"), style: .default) { [weak self] _ in
            let text = [failure.kind == nil ? nil : failure.summary, failure.advice, failure.message]
                .compactMap { $0 }.joined(separator: "\n\n")
            self?.inform(title, text)
        })
        alert.addAction(UIAlertAction(title: "OK", style: .cancel))
        host?.present(alert, animated: true)
    }

    private func run(_ remedy: OperationFailure.Remedy, _ failure: OperationFailure, title: String) {
        switch remedy {
        case let .openWorktree(path): onOpenWorktree?(path)
        case .openTerminal: break
        case .retry: if let command = failure.command { perform([command], failure: title) }
        case .pull: pull()
        case .workingCopy: onShowWorkingCopy?()
        case .setUpstream: if let branch = currentBranch { publish(branch: branch) }
        }
    }

    func inform(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        host?.present(alert, animated: true)
    }

    func ask(_ title: String, _ message: String?, actions: [(String, UIAlertAction.Style, () -> Void)]) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        for (name, style, action) in actions { alert.addAction(UIAlertAction(title: name, style: style) { _ in action() }) }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        host?.present(alert, animated: true)
    }

    nonisolated private struct Remotes: Decodable { struct Remote: Decodable { let name: String }; let remotes: [Remote] }

    nonisolated private func remotes() throws -> [String] { try repository.info(["op": "remotes"], as: Remotes.self).remotes.map(\.name) }

    // MARK: - Fetch

    /// Settings の「Fetch automatically」の間隔で、開いている間に裏で fetch する（macOS と同じ。成功は知らせず、
    /// 失敗だけ知らせる）。ほかの操作の途中なら、この回は飛ばす。
    func autoFetch() {
        guard running == 0 else { return }
        DispatchQueue.global(qos: .utility).async { [repository] in
            let result = Result { try repository.run(json: #"{"op":"fetch"}"#) }
            DispatchQueue.main.async { [self] in
                if case let .failure(error) = result {
                    showFailure(OperationFailure(error, command: ["op": "fetch"]), title: L("Couldn’t Fetch Automatically"))
                } else {
                    updateCommitGraph()
                }
                onChanged?()
                refresh()
            }
        }
    }

    /// どこから取るかを確かめてから取る（リモートがいくつもあれば、すべてか 1 つかを選ぶ）。
    func fetch() {
        struct Entries: Decodable { struct Entry: Decodable { let key: String; let value: String }; let entries: [Entry] }
        read(L("Couldn’t Fetch"), { [repository] in
            (try self.remotes(), (try? repository.info(["op": "configList"], as: Entries.self))?.entries ?? [])
        }) { [self] remotes, entries in
            guard !remotes.isEmpty else { return inform("Can’t Fetch", "This repository has no remotes.") }
            // 片づけるかは git と同じく、リモートの remote.<name>.prune、なければ fetch.prune（macOS と同じ）。
            let value = { (key: String) in entries.last { $0.key.lowercased() == key.lowercased() }?.value.lowercased() }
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
                return names.count == chosen.count ? L("Remote branches deleted there are removed here too (%@).", "\(settings)")
                    : L("Remote branches deleted on %1$@ are removed here too (%2$@).", ListFormatter.localizedString(byJoining: names), settings)
            }
            if remotes.count == 1 {
                let line = pruneLine(remotes)
                return ask(L("Fetch from %@?", "\(remotes[0])"), line.isEmpty ? nil : line, actions: [("Fetch", .default, { [self] in
                    perform([["op": "fetch"]], failure: L("Couldn’t Fetch"))
                })])
            }
            let sheet = SyncSheet(title: L("Fetch?"), ok: "Fetch")
            sheet.pickers = [.init(title: L("From"), options: ["All Remotes (\(remotes.joined(separator: ", ")))"] + remotes)]
            sheet.note = pruneLine(remotes)
            sheet.update = { sheet in
                let picked = sheet.pickers[0].selected
                sheet.note = pruneLine(picked > 0 ? [remotes[picked - 1]] : remotes)
            }
            sheet.completion = { [self] choice, sheet in
                guard choice == .ok else { return }
                var command: [String: Any] = ["op": "fetch"]
                let picked = sheet.pickers[0].selected
                if picked > 0 { command["remote"] = remotes[picked - 1] }
                perform([command], failure: L("Couldn’t Fetch"))
            }
            if let host { sheet.present(on: host) }
        }
    }

    // MARK: - Pull・Push の前に読むもの

    nonisolated private struct SyncState {
        let status: WorkingStatus
        /// 送る・取り込むブランチ（今のブランチか、サイドバーで選んだほかのブランチ。detached HEAD なら nil）。
        let branch: String?
        let refs: Refs
        /// 上流（消えていれば nil）。
        let upstream: String?
        /// 上流になくて手元にある（push で送る）。
        let outgoing: CommitRange
        /// 上流にあって手元にない（pull で取り込む）。
        let incoming: CommitRange
        /// 上流のコミット（16 進、最後の Fetch の時点）。Force Push はリモートがこれのときだけ置き換える。
        let upstreamTarget: String?
    }

    /// `branch` を渡せば、checkout していないそのブランチについて（macOS のサイドバーの Upstream の節）。
    nonisolated private func syncState(branch: String? = nil) throws -> SyncState {
        let status = try repository.loadStatus()
        let refs = try repository.loadRefs()
        let name = branch ?? status.branch
        let current = name == status.branch
        // 上流が消えた（gone）ブランチは上流なしとして扱う（Publish・Pull で取り込み元を選ぶ）。
        let entry = name.flatMap { name in refs.items.first { $0.kind == .local && $0.name == name } }
        let upstream = entry.map { $0.gone ? nil : $0.detail } ?? (current ? status.upstream : nil)
        guard let upstream else {
            return SyncState(status: status, branch: name, refs: refs, upstream: nil, outgoing: .empty, incoming: .empty, upstreamTarget: nil)
        }
        let tip = current ? "HEAD" : name ?? "HEAD"
        func range(_ base: String, _ tip: String) throws -> CommitRange {
            try repository.info(["op": "between", "base": base, "tip": tip, "limit": 500], as: CommitRange.self)
        }
        let target = refs.items.first { $0.kind == .remote && $0.name == upstream }?.target
        return SyncState(
            status: status, branch: name, refs: refs, upstream: upstream, outgoing: try range(upstream, tip),
            incoming: try range(tip, upstream), upstreamTarget: target.map { $0.map { String(format: "%02x", $0) }.joined() })
    }

    // MARK: - Pull

    /// 取り込むコミットと取り込み方を見せてから取り込む。上流がなければ取り込み元を選び、それを上流にして取り込む。
    func pull() {
        struct Defaults: Decodable { let pull: String; let pullRefuses: String? }
        read(L("Couldn’t Pull"), { [repository] in
            let state = try self.syncState()
            let defaults = try? repository.info(["op": "syncDefaults"], as: Defaults.self)
            // 取り込み方ごとの前と後の絵の材料（取り込むものがあるときだけ。読めなければ絵なし）。
            var previews = PullPreviews()
            // 両方に新しいコミットがあるときだけ、取り込むとコンフリクトするかを調べる（macOS と同じ。fast-forward なら
            // 重ならない）。
            var forecast: MergeForecast?
            if let upstream = state.upstream, state.incoming.count > 0, state.outgoing.count > 0 {
                forecast = try? repository.info(["op": "predictMerge", "ours": "HEAD", "theirs": upstream], as: MergeForecast.self)
            }
            if let upstream = state.upstream, state.incoming.count > 0 {
                if state.outgoing.count == 0 {
                    previews.move = try? repository.info(
                        ["op": "movePreview", "from": "HEAD", "to": upstream, "branch": state.status.branch ?? ""], as: MovePreview.self)
                } else {
                    previews.merge = try? repository.info(
                        ["op": "mergePreview", "theirs": upstream, "ours": "HEAD", "ffSetting": "pull.ff"], as: MergePreview.self)
                    previews.rebase = try? repository.info(["op": "rewritePreview", "onto": upstream], as: RewritePreview.self)
                }
            }
            return (state, defaults, previews, forecast)
        }) { [self] state, defaults, previews, forecast in
            guard let branch = state.status.branch else { return inform(L("Can’t Pull"), L("HEAD is detached (on no branch).")) }
            let upstream = state.upstream
            var sources: [String] = []
            if upstream == nil {
                let remotes = state.refs.items.filter { $0.kind == .remote && !$0.name.hasSuffix("/HEAD") }.map(\.name)
                let same = { (name: String) in name.split(separator: "/", maxSplits: 1).last.map(String.init) == branch }
                sources = remotes.filter(same) + remotes.filter { !same($0) }
                guard !sources.isEmpty else {
                    return inform(L("No remote branch to pull from"), "Fetch, or add a remote in the repository’s settings.")
                }
            }
            let (outgoing, incoming) = (state.outgoing, state.incoming)
            let changed = state.status.items.filter { $0.kind != .untracked }.count
            let byGit = defaults.flatMap { PullMode(rawValue: $0.pull) } ?? .merge
            let unset = defaults?.pullRefuses != nil
            // 取り込み方を何も決めていなければ、git は分かれたブランチの pull を断る。
            let refused = upstream != nil && outgoing.count > 0
                && (incoming.count > 0 || defaults?.pullRefuses == "notFastForward") && unset
            let title = upstream.map { incoming.count > 0 ? L("Pull %@ from %@?", "\(commits(incoming.count))", "\($0)") : L("Pull from %@?", "\($0)") }
                ?? L("Pull into %@?", "\(branch)")
            let sheet = SyncSheet(title: title, ok: "Pull")
            if !sources.isEmpty { sheet.pickers.append(.init(title: L("From"), options: sources)) }
            let modes = PullMode.allCases
            sheet.pickers.append(.init(title: L("Integrate with"), options: modes.map {
                $0 == .git ? "\($0.title) (\(unset ? "not set" : byGit.title))" : $0.title
            }))
            if upstream != nil {
                sheet.lists = [(L("Commits to pull"), incoming), (L("Commits only here"), outgoing)]
            }
            let drawings = previews.drawings(branch: branch)
            sheet.update = { sheet in
                let mode = modes[sheet.pickers.last?.selected ?? 0]
                let method = mode == .git ? byGit : mode
                var lines: [String] = []
                var blocked: String?
                if upstream == nil {
                    lines.append(L("Sets %@ as the upstream, then pulls.", "\(sources[sheet.pickers[0].selected])"))
                } else if mode == .git && refused {
                    blocked = L("git won’t pull: the branches have diverged, and neither pull.rebase nor pull.ff says how to reconcile them. Choose Merge or Rebase for this pull (your settings stay as they are).")
                } else if incoming.count == 0 {
                    lines.append(L("Nothing new as of the last Fetch (Pull fetches first)."))
                } else if outgoing.count == 0 {
                    lines.append(L("Moves %@ forward (fast-forward).", "\(branch)"))
                } else {
                    switch method {
                    case .merge: lines.append("You have \(commits(outgoing.count, "local ")), so this makes a merge commit.")
                    case .rebase: lines.append("Your \(commits(outgoing.count, "local ")) \(outgoing.count == 1 ? "is" : "are") replayed on top (\(outgoing.count == 1 ? "its ID changes" : "their IDs change")).")
                    case .fastForwardOnly:
                        blocked = "Fast-Forward Only can’t pull these: you have \(commits(outgoing.count, "local ")). Choose Merge or Rebase."
                    case .git: break
                    }
                    // コンフリクトの見込み。rebase はコミットを 1 つずつ載せ直すので、最後の結果での目安。
                    if blocked == nil, let forecast {
                        lines.append(forecast.text + (method == .rebase ? "\nRebase applies the commits one at a time, so this is only an estimate." : ""))
                    }
                }
                if changed > 0 { lines.append(L("%ld files have uncommitted changes. Pull stops if the incoming changes touch them.", Int(changed))) }
                sheet.note = lines.joined(separator: "\n")
                sheet.blocked = blocked
                // 押せない取り込み方では今だけ、ほかは取り込み方の後の絵。
                sheet.drawing = blocked != nil ? drawings.now : method == .rebase ? drawings.rebase : drawings.merge
            }
            sheet.completion = { [self] choice, sheet in
                guard choice == .ok else { return }
                let pull: [String: Any] = ["op": "pull", "mode": modes[sheet.pickers.last?.selected ?? 0].rawValue]
                guard upstream == nil else { return perform([pull], failure: L("Couldn’t Pull")) }
                let picked = sources[sheet.pickers[0].selected]
                guard let slash = picked.firstIndex(of: "/") else { return }
                perform([
                    ["op": "configSet", "key": "branch.\(branch).remote", "value": String(picked[..<slash])],
                    ["op": "configSet", "key": "branch.\(branch).merge", "value": "refs/heads/" + String(picked[picked.index(after: slash)...])],
                    pull,
                ], failure: L("Couldn’t Pull"))
            }
            if let host { sheet.present(on: host) }
        }
    }

    // MARK: - Push

    /// 送るコミットを見せてから送る。上流が先に進んでいれば、消えるコミットを見せて Pull… か Force Push を選ばせる。
    /// 上流がなければ Publish（リモートと名前を選ぶ）。
    /// `branch` を渡せば、checkout していないそのブランチを送る（サイドバーのブランチのメニュー）。
    /// `then` は送り終えたとき（Create Pull Request… が、送ってから作る）。
    func push(branch: String? = nil, force: Bool = false, then: (() -> Void)? = nil) {
        read(L("Couldn’t Push"), { [repository] in
            let state = try self.syncState(branch: branch)
            // 送った後の形（上流の札が手元の先端へ。上流から消えるコミットは赤で）。
            let preview = state.upstream.flatMap { upstream in
                state.branch.flatMap { branch in
                    try? repository.info(["op": "movePreview", "from": upstream, "to": branch], as: MovePreview.self)
                }
            }
            // 送る範囲の両端と、Push の前の注意（macOS と同じ）。上流が先に進んでいれば、起点は分かれたところ
            // （いちばん古い送るコミットの親）。上流の先から比べると、上流にしかない変更まで送る変更に見える。
            var range: (base: Data, tip: Data)?
            var warnings: [String] = []
            if let upstream = state.upstream, state.outgoing.count > 0 {
                let local = state.branch.flatMap { name in state.refs.items.first { $0.kind == .local && $0.name == name } }
                let forked = state.incoming.count > 0 && state.outgoing.count == state.outgoing.commits.count
                let forkPoint = forked ? state.outgoing.commits.last.flatMap { oldest in
                    (try? repository.resolveCommit("\(oldest.oid)^")).flatMap { Data(hex: $0) }
                } : nil
                if let tip = local?.target ?? state.refs.head,
                   let base = forkPoint ?? state.refs.items.first(where: { $0.kind == .remote && $0.name == upstream })?.target {
                    range = (base, tip)
                    if let changes = try? repository.changes(from: base, to: tip) {
                        warnings = Self.pushWarnings(upstream: upstream, outgoing: state.outgoing, changes: changes)
                    }
                }
            }
            return (state, preview, range, warnings)
        }) { [self] state, preview, range, warnings in
            guard let branch = state.branch else { return inform("Can’t Push", L("HEAD is detached (on no branch).")) }
            guard let upstream = state.upstream else { return publish(branch: branch, state: state, then: then) }
            let (outgoing, incoming) = (state.outgoing, state.incoming)
            let diverged = !force && incoming.count > 0
            guard force || outgoing.count > 0 else {
                return inform(L("Nothing to push"), L("%@ has no commits that %@ doesn’t have (as of the last Fetch).", branch, upstream))
            }
            let replacing = force || diverged
            let title: String
            var note = ""
            if diverged {
                title = L("%@ has %ld commits you don’t have", upstream, incoming.count)
                note = L("Pull them first, or force push to replace them. Force Push can’t be undone.")
            } else if force {
                title = L("Force push %@?", "\(branch)")
                note = incoming.count > 0 ? L("%@ loses %ld commits. This can’t be undone.", upstream, incoming.count)
                    : L("It fails if %@ has moved since you last fetched.", "\(upstream)")
            } else {
                title = L("Push %@ to %@?", "\(commits(outgoing.count))", "\(upstream)")
            }
            let sheet = SyncSheet(title: title, ok: replacing ? "Force Push" : "Push", destructive: replacing,
                                  other: diverged ? L("Pull…") : nil)
            sheet.note = note
            if let drawing = preview?.drawing {
                sheet.drawing = MoveDrawingView(
                    drawing, moving: upstream, kind: "remote", afterTitle: replacing ? L("After the force push") : L("After the push"),
                    lostNote: L("removed from %@", "\(upstream)"), lostColor: .systemRed)
            }
            sheet.lists = [(L("Commits to send"), outgoing)]
            sheet.warnings = warnings
            sheet.repository = repository
            if let range { sheet.allChanges = (L("All changes to send (%ld)", Int(outgoing.count)), range.base, range.tip) }
            if replacing { sheet.lists.append((L("Commits %@ will lose", "\(upstream)"), incoming)) }
            sheet.completion = { [self] choice, _ in
                switch choice {
                case .ok:
                    guard let slash = upstream.firstIndex(of: "/") else { return }
                    var command: [String: Any] = [
                        "op": "push", "remote": String(upstream[..<slash]), "branch": branch,
                        "remoteBranch": String(upstream[upstream.index(after: slash)...]), "force": replacing, "setUpstream": false,
                    ]
                    if replacing, let expect = state.upstreamTarget { command["expect"] = expect }
                    perform([command], failure: L("Couldn’t Push"), succeeded: then)
                case .other: pullBranch(branch)
                case .cancel: break
                }
            }
            if let host { sheet.present(on: host) }
        }
    }

    /// Push の前の注意（macOS と同じ）。送るコミットの件名と、送る範囲で足すファイルから。
    nonisolated private static func pushWarnings(upstream: String, outgoing: CommitRange, changes: CommitChanges) -> [String] {
        var out: [String] = []
        let remoteBranch = upstream.split(separator: "/", maxSplits: 1).last.map(String.init) ?? upstream
        if ["main", "master", "trunk", "develop"].contains(remoteBranch) {
            out.append(L("This pushes straight to %@.", "\(upstream)"))
        }
        let unfinished = outgoing.commits.filter { c in
            let s = c.subject.lowercased()
            return s.hasPrefix("fixup!") || s.hasPrefix("squash!") || s.hasPrefix("amend!") || s.hasPrefix("wip") || s.contains(" wip ") || s.hasSuffix(" wip")
        }
        if !unfinished.isEmpty {
            out.append("\(unfinished.count) \(unfinished.count == 1 ? "commit looks" : "commits look") unfinished (fixup!, squash! or WIP).")
        }
        let secretLike = changes.items.filter { $0.kind == .added }.map(\.path).filter { path in
            let name = (path as NSString).lastPathComponent.lowercased()
            return name == ".env" || name.hasPrefix(".env.") || name.hasSuffix(".pem") || name.hasSuffix(".key")
                || name.hasSuffix(".p12") || name.hasSuffix(".pfx") || name.hasPrefix("id_rsa") || name.hasPrefix("id_ed25519")
                || name.contains("credential") || name.contains("secret")
        }
        if !secretLike.isEmpty {
            out.append("Adds files that may hold secrets: \(secretLike.prefix(3).joined(separator: ", "))")
        }
        // バイナリの追加。数えるのに blob を読むので、先頭の 100 ファイルまで。
        var binaries = 0
        for (i, item) in changes.items.prefix(100).enumerated() where item.kind == .added {
            if let diff = try? changes.diff(at: i), diff.isBinary { binaries += 1 }
        }
        if binaries > 0 { out.append("Adds \(binaries) binary \(binaries == 1 ? "file" : "files").") }
        return out
    }

    /// Commit and Push の Push（macOS と同じ）: 上流より遅れていなければ聞かずに送る。遅れていれば Push のシート、
    /// 上流がなければ Publish のシート。
    func pushWithoutAsking() {
        read(L("Couldn’t Push"), { try self.syncState() }) { [self] state in
            guard let branch = state.branch else { return inform("Can’t Push", L("HEAD is detached (on no branch).")) }
            guard let upstream = state.upstream else { return publish(branch: branch, state: state) }
            guard state.incoming.count == 0, let slash = upstream.firstIndex(of: "/") else { return push() }
            guard state.outgoing.count > 0 else { return }
            perform([[
                "op": "push", "remote": String(upstream[..<slash]), "branch": branch,
                "remoteBranch": String(upstream[upstream.index(after: slash)...]), "force": false, "setUpstream": false,
            ]], failure: L("Couldn’t Push"))
        }
    }

    /// サイドバーのブランチのメニューの Publish（上流のないブランチ）。
    func publish(branch: String, then: (() -> Void)? = nil) {
        read("Couldn’t Publish", { try self.syncState(branch: branch) }) { [self] state in publish(branch: branch, state: state, then: then) }
    }

    /// ローカルブランチ `name` に上流を Pull する（macOS と同じ）。今のブランチなら Pull のシート。ほかのブランチは、先に
    /// Fetch して、進めるだけで済めば checkout せずに進める（作業ツリーがないので merge・rebase はできない）。両方に新しい
    /// コミットがあれば、checkout してから Pull のシートで取り込み方を選ぶ（そう断ってから）。
    func pullBranch(_ name: String) {
        guard name != currentBranch else { return pull() }
        read(L("Couldn’t Pull"), { try self.syncState(branch: name) }) { [self] before in
            guard let upstream = before.upstream, let slash = upstream.firstIndex(of: "/") else {
                return inform(L("Can’t Pull"), L("%@ has no upstream. Set one, or Publish it.", name))
            }
            perform([["op": "fetch", "remote": String(upstream[..<slash])]], failure: L("Couldn’t Fetch"), succeeded: { [self] in
                read(L("Couldn’t Pull"), { [repository] in
                    let state = try self.syncState(branch: name)
                    let preview = try? repository.info(["op": "movePreview", "from": name, "to": upstream, "branch": name], as: MovePreview.self)
                    return (state, preview)
                }) { [self] state, preview in
                    let (outgoing, incoming) = (state.outgoing, state.incoming)
                    if incoming.count == 0 { return inform(L("%@ is up to date with %@", "\(name)", "\(upstream)"), "") }
                    if outgoing.count == 0 {
                        let sheet = SyncSheet(title: L("Pull %@ from %@?", "\(name)", "\(upstream)"), ok: "Pull")
                        sheet.note = L("Moves %@ forward (fast-forward).", name) + sentenceGap + L("You can Undo this.")
                        if let drawing = preview?.drawing {
                            sheet.drawing = MoveDrawingView(drawing, moving: name, kind: "local", afterTitle: L("After the pull"),
                                                            lostNote: "", lostColor: nil)
                        }
                        sheet.lists = [(L("Commits to pull"), incoming)]
                        sheet.completion = { [self] choice, _ in
                            if choice == .ok { perform([["op": "fastForward", "branch": name]], failure: L("Couldn’t Pull")) }
                        }
                        if let host { sheet.present(on: host) }
                        return
                    }
                    ask(L("Checkout %@ to Pull?", "\(name)"),
                        L("%@ and %@ both have new commits. Merging or rebasing them needs %@ checked out; Pull then asks how.", "\(name)", "\(upstream)", "\(name)"),
                        actions: [("Checkout", .default, { [self] in
                            perform([["op": "checkout", "branch": name]], failure: L("Couldn’t Checkout"), succeeded: { [self] in pull() })
                        })])
                }
            })
        }
    }

    /// Set Upstream…（macOS と同じ）: ローカルブランチ `branch` の上流（Pull の取り込み元・Push の送り先）を、
    /// リモートのブランチから選んで設定する。同じ名前のリモートのブランチがあれば、それを選んでおく。
    func setUpstream(of branch: String) {
        read(L("Couldn’t Set the Upstream"), { [repository] in
            let items = try repository.loadRefs().items
            return (items.filter { $0.kind == .remote && !$0.name.hasSuffix("/HEAD") }.map(\.name),
                    items.first { $0.kind == .local && $0.name == branch }?.detail)
        }) { [self] (remotes: [String], current: String?) in
            guard !remotes.isEmpty else {
                return inform(L("Can’t Set the Upstream"), "This repository has no remote branches. Fetch, or Publish \(branch).")
            }
            // 今の上流があれば、先頭に「なし（上流を外す）」を置き、今の上流を選んでおく。
            let none = current == nil ? [] : [L("None (Remove the Upstream)")]
            let options = none + remotes
            let selected = current.flatMap { options.firstIndex(of: $0) }
                ?? options.firstIndex { $0.hasSuffix("/" + branch) } ?? 0
            let sheet = SyncSheet(title: L("Upstream of %@", branch), ok: L("Set"))
            sheet.pickers = [.init(title: L("Upstream"), options: options, selected: selected)]
            sheet.note = L("The remote branch that Pull brings in from and Push sends to.")
            sheet.completion = { [self] choice, sheet in
                guard choice == .ok else { return }
                if !none.isEmpty, sheet.pickers[0].selected == 0 {
                    return perform([
                        ["op": "configSet", "key": "branch.\(branch).remote", "value": NSNull()],
                        ["op": "configSet", "key": "branch.\(branch).merge", "value": NSNull()],
                    ], failure: L("Couldn’t Set the Upstream"))
                }
                let upstream = options[sheet.pickers[0].selected]
                guard let slash = upstream.firstIndex(of: "/") else { return }
                let remote = String(upstream[..<slash]), remoteBranch = String(upstream[upstream.index(after: slash)...])
                perform([
                    ["op": "configSet", "key": "branch.\(branch).remote", "value": remote],
                    ["op": "configSet", "key": "branch.\(branch).merge", "value": "refs/heads/\(remoteBranch)"],
                ], failure: L("Couldn’t Set the Upstream"))
            }
            if let host { sheet.present(on: host) }
        }
    }

    /// 上流のないブランチを、選んだリモートに作って上流にする。
    private func publish(branch: String, state: SyncState, then: (() -> Void)? = nil) {
        struct Entries: Decodable { struct Entry: Decodable { let key: String; let value: String }; let entries: [Entry] }
        read("Couldn’t Publish", { [repository] in
            (try self.remotes(), (try? repository.info(["op": "configList"], as: Entries.self))?.entries ?? [])
        }) { [self] remotes, entries in
            guard !remotes.isEmpty else { return inform(L("Can’t Publish"), "This repository has no remotes.") }
            let value = { (key: String) in entries.last { $0.key.lowercased() == key.lowercased() }?.value }
            let preferred = [value("branch.\(branch).pushRemote"), value("remote.pushDefault"),
                             remotes.count == 1 ? remotes[0] : "origin"].compactMap { $0 }.first { remotes.contains($0) }
            let sheet = SyncSheet(title: L("Publish %@?", "\(branch)"), ok: "Publish")
            sheet.pickers = [.init(title: L("Remote"), options: remotes, selected: preferred.flatMap(remotes.firstIndex) ?? 0)]
            sheet.field = (L("Name there"), branch)
            sheet.note = L("This creates the branch on the remote and makes it the upstream (where Pull and Push go from now on).")
            sheet.completion = { [self] choice, sheet in
                guard choice == .ok, !sheet.fieldText.isEmpty else { return }
                let remote = remotes[sheet.pickers[0].selected]
                let remoteBranch = sheet.fieldText
                let target = "\(remote)/\(remoteBranch)"
                let push: [String: Any] = ["op": "push", "remote": remote, "branch": branch, "remoteBranch": remoteBranch,
                                           "force": false, "setUpstream": true]
                // その名前のブランチがもうリモートにある（最後の Fetch の時点）なら、作るのではなくそれを上流にする。
                guard state.refs.items.contains(where: { $0.kind == .remote && $0.name == target }) else {
                    return perform([push], failure: "Couldn’t Publish", succeeded: then)
                }
                let setUpstream: [[String: Any]] = [
                    ["op": "configSet", "key": "branch.\(branch).remote", "value": remote],
                    ["op": "configSet", "key": "branch.\(branch).merge", "value": "refs/heads/\(remoteBranch)"],
                ]
                read("Couldn’t Publish", { [repository] in
                    func range(_ base: String, _ tip: String) -> Int {
                        (try? repository.info(["op": "between", "base": base, "tip": tip, "limit": 1], as: CommitRange.self))?.count ?? 0
                    }
                    return (range(target, branch), range(branch, target))
                }) { [self] outgoing, incoming in
                    if incoming > 0 {
                        return ask(L("%@ already exists", "\(target)"),
                                   L("It has %ld commits that %@ doesn’t (as of the last Fetch), so pushing would be refused. Make it the upstream and Pull first.", Int(incoming), branch),
                                   actions: [(L("Set Upstream"), .default, { [self] in perform(setUpstream, failure: "Couldn’t Publish") })])
                    }
                    ask(L("%@ already exists", "\(target)"),
                        outgoing > 0 ? L("This pushes %ld commits to it and makes it the upstream.", Int(outgoing)) : L("It is the same as %@. This makes it the upstream.", "\(branch)"),
                        actions: [(outgoing > 0 ? "Push" : L("Set Upstream"), .default, { [self] in
                            perform([push], failure: "Couldn’t Publish", succeeded: then)
                        })])
                }
            }
            if let host { sheet.present(on: host) }
        }
    }

    // MARK: - ブランチの切り替え

    /// 最近切り替えたブランチ（新しい順、10 個まで。macOS と同じ）。ブランチの切り替えで上に出す。
    private var recentBranchesKey: String { "recentBranches." + location }
    var recentBranches: [String] { UserDefaults.standard.stringArray(forKey: recentBranchesKey) ?? [] }

    private func rememberBranch(_ branch: String) {
        var list = recentBranches
        guard list.first != branch else { return }
        list.removeAll { $0 == branch }
        list.insert(branch, at: 0)
        UserDefaults.standard.set(Array(list.prefix(10)), forKey: recentBranchesKey)
    }

    /// ブランチを選んで切り替える（探す欄つきの一覧。新しいブランチもここから）。
    func switchBranch() {
        read("Couldn’t Read Branches", { [repository] in (try repository.loadRefs(), try repository.loadStatus()) }) { [self] refs, status in
            let picker = BranchPicker(refs: refs, recent: recentBranches)
            picker.onPick = { [self] target in
                let changed = status.items.filter { $0.kind != .untracked }.count
                let carry = carryNote(changed)
                switch target {
                case let .local(name):
                    ask(L("Checkout %@?", "\(name)"), carry, actions: [("Checkout", .default, { [self] in
                        perform([["op": "checkout", "branch": name]], failure: L("Couldn’t Checkout"))
                    })])
                case let .remote(name):
                    let local = String(name.split(separator: "/", maxSplits: 1).last ?? "")
                    ask(L("Checkout %@?", "\(name)"), ([L("Creates %@ tracking %@.", "\(local)", "\(name)")] + [carry].compactMap { $0 }).joined(separator: "\n"),
                        actions: [("Checkout", .default, { [self] in
                            perform([["op": "track", "remoteBranch": name]], failure: L("Couldn’t Checkout"))
                        })])
                case .new:
                    newBranch()
                case let .create(name):
                    newBranch(name: name)
                case .revision:
                    break
                }
            }
            let navigation = UINavigationController(rootViewController: picker)
            navigation.modalPresentationStyle = .formSheet
            navigation.sheetPresentationController?.detents = [.medium(), .large()]
            navigation.sheetPresentationController?.prefersGrabberVisible = true
            host?.present(navigation, animated: true)
        }
    }

    /// 今の HEAD から新しいブランチを作って切り替える。
    func newBranch(name: String? = nil) {
        let alert = UIAlertController(title: "New Branch", message: "Starts at HEAD and checks it out.", preferredStyle: .alert)
        alert.addTextField { field in
            field.text = name
            field.placeholder = L("Name")
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Create"), style: .default) { [self, weak alert] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !name.isEmpty else { return }
            perform([["op": "createBranch", "name": name, "start": "HEAD", "checkout": true]], failure: "Couldn’t Create the Branch")
        })
        host?.present(alert, animated: true)
    }
}

extension RepositoryActions {
    /// 履歴のない新しいブランチに切り替える（gh-pages など）。macOS と同じく、既定は git switch --orphan と同じく空から。
    /// 今のファイルを残せば（git checkout --orphan）、stage したまま最初のコミットの材料になる。
    func newOrphanBranch() {
        let alert = UIAlertController(title: L("New Orphan Branch"),
                                      message: L("A branch with no history. It is checked out, and is created by its first commit."),
                                      preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = L("Name of the branch")
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        let create = { [self, weak alert] (keepFiles: Bool) in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard !name.isEmpty else { return }
            perform([["op": "createOrphanBranch", "name": name, "keepFiles": keepFiles]], failure: "Couldn’t Create the Branch")
        }
        alert.addAction(UIAlertAction(title: L("Create"), style: .default) { _ in create(false) })
        alert.addAction(UIAlertAction(title: "Create, Keeping the Files", style: .default) { _ in create(true) })
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        host?.present(alert, animated: true)
    }
}

/// ブランチの一覧（今のブランチに ✓、手元のブランチ、手元にないリモートのブランチ）。上の欄で名前を絞り込む。
/// 取り込む相手を選ぶとき（Merge・Rebase）は、macOS と同じくタグと History で選んでいるコミットも選べる。
final class BranchPicker: UITableViewController, UISearchResultsUpdating {
    enum Target { case local(String), remote(String), new, create(String), revision(String) }
    private enum Section { case commit, locals, remotes, tags, create }
    private let allSections: [Section]
    /// 出す区切り（行のないものは間も空けないよう外す）。
    private var sections: [Section] { allSections.filter { rows($0) > 0 } }

    var onPick: ((Target) -> Void)?
    private let head: String?
    private let locals: [RefItem]
    private let remotes: [RefItem]
    private let tags: [RefItem]
    private var shownTags: [RefItem] = []
    /// History で選んでいるコミット（取り込む相手を選ぶときだけ）。
    private let commit: (hex: String, subject: String)?
    private let recent: [String]
    private var query = ""
    /// 絞り込んだ後の行（手元・リモート）と、作る行の名前（同じ名前の手元のブランチがなければ）。
    private var shownLocals: [RefItem] = []
    private var shownRemotes: [RefItem] = []
    private var creating: String?
    /// 新しいブランチを作る行とボタンを出すか（取り込む先を選ぶとき（Merge・Rebase）は出さない）。
    private let offersNew: Bool

    init(refs: Refs, recent: [String] = [], title: String = L("Branches"), offersNew: Bool = true,
         selectedCommit: (hex: String, subject: String)? = nil) {
        head = refs.headBranch
        commit = offersNew ? nil : selectedCommit
        tags = offersNew ? [] : refs.items.filter { $0.kind == .tag }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedDescending }
        allSections = offersNew ? [.locals, .remotes, .create] : [.commit, .locals, .remotes, .tags]
        self.recent = recent
        self.offersNew = offersNew
        // 最近切り替えたものを先に、残りは名前の順（macOS と同じ）。
        let rank = Dictionary(recent.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        locals = refs.items.filter { $0.kind == .local }.sorted { (rank[$0.name] ?? .max, $0.name) < (rank[$1.name] ?? .max, $1.name) }
        // 手元に同じ名前のブランチがあるリモートのブランチは出さない（そちらを選べばよい）。
        let names = Set(locals.map(\.name))
        remotes = refs.items.filter { item in
            item.kind == .remote && !item.name.hasSuffix("/HEAD")
                && !names.contains(String(item.name.split(separator: "/", maxSplits: 1).last ?? ""))
        }
        super.init(style: .insetGrouped)
        self.title = title
        filter()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.dismiss(animated: true) })
        if offersNew {
            navigationItem.rightBarButtonItem = UIBarButtonItem(
                title: L("New Branch…"), primaryAction: UIAction { [weak self] _ in self?.pick(.new) })
        }
        let search = UISearchController()
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
    }

    func updateSearchResults(for searchController: UISearchController) {
        query = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespaces)
        filter()
        tableView.reloadData()
    }

    /// 打った文字を順に含むもの（あいまいな一致。macOS の Quick Open と同じ点数で、高い順）。
    private func filter() {
        let lower = query.lowercased()
        func matching(_ items: [RefItem]) -> [RefItem] {
            guard !lower.isEmpty else { return items }
            return items.compactMap { item in Self.score(lower, in: item.name.lowercased()).map { (item, $0) } }
                .enumerated().sorted { ($0.element.1, -$0.offset) > ($1.element.1, -$1.offset) }.map(\.element.0)
        }
        shownLocals = matching(locals)
        shownRemotes = matching(remotes)
        shownTags = matching(tags)
        // ちょうど同じ名前の手元のブランチがなく、ブランチの名前として使えれば、作る行を足す（macOS と同じ）。
        creating = !query.isEmpty && !locals.contains { $0.name == query } && !query.contains(" ") && !query.hasPrefix("-") ? query : nil
    }

    /// `query` の文字を順に `text` から探した点数（なければ nil）。続く文字・区切りの直後を高く、短いものを少し高く。
    static func score(_ query: String, in text: String) -> Int? {
        let q = Array(query), t = Array(text)
        var score = 0, ti = 0, previous = -2
        for c in q {
            while ti < t.count, t[ti] != c { ti += 1 }
            guard ti < t.count else { return nil }
            if ti == previous + 1 { score += 5 }
            if ti == 0 || "/-_. ".contains(t[ti - 1]) { score += 8 }
            previous = ti
            ti += 1
        }
        return score * 100 - t.count
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    /// 区切りの行（ref の区切りだけ）。
    private func refs(_ section: Section) -> [RefItem] {
        switch section {
        case .locals: shownLocals
        case .remotes: shownRemotes
        case .tags: shownTags
        case .commit, .create: []
        }
    }

    private func rows(_ section: Section) -> Int {
        switch section {
        case .create: creating == nil ? 0 : 1
        case .commit: commit == nil || !query.isEmpty ? 0 : 1
        case let kind: refs(kind).count
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { rows(sections[section]) }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch sections[section] {
        case .commit: L("Selected Commit")
        case .locals: L("Branches")
        case .remotes: "Remote Branches"
        case .tags: "Tags"
        case .create: nil
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let kind = sections[indexPath.section]
        if kind == .commit, let commit {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = UIListContentConfiguration.subtitleCell()
            content.text = commit.subject
            content.secondaryText = String(commit.hex.prefix(10))
            content.secondaryTextProperties.color = .secondaryLabel
            content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: UIFont.smallSystemFontSize, weight: .regular)
            content.image = UIImage(systemName: "smallcircle.filled.circle")
            cell.contentConfiguration = content
            return cell
        }
        if kind == .create {
            let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
            var content = UIListContentConfiguration.cell()
            content.text = "Create Branch “\(creating ?? "")”…"
            content.image = UIImage(systemName: "plus")
            content.textProperties.color = .tintColor
            cell.contentConfiguration = content
            return cell
        }
        let item = refs(kind)[indexPath.row]
        let local = kind == .locals
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = UIListContentConfiguration.subtitleCell()
        content.text = item.name
        content.image = UIImage(systemName: local ? "arrow.triangle.branch" : kind == .tags ? "tag" : "network")
        var detail: [String] = []
        if let upstream = item.detail, local { detail.append(upstream) }
        if item.ahead > 0 || item.behind > 0 { detail.append("↑\(item.ahead) ↓\(item.behind)") }
        if local, item.name != head, recent.contains(item.name) { detail.append("recent") }
        content.secondaryText = detail.isEmpty ? nil : detail.joined(separator: "  ")
        content.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = content
        cell.accessoryType = local && item.name == head ? .checkmark : .none
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let kind = sections[indexPath.section]
        if kind == .create, let creating { return pick(.create(creating)) }
        if kind == .commit, let commit { return pick(.revision(String(commit.hex.prefix(10)))) }
        let item = refs(kind)[indexPath.row]
        if kind == .locals && item.name == head { return dismiss(animated: true) }
        pick(kind == .locals ? .local(item.name) : kind == .remotes ? .remote(item.name) : .revision(item.name))
    }

    private func pick(_ target: Target) {
        // 検索の欄を閉じてからシートを閉じ、閉じ終えてから確かめる（シートの上には重ねられない）。
        navigationItem.searchController?.isActive = false
        let onPick = self.onPick
        dismiss(animated: true) { onPick?(target) }
    }
}

/// "1 commit", "2 commits"; `kind` goes before the noun ("local ").
func commits(_ count: Int, _ kind: String = "") -> String {
    "\(count) \(kind)\(count == 1 ? "commit" : "commits")"
}

/// Pull の前と後の絵の材料。手元に新しいコミットがなければ `move`（どの取り込み方でも先へ進めるだけ）、あれば
/// `merge` と `rebase`。
nonisolated private struct PullPreviews: Sendable {
    var move: MovePreview?
    var merge: MergePreview?
    var rebase: RewritePreview?

    /// 取り込み方ごとの絵と、押せないときの今だけの絵。
    @MainActor
    func drawings(branch: String) -> (merge: GraphDrawingView?, rebase: GraphDrawingView?, now: GraphDrawingView?) {
        if let drawing = move?.drawing {
            let view = MoveDrawingView(drawing, moving: branch, kind: "local", afterTitle: L("After the pull"), lostNote: "", lostColor: nil)
            return (view, view, nil)
        }
        var merged: GraphDrawingView?
        var now: GraphDrawingView?
        if let merge {
            if merge.fastForward == true, let drawing = merge.move?.drawing {
                merged = MoveDrawingView(drawing, moving: branch, kind: "local", afterTitle: L("After the pull"), lostNote: "", lostColor: nil)
            } else if let drawing = merge.drawing {
                merged = MergeDrawingView(drawing, current: branch, afterTitle: L("After the pull"))
                let only = MergeDrawingView(drawing, current: branch, afterTitle: L("After the pull"))
                only.nowOnly = true
                now = only
            }
        }
        let rebased = rebase.flatMap { $0.drawing == nil ? nil : RewriteDrawingView($0, afterTitle: L("After the rebase")) }
        return (merged, rebased, now)
    }
}

// MARK: - Undo

extension RepositoryActions {
    /// 最後の操作を戻す前に、何を戻すか（記録の名前と種類）と、ブランチが戻るなら前と後の絵を見せる。
    func undoWithConfirmation() {
        read(L("Couldn’t Undo"), { [repository] () -> (UndoPeek, MovePreview?)? in
            guard let peek = try repository.undoPeek() else { return nil }
            // 今のブランチを先に。作られた・消されたブランチは描かない。
            let move = peek.moves.first { $0.name == peek.head && $0.from != nil && $0.to != nil }
                ?? peek.moves.first { $0.from != nil && $0.to != nil }
            let preview = move.flatMap { m in
                try? repository.info(["op": "movePreview", "from": m.from!, "to": m.to!], as: MovePreview.self)
            }
            return (peek, preview)
        }) { [self] found in
            guard let (peek, preview) = found else { return inform(L("Nothing to Undo"), "There is no operation to undo.") }
            // 何を戻すかは記録による（ファイルだけを戻す記録は、HEAD とブランチに触らない）。
            let what = switch peek.kind {
            case "files": L("Puts the files back as they were. HEAD and the index stay.")
            case "stash": L("Brings back the dropped stash.")
            case "rename": L("Gives the branch its earlier name back.")
            default: L("Returns HEAD and the branches to where they were.")
            }
            let sheet = SyncSheet(title: L("Undo “%@”?", "\(peek.label)"), ok: "Undo")
            sheet.note = what
            let move = peek.moves.first { $0.name == peek.head && $0.from != nil && $0.to != nil }
                ?? peek.moves.first { $0.from != nil && $0.to != nil }
            if let move, let drawing = preview?.drawing {
                sheet.drawing = MoveDrawingView(drawing, moving: move.name, kind: "local", afterTitle: L("After the undo"),
                                                lostNote: L("taken off"), lostColor: nil)
            }
            sheet.completion = { [self] choice, _ in
                if choice == .ok { perform([["op": "undo"]], failure: L("Couldn’t Undo")) }
            }
            if let host { sheet.present(on: host) }
        }
    }
}

/// 範囲の変わったファイルの一覧（Push のシートの「送る変更すべて」）。ファイルを押すとその差分。
final class ChangesPage: UITableViewController {
    private let repository: Repository
    private let load: () throws -> CommitChanges
    private var changes: CommitChanges?
    private var failure: String?
    /// 変更の前と後のコミット（Markdown の画像・VectorDrawable の色を引く）。
    private let range: (base: Data, tip: Data)?

    init(title: String, repository: Repository, range: (base: Data, tip: Data)? = nil, load: @escaping () throws -> CommitChanges) {
        self.repository = repository
        self.range = range
        self.load = load
        super.init(style: .insetGrouped)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        let load = self.load
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try load() }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case let .success(changes): self.changes = changes
                case let .failure(error): self.failure = "\(error)"
                }
                self.tableView.reloadData()
            }
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        max(changes?.items.count ?? 1, 1)
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        changes.map { L("%ld Changed Files", $0.items.count) }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        if let changes, changes.items.indices.contains(indexPath.row) {
            let item = changes.items[indexPath.row]
            let (symbol, color) = CommitDetailViewController.mark(item.kind)
            content.image = UIImage(systemName: symbol)
            content.imageProperties.tintColor = color
            content.text = item.label
            cell.accessoryType = .disclosureIndicator
        } else {
            content.text = failure ?? (changes == nil ? L("Loading…") : L("No changes"))
            content.textProperties.color = .secondaryLabel
            cell.selectionStyle = .none
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let changes, changes.items.indices.contains(indexPath.row) else { return }
        let page = DiffViewController(changes: changes, index: indexPath.row)
        // 画像の比較・SVG の絵・整形した Markdown・VectorDrawable（macOS の差分のプレビュー）。
        let index = indexPath.row
        page.imageBlobs = { (changes.blob(at: index, after: false), changes.blob(at: index, after: true)) }
        if let range {
            page.previewImage = CommitTreeViewController.fileReader(repository: repository, commit: range.tip)
            page.drawableSource = CommitTreeViewController.drawableSource(repository: repository, commit: range.tip, base: range.base)
        }
        navigationController?.pushViewController(page, animated: true)
    }
}
