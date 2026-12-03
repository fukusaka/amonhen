import AppKit

/// ツールバー: 同期（Fetch・Pull・Push）、統合（Merge・Rebase）、退避（Stash・Pop）、状態（Refresh・Undo）。
/// ボタンの action は target を持たず、レスポンダチェーンで `RepositoryWindow` に届く（メニューと同じ操作）。
/// 使えるかどうかも `RepositoryWindow.validateToolbarItem` で決める。
final class MainToolbar: NSObject, NSToolbarDelegate {
    /// 並びを変えたら名前を変える（保存した並びに新しい項目が出てこないため）。前の名前の並びは引き継ぐ。
    let toolbar = MainToolbar.migrateConfiguration()
    /// 窓の AI の欄（右の列の上に、会話の名前・履歴・新しい会話を出す）。
    weak var assistantDock: AssistantDock?
    private let assistantTitleItem = NSToolbarItem(itemIdentifier: .assistantTitle)
    private let assistantTitleLabel = NSTextField(labelWithString: "AI")
    private let assistantHistoryItem = NSMenuToolbarItem(itemIdentifier: .assistantHistory)
    private let assistantNewItem = NSToolbarItem(itemIdentifier: .assistantNew)
    /// 右の列が見えているか（見えている間だけ、列の上の項目を出す）。
    private var assistantShown = false
    private let repositoryItem = NSToolbarItem(itemIdentifier: .repository)
    private let repositoryButton = NSButton()
    private let branchItem = NSToolbarItem(itemIdentifier: .branch)
    /// 今のブランチの名前を出すボタン（ラベルにすると、名前の長さでツールバーの並びがずれるため、幅を決める）。
    private let branchButton = NSButton()
    private let searchItem = NSSearchToolbarItem(itemIdentifier: .search)
    /// 検索欄で ⏎ を押した（History を探す）。
    var onSearch: ((String) -> Void)?
    /// 検索欄で ⇧↩: 欄の問い合わせと、前の一致へ（-1）。
    var onSearchStep: ((String, Int) -> Void)?
    private let undoItem = NSToolbarItem(itemIdentifier: .undo)
    /// Pull・Push は ▾ で選ばせず、押すと確認のシート（取り込み方もそこで選ぶ）。
    private let pushItem = NSToolbarItem(itemIdentifier: .push)
    private let pullItem = NSToolbarItem(itemIdentifier: .pull)
    private let activityItem = NSToolbarItem(itemIdentifier: .activity)
    private let spinner = NSProgressIndicator()
    /// 同じリポジトリの File History・Blame のタブに付けた、同じ並びのツールバー（中身をこちらに合わせ続ける）。
    private let mirrors = NSHashTable<MainToolbar>.weakObjects()

    /// File History・Blame のタブに付ける、同じ並びと中身のツールバー。タブを切り替えても、上の並びと中身の大きさが
    /// 変わらない。こちらを変えると、同じように変わる。
    func mirror() -> MainToolbar {
        let other = MainToolbar()
        other.repositoryButton.title = repositoryButton.title
        other.repositoryButton.isEnabled = repositoryButton.isEnabled
        other.repositoryItem.toolTip = repositoryItem.toolTip
        other.branchButton.title = branchButton.title
        other.branchButton.isEnabled = branchButton.isEnabled
        other.branchItem.toolTip = branchItem.toolTip
        other.undoItem.toolTip = undoItem.toolTip
        for (mine, theirs) in [(pushItem, other.pushItem), (pullItem, other.pullItem)] {
            theirs.label = mine.label
            theirs.toolTip = mine.toolTip
            if let image = mine.image { theirs.image = image }
            if #available(macOS 26.0, *) { theirs.badge = mine.badge }
        }
        other.searchItem.searchField.stringValue = searchItem.searchField.stringValue
        mirrors.add(other)
        return other
    }

