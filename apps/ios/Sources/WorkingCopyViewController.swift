import AmonhenKit
import SwiftUI
import UIKit

/// Working Copy。上にコミットのメッセージと Commit、その下に stage したファイルと、していないファイル
/// （untracked を含む）。ファイルを押すと右の列（iPhone では次のページ）に差分を出し、左へのスワイプか
/// 見出しのボタンで stage・unstage する。右へのスワイプと長押しで変更を捨てる（Undo できる。untracked は
/// 消すので戻せない）。状態は SSH 先から読むので、操作はどれも裏のスレッドで行う。
final class WorkingCopyViewController: UITableViewController, UITextViewDelegate, UISearchResultsUpdating, UIPopoverPresentationControllerDelegate {
    private let repository: Repository
    /// 書きかけのメッセージを覚える鍵（場所ごと。macOS と同じく、コミットするまでアプリを終えても残る）。
    private let draftKey: String
    private var status: WorkingStatus?
    private var staged: [StatusItem] = []
    private var unstaged: [StatusItem] = []
    /// 一つの一覧（Mixed）の行: コンフリクトのほかの変わったファイル。
    private var changed: [StatusItem] = []
    /// HEAD と作業ツリーの行数（Mixed の行の右）。
    private var mixedStats: [String: (added: Int?, removed: Int?)] = [:]
    /// Staged と Unstaged の節に分けるか（macOS の ⊟。既定は一つの一覧で、macOS と同じ鍵で覚える）。
    private weak var checkTap: UITapGestureRecognizer?
    private var showsSections = UserDefaults.standard.bool(forKey: "workingCopySections")
    /// コンフリクトのファイル（Unmerged の節）。
    private var conflicts: [StatusItem] = []
    /// 節ごとの行数（パス → 足した・消した行。バイナリは両方 nil）。裏で読み、読めたら描き直す。
    private var stagedStats: [String: (added: Int?, removed: Int?)] = [:]
    private var unstagedStats: [String: (added: Int?, removed: Int?)] = [:]
    /// パスの絞り込み（macOS の Filter by path。小文字で、部分一致）。
    private var query = ""
    /// 絞り込む前にステージしてあるものがあるか（Commit を押せるかは絞り込みによらない）。
    private var hasStaged: Bool { status?.items.contains { $0.kind != .unmerged && $0.isStaged } ?? false }
    private var failure: String?
    private var busy = false
    private let message = RecallTextView()
    /// ⌥↑・⌥↓ で呼び出す最近のメッセージ（初めて押したときに読む）と、今出している位置（-1 は自分で書いているもの）。
    private var recentMessages: [String]?
    private var loadingRecent = false
    private var recentCursor = -1
    /// ⌥↑ を押す前に書いていたもの（⌥↓ で戻ってきたら戻す）。
    private var draftBeforeRecall: String?
    /// 呼び出しで欄を書き換えている間（自分で書いたのではないので、位置を戻さない）。
    private var recalling = false
    private let commitButton = UIButton(configuration: .filled())
    /// Commit の続き（Commit and Push・Amend Last Commit。macOS の Commit ▾）。
    private let commitMenuButton = UIButton(configuration: .gray())
    private lazy var commitRow: UIStackView = {
        let row = UIStackView(arrangedSubviews: [commitButton, suggestButton, commitMenuButton])
        row.spacing = 8
        row.alignment = .fill
        return row
    }()
    /// AI でメッセージを提案する（macOS の ✨）。提案している間は「止める」。
    private let suggestButton = UIButton(configuration: .gray())
    private var suggestTask: Task<Void, Never>?
    /// 入れた提案（そのままもう一度押したら、別の提案を頼む）。
    private var lastSuggestion: String?
    /// 直前のコミットを直している（macOS の Amend のチェック）。
    private var amending = false
    private let placeholder = UILabel()
    /// 1 行目の長さ（macOS の欄の数。50 を超えたら黄、72 を超えたら橙）。
    private let summaryCount = UILabel()
    /// 差分を出しているファイル（stage した側か）。読み直したら差分も出し直す。
    private var opened: (path: String, staged: Bool)?
    /// 出している差分のページ。iPhone では Working Copy が隠れているので、hunk・行の操作の後はこのページを読み直す。
    private weak var openedPage: DiffViewController?
    /// 差分で HEAD と作業ツリーの 1 本の差分（All）を見ているか（macOS と同じく覚える）。
    private var showsAll = UserDefaults.standard.bool(forKey: "workingCopyShowsAll")
    /// ファイルを選んだとき（差分を出す）。
    var onOpen: ((UIViewController) -> Void)?
    /// 読み直した後に、出している差分を新しい中身に替える（前には出さない）。
    var onRefresh: ((UIViewController) -> Void)?
    /// コミットした・stage を変えたとき（History・サイドバー・数を読み直す）。
    var onChange: ((_ committed: Bool, _ count: Int) -> Void)?
    /// 変更を捨てる（Undo の記録が残るので、ツールバーの Undo も読み直す）。
    weak var actions: RepositoryActions?
    /// ファイルの長押しの Blame・File History。
    var fileTools: FileToolHost?

    /// git status と同じ節: Unmerged（あるときだけ）、Staged、Changes（macOS と同じ）。
    private enum Section { case commit, conflicts, staged, unstaged, mixed, allFiles }

    /// Mixed の行のチェック（次のコミットに含めるか。index の状態そのもの。macOS と同じ）。
    private enum Check {
        case on, mixed, off
        init(_ item: StatusItem) { self = !item.isStaged ? .off : item.isUnstaged ? .mixed : .on }
        init(_ items: [StatusItem]) {
            let states = Set(items.map(Check.init))
            self = states == [.on] ? .on : states.isEmpty || states == [.off] ? .off : .mixed
        }
        var symbol: String { switch self { case .on: "checkmark.square.fill"; case .mixed: "minus.square.fill"; case .off: "square" } }
        var tint: UIColor { self == .off ? .tertiaryLabel : .tintColor }
        var help: String {
            switch self {
            case .on: "Included in the next commit"
            case .mixed: "Only some lines are included"
            case .off: "Not included in the next commit"
            }
        }
    }

    /// ファイルの見せ方（macOS の List / Tree / File Name）。アプリで 1 つ覚える。
    enum Layout: Int, CaseIterable {
        case list, tree, fileName
        static let key = "workingCopyLayout"
        var title: String { switch self { case .list: L("List"); case .tree: L("Tree"); case .fileName: L("File Name") } }
        var symbol: String { switch self { case .list: "list.bullet"; case .tree: "list.bullet.indent"; case .fileName: "doc.text" } }
        var help: String {
            switch self {
            case .list: L("Show files as a list of paths")
            case .tree: L("Show files as a directory tree")
            case .fileName: L("Show the file name first and the parent directory dimmed")
            }
        }
    }

    private var layout = Layout(rawValue: UserDefaults.standard.object(forKey: Layout.key) as? Int ?? Layout.fileName.rawValue) ?? .fileName

    /// 節の行。木ではフォルダの行が入る（押すと畳む・開く）。
    private enum Row {
        case file(StatusItem, depth: Int)
        case folder(name: String, path: String, depth: Int)
        /// All Files のファイル（変えていれば、その状態）。
        case tree(path: String, item: StatusItem?, depth: Int)
    }

    /// Changes ／ All Files（macOS の一覧の上の切り替え）。
    private var showsAllFiles = false
    /// All Files の元: HEAD（40 桁）と、その木のファイルのパス。読めるまで nil。
    private var treeHead: String?
    private var treeFiles: [String]?
    private lazy var contentSwitch: UISegmentedControl = {
        let control = UISegmentedControl(items: [L("Changes"), L("All Files")])
        control.selectedSegmentIndex = 0
        control.addAction(UIAction { [weak self] _ in self?.contentSwitchChanged() }, for: .valueChanged)
        return control
    }()

    private func contentSwitchChanged() {
        showsAllFiles = contentSwitch.selectedSegmentIndex == 1
        if isEditing { setEditing(false, animated: false) }
        if showsAllFiles { loadTree() }
        rebuildRows()
        tableView.reloadData()
    }

    /// All Files の木を HEAD から読む（SSH 先でも 1 往復）。HEAD が変わっていなければ読み直さない。
    private func loadTree() {
        let known = treeHead
        DispatchQueue.global(qos: .userInitiated).async { [repository] in
            let head = try? repository.resolveCommit("HEAD")
            let files: [String]? = head == nil ? [] : head == known ? nil
                : (try? repository.treePaths(commit: head!))?.filter { !$0.isFolder }.map(\.name) ?? []
            DispatchQueue.main.async { [self] in
                guard let files else { return }
                treeHead = head
                treeFiles = files
                guard showsAllFiles else { return }
                rebuildRows()
                reloadKeepingSelection()
            }
        }
    }

    /// All Files に並べるパス: HEAD の木と、まだ木にない変更（新しいファイル・untracked）。
    private var allFilePaths: [String] {
        var paths = Set(treeFiles ?? [])
        for item in status?.items ?? [] { paths.insert(item.path) }
        return paths.filter { query.isEmpty || $0.lowercased().contains(query) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private var rows: [Section: [Row]] = [:]
    /// 畳んだフォルダ（節ごと）。
    private var collapsed: Set<String> = []

    private func folderKey(_ section: Section, _ path: String) -> String { "\(section)\u{0}\(path)" }

    /// 節の行を作り直す（状態・絞り込み・見せ方・畳み方が変わったとき）。
    private func rebuildRows() {
        for (section, items) in [(Section.conflicts, conflicts), (.staged, staged), (.unstaged, unstaged), (.mixed, changed)] {
            rows[section] = layoutRows(items, path: \.path, section: section) { .file($0, depth: $1) }
        }
        if showsAllFiles, treeFiles != nil {
            let byPath = Dictionary((status?.items ?? []).map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            rows[.allFiles] = layoutRows(allFilePaths, path: { $0 }, section: .allFiles) { .tree(path: $0, item: byPath[$0], depth: $1) }
        } else {
            rows[.allFiles] = []
        }
    }

    /// 見せ方に合わせて行を並べる（木ならフォルダの行を挟み、畳んだフォルダの中は出さない）。
    private func layoutRows<T>(_ items: [T], path: (T) -> String, section: Section, file: (T, Int) -> Row) -> [Row] {
        guard layout == .tree else { return items.map { file($0, 0) } }
        do {
            var result: [Row] = []
            var open: [String] = []
            for item in items.sorted(by: { path($0).localizedStandardCompare(path($1)) == .orderedAscending }) {
                let parts = path(item).split(separator: "/").map(String.init)
                let folders = Array(parts.dropLast())
                var common = 0
                while common < min(open.count, folders.count), open[common] == folders[common] { common += 1 }
                open = Array(open.prefix(common))
                for (depth, name) in folders.enumerated().dropFirst(common) {
                    open.append(name)
                    let path = open.joined(separator: "/")
                    if !isHidden(path, depth: depth, section) { result.append(.folder(name: name, path: path, depth: depth)) }
                }
                let parent = folders.joined(separator: "/")
                if folders.isEmpty || !isHidden(parent, depth: folders.count, section, including: true) {
                    result.append(file(item, folders.count))
                }
            }
            return result
        }
    }

    /// `path` の上のフォルダ（`including` ならそれ自身も）が畳んであるか。
    private func isHidden(_ path: String, depth: Int, _ section: Section, including: Bool = false) -> Bool {
        let parts = path.split(separator: "/")
        let upTo = including ? parts.count : parts.count - 1
        guard upTo > 0 else { return false }
        return (1...upTo).contains { collapsed.contains(folderKey(section, parts.prefix($0).joined(separator: "/"))) }
    }

    private func setLayout(_ next: Layout) {
        guard next != layout else { return }
        layout = next
        UserDefaults.standard.set(next.rawValue, forKey: Layout.key)
        rebuildRows()
        reloadKeepingSelection()
    }

    /// 見せ方を選ぶメニュー（ファイルの最初の節の見出しに置く）。
    private func layoutButton() -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: layout.symbol), for: .normal)
        button.accessibilityLabel = "View As"
        button.showsMenuAsPrimaryAction = true
        button.menu = UIMenu(title: "View As", options: .singleSelection, children: Layout.allCases.map { option in
            UIAction(title: option.title, subtitle: option.help, image: UIImage(systemName: option.symbol),
                     state: option == layout ? .on : .off) { [weak self] _ in self?.setLayout(option) }
        })
        return button
    }

