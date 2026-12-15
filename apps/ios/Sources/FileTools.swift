import AmonhenKit
import UIKit

/// ファイルの道具（File History・Blame・別の版に戻す）を開く先。リポジトリの画面が渡す。
struct FileToolHost {
    /// History に切り替えてコミットを選ぶ。
    let showInHistory: (Data) -> Void
    /// コミットの詳細を開く。
    let openCommit: (Data) -> Void
    /// 作業ツリーのファイルを `rev` の版（`before` ならその前の版）に戻す。`paths` は実際に戻すパス。
    let restore: (_ path: String, _ paths: [String], _ rev: String, _ before: Bool) -> Void
    /// 道具のページを開く。
    let push: (UIViewController) -> Void

    func fileHistory(_ path: String, repository: Repository) {
        push(FileHistoryViewController(path: path, repository: repository, host: self))
    }

    func blame(_ path: String, rev: String?, repository: Repository) {
        push(BlameViewController(path: path, rev: rev, repository: repository, host: self))
    }
}

private let fileToolDate: DateFormatter = {
    let f = DateFormatter()
    f.dateStyle = .short
    f.timeStyle = .short
    return f
}()

extension RepositoryActions {
    /// 作業ツリーのファイルを別のコミットの版に戻す前に確かめる。index にも入れるかを選べる（既定は git restore と
    /// 同じく作業ツリーだけ）。
    func restore(_ path: String, paths: [String], rev: String, before: Bool) {
        let short = String(rev.prefix(8))
        let title = before ? L("Restore %@ as It Was Before %@?", "\(path)", "\(short)") : L("Restore %@ as It Is in %@?", "\(path)", "\(short)")
        let run = { [weak self] (staged: Bool) in
            self?.perform([["op": "restoreFiles", "rev": rev, "paths": paths, "staged": staged]], failure: "Couldn’t Restore")
        }
        ask(title, L("Replaces the file in the working tree with that version (git restore); a file that version doesn’t have is deleted. Undo brings back the file as it is now."),
            actions: [(L("Restore"), .default, { run(false) }), ("Restore and Stage", .default, { run(true) })])
    }
}

// MARK: - File History

/// ファイルを変えたコミットの一覧（新しい順）。名前を変えていれば、名前ごとに見出しを入れる。押すとそのコミットの
/// そのファイルの差分。
final class FileHistoryViewController: UITableViewController {
    private enum Row {
        case path(String)
        case entry(Int)
        case loading
    }

    private static let firstPage = 200
    private static let mergesKey = "fileHistoryMerges"
    private let path: String
    private let repository: Repository
    private let host: FileToolHost
    private var entries: [FileHistory.Entry] = []
    private var rows: [Row] = [.loading]
    private var complete = false
    private var failure: String?
    private var generation = 0
    private var merges = UserDefaults.standard.bool(forKey: FileHistoryViewController.mergesKey)

    init(path: String, repository: Repository, host: FileToolHost) {
        self.path = path
        self.repository = repository
        self.host = host
        super.init(style: .plain)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        navigationItem.prompt = path
        updateMenu()
        updateTitle()
        load()
    }

