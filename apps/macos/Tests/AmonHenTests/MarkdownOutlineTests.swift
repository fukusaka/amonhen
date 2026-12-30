import AmonhenKit
import AppKit
import Testing

@testable import AmonHen

@MainActor private func makeView(_ text: String, fits: Bool = false) -> MarkdownView {
    let view = MarkdownView(blocks: MarkdownBlock.parse(text), path: "README.md") { _ in nil }
    view.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
    view.fitsContent = fits
    view.layoutSubtreeIfNeeded()
    return view
}

private let filler = (1...40).map { "Line \($0)" }.joined(separator: "\n\n")

/// 見出しへ飛ぶとその見出しが一番上に来て、今読んでいる見出しになる。
@MainActor @Test func jumpsToHeadings() throws {
    let view = makeView("intro\n\n# One\n\n\(filler)\n\n## Two `code`\n\n\(filler)\n\n- a\n- b\n\n# 三つ目\n\n\(filler)\n")
    #expect(view.headings.map(\.title) == ["One", "Two code", "三つ目"])
    #expect(view.headings.map(\.level) == [1, 2, 1])
    #expect(view.currentHeading == nil)
    var last: CGFloat = 0
    for (i, heading) in view.headings.enumerated() {
        view.jump(to: heading)
        #expect(view.currentHeading == i)
        #expect(i == 0 || view.scrollPosition.y > last)
        last = view.scrollPosition.y
    }
    #expect(view.jump(anchor: "two-code"))
    #expect(view.currentHeading == 1)
    #expect(view.jump(anchor: "%E4%B8%89%E3%81%A4%E7%9B%AE"))
    #expect(view.currentHeading == 2)
    #expect(!view.jump(anchor: "nowhere"))
    #expect(view.currentHeading == 2)
    #expect(view.jump(anchor: ""))
    #expect(view.scrollPosition.y == 0)
}

/// 閉じた `<details>` の中の見出しも目次に出し、飛ぶときに外側から開く。その後の見出しの番号もずれない。
@MainActor @Test func opensDetailsAroundAHeading() throws {
    let view = makeView("""
    # Top

    <details><summary>Other</summary>

    ## Elsewhere

    </details>

    <details><summary>Outer</summary>

    <details><summary>Inner</summary>

    ## Hidden

    </details>

    </details>

    \(filler)

    # After

    \(filler)
    """)
    #expect(view.headings.map(\.title) == ["Top", "Elsewhere", "Hidden", "After"])
    view.jump(to: view.headings[3])
    #expect(view.currentHeading == 3)
    #expect(!view.text.string.contains("Hidden"))
    view.jump(to: view.headings[2])
    #expect(view.text.string.contains("Hidden"))
    #expect(!view.text.string.contains("Elsewhere"))
    #expect(view.currentHeading == 2)
    view.jump(to: view.headings[3])
    #expect(view.currentHeading == 3)
}

/// 差分のプレビューでは、消した見出しは目次に出さない。
@MainActor @Test func removedHeadingsAreNotListed() throws {
    let entries = MarkdownBlock.diff(before: "# Gone\n\ntext\n\n# Kept\n", after: "text\n\n# Kept\n\n# New\n")
    let view = MarkdownView(diff: entries, path: "README.md") { _ in nil }
    view.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
    view.layoutSubtreeIfNeeded()
    #expect(view.text.string.contains("Gone"))
    #expect(view.headings.map(\.title) == ["Kept", "New"])
    #expect(view.headings.map(\.anchor) == ["kept", "new"])
}

/// 中身の高さの欄（History の Changes）では、外のスクロールに位置を渡し、目盛りは見えている範囲に留まる。
@MainActor @Test func followsTheOutsideScroll() throws {
    let view = makeView("# One\n\n\(filler)\n\n# Two\n\n\(filler)\n", fits: true)
    view.offersOutline = true
    let height = view.contentHeight(width: 700)
    let outside = NSView(frame: NSRect(x: 0, y: 0, width: 700, height: 300))
    outside.clipsToBounds = true
    outside.addSubview(view)
    var top: CGFloat = 0
    func place() { view.frame = NSRect(x: 0, y: 300 - height + top, width: 700, height: height) }
    view.onScroll = {
        top = $0
        place()
    }
    place()
    view.layoutSubtreeIfNeeded()
    #expect(view.currentHeading == 0)
    view.jump(to: view.headings[1])
    #expect(top > 500)
    #expect(view.currentHeading == 1)
    let rail = try #require(view.rail)
    #expect(rail.current == 1)
    #expect(rail.convert(rail.bounds, to: outside).maxY == 292)
}

/// 最後の見出しは一番上まで来なくても、飛んだ直後はその見出しを選ぶ。動かしたら読んでいる見出しに戻る。
@MainActor @Test func theLastHeadingStaysSelectedAfterAJump() {
    let view = makeView("# One\n\n\(filler)\n\n# Two\n\nshort\n\n# Three\n\nshort\n")
    view.jump(to: view.headings[2])
    #expect(view.currentHeading == 2)
    view.scrollPosition = NSPoint(x: 0, y: view.scrollPosition.y - 100)
    #expect(view.currentHeading == 0)
}