    /// 一つの一覧と Staged・Unstaged の節を切り替える（macOS の ⊟）。
    private func sectionsButton() -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: showsSections ? "rectangle.split.1x2.fill" : "rectangle.split.1x2"), for: .normal)
        button.accessibilityLabel = L("Staged and Unstaged")
        button.accessibilityValue = showsSections ? L("On") : L("Off")
        button.addAction(UIAction { [weak self] _ in self?.toggleSections() }, for: .touchUpInside)
        return button
    }

    private func toggleSections() {
        showsSections.toggle()
        UserDefaults.standard.set(showsSections, forKey: "workingCopySections")
        reloadKeepingSelection()
    }

    /// `items` を次のコミットに含める・外す。すべて含めていれば外し、そうでなければすべて含める（macOS と同じ）。
    private func toggle(_ items: [StatusItem]) {
        let targets = items.filter { $0.kind != .unmerged }
        guard !targets.isEmpty else { return }
        Check(targets) == .on ? unstage(targets) : stage(targets)
    }

    /// Mixed の行の左のチェックを押した（ファイルならそのファイル、フォルダなら下のすべて）。
    @objc private func checkTapped(_ gesture: UITapGestureRecognizer) {
        guard let indexPath = tableView.indexPathForRow(at: gesture.location(in: tableView)) else { return }
        switch row(at: indexPath) {
        case let .file(item, _): toggle([item])
        case let .folder(_, path, _): toggle(files(under: path, in: .mixed))
        case .tree, nil: break
        }
    }

    /// 木のフォルダの行の下にあるファイル。
    private func files(under path: String, in section: Section) -> [StatusItem] {
        let items = switch section { case .conflicts: conflicts; case .staged: staged; case .mixed, .allFiles: changed; default: unstaged }
        return items.filter { $0.path.hasPrefix(path + "/") }
    }

    init(repository: Repository, location: String) {
        self.repository = repository
        draftKey = "commitDraft." + location
        super.init(style: .insetGrouped)
        title = "Working Copy"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "file")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "commit")
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "Filter by Path"
        search.searchBar.autocapitalizationType = .none
        search.searchBar.autocorrectionType = .no
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = true
        tableView.allowsMultipleSelectionDuringEditing = true
        let checkTap = UITapGestureRecognizer(target: self, action: #selector(checkTapped(_:)))
        checkTap.delegate = self
        tableView.addGestureRecognizer(checkTap)
        self.checkTap = checkTap
        refreshControl = UIRefreshControl()
        refreshControl?.addAction(UIAction { [weak self] _ in self?.reload() }, for: .valueChanged)
        message.font = .preferredFont(forTextStyle: .body)
        message.backgroundColor = .clear
        message.isScrollEnabled = false
        message.delegate = self
        message.onRecall = { [weak self] older in self?.recall(older: older) }
        placeholder.text = "Commit message"
        summaryCount.font = .monospacedDigitSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
        summaryCount.accessibilityLabel = "Summary Length"
        placeholder.font = message.font
        placeholder.textColor = .placeholderText
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        message.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.leadingAnchor.constraint(equalTo: message.leadingAnchor, constant: message.textContainer.lineFragmentPadding),
            placeholder.topAnchor.constraint(equalTo: message.topAnchor, constant: message.textContainerInset.top),
        ])
        commitButton.setTitle(L("Commit"), for: .normal)
        commitButton.addAction(UIAction { [weak self] _ in self?.commit() }, for: .touchUpInside)
        suggestButton.configuration?.image = UIImage(systemName: "sparkles")
        suggestButton.accessibilityLabel = L("Suggest a message with AI")
        suggestButton.setContentHuggingPriority(.required, for: .horizontal)
        suggestButton.addAction(UIAction { [weak self] _ in self?.suggestMessage() }, for: .touchUpInside)
        commitMenuButton.configuration?.image = UIImage(systemName: "chevron.down")
        commitMenuButton.showsMenuAsPrimaryAction = true
        commitMenuButton.accessibilityLabel = "More Commit Options"
        commitMenuButton.setContentHuggingPriority(.required, for: .horizontal)
        commitMenuButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in
            guard let self else { return done([]) }
            let push = UIAction(title: amending ? "Amend and Push" : "Commit and Push", image: UIImage(systemName: "arrow.up"),
                                attributes: canCommit ? [] : .disabled) { [weak self] _ in self?.commit(thenPush: true) }
            let amend = UIAction(title: L("Amend Last Commit"), image: UIImage(systemName: "pencil"),
                                 state: amending ? .on : .off) { [weak self] _ in self?.toggleAmend() }
            done([push, amend])
        }])
        reload()
        if let draft = UserDefaults.standard.string(forKey: draftKey) {
            message.text = draft
            textViewDidChange(message)
        } else {
            fillTemplate()
        }
    }

    /// 欄が空なら、メッセージのテンプレートを入れる: 選んだ共有のテンプレート（このアプリの一覧にあるもの）か、
    /// このリポジトリ専用のもの（`commit.template` がそれを向くとき）。# の行は除く。ほかのファイルは読まない
    /// （macOS も SSH 先のファイルは読まない）。
    private func fillTemplate() {
        DispatchQueue.global(qos: .userInitiated).async { [repository] in
            struct Entries: Decodable {
                struct Entry: Decodable { let scope: String; let key: String; let value: String }
                let entries: [Entry]
            }
            struct Template: Decodable { let text: String? }
            let entries = try? repository.info(["op": "configList"], as: Entries.self)
            let entry = { (key: String) in entries?.entries.last { $0.key.lowercased() == key } }
            // 共有のテンプレートが効いていれば、その中身（この端末の一覧になければ入れない。設定のページと同じ決め方）。
            let rank = { (scope: String) in ["system": 0, "global": 1, "local": 2, "worktree": 3][scope] ?? 0 }
            let file = entry("commit.template").flatMap { $0.value.isEmpty ? nil : $0 }
            let text: String
            if let shared = entry("amonhen.committemplate"), !shared.value.isEmpty,
               !(file.map { rank($0.scope) > rank(shared.scope) } ?? false) {
                guard let t = DispatchQueue.main.sync(execute: { TemplateLibrary.shared.text(named: shared.value) }) else { return }
                text = t
            } else {
                guard let file, file.value.hasSuffix("/amonhen/commit-template"),
                      let t = (try? repository.info(["op": "commitTemplate"], as: Template.self))?.text else { return }
                text = t
            }
            let body = text.components(separatedBy: "\n").filter { !$0.hasPrefix("#") }
                .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !body.isEmpty else { return }
            DispatchQueue.main.async { [self] in
                guard message.text.isEmpty else { return }
                message.text = body
                textViewDidChange(message)
                // テンプレートだけなら下書きにしない。
                UserDefaults.standard.removeObject(forKey: draftKey)
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if status != nil { reload() }
    }

    /// 状態を読み直す。
    func reload() {
        let started = CACurrentMediaTime()
        DispatchQueue.global(qos: .userInitiated).async { [repository] in
            let result = Result { try repository.loadStatus() }
            DispatchQueue.main.async { [self] in
                PerformanceLog.record("Working Copy: reload status", ms: (CACurrentMediaTime() - started) * 1000)
                refreshControl?.endRefreshing()
                var kept: Set<String>?
                switch result {
                case let .success(status):
                    kept = selectionKeys
                    self.status = status
                    // コンフリクトのファイルは git が index 側にも数えるので、Unmerged の節にだけ出す。
                    applyFilter()
                    loadStats()
                    failure = nil
                    onChange?(false, status.items.count)
                    if showsAllFiles { loadTree() }
                    reopen()
                case let .failure(error):
                    failure = Self.describe(error)
                }
                updateCommitButton()
                reloadKeepingSelection(kept)
                // 節の数が変わるので、選ぶのは表を読み直した後。
                if wantsFirstConflict, status != nil {
                    wantsFirstConflict = false
                    selectFirstConflict()
                }
            }
        }
    }

    /// 節ごとの行数を裏で読む（macOS の一覧の +/− と同じ `workingStatsSplit`）。
    private func loadStats() {
        struct Split: Decodable {
            struct Stat: Decodable { let path: String; let added: Int?; let removed: Int? }
            let staged: [Stat]
            let unstaged: [Stat]
        }
        DispatchQueue.global(qos: .utility).async { [repository] in
            struct Whole: Decodable { let stats: [Split.Stat] }
            let whole = try? repository.info(["op": "workingStats"], as: Whole.self)
            guard let read = try? repository.info(["op": "workingStatsSplit"], as: Split.self) else { return }
            let map = { (list: [Split.Stat]) in
                Dictionary(list.map { ($0.path, ($0.added, $0.removed)) }, uniquingKeysWith: { a, _ in a })
            }
            DispatchQueue.main.async { [self] in
                stagedStats = map(read.staged)
                unstagedStats = map(read.unstaged)
                if let whole { mixedStats = map(whole.stats) }
                for cell in tableView.visibleCells {
                    guard let indexPath = tableView.indexPath(for: cell), indexPath.section > 0 else { continue }
                    tableView.reconfigureRows(at: [indexPath])
                }
            }
        }
    }

    /// 行の右の +n −n（バイナリは bin）。
    private static func statText(_ stat: (added: Int?, removed: Int?)?) -> NSAttributedString? {
        guard let stat else { return nil }
        let font = UIFont.monospacedDigitSystemFont(ofSize: UIFont.smallSystemFontSize, weight: .regular)
        let text = NSMutableAttributedString()
        if stat.added == nil, stat.removed == nil {
            return NSAttributedString(string: "bin", attributes: [.font: font, .foregroundColor: UIColor.secondaryLabel])
        }
        if let a = stat.added, a > 0 {
            text.append(NSAttributedString(string: "+\(a)", attributes: [.font: font, .foregroundColor: UIColor.systemGreen]))
        }
        if let r = stat.removed, r > 0 {
            text.append(NSAttributedString(string: (text.length > 0 ? " " : "") + "−\(r)",
                                           attributes: [.font: font, .foregroundColor: UIColor.systemRed]))
        }
        return text.length > 0 ? text : nil
    }

    /// 状態を、パスの絞り込みに合わせて節に分ける。
    private func applyFilter() {
        let items = (status?.items ?? []).filter { query.isEmpty || $0.path.lowercased().contains(query) }
        // コンフリクトのファイルは git が index 側にも数えるので、Unmerged の節にだけ出す。
        conflicts = items.filter { $0.kind == .unmerged }
        staged = items.filter { $0.kind != .unmerged && $0.isStaged }
        unstaged = items.filter { $0.kind != .unmerged && $0.isUnstaged }
        changed = items.filter { $0.kind != .unmerged }
        rebuildRows()
    }

    func updateSearchResults(for searchController: UISearchController) {
        let next = (searchController.searchBar.text ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard next != query else { return }
        query = next
        applyFilter()
        reloadKeepingSelection()
    }

    // MARK: - 複数のファイルを選ぶ

    /// 表を読み直す。選んでいる間は、同じファイル（同じ側）を選び直す。
    /// 選んでいるファイルの印（stage した側か・パス）。行を組み直す前に取る。
    private var selectionKeys: Set<String> {
        Set(selectedItems.map { "\($0.1 ? "S" : "W")\($0.0.path)" })
    }

    /// 表を読み直し、選んでいたファイルを選び直す。stage・unstage で節を移ったファイルは、パスで追う。
    private func reloadKeepingSelection(_ keys: Set<String>? = nil) {
        let kept = keys ?? selectionKeys
        tableView.reloadData()
        guard isEditing else { return }
        var found = Set<String>()
        var byPath: [String: IndexPath] = [:]
        for section in 0..<tableView.numberOfSections {
            for row in 0..<tableView.numberOfRows(inSection: section) {
                let indexPath = IndexPath(row: row, section: section)
                guard let (item, staged) = item(at: indexPath) else { continue }
                let key = "\(staged ? "S" : "W")\(item.path)"
                if kept.contains(key) {
                    tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
                    found.insert(item.path)
                } else if byPath[item.path] == nil {
                    byPath[item.path] = indexPath
                }
            }
        }
        for key in kept {
            let path = String(key.dropFirst())
            if !found.contains(path), let indexPath = byPath[path] {
                tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
                found.insert(path)
            }
        }
        updateSelectionBar()
    }

    /// 選んだファイルと、stage した側か。
    private var selectedItems: [(StatusItem, Bool)] {
        (tableView.indexPathsForSelectedRows ?? []).sorted().compactMap(item(at:))
    }

    override func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool {
        item(at: indexPath) != nil
    }

    override func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        isEditing && item(at: indexPath) == nil ? nil : indexPath
    }

    override func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        if isEditing { updateSelectionBar() }
    }

    override func tableView(_ tableView: UITableView, shouldBeginMultipleSelectionInteractionAt indexPath: IndexPath) -> Bool {
        item(at: indexPath) != nil
    }

    override func tableView(_ tableView: UITableView, didBeginMultipleSelectionInteractionAt indexPath: IndexPath) {
        if !isEditing { setEditing(true, animated: true) }
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        navigationController?.setToolbarHidden(!editing, animated: animated)
        if editing { updateSelectionBar() } else { toolbarItems = nil }
    }

    /// 行の長押しの Select: 選ぶ状態にして、その行を選ぶ。
    private func startSelecting(at indexPath: IndexPath) {
        setEditing(true, animated: true)
        tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
        updateSelectionBar()
    }

    /// 下の帯: Done・選んだ数・選んだファイルの操作（History の複数選択と同じ形）。
    private func updateSelectionBar() {
        guard isEditing else { return }
        let count = selectedItems.count
        let done = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.setEditing(false, animated: true) })
        let label = UIBarButtonItem(title: count == 0 ? L("Select Files") : L("%ld Selected", Int(count)))
        label.isEnabled = false
        let menu = UIBarButtonItem(title: "Actions", image: UIImage(systemName: "ellipsis.circle"),
                                   menu: UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] provide in
                                       provide(self?.selectionMenu() ?? [])
                                   }]))
        menu.isEnabled = count > 0
        toolbarItems = [done, .flexibleSpace(), label, .flexibleSpace(), menu]
    }

    /// 選んだファイルの操作: Stage・Unstage と、選んだファイルだけの Stash（macOS の複数選択の右クリックと同じ）。
    private func selectionMenu() -> [UIMenuElement] {
        let chosen = selectedItems
        let unstaged = chosen.filter { !$0.1 && $0.0.kind != .unmerged }.map(\.0)
        let stagedItems = chosen.filter(\.1).map(\.0)
        let stashable = chosen.map(\.0).filter { $0.kind != .unmerged }
        var paths: [String] = []
        for item in stashable where !paths.contains(item.path) { paths.append(item.path) }
        var menu: [UIMenuElement] = []
        if chosen.count > 1, let status {
            menu.append(UIAction(title: L("Show Diff of %ld Files", chosen.count), image: UIImage(systemName: "rectangle.stack")) { [weak self] _ in
                guard let self else { return }
                setEditing(false, animated: true)
                onOpen?(stackedPage(chosen, in: status))
            })
        }
        if !unstaged.isEmpty {
            menu.append(UIAction(title: unstaged.count == 1 ? "Stage" : L("Stage %ld Files", unstaged.count), image: UIImage(systemName: "plus.circle")) { [weak self] _ in
                self?.setEditing(false, animated: true)
                self?.stage(unstaged)
            })
        }
        if !stagedItems.isEmpty {
            menu.append(UIAction(title: stagedItems.count == 1 ? "Unstage" : L("Unstage %ld Files", stagedItems.count), image: UIImage(systemName: "minus.circle")) { [weak self] _ in
                self?.setEditing(false, animated: true)
                self?.unstage(stagedItems)
            })
        }
        if !paths.isEmpty {
            let untracked = stashable.contains { $0.kind == .untracked }
            menu.append(UIAction(title: paths.count == 1 ? "Stash…" : L("Stash %ld Files…", paths.count), image: UIImage(systemName: "archivebox")) { [weak self] _ in
                self?.setEditing(false, animated: true)
                self?.actions?.stash(paths: paths, untrackedChosen: untracked)
            })
        }
        return menu
    }

    private static func describe(_ error: Error) -> String {
        (error as? AmonhenError)?.description ?? "\(error)"
    }

    // MARK: - 挿入

    /// Conventional Commits の型と、トレーラー（最近の作者の Co-authored-by、自分の Signed-off-by）。作者は開いたときに読む。
    private func insertMenu() -> UIMenu {
        let types = ["feat", "fix", "docs", "style", "refactor", "perf", "test", "build", "ci", "chore", "revert"].map { type in
            UIAction(title: "\(type):") { [weak self] _ in self?.setType(type) }
        }
        let authors = UIDeferredMenuElement.uncached { [repository] completion in
            DispatchQueue.global(qos: .userInitiated).async {
                var seen = Set<String>()
                let list = Self.recentCommits(repository).compactMap { c -> (String, String)? in
                    c.email.isEmpty || !seen.insert(c.email.lowercased()).inserted ? nil : (c.author, c.email)
                }
                DispatchQueue.main.async {
                    completion(list.isEmpty
                        ? [UIAction(title: "No recent authors", attributes: .disabled) { _ in }]
                        : list.map { author, email in
                            UIAction(title: "\(author) <\(email)>") { [weak self] _ in
                                self?.addTrailer("Co-authored-by: \(author) <\(email)>")
                            }
                        })
                }
            }
        }
        return UIMenu(children: [
            UIMenu(title: L("Conventional Commits Type"), image: UIImage(systemName: "tag"), children: types),
            UIMenu(title: "Co-authored-by", image: UIImage(systemName: "person.2"), children: [authors]),
            UIAction(title: L("Signed-off-by (Me)"), image: UIImage(systemName: "signature")) { [weak self] _ in self?.addSignOff() },
            // Commit が押せないとき（メッセージが空）にも出せるよう、ここに置く（macOS は Commit ▾）。
            fixupMenu(),
        ])
    }

    /// 最近のコミット 30 個のメッセージと作者（新しい順）。
    nonisolated private static func recentCommits(_ repository: Repository) -> [(message: String, author: String, email: String)] {
        guard let history = repository.latestHistory() else { return [] }
        return (0..<min(30, history.rowCount)).compactMap { row in
            guard let id = history.commitID(row: row),
                  let info = try? repository.commitInfo(oid: id.map { String(format: "%02x", $0) }.joined()) else { return nil }
            return (info.message.trimmingCharacters(in: .whitespacesAndNewlines), info.author, info.authorEmail)
        }
    }

    /// 最近のメッセージ（同じものは 1 つ）。選ぶと欄の中身を置き換える。
    private func recentMenu() -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [repository] completion in
            DispatchQueue.global(qos: .userInitiated).async {
                var seen = Set<String>()
                let messages = Self.recentCommits(repository).map(\.message).filter { !$0.isEmpty && seen.insert($0).inserted }
                DispatchQueue.main.async {
                    completion(messages.isEmpty
                        ? [UIAction(title: "No recent messages", attributes: .disabled) { _ in }]
                        : messages.map { text in
                            let subject = text.components(separatedBy: "\n").first ?? ""
                            return UIAction(title: String(subject.prefix(80))) { [weak self] _ in self?.replaceMessage(text) }
                        })
                }
            }
        }])
    }

    /// 最近のコミットの件名（fixup!・squash! と同じものは除く、15 個まで）に向けた fixup! と squash!。
    /// メッセージを入れるだけで、コミットは Commit で。
    private func fixupMenu() -> UIMenu {
        func submenu(_ title: String, _ prefix: String, keepBody: Bool) -> UIMenu {
            UIMenu(title: title, image: UIImage(systemName: keepBody ? "square.stack" : "wrench.adjustable"), children: [
                UIDeferredMenuElement.uncached { [repository] completion in
                    DispatchQueue.global(qos: .userInitiated).async {
                        var subjects: [String] = []
                        for commit in Self.recentCommits(repository) {
                            let subject = commit.message.components(separatedBy: "\n").first ?? ""
                            // fixup! を重ねない（rebase --autosquash は元のコミットの件名で探す）。
                            if subject.isEmpty || subject.hasPrefix("fixup! ") || subject.hasPrefix("squash! ")
                                || subjects.contains(subject) { continue }
                            subjects.append(subject)
                            if subjects.count == 15 { break }
                        }
                        DispatchQueue.main.async {
                            completion(subjects.isEmpty
                                ? [UIAction(title: "No recent commits", attributes: .disabled) { _ in }]
                                : subjects.map { subject in
                                    UIAction(title: subject) { [weak self] _ in
                                        guard let self else { return }
                                        // fixup! は件名だけ（元のメッセージを残す）、squash! は本文に書き足せる。
                                        var lines = message.text.components(separatedBy: "\n")
                                        lines[0] = prefix + subject
                                        replaceMessage(keepBody ? lines.joined(separator: "\n") : lines[0])
                                        message.becomeFirstResponder()
                                    }
                                })
                        }
                    }
                },
            ])
        }
        return UIMenu(options: .displayInline, children: [
            submenu(L("Fixup Commit For"), "fixup! ", keepBody: false),
            submenu(L("Squash Commit For"), "squash! ", keepBody: true),
        ])
    }

    /// 件名（1 行目）の先頭を `type: ` にする（もう型があれば置き換える）。
    private func setType(_ type: String) {
        var lines = message.text.components(separatedBy: "\n")
        let stripped = lines[0].replacingOccurrences(of: #"^[a-z]+(\([^)]*\))?!?:\s*"#, with: "", options: .regularExpression)
        lines[0] = "\(type): " + stripped
        replaceMessage(lines.joined(separator: "\n"))
    }

    /// 末尾にトレーラーを足す（もうあれば足さない）。件名だけなら空行を挟み、前の行がトレーラーなら続ける。
    private func addTrailer(_ line: String) {
        guard !message.text.contains(line) else { return }
        var text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let last = text.components(separatedBy: "\n").last ?? ""
        let lastIsTrailer = text.contains("\n") && last.range(of: #"^[A-Za-z-]+: "#, options: .regularExpression) != nil
        text += text.isEmpty ? "\n\n" + line : lastIsTrailer ? "\n" + line : "\n\n" + line
        replaceMessage(text)
    }

    private func addSignOff() {
        guard let actions else { return }
        struct Entries: Decodable {
            struct Entry: Decodable { let key: String; let value: String }
            let entries: [Entry]
        }
        actions.read("Couldn’t Read the Identity", { [repository] in try repository.info(["op": "configList"], as: Entries.self) }, then: { [weak self] list in
            let value = { (key: String) in list.entries.last { $0.key.lowercased() == key }?.value }
            guard let name = value("user.name"), let email = value("user.email") else {
                return actions.inform("No Identity", "Set user.name and user.email in the repository’s settings.")
            }
            self?.addTrailer("Signed-off-by: \(name) <\(email)>")
        })
    }

    /// 欄の中身を、打ったのと同じく取り消せるように入れ替える。
    /// 欄の 1 行目での ⌥↑（`older`）・⌥↓ で、最近のメッセージを順に呼び出す（macOS の件名の欄と同じ）。
    private func recall(older: Bool) {
        guard let recentMessages else {
            // 読んでいる間の押し直しは捨てる（読み終えたら最初の 1 回の分だけ進む）。
            guard !loadingRecent else { return }
            loadingRecent = true
            let repository = self.repository
            DispatchQueue.global(qos: .userInitiated).async {
                var seen = Set<String>()
                let messages = Self.recentCommits(repository).map(\.message).filter { !$0.isEmpty && seen.insert($0).inserted }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.recentMessages = messages
                    loadingRecent = false
                    if !messages.isEmpty { recall(older: older) }
                }
            }
            return
        }
        guard !recentMessages.isEmpty else { return }
        if recentCursor < 0 { draftBeforeRecall = message.text }
        recentCursor = max(-1, min(recentMessages.count - 1, recentCursor + (older ? 1 : -1)))
        recalling = true
        replaceMessage(recentCursor < 0 ? draftBeforeRecall ?? "" : recentMessages[recentCursor])
        recalling = false
        message.selectedRange = NSRange(location: 0, length: 0)
    }

    private func replaceMessage(_ text: String) {
        if let all = message.textRange(from: message.beginningOfDocument, to: message.endOfDocument) {
            message.replace(all, withText: text)
        } else {
            message.text = text
        }
        textViewDidChange(message)
    }

    /// 1 行目の長さを数え、本文の 72 文字を超えた分に色を敷く（git の慣習。macOS は 72 桁の縦線だが、iPhone の幅では
    /// 72 桁が欄に収まらないので、TUI と同じく超えた文字を目立たせる）。かな漢字の変換の途中は触らない。
    private func updateLengthMarks() {
        let text = message.text ?? ""
        let lines = text.components(separatedBy: "\n")
        let length = lines.first?.count ?? 0
        summaryCount.text = length == 0 ? nil : "\(length)"
        summaryCount.textColor = length > 72 ? .systemOrange : length > 50 ? .systemYellow : .tertiaryLabel
        guard message.markedTextRange == nil else { return }
        let storage = message.textStorage
        let whole = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.removeAttribute(.backgroundColor, range: whole)
        var offset = 0
        for (index, line) in lines.enumerated() {
            let utf16 = line.utf16.count
            if index > 0, line.count > 72 {
                let start = line.index(line.startIndex, offsetBy: 72)
                let skipped = line[..<start].utf16.count
                storage.addAttribute(.backgroundColor, value: UIColor.systemOrange.withAlphaComponent(0.25),
                                     range: NSRange(location: offset + skipped, length: utf16 - skipped))
            }
            offset += utf16 + 1
        }
        storage.endEditing()
    }

    /// stage 済みの変更から、AI にコミットメッセージを書かせて欄に入れる（macOS の ✨）。押し直すと止めて前の文に戻す。
    private func suggestMessage() {
        if let task = suggestTask {
            task.cancel()
            return
        }
        guard let status else { return }
        let staged = status.items.filter { $0.isStaged && $0.kind != .unmerged }
        guard !staged.isEmpty else {
            let alert = UIAlertController(title: L("Couldn’t suggest a commit message"), message: L("No files are staged"), preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default))
            return present(alert, animated: true)
        }
        let repository = self.repository
        let useCache = lastSuggestion == nil || lastSuggestion != message.text
        let before = message.text ?? ""
        setSuggesting(true)
        suggestTask = Task { [weak self] in
            do {
                let (diff, recent) = await Task.detached(priority: .userInitiated) { () -> (String, String) in
                    var out = ""
                    for item in staged where out.utf8.count < DiffText.limit {
                        if let d = try? status.diff(of: item, staged: true) { out += DiffText.make(d, path: item.path) }
                    }
                    let recent = Self.recentCommits(repository).prefix(10).map(\.message).joined(separator: "\n---\n")
                    return (out, recent)
                }.value
                let final = try await Assistant.run(
                    .suggestMessage,
                    variables: ["diff": diff, "files": staged.map(\.path).joined(separator: "\n"), "recent_messages": recent],
                    useCache: useCache, repository: repository
                ) { [weak self] partial in
                    guard let self, suggestTask != nil, !Task.isCancelled else { return }
                    putSuggestion(partial)
                }
                guard let self else { return }
                try Task.checkCancellation()
                putSuggestion(final)
                lastSuggestion = message.text
                setSuggesting(false)
            } catch {
                guard let self else { return }
                putSuggestion(before)
                setSuggesting(false)
                if !(error is CancellationError) {
                    let alert = UIAlertController(title: L("Couldn’t suggest a commit message"),
                                                  message: (error as? Assistant.Failure)?.description ?? error.localizedDescription,
                                                  preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    present(alert, animated: true)
                }
            }
        }
    }

    private func setSuggesting(_ on: Bool) {
        if !on { suggestTask = nil }
        message.isEditable = !on
        suggestButton.configuration?.image = UIImage(systemName: on ? "stop.circle" : "sparkles")
        suggestButton.accessibilityLabel = on ? L("Stop Suggesting") : L("Suggest a message with AI")
    }

    private func putSuggestion(_ text: String) {
        message.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        textViewDidChange(message)
    }

    private func updateCommitButton() {
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        commitButton.isEnabled = canCommit
        commitMenuButton.isEnabled = !busy
        var configuration = commitButton.configuration
        configuration?.showsActivityIndicator = busy
        configuration?.title = amending ? "Amend Commit" : L("Commit")
        // 押せない理由をボタンの下の行に（macOS はツールチップ）。
        var reasons: [String] = []
        if !busy, !hasStaged, !amending { reasons.append("No files are staged") }
        if !busy, text.isEmpty { reasons.append(L("Write a commit message")) }
        configuration?.subtitle = reasons.isEmpty ? nil : reasons.joined(separator: " · ")
        configuration?.titleAlignment = .center
        commitButton.configuration = configuration
    }

    // MARK: - #123 の補完

    /// GitHub の開いている Issue・PR（番号・タイトル）。RepositoryViewController が SSH 先の gh で読む（裏のスレッドで呼ぶ）。
    var issueCandidates: (@Sendable () -> [(number: Int, title: String)])?

    /// `#` を打った直後なら、開いている Issue・PR の一覧を吹き出しで出し、選んだ番号を入れる（macOS と同じ）。
    private func offerIssues(in textView: UITextView) {
        let range = textView.selectedRange
        // 変換中（IME で打っている途中）は、確定するまで待つ。全角の ＃ でもよい。
        guard let issueCandidates, textView.markedTextRange == nil, range.length == 0, range.location > 0,
              ["#", "＃"].contains((textView.text as NSString).substring(with: NSRange(location: range.location - 1, length: 1)))
        else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let items = issueCandidates()
            DispatchQueue.main.async { [weak self, weak textView] in
                // 待っている間に打ち進めていたら出さない。
                guard let self, let textView, !items.isEmpty, textView.selectedRange == range, presentedViewController == nil,
                      let caret = textView.selectedTextRange?.start else { return }
                weak var popover: UIViewController?
                let controller = UIHostingController(rootView: IssueCandidatesView(items: items) { [weak self, weak textView] number in
                    popover?.dismiss(animated: true)
                    guard let self, let textView else { return }
                    // 全角の ＃ なら半角に直して、番号を入れる。
                    let at = textView.selectedRange
                    guard at.location > 0 else { return }
                    textView.selectedRange = NSRange(location: at.location - 1, length: 1)
                    textView.insertText("#\(number)")
                    textView.becomeFirstResponder()
                    textViewDidChange(textView)
                })
                popover = controller
                controller.preferredContentSize = CGSize(width: 320, height: min(CGFloat(items.prefix(30).count) * 40, 320))
                controller.modalPresentationStyle = .popover
                controller.popoverPresentationController?.sourceView = textView
                controller.popoverPresentationController?.sourceRect = textView.caretRect(for: caret)
                controller.popoverPresentationController?.permittedArrowDirections = [.up, .down]
                controller.popoverPresentationController?.delegate = self
                present(controller, animated: true)
            }
        }
    }

    func textViewDidChange(_ textView: UITextView) {
        offerIssues(in: textView)
        if !recalling { recentCursor = -1 }
        placeholder.isHidden = !message.text.isEmpty
        updateLengthMarks()
        updateCommitButton()
        if message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            UserDefaults.standard.removeObject(forKey: draftKey)
        } else {
            UserDefaults.standard.set(message.text, forKey: draftKey)
        }
        // 行が増えたら欄を伸ばす。stage のスワイプの直後は、表の読み直しが UIKit に待たされていて行の数がずれている
        // ことがあり、そのまま batch updates をすると落ちる。ずれている間は伸ばさない（待たされた読み直しで伸びる。
        // ここで読み直すと、文字の欄が作り直されてカーソルが先頭に戻る）。
        let consistent = (0..<tableView.numberOfSections).allSatisfy {
            tableView.numberOfRows(inSection: $0) == self.tableView(tableView, numberOfRowsInSection: $0)
        }
        if consistent { tableView.performBatchUpdates(nil) }
    }

    // MARK: - 操作

    /// `work` を裏で行い、終わったら状態を読み直す。失敗はアラートで知らせる。
    private func perform(
        _ work: @escaping @Sendable () throws -> Void, committed: Bool = false, failureSheet: String? = nil,
        then: (() -> Void)? = nil
    ) {
        busy = true
        updateCommitButton()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try work() }
            DispatchQueue.main.async { [self] in
                busy = false
                if case let .failure(error) = result, let failureSheet {
                    // hooks で止まったときは出力が長いので、読めるシートで出す（macOS と同じ）。
                    HookOutputSheet.show(title: failureSheet, text: Self.describe(error), on: view.window == nil ? (openedPage ?? self) : self)
                } else if case let .failure(error) = result {
                    let alert = UIAlertController(title: L("Failed"), message: Self.describe(error), preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    // 差分のページからの操作なら、見えているそのページに出す（iPhone では Working Copy は隠れている）。
                    let host: UIViewController = view.window == nil ? (openedPage ?? self) : self
                    host.present(alert, animated: true)
                } else if committed {
                    message.text = ""
                    UserDefaults.standard.removeObject(forKey: draftKey)
                    placeholder.isHidden = false
                    updateLengthMarks()
                    onChange?(true, 0)
                    fillTemplate()
                }
                reload()
                if case .success = result { then?() }
            }
        }
    }

    private func stage(_ items: [StatusItem]) {
        let paths = items.map(\.path)
        perform { [repository] in try repository.stage(paths: paths) }
    }

    /// 片側のファイルを取る（git checkout --ours・--theirs と add）。マーカーが残っていなければ、解決した内容
    /// （rerere・ほかのエディタ）を片側で上書きしてしまうので確かめる（macOS と同じ）。
    private func takeSide(_ path: String, ours: Bool) {
        let repository = self.repository
        let title = ours ? L("Take Current File") : L("Take Incoming File")
        let take: () -> Void = { [weak self] in
            self?.perform { _ = try repository.run(["op": "takeSide", "path": path, "ours": ours]) } then: { self?.actions?.refresh() }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            struct State: Decodable { let path: String; let markers: Int }
            struct Files: Decodable { let files: [State] }
            let markers = (try? repository.info(["op": "conflictFiles"], as: Files.self))?.files.first { $0.path == path }?.markers
            DispatchQueue.main.async { [weak self] in
                guard let self, markers == 0 else { return take() }
                let ask = UIAlertController(title: L("Replace the resolved content of %@?", "\(path)"),
                                            message: L("No conflict markers are left, so it may already be resolved. It becomes one side’s whole file."),
                                            preferredStyle: .alert)
                ask.addAction(UIAlertAction(title: title, style: .destructive) { _ in take() })
                ask.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
                present(ask, animated: true)
            }
        }
    }

    private func unstage(_ items: [StatusItem]) {
        let paths = items.map(\.path)
        perform { [repository] in try repository.unstage(paths: paths) }
    }

    /// Commit を押せるか（Amend なら何も stage していなくてよい。macOS と同じ）。
    private var canCommit: Bool {
        !busy && (hasStaged || amending) && !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Amend を入れ切りする。入れたとき欄が空なら、直前のコミットのメッセージを入れて直せるようにする（macOS と同じ）。
    private func toggleAmend() {
        amending.toggle()
        updateCommitButton()
        guard amending, message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        DispatchQueue.global(qos: .userInitiated).async { [repository] in
            let text = (try? repository.run(["op": "commitMessage", "oid": "HEAD"]).text) ?? nil
            DispatchQueue.main.async { [self] in
                guard amending, message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
                replaceMessage(text)
            }
        }
    }

    @objc private func commitFromKey() { commit() }
    @objc private func commitAndPushFromKey() { commit(thenPush: true) }

    private func commit(thenPush: Bool = false) {
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canCommit else { return }
        let amend = amending
        message.resignFirstResponder()
        // hooks（pre-commit・commit-msg など）が何か書いていれば見せる（macOS と同じ）。git は SSH 先で動くので、その
        // 記録を読む。時計は SSH 先のものなので、コミットの前の最後の番号より後の記録から探す。
        final class Output: @unchecked Sendable { var text: String? }
        let output = Output()
        perform({ [repository] in
            struct Records: Decodable { let records: [ActivityRecord] }
            let records = { (try? repository.info(["op": "remoteActivity"], as: Records.self).records) ?? [] }
            let before = records().map(\.seq).max() ?? 0
            try repository.commit(message: text, amend: amend)
            output.text = records().last(where: {
                $0.seq > before && $0.kind == "git" && $0.label.hasPrefix("git commit") && $0.ok == true
            })?.output
        }, committed: true, failureSheet: L("Couldn’t Commit")) { [weak self] in
            guard let self else { return }
            amending = false
            updateCommitButton()
            // 送るのは hooks の出力を見せた後（シートが重なると後のが出ない）。上流より遅れていなければ聞かずに送る
            // （macOS の Commit and Push と同じ）。
            let push = { [weak self] in if thenPush { self?.actions?.pushWithoutAsking() } }
            guard let text = output.text, !text.isEmpty else { return push() }
            HookOutputSheet.show(title: L("Committed (hooks output)"), text: text,
                                 on: view.window == nil ? (openedPage ?? self) : self, dismissed: push)
        }
    }

    // MARK: - 表

    /// 見せている節。Unmerged はコンフリクトがあるときだけ（空の節を残すと隙間が空く）。
    private var sections: [Section] {
        showsAllFiles ? [.commit, .allFiles]
            : (conflicts.isEmpty ? [.commit] : [.commit, .conflicts]) + (showsSections ? [.staged, .unstaged] : [.mixed])
    }

    override func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch sections[section] {
        case .commit: 2
        case .conflicts: rows[.conflicts]?.count ?? 0
        case .staged: rows[.staged]?.count ?? 0
        case .unstaged: max(rows[.unstaged]?.count ?? 0, status == nil || failure != nil || staged.isEmpty && conflicts.isEmpty ? 1 : 0)
        case .mixed: max(rows[.mixed]?.count ?? 0, status == nil || failure != nil || changed.isEmpty && conflicts.isEmpty ? 1 : 0)
        case .allFiles: max(rows[.allFiles]?.count ?? 0, 1)
        }
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let section = sections[section]
        let (title, action): (String, String?) = switch section {
        case .commit: (L("Message"), nil)
        case .conflicts: (L("Unmerged (%ld)", conflicts.count), nil)
        case .staged: (L("Staged (%ld)", staged.count), staged.isEmpty ? nil : "Unstage All")
        case .unstaged: (L("Changes (%ld)", unstaged.count), unstaged.isEmpty ? nil : "Stage All")
        case .mixed: (L("Changes (%ld/%ld)", changed.filter(\.isStaged).count, changed.count), nil)
        case .allFiles: (treeFiles == nil ? L("All Files") : L("All Files (%ld)", allFilePaths.count), nil)
        }
        var label = UIListContentConfiguration.groupedHeader()
        label.text = title
        let header = UIListContentView(configuration: label)
        if section == .commit {
            // 型と Co-authored-by・Signed-off-by を入れる（macOS のメッセージの欄の ⊕）。
            let insert = UIButton(type: .system)
            insert.setImage(UIImage(systemName: "plus.circle"), for: .normal)
            insert.accessibilityLabel = "Insert"
            insert.showsMenuAsPrimaryAction = true
            insert.menu = insertMenu()
            // 最近のメッセージを選んで入れる（macOS のメッセージの欄の時計）。
            let recent = UIButton(type: .system)
            recent.setImage(UIImage(systemName: "clock.arrow.circlepath"), for: .normal)
            recent.accessibilityLabel = "Recent Messages"
            recent.showsMenuAsPrimaryAction = true
            recent.menu = recentMenu()
            let buttons = UIStackView(arrangedSubviews: [summaryCount, recent, insert])
            buttons.spacing = 16
            let stack = UIStackView(arrangedSubviews: [header, buttons])
            stack.alignment = .center
            stack.isLayoutMarginsRelativeArrangement = true
            stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 20)
            return stack
        }
        let firstFiles = sections.first { $0 != .commit } == section
        let listButtons = !firstFiles ? [] : section == .allFiles ? [layoutButton()] : [layoutButton(), sectionsButton()]
        if section == .mixed {
            // 見出しのチェック: すべてを含める・外す（macOS の一覧の頭のチェック）。
            let check = Check(changed)
            let all = UIButton(type: .system)
            all.setImage(UIImage(systemName: check.symbol), for: .normal)
            all.tintColor = check.tint
            all.accessibilityLabel = "Include All"
            all.accessibilityValue = check.help
            all.isEnabled = !changed.isEmpty
            all.addAction(UIAction { [weak self] _ in self.map { $0.toggle($0.changed) } }, for: .touchUpInside)
            all.setContentHuggingPriority(.required, for: .horizontal)
            label.directionalLayoutMargins.leading = 8
            header.configuration = label
            header.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let stack = UIStackView(arrangedSubviews: [all, header] + listButtons)
            stack.spacing = 16
            stack.setCustomSpacing(0, after: all)
            stack.alignment = .center
            stack.isLayoutMarginsRelativeArrangement = true
            stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 22, bottom: 0, trailing: 20)
            return stack
        }
        guard let action else {
            guard firstFiles else { return header }
            let stack = UIStackView(arrangedSubviews: [header] + listButtons)
            stack.spacing = 16
            stack.alignment = .center
            stack.isLayoutMarginsRelativeArrangement = true
            stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 20)
            return stack
        }
        let button = UIButton(type: .system)
        button.setTitle(action, for: .normal)
        button.titleLabel?.font = .preferredFont(forTextStyle: .footnote)
        button.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            section == .staged ? unstage(staged) : stage(unstaged)
        }, for: .touchUpInside)
        let stack = UIStackView(arrangedSubviews: [header] + listButtons + [button])
        stack.spacing = 16
        stack.alignment = .center
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 20)
        return stack
    }

    /// sparse checkout なら、一覧の上（メッセージの節の下）にそう出す。取り出していないフォルダのファイルは変更に
    /// 出ない。押すと Settings の Fetching and Folders（macOS と同じ）。
    private var sparse: RepositoryShape.Sparse?
    var onShowFolders: (() -> Void)?

    func setSparse(_ sparse: RepositoryShape.Sparse?) {
        guard sparse != self.sparse else { return }
        self.sparse = sparse
        guard isViewLoaded else { return }
        tableView.reloadData()
    }

    override func tableView(_ tableView: UITableView, viewForFooterInSection section: Int) -> UIView? {
        guard sections[section] == .commit else { return nil }
        // 一覧の上の Changes ／ All Files（macOS と同じ）。sparse checkout ならその下にそう出す。
        let stack = UIStackView(arrangedSubviews: [contentSwitch])
        stack.axis = .vertical
        stack.alignment = .fill
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 12, leading: 20, bottom: 0, trailing: 20)
        if let button = sparseButton() { stack.addArrangedSubview(button) }
        return stack
    }

    private func sparseButton() -> UIButton? {
        guard let sparse else { return nil }
        var config = UIButton.Configuration.plain()
        config.title = sparse.cone ? L("Only some folders are checked out (%ld)", Int(sparse.folders.count)) : L("Only some files are checked out")
        config.image = UIImage(systemName: "folder.badge.minus")
        config.imagePadding = 6
        config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(textStyle: .footnote)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var attributes = $0
            attributes.font = .preferredFont(forTextStyle: .footnote)
            return attributes
        }
        config.baseForegroundColor = .secondaryLabel
        config.contentInsets = NSDirectionalEdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0)
        let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.onShowFolders?() })
        button.contentHorizontalAlignment = .leading
        button.accessibilityHint = "Change them in Settings > Fetching and Folders."
        return button
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let section = sections[indexPath.section]
        if section == .commit {
            let cell = tableView.dequeueReusableCell(withIdentifier: "commit", for: indexPath)
            cell.selectionStyle = .none
            cell.contentView.subviews.forEach { $0.removeFromSuperview() }
            let view: UIView = indexPath.row == 0 ? message : commitRow
            view.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(view)
            let guide = cell.contentView.layoutMarginsGuide
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
                view.topAnchor.constraint(equalTo: guide.topAnchor),
                view.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
                view.heightAnchor.constraint(greaterThanOrEqualToConstant: indexPath.row == 0 ? 66 : 34),
            ])
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "file", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        cell.indentationLevel = 0
        if case let .folder(name, path, depth) = row(at: indexPath) {
            var folder = UIListContentConfiguration.cell()
            folder.text = name + "/"
            folder.textProperties.color = .secondaryLabel
            if section == .mixed {
                let check = Check(files(under: path, in: .mixed))
                folder.image = UIImage(systemName: check.symbol)
                folder.imageProperties.tintColor = check.tint
                cell.accessibilityValue = check.help
            } else {
                folder.image = UIImage(systemName: "folder")
                folder.imageProperties.tintColor = .secondaryLabel
                cell.accessibilityValue = nil
            }
            folder.directionalLayoutMargins.leading += CGFloat(depth) * 16
            if section == .allFiles, changed.contains(where: { $0.path.hasPrefix(path + "/") }) {
                // 変更を含むフォルダは ●（macOS と同じ）。
                folder.text = name + "/  ●"
            }
            cell.contentConfiguration = folder
            cell.selectionStyle = .default
            cell.accessoryType = .none
            let open = !collapsed.contains(folderKey(section, path))
            let chevron = UIImageView(image: UIImage(systemName: open ? "chevron.down" : "chevron.forward",
                                                     withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .small)))
            chevron.tintColor = .tertiaryLabel
            cell.accessoryView = chevron
            return cell
        }
        if case let .tree(path, item, depth) = row(at: indexPath) {
            configureTreeCell(cell, path: path, item: item, depth: depth)
            return cell
        }
        guard case let .file(item, depth) = row(at: indexPath) else {
            content.text = failure ?? (section == .allFiles ? (treeFiles == nil ? L("Loading…") : L("No files match “%@”", query))
                : status == nil ? L("Loading…") : query.isEmpty ? L("No changes") : L("No changed files match “%@”", query))
            content.textProperties.color = .secondaryLabel
            cell.contentConfiguration = content
            cell.selectionStyle = .none
            cell.accessoryType = .none
            cell.accessoryView = nil
            return cell
        }
        let name = (item.path as NSString).lastPathComponent
        let folder = (item.path as NSString).deletingLastPathComponent
        content.text = layout == .list ? item.path : name
        content.secondaryText = layout == .fileName && !folder.isEmpty ? folder : nil
        content.directionalLayoutMargins.leading += CGFloat(depth) * 16
        content.secondaryTextProperties.color = .secondaryLabel
        let (symbol, color) = Self.mark(item, staged: section == .staged)
        // Mixed では左にチェック（押すと含める・外す）、変わり方の印は右に小さく。
        let check = section == .mixed && item.kind != .unmerged ? Check(item) : nil
        content.image = UIImage(systemName: check?.symbol ?? symbol)
        content.imageProperties.tintColor = check?.tint ?? color
        cell.accessibilityValue = check?.help
        cell.contentConfiguration = content
        cell.selectionStyle = .default
        cell.accessoryType = .disclosureIndicator
        let stat = switch section {
        case .staged: stagedStats[item.path]
        case .unstaged: unstagedStats[item.path]
        case .mixed: mixedStats[item.path]
        default: nil as (added: Int?, removed: Int?)?
        }
        let markView = check == nil ? nil : UIImageView(image: UIImage(systemName: symbol,
                                                                     withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .small)))
        markView?.tintColor = color
        if let text = Self.statText(stat) ?? (markView == nil ? nil : NSAttributedString()) {
            // 数の右に、ほかの行と同じ ›（accessoryView は › を置き換えるので、自分で並べる）。
            let label = UILabel()
            label.attributedText = text
            let chevron = UIImageView(image: UIImage(systemName: "chevron.forward",
                                                     withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote, scale: .small)))
            chevron.tintColor = .tertiaryLabel
            let stack = UIStackView(arrangedSubviews: [markView, label, chevron].compactMap { $0 })
            stack.spacing = 8
            stack.alignment = .center
            stack.frame.size = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
            cell.accessoryView = stack
        } else {
            cell.accessoryView = nil
        }
        return cell
    }

    /// All Files の行: 変えたファイルは印（消したファイルは赤の取り消し線）、変えていないファイルは灰色の書類。
    private func configureTreeCell(_ cell: UITableViewCell, path: String, item: StatusItem?, depth: Int) {
        var content = UIListContentConfiguration.subtitleCell()
        let name = (path as NSString).lastPathComponent
        let folder = (path as NSString).deletingLastPathComponent
        let text = layout == .list ? path : name
        let deleted = item.map { $0.indexState == "D" || $0.worktreeState == "D" } ?? false
        content.attributedText = NSAttributedString(string: text, attributes: deleted
            ? [.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: UIColor.systemRed] : [:])
        content.secondaryText = layout == .fileName && !folder.isEmpty ? folder : nil
        content.secondaryTextProperties.color = .secondaryLabel
        content.directionalLayoutMargins.leading += CGFloat(depth) * 16
        if let item {
            let (symbol, color) = Self.mark(item, staged: item.isStaged && !item.isUnstaged)
            content.image = UIImage(systemName: symbol)
            content.imageProperties.tintColor = color
        } else {
            content.image = UIImage(systemName: "doc")
            content.imageProperties.tintColor = .tertiaryLabel
        }
        cell.contentConfiguration = content
        cell.selectionStyle = .default
        cell.accessoryView = nil
        cell.accessoryType = .disclosureIndicator
    }

    /// 変わり方の印（コミットの変更ファイルと同じ色。untracked は灰色の ?）。
    private static func mark(_ item: StatusItem, staged: Bool) -> (String, UIColor) {
        if item.kind == .untracked { return ("questionmark.square.fill", .systemGray) }
        if item.kind == .unmerged { return ("exclamationmark.triangle.fill", .systemRed) }
        switch staged ? item.indexState : item.worktreeState {
        case "A": return ("plus.square.fill", .systemGreen)
        case "D": return ("minus.square.fill", .systemRed)
        case "R": return ("arrow.right.square.fill", .systemBlue)
        default: return ("pencil.circle.fill", .systemOrange)
        }
    }

    private func item(at indexPath: IndexPath) -> (StatusItem, Bool)? {
        switch sections[indexPath.section] {
        case .commit: nil
        case let section:
            if case let .tree(_, item?, _) = row(at: indexPath) {
                (item, item.isStaged && !item.isUnstaged)
            } else if case let .file(item, _) = row(at: indexPath) {
                // Mixed では、作業ツリーに変更が残っていなければ stage した側を見る。
                (item, section == .staged || section == .mixed && item.isStaged && !item.isUnstaged)
            } else { nil }
        }
    }

    private func row(at indexPath: IndexPath) -> Row? {
        let list = rows[sections[indexPath.section]] ?? []
        return indexPath.row < list.count ? list[indexPath.row] : nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if case let .folder(_, path, _) = row(at: indexPath) {
            tableView.deselectRow(at: indexPath, animated: true)
            let key = folderKey(sections[indexPath.section], path)
            if collapsed.remove(key) == nil { collapsed.insert(key) }
            rebuildRows()
            return reloadKeepingSelection()
        }
        if isEditing { return updateSelectionBar() }
        if case let .tree(path, nil, _) = row(at: indexPath) { return openContents(path) }
        guard let (item, isStaged) = item(at: indexPath), let status else { return }
        open(item, staged: isStaged, in: status)
    }

    /// コンフリクトのファイルの数（サイドバーの Conflicts の行）。
    var conflictCount: Int { status?.items.filter { $0.kind == .unmerged }.count ?? 0 }
    private var wantsFirstConflict = false

    /// 最初のコンフリクトのファイルを選んで開く（サイドバーの Conflicts。macOS と同じ）。まだ読んでいなければ読んだ後に。
    func selectFirstConflict() {
        guard let status else {
            wantsFirstConflict = true
            return
        }
        // 木ではフォルダの行が先に来る。最初のファイルの行を選ぶ（畳んであれば選ばずに開く）。
        guard let section = sections.firstIndex(of: .conflicts),
              let first = (rows[.conflicts] ?? []).lazy.compactMap({ if case let .file(item, _) = $0 { item } else { nil } }).first
                ?? conflicts.first else { return }
        if let row = rows[.conflicts]?.firstIndex(where: { if case let .file(item, _) = $0 { item.path == first.path } else { false } }) {
            tableView.selectRow(at: IndexPath(row: row, section: section), animated: false, scrollPosition: .middle)
        }
        open(first, staged: false, in: status)
    }

    /// All Files で変えていないファイルを開く: 今の中身（HEAD と同じ）を、変わっていない行として出す。
    private func openContents(_ path: String) {
        guard let treeHead, let head = Data(hex: treeHead) else { return }
        opened = nil
        openedPage = nil
        let repository = self.repository
        let page = DiffViewController(path: path, label: path) { try repository.treeFile(commit: head, path: path) }
        page.fileMenu = { [weak self] in
            (self?.historyMenu(path: path) ?? []) + [UIAction(title: L("Copy Path"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = path
            }]
        }
        onOpen?(page)
    }

    private func open(_ item: StatusItem, staged isStaged: Bool, in status: WorkingStatus) {
        // コンフリクトのファイルはマージエディタで開く（macOS と同じ。画面いっぱいに重ねる）。
        if item.kind == .unmerged, let repository = actions?.repository { return openMergeEditor(item.path, repository: repository) }
        opened = (item.path, isStaged)
        onOpen?(diffPage(item, staged: isStaged, in: status))
    }

    private func openMergeEditor(_ path: String, repository: Repository) {
        let editor = MergeEditorViewController(path: path, repository: repository)
        editor.onResolved = { [weak self] in
            self?.reload()
            self?.actions?.refresh()
        }
        let navigation = UINavigationController(rootViewController: editor)
        navigation.modalPresentationStyle = .fullScreen
        // Conflicts の行から来たときは、この画面はまだ窓に入っていない。リポジトリの画面から重ねる。
        var presenter: UIViewController = actions?.host ?? self
        while let top = presenter.presentedViewController { presenter = top }
        presenter.present(navigation, animated: true) { [weak self] in
            if let selected = self?.tableView.indexPathForSelectedRow { self?.tableView.deselectRow(at: selected, animated: true) }
        }
    }

    /// AI の入力の箱の「＋」: Working Copy の変更（stage 済みと、まだのもの）の差分を添える。変更がなければ nil。
    func assistantAttachment() -> AssistantAttachmentSource? {
        guard let status else { return nil }
        let items = status.items.filter { $0.kind != .unmerged && ($0.isStaged || $0.isUnstaged) }
        guard !items.isEmpty else { return nil }
        return AssistantAttachmentSource(title: L("Working Copy Changes"), symbol: "square.and.pencil") {
            let diff = await Task.detached(priority: .userInitiated) { () -> String in
                var out = ""
                for item in items where out.utf8.count < DiffText.limit {
                    if item.isStaged, let d = try? status.diff(of: item, staged: true) { out += DiffText.make(d, path: item.path) }
                    if item.isUnstaged, let d = try? status.diff(of: item, staged: false) { out += DiffText.make(d, path: item.path) }
                }
                return out
            }.value
            return AssistFile(path: "Working Copy", text: diff)
        }
    }

    private func diffPage(_ item: StatusItem, staged: Bool, in status: WorkingStatus) -> DiffViewController {
        let page = DiffViewController(path: item.path, label: diffLabel(item.path, staged: staged),
                                      options: diffLoader(item, staged: staged, in: status))
        // All Files では、変えたファイルもファイル全体の差分にする（macOS と同じ）。
        page.foldsGaps = !showsAllFiles
        page.startsWithWholeFile = showsAllFiles
        configureSide(of: page, item: item, staged: staged)
        // 整形した Markdown の中の画像は作業ツリーから読む（macOS と同じ）。
        let repository = repository
        page.previewImage = { repository.worktreeFile($0) }
        // VectorDrawable の前は HEAD の資源、後は作業ツリーの資源で描く（macOS と同じ）。
        page.drawableSource = { path, data, before, fallback, dark in
            guard let head = (try? repository.resolveCommit("HEAD")).flatMap({ Data(hex: $0) }) else { return nil }
            return before
                ? try? repository.vectorDrawable(commit: head, path: path, data: data, fallback: fallback, dark: dark)
                : try? repository.vectorDrawableInWorktree(head: head, path: path, data: data, fallback: fallback, dark: dark)
        }
        page.onMoveFile = { [weak self] step in self?.moveFile(by: step) }
        page.explainHunk = { [weak page] path, hunk in
            guard let page else { return }
            AssistantViewController.explainHunk(
                path: path, hunk: hunk, message: "", file: { repository.worktreeFile(path) }, in: repository, from: page)
        }
        page.fileMenu = { [weak self] in
            (self?.historyMenu(for: item) ?? []) + [UIAction(title: L("Copy Path"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = item.path
            }]
        }
        openedPage = page
        return page
    }

    /// 選んだいくつかのファイルの差分を、見出しでつないで並べる（macOS と同じく上から「一度に開いて並べるファイル」
    /// の数まで）。Unstaged・Staged の行はその側、All なら両方を合わせた差分。その側に変更のないファイルは並べない。
    /// 行の stage は 1 つのファイルの差分で（見出しの長押しで開く）。
    private func stackedPage(_ chosen: [(StatusItem, Bool)], in status: WorkingStatus) -> DiffViewController {
        let all = showsAll
        var seen = Set<String>()
        let candidates = chosen.filter { item, staged in
            item.kind != .unmerged && (all ? seen.insert(item.path).inserted : staged ? item.isStaged : item.isUnstaged)
        }
        let shown = Array(candidates.prefix(DiffOpenFiles.count))
        var label = L("%ld Files", chosen.count)
        if candidates.count > shown.count { label += L(" (showing the first %ld)", shown.count) }
        let page = DiffViewController(path: label, label: label, options: { options in
            let diffs = try shown.compactMap { item, staged -> WorkingFileDiff? in
                if all {
                    guard options.whitespace == .exact else {
                        throw DiffNote(L("All can’t be shown while whitespace is ignored. See Unstaged and Staged."))
                    }
                    return try status.combinedDiff(of: item, context: options.context)
                }
                return try status.diff(of: item, staged: staged, context: options.context, whitespace: options.whitespace)
            }
            guard !diffs.isEmpty else { throw DiffNote("No changes in these files") }
            return WorkingStackedDiff(files: diffs, collapsed: diffs.map { _ in false })
        })
        page.stackedFileMenu = { [weak self] file in
            guard let self, file < shown.count else { return nil }
            let (item, staged) = shown[file]
            return [UIAction(title: "Open This File", image: UIImage(systemName: "doc.text")) { [weak self] _ in
                guard let self, let status = self.status else { return }
                self.opened = (item.path, staged)
                self.onOpen?(self.diffPage(item, staged: staged, in: status))
            }, UIAction(title: L("Copy Path"), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = item.path
            }]
        }
        return page
    }

    private func diffLabel(_ path: String, staged: Bool) -> String {
        (showsAll ? "All: " : staged ? "Staged: " : "") + path
    }

    /// 見る側の差分を読む関数。その側に変更がない・All で表せないときは、そう出す（macOS と同じ文言）。
    private func diffLoader(_ item: StatusItem, staged: Bool, in status: WorkingStatus) -> (DiffViewController.Options) throws -> FileDiff {
        if showsAll {
            return { options in
                guard options.whitespace == .exact else {
                    throw DiffNote(L("All can’t be shown while whitespace is ignored. See Unstaged and Staged."))
                }
                guard let diff = try status.combinedDiff(of: item, context: options.context, openGaps: options.gaps) else {
                    throw DiffNote(L("This file’s staged and unstaged changes can’t be shown in one diff. See Unstaged and Staged."))
                }
                return diff
            }
        }
        guard item.kind == .unmerged || (staged ? item.isStaged : item.isUnstaged) else {
            let note = DiffNote(staged ? L("No staged changes in this file") : L("No unstaged changes in this file"))
            return { _ in throw note }
        }
        return { try status.diff(of: item, staged: staged, context: $0.context, openGaps: $0.gaps, whitespace: $0.whitespace) }
    }

    /// 差分のページの Unstaged・Staged・All と、それぞれの行の操作。
    private func configureSide(of page: DiffViewController, item: StatusItem, staged: Bool) {
        page.rowActions = showsAll ? nil : rowActions(for: item, staged: staged)
        page.setStaged = !showsAll ? nil : { [weak self] diff, rows, staged in
            self?.perform { try diff.setStaged(rows: rows, staged: staged) }
        }
        guard item.kind != .unmerged else { return page.sideSwitch = nil }
        page.sideSwitch = .init(selected: showsAll ? 2 : staged ? 1 : 0) { [weak self, weak page] index in
            guard let self, let page else { return }
            switchSide(to: index, on: page)
        }
    }

    /// 差分の見る側を替える。一覧の選択も、その側の節の行に移す（その節になければ、そのまま）。
    private func switchSide(to index: Int, on page: DiffViewController) {
        guard let opened, let status, let item = status.items.first(where: { $0.path == opened.path && $0.kind != .unmerged }) else { return }
        showsAll = index == 2
        UserDefaults.standard.set(showsAll, forKey: "workingCopyShowsAll")
        let staged = index == 2 ? opened.staged : index == 1
        self.opened = (opened.path, staged)
        if index < 2, !isEditing, let indexPath = indexPath(of: opened.path, staged: staged) {
            tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
        }
        page.setLabel(diffLabel(item.path, staged: staged))
        configureSide(of: page, item: item, staged: staged)
        page.reload(options: diffLoader(item, staged: staged, in: status))
    }

    /// ⌥J・⌥K: 一覧の並びで次・前のファイルの差分を出す（コンフリクトのファイルは飛ばす）。
    private func moveFile(by step: Int) {
        guard let opened, let status else { return }
        var files: [(IndexPath, StatusItem, Bool)] = []
        for section in 0..<tableView.numberOfSections {
            for row in 0..<tableView.numberOfRows(inSection: section) {
                let indexPath = IndexPath(row: row, section: section)
                if let (item, staged) = item(at: indexPath), item.kind != .unmerged { files.append((indexPath, item, staged)) }
            }
        }
        guard let current = files.firstIndex(where: { $0.1.path == opened.path && $0.2 == opened.staged })
            ?? files.firstIndex(where: { $0.1.path == opened.path }),
            files.indices.contains(current + step) else { return }
        let (indexPath, item, staged) = files[current + step]
        if !isEditing { tableView.selectRow(at: indexPath, animated: false, scrollPosition: .middle) }
        open(item, staged: staged, in: status)
    }

    /// その側の節の、そのファイルの行。
    private func indexPath(of path: String, staged: Bool) -> IndexPath? {
        for section in 0..<tableView.numberOfSections {
            for row in 0..<tableView.numberOfRows(inSection: section) {
                let indexPath = IndexPath(row: row, section: section)
                if let (item, isStaged) = item(at: indexPath), item.path == path, isStaged == staged { return indexPath }
            }
        }
        return nil
    }

    /// 差分の代わりに出す一言（エラーではない）。
    private struct DiffNote: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    /// 差分の hunk・行の Stage・Unstage・Discard。コンフリクトのファイルは行ごとに扱わない（macOS と同じ）。
    private func rowActions(for item: StatusItem, staged: Bool) -> DiffViewController.RowActions? {
        guard item.kind != .unmerged else { return nil }
        return .init(staged: staged) { [weak self] diff, rows, discard in
            self?.perform {
                if discard { try diff.discard(rows: rows) } else { try diff.stage(rows: rows) }
            } then: { [weak self] in
                // 捨てたら Undo の記録が増えるので、ツールバーの Undo も読み直す。
                if discard { self?.actions?.refresh() }
            }
        }
    }

    /// 読み直した後、出している差分を新しい状態で出し直す。そのファイルがその側になくなっていれば空にする。
    private func reopen() {
        guard let opened, let status else { return }
        // 見る側を替えられるので、ファイルがどちらの節にあっても同じページで読み直す（その側に変更がなければそう出す）。
        let item = (conflicts + staged + unstaged).first(where: { $0.path == opened.path })
        // 差分のページが見えていれば（iPhone で差分を開いている・iPad の右の列）、そのページのまま読み直す。
        if let page = openedPage, page.view.window != nil {
            if let item {
                configureSide(of: page, item: item, staged: opened.staged)
                page.reload(options: diffLoader(item, staged: opened.staged, in: status))
            } else {
                page.clear(opened.staged ? "No staged changes" : L("No changes"))
            }
            return
        }
        guard view.window != nil else { return }
        if let item {
            onRefresh?(diffPage(item, staged: opened.staged, in: status))
        } else {
            self.opened = nil
            onRefresh?(placeholderPage("No File Selected"))
        }
    }

    override func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        guard let (item, isStaged) = item(at: indexPath) else { return nil }
        let action = UIContextualAction(style: .normal, title: isStaged ? "Unstage" : "Stage") { [weak self] _, _, done in
            isStaged ? self?.unstage([item]) : self?.stage([item])
            done(true)
        }
        action.backgroundColor = isStaged ? .systemOrange : .systemGreen
        return UISwipeActionsConfiguration(actions: [action])
    }

    /// 右へのスワイプで変更を捨てる（stage していない側だけ。コンフリクトは捨てない）。
    override func tableView(_ tableView: UITableView, leadingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        guard let (item, isStaged) = item(at: indexPath), !isStaged, item.kind != .unmerged else { return nil }
        let untracked = item.kind == .untracked
        let action = UIContextualAction(style: .destructive, title: untracked ? L("Delete") : "Discard") { [weak self] _, _, done in
            self?.discard(item)
            done(false)
        }
        action.image = UIImage(systemName: untracked ? "trash" : "arrow.uturn.backward")
        let configuration = UISwipeActionsConfiguration(actions: [action])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
        -> UIContextMenuConfiguration? {
        if case let .folder(_, path, _) = row(at: indexPath), !isEditing {
            let section = sections[indexPath.section]
            let under = files(under: path, in: section)
            guard section != .conflicts, !under.isEmpty else { return nil }
            return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
                UIMenu(children: [
                    section == .staged || section == .mixed && Check(under) == .on
                        ? UIAction(title: L("Unstage %ld Files", under.count), image: UIImage(systemName: "minus.circle")) { _ in self?.unstage(under) }
                        : UIAction(title: L("Stage %ld Files", under.count), image: UIImage(systemName: "plus.circle")) { _ in self?.stage(under) },
                    UIAction(title: L("Copy Path"), image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = path },
                ])
            })
        }
        guard let (item, isStaged) = item(at: indexPath) else { return nil }
        // 選んでいる間の長押しは、選んだファイルの操作（選んでいない行なら、まずそれも選ぶ）。
        if isEditing {
            if !(tableView.indexPathsForSelectedRows ?? []).contains(indexPath) {
                tableView.selectRow(at: indexPath, animated: false, scrollPosition: .none)
                updateSelectionBar()
            }
            return UIContextMenuConfiguration(actionProvider: { [weak self] _ in UIMenu(children: self?.selectionMenu() ?? []) })
        }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            var first: [UIMenuElement] = [
                isStaged
                    ? UIAction(title: "Unstage", image: UIImage(systemName: "minus.circle")) { _ in self?.unstage([item]) }
                    : UIAction(title: "Stage", image: UIImage(systemName: "plus.circle")) { _ in self?.stage([item]) },
            ]
            // コンフリクトのファイルは、マージエディタを開かずに片側のファイルを取れる（macOS の右クリックと同じ）。
            if item.kind == .unmerged, let repository = self?.actions?.repository {
                first = [
                    UIAction(title: "Open in Merge Editor", image: UIImage(systemName: "arrow.triangle.merge")) { _ in
                        self?.openMergeEditor(item.path, repository: repository)
                    },
                    UIAction(title: L("Take Current File")) { _ in self?.takeSide(item.path, ours: true) },
                    UIAction(title: L("Take Incoming File")) { _ in self?.takeSide(item.path, ours: false) },
                    UIAction(title: L("Mark Resolved"), image: UIImage(systemName: "checkmark.circle")) { _ in self?.stage([item]) },
                ]
            }
            if item.kind != .unmerged {
                first.append(UIAction(title: "Stash…", image: UIImage(systemName: "archivebox")) { _ in
                    self?.actions?.stash(paths: [item.path], untrackedChosen: item.kind == .untracked)
                })
            }
            if !isStaged, item.kind != .unmerged {
                let untracked = item.kind == .untracked
                first.append(UIAction(title: untracked ? "Delete…" : "Discard Changes…",
                                      image: UIImage(systemName: untracked ? "trash" : "arrow.uturn.backward"),
                                      attributes: .destructive) { _ in self?.discard(item) })
            }
            // untracked のファイルにはまだ履歴がない。代わりに .gitignore に足せる（そのパスか、拡張子のパターン）。
            var look: [UIMenuElement] = []
            if let self, item.kind == .untracked {
                var patterns = [item.path]
                let ext = (item.path as NSString).pathExtension
                if !ext.isEmpty { patterns.append("*." + ext) }
                look += patterns.map { pattern in
                    UIAction(title: L("Add “%@” to .gitignore", "\(pattern)"), image: UIImage(systemName: "eye.slash")) { [weak self] _ in
                        self?.addToGitignore(pattern)
                    }
                }
            }
            look += self?.historyMenu(for: item) ?? []
            return UIMenu(children: [
                UIMenu(options: .displayInline, children: first),
                UIMenu(options: .displayInline, children: look),
                UIAction(title: L("Copy Path"), image: UIImage(systemName: "doc.on.doc")) { _ in
                    UIPasteboard.general.string = item.path
                },
                UIAction(title: "Select", image: UIImage(systemName: "checkmark.circle")) { _ in
                    self?.startSelecting(at: indexPath)
                },
            ])
        })
    }

    /// ファイルの Blame・File History（長押しと、差分の画面の見出しの ⋯ で同じ）。untracked のファイルにはまだ履歴がない。
    /// 変えていないファイルの Blame・File History。
    private func historyMenu(path: String) -> [UIMenuElement] {
        guard let tools = fileTools else { return [] }
        let repository = self.repository
        return [UIMenu(options: .displayInline, children: [
            UIAction(title: L("Blame"), image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")) { _ in
                tools.blame(path, rev: nil, repository: repository)
            },
            UIAction(title: "File History", image: UIImage(systemName: "clock.arrow.circlepath")) { _ in
                tools.fileHistory(path, repository: repository)
            },
        ])]
    }

    private func historyMenu(for item: StatusItem) -> [UIMenuElement] {
        guard let tools = fileTools, item.kind != .untracked, !item.isSubmodule else { return [] }
        let repository = self.repository
        var look: [UIMenuElement] = []
        if item.worktreeState != "D", item.indexState != "D" {
            look.append(UIAction(title: L("Blame"), image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")) { _ in
                tools.blame(item.path, rev: nil, repository: repository)
            })
        }
        look.append(UIAction(title: "File History", image: UIImage(systemName: "clock.arrow.circlepath")) { _ in
            tools.fileHistory(item.path, repository: repository)
        })
        return [UIMenu(options: .displayInline, children: look)]
    }

    /// `.gitignore` の終わりに `pattern` を足す（もうあれば何もしない）。
    private func addToGitignore(_ pattern: String) {
        guard let actions else { return }
        nonisolated struct Ignore: Decodable { let gitignore: String; let exclude: String }
        actions.read("Couldn’t Read .gitignore", { [repository] in try repository.info(["op": "ignoreFiles"], as: Ignore.self) }) { files in
            var gitignore = files.gitignore
            if gitignore.split(separator: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces) == pattern }) { return }
            if !gitignore.isEmpty, !gitignore.hasSuffix("\n") { gitignore += "\n" }
            gitignore += pattern + "\n"
            actions.perform([["op": "saveIgnoreFiles", "gitignore": gitignore, "exclude": files.exclude]],
                            failure: "Couldn’t Change .gitignore")
        }
    }

    // MARK: - キーボード（macOS と同じく、Space で stage・unstage、⌫ で変更を捨てる）

    override var keyCommands: [UIKeyCommand]? {
        // ⌘Return で Commit、⇧⌘Return で Commit and Push（macOS と同じキー。メッセージの欄にいても効く）。
        let commit = UIKeyCommand(title: L("Commit"), action: #selector(commitFromKey), input: "\r", modifierFlags: .command)
        let push = UIKeyCommand(title: "Commit and Push", action: #selector(commitAndPushFromKey), input: "\r",
                                modifierFlags: [.command, .shift])
        commit.wantsPriorityOverSystemBehavior = true
        push.wantsPriorityOverSystemBehavior = true
        // 文字を打っている欄（メッセージ・絞り込み）では、Space と ⌫ はその欄のもの。
        guard !message.isFirstResponder, navigationItem.searchController?.searchBar.searchTextField.isFirstResponder != true
        else { return (super.keyCommands ?? []) + [commit, push] }
        let toggle = UIKeyCommand(title: "Stage or Unstage", action: #selector(toggleSelectedFiles), input: " ")
        let discard = UIKeyCommand(title: "Discard Changes…", action: #selector(discardSelectedFile), input: "\u{8}")
        toggle.wantsPriorityOverSystemBehavior = true
        discard.wantsPriorityOverSystemBehavior = true
        return (super.keyCommands ?? []) + [commit, push, toggle, discard]
    }

    /// 選んでいるファイル（選んでいる間はそのすべて、そうでなければ開いている 1 つ）。
    private var keyboardTargets: [(StatusItem, Bool)] {
        if isEditing { return selectedItems }
        return tableView.indexPathForSelectedRow.flatMap(item(at:)).map { [$0] } ?? []
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(commitFromKey) || action == #selector(commitAndPushFromKey) { return canCommit }
        if action == #selector(toggleSelectedFiles) {
            return !busy && keyboardTargets.contains { $0.0.kind != .unmerged || !$0.1 }
        }
        if action == #selector(discardSelectedFile) {
            let targets = keyboardTargets
            return !busy && targets.count == 1 && !targets[0].1 && targets[0].0.kind != .unmerged
        }
        return super.canPerformAction(action, withSender: sender)
    }

    /// stage したものは unstage、していないものは stage する（コンフリクトは stage で解決済みにする）。
    @objc private func toggleSelectedFiles() {
        let targets = keyboardTargets
        let toUnstage = targets.filter { $0.1 }.map(\.0)
        let toStage = targets.filter { !$0.1 }.map(\.0)
        let unstagePaths = toUnstage.map(\.path)
        let stagePaths = toStage.map(\.path)
        perform { [repository] in
            if !unstagePaths.isEmpty { try repository.unstage(paths: unstagePaths) }
            if !stagePaths.isEmpty { try repository.stage(paths: stagePaths) }
        }
    }

    @objc private func discardSelectedFile() {
        guard let (item, _) = keyboardTargets.first else { return }
        discard(item)
    }

    /// 1 ファイルの変更を捨てる前に確かめる。作業ツリーを index の内容に戻すので、stage した分は残る。
    /// untracked のファイルは消す（git の記録にないので Undo では戻せない）。
    private func discard(_ item: StatusItem) {
        guard let actions else { return }
        if item.kind == .untracked {
            actions.ask(L("Delete %@?", "\(item.path)"), "It’s untracked. This can’t be undone.", actions: [
                (L("Delete"), .destructive, { actions.perform([["op": "deleteUntracked", "paths": [item.path]]], failure: "Couldn’t Delete") }),
            ])
        } else {
            actions.ask(L("Discard changes to %@?", "\(item.path)"), "You can Undo this.", actions: [
                ("Discard", .destructive, { actions.perform([["op": "discard", "paths": [item.path]]], failure: L("Couldn’t Discard")) }),
            ])
        }
    }
}

