import AppKit
import Testing

@testable import AmonHen

/// マージエディタの Result の文章: マーカーを置き場にし、入れた行の出どころを属性で持ち、保存でマーカーに戻す。
@MainActor
struct MergeResultTests {
    private let file = """
        a
        <<<<<<< HEAD
        ours
        =======
        theirs 1
        theirs 2
        >>>>>>> topic
        b
        <<<<<<< HEAD
        x
        =======
        >>>>>>> topic
        c

        """
    private let conflicts = [[1, 7], [8, 12]]
    private let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12)]

    private func built() -> NSMutableAttributedString {
        NSMutableAttributedString(attributedString: MergeResultText.build(
            file: file, conflicts: conflicts, message: "pick", attributes: plain))
    }

    private var blocks: [String] {
        let lines = MergeResultText.splitLines(file)
        return conflicts.map { lines[$0[0]..<$0[1]].joined() }
    }

    @Test func hidesMarkersAndSavesThemBack() {
        let text = built()
        #expect(!text.string.contains("<<<<<<<"))
        let regions = MergeResultText.regions(text)
        #expect(regions.map(\.conflict) == [0, 1])
        #expect(regions.allSatisfy { $0.unresolved })
        #expect(MergeResultText.fileText(text, blocks: blocks) == file)
    }

    @Test func takesSidesInTheOrderTheyWerePut() {
        let text = built()
        let first = MergeResultText.regions(text)[0]
        let picks = NSMutableAttributedString()
        picks.append(MergeResultText.pick("theirs 1\ntheirs 2\n", conflict: 0, source: .theirs, emptyLabel: "-", attributes: plain))
        picks.append(MergeResultText.pick("ours\n", conflict: 0, source: .ours, emptyLabel: "-", attributes: plain))
        text.replaceCharacters(in: first.range, with: picks)
        let region = MergeResultText.regions(text)[0]
        #expect(!region.unresolved)
        #expect(region.sides == [.theirs, .ours])
        let saved = MergeResultText.fileText(text, blocks: blocks)
        #expect(saved.hasPrefix("a\ntheirs 1\ntheirs 2\nours\nb\n<<<<<<< HEAD\n"))
    }

    @Test func aSideWithoutLinesSavesNothing() {
        let text = built()
        let second = MergeResultText.regions(text)[1]
        text.replaceCharacters(
            in: second.range, with: MergeResultText.pick("", conflict: 1, source: .theirs, emptyLabel: "-", attributes: plain))
        let region = MergeResultText.regions(text)[1]
        #expect(region.sides == [.theirs])
        let saved = MergeResultText.fileText(text, blocks: blocks)
        #expect(saved.hasSuffix(">>>>>>> topic\nb\nc\n"))
    }

    @Test func typedTextAfterARegionIsNotPartOfIt() {
        let text = built()
        let first = MergeResultText.regions(text)[0]
        text.replaceCharacters(
            in: first.range, with: MergeResultText.pick("ours\n", conflict: 0, source: .ours, emptyLabel: "-", attributes: plain))
        let region = MergeResultText.regions(text)[0]
        text.insert(NSAttributedString(string: "typed\n", attributes: plain), at: NSMaxRange(region.range))
        #expect(MergeResultText.regions(text)[0].range == region.range)
        #expect(MergeResultText.fileText(text, blocks: blocks).hasPrefix("a\nours\ntyped\nb\n"))
    }
}
