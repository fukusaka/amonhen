import AppKit

/// マージエディタの Result の文章の決まり。
///
/// Result にはコンフリクトのマーカーを出さない。未解決のコンフリクトは、マーカーの行の代わりに 1 文字の置き場
/// （`ConflictPlaceholderCell` を描く添付）を 1 行に置き、`.mergeConflict` にコンフリクトの番号を持たせる。どちらかの
/// 側を入れたら、その行に `.mergePick`（どのコンフリクトの、どこから来たか）を付ける。行を持たない側（その側が行を
/// 消した）を入れたときは、中身のない置き場（`EmptyPickCell`）を 1 行に置く。状態はすべて文章の属性にあるので、
/// Undo で文章を戻せば状態も戻る。保存するときは、置き場をマーカー（未解決）か空（行のない側）に戻す（`fileText`）。
extension NSAttributedString.Key {
    /// Result の行が、どのコンフリクトのどこから来たか（`MergePick`）。
    static let mergePick = NSAttributedString.Key("io.github.fukusaka.amonhen.mergePick")
    /// 未解決のコンフリクトの置き場（値はコンフリクトの番号）。
    static let mergeConflict = NSAttributedString.Key("io.github.fukusaka.amonhen.mergeConflict")
}

/// Result に入れた行の出どころ。
nonisolated final class MergePick: NSObject {
    enum Source: String {
        /// 左の欄（git の ours）。
        case ours
        /// 右の欄（git の theirs）。
        case theirs
        /// 共通の祖先。
        case base
        /// ✨ Magic Merge が解いた。
        case auto
        /// AI の提案。
        case ai
    }

    let conflict: Int
    let source: Source

    init(conflict: Int, source: Source) {
        self.conflict = conflict
        self.source = source
    }

    // 隣り合う同じ出どころの行を 1 つの続きにする（属性の続きは等しさで決まる）。
    override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? MergePick else { return false }
        return other.conflict == conflict && other.source == source
    }

    override var hash: Int { conflict &* 31 &+ source.hashValue }
}

/// 未解決のコンフリクトの置き場。欄の幅いっぱいの破線の枠に、解き方の案内を描く。
nonisolated final class ConflictPlaceholderCell: NSTextAttachmentCell {
    let conflict: Int
    var message: String
    /// 選んでいるコンフリクト（枠を濃くする）。
    var isChosen = false
    static let height: CGFloat = 34

    init(conflict: Int, message: String) {
        self.conflict = conflict
        self.message = message
        super.init(textCell: "")
    }

    required init(coder: NSCoder) { fatalError() }

    override func cellFrame(
        for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint,
        characterIndex charIndex: Int
    ) -> NSRect {
        // 折り返さないときの入れ物は横に果てしないので、見えている幅に合わせる。
        var width = lineFrag.width - position.x
        if let scroll = textContainer.textView?.enclosingScrollView {
            let inset = textContainer.textView?.textContainerInset.width ?? 0
            width = min(width, scroll.contentSize.width - 2 * inset - position.x)
        }
        return NSRect(x: 0, y: -8, width: max(60, width - 6), height: Self.height)
    }

    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -8) }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        let frame = cellFrame.insetBy(dx: 1, dy: 3)
        let red = NSColor.systemRed
        red.withAlphaComponent(isChosen ? 0.12 : 0.06).setFill()
        let path = NSBezierPath(roundedRect: frame, xRadius: 5, yRadius: 5)
        path.fill()
        red.withAlphaComponent(isChosen ? 0.9 : 0.6).setStroke()
        path.lineWidth = isChosen ? 1.5 : 1
        path.setLineDash([4, 3], count: 2, phase: 0)
        path.stroke()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium),
            .foregroundColor: red,
        ]
        let text = "⚠ " + message as NSString
        let size = text.size(withAttributes: attributes)
        let rect = NSRect(x: frame.minX + 8, y: frame.midY - size.height / 2, width: frame.width - 16, height: size.height)
        text.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
    }

    override func wantsToTrackMouse() -> Bool { false }
}

/// 行を持たない側を入れた印（保存では何も書かない）。
nonisolated final class EmptyPickCell: NSTextAttachmentCell {
    let label: String

    init(label: String) {
        self.label = label
        super.init(textCell: "")
    }

    required init(coder: NSCoder) { fatalError() }

    override func cellSize() -> NSSize {
        let size = (label as NSString).size(withAttributes: [.font: Self.font])
        return NSSize(width: size.width + 4, height: size.height)
    }

    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -3) }

    private static var font: NSFont { .systemFont(ofSize: NSFont.smallSystemFontSize - 1) }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView?) {
        (label as NSString).draw(
            at: NSPoint(x: cellFrame.minX + 2, y: cellFrame.minY),
            withAttributes: [.font: Self.font, .foregroundColor: NSColor.secondaryLabelColor])
    }
}

/// Result の文章の組み立て・読み取り・保存の形への戻し。
enum MergeResultText {
    /// Result の中のコンフリクト 1 つ（未解決の置き場か、入れた行のまとまり）。
    struct Region: Equatable {
        let conflict: Int
        /// 置き場か入れた行の、文章の中の範囲（行の終わりの改行まで）。
        var range: NSRange
        /// 未解決（置き場がある）。
        var unresolved: Bool
        /// 入れた行の出どころと範囲（上から順）。
        var groups: [Group]

