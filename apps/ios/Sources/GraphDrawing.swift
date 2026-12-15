import UIKit

/// 前と後の絵の材料（エンジンの `movePreview`・`mergePreview`・`rewritePreview` の `drawing`）。macOS の
/// `MoveDrawing.swift`・`IntegrateDrawing.swift`・`RewriteSheet.swift` と同じ形。
nonisolated struct DrawingCommit: Decodable, Sendable {
    let oid: String
    let subject: String
    /// 分かれたところだけ: 作った日時（Unix 秒）。
    var time: Int64? = nil
    /// どこからも辿れない（Reflog にだけある）。
    var hidden: Bool? = nil
}

nonisolated struct DrawingLabel: Decodable, Sendable {
    let oid: String
    let name: String
    /// `local`・`remote`。
    let kind: String
}

/// ref を動かしたときの見込み（Push・fast-forward の Pull）。
nonisolated struct MovePreview: Decodable, Sendable {
    struct Drawing: Decodable, Sendable {
        let gained: [DrawingCommit]
        let gainedMore: Int
        let gainedMoreAt: Int?
        let lost: [DrawingCommit]
        let lostMore: Int
        let lostMoreAt: Int?
        let base: DrawingCommit?
        let labels: [DrawingLabel]
    }

    /// 行き先から今のところまでに変わったファイルの数。
    let files: Int?
    /// 動かすブランチの上流と、それが外れるコミットをいくつ持っているか。
    let upstream: String?
    let upstreamHas: Int?
    /// 同じところなら nil。
    let drawing: Drawing?
}

/// merge したときの見込み（Pull の Merge）。
nonisolated struct MergePreview: Decodable, Sendable {
    struct Drawing: Decodable, Sendable {
        let ours: [DrawingCommit]
        let oursMore: Int
        let oursMoreAt: Int?
        let theirs: [DrawingCommit]
        let theirsMore: Int
        let theirsMoreAt: Int?
        let base: DrawingCommit?
        let labels: [DrawingLabel]
        /// git が書く merge コミットの件名。
        let subject: String
    }

    let fastForward: Bool?
    let move: MovePreview?
    let drawing: Drawing?
}

/// rebase したときの見込み（Pull の Rebase）。
nonisolated struct RewritePreview: Decodable, Sendable {
    struct Branch: Decodable, Sendable {
        let name: String
        /// 上流が書き換えるコミットを持っている（`moving` だけ）。
        var pushed: Bool? = nil
        /// 残る理由（`staying` だけ。`setting`・`git`・`checkedOut`・`off`）。
        var reason: String? = nil
    }

    /// 積み重ねたブランチを動かす git の設定（`configured`）と、git がそれをできるか（`available`、2.38 から）。
    struct UpdateRefs: Decodable, Sendable {
        let configured: Bool
        let available: Bool
    }

    struct Drawing: Decodable, Sendable {
        /// 載せ直すコミット（古い順）。
        let picks: [DrawingCommit]
        let picksMore: Int?
        let picksMoreAt: Int?
        /// 載せ先で進んだコミット（新しい順）。
        let onto: [DrawingCommit]
        let ontoMore: Int
        let ontoMoreAt: Int?
        let base: DrawingCommit?
        let labels: [DrawingLabel]
    }

    /// History の編集の前と後（macOS の `RewritePreview.EditDrawing` と同じ形）。`before` は書き換わるコミット、
    /// `after` はできるコミット（どちらも新しい順、長ければ真ん中を省く）。
    struct EditDrawing: Decodable, Sendable {
        struct Step: Decodable, Sendable {
            let oid: String
            let subject: String
            /// git の命令（`pick`・`reword`・`squash`・`fixup`・`drop`・`edit`）。
            let action: String
            /// `after` だけ: まとめたコミットの数。
            var combined: Int? = nil
        }

        let before: [Step]
        let beforeMore: Int
        let beforeMoreAt: Int?
        let after: [Step]
        let afterMore: Int
        let afterMoreAt: Int?
        let base: DrawingCommit?
        let labels: [DrawingLabel]
    }

    let moving: [Branch]
    var staying: [Branch]? = nil
    let current: String?
    let drawing: Drawing?
    var updateRefs: UpdateRefs? = nil
    /// 今のブランチの上流が書き換えるコミットを持っている（後の push には Force Push が要る）。
    var currentPushed: Bool? = nil
    var editDrawing: EditDrawing? = nil
    /// コンフリクトしそうなコミットとファイル（History の編集のとき。空ならないと見込む、nil なら読めなかった）。
    var conflicts: [Conflict]? = nil

    struct Conflict: Decodable, Sendable {
        let oid: String
        let files: [String]
    }

    /// 積み重ねたブランチを動かすかを、この書き換えで選べる（動くもの・設定で残るものがあり、git ができる）。
    var offersStacked: Bool {
        updateRefs?.available == true
            && (!moving.isEmpty || (staying ?? []).contains { $0.reason == "setting" || $0.reason == "off" })
    }

    /// 確認に出す行（macOS の `RewritePreview.lines()`）: 動く・残るブランチ、push 済み、コンフリクト。
    func lines() -> [String] {
        let names = { (list: [Branch]) in list.map(\.name).joined(separator: ", ") }
        var out: [String] = []
        if !moving.isEmpty { out.append(L("Also moves %@.", "\(names(moving))")) }
        let stay = { (reason: String) in (staying ?? []).filter { $0.reason == reason } }
        if !stay("setting").isEmpty { out.append("\(names(stay("setting"))) stays where it is (rebase.updateRefs is off).") }
        if !stay("git").isEmpty { out.append("\(names(stay("git"))) stays where it is (moving it needs git 2.38).") }
        if !stay("checkedOut").isEmpty { out.append("\(names(stay("checkedOut"))) stays where it is (checked out in another worktree).") }
        if !stay("off").isEmpty { out.append("\(names(stay("off"))) stays where it is (not moved this time).") }
        let pushed = ((currentPushed == true ? [current ?? ""] : []) + moving.filter { $0.pushed == true }.map(\.name))
            .filter { !$0.isEmpty }
        if !pushed.isEmpty {
            out.append("\(pushed.joined(separator: ", ")) \(pushed.count == 1 ? "is" : "are") pushed, so pushing afterwards needs Force Push.")
        }
        if let conflicts {
            if let first = conflicts.first {
                let files = first.files.prefix(3).joined(separator: ", ") + (first.files.count > 3 ? ", …" : "")
                out.append(conflicts.count == 1 ? L("⚠︎ Conflicts expected at %@: %@", "\(first.oid.prefix(8))", "\(files)")
                    : L("⚠︎ Conflicts expected at %ld commits, first at %@: %@", Int(conflicts.count), "\(first.oid.prefix(8))", "\(files)"))
            } else {
                out.append(L("No conflicts expected."))
            }
        }
        return out
    }
}