/// 目盛りは、見出しが 2 つ以上あるファイルのプレビューにだけ出す。マウスを乗せると一覧が開く。
@MainActor @Test func theRailNeedsTwoHeadings() throws {
    let one = makeView("# One\n")
    one.offersOutline = true
    #expect(one.rail == nil)
    let two = makeView("# One\n\n# Two\n")
    #expect(two.rail == nil)
    two.offersOutline = true
    two.layoutSubtreeIfNeeded()
    let card = try #require(two.outlineCard)
    #expect(card.isHidden)
    two.rail?.onOpen?()
    #expect(!card.isHidden)
    #expect(card.current == 0)
    #expect(two.bounds.contains(card.frame))
    two.jump(to: two.headings[1])
    #expect(!card.isHidden)
}

/// 見出しが多くて線が入りきらなければ、深い見出しの線から省く。
@MainActor @Test func theRailDropsDeepHeadingsFirst() {
    let levels = [0, 1, 2, 2, 1, 2, 0, 1]
    #expect(MarkdownOutlineRail.lines(levels: levels, height: 300).shown == Array(0..<8))
    #expect(MarkdownOutlineRail.lines(levels: levels, height: 30).shown == [0, 1, 4, 6, 7])
    #expect(MarkdownOutlineRail.lines(levels: levels, height: 12).shown == [0, 6])
}

/// 一覧を固定すると本文の右の列になり、読んでいる見出しは変わらない。幅が足りなければ目盛りのまま。
@MainActor @Test func pinningDocksTheList() throws {
    defer { forgetPin() }
    let view = makeView("# One\n\n\(filler)\n\n# Two\n\n\(filler)\n")
    view.setFrameSize(NSSize(width: 700, height: 300))
    view.offersOutline = true
    view.layoutSubtreeIfNeeded()
    view.jump(to: view.headings[1])
    let card = try #require(view.outlineCard), rail = try #require(view.rail)
    let wide = view.text.frame.width
    MarkdownOutlineCard.togglePin()
    #expect(card.background.isHidden)
    #expect(card.isDocked && !card.isHidden && !rail.isHidden && rail.isOpen)
    #expect(view.text.frame.width < wide && card.frame.maxX <= rail.frame.minX)
    #expect(view.currentHeading == 1)
    view.setFrameSize(NSSize(width: 400, height: 300))
    view.layoutSubtreeIfNeeded()
    #expect(!card.isDocked && card.isHidden && !rail.isHidden)
    view.setFrameSize(NSSize(width: 700, height: 300))
    view.layoutSubtreeIfNeeded()
    MarkdownOutlineCard.togglePin()
    #expect(!card.isDocked && card.isHidden && !rail.isHidden)
    #expect(view.text.frame.width == wide)
}

/// 目盛りの線を押すとその見出しへ飛び、アイコンを押すと固定する。狭い欄では一覧を開け閉めする。
@MainActor @Test func theRailCanBePressed() throws {
    defer { forgetPin() }
    let view = makeView("# One\n\n\(filler)\n\n# Two\n\n\(filler)\n")
    view.setFrameSize(NSSize(width: 400, height: 300))
    view.offersOutline = true
    view.layoutSubtreeIfNeeded()
    let card = try #require(view.outlineCard), rail = try #require(view.rail)
    #expect(rail.heading(at: 10) == nil)
    #expect(rail.heading(at: 30) == 0)
    #expect(rail.heading(at: rail.bounds.height - 1) == 1)
    rail.onChoose?(1)
    #expect(view.currentHeading == 1)
    rail.onIcon?()
    #expect(!card.isHidden && !card.isDocked)
    rail.onIcon?()
    #expect(card.isHidden)
    view.setFrameSize(NSSize(width: 700, height: 300))
    view.layoutSubtreeIfNeeded()
    rail.onIcon?()
    #expect(card.isDocked)
    rail.onIcon?()
    #expect(!card.isDocked && card.isHidden)
}

/// 本文に重ねて固定すると、本文の幅は変わらず、狭い欄でも一覧が出たままになる。アイコンは前に選んだ固定のしかたを使う。
@MainActor @Test func pinningOverTheText() throws {
    defer { forgetPin() }
    let view = makeView("# One\n\n\(filler)\n\n# Two\n\n\(filler)\n")
    view.setFrameSize(NSSize(width: 400, height: 300))
    view.offersOutline = true
    view.layoutSubtreeIfNeeded()
    let card = try #require(view.outlineCard), rail = try #require(view.rail)
    let wide = view.text.frame.width
    MarkdownOutlineCard.pinned = .over
    #expect(!card.isHidden && !card.isDocked && rail.isOpen)
    #expect(!card.background.isHidden && card.background.frame == card.frame.insetBy(dx: 1, dy: 1))
    #expect(view.text.frame.width == wide)
    rail.onIcon?()
    #expect(card.isHidden && card.background.isHidden && MarkdownOutlineCard.pinned == .none)
    rail.onIcon?()
    #expect(!card.isHidden && MarkdownOutlineCard.pinned == .over)
}

@MainActor private func forgetPin() {
    for key in ["MarkdownOutlinePin", "MarkdownOutlineLastPin"] { UserDefaults.standard.removeObject(forKey: key) }
}