    /// ツールバーの区切りが追いかける、窓の外側の分割（ツールバーを付ける前に入れる）。AppKit の区切り
    /// （`.sidebarTrackingSeparator`）はサイドバーとして置いた区画しか追わないので、窓の後ろを透かすとき（サイドバーが
    /// ふつうの項目のとき）はサイドバーを広げてもその場に残る。自前の区切り（`.sidebarSeparator`）でこの境目を追う。
    var trackedSplitView: NSSplitView?

    /// 前の並び（AppKit の「Sidebar」と区切りを使っていた `main.v6`）を、自前のものに替えて引き継ぐ。
    private static func migrateConfiguration() -> NSToolbar {
        let defaults = UserDefaults.standard
        migrateV6()
        // v8: 右の列の上の区切りと項目（会話の名前・履歴・新しい会話）を、保存した並びの最後に足す。
        let v7 = "NSToolbar Configuration main.v7", v8 = "NSToolbar Configuration main.v8"
        if defaults.object(forKey: v8) == nil, var config = defaults.dictionary(forKey: v7) {
            if var ids = config["TB Item Identifiers"] as? [String] {
                // AI の開け閉め（0.3.4 で検索欄の前に足した）は、Xcode のインスペクタのボタンのように右端へ移す。
                let section: [NSToolbarItem.Identifier] = [.assistantSeparator, .assistantTitle, .assistantHistory, .assistantNew, .assistant]
                ids.removeAll { id in section.contains { $0.rawValue == id } }
                ids += section.map(\.rawValue)
                config["TB Item Identifiers"] = ids
            }
            defaults.set(config, forKey: v8)
        }
        return NSToolbar(identifier: "main.v8")
    }

    /// 前の並び（AppKit の「Sidebar」と区切りを使っていた `main.v6`）を、自前のものに替えて `main.v7` に引き継ぐ。
    private static func migrateV6() {
        let defaults = UserDefaults.standard
        let old = "NSToolbar Configuration main.v6", new = "NSToolbar Configuration main.v7"
        if defaults.object(forKey: new) == nil, var config = defaults.dictionary(forKey: old) {
            if let ids = config["TB Item Identifiers"] as? [String] {
                let replaced: [String: String] = [
                    NSToolbarItem.Identifier.toggleSidebar.rawValue: NSToolbarItem.Identifier.sidebar.rawValue,
                    NSToolbarItem.Identifier.sidebarTrackingSeparator.rawValue: NSToolbarItem.Identifier.sidebarSeparator.rawValue,
                ]
                config["TB Item Identifiers"] = ids.map { replaced[$0] ?? $0 }
            }
            defaults.set(config, forKey: new)
        }
    }

