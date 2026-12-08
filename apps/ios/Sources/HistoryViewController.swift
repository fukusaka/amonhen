import AmonhenKit
import CAmonhen
import QuartzCore
import UIKit

/// History の 1 画面。行は表示するときに 256 行ずつコアから受け取る（文字列はコアのメモリを指したまま）。
/// グラフは macOS と同じ `GraphRenderer`（Metal）で、表の左に重ねた層に描く。
final class HistoryViewController: UITableViewController {
    private let repository: Repository
    private let location: String
    private let connected: TimeInterval
    private var history: History?
    private let renderer = GraphRenderer()
    private let graphLayer = CAMetalLayer()
    private var graphWidth: CGFloat = 32
    private var animation: CADisplayLink?
    /// 行ごとのブランチ・タグの札（今のブランチ、ローカル、リモート、タグの順）。
    private var labels: [Int: [RefLabel]] = [:]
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
        if let renderer {
            renderer.metrics.rowHeight = 52
            graphLayer.device = renderer.device
            graphLayer.pixelFormat = .bgra8Unorm
            graphLayer.isOpaque = false
            graphLayer.contentsScale = traitCollection.displayScale
            graphLayer.zPosition = 1
            tableView.layer.addSublayer(graphLayer)
        }
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async { [repository] in
            let result = Result { (try repository.loadHistory(), try? repository.loadRefs()) }
            DispatchQueue.main.async { [self] in
                switch result {
                case let .success((history, refs)):
                    let loaded = Date().timeIntervalSince(started)
                    self.history = history
                    renderer?.head = refs?.head
                    if let refs { labels = Self.labels(refs: refs, history: history) }
                    print(String(format: "connected in %.2f s, history: %d commits in %.2f s", connected, history.rowCount, loaded))
                    navigationItem.prompt = String(format: "%d commits · connect %.2fs · history %.2fs", history.rowCount, connected, loaded)
                    tableView.reloadData()
                    redrawGraph()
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
        cell.leading.constant = graphWidth
        cell.show(labels: labels[row] ?? [])
        return cell
    }

    private static func labels(refs: Refs, history: History) -> [Int: [RefLabel]] {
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
    private func redrawGraph() {
        guard let renderer, let history else { return }
        let scrollY = tableView.contentOffset.y
        let height = tableView.bounds.height
        let width = CGFloat(renderer.prepareLanes(history: history, scrollY: Float(scrollY), height: Float(height)))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        graphLayer.frame = CGRect(x: 0, y: scrollY, width: max(width, 1), height: height)
        graphLayer.drawableSize = CGSize(width: max(width, 1) * graphLayer.contentsScale, height: height * graphLayer.contentsScale)
        CATransaction.commit()
        renderer.draw(history: history, layer: graphLayer, scrollY: Float(scrollY), onPresented: nil)
        if abs(width - graphWidth) >= 0.5 {
            graphWidth = width
            for case let cell as CommitCell in tableView.visibleCells { cell.leading.constant = width }
        }
        if renderer.isAnimating, animation == nil {
            let link = CADisplayLink(target: self, selector: #selector(animate))
            link.add(to: .main, forMode: .common)
            animation = link
        } else if !renderer.isAnimating {
            animation?.invalidate()
            animation = nil
        }
    }

    @objc private func animate() {
        redrawGraph()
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

struct RefLabel {
    let name: String
    let kind: RefKind
    /// 今のブランチ。
    let isHead: Bool

    /// 札の色（macOS と同じ。ローカルは青、リモートは紫、タグは橙、今のブランチは濃く）。
    var colors: (fill: UIColor, ink: UIColor) {
        let base: UIColor = switch kind {
        case .local: .systemBlue
        case .remote: .systemPurple
        default: .systemOrange
        }
        return isHead ? (base.withAlphaComponent(0.85), .white) : (base.withAlphaComponent(0.22), .label)
    }
}

final class CommitCell: UITableViewCell {
    let subject = UILabel()
    let detail = UILabel()
    /// グラフの列の右に文字を置く（列の幅は見えているレーンで変わる）。
    private(set) var leading: NSLayoutConstraint!
    private let line = UIStackView()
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
        let stack = UIStackView(arrangedSubviews: [line, detail])
        stack.axis = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(stack)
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

    func show(labels: [RefLabel]) {
        for view in line.arrangedSubviews where view !== subject { view.removeFromSuperview() }
        var chips = labels.prefix(Self.names).map { Self.chip($0.name, colors: $0.colors) }
        if labels.count > Self.names {
            chips.append(Self.chip("+\(labels.count - Self.names)", colors: (UIColor.systemGray.withAlphaComponent(0.25), .label)))
        }
        for (i, chip) in chips.enumerated() { line.insertArrangedSubview(chip, at: i) }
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