/// hooks の出力（git が標準エラーに書いたもの）を等幅の字体で読めるシート（macOS の HookOutputSheet）。
enum HookOutputSheet {
    static func show(title: String, text: String, on host: UIViewController, dismissed: (() -> Void)? = nil) {
        let page = UIViewController()
        page.title = title
        let view = UITextView()
        view.isEditable = false
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.text = text
        view.alwaysBounceVertical = true
        view.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        page.view = view
        let navigation = UINavigationController(rootViewController: page)
        page.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak navigation] _ in
            navigation?.dismiss(animated: true, completion: dismissed)
        })
        if let dismissed {
            let watcher = SheetDismissal(dismissed)
            navigation.presentationController?.delegate = watcher
            objc_setAssociatedObject(navigation, &SheetDismissal.key, watcher, .OBJC_ASSOCIATION_RETAIN)
        }
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        navigation.sheetPresentationController?.prefersGrabberVisible = true
        host.present(navigation, animated: true)
    }
}

/// スワイプで閉じたシートを知らせる。
final class SheetDismissal: NSObject, UIAdaptivePresentationControllerDelegate {
    nonisolated(unsafe) static var key = 0
    private let dismissed: () -> Void
    init(_ dismissed: @escaping () -> Void) { self.dismissed = dismissed }
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) { dismissed() }
}