    private func updateMenu() {
        let toggle = UIAction(title: L("Show Merge Commits"), state: merges ? .on : .off) { [weak self] _ in
            guard let self else { return }
            merges.toggle()
            UserDefaults.standard.set(merges, forKey: Self.mergesKey)
            updateMenu()
            load()
        }
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: [toggle]))
    }

    private func updateTitle() {
        title = complete ? L("File History (%ld)", entries.count) : entries.isEmpty ? "File History" : L("File History (%ld+)", entries.count)
    }

    private func load() {
        generation += 1
        let generation = self.generation
        complete = false
        failure = nil
        let repository = self.repository
        let command: (Int?) -> [String: Any] = { [path, merges] limit in
            var command: [String: Any] = ["op": "fileHistory", "path": path, "merges": merges]
            if let limit { command["limit"] = limit }
            return command
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let first = try repository.info(command(Self.firstPage), as: FileHistory.self)
                let more = first.more ?? false
                DispatchQueue.main.async { if self?.generation == generation { self?.show(first.entries, complete: !more) } }
                guard more else { return }
                let all = try repository.info(command(nil), as: FileHistory.self)
                DispatchQueue.main.async { if self?.generation == generation { self?.show(all.entries, complete: true) } }
            } catch {
                DispatchQueue.main.async {
                    guard let self, self.generation == generation else { return }
                    self.failure = "\(error)"
                    self.show(self.entries, complete: true)
                }
            }
        }
    }

    private func show(_ entries: [FileHistory.Entry], complete: Bool) {
        self.entries = entries
        self.complete = complete
        var rows: [Row] = []
        let renamed = Set(entries.map(\.path)).count > 1
        for (i, entry) in entries.enumerated() {
            if renamed, i == 0 || entries[i - 1].path != entry.path { rows.append(.path(entry.path)) }
            rows.append(.entry(i))
        }
        if !complete { rows.append(.loading) }
        self.rows = rows
        updateTitle()
        tableView.reloadData()
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows.isEmpty ? 1 : rows.count
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.selectionStyle = .none
        cell.accessoryType = .none
        var content = UIListContentConfiguration.subtitleCell()
        guard rows.indices.contains(indexPath.row) else {
            content = .cell()
            content.text = failure ?? L("No commits changed this file.")
            content.textProperties.color = .secondaryLabel
            cell.contentConfiguration = content
            return cell
        }
        switch rows[indexPath.row] {
        case let .path(path):
            content = .groupedHeader()
            content.text = path
            content.textProperties.lineBreakMode = .byTruncatingHead
        case let .entry(i):
            let entry = entries[i]
            content.text = entry.subject
            let date = fileToolDate.string(from: Date(timeIntervalSince1970: TimeInterval(entry.time)))
            content.secondaryText = "\(entry.author) · \(date) · \(entry.oid.prefix(8))"
            content.secondaryTextProperties.color = .secondaryLabel
            cell.selectionStyle = .default
            cell.accessoryType = .disclosureIndicator
        case .loading:
            content = .cell()
            content.text = L("Loading…")
            content.textProperties.color = .secondaryLabel
            content.textProperties.alignment = .center
        }
        cell.contentConfiguration = content
        return cell
    }

    private func entry(at indexPath: IndexPath) -> FileHistory.Entry? {
        guard rows.indices.contains(indexPath.row), case let .entry(i) = rows[indexPath.row] else { return nil }
        return entries[i]
    }

    /// 選んだコミットの変更から、そのときのパスのファイルを探して差分を出す。
    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let entry = entry(at: indexPath), let id = Data(hex: entry.oid) else { return }
        let repository = self.repository
        let path = entry.path
        let page = DiffViewController(path: path, label: "\(entry.oid.prefix(8)) — \(entry.subject)") {
            let changes = try repository.changes(of: id)
            guard let index = changes.items.firstIndex(where: { $0.path == path }) else {
                throw NSError(domain: "amonhen", code: 0, userInfo: [NSLocalizedDescriptionKey: L("Can’t read the diff")])
            }
            return try changes.diff(at: index)
        }
        navigationController?.pushViewController(page, animated: true)
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
        -> UIContextMenuConfiguration? {
        guard let entry = entry(at: indexPath), let id = Data(hex: entry.oid) else { return nil }
        let short = String(entry.oid.prefix(8))
        let current = path
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            guard let self else { return nil }
            var first: [UIMenuElement] = [
                UIAction(title: L("Show in History"), image: UIImage(systemName: "clock")) { [host] _ in host.showInHistory(id) },
                UIAction(title: L("Blame at %@", "\(short)"), image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")) {
                    [host, repository] _ in host.blame(entry.path, rev: entry.oid, repository: repository)
                },
            ]
            // 作業ツリーのファイルと同じ名前の版だけ（名前を変える前の版を戻すと、元の名前のファイルができてしまう）。
            if entry.path == current {
                first.append(UIAction(title: L("Restore This Version…"), image: UIImage(systemName: "arrow.uturn.backward")) {
                    [host] _ in host.restore(current, [current], entry.oid, false)
                })
            }
            return UIMenu(children: [
                UIMenu(options: .displayInline, children: first),
                UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Copy Commit ID"), image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = entry.oid },
                    UIAction(title: L("Copy Short ID")) { _ in UIPasteboard.general.string = short },
                    UIAction(title: L("Copy Path")) { _ in UIPasteboard.general.string = entry.path },
                ]),
            ])
        })
    }
}

