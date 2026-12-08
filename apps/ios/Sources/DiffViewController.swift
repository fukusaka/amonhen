import AmonhenKit
import CAmonhen
import UIKit

/// 1 つのファイルの差分。行の番号（前・後）、追加・削除・hunk の見出しの地の色、変わった単語の強調、構文の色を
/// macOS と同じ色で付ける。差分は SSH 先から受け取るので裏で読み、構文の色は後から付ける。
final class DiffViewController: UITableViewController {
    private let path: String
    private let label: String
    private let load: () throws -> FileDiff
    private var diff: FileDiff?
    private var highlights: [Int: [Range<Int>]] = [:]
    private var syntax: [Int: [(range: Range<Int>, kind: UInt8)]] = [:]
    private var message: String?
    /// 行の番号の欄の幅（いちばん大きな番号の桁で決める）。
    private var gutterDigits = 1
    private static let font = UIFont.monospacedSystemFont(ofSize: 12, weight: .regular)

    /// `load` は裏のスレッドで呼ぶ（SSH 先から差分を受け取る）。
    init(path: String, label: String, load: @escaping () throws -> FileDiff) {
        self.path = path
        self.label = label
        self.load = load
        super.init(style: .plain)
    }

    /// コミットの `index` 番目のファイル。
    convenience init(changes: CommitChanges, index: Int) {
        let item = changes.items[index]
        self.init(path: item.path, label: item.label) { try changes.diff(at: index) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = (path as NSString).lastPathComponent
        navigationItem.prompt = label
        tableView.register(DiffCell.self, forCellReuseIdentifier: "row")
        tableView.separatorStyle = .none
        tableView.allowsSelection = false
        tableView.estimatedRowHeight = 18
        tableView.rowHeight = UITableView.automaticDimension
        let started = CACurrentMediaTime()
        DispatchQueue.global(qos: .userInitiated).async { [load] in
            let result = Result { try load() }
            DispatchQueue.main.async { [self] in
                switch result {
                case let .success(diff):
                    if ProcessInfo.processInfo.environment["AMONHEN_MEASURE_SCROLL"] == "1" {
                        print(String(format: "diff: %d rows in %.1f ms", diff.rowCount, (CACurrentMediaTime() - started) * 1000))
                    }
                    show(diff)
                case let .failure(error):
                    message = (error as? AmonhenError)?.description ?? "\(error)"
                    tableView.reloadData()
                }
            }
        }
    }

    private func show(_ diff: FileDiff) {
        self.diff = diff
        if diff.isBinary { message = "Binary file" }
        var byRow: [Int: [Range<Int>]] = [:]
        diff.withHighlights { all in
            for h in all where h.start < h.end { byRow[Int(h.row), default: []].append(Int(h.start)..<Int(h.end)) }
        }
        highlights = byRow
        let largest = diff.withRows { rows in rows.reduce(0) { max($0, Int($1.old_no), Int($1.new_no)) } }
        gutterDigits = max(1, String(largest).count)
        navigationItem.prompt = "\(label)  +\(diff.added) −\(diff.removed)"
        tableView.reloadData()
        // ファイル全体の解析は時間がかかることがあるので、色なしで出した後に裏で求めて描き直す（macOS と同じ）。
        DispatchQueue.global(qos: .utility).async {
            let spans = diff.syntax()
            var byRow: [Int: [(range: Range<Int>, kind: UInt8)]] = [:]
            spans?.withSpans { all in
                for s in all where s.start < s.end {
                    byRow[Int(s.row), default: []].append((Int(s.start)..<Int(s.end), s.kind))
                }
            }
            DispatchQueue.main.async { [self] in
                guard self.diff === diff, !byRow.isEmpty else { return }
                syntax = byRow
                for path in tableView.indexPathsForVisibleRows ?? [] {
                    (tableView.cellForRow(at: path) as? DiffCell).map { configure($0, row: path.row) }
                }
            }
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if message != nil { return 1 }
        return diff?.rowCount ?? 0
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "row", for: indexPath) as! DiffCell
        if let message {
            cell.gutter.text = nil
            cell.line.attributedText = NSAttributedString(
                string: message, attributes: [.font: UIFont.preferredFont(forTextStyle: .body), .foregroundColor: UIColor.secondaryLabel])
            cell.backgroundColor = .clear
            return cell
        }
        configure(cell, row: indexPath.row)
        return cell
    }

    private func configure(_ cell: DiffCell, row: Int) {
        guard let diff else { return }
        let (kind, oldNo, newNo) = diff.withRows { ($0[row].kind, $0[row].old_no, $0[row].new_no) }
        let text = diff.text(row: row)
        let number = { (n: UInt32) in n == 0 ? String(repeating: " ", count: self.gutterDigits)
            : String(repeating: " ", count: self.gutterDigits - String(n).count) + String(n) }
        let isHunk = kind == UInt8(AmonhenDiffRow_HUNK)
        cell.gutter.text = isHunk ? nil : "\(number(oldNo)) \(number(newNo))"
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: Self.font, .foregroundColor: isHunk ? UIColor.secondaryLabel : UIColor.label,
        ])
        let length = (text as NSString).length
        for span in syntax[row] ?? [] where span.range.upperBound <= length {
            attributed.addAttribute(.foregroundColor, value: SyntaxPalette.color(span.kind),
                                    range: NSRange(location: span.range.lowerBound, length: span.range.count))
        }
        let word: UIColor? = switch kind {
        case UInt8(AmonhenDiffRow_ADDED): DiffPalette.addedWord
        case UInt8(AmonhenDiffRow_REMOVED): DiffPalette.removedWord
        default: nil
        }
        if let word {
            for range in highlights[row] ?? [] where range.upperBound <= length {
                attributed.addAttribute(.backgroundColor, value: word, range: NSRange(location: range.lowerBound, length: range.count))
            }
        }
        cell.line.attributedText = attributed
        cell.backgroundColor = switch kind {
        case UInt8(AmonhenDiffRow_ADDED): DiffPalette.added
        case UInt8(AmonhenDiffRow_REMOVED): DiffPalette.removed
        case UInt8(AmonhenDiffRow_HUNK): DiffPalette.hunk
        default: .clear
        }
    }
}