    override init() {
        super.init()
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        setUndo(nil)
        // Activity: 操作を実行している間は回る。押すと Activity の画面。
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let button = NSButton(
            image: AppIcons.image("activity", size: MainToolbar.iconSize, label: "Activity")!,
            target: nil, action: #selector(AppDelegate.showActivity(_:)))
        button.bezelStyle = .texturedRounded
        button.isBordered = false
        let stack = NSStackView(views: [spinner, button])
        stack.spacing = 2
        activityItem.view = stack
        activityItem.label = "Activity"
        activityItem.paletteLabel = "Activity"
        activityItem.toolTip = L("Git and commands run, the operation log, and UI speed (⌥⌘A)")
        NotificationCenter.default.addObserver(
            self, selector: #selector(runningChanged), name: .runningOperationsChanged, object: nil)
        // 今のリポジトリ。押すとリポジトリの一覧を出し、選んだものにこのタブを切り替える。
        repositoryButton.bezelStyle = .texturedRounded
        repositoryButton.image = AppIcons.image(symbol: "chevron.down", label: L("Switch Repository"))?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        repositoryButton.imagePosition = .imageTrailing
        repositoryButton.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
        repositoryButton.action = #selector(RepositoryWindow.showRepositoryList(_:))
        // 幅は決めておく（タブを切り替えても、名前の長さで後ろのボタンや検索欄の位置が変わらないように）。長い名前は
        // 途中を省き、全体はツールチップに出す。
        repositoryButton.lineBreakMode = .byTruncatingMiddle
        repositoryButton.translatesAutoresizingMaskIntoConstraints = false
        repositoryButton.widthAnchor.constraint(equalToConstant: 200).isActive = true
        repositoryItem.view = repositoryButton
        repositoryItem.label = "Repository"
        repositoryItem.paletteLabel = "Repository"
        repositoryItem.toolTip = L("Switch Repository")
        // 今のブランチ。押すとブランチの切り替え（⌘⇧B）。名前の変更・上流は Repository メニュー。
        branchButton.bezelStyle = .texturedRounded
        branchButton.image = AppIcons.image("branch", label: "Branch")
        branchButton.imagePosition = .imageLeading
        branchButton.lineBreakMode = .byTruncatingMiddle
        branchButton.action = #selector(RepositoryWindow.switchBranch(_:))
        branchButton.translatesAutoresizingMaskIntoConstraints = false
        branchButton.widthAnchor.constraint(equalToConstant: 150).isActive = true
        branchItem.view = branchButton
        branchItem.label = "Branch"
        branchItem.paletteLabel = "Branch"
        branchItem.toolTip = L("Switch Branch (⌘⇧B)")
        // History の検索。▾ で、作者・コミッター・コミットの ID・件名・メッセージ・パス・内容・日時で探す書き方を入れる。
        let field = searchItem.searchField
        field.placeholderString = L("Search History")
        field.sendsWholeSearchString = true
        field.target = self
        field.action = #selector(searchSubmitted)
        let scopes = NSMenu(title: L("Search"))
        for (title, prefix) in [(L("Search by Author (author:)"), "author:"), (L("Search by Committer (committer:)"), "committer:"), (L("Search by Commit ID (commit:)"), "commit:"), (L("Search by Subject (subject:)"), "subject:"), (L("Search by Message (message:)"), "message:"), (L("Search by Path (path:)"), "path:"), (L("Search by Contents (contents:)"), "contents:"), (L("Committed After (after:)"), "after:"), (L("Committed Before (before:)"), "before:")] {
            let item = NSMenuItem(title: title, action: #selector(insertSearchPrefix(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = prefix
            scopes.addItem(item)
        }
        field.searchMenuTemplate = scopes
        searchItem.label = L("Search")
        searchItem.paletteLabel = L("Search")
    }

    /// 今のリポジトリの名前を出す。
    /// `worktree` は書き込む先の worktree（開いたものでなければ）。名前に ✎ で添える。
    func setRepository(_ name: String, worktree: String? = nil) {
        repositoryButton.title = worktree.map { "\(name) ✎ \($0)" } ?? name
        repositoryItem.toolTip = worktree.map { L("%@ — editing the worktree %@. Click to switch repository", name, $0) }
            ?? L("%@ — click to switch repository", name)
        for m in mirrors.allObjects { m.setRepository(name, worktree: worktree) }
    }

    /// リポジトリを開いていないタブ（リポジトリのページ）: 名前の代わりに案内を出し、押せなくする。
    func showNoRepository() {
        showUnopened(L("Choose a Repository"))
    }

    /// まだ開けていないリポジトリのタブ（つないでいる途中・つなげなかった）: `name` を出し、押せなくする。
    func showUnopened(_ name: String) {
        repositoryButton.title = name
        repositoryButton.isEnabled = false
        repositoryItem.toolTip = nil
        branchButton.title = "—"
        branchButton.isEnabled = false
    }

    /// リポジトリの一覧を出す位置（ツールバーにあれば、リポジトリ名のボタン）。
    var repositoryAnchor: NSView? { repositoryButton.window == nil ? nil : repositoryButton }

    /// 今のブランチを出す（detached なら短い ID）。
    func setBranch(_ name: String?) {
        branchButton.title = name ?? "detached"
        branchItem.toolTip = L("%@ — click to switch branch (⌘⇧B)", name ?? "detached HEAD")
        for m in mirrors.allObjects { m.setBranch(name) }
    }

    /// History の検索欄の中身と揃える。
    func setSearch(_ query: String?) {
        let field = searchItem.searchField
        if field.currentEditor() == nil { field.stringValue = query ?? "" }
        for m in mirrors.allObjects { m.setSearch(query) }
    }

    /// ⌘⇧F: 検索欄に移る。
    func focusSearch() {
        searchItem.beginSearchInteraction()
    }

    @objc private func searchSubmitted() {
        // ⇧↩ は前の一致へ（↩ は、同じ問い合わせなら次の一致へ）。ツールバーの検索欄はキーを横取りできないので、
        // 押されたときの修飾キーで見分ける。
        let query = searchItem.searchField.stringValue.trimmingCharacters(in: .whitespaces)
        if let event = NSApp.currentEvent, event.type == .keyDown, event.modifierFlags.contains(.shift) {
            onSearchStep?(query, -1)
            return
        }
        onSearch?(query)
    }

    @objc private func insertSearchPrefix(_ sender: NSMenuItem) {
        guard let prefix = sender.representedObject as? String else { return }
        let field = searchItem.searchField
        let current = field.stringValue.trimmingCharacters(in: .whitespaces)
        field.stringValue = current.isEmpty ? prefix : "\(current) \(prefix)"
        field.window?.makeFirstResponder(field)
        field.currentEditor()?.moveToEndOfDocument(nil)
    }

    @objc private func runningChanged() {
        if RunningOperations.count > 0 {
            spinner.startAnimation(nil)
            activityItem.toolTip = L("%ld operations running (click for Activity)", RunningOperations.count)
        } else {
            spinner.stopAnimation(nil)
            activityItem.toolTip = L("Git and commands run, the operation log, and UI speed (⌥⌘A)")
        }
    }

    func setUndo(_ label: String?) {
        // ラベルの長さでツールバーの幅が変わらないよう、操作の名前はツールチップに出す。
        undoItem.toolTip = label.map { L("Undo: %@ (⌥⌘Z)", $0) } ?? L("Nothing to Undo")
        for m in mirrors.allObjects { m.setUndo(label) }
    }

    /// 今のブランチが上流より先（push できる）・後ろ（pull できる）にあるコミットの数を、ボタンのバッジに出す。
    /// 上流がなければ（`published` が false）、Push は送り先を選んで初めて送る Publish になる。
    /// `hasRemote` が false なら、Publish の先がない（押せず、ツールチップで言う）。
    func setTracking(ahead: Int, behind: Int, published: Bool = true, hasRemote: Bool = true) {
        let push = published ? "Push" : "Publish"
        if #available(macOS 26.0, *) {
            pushItem.label = push
            pushItem.badge = ahead > 0 ? .count(ahead) : nil
            pullItem.badge = behind > 0 ? .count(behind) : nil
        } else {
            // バッジのない macOS では、ラベルに数を添える。
            pushItem.label = ahead > 0 ? "\(push) ↑\(ahead)" : push
            pullItem.label = behind > 0 ? "Pull ↓\(behind)" : "Pull"
        }
        pushItem.image = AppIcons.image(published ? "push" : "publish", size: Self.iconSize, label: push)
        pushItem.toolTip = !published && !hasRemote ? L("No remote to publish to. Add one in Repository > Add Remote….")
            : !published ? L("Publish — choose the remote to create this branch on first (⌃⌘P)")
            : ahead > 0 ? L("%ld commits ahead of upstream (⌃⌘P)", ahead)
            : behind > 0 ? L("Nothing to push. Pull the %ld new commits first.", behind) : L("Nothing to push")
        pullItem.toolTip = behind > 0 ? L("%ld commits behind upstream (⌃⌘L)", behind) : L("Pull (⌃⌘L)")
        for m in mirrors.allObjects { m.setTracking(ahead: ahead, behind: behind, published: published, hasRemote: hasRemote) }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebar, .repositories, .sidebarSeparator, .repository, .branch, .fetch, .pull, .push, .space, .merge, .rebase, .space, .stash, .pop,
         .flexibleSpace, .activity, .refresh, .undo, .search, .more,
         .assistantSeparator, .assistantTitle, .assistantHistory, .assistantNew, .assistant]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebar, .sidebarSeparator, .more, .repositories, .repository, .branch, .search, .fetch, .pull, .push, .merge, .rebase, .stash, .pop, .newBranch, .activity, .refresh, .undo, .assistant, .terminal, .editor, .finder,
         .assistantSeparator, .assistantTitle, .assistantHistory, .assistantNew,
         .space, .flexibleSpace]
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        if id == .activity { return activityItem }
        if id == .branch { return branchItem }
        if id == .repository { return repositoryItem }
        if id == .search { return searchItem }
        if id == .more { return moreItem() }
        if id == .refresh { return refreshItem() }
        if id == .sidebar { return sidebarItem() }

        if id == .assistantTitle {
            assistantTitleLabel.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            assistantTitleLabel.lineBreakMode = .byTruncatingTail
            assistantTitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            assistantTitleLabel.translatesAutoresizingMaskIntoConstraints = false
            assistantTitleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 260).isActive = true
            assistantTitleItem.view = assistantTitleLabel
            assistantTitleItem.label = ""
            assistantTitleItem.paletteLabel = L("Conversation")
            updateAssistantItems()
            return assistantTitleItem
        }
        if id == .assistantHistory {
            let menu = NSMenu()
            menu.delegate = self
            assistantHistoryItem.menu = menu
            assistantHistoryItem.showsIndicator = false
            assistantHistoryItem.image = AppIcons.image(symbol: "clock.arrow.circlepath", label: L("Conversations"))
            assistantHistoryItem.label = L("Conversations")
            assistantHistoryItem.paletteLabel = L("Conversations")
            assistantHistoryItem.toolTip = L("Conversations and Layout")
            updateAssistantItems()
            return assistantHistoryItem
        }
        if id == .assistantNew {
            assistantNewItem.image = AppIcons.image(symbol: "square.and.pencil", label: L("New Conversation"))
            assistantNewItem.label = L("New")
            assistantNewItem.paletteLabel = L("New Conversation")
            assistantNewItem.toolTip = L("New Conversation")
            assistantNewItem.target = self
            assistantNewItem.action = #selector(newAssistantConversation)
            updateAssistantItems()
            return assistantNewItem
        }
        if id == .sidebarSeparator {
            // 窓の外側の分割の最初の境目を追う。分割のない窓（ほかのタブのツールバー）では、動かない区切り。
            return NSTrackingSeparatorToolbarItem(
                identifier: id, splitView: trackedSplitView ?? NSSplitView(), dividerIndex: 0)
        }
        let item: NSToolbarItem, label: String, symbol: String, action: Selector, tip: String
        switch id {
        case .repositories:
            (item, label, symbol, action, tip) = (NSToolbarItem(itemIdentifier: id), "Repositories", "repositories",
                                                  #selector(AppDelegate.showRepositories(_:)), L("Show the Repositories page (⌘⇧R)"))
        case .fetch:
            (item, label, symbol, action, tip) = (NSToolbarItem(itemIdentifier: id), "Fetch", "fetch",
                                                  #selector(RepositoryWindow.fetch(_:)), L("Fetch all remotes (⌃⌘F)"))
        case .pull:
            (item, label, symbol, action, tip) = (pullItem, "Pull", "pull",
                                                  #selector(RepositoryWindow.pull(_:)), L("Pull — review the incoming commits and how to integrate them first (⌃⌘L)"))
        case .push:
            (item, label, symbol, action, tip) = (pushItem, "Push", "push",
                                                  #selector(RepositoryWindow.push(_:)), L("Push — review the commits to send first (⌃⌘P)"))
        case .merge:
            (item, label, symbol, action, tip) = (NSToolbarItem(itemIdentifier: id), "Merge", "merge",
                                                  #selector(RepositoryWindow.mergeIntoCurrent(_:)),
                                                  L("Merge a branch, tag or the selected commit into the current branch (⌥⌘M)"))
        case .rebase:
            (item, label, symbol, action, tip) = (NSToolbarItem(itemIdentifier: id), "Rebase", "rebase",
                                                  #selector(RepositoryWindow.rebaseCurrent(_:)),
                                                  L("Rebase the current branch onto a branch, tag or the selected commit (⌥⌘R)"))
        case .stash:
            (item, label, symbol, action, tip) = (NSToolbarItem(itemIdentifier: id), "Stash", "stash",
                                                  #selector(RepositoryWindow.stashChanges(_:)), L("Stash your uncommitted changes (⌥⌘S)"))
        case .pop:
            (item, label, symbol, action, tip) = (NSToolbarItem(itemIdentifier: id), "Pop", "pop",
                                                  #selector(RepositoryWindow.popStash(_:)), L("Apply the latest stash and remove it (⌥⌘⇧S)"))
        case .newBranch:
            (item, label, symbol, action, tip) = (NSToolbarItem(itemIdentifier: id), "Branch", "new-branch",
                                                  #selector(RepositoryWindow.newBranch(_:)), L("New branch from HEAD (⌥⌘B)"))
        case .undo:
            (item, label, symbol, action, tip) = (undoItem, "Undo", "undo",
                                                  #selector(RepositoryWindow.undoOperation(_:)), undoItem.toolTip ?? "")
        case .terminal:
            (item, label, symbol, action, tip) = (NSToolbarItem(itemIdentifier: id), L("Terminal"), "terminal",
                                                  #selector(RepositoryWindow.openInTerminal(_:)), L("Open in Terminal"))
        case .editor:
            (item, label, symbol, action, tip) = (NSToolbarItem(itemIdentifier: id), L("Editor"), "editor",
                                                  #selector(RepositoryWindow.openInEditor(_:)), ExternalEditor.toolTip)
        case .finder:
            (item, label, symbol, action, tip) = (NSToolbarItem(itemIdentifier: id), "Finder", "sf:folder",
                                                  #selector(RepositoryWindow.revealInFinder(_:)), Titles.showInFinder)
        case .assistant:
            (item, label, symbol, action, tip) = (NSToolbarItem(itemIdentifier: id), "AI", "sf:sparkles",
                                                  #selector(RepositoryWindow.toggleAssistant(_:)), L("Show or hide the AI conversations (⌥⌘0)"))
        default:
            return nil
        }
        if item.label.isEmpty { item.label = label }
        item.paletteLabel = label
        // 共通のアイコン（どの FE でも同じ形）。Finder だけは Finder の印（`sf:`、SF Symbols）のまま。
        item.image = symbol.hasPrefix("sf:")
            ? AppIcons.image(symbol: String(symbol.dropFirst(3)), label: label)
            : AppIcons.image(symbol, size: Self.iconSize, label: label)
        item.action = action
        if item.toolTip == nil { item.toolTip = tip }
        return item
    }
}

extension MainToolbar {
    /// ツールバーのアイコンの大きさ（ポイント）。
    static let iconSize: CGFloat = 18

    /// ≡: メニューバーにしかなかった、たまに使う操作の置き場所（GTK4 のヘッダーバーの ≡ と同じ中身）。ウィンドウの
    /// 中だけで、すべての操作に届くように。
    static let moreCommands: [Command?] = [
        Commands.quickOpen, nil,
        Commands.newWorktree, Commands.pruneWorktrees, nil,
        Commands.createPullRequest, Commands.openOnGitHub, nil,
        Commands.openInTerminal, Commands.openInEditor, Commands.revealInFinder, nil,
        Commands.rebuildHistory, Commands.verifySignaturesAgain, nil,
        Commands.repositorySettings, Commands.activity, Commands.settings,
    ]

    private func moreItem() -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: .more)
        let menu = NSMenu(title: L("More"))
        for command in Self.moreCommands {
            menu.addItem(command.map { $0.menuItem(appTarget: NSApp.delegate) } ?? .separator())
        }
        item.menu = menu
        item.showsIndicator = false
        item.image = AppIcons.image(symbol: "line.3.horizontal", label: L("More"))
        item.label = L("More")
        item.paletteLabel = L("More")
        item.toolTip = L("Worktrees, pull requests, Terminal, Editor and Finder, History, settings")
        return item
    }

    /// Refresh。押せば読み直し、▾ で History を作り直すか、署名を検証し直す。
    /// 「Sidebar」: AppKit のもの（`.toggleSidebar`）と同じ見た目で、窓の外側の分割を開け閉めする。AppKit のものは
    /// 押せるかを自分で決め、窓の後ろを透かすとき（サイドバーがふつうの項目のとき）は「サイドバーがない」と見て押せなく
    /// する。外からは変えられないので、自前の項目を窓（`RepositoryWindow.toggleMainSidebar`）に向ける。
    private func sidebarItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: .sidebar)
        item.label = "Sidebar"
        item.paletteLabel = "Sidebar"
        item.toolTip = L("Show or hide the sidebar")
        item.image = AppIcons.image(symbol: "sidebar.left", label: "Sidebar")
        item.action = #selector(RepositoryWindow.toggleMainSidebar(_:))
        return item
    }

    private func refreshItem() -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: .refresh)
        let menu = NSMenu(title: L("Refresh"))
        menu.addItem(Commands.rebuildHistory.menuItem())
        menu.addItem(Commands.verifySignaturesAgain.menuItem())
        item.menu = menu
        item.showsIndicator = true
        item.image = AppIcons.image("refresh", size: Self.iconSize, label: L("Refresh"))
        item.label = L("Refresh")
        item.paletteLabel = L("Refresh")
        item.action = #selector(RepositoryWindow.refreshRepository(_:))
        item.toolTip = L("Reload History, branches and Working Copy (⌘R)")
        return item
    }
}

extension NSToolbarItem.Identifier {
    /// サイドバーの開け閉め（AppKit の `.toggleSidebar` の代わり）。
    static let sidebar = Self("sidebar")
    /// サイドバーの境目を追う区切り（AppKit の `.sidebarTrackingSeparator` の代わり。`MainToolbar.trackedSplitView`）。
    static let sidebarSeparator = Self("sidebarSeparator")
    static let more = Self("more")
    static let fetch = Self("fetch")
    static let pull = Self("pull")
    static let push = Self("push")
    static let merge = Self("merge")
    static let rebase = Self("rebase")
    static let stash = Self("stash")
    static let pop = Self("pop")
    static let newBranch = Self("newBranch")
    static let refresh = Self("refresh")
    static let undo = Self("undo")
    static let terminal = Self("terminal")
    static let editor = Self("editor")
    static let finder = Self("finder")
    static let assistant = Self("assistant")
    static let assistantSeparator = Self.inspectorTrackingSeparator
    static let assistantTitle = Self("assistantTitle")
    static let assistantHistory = Self("assistantHistory")
    static let assistantNew = Self("assistantNew")
    static let activity = Self("activity")
    static let branch = Self("branch")
    static let repository = Self("repository")
    static let repositories = Self("repositories")
    static let search = Self("search")
}

// MARK: - 右の列の上の項目

extension MainToolbar: NSMenuDelegate {
    /// 右の列が見えている間だけ、列の上の項目（会話の名前・履歴・新しい会話）を出す。
    func setAssistantSection(shown: Bool, title: String) {
        assistantShown = shown
        assistantTitleLabel.stringValue = title
        assistantTitleLabel.toolTip = title
        updateAssistantItems()
    }

    private func updateAssistantItems() {
        for item in [assistantTitleItem, assistantHistoryItem, assistantNewItem] as [NSToolbarItem] {
            // 幅が足りないときは、左のほうの項目を先に ≫ に回し、右の列の上の項目は残す。
            item.visibilityPriority = .high
            if #available(macOS 15.0, *) {
                item.isHidden = !assistantShown
            } else {
                item.isEnabled = assistantShown
                item.view?.isHidden = !assistantShown
            }
        }
    }

    @objc private func newAssistantConversation() { assistantDock?.newConversation() }

    /// 履歴のメニューは、開くたびに今の会話の一覧で作り直す。
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let source = assistantDock?.menu() else { return }
        for item in source.items {
            source.removeItem(item)
            menu.addItem(item)
        }
    }
}
