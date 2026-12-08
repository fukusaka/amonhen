import CAmonhen
import QuartzCore
import UIKit

/// History の 1 画面。行は表示するときに 256 行ずつコアから受け取る（文字列はコアのメモリを指したまま）。
/// 点はレーンの位置に描くだけで、線はまだ描かない。
final class HistoryViewController: UITableViewController {
    private let repository: Repository
    private let location: String
    private let connected: TimeInterval
    private var history: History?
    private var lanes: [UInt16] = []
    private var chunks: [Int: HistoryChunk] = [:]
    private static let chunkRows = 256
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
        tableView.rowHeight = 52
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async { [repository] in
            let result = Result { try repository.loadHistory() }
            DispatchQueue.main.async { [self] in
                switch result {
                case let .success(history):
                    let loaded = Date().timeIntervalSince(started)
                    self.history = history
                    lanes = history.withNodes { $0.map(\.lane) }
                    print(String(format: "connected in %.2f s, history: %d commits in %.2f s", connected, history.rowCount, loaded))
                    navigationItem.prompt = String(format: "%d commits · connect %.2fs · history %.2fs", history.rowCount, connected, loaded)
                    tableView.reloadData()
                    if ProcessInfo.processInfo.environment["AMONHEN_MEASURE_SCROLL"] == "1" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { ScrollMeasure(tableView: self.tableView).start() }
                    }
                case let .failure(error):
                    navigationItem.prompt = "\(error)"
                    print("history failed: \(error)")
                }
            }
        }
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        history?.rowCount ?? 0
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "commit", for: indexPath) as! CommitCell
        let row = indexPath.row
        guard let chunk = chunk(for: row) else { return cell }
        cell.subject.text = chunk.subject(row: row)
        cell.detail.text = "\(chunk.authorName(row: row)) · \(dates.string(from: chunk.authorTime(row: row)))"
        cell.lane = Int(lanes[row])
        return cell
    }

    private func chunk(for row: Int) -> HistoryChunk? {
        guard let history else { return nil }
        let start = row / Self.chunkRows * Self.chunkRows
        if let chunk = chunks[start] { return chunk }
        guard let chunk = try? history.chunk(rows: start..<min(start + Self.chunkRows, history.rowCount)) else { return nil }
        chunks[start] = chunk
        return chunk
    }
}

final class CommitCell: UITableViewCell {
    let subject = UILabel()
    let detail = UILabel()
    private let dot = CALayer()
    private static let laneWidth: CGFloat = 12
    private static let colors: [UIColor] = [.systemBlue, .systemOrange, .systemGreen, .systemPink, .systemPurple, .systemTeal]
    private var leading: NSLayoutConstraint!

    var lane = 0 {
        didSet {
            let x = 12 + CGFloat(min(lane, 8)) * Self.laneWidth
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            dot.frame = CGRect(x: x, y: 21, width: 10, height: 10)
            dot.backgroundColor = Self.colors[lane % Self.colors.count].cgColor
            CATransaction.commit()
            leading.constant = x + 20
        }
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        dot.cornerRadius = 5
        contentView.layer.addSublayer(dot)
        subject.font = .preferredFont(forTextStyle: .body)
        detail.font = .preferredFont(forTextStyle: .caption1)
        detail.textColor = .secondaryLabel
        let stack = UIStackView(arrangedSubviews: [subject, detail])
        stack.axis = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
        leading = stack.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 32)
        NSLayoutConstraint.activate([
            leading,
            stack.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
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
