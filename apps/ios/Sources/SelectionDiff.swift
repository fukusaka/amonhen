import AmonhenKit
import CAmonhen
import UIKit

/// History で複数のコミットを選んだときの差分（macOS と同じく、コアの `History.selectionDiff` が選び方で取り方を決める:
/// 続いていれば一番古いものの親から一番新しいものまで、つながらない 2 つなら古いほうから新しいほうまで（向きの入れ替え・
/// 共通の祖先からも選べる）、とびとびの 3 つ以上ならコミットごとの差分をファイルごとに）。
/// 上に選んだコミットと取り方、下に変わったファイル。ファイルを押すとその差分のページへ。
final class SelectionDiffViewController: UITableViewController {
    struct Commit {
        let row: Int
        let id: Data
        let subject: String
    }

    private enum Section: Int, CaseIterable { case commits, files }

    private let history: History
    private let repository: Repository
    /// 新しい順（History の上の行から）。
    private let commits: [Commit]
    private var pair: PairMode = .forward
    private var kind: SelectionKind?
    private var stacked: StackedDiff?
    /// 各ファイルの見出しと追加・削除の行数。
    private var files: [(name: String, added: Int, removed: Int, binary: Bool)] = []
    private var failure: String?
    private var request = 0
    /// コミットの行を押したとき（そのコミットだけを見せる）。
    var onSelectCommit: ((Data) -> Void)?

    init(history: History, repository: Repository, commits: [Commit]) {
        self.history = history
        self.repository = repository
        self.commits = commits
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("%@ Commits", "\(commits.count)")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        load()
    }