        struct Group: Equatable {
            let source: MergePick.Source
            let range: NSRange
        }

        /// 入れた側の並び（ours・theirs だけ）。
        var sides: [MergePick.Source] { groups.map(\.source).filter { $0 == .ours || $0 == .theirs } }
    }

    static let attachmentCharacter = "\u{FFFC}"

    /// 未解決のコンフリクトの置き場（1 行）。
    static func placeholder(conflict: Int, message: String, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.attachmentCell = ConflictPlaceholderCell(conflict: conflict, message: message)
        var a = attributes
        a[.attachment] = attachment
        a[.mergeConflict] = conflict
        let s = NSMutableAttributedString(string: attachmentCharacter, attributes: a)
        s.append(NSAttributedString(string: "\n", attributes: a))
        return s
    }

    /// コンフリクト `conflict` に入れる行（`text` は行の終わりの改行まで。空なら、行のない印を 1 行置く）。
    static func pick(
        _ text: String, conflict: Int, source: MergePick.Source, emptyLabel: String, attributes: [NSAttributedString.Key: Any]
    ) -> NSAttributedString {
        var a = attributes
        a[.mergePick] = MergePick(conflict: conflict, source: source)
        if text.isEmpty {
            let attachment = NSTextAttachment()
            attachment.attachmentCell = EmptyPickCell(label: emptyLabel)
            var b = a
            b[.attachment] = attachment
            let s = NSMutableAttributedString(string: attachmentCharacter, attributes: b)
            s.append(NSAttributedString(string: "\n", attributes: a))
            return s
        }
        return NSAttributedString(string: text.hasSuffix("\n") ? text : text + "\n", attributes: a)
    }

    /// マーカーつきのファイル `file` から、Result の文章を作る。`conflicts[j]` はコンフリクト j のマーカーを含む
    /// 行範囲（`[開始, 終わり)`）。
    static func build(
        file: String, conflicts: [[Int]], message: String, attributes: [NSAttributedString.Key: Any]
    ) -> NSAttributedString {
        let lines = splitLines(file)
        let out = NSMutableAttributedString()
        var next = 0
        for (j, c) in conflicts.enumerated() where c.count == 2 && c[0] >= next && c[1] <= lines.count {
            out.append(NSAttributedString(string: lines[next..<c[0]].joined(), attributes: attributes))
            out.append(placeholder(conflict: j, message: message, attributes: attributes))
            next = c[1]
        }
        out.append(NSAttributedString(string: lines[next...].joined(), attributes: attributes))
        return out
    }

    /// 改行を残したまま行に分ける。
    static func splitLines(_ text: String) -> [String] {
        var lines: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if ch == "\n" {
                lines.append(current)
                current = ""
            }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    /// `blocks[j]` は未解決のコンフリクト j のマーカーの行（保存で置き場の代わりに書く）。
    static func fileText(_ text: NSAttributedString, blocks: [String]) -> String {
        var out = ""
        let ns = text.string as NSString
        var skipNewline = false
        text.enumerateAttributes(in: NSRange(location: 0, length: text.length)) { attributes, range, _ in
            var piece = ns.substring(with: range)
            if skipNewline, piece.hasPrefix("\n") {
                piece.removeFirst()
            }
            skipNewline = false
            guard attributes[.attachment] != nil else {
                out += piece.replacingOccurrences(of: attachmentCharacter, with: "")
                return
            }
            // 置き場の 1 文字（と、続く改行）を、マーカーの行か空にする。
            if let j = attributes[.mergeConflict] as? Int, j < blocks.count {
                out += blocks[j]
            }
            // 置き場の後ろの改行は置き場の一部（属性の続きが分かれていれば、次の続きの先頭）。
            let rest = piece.replacingOccurrences(of: attachmentCharacter, with: "")
            if rest.hasPrefix("\n") {
                out += rest.dropFirst()
            } else {
                skipNewline = true
                out += rest
            }
        }
        return out
    }

    /// Result の中のコンフリクト（上から順）。
    static func regions(_ text: NSAttributedString) -> [Region] {
        var byConflict: [Int: Region] = [:]
        var order: [Int] = []
        let whole = NSRange(location: 0, length: text.length)
        text.enumerateAttributes(in: whole) { attributes, range, _ in
            let j: Int, unresolved: Bool, source: MergePick.Source?
            if let c = attributes[.mergeConflict] as? Int {
                (j, unresolved, source) = (c, true, nil)
            } else if let pick = attributes[.mergePick] as? MergePick {
                (j, unresolved, source) = (pick.conflict, false, pick.source)
            } else {
                return
            }
            if var region = byConflict[j] {
                region.range = NSUnionRange(region.range, range)
                region.unresolved = region.unresolved || unresolved
                if let source {
                    if let last = region.groups.last, last.source == source, NSMaxRange(last.range) == range.location {
                        region.groups[region.groups.count - 1] = .init(source: source, range: NSUnionRange(last.range, range))
                    } else {
                        region.groups.append(.init(source: source, range: range))
                    }
                }
                byConflict[j] = region
            } else {
                order.append(j)
                byConflict[j] = Region(
                    conflict: j, range: range, unresolved: unresolved,
                    groups: source.map { [.init(source: $0, range: range)] } ?? [])
            }
        }
        return order.compactMap { byConflict[$0] }.sorted { $0.range.location < $1.range.location }
    }
}