/// 確認のシートに埋め込む、コミットグラフの前と後の絵（macOS の `GraphDrawingView` を UIKit に移したもの）。
/// History と同じく新しいものが上で、線・点・ブランチの札・件名で描く。幅があれば今と後を左右に、狭ければ
/// （iPhone）上下に並べる。
class GraphDrawingView: UIView {
    /// 描く 1 行。lane 0 は左の線、lane 1 は右の線。
    struct GraphRow {
        let commit: DrawingCommit
        let lane: Int
        let dim: Bool
        let y: CGFloat
        var hollow = false
        var note: String?
        var noteColor: UIColor?
        /// これから作るコミット（点線の丸）。
        var isNew = false
    }

    /// 省いたコミットの行（そこだけ線を点線にして「ほか n コミット」）。
    struct Gap {
        let lane: Int
        let y: CGFloat
        let count: Int
        /// 「ほか n コミット」の代わりに書く文（octopus の「ほか n 本」）。
        var text: String?
    }

    static let rowHeight: CGFloat = 24
    static let laneWidth: CGFloat = 14
    static let lineStep: CGFloat = 20
    static let subjectMinWidth: CGFloat = 110
    static let maxLabelLines = 3
    /// 列の見出しの下から 1 行目まで。
    static let top: CGFloat = 24
    /// 今と後を左右に並べる幅の下限（これより狭ければ上下に）。
    static let sideBySideWidth: CGFloat = 560
    private static let font = UIFont.systemFont(ofSize: 13)
    private static let boldFont = UIFont.boldSystemFont(ofSize: 13)

    /// 後の題（「After the push」）。
    let afterTitle: String
    /// 今だけを描く（取り込めない取り込み方）。
    var nowOnly = false

