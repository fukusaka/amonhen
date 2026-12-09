import AmonhenKit
import AppKit

/// Working Copy の「すべてのファイル」: 作業ツリーのすべてのファイル（ツリー・リスト・ファイル名）。
/// HEAD の木に status を重ねる（足したファイル・untracked を足し、変えたファイルに印、消したファイルは赤の取り消し線）。
/// 無視しているファイルは出さない。HEAD の木は裏で 1 回で読み（`treePaths`。SSH 先でも往復が 1 回）、HEAD が
/// 変わるまで使い回す。読み終えるまで一覧は空で、その間も操作できる。
final class WorkingTreeFiles: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    final class Node {
        let name: String
        let path: String
        let isDirectory: Bool
        /// 読んだ子（フォルダで、まだ読んでいなければ nil）。
        var children: [Node]?
        /// 変更の印（変えていなければ nil）。
        var mark: (String, NSColor)?
        var deleted = false
        var containsChanges = false
        init(name: String, path: String, isDirectory: Bool) {
            self.name = name
            self.path = path
            self.isDirectory = isDirectory
        }
    }

    /// 一覧の見せ方（Working Copy の変更の一覧と同じ 3 つ）。
    enum Layout { case list, tree, flat }

    let outline = KeyOutlineView()
    let scroll = NSScrollView()
    private let repository: Repository
    /// HEAD（40 桁）。まだコミットがなければ nil。
    private var head: String?
    private var root = Node(name: "", path: "", isDirectory: true)
    /// 変えたファイル（パス → 印・消したか）と、変更を含むフォルダ。
    private var changed: [String: (mark: (String, NSColor), deleted: Bool)] = [:]
    private var changedFolders: Set<String> = []
    /// 変えたファイル・変更を含むフォルダの、親のフォルダごとの名前（フォルダを作るたびにすべてをなめない）。
    private var changedByParent: [String: [(name: String, isDirectory: Bool)]] = [:]
    /// 読んだ HEAD の木（フォルダのパス → 中身の名前とフォルダか）。HEAD が変わるまで使い回す。
    private var tree: (head: String, folders: [String: [(name: String, isDirectory: Bool)]])?
    /// 木を読んでいる HEAD（読み終えたら nil）。
    private var loadingHead: String?
    /// 木を読み終える前に選ぶよう頼まれたファイル。
    private var pendingSelect: String?
    /// 開いたファイルを差分に出す。
    var onOpen: ((String) -> Void)?
    var layout: Layout = .tree {
        // 開いていたフォルダと選んでいたファイルは、替える前の形で読む（替えた後に読むと、行は古い形のまま、
        // 中身は新しい形で引くので、配列の外を読む）。
        willSet {
            if newValue != layout { keptState = (expandedPaths(), selectedPath) }
        }
        didSet {
            guard layout != oldValue else { return }
            reloadKeepingState()
        }
    }
    /// `layout` を替える前に読んだ、開いていたフォルダと選んでいたファイル。
    private var keptState: (expanded: Set<String>, selected: String?)?

    init(repository: Repository) {
        self.repository = repository
        super.init()
        let column = NSTableColumn(identifier: .init("name"))
        outline.addTableColumn(column)
        outline.outlineTableColumn = column
        outline.headerView = nil
        outline.style = .sourceList
        outline.dataSource = self
        outline.delegate = self
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
    }

    /// 選んでいるファイル。
    var selectedPath: String? {
        (outline.item(atRow: outline.selectedRow) as? Node).flatMap { $0.isDirectory ? nil : $0.path }
    }

    /// HEAD と status から作り直す（開いていたフォルダと選んでいたファイルは保つ）。HEAD の木は、読んでいなければ
    /// 裏で読み、読み終えたら作り直す。
    func reload(head: String?, items: [StatusItem], mark: (StatusItem) -> (String, NSColor)) {
        self.head = head
        changed = [:]
        changedFolders = [""]
        defer {
            changedByParent = [:]
            for path in changed.keys {
                changedByParent[(path as NSString).deletingLastPathComponent, default: []]
                    .append(((path as NSString).lastPathComponent, false))
            }
            for folder in changedFolders where !folder.isEmpty {
                changedByParent[(folder as NSString).deletingLastPathComponent, default: []]
                    .append(((folder as NSString).lastPathComponent, true))
            }
            if let head, tree?.head != head { loadTree(head) }
            if !(layout == .tree && head != nil && builtHead == head && anyFolderExpanded && refreshInPlace()) {
                reloadKeepingState()
            }
        }
        for item in items {
            for path in [item.path] + (item.origPath.map { [$0] } ?? []) {
                var folder = (path as NSString).deletingLastPathComponent
                while !folder.isEmpty {
                    changedFolders.insert(folder)
                    folder = (folder as NSString).deletingLastPathComponent
                }
            }
            let deleted = item.worktreeState == "D" || (item.indexState == "D" && item.worktreeState == ".")
            changed[item.path] = (mark(item), deleted)
            // 名前を変えたファイルの元の名前は、作業ツリーにはもうない（消したファイルと同じく赤の取り消し線）。
            if let orig = item.origPath, changed[orig] == nil { changed[orig] = (("D", .systemRed), true) }
            var folder = (item.path as NSString).deletingLastPathComponent
            while !folder.isEmpty {
                changedFolders.insert(folder)
                folder = (folder as NSString).deletingLastPathComponent
            }
        }
    }

    /// HEAD `head` の木を裏で読み、読み終えたら作り直す。古いエンジン（`treePaths` を知らない SSH 先）では、
    /// フォルダごとに読む（これも裏で）。
    private func loadTree(_ head: String) {
        guard loadingHead != head else { return }
        loadingHead = head
        let repository = self.repository
        Task {
            let folders = await Task.detached(priority: .userInitiated) { () -> [String: [(name: String, isDirectory: Bool)]] in
                var folders: [String: [(name: String, isDirectory: Bool)]] = ["": []]
                if let all = try? repository.treePaths(commit: head) {
                    for entry in all {
                        let parent = (entry.name as NSString).deletingLastPathComponent
                        folders[parent, default: []].append(((entry.name as NSString).lastPathComponent, entry.isFolder))
                        if entry.isFolder, folders[entry.name] == nil { folders[entry.name] = [] }
                    }
                    return folders
                }
                var stack = [""]
                while let folder = stack.popLast() {
                    let entries = (try? repository.treeEntries(commit: head, path: folder)) ?? []
                    folders[folder] = entries.map { ($0.name, $0.isFolder) }
                    for entry in entries where entry.isFolder {
                        stack.append(folder.isEmpty ? entry.name : folder + "/" + entry.name)
                    }
                }
                return folders
            }.value
            guard loadingHead == head else { return }
            loadingHead = nil
            tree = (head, folders)
            guard self.head == head else { return }
            reloadKeepingState()
            if let path = pendingSelect {
                pendingSelect = nil
                select(path: path)
            }
        }
    }

    private func reloadKeepingState() {
        let (expanded, selected) = keptState ?? (expandedPaths(), selectedPath)
        keptState = nil
        root = Node(name: "", path: "", isDirectory: true)
        // HEAD の木を読み終えて作ったときだけ、次からは Node を使い回して直す（読む前の木は変更のファイルだけ）。
        builtHead = tree?.head == head ? head : nil
        flatCache = nil
        if layout != .tree { loadAll() }
        outline.reloadData()
        if layout == .tree {
            load(root)
            if expanded.isEmpty { expandChanged(root) } else { expand(expanded, in: root) }
        }
        if let selected {
            let row = (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? Node)?.path == selected }
            if let row { outline.selectRowIndexes([row], byExtendingSelection: false) }
        }
    }

    private func expandedPaths() -> Set<String> {
        var out: Set<String> = []
        for row in 0..<outline.numberOfRows {
            if let node = outline.item(atRow: row) as? Node, node.isDirectory, outline.isItemExpanded(node) { out.insert(node.path) }
        }
        return out
    }

    private func expand(_ paths: Set<String>, in node: Node) {
        for child in node.children ?? [] where child.isDirectory && paths.contains(child.path) {
            load(child)
            outline.expandItem(child)
            expand(paths, in: child)
        }
    }

    /// フォルダの中を作る（まだなら）。読んだ HEAD の木に、HEAD にない変更のファイル・フォルダを足す。
    private func load(_ node: Node) {
        guard node.isDirectory, node.children == nil else { return }
        let children = childEntries(of: node).map { Node(name: $0.name, path: $0.path, isDirectory: $0.isDirectory) }
        children.forEach(decorate)
        node.children = children
    }

    /// フォルダの中の名前（並べた順）。読んだ HEAD の木に、HEAD にない変更のファイル・フォルダを足す。
    private func childEntries(of node: Node) -> [(name: String, path: String, isDirectory: Bool)] {
        var entries: [(name: String, path: String, isDirectory: Bool)] = []
        var names: Set<String> = []
        func add(_ name: String, _ isDirectory: Bool) {
            guard names.insert(name).inserted else { return }
            entries.append((name, node.path.isEmpty ? name : node.path + "/" + name, isDirectory))
        }
        // HEAD の木は読み終えたものだけを使う（読み終えたら作り直す）。
        if let head, let tree, tree.head == head {
            for entry in tree.folders[node.path] ?? [] { add(entry.name, entry.isDirectory) }
        }
        for entry in changedByParent[node.path] ?? [] { add(entry.name, entry.isDirectory) }
        return entries
            .map { (key: ($0.isDirectory ? 0 : 1, $0.name.lowercased()), entry: $0) }
            .sorted { $0.key < $1.key }
            .map(\.entry)
    }

    /// 変更の印・消したか・変更を含むかを、今の status で付け直す。
    private func decorate(_ node: Node) {
        let change = node.isDirectory ? nil : changed[node.path]
        node.mark = change?.mark
        node.deleted = change?.deleted ?? false
        node.containsChanges = node.isDirectory ? changedFolders.contains(node.path) : change != nil
    }

    /// 木を作った HEAD（HEAD の木を読み終えて作ったときだけ。それ以外は nil）。
    private var builtHead: String?

    /// 同じ HEAD の木のまま status だけが変わったとき: 読んであるフォルダの Node を使い回し、増えた・減った行だけを
    /// 足し引きして、印の変わった行だけを描き直す。作り直すと開いていたフォルダをすべて開き直し、行と開閉ボタンを
    /// すべて作り直すので、変化の続くリポジトリではメインスレッドを占め（History のスクロールが引っかかる）、
    /// macOS 27 では作り直した開閉ボタンが解放されずにメモリが膨らみ続けた。
    /// 表の知っている並びが前の木と食い違っていれば、何も変えずに false（呼ぶ側で作り直す）。
    private func refreshInPlace() -> Bool {
        var steps: [(node: Node, old: [Node], fresh: [Node], removed: IndexSet, inserted: IndexSet)] = []
        // 中が変わった、見えていないフォルダ（子を捨てて、見えたときに読み直す）と、読み直す畳んだフォルダ。
        var dropped: [Node] = []
        var reload: [Node] = []
        var decorated: [(node: Node, reused: Bool)] = []
        // `hidden`: 畳んである、いちばん外のフォルダ（その中の行は見えていない）。
        var stack: [(node: Node, hidden: Node?)] = [(root, nil)]
        while let (node, hidden) = stack.popLast() {
            guard let old = node.children else { continue }
            let byPath = Dictionary(old.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
            let fresh = childEntries(of: node).map { entry in
                byPath[entry.path].flatMap { $0.isDirectory == entry.isDirectory ? $0 : nil }
                    ?? Node(name: entry.name, path: entry.path, isDirectory: entry.isDirectory)
            }
            let oldIDs = Set(old.map(ObjectIdentifier.init))
            let freshIDs = Set(fresh.map(ObjectIdentifier.init))
            let removed = IndexSet(old.indices.filter { !freshIDs.contains(ObjectIdentifier(old[$0])) })
            let inserted = IndexSet(fresh.indices.filter { !oldIDs.contains(ObjectIdentifier(fresh[$0])) })
            let hiddenHere = hidden ?? (node !== root && !outline.isItemExpanded(node) ? node : nil)
            if let hiddenHere {
                // 畳んであるフォルダの中は、変わったら子を捨て、いちばん外の畳んだフォルダごと読み直す。
                // 畳んだフォルダの中で開いたままのフォルダも、見えていないので足し引きしない。
                if !removed.isEmpty || !inserted.isEmpty {
                    dropped.append(node)
                    reload.append(hiddenHere)
                    continue
                }
            } else if !removed.isEmpty || !inserted.isEmpty {
                steps.append((node, old, fresh, removed, inserted))
            }
            for child in fresh {
                decorated.append((child, oldIDs.contains(ObjectIdentifier(child))))
                if child.isDirectory { stack.append((child, hiddenHere)) }
            }
        }
        let expected = steps.map { ($0.node === root ? nil : $0.node as AnyObject?, $0.old as [AnyObject]) }
        guard outline.showsChildren(expected, in: "All Files", describe: { ($0 as? Node)?.path ?? "?" }) else { return false }

        var redraw: [Node] = []
        for (node, reused) in decorated {
            let before = (node.mark?.0, node.deleted, node.containsChanges)
            decorate(node)
            if reused, before != (node.mark?.0, node.deleted, node.containsChanges) { redraw.append(node) }
        }
        for node in dropped { node.children = nil }
        outline.beginUpdates()
        for step in steps {
            step.node.children = step.fresh
            let parent: Node? = step.node === root ? nil : step.node
            if !step.removed.isEmpty { outline.removeItems(at: step.removed, inParent: parent, withAnimation: []) }
            if !step.inserted.isEmpty { outline.insertItems(at: step.inserted, inParent: parent, withAnimation: []) }
        }
        outline.endUpdates()
        var reloaded = Set<ObjectIdentifier>()
        for node in reload where reloaded.insert(ObjectIdentifier(node)).inserted {
            outline.reloadItem(node, reloadChildren: true)
        }
        let rows = IndexSet(redraw.map { outline.row(forItem: $0) }.filter { $0 >= 0 })
        if !rows.isEmpty { outline.reloadData(forRowIndexes: rows, columnIndexes: [0]) }
        return true
    }

    /// リストのために、すべてのフォルダを読む。
    private func loadAll() {
        var stack = [root]
        while let node = stack.popLast() {
            load(node)
            stack.append(contentsOf: (node.children ?? []).filter(\.isDirectory))
        }
    }

    private var flatCache: [Node]?
    private var flatFiles: [Node] {
        if let flatCache { return flatCache }
        var out: [Node] = []
        var stack = [root]
        while let node = stack.popLast() {
            for child in node.children ?? [] { if child.isDirectory { stack.append(child) } else { out.append(child) } }
        }
        // 比べるたびに小文字にしない（数万のファイルでは並べ替えがメインスレッドで 1 秒近くかかっていた）。
        let flat = layout == .flat
        let sorted = out
            .map { node in (key: flat ? node.name.lowercased() + "\u{0}" + node.path.lowercased() : node.path.lowercased(), node: node) }
            .sorted { $0.key < $1.key }
            .map(\.node)
        flatCache = sorted
        return sorted
    }

    private func expandChanged(_ node: Node) {
        for child in node.children ?? [] where child.isDirectory && child.containsChanges {
            load(child)
            outline.reloadItem(child, reloadChildren: true)
            outline.expandItem(child)
            expandChanged(child)
        }
    }

    /// `path` のファイルを選ぶ（ツリーなら親のフォルダを開く）。HEAD の木を読んでいる間なら、読み終えてから。
    func select(path: String) {
        if loadingHead != nil {
            pendingSelect = path
            return
        }
        if layout == .tree {
            var node = root
            for part in path.split(separator: "/").dropLast() {
                load(node)
                guard let next = node.children?.first(where: { $0.name == part && $0.isDirectory }) else { return }
                load(next)
                outline.expandItem(next)
                node = next
            }
        }
        let row = (0..<outline.numberOfRows).first { (outline.item(atRow: $0) as? Node)?.path == path }
        guard let row else { return }
        outline.selectRowIndexes([row], byExtendingSelection: false)
        outline.scrollRowToVisible(row)
    }

    /// 開いているフォルダがあるか。
    var anyFolderExpanded: Bool {
        layout == .tree && (root.children ?? []).contains { $0.isDirectory && outline.isItemExpanded($0) }
    }

    /// すべてのフォルダを開く・畳む（開くときは、中を読む）。
    func setAllFolders(expanded: Bool) {
        if expanded {
            loadAll()
            outline.reloadData()
            outline.expandItem(nil, expandChildren: true)
        } else {
            outline.collapseItem(nil, collapseChildren: true)
        }
    }

    // MARK: - NSOutlineView

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if layout != .tree { return item == nil ? flatFiles.count : 0 }
        let node = (item as? Node) ?? root
        load(node)
        return node.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if layout != .tree { return flatFiles[index] }
        return ((item as? Node) ?? root).children![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        layout == .tree && (item as? Node)?.isDirectory == true
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        if let path = selectedPath { onOpen?(path) }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? Node else { return nil }
        let cell = NSTableCellView()
        let icon = NSImageView(image: AppIcons.image(symbol: node.isDirectory ? "folder" : "doc")!)
        icon.contentTintColor = node.isDirectory ? .secondaryLabelColor : .tertiaryLabelColor
        var nameAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: node.containsChanges ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ]
        if node.deleted {
            nameAttributes[.foregroundColor] = NSColor.systemRed
            nameAttributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
        }
        let text = NSMutableAttributedString()
        let folder = (node.path as NSString).deletingLastPathComponent
        let dim: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.tertiaryLabelColor]
        if layout == .list, !folder.isEmpty { text.append(NSAttributedString(string: folder + "/", attributes: dim)) }
        text.append(NSAttributedString(string: node.name, attributes: nameAttributes))
        if layout == .flat, !folder.isEmpty { text.append(NSAttributedString(string: "  " + folder, attributes: dim)) }
        if let (mark, color) = node.mark {
            text.append(NSAttributedString(string: "  " + mark, attributes: [
                .foregroundColor: color, .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .semibold),
            ]))
        } else if node.isDirectory, node.containsChanges {
            text.append(NSAttributedString(string: "  ●", attributes: [
                .foregroundColor: NSColor.systemOrange, .font: NSFont.systemFont(ofSize: 7),
            ]))
        }
        let label = NSTextField(labelWithAttributedString: text)
        label.lineBreakMode = layout == .list ? .byTruncatingHead : .byTruncatingTail
        label.usesSingleLineMode = true
        label.maximumNumberOfLines = 1
        label.cell?.truncatesLastVisibleLine = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.toolTip = node.path
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}