// MARK: - Blame

/// 行ごとに、最後に変えたコミット。続く同じコミットの行はまとめ、まとまりの先頭に ID・作者を出して、
/// まとまりごとに地の色を交互に変える。行を押すとそのコミットの詳細。
final class BlameViewController: UITableViewController {
    private let path: String
    private let rev: String?
    private let repository: Repository
    private let host: FileToolHost
    private var blame: Blame?
    /// 行ごとの、まとまりの番号と、まとまりの先頭か。
    private var blocks: [(index: Int, first: Bool)] = []
    private var failure: String?
    /// 行ごとの構文の色（行の頭からの UTF-16 の位置。差分と同じ色）。
    private var syntax: [Int: [(range: Range<Int>, kind: UInt8)]] = [:]
    private static let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    init(path: String, rev: String?, repository: Repository, host: FileToolHost) {
        self.path = path
        self.rev = rev
        self.repository = repository
        self.host = host
        super.init(style: .plain)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("Blame") + (rev.map { " @ \($0.prefix(8))" } ?? "")
        navigationItem.prompt = path
        tableView.register(BlameCell.self, forCellReuseIdentifier: "line")
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.separatorStyle = .none
        tableView.estimatedRowHeight = 18
        tableView.rowHeight = UITableView.automaticDimension
        var command: [String: Any] = ["op": "blame", "path": path]
        if let rev { command["rev"] = rev }
        let repository = self.repository
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = Result { try repository.info(command, as: Blame.self) }
            DispatchQueue.main.async {
                guard let self else { return }
                switch result {
                case let .success(blame): self.show(blame)
                case let .failure(error): self.failure = "\(error)"; self.tableView.reloadData()
                }
            }
        }
    }

    private func show(_ blame: Blame) {
        var index = -1, previous = -1
        blocks = blame.lines.map { line in
            defer { previous = line.c }
            if line.c != previous { index += 1; return (index, true) }
            return (index, false)
        }
        self.blame = blame
        tableView.reloadData()
        colorSyntax(blame)
    }

    /// 行をつないだ文章を裏で解析し、行ごとに分けた色を付ける（macOS の Blame と同じ）。
    private func colorSyntax(_ blame: Blame) {
        let path = path
        DispatchQueue.global(qos: .utility).async { [weak self] in
            var starts: [Int] = []
            var position = 0
            for line in blame.lines {
                starts.append(position)
                position += (line.t as NSString).length + 1
            }
            let text = blame.lines.map(\.t).joined(separator: "\n")
            let spans = SyntaxSpans.highlight(path: path, text: text)?.withSpans { Array($0) } ?? []
            guard !spans.isEmpty else { return }
            var byRow: [Int: [(range: Range<Int>, kind: UInt8)]] = [:]
            var row = 0
            for span in spans {
                var start = Int(span.start)
                let end = Int(span.end)
                // 行をまたぐ範囲（複数行のコメントなど）は、行ごとに分ける。
                while start < end {
                    while row + 1 < starts.count, starts[row + 1] <= start { row += 1 }
                    let lineEnd = row + 1 < starts.count ? starts[row + 1] - 1 : position
                    let stop = min(end, lineEnd)
                    if stop > start { byRow[row, default: []].append((start - starts[row]..<stop - starts[row], span.kind)) }
                    start = max(stop, lineEnd + 1)
                }
            }
            DispatchQueue.main.async {
                guard let self, self.blame != nil else { return }
                self.syntax = byRow
                if let visible = self.tableView.indexPathsForVisibleRows { self.tableView.reloadRows(at: visible, with: .none) }
            }
        }
    }

    /// 構文の色を付けた行（タブは空白 4 つに）。
    private func colored(_ text: String, row: Int) -> NSAttributedString {
        // 空の行も 1 行の高さを取る（空のラベルは高さが 0 になり、番号が次の行と重なる）。
        let text = text.isEmpty ? " " : text
        let result = NSMutableAttributedString(string: text, attributes: [.font: Self.font, .foregroundColor: UIColor.label])
        let length = result.length
        for span in syntax[row] ?? [] where span.range.upperBound <= length {
            result.addAttribute(.foregroundColor, value: SyntaxPalette.color(span.kind),
                                range: NSRange(location: span.range.lowerBound, length: span.range.count))
        }
        result.mutableString.replaceOccurrences(of: "\t", with: "    ", options: [], range: NSRange(location: 0, length: length))
        return result
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        blame?.lines.count ?? 1
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let blame else {
            let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
            var content = UIListContentConfiguration.cell()
            content.text = failure ?? L("Loading…")
            content.textProperties.color = .secondaryLabel
            cell.contentConfiguration = content
            cell.selectionStyle = .none
            return cell
        }
        let cell = tableView.dequeueReusableCell(withIdentifier: "line", for: indexPath) as! BlameCell
        let line = blame.lines[indexPath.row]
        let commit = blame.commits[line.c]
        let block = blocks[indexPath.row]
        if block.first {
            cell.commit.text = commit.isCommitted ? "\(commit.oid.prefix(7)) \(commit.author)" : "Not Committed Yet"
        } else {
            cell.commit.text = nil
        }
        cell.number.text = "\(indexPath.row + 1)"
        cell.code.attributedText = colored(line.t, row: indexPath.row)
        cell.backgroundColor = block.index % 2 == 0 ? .systemBackground : .secondarySystemBackground
        cell.selectionStyle = commit.isCommitted ? .default : .none
        return cell
    }

    private func commit(at indexPath: IndexPath) -> Blame.Commit? {
        guard let blame, blame.lines.indices.contains(indexPath.row) else { return nil }
        let commit = blame.commits[blame.lines[indexPath.row].c]
        return commit.isCommitted ? commit : nil
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let commit = commit(at: indexPath), let id = Data(hex: commit.oid) else { return }
        host.openCommit(id)
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
        -> UIContextMenuConfiguration? {
        guard let commit = commit(at: indexPath), let id = Data(hex: commit.oid) else { return nil }
        let short = String(commit.oid.prefix(8))
        return UIContextMenuConfiguration(actionProvider: { [host] _ in
            UIMenu(title: commit.summary, children: [
                UIAction(title: L("Show in History"), image: UIImage(systemName: "clock")) { _ in host.showInHistory(id) },
                UIAction(title: "Show Commit", image: UIImage(systemName: "doc.text")) { _ in host.openCommit(id) },
                UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Copy Commit ID"), image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = commit.oid },
                    UIAction(title: L("Copy Short ID")) { _ in UIPasteboard.general.string = short },
                ]),
            ])
        })
    }
}