    init(afterTitle: String) {
        self.afterTitle = afterTitle
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: 描き分けるところ（下のクラスが書く）

    /// 1 列（`after` なら後）を、幅 `width` の中に原点から描き、下端を返す。`measure` なら描かずに測るだけ。
    func column(after: Bool, width: CGFloat, measure: Bool) -> CGFloat { 0 }

    // MARK: 並べ方

    private func sideBySide(_ width: CGFloat) -> Bool { width >= Self.sideBySideWidth && !nowOnly }
    private func columnWidth(_ width: CGFloat) -> CGFloat { sideBySide(width) ? (width - 24) / 2 : width }

    /// 幅 `width` で描いたときの高さ。
    func height(for width: CGFloat) -> CGFloat {
        let w = columnWidth(width)
        let now = column(after: false, width: w, measure: true)
        if nowOnly { return now + 4 }
        let after = column(after: true, width: w, measure: true)
        return sideBySide(width) ? max(now, after) + 4 : now + 14 + after + 4
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let width = bounds.width
        let w = columnWidth(width)
        heading(L("Now"), at: .zero)
        let now = column(after: false, width: w, measure: false)
        guard !nowOnly else { return }
        let origin = sideBySide(width) ? CGPoint(x: w + 24, y: 0) : CGPoint(x: 0, y: now + 14)
        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y)
        heading(afterTitle, at: .zero)
        _ = column(after: true, width: w, measure: false)
        context.restoreGState()
        // 今から後への矢印（左右なら真ん中に →、上下なら後の題の右に ↓）。
        let arrowAttributes: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 16), .foregroundColor: UIColor.tertiaryLabel]
        if sideBySide(width) {
            NSString(string: "→").draw(at: CGPoint(x: w + 5, y: Self.top), withAttributes: arrowAttributes)
        } else {
            NSString(string: "↓").draw(at: CGPoint(x: width - 18, y: origin.y - 2), withAttributes: arrowAttributes)
        }
    }

    private func heading(_ text: String, at point: CGPoint) {
        NSString(string: text).draw(at: CGPoint(x: point.x + 2, y: point.y + 2), withAttributes: [
            .font: UIFont.boldSystemFont(ofSize: 12), .foregroundColor: UIColor.secondaryLabel,
        ])
    }

    // MARK: 1 列

    /// 1 行の並べ方。札と件名を左から並べ、入らなければ次の段へ折り返す。
    struct RowLayout {
        struct Pill {
            let name: String
            let kind: String
            let current: Bool
            let x: CGFloat
            let line: Int
            let maxWidth: CGFloat
        }

        var pills: [Pill] = []
        var subjectX: CGFloat = 0
        var subjectLine = 0
        var lines: Int { (pills.map(\.line) + [subjectLine]).max()! + 1 }
    }

    func layoutRow(textX: CGFloat, right: CGFloat, labels: [(String, String, Bool)], subjectWidth: CGFloat) -> RowLayout {
        var layout = RowLayout()
        var x = textX
        var line = 0
        let room = right - textX
        for (name, kind, current) in labels {
            let width = min(labelWidth(name, current: current), room)
            if x > textX, x + width > right {
                line += 1
                x = textX
            }
            layout.pills.append(.init(name: name, kind: kind, current: current, x: x, line: line, maxWidth: room))
            x += width + 4
        }
        // 段の上限を超えた札は、最後の段の「+n」にまとめる。
        if line >= Self.maxLabelLines {
            let last = Self.maxLabelLines - 1
            var hidden = layout.pills.filter { $0.line > last }.count
            layout.pills.removeAll { $0.line > last }
            func end() -> CGFloat {
                layout.pills.last.map { $0.x + min(labelWidth($0.name, current: $0.current), room) + 4 } ?? textX
            }
            while let tail = layout.pills.last, tail.line == last, end() + labelWidth("+\(hidden + 1)", current: false) > right {
                hidden += 1
                layout.pills.removeLast()
            }
            let more = layout.pills.last?.line == last ? end() : textX
            layout.pills.append(.init(name: "+\(hidden)", kind: "more", current: false, x: more, line: last, maxWidth: room))
            line = last
            x = more + labelWidth("+\(hidden)", current: false) + 4
        }
        if x > textX, right - x < min(subjectWidth, Self.subjectMinWidth) {
            line += 1
            x = textX
        }
        layout.subjectX = x
        layout.subjectLine = line
        return layout
    }

    /// 1 列を描き、下端を返す。`rows` の lane 1 から先は右の線（いちばん下で lane 0 へ合流）。`highlightTop` は
    /// 強調する上からの行数。`lane1JoinsAt` は merge コミットの行で、そこから右の線の先頭へ下りる。札が折り返した
    /// 行は下へ伸び、その下のものは、その分だけ下がる。
    @discardableResult
    func drawColumn(
        width: CGFloat, measure: Bool, rows: [GraphRow], baseY: CGFloat, base: DrawingCommit?, gaps: [Gap] = [],
        highlightTop: Int = 0, baseNote: String? = nil, lane1JoinsAt: CGFloat? = nil,
        labels: (String) -> [(String, String, Bool)]
    ) -> CGFloat {
        let laneX = { (lane: Int) in 8 + CGFloat(lane) * Self.laneWidth }
        let lanes = max(1, rows.map(\.lane).max() ?? 1)
        let textX = laneX(lanes) + 14
        let right = width - 4
        func subjectWidth(_ subject: String, bold: Bool) -> CGFloat {
            NSString(string: subject).size(withAttributes: [.font: bold ? Self.boldFont : Self.font]).width
        }
        let layouts = rows.enumerated().map { i, row in
            layoutRow(textX: textX, right: right, labels: labels(row.commit.oid),
                      subjectWidth: subjectWidth(row.commit.subject, bold: i < highlightTop || row.isNew))
        }
        let baseLayout = base.map { layoutRow(textX: textX, right: right, labels: labels($0.oid), subjectWidth: subjectWidth($0.subject, bold: false)) }
        let grows = zip(rows, layouts).map { ($0.y, CGFloat($1.lines - 1) * Self.lineStep) }.filter { $0.1 > 0 }
        let shift = { (y: CGFloat) in y + grows.filter { $0.0 < y }.reduce(0) { $0 + $1.1 } }
        let baseGrows = CGFloat((baseLayout?.lines ?? 1) - 1) * Self.lineStep
        let bottom = shift(baseY) + (base == nil ? 0 : Self.rowHeight + baseGrows)
        if measure { return bottom }

        let rows = rows.map { row in
            var moved = GraphRow(commit: row.commit, lane: row.lane, dim: row.dim, y: shift(row.y))
            moved.hollow = row.hollow
            moved.note = row.note
            moved.noteColor = row.noteColor
            moved.isNew = row.isNew
            return moved
        }
        let gaps = gaps.map { Gap(lane: $0.lane, y: shift($0.y), count: $0.count, text: $0.text) }
        let baseY = shift(baseY)
        let lane1JoinsAt = lane1JoinsAt.map(shift)

        let center = { (y: CGFloat) in y + Self.rowHeight / 2 }
        let solid = UIBezierPath()
        solid.lineWidth = 2
        let dashed = UIBezierPath()
        dashed.lineWidth = 2
        dashed.setLineDash([3, 3], count: 2, phase: 0)
        // まっすぐな線を、省いたところだけ点線にして引く。
        func vertical(_ lane: Int, from top: CGFloat, to bottom: CGFloat) {
            var y = top
            for gap in gaps.filter({ $0.lane == lane }).sorted(by: { $0.y < $1.y }) {
                let (a, b) = (center(gap.y) - Self.rowHeight, center(gap.y) + Self.rowHeight)
                guard a >= top, b <= bottom else { continue }
                solid.move(to: CGPoint(x: laneX(lane), y: y))
                solid.addLine(to: CGPoint(x: laneX(lane), y: a))
                dashed.move(to: CGPoint(x: laneX(lane), y: a))
                dashed.addLine(to: CGPoint(x: laneX(lane), y: b))
                y = b
            }
            solid.move(to: CGPoint(x: laneX(lane), y: y))
            solid.addLine(to: CGPoint(x: laneX(lane), y: bottom))
        }
        for lane in 1...lanes {
            let own = rows.filter { $0.lane == lane }
            guard let first = own.first, let last = own.last else { continue }
            let lastY = max(last.y, gaps.filter { $0.lane == lane }.map(\.y).max() ?? last.y)
            vertical(lane, from: center(first.y), to: center(lastY))
            solid.move(to: CGPoint(x: laneX(lane), y: center(lastY)))
            solid.addCurve(to: CGPoint(x: laneX(0), y: center(baseY)), controlPoint1: CGPoint(x: laneX(lane), y: center(baseY) - 6),
                           controlPoint2: CGPoint(x: laneX(0), y: center(lastY) + 8))
            if let joinY = lane1JoinsAt {
                let corner = CGPoint(x: laneX(lane), y: center(joinY))
                solid.move(to: CGPoint(x: laneX(0), y: center(joinY)))
                solid.addCurve(to: CGPoint(x: laneX(lane), y: center(joinY) + Self.rowHeight * 0.8), controlPoint1: corner, controlPoint2: corner)
                solid.addLine(to: CGPoint(x: laneX(lane), y: center(first.y)))
            }
        }
        if let first = rows.first(where: { $0.lane == 0 }) {
            vertical(0, from: center(first.y), to: center(baseY))
        }
        UIColor.secondaryLabel.withAlphaComponent(0.5).setStroke()
        solid.stroke()
        dashed.stroke()
        for (i, row) in rows.enumerated() {
            drawRow(at: CGPoint(x: laneX(row.lane), y: row.y), layout: layouts[i], right: right, subject: row.commit.subject,
                    dim: row.dim, highlighted: i < highlightTop, hollow: row.hollow, note: row.note,
                    noteColor: row.noteColor, isNew: row.isNew)
        }
        for gap in gaps {
            NSString(string: gap.text ?? L("and %ld more", Int(gap.count))).draw(at: CGPoint(x: textX, y: gap.y + 4), withAttributes: [
                .font: Self.font, .foregroundColor: UIColor.tertiaryLabel,
            ])
        }
        if let base, let baseLayout {
            drawRow(at: CGPoint(x: laneX(0), y: baseY), layout: baseLayout, right: right, subject: base.subject,
                    dim: true, highlighted: false, note: baseNote)
        }
        return bottom
    }

    /// 分かれたところに添える文（「split off 3 mo. ago」）。日時がなければ nil。
    static func splitNote(_ base: DrawingCommit?) -> String? {
        guard let time = base?.time, time > 0 else { return nil }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return L("split off %@", "\(formatter.localizedString(for: Date(timeIntervalSince1970: TimeInterval(time)), relativeTo: Date()))")
    }

    private func drawRow(at dot: CGPoint, layout: RowLayout, right: CGFloat, subject: String, dim: Bool, highlighted: Bool,
                         hollow: Bool = false, note: String? = nil, noteColor: UIColor? = nil, isNew: Bool = false) {
        let r: CGFloat = highlighted || isNew ? 5 : 4
        let circle = UIBezierPath(ovalIn: CGRect(x: dot.x - r, y: dot.y + Self.rowHeight / 2 - r, width: r * 2, height: r * 2))
        let dotColor: UIColor = highlighted ? tintColor : dim ? .tertiaryLabel : .secondaryLabel
        if isNew {
            tintColor.setStroke()
            circle.lineWidth = 1.5
            circle.setLineDash([2, 2], count: 2, phase: 0)
            circle.stroke()
        } else if hollow {
            (noteColor ?? dotColor).setStroke()
            circle.lineWidth = 1.5
            circle.stroke()
        } else {
            dotColor.setFill()
            circle.fill()
        }
        for pill in layout.pills {
            drawLabel(pill.name, kind: pill.kind, current: pill.current,
                      at: CGPoint(x: pill.x, y: dot.y + 3 + CGFloat(pill.line) * Self.lineStep), maxWidth: pill.maxWidth)
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: highlighted || isNew ? Self.boldFont : Self.font,
            .foregroundColor: dim ? UIColor.tertiaryLabel : UIColor.label,
        ]
        let text = NSMutableAttributedString(string: subject, attributes: attributes)
        if let note {
            text.append(NSAttributedString(string: " — " + note, attributes: [
                .font: Self.font, .foregroundColor: noteColor ?? UIColor.tertiaryLabel,
            ]))
        }
        let y = dot.y + 4 + CGFloat(layout.subjectLine) * Self.lineStep
        text.draw(with: CGRect(x: layout.subjectX, y: y, width: right - layout.subjectX, height: Self.rowHeight),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
    }

    private static func labelFont(current: Bool) -> UIFont {
        current ? .boldSystemFont(ofSize: 11) : .systemFont(ofSize: 11)
    }

    private func labelWidth(_ name: String, current: Bool) -> CGFloat {
        NSString(string: name).size(withAttributes: [.font: Self.labelFont(current: current)]).width + 10
    }

    /// History と同じ色の札（ローカルは青、リモートは紫、一緒に動いたものは緑）。入らなければ真ん中を省く。
    private func drawLabel(_ name: String, kind: String, current: Bool, at point: CGPoint, maxWidth: CGFloat) {
        let color: UIColor = switch kind {
        case "remote": .systemPurple
        case "moved": .systemGreen
        case "more": .secondaryLabel
        default: .systemBlue
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let text = NSAttributedString(string: name, attributes: [
            .font: Self.labelFont(current: current), .foregroundColor: current ? UIColor.white : color, .paragraphStyle: style,
        ])
        let size = text.size()
        let textWidth = min(size.width, max(0, maxWidth - 10))
        let rect = CGRect(x: point.x, y: point.y, width: textWidth + 10, height: size.height + 3)
        (current ? color : color.withAlphaComponent(0.16)).setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: 4).fill()
        text.draw(with: CGRect(x: rect.minX + 5, y: rect.minY + 1.5, width: textWidth, height: size.height),
                  options: [.usesLineFragmentOrigin], context: nil)
    }
}

