import AmonhenKit
import UIKit

/// Range Diff（同じ一連のコミットの 2 つの版の比べ合わせ。macOS の RangeDiffViewController と同じ中身）。
/// 上に範囲・要約・数、下に組（= ! < >）。変わった組は差分の差分、ほかはそのコミットの詳細を開く。
final class RangeDiffViewController: UITableViewController {
    private let repository: Repository
    /// コミットの詳細を開く（同じ列に重ねる）。
    var openCommit: ((Data) -> Void)?
    /// 差分の差分を開く（右の列に出す。macOS と同じく Range Diff は真ん中の画面）。
    var openPage: ((UIViewController) -> Void)?
    /// 閉じる（サイドバーの Range Diff の行を消す。macOS の Close Range Diff）。
    var onClose: (() -> Void)?
    private var ranges: [String] = []
    private var summary = ""
    private var pairs: [RangePair] = []
    private var shown: [RangePair] = []
    private var changesOnly = false
    private var request = 0
    private let header = UILabel()

    init(repository: Repository) {
        self.repository = repository
        super.init(style: .insetGrouped)
        title = "Range Diff"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "pair")
        header.numberOfLines = 0
        header.font = .preferredFont(forTextStyle: .footnote)
        header.textColor = .secondaryLabel
        updateBar()
    }

    private func updateBar() {
        let filter = UIAction(title: L("Changes Only"), image: UIImage(systemName: "line.3.horizontal.decrease"),
                              state: changesOnly ? .on : .off) { [weak self] _ in
            guard let self else { return }
            changesOnly.toggle()
            filterPairs()
            updateBar()
        }
        let edit = UIAction(title: "Edit Ranges…", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.editRanges() }
        let close = UIAction(title: L("Close Range Diff"), image: UIImage(systemName: "xmark")) { [weak self] _ in self?.onClose?() }
        navigationItem.rightBarButtonItem = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"),
                                                            menu: UIMenu(children: [filter, edit, UIMenu(options: .displayInline, children: [close])]))
    }

    // MARK: - 比べる

    /// `branch`（nil なら今のブランチ）を、最後に書き換える前の版と比べる。
    func open(previousOf branch: String?) {
        request += 1
        let request = request, repository = repository
        show([], ranges: [], summary: L("Looking for the previous version…"))
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try repository.previousVersion(branch: branch) }
            DispatchQueue.main.async { [weak self] in
                guard let self, request == self.request else { return }
                switch result {
                case let .success(previous?):
                    let when = RelativeDateTimeFormatter().localizedString(
                        for: Date(timeIntervalSince1970: TimeInterval(previous.time)), relativeTo: Date())
                    open(ranges: previous.ranges, summary: "\(previous.selector) → \(previous.branch) · \(previous.message) · \(when)")
                case .success(nil):
                    show([], ranges: [], summary: "\(branch ?? "HEAD") hasn’t been rewritten (nothing in its reflog)")
                case let .failure(error):
                    show([], ranges: [], summary: "\(error)")
                }
            }
        }
    }

    /// `ranges`（git range-diff と同じ形）で比べる。
    func open(ranges: [String], summary text: String? = nil) {
        request += 1
        let request = request, repository = repository
        self.ranges = ranges
        summary = [text, L("Comparing…")].compactMap { $0 }.joined(separator: "\n")
        updateHeader(counts: nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try repository.rangeDiff(ranges) }
            DispatchQueue.main.async { [weak self] in
                guard let self, request == self.request else { return }
                switch result {
                case let .success(pairs): show(pairs, ranges: ranges, summary: text)
                case let .failure(error): show([], ranges: ranges, summary: "\(error)")
                }
            }
        }
    }

    /// 範囲を書き直して比べ直す（macOS の上の欄）。
    private func editRanges() {
        let alert = UIAlertController(title: "Ranges", message: "As for git range-diff: A...B, or two ranges (base..old base..new).",
                                      preferredStyle: .alert)
        alert.addTextField { [ranges] field in
            field.text = ranges.map(Self.short).joined(separator: " ")
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.font = .monospacedSystemFont(ofSize: UIFont.systemFontSize, weight: .regular)
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Compare"), style: .default) { [weak self, weak alert] _ in
            let ranges = (alert?.textFields?.first?.text ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
            if !ranges.isEmpty { self?.open(ranges: ranges) }
        })
        present(alert, animated: true)
    }

    /// 40 桁の ID は短くして見せる。
    private static func short(_ range: String) -> String {
        let regex = try! NSRegularExpression(pattern: "(?<![0-9a-f])([0-9a-f]{12})[0-9a-f]{28}(?![0-9a-f])")
        return regex.stringByReplacingMatches(in: range, range: NSRange(range.startIndex..., in: range), withTemplate: "$1")
    }

    private func show(_ next: [RangePair], ranges: [String], summary text: String?) {
        pairs = next
        self.ranges = ranges
        summary = text ?? ""
        var count: [RangePair.Status: Int] = [:]
        for p in next { count[p.status, default: 0] += 1 }
        let counts = next.isEmpty && !ranges.isEmpty
            ? L("No commits to compare")
            : [(RangePair.Status.same, L("same")), (.changed, L("changed")), (.removed, L("removed")), (.added, L("added"))]
                .compactMap { status, word in count[status].map { "\($0) \(word)" } }
                .joined(separator: " · ")
        updateHeader(counts: counts)
        filterPairs()
    }

    private func updateHeader(counts: String?) {
        header.text = [ranges.isEmpty ? nil : ranges.map(Self.short).joined(separator: " "), summary.isEmpty ? nil : summary, counts]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
        tableView.reloadData()
    }

    private func filterPairs() {
        shown = changesOnly ? pairs.filter { $0.status != .same } : pairs
        tableView.reloadData()
    }

    // MARK: - 表

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { shown.count }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        let view = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(header)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 8),
            header.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
        ])
        return view
    }

    /// 組の記号と色（macOS と同じ: = 同じ、! 変わった、< 古い版だけ、> 新しい版だけ）。
    static func mark(_ status: RangePair.Status) -> (String, UIColor, String) {
        switch status {
        case .same: ("=", .secondaryLabel, "Same")
        case .changed: ("!", .systemOrange, "Changed")
        case .removed: ("<", .systemRed, "Only in the old version")
        case .added: (">", .systemGreen, "Only in the new version")
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "pair", for: indexPath)
        let pair = shown[indexPath.row]
        let (symbol, color, word) = Self.mark(pair.status)
        var config = UIListContentConfiguration.subtitleCell()
        let title = NSMutableAttributedString(string: symbol + "  ", attributes: [
            .foregroundColor: color, .font: UIFont.monospacedSystemFont(ofSize: UIFont.labelFontSize, weight: .bold),
        ])
        title.append(NSAttributedString(string: pair.subject))
        config.attributedText = title
        config.textProperties.numberOfLines = 2
        let numbers = "\(pair.old.map { String($0.index) } ?? "–") → \(pair.new.map { String($0.index) } ?? "–")"
        let ids = "\(pair.old.map { String($0.oid.prefix(7)) } ?? "–") → \(pair.new.map { String($0.oid.prefix(7)) } ?? "–")"
        config.secondaryText = "\(numbers)  ·  \(ids)"
        config.secondaryTextProperties.font = .monospacedDigitSystemFont(ofSize: UIFont.smallSystemFontSize, weight: .regular)
        config.secondaryTextProperties.color = .secondaryLabel
        cell.contentConfiguration = config
        cell.accessoryType = .disclosureIndicator
        cell.accessibilityLabel = "\(word): \(pair.subject)"
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let pair = shown[indexPath.row]
        // 変わった組は差分の差分。ほかはコミットそのもの（消えたものは古い版、ほかは新しい版）。
        guard pair.status == .changed else {
            if let id = (pair.new ?? pair.old).flatMap({ Data(hex: $0.oid) }) { openCommit?(id) }
            return
        }
        let repository = repository
        let label = "\(pair.old?.oid.prefix(7) ?? "") → \(pair.new?.oid.prefix(7) ?? "") · the colored lines changed between the two versions"
        let diff = DiffViewController(path: pair.subject, label: label) {
            guard let view = repository.rangeDiffView(pair) else { throw RangeDiffError() }
            return view
        }
        if let openPage { openPage(diff) } else { navigationController?.pushViewController(diff, animated: true) }
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
        -> UIContextMenuConfiguration? {
        let pair = shown[indexPath.row]
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            var items: [UIMenuElement] = []
            for (title, side) in [("Open the Old Version", pair.old), ("Open the New Version", pair.new)] {
                guard let side, let id = Data(hex: side.oid) else { continue }
                items.append(UIAction(title: title, image: UIImage(systemName: "doc.text.magnifyingglass")) { _ in self?.openCommit?(id) })
            }
            for (title, side) in [(L("Copy Old Commit ID"), pair.old), (L("Copy New Commit ID"), pair.new)] {
                guard let oid = side?.oid else { continue }
                items.append(UIAction(title: title, image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = oid })
            }
            return UIMenu(children: items)
        })
    }
}

private struct RangeDiffError: Error, CustomStringConvertible {
    var description: String { "Couldn’t show the diff of the two versions." }
}