/// Blame の 1 行（コミット・行の番号・コード）。コミットはまとまりの先頭だけ。
private final class BlameCell: UITableViewCell {
    let commit = UILabel()
    let number = UILabel()
    let code = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        commit.font = .preferredFont(forTextStyle: .caption2)
        commit.textColor = .secondaryLabel
        commit.lineBreakMode = .byTruncatingTail
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        number.textColor = .tertiaryLabel
        number.textAlignment = .right
        code.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        code.numberOfLines = 0
        code.lineBreakMode = .byCharWrapping
        for view in [commit, number, code] {
            view.translatesAutoresizingMaskIntoConstraints = false
            contentView.addSubview(view)
        }
        let margin = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            commit.leadingAnchor.constraint(equalTo: margin.leadingAnchor),
            commit.widthAnchor.constraint(equalToConstant: 120),
            commit.firstBaselineAnchor.constraint(equalTo: code.firstBaselineAnchor),
            number.leadingAnchor.constraint(equalTo: commit.trailingAnchor, constant: 4),
            number.widthAnchor.constraint(equalToConstant: 32),
            number.firstBaselineAnchor.constraint(equalTo: code.firstBaselineAnchor),
            code.leadingAnchor.constraint(equalTo: number.trailingAnchor, constant: 8),
            code.trailingAnchor.constraint(equalTo: margin.trailingAnchor),
            code.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
            code.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -1),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