/// ref を動かす確認（Push・fast-forward の Pull）の絵。行き先だけにあるコミットは左の線、外れるコミットは右の線で、
/// 分かれたところで合流する。動かす ref の札は、後では行き先へ移る。外れるコミットは後で中を抜いた点にする。
final class MoveDrawingView: GraphDrawingView {
    private let preview: MovePreview.Drawing
    private let moving: String
    private let movingKind: String
    private let lostNote: String
    private let lostColor: UIColor?
    /// 後では動かす ref の札を出さない（ブランチを消すとき）。
    private let removes: Bool

    init(_ preview: MovePreview.Drawing, moving: String, kind: String, afterTitle: String, lostNote: String, lostColor: UIColor?,
         removes: Bool = false) {
        self.preview = preview
        self.moving = moving
        movingKind = kind
        self.lostNote = lostNote
        self.lostColor = lostColor
        self.removes = removes
        super.init(afterTitle: afterTitle)
    }

    override func column(after: Bool, width: CGFloat, measure: Bool) -> CGFloat {
        let d = preview
        let labels = Dictionary(grouping: d.labels, by: \.oid)
        let lostLane = d.gained.isEmpty ? 0 : 1
        let destination = d.gained.first?.oid ?? d.base?.oid
        var y = Self.top
        var rows: [GraphRow] = []
        var gaps: [Gap] = []
        let gainedAt = d.gainedMore > 0 ? (d.gainedMoreAt ?? d.gained.count) : -1
        for (i, c) in d.gained.enumerated() {
            if i == gainedAt { gaps.append(Gap(lane: 0, y: y, count: d.gainedMore)); y += Self.rowHeight }
            var row = GraphRow(commit: c, lane: 0, dim: false, y: y)
            if !after, c.hidden == true {
                row = GraphRow(commit: c, lane: 0, dim: true, y: y)
                row.hollow = true
                row.note = L("only in Reflog")
            }
            rows.append(row)
            y += Self.rowHeight
        }
        if gainedAt == d.gained.count { gaps.append(Gap(lane: 0, y: y, count: d.gainedMore)); y += Self.rowHeight }
        let lostAt = d.lostMore > 0 ? (d.lostMoreAt ?? d.lost.count) : -1
        for (i, c) in d.lost.enumerated() {
            if i == lostAt { gaps.append(Gap(lane: lostLane, y: y, count: d.lostMore)); y += Self.rowHeight }
            var row = GraphRow(commit: c, lane: lostLane, dim: after, y: y)
            if after {
                row.hollow = true
                row.note = lostNote.isEmpty ? nil : lostNote
                row.noteColor = lostColor
            }
            rows.append(row)
            y += Self.rowHeight
        }
        if lostAt == d.lost.count { gaps.append(Gap(lane: lostLane, y: y, count: d.lostMore)); y += Self.rowHeight }
        let split = !after && !d.gained.isEmpty && !d.lost.isEmpty ? Self.splitNote(d.base) : nil
        return drawColumn(width: width, measure: measure, rows: rows, baseY: y, base: d.base, gaps: gaps,
                          highlightTop: after ? d.gained.count : 0, baseNote: split) { oid in
            var out = (labels[oid] ?? []).filter { $0.name != self.moving }.map { ($0.name, $0.kind, false) }
            let here = after ? oid == destination && !self.removes : labels[oid]?.contains { $0.name == self.moving } == true
            if here { out.insert((self.moving, self.movingKind, true), at: 0) }
            return out
        }
    }
}