    private func load() {
        request += 1
        let request = request, rows = commits.map(\.row), pair = pair, history = history
        kind = nil
        stacked = nil
        files = []
        failure = nil
        updatePairButton()
        tableView.reloadData()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try history.selectionDiff(rows: rows, pair: pair) }
            // 見出しの行（すべて畳んだ表示）から、ファイルごとの行数を読む。
            let summary = (try? result.get()).map { _, stacked in
                let headers = stacked.view(collapsed: [Bool](repeating: true, count: stacked.count))
                return headers.withRows { rows in
                    rows.indices.filter { rows[$0].kind == UInt8(AmonhenDiffRow_FILE) }.map { i in
                        (name: headers.text(row: i), added: Int(rows[i].new_no), removed: Int(rows[i].old_no),
                         binary: rows[i].flags & UInt8(AmonhenDiffRow_BINARY) != 0)
                    }
                }
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, request == self.request else { return }
                switch result {
                case let .success((kind, stacked)):
                    self.kind = kind
                    self.stacked = stacked
                    files = summary ?? []
                case let .failure(error):
                    failure = "\(error)"
                }
                updatePairButton()
                tableView.reloadData()
            }
        }
    }

    /// つながらない 2 つのときだけ、取り方を選ぶボタン（macOS の A..B・Reverse・From the merge-base）。
    private func updatePairButton() {
        // 選んだコミットをまとめて AI で解説する（macOS の複数選択の AI: Explain This Commit）。
        var items: [UIBarButtonItem] = []
        if let stacked, AssistSettings.assistant != .none {
            let explain = UIBarButtonItem(image: UIImage(systemName: "sparkles"), primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                AssistantViewController.explainSelection(
                    subjects: commits.map { "\($0.id.prefix(4).map { String(format: "%02x", $0) }.joined()) \($0.subject)" },
                    files: files.map(\.name), diff: { DiffText.make(stacked.view(collapsed: [])) }, in: repository, from: self)
            })
            explain.accessibilityLabel = L("AI: Explain This Commit")
            items.append(explain)
        }
        guard kind == .pair else {
            navigationItem.rightBarButtonItems = items
            return
        }
        let options: [(PairMode, String)] = [(.forward, "A..B"), (.reverse, L("Reverse")), (.mergeBase, L("From the merge-base (A...B)"))]
        let menu = UIMenu(title: "Diff of the Two", children: options.map { mode, title in
            UIAction(title: title, state: mode == pair ? .on : .off) { [weak self] _ in
                guard let self, pair != mode else { return }
                pair = mode
                load()
            }
        })
        navigationItem.rightBarButtonItems = items + [UIBarButtonItem(title: L("Diff"), image: UIImage(systemName: "arrow.left.arrow.right"), menu: menu)]
    }

    private var explanation: String {
        if let failure { return L("Couldn’t load the diff: %@", "\(failure)") }
        switch kind {
        case .range?: return L("They are consecutive, so this is the diff from the parent of the oldest to the newest (the same as squashing them into one).")
        case .pair?:
            switch pair {
            case .forward: return L("Two non-consecutive commits, so this is the diff from the older to the newer (A..B).")
            case .reverse: return L("The diff of the two non-consecutive commits from the newer to the older (reversed).")
            case .mergeBase: return L("The diff of the two non-consecutive commits from their common ancestor to the newer (A...B: only the changes on the newer side).")
            }
        case .each?: return L("They are not contiguous, so each commit’s diff is listed file by file (headed by the path and short ID).")
        case nil: return L("Loading the diff…")
        }
    }

    // MARK: - 表

    override func numberOfSections(in tableView: UITableView) -> Int { Section.allCases.count }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch Section(rawValue: section)! {
        case .commits: commits.count
        case .files: files.count
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        switch Section(rawValue: section)! {
        case .commits: return L("%ld commits selected", Int(commits.count))
        case .files:
            guard stacked != nil else { return nil }
            let added = files.reduce(0) { $0 + $1.added }, removed = files.reduce(0) { $0 + $1.removed }
            return files.isEmpty ? L("No changes") : L("%ld Changed Files", files.count) + "  +\(added) −\(removed)"
        }
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        Section(rawValue: section) == .commits ? explanation : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        var content = UIListContentConfiguration.subtitleCell()
        switch Section(rawValue: indexPath.section)! {
        case .commits:
            let commit = commits[indexPath.row]
            content.text = commit.subject
            content.secondaryText = String(commit.id.map { String(format: "%02x", $0) }.joined().prefix(10))
            content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            content.secondaryTextProperties.color = .secondaryLabel
        case .files:
            let file = files[indexPath.row]
            content = UIListContentConfiguration.valueCell()
            content.text = file.name
            content.textProperties.lineBreakMode = .byTruncatingHead
            content.secondaryText = file.binary ? "binary" : "+\(file.added) −\(file.removed)"
            content.secondaryTextProperties.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        }
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    /// 見出しのファイルのパス（つながらない選択の「パス — 短い ID」、名前を変えた「前 → 後」から）。
    static func path(of name: String) -> String {
        var path = name
        if let dash = path.range(of: " — ", options: .backwards) { path = String(path[..<dash.lowerBound]) }
        if let arrow = path.range(of: " → ") { path = String(path[arrow.upperBound...]) }
        return path
    }

    /// 差分の前と後のコミット（プレビューの画像と VectorDrawable の色を読む版）。コミットごとに並べたときは
    /// 決まらないので nil。共通の祖先からのときは後だけが決まる。
    private func revisions() -> (base: Data?, tip: Data)? {
        guard let newest = commits.first?.id, let oldest = commits.last?.id else { return nil }
        let hex = { (id: Data) in id.map { String(format: "%02x", $0) }.joined() }
        switch kind {
        case .range?:
            return ((try? repository.resolveCommit(hex(oldest) + "^")).flatMap { Data(hex: $0) }, newest)
        case .pair?:
            switch pair {
            case .forward: return (oldest, newest)
            case .reverse: return (newest, oldest)
            case .mergeBase: return (nil, newest)
            }
        default: return nil
        }
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch Section(rawValue: indexPath.section)! {
        case .commits:
            onSelectCommit?(commits[indexPath.row].id)
        case .files:
            guard let stacked else { return }
            // macOS と同じく全ファイルを縦に並べ、押したファイルの見出しから見せる。
            let index = indexPath.row, count = files.count, repository = repository
            // 画像・SVG・Markdown・VectorDrawable は 1 つのファイルの画面で前後を絵や整形で見せる（コミットと同じ。
            // macOS の差分のプレビュー）。差分はこのファイルだけを開き、ほかは見出しだけにする。
            let path = Self.path(of: files[index].name)
            if CommitTreeViewController.previewable(path) {
                let page = DiffViewController(path: path, label: files[index].name) {
                    try stacked.setContext(index, 3, in: repository)
                    return stacked.view(collapsed: (0..<count).map { $0 != index })
                }
                page.imageBlobs = {
                    try? stacked.setContext(index, 3, in: repository)
                    return (stacked.blob(index, after: false), stacked.blob(index, after: true))
                }
                if let (base, tip) = revisions() {
                    page.previewImage = CommitTreeViewController.fileReader(repository: repository, commit: tip)
                    if let base { page.drawableSource = CommitTreeViewController.drawableSource(repository: repository, commit: tip, base: base) }
                }
                return navigationController?.pushViewController(page, animated: true) ?? ()
            }
            let page = DiffViewController(path: L("%@ Commits", "\(commits.count)"), label: L("%ld Changed Files", Int(count))) {
                // まだ差分を取っていないファイル（ファイルの多い選択）なら、ここで取る。
                for file in 0..<count { try stacked.setContext(file, 3, in: repository) }
                return stacked.view(collapsed: [Bool](repeating: false, count: count))
            }
            page.scrollToRow = { diff in
                diff.withRows { rows in rows.indices.filter { rows[$0].kind == UInt8(AmonhenDiffRow_FILE) }.dropFirst(index).first }
            }
            navigationController?.pushViewController(page, animated: true)
        }
    }
}