/// 差分の地の色（macOS の標準の色と同じ）。
enum DiffPalette {
    static let added = UIColor.systemGreen.withAlphaComponent(0.16)
    static let removed = UIColor.systemRed.withAlphaComponent(0.16)
    static let addedWord = UIColor.systemGreen.withAlphaComponent(0.38)
    static let removedWord = UIColor.systemRed.withAlphaComponent(0.38)
    static let hunk = UIColor.systemBlue.withAlphaComponent(0.10)
}

/// 構文の種類ごとの色（macOS の System のテーマと同じ）。
enum SyntaxPalette {
    private static let colors: [Int32: UIColor] = [
        AmonhenSyntaxSpan_KEYWORD: .systemPink, AmonhenSyntaxSpan_STRING: .systemRed, AmonhenSyntaxSpan_COMMENT: .systemGray,
        AmonhenSyntaxSpan_NUMBER: .systemPurple, AmonhenSyntaxSpan_FUNCTION: .systemBlue, AmonhenSyntaxSpan_TYPE: .systemTeal,
        AmonhenSyntaxSpan_CONSTANT: .systemPurple, AmonhenSyntaxSpan_PROPERTY: .systemCyan,
        AmonhenSyntaxSpan_ATTRIBUTE: .systemOrange, AmonhenSyntaxSpan_TAG: .systemPink, AmonhenSyntaxSpan_OPERATOR: .label,
        AmonhenSyntaxSpan_VARIABLE: .systemPink, AmonhenSyntaxSpan_ESCAPE: .systemOrange, AmonhenSyntaxSpan_MODULE: .systemBrown,
    ]

    static func color(_ kind: UInt8) -> UIColor { colors[Int32(kind)] ?? .label }
}

/// 差分の 1 行。左に前・後の行の番号、右に折り返した行の中身。
final class DiffCell: UITableViewCell {
    let gutter = UILabel()
    let line = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        gutter.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        gutter.textColor = .tertiaryLabel
        gutter.setContentHuggingPriority(.required, for: .horizontal)
        gutter.setContentCompressionResistancePriority(.required, for: .horizontal)
        line.numberOfLines = 0
        line.lineBreakMode = .byCharWrapping
        let stack = UIStackView(arrangedSubviews: [gutter, line])
        stack.spacing = 8
        stack.alignment = .firstBaseline
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            stack.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 1),
            stack.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -1),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