/// merge の確認の絵。今: 今のブランチ（左の線）と取り込む側（右の線）が分かれたところで合流する。後: 一番上に、
/// これから作る merge コミット（点線の丸）が両方の先端を親に持ち、今のブランチの札がそこへ移る。
final class MergeDrawingView: GraphDrawingView {
    private let preview: MergePreview.Drawing
    private let current: String

    init(_ preview: MergePreview.Drawing, current: String, afterTitle: String) {
        self.preview = preview
        self.current = current
        super.init(afterTitle: afterTitle)
    }

    override func column(after: Bool, width: CGFloat, measure: Bool) -> CGFloat {
        let d = preview
        let labels = Dictionary(grouping: d.labels, by: \.oid)
        let oursTip = d.ours.first?.oid ?? d.base?.oid
        var y = Self.top
        var rows: [GraphRow] = []
        var gaps: [Gap] = []
        let mergeY = y
        if after {
            var row = GraphRow(commit: DrawingCommit(oid: "", subject: d.subject), lane: 0, dim: false, y: y)
            row.isNew = true
            rows.append(row)
            y += Self.rowHeight
        }
        let oursAt = d.oursMore > 0 ? (d.oursMoreAt ?? d.ours.count) : -1
        for (i, c) in d.ours.enumerated() {
            if i == oursAt { gaps.append(Gap(lane: 0, y: y, count: d.oursMore)); y += Self.rowHeight }
            rows.append(GraphRow(commit: c, lane: 0, dim: false, y: y))
            y += Self.rowHeight
        }
        if oursAt == d.ours.count { gaps.append(Gap(lane: 0, y: y, count: d.oursMore)); y += Self.rowHeight }
        let theirsAt = d.theirsMore > 0 ? (d.theirsMoreAt ?? d.theirs.count) : -1
        for (i, c) in d.theirs.enumerated() {
            if i == theirsAt { gaps.append(Gap(lane: 1, y: y, count: d.theirsMore)); y += Self.rowHeight }
            rows.append(GraphRow(commit: c, lane: 1, dim: false, y: y))
            y += Self.rowHeight
        }
        if theirsAt == d.theirs.count { gaps.append(Gap(lane: 1, y: y, count: d.theirsMore)); y += Self.rowHeight }
        return drawColumn(width: width, measure: measure, rows: rows, baseY: y, base: d.base, gaps: gaps,
                          baseNote: after ? nil : Self.splitNote(d.base), lane1JoinsAt: after ? mergeY : nil) { oid in
            var out = (labels[oid] ?? []).filter { $0.name != self.current }.map { ($0.name, $0.kind, false) }
            let here = after ? oid.isEmpty : oid == oursTip
            if here { out.insert((self.current, "local", true), at: 0) }
            return out
        }
    }
}