/// 1 行目で ⌥↑・⌥↓ を受け取る欄（ほかの行では、段落の頭・終わりへ動く OS のふるまいのまま）。
final class RecallTextView: UITextView {
    var onRecall: ((_ older: Bool) -> Void)?

    override var keyCommands: [UIKeyCommand]? {
        let commands = [(UIKeyCommand.inputUpArrow, #selector(recallOlder)), (UIKeyCommand.inputDownArrow, #selector(recallNewer))].map { input, action in
            let command = UIKeyCommand(input: input, modifierFlags: .alternate, action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        return (super.keyCommands ?? []) + commands
    }

    /// カーソルが 1 行目（最初の改行より前）にあるか。
    private var onFirstLine: Bool {
        let text = (self.text ?? "") as NSString
        let newline = text.range(of: "\n")
        return newline.location == NSNotFound || selectedRange.location <= newline.location
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(recallOlder) || action == #selector(recallNewer) { return onRecall != nil && onFirstLine && markedTextRange == nil }
        return super.canPerformAction(action, withSender: sender)
    }

    @objc private func recallOlder() { onRecall?(true) }
    @objc private func recallNewer() { onRecall?(false) }
}

extension WorkingCopyViewController: UIGestureRecognizerDelegate {
    /// Mixed の行の左のチェックを押したときだけ（ほかは行を押したことにする）。
    func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
        guard gesture === checkTap, !isEditing else { return false }
        let point = gesture.location(in: tableView)
        guard let indexPath = tableView.indexPathForRow(at: point), sections[indexPath.section] == .mixed,
              let cell = tableView.cellForRow(at: indexPath) else { return false }
        let depth: Int
        switch row(at: indexPath) {
        case let .file(item, d): guard item.kind != .unmerged else { return false }; depth = d
        case let .folder(_, _, d): depth = d
        case .tree, nil: return false
        }
        // チェックの絵（行の左の余白 + 字下げ + 絵の幅）の辺り。
        let x = cell.convert(point, from: tableView).x
        return x < cell.directionalLayoutMargins.leading + CGFloat(depth) * 16 + 44
    }
}

extension WorkingCopyViewController {
    /// 吹き出しは iPhone でも吹き出しのまま（#123 の候補）。
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }
}
