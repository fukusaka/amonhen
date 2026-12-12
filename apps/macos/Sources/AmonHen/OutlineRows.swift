import AppKit

extension NSOutlineView {
    /// 表がまだデータソースから読んでいない行を、今読ませる。表はまだ見せていない行（開いた入れ物の、触れていない
    /// 子など）を後で読むので、データソースの一覧を替える前に呼ぶ。替えた後に `shownChildren`・`item(atRow:)` で
    /// 読ませると、前の位置で新しい一覧を引き、範囲外で落ちる。
    func loadRows() {
        for row in 0..<numberOfRows { _ = item(atRow: row) }
    }

    /// 表が今見せている `item` の子（nil なら一番上）。表が覚えている行から読む（まだ読んでいない行はデータソースに
    /// 聞くので、一覧を替える前に `loadRows` で読ませておく）。
    /// `item` が見えていない・開いていなければ nil。
    ///
    /// 行を足し引きする前に、表の知っている並びが前の一覧と同じかを確かめるのに使う。食い違ったまま
    /// `insertItems`・`removeItems` を呼ぶと NSOutlineView が例外を投げ、Swift の非同期の処理の中では
    /// AppKit が例外を握りつぶした後でアプリが落ちる。
    func shownChildren(of item: Any?) -> [AnyObject]? {
        var row = 0
        var level = 0
        if let item {
            let parent = self.row(forItem: item)
            guard parent >= 0, isItemExpanded(item) else { return nil }
            row = parent + 1
            level = self.level(forRow: parent) + 1
        }
        var children: [AnyObject] = []
        while row < numberOfRows {
            let here = self.level(forRow: row)
            if here < level { break }
            if here == level, let child = self.item(atRow: row) { children.append(child as AnyObject) }
            row += 1
        }
        return children
    }

    /// 足し引きする親ごとに、表が見せている子が `expected` と同じ項目の同じ並びか。違えば、ログに残して false。
    func showsChildren(_ expected: [(parent: AnyObject?, children: [AnyObject])], in list: String,
                       describe: (AnyObject) -> String) -> Bool {
        for (parent, children) in expected {
            let shown = shownChildren(of: parent)
            guard let shown, shown.elementsEqual(children, by: ===) else {
                NSLog("%@: the rows under %@ are out of step with the list (shown %ld, expected %ld); rebuilding",
                      list, parent.map(describe) ?? "the top", shown?.count ?? -1, children.count)
                return false
            }
        }
        return true
    }
}