/// いくつものものを 1 つのコミットで merge したとき（octopus）の見込み（エンジンの `octopusPreview`）。
nonisolated struct OctopusPreview: Decodable, Sendable {
    struct Side: Decodable, Sendable {
        let rev: String
        /// 先端（今のブランチにもうあれば nil）と、それだけにあるコミットのうち先端のほかの数。
        let tip: DrawingCommit?
        let more: Int
    }

    struct Drawing: Decodable, Sendable {
        let ours: [DrawingCommit]
        let oursMore: Int
        let oursMoreAt: Int?
        let sides: [Side]
        let base: DrawingCommit?
        let labels: [DrawingLabel]
    }

    let upToDate: Bool?
    let drawing: Drawing?
}

/// octopus merge の確認の絵（macOS の `OctopusDrawingView`）。今: 今のブランチ（左の線）と、取り込むもの（並べた順に
/// 右の線。先端と、ほかにいくつあるか）が、すべてが分かれたところで合流する。後: 一番上の merge コミット（点線の丸）が
/// すべての先端を親に持ち、今のブランチの札がそこへ移る。線は 4 本まで、残りは「ほか n 本」。
final class OctopusDrawingView: GraphDrawingView {
    static let maxLanes = 4
    private let preview: OctopusPreview.Drawing
    private let current: String
    /// 取り込む順と、merge コミットの件名。
    var order: [String] { didSet { setNeedsDisplay() } }
    var subject: String { didSet { setNeedsDisplay() } }

