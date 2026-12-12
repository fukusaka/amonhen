import AppKit
import Testing

@testable import AmonHen

/// 表が覚えている行の読み方（`shownChildren`・`loadRows`）。
@MainActor
struct OutlineRowsTests {
    final class Node {
        let name: String
        var children: [Node]
        init(_ name: String, _ children: [Node] = []) {
            self.name = name
            self.children = children
        }
    }

    /// 子を数えて答えるデータソース。`asked` は `child:ofItem:` を聞かれた回数。
    final class Source: NSObject, NSOutlineViewDataSource {
        var root: [Node]
        var asked = 0
        init(_ root: [Node]) { self.root = root }
        func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
            ((item as? Node)?.children ?? root).count
        }
        func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
            asked += 1
            return ((item as? Node)?.children ?? root)[index]
        }
        func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
            !((item as? Node)?.children.isEmpty ?? true)
        }
    }

    private func makeOutline() -> (NSOutlineView, Source, Node) {
        let folder = Node("folder", (0..<200).map { Node("file \($0)") })
        let source = Source([folder, Node("top")])
        let outline = NSOutlineView()
        outline.addTableColumn(NSTableColumn(identifier: .init("name")))
        outline.dataSource = source
        outline.reloadData()
        outline.expandItem(folder)
        return (outline, source, folder)
    }

    @Test func loadRowsReadsEveryRowFromTheDataSourceNow() {
        let (outline, source, _) = makeOutline()
        outline.loadRows()
        // 前の一覧のうちに読んでおけば、一覧を替えた後に確かめても、データソースには聞き直さない
        // （表はまだ見せていない行を後で読む。替えた後に読むと、前の位置で新しい一覧を引き、範囲外で落ちた）。
        source.root = [Node("only")]
        let asked = source.asked
        let shown = outline.shownChildren(of: nil)
        #expect(source.asked == asked)
        #expect(shown?.count == 2)
    }
}