    init(_ preview: OctopusPreview.Drawing, current: String, order: [String], subject: String) {
        self.preview = preview
        self.current = current
        self.order = order
        self.subject = subject
        super.init(afterTitle: L("After the merge"))
    }

    /// 描く取り込む側（並べた順、もう取り込んであるものは除く）と、描かないものの数。
    private func sides() -> ([OctopusPreview.Side], Int) {
        let byRev = Dictionary(preview.sides.map { ($0.rev, $0) }, uniquingKeysWith: { a, _ in a })
        let all = order.compactMap { byRev[$0] }.filter { $0.tip != nil }
        return (Array(all.prefix(Self.maxLanes)), max(0, all.count - Self.maxLanes))
    }

    override func column(after: Bool, width: CGFloat, measure: Bool) -> CGFloat {
        let d = preview
        let labels = Dictionary(grouping: d.labels, by: \.oid)
        let oursTip = d.ours.first?.oid ?? d.base?.oid
        let (shown, rest) = sides()
        let tips = Dictionary(shown.compactMap { side in side.tip.map { ($0.oid, side.rev) } }, uniquingKeysWith: { a, _ in a })
        var y = Self.top
        var rows: [GraphRow] = []
        var gaps: [Gap] = []
        let mergeY = y
        if after {
            var row = GraphRow(commit: DrawingCommit(oid: "", subject: subject), lane: 0, dim: false, y: y)
            row.isNew = true
            rows.append(row)
            y += Self.rowHeight
        }
        let oursAt = d.oursMore > 0 ? (d.oursMoreAt ?? d.ours.count) : -1
        for (i, c) in d.ours.enumerated() {
            if i == oursAt { gaps.append(Gap(lane: 0, y: y, count: d.oursMore)); y += Self.rowHeight }
            rows.append(GraphRow(commit: c, lane: 0, dim: false, y: y))
            y += Self.rowHeight
        }
        if oursAt == d.ours.count { gaps.append(Gap(lane: 0, y: y, count: d.oursMore)); y += Self.rowHeight }
        for (i, side) in shown.enumerated() {
            guard let tip = side.tip else { continue }
            rows.append(GraphRow(commit: tip, lane: i + 1, dim: false, y: y))
            y += Self.rowHeight
            if side.more > 0 { gaps.append(Gap(lane: i + 1, y: y, count: side.more)); y += Self.rowHeight }
        }
        if rest > 0 {
            // 線は引かず、文だけ。
            gaps.append(Gap(lane: -1, y: y, count: rest, text: L("and %ld more branches", Int(rest))))
            y += Self.rowHeight
        }
        return drawColumn(width: width, measure: measure, rows: rows, baseY: y, base: d.base, gaps: gaps,
                          baseNote: after ? nil : Self.splitNote(d.base), lane1JoinsAt: after ? mergeY : nil) { oid in
            var out = (labels[oid] ?? []).filter { $0.name != self.current }.map { ($0.name, $0.kind, false) }
            // タグ・コミットを取り込むときは、その名前を札に。
            if let rev = tips[oid], !out.contains(where: { $0.0 == rev }) { out.append((rev, "local", false)) }
            let here = after ? oid.isEmpty : oid == oursTip
            if here { out.insert((self.current, "local", true), at: 0) }
            return out
        }
    }
}

/// rebase の確認の絵。載せ直すコミットは今で薄く、後で強調（A → A′）。一緒に動くブランチの札は後で新しいコミットへ
/// 移り、残るブランチと `origin/…` は今の元のコミットに残る。
final class RewriteDrawingView: GraphDrawingView {
    private let preview: RewritePreview

    init(_ preview: RewritePreview, afterTitle: String) {
        self.preview = preview
        super.init(afterTitle: afterTitle)
    }

    override func column(after: Bool, width: CGFloat, measure: Bool) -> CGFloat {
        guard let d = preview.drawing else { return 0 }
        let moving = Set(preview.moving.map(\.name))
        let labels = Dictionary(grouping: d.labels, by: \.oid)
        let picks = Array(d.picks.reversed())
        let picksMore = d.picksMore ?? 0
        let picksAt = picksMore > 0 ? (d.picksMoreAt ?? picks.count) : -1
        let moreAt = d.ontoMore > 0 ? (d.ontoMoreAt ?? d.onto.count) : -1
        var y = Self.top
        var rows: [GraphRow] = []
        var gaps: [Gap] = []
        // 今は載せ直すコミットが右の線、後は載せ先の上に 1 本で続く。
        let pickLane = after ? 0 : 1
        for (i, c) in picks.enumerated() {
            if i == picksAt { gaps.append(Gap(lane: pickLane, y: y, count: picksMore)); y += Self.rowHeight }
            let commit = after ? DrawingCommit(oid: c.oid, subject: c.subject + "′") : c
            rows.append(GraphRow(commit: commit, lane: pickLane, dim: !after, y: y))
            y += Self.rowHeight
        }
        if picksAt == picks.count { gaps.append(Gap(lane: pickLane, y: y, count: picksMore)); y += Self.rowHeight }
        for (i, c) in d.onto.enumerated() {
            if i == moreAt { gaps.append(Gap(lane: 0, y: y, count: d.ontoMore)); y += Self.rowHeight }
            rows.append(GraphRow(commit: c, lane: 0, dim: after, y: y))
            y += Self.rowHeight
        }
        if moreAt == d.onto.count { gaps.append(Gap(lane: 0, y: y, count: d.ontoMore)); y += Self.rowHeight }
        guard after else {
            return drawColumn(width: width, measure: measure, rows: rows, baseY: y, base: d.base, gaps: gaps,
                              baseNote: Self.splitNote(d.base)) { oid in
                (labels[oid] ?? []).map { ($0.name, $0.kind, $0.name == self.preview.current) }
            }
        }
        return drawColumn(width: width, measure: measure, rows: rows, baseY: y, base: d.base, gaps: gaps,
                          highlightTop: picks.count) { oid in
            var out: [(String, String, Bool)] = []
            if oid == picks.first?.oid, let current = self.preview.current { out.append((current, "local", true)) }
            for label in labels[oid] ?? [] where label.kind == "local" && moving.contains(label.name) {
                out.append((label.name, "moved", false))
            }
            if d.onto.contains(where: { $0.oid == oid }) || d.base?.oid == oid {
                out += (labels[oid] ?? []).filter { $0.name != self.preview.current && !moving.contains($0.name) }
                    .map { ($0.name, $0.kind, false) }
            }
            return out
        }
    }
}

/// cherry-pick・revert したときの見込み（エンジンの `pickPreview`。macOS の `IntegrateDrawing.swift` と同じ形）。
nonisolated struct PickPreview: Decodable, Sendable {
    struct Drawing: Decodable, Sendable {
        /// 今の先端とその親。
        let head: [DrawingCommit]
        /// 作るコミット（新しい順、長ければ真ん中を省く）。
        let picks: [DrawingCommit]
        let picksMore: Int
        let picksMoreAt: Int?
        let labels: [DrawingLabel]
    }

    let drawing: Drawing?
}

/// cherry-pick・revert の確認の絵。今は今の先端、後はその上に、これから作るコミット（点線の丸。cherry-pick は件名に
/// ′、revert は「Revert "…"」）が並び、今のブランチの札が一番上へ移る。
final class PickDrawingView: GraphDrawingView {
    private let preview: PickPreview.Drawing
    private let current: String
    private let revert: Bool
    /// 作るコミットの件名に ′ を付けるか（cherry-pick だけ。パッチは件名そのまま）。
    private let prime: Bool

    init(_ preview: PickPreview.Drawing, current: String, revert: Bool) {
        self.preview = preview
        self.current = current
        self.revert = revert
        prime = !revert
        super.init(afterTitle: revert ? L("After the revert") : L("After the cherry-pick"))
    }

    /// パッチを当てる（git am）ときの絵。パッチごとのコミットが今の先端の上に並ぶ。
    init(patches preview: PickPreview.Drawing, current: String) {
        self.preview = preview
        self.current = current
        revert = false
        prime = false
        super.init(afterTitle: L("After applying the patches"))
    }

    override func column(after: Bool, width: CGFloat, measure: Bool) -> CGFloat {
        let d = preview
        let labels = Dictionary(grouping: d.labels, by: \.oid)
        let tip = d.head.first?.oid
        let firstNew = d.picks.first.map { "new:" + $0.oid }
        var y = Self.top
        var rows: [GraphRow] = []
        var gaps: [Gap] = []
        if after {
            let at = d.picksMore > 0 ? (d.picksMoreAt ?? d.picks.count) : -1
            for (i, c) in d.picks.enumerated() {
                if i == at { gaps.append(Gap(lane: 0, y: y, count: d.picksMore)); y += Self.rowHeight }
                var row = GraphRow(commit: DrawingCommit(oid: "new:" + c.oid, subject: prime ? c.subject + "′" : c.subject),
                                   lane: 0, dim: false, y: y)
                row.isNew = true
                rows.append(row)
                y += Self.rowHeight
            }
            if at == d.picks.count { gaps.append(Gap(lane: 0, y: y, count: d.picksMore)); y += Self.rowHeight }
        }
        for (i, c) in d.head.enumerated() {
            rows.append(GraphRow(commit: c, lane: 0, dim: after || i > 0, y: y))
            y += Self.rowHeight
        }
        return drawColumn(width: width, measure: measure, rows: rows, baseY: y, base: nil, gaps: gaps) { oid in
            var out = (labels[oid] ?? []).filter { $0.name != self.current }.map { ($0.name, $0.kind, false) }
            let here = after ? oid == firstNew : oid == tip
            if here { out.insert((self.current, "local", true), at: 0) }
            return out
        }
    }
}
