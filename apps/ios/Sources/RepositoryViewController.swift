import AmonhenKit
import SwiftUI
import UIKit

/// 1 つのリポジトリの窓。広い画面（iPad）では macOS と同じく、左にサイドバー、真ん中に History、
/// 右にコミットの詳細を並べる。狭い画面（iPhone）では History から詳細へ進む 1 列になる。
final class RepositoryViewController: UISplitViewController, UISplitViewControllerDelegate, UIPopoverPresentationControllerDelegate {
    /// ref のメニューの「Current Branch」の節（表示名は訳すので、見つけるのは識別子で）。
    fileprivate static let currentBranchMenu = UIMenu.Identifier("io.github.fukusaka.amonhen.currentBranch")
    let repository: Repository
    private let sidebar: SidebarViewController
    private let history: HistoryViewController
    private let workingCopy: WorkingCopyViewController
    private let stashes: StashesViewController
    private let reflog: ReflogViewController
    /// Activity（macOS の Window > Activity。iOS ではサイドバーのページ）。
    private let activityModel: ActivityModel
    private let activity: UIViewController
    /// 開いている Range Diff（閉じたら nil）。
    private var rangeDiff: RangeDiffViewController?
    private let settings: RepositorySettingsViewController
    private let details = CommitDetailViewController()
    /// 真ん中の列（History と Working Copy を入れ替える）。
    private let middle = UINavigationController()
    /// 右の列（コミットの詳細か、Working Copy のファイルの差分）。
    private let right: UINavigationController
    /// バーのボタン（ブランチの切り替え・Fetch・Pull・Push）。
    private let actions: RepositoryActions
    /// merge・rebase などの途中の帯（途中でなければ隠す）。
    private let banner = SequenceBanner()
    private let location: String
    /// 題に出す、変更のあるファイルの数と、上流より進んでいる・遅れている数（macOS のタブの名前と同じ）。
    private var changeCount = 0
    private var tracking = (ahead: 0, behind: 0)

    /// サイドバーの題と、窓（scene）の題: リポジトリの名前に ●（変更あり）・↑n・↓n。
    private func updateTitle() {
        var title = RepositoryLocation.path(location).split(separator: "/").last.map(String.init) ?? location
        if changeCount > 0 { title += " ●" }
        if tracking.ahead > 0 { title += " ↑\(tracking.ahead)" }
        if tracking.behind > 0 { title += " ↓\(tracking.behind)" }
        sidebar.title = title
        view.window?.windowScene?.title = title
        // 名前を押すと、ほかのリポジトリに切り替える（macOS のツールバーのリポジトリの名前と同じ）。
        sidebar.navigationItem.titleView = switcherButton(title)
        history.navigationItem.titleView = switcherButton(RepositoryLocation.path(location).split(separator: "/").last.map(String.init) ?? location)
    }

    private func switcherButton(_ title: String) -> UIButton {
        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = UIImage(systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 11, weight: .semibold))
        config.imagePlacement = .trailing
        config.imagePadding = 4
        config.baseForegroundColor = .label
        config.titleLineBreakMode = .byTruncatingTail
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer {
            var attributes = $0
            attributes.font = .preferredFont(forTextStyle: .headline)
            return attributes
        }
        let button = UIButton(configuration: config)
        button.showsMenuAsPrimaryAction = true
        button.accessibilityHint = "Switches to another repository"
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.switcherMenu() ?? []) }])
        return button
    }

    /// リポジトリの名前（ツールバーの Repository）。
    var repositoryName: String { RepositoryLocation.path(location).split(separator: "/").last.map(String.init) ?? location }

    /// 名前の切り替えのメニュー（ツールバーの Repository も同じ）。
    var repositorySwitcherMenu: UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] done in done(self?.switcherMenu() ?? []) }])
    }

    /// お気に入り・ブックマーク・最近のリポジトリ（Repositories の画面と同じ並び）と、Repositories の画面に戻る項目。
    private func switcherMenu() -> [UIMenuElement] {
        let store = Bookmarks.shared
        let recent = store.recent.map(\.path).filter { store.bookmark($0) == nil }
        let groups = [store.items.filter(\.favorite).map(\.path), store.items.filter { !$0.favorite }.map(\.path), recent]
        let titles = [L("Favorites"), "Bookmarks", "Recent"]
        var menus: [UIMenuElement] = zip(titles, groups).filter { !$0.1.isEmpty }.map { title, paths in
            UIMenu(title: title, options: .displayInline, children: paths.map { path in
                let action = UIAction(title: store.displayName(path), subtitle: Bookmarks.detail(path),
                                      state: path == location ? .on : .off) { [weak self] _ in
                    guard let self, path != self.location else { return }
                    self.replace(with: path, waiting: L("Opening “%@”…", store.displayName(path)), failure: L("Couldn’t Open"))
                }
                return action
            })
        }
        menus.append(UIAction(title: L("All Repositories…"), image: UIImage(systemName: "square.grid.2x2")) { [weak self] _ in self?.close() })
        if let newWindow = SceneDelegate.newWindowAction { menus.append(newWindow) }
        return menus
    }
    private let close: () -> Void
    /// AI の欄（会話はリポジトリごとに残す）。
    private(set) lazy var assistant = AssistantDock(host: self, repository: repository, location: location)

    init(repository: Repository, location: String, connected: TimeInterval, close: @escaping () -> Void) {
        self.repository = repository
        self.location = location
        self.close = close
        // 開いているリポジトリを覚え、次の起動で開き直す（macOS の窓・タブの復元。閉じると忘れる）。
        UserDefaults.standard.set(location, forKey: "openLocation")
        sidebar = SidebarViewController(close: close)
        history = HistoryViewController(repository: repository, location: location, connected: connected)
        workingCopy = WorkingCopyViewController(repository: repository, location: location)
        stashes = StashesViewController(repository: repository)
        reflog = ReflogViewController(repository: repository)
        activityModel = ActivityModel(repository: repository, host: URL(string: location)?.host, location: location)
        activity = UIHostingController(rootView: ActivityView(model: activityModel))
        activity.title = "Activity"
        settings = RepositorySettingsViewController(repository: repository, host: URL(string: location)?.host, location: location)
        sidebar.signatureHost = URL(string: location)?.host ?? ""
        right = UINavigationController(rootViewController: details)
        actions = RepositoryActions(repository: repository)
        super.init(style: .tripleColumn)
        details.repository = repository
        preferredDisplayMode = .twoBesideSecondary
        preferredSplitBehavior = .tile
        preferredPrimaryColumnWidth = 240
        minimumSupplementaryColumnWidth = 460
        maximumSupplementaryColumnWidth = 900
        preferredSupplementaryColumnWidthFraction = 0.5
        setViewController(sidebar, for: .primary)
        middle.setViewControllers([history], animated: false)
        setViewController(middle, for: .supplementary)
        setViewController(right, for: .secondary)
        delegate = self
        updateTitle()
        history.onLoaded = { [weak self] refs in
            // 開いて初めて読めたときに commit-graph を最新にする（後は fetch・pull の後。macOS と同じ）。
            if self?.commitGraphChecked == false {
                self?.commitGraphChecked = true
                self?.actions.updateCommitGraph()
            }
            self?.loadForm()
            self?.loadWorktrees()
            self?.loadGitHub()
            self?.sidebar.show(refs: refs)
            self?.stashes.show(refs: refs)
            self?.reflog.reload()
        }
        stashes.onOpen = { [weak self] stash in
            guard let self else { return }
            details.show(commit: stash, stash: true)
            showRight(details)
        }
        reflog.onOpen = { [weak self] commit in
            guard let self else { return }
            details.show(commit: commit)
            showRight(details)
        }
        reflog.onShowInHistory = { [weak self] commit in
            self?.showMiddle(.history)
            self?.history.select(commit: commit)
        }
        history.onSelect = { [weak self] commit in self?.select(commit) }
        sidebar.onSelect = { [weak self] target in
            self?.showMiddle(.history)
            self?.history.select(commit: target)
        }
        sidebar.onWorkspace = { [weak self] page in self?.showMiddle(page) }
        sidebar.history = history
        actions.historyScopeMenu = { [weak history] in history?.scopeMenu() ?? [] }
        actions.historyFoldMenu = { [weak history] in history?.foldMenu() ?? [] }
        actions.selectedCommit = { [weak self] in
            guard let self, middle.viewControllers.first === history else { return nil }
            return history.selectedCommit
        }
        sidebar.onConflicts = { [weak self] in
            self?.showMiddle(.workingCopy)
            self?.workingCopy.selectFirstConflict()
        }
        workingCopy.onOpen = { [weak self] page in self?.showRight(page) }
        // コミットのメッセージの #123 の候補: 開いている PR と Issue（番号の大きい順）。5 分は覚えておく（macOS と同じ）。
        let issues = IssueCache()
        workingCopy.issueCandidates = { [weak actions, repository] in
            let target = DispatchQueue.main.sync { actions?.gitHub?.target }
            guard let target else { return [] }
            return issues.items {
                let open = (try? GitHub.issues(target.repo, in: repository)) ?? []
                let pulls = (try? GitHub.pullRequests(target, in: repository))?.map { (number: $0.number, title: "PR: " + $0.title) } ?? []
                return (open + pulls).sorted { $0.number > $1.number }
            }
        }
        settings.onOpen = { [weak self] page in self?.showRight(page) }
        settings.model.onChanged = { [weak self] in
            self?.history.reload()
            self?.actions.refresh()
        }
        workingCopy.onRefresh = { [weak self] page in self?.replaceRight(page) }
        workingCopy.onShowFolders = { [weak self] in
            guard let self else { return }
            showMiddle(.settings)
            showRight(settings.page(.fetching))
        }
        actions.onTracking = { [weak self] ahead, behind in
            self?.tracking = (ahead, behind)
            self?.updateTitle()
        }
        workingCopy.onChange = { [weak self] committed, count in
            self?.sidebar.show(changes: count)
            if !committed {
                self?.changeCount = count
                self?.updateTitle()
            }
            self?.sidebar.show(conflicts: self?.workingCopy.conflictCount ?? 0)
            // stage してコンフリクトを解いたかもしれない（帯の中身を変える）。
            if !committed { self?.actions.refreshSequence() }
            if committed {
                self?.history.reload()
                self?.actions.refresh()
            }
        }
        actions.host = self
        actions.settings = settings.model
        actions.repositoryPath = RepositoryLocation.path(location)
        actions.location = location
        actions.onOpenWorktree = { [weak self] path in self?.openWorktree(path) }
        actions.onOpenRepository = { [weak self] path in self?.openWorktree(path, failure: "Couldn’t Open the Repository") }
        actions.onOpenInNewWindow = { [weak self] path in
            if let target = self?.location(of: path) { SceneDelegate.openInNewWindow(target) }
        }
        // AI の欄（右の列・浮くカード・シート）。ボタンはバーの右端、⌥⌘0 でも開け閉めする。
        Assistant.register(repository, location: location)
        actions.onShowAssistant = { [weak self] in self?.assistant.toggle() }
        assistant.attachmentSources = { [weak self] in
            guard let self else { return [] }
            var sources: [AssistantAttachmentSource] = []
            if let commit = details.assistantAttachment() { sources.append(commit) }
            if let changes = workingCopy.assistantAttachment() { sources.append(changes) }
            return sources
        }
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _) in self.assistant.relayout() }
        actions.install(on: history.navigationItem)
        actions.install(on: workingCopy.navigationItem)
        actions.install(on: stashes.navigationItem)
        actions.install(on: reflog.navigationItem)
        stashes.actions = actions
        workingCopy.actions = actions
        let tools = FileToolHost(
            showInHistory: { [weak self] id in
                self?.showMiddle(.history)
                self?.history.select(commit: id)
            },
            openCommit: { [weak self] id in
                guard let self else { return }
                let page = CommitDetailViewController()
                page.repository = repository
                page.fileTools = details.fileTools
                page.show(commit: id)
                right.pushViewController(page, animated: true)
                show(.secondary)
            },
            restore: { [weak self] path, paths, rev, before in self?.actions.restore(path, paths: paths, rev: rev, before: before) },
            push: { [weak self] page in
                guard let self else { return }
                right.pushViewController(page, animated: true)
                show(.secondary)
            })
        details.fileTools = tools
        actions.onShowWorkingCopy = { [weak self] in self?.showMiddle(.workingCopy) }
        // Range Diff は macOS と同じく真ん中の画面にし、開いている間はサイドバーに行を出す。コミットと差分の差分は右の列に。
        actions.onRangeDiff = { [weak self] ranges, branch in
            guard let self else { return }
            let page = rangeDiff ?? RangeDiffViewController(repository: repository)
            if rangeDiff == nil {
                rangeDiff = page
                page.openCommit = { [weak self] id in
                    guard let self else { return }
                    let detail = CommitDetailViewController()
                    detail.repository = repository
                    detail.fileTools = details.fileTools
                    detail.show(commit: id)
                    showRight(detail)
                }
                page.openPage = { [weak self] page in self?.showRight(page) }
                page.onClose = { [weak self] in self?.closeRangeDiff() }
            }
            if let ranges { page.open(ranges: ranges) } else { page.open(previousOf: branch) }
            sidebar.setRangeDiffShown(true)
            showMiddle(.rangeDiff)
        }
        actions.onGoToHead = { [weak self] in
            self?.showMiddle(.history)
            self?.history.selectHead()
        }
        // 詳細の親・子: History のその行へ（1 列のときは詳細がそのコミットに替わる）。
        details.onGoTo = { [weak self] id in self?.history.select(commit: id) }
        // 行の右端の CI の印を押したら、そのコミットのチェックの一覧を吹き出しで（macOS と同じ）。
        history.onShowChecks = { [weak self] id, ci, view in
            guard let self, let gitHub = actions.gitHub else { return }
            let sha = id.map { String(format: "%02x", $0) }.joined()
            presentChecks(status: ci, sha: sha, repo: gitHub.repo, from: view, on: history)
        }
        // 複数のコミットのまとめた差分は右の列に。コミットの行はそのコミットだけの詳細へ。
        history.onShowSelection = { [weak self] page in
            page.onSelectCommit = { [weak self] id in
                guard let self else { return }
                let detail = CommitDetailViewController()
                detail.repository = repository
                detail.fileTools = details.fileTools
                detail.show(commit: id)
                right.pushViewController(detail, animated: true)
            }
            self?.showRight(page)
        }
        workingCopy.fileTools = tools
        reflog.actions = actions
        activityModel.onSelect = { [weak self] record in
            guard let self else { return }
            let page = UIHostingController(rootView: ActivityRecordView(record: record, host: activityModel.host))
            page.title = "Operation"
            showRight(page)
        }
        activityModel.onUndo = { [weak self] count in
            guard let self, let first = activityModel.undoEntries.first else { return }
            actions.undo(count: count, label: first.label)
        }
        sidebar.actions = actions
        sidebar.onShowChecks = { [weak self] ci, sha, repo, view in
            guard let self else { return }
            presentChecks(status: ci, sha: sha, repo: repo, from: view, on: sidebar)
        }
        actions.onReloadGitHub = { [weak self] in
            self?.gitHubLoadedAt = nil
            self?.loadGitHub()
        }
        history.actions = actions
        actions.onChanged = { [weak self] in
            self?.history.reload()
            self?.workingCopy.reload()
        }
        actions.onSequence = { [weak self] sequence, conflicts, withoutMarkers in
            self?.showSequence(sequence, conflicts: conflicts, withoutMarkers: withoutMarkers)
        }
        actions.onRefresh = { [weak self] in self?.refreshAll() }
        history.onRefresh = { [weak self] in self?.refreshAll() }
        actions.onRebuildHistory = { [weak self] in
            self?.history.rebuild { error in
                if let error { self?.actions.inform(L("Couldn’t Rebuild History"), "\(error)") }
            }
        }
        actions.onVerifySignaturesAgain = { [weak self] in
            guard let self else { return }
            // コアと画面が覚えていた検証の結果を捨て、見えているものを検証し直す（macOS と同じ。SSH 先で鍵を
            // 足したり替えたりしても知らせは来ないので、手で）。
            repository.forgetSignatures()
            history.forgetSignatures()
            sidebar.forgetSignatures()
        }
        banner.onWorkingCopy = { [weak self] in self?.showMiddle(.workingCopy) }
        banner.onContinue = { [weak self] in self?.actions.continueSequence() }
        banner.onSkip = { [weak self] in self?.actions.skipStep() }
        banner.onRetryThreeWay = { [weak self] in self?.actions.retryThreeWay() }
        banner.onAbort = { [weak self] in self?.actions.abortSequence() }
        banner.onMarkResolved = { [weak self] paths in self?.actions.markResolved(paths) }
        banner.onReconnect = { [weak self] in self?.reconnect() }
        watchConnection()
        actions.refresh()
        scheduleAutoFetch()
        NotificationCenter.default.addObserver(forName: AutoFetch.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleAutoFetch() }
        }
        // 変更の数をサイドバーに出すため、最初に一度読む。
        workingCopy.loadViewIfNeeded()
        // SSH 先のエンジンが知らせるリポジトリの変化（端末・ほかのアプリでの操作）で読み直す（macOS と同じ）。
        watch = try? RepositoryWatch(repository: repository) { [weak self] changes in
            DispatchQueue.main.async { self?.repositoryDidChange(changes) }
        }
    }

    private var watch: RepositoryWatch?

    /// 外でリポジトリが変わった: ref・設定なら History・サイドバー・バー（途中の操作の帯も）を、index・作業ツリー
    /// なら Working Copy と帯を読み直す。
    private func repositoryDidChange(_ changes: AmonhenKit.Changes) {
        let names = [(AmonhenKit.Changes.refs, "ref"), (.index, "index"), (.worktree, L("working tree")), (.config, L("config"))]
            .filter { changes.contains($0.0) }.map(\.1)
        let reloads = !changes.isDisjoint(with: [.refs, .config]) ? "History, sidebar and Working Copy" : "Working Copy"
        EventLog.add(repo: location, "Changed: \(names.joined(separator: ", ")) → reload \(reloads)")
        if !changes.isDisjoint(with: [.refs, .config]) {
            refreshAll()
            if changes.contains(.config) { settings.model.load() }
        } else if !changes.isDisjoint(with: [.index, .worktree]) {
            workingCopy.reload()
            actions.refreshSequence()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var autoFetchTimer: Timer?
    private var connectionTimer: Timer?

    /// SSH 先とのつながりが切れたら、窓の下の帯に出す（macOS のツールバーの下の帯）。数を読むだけで通信はしない。
    /// 切れるのは、SSH 先が落ちた・ネットワークが変わった・裏に回っている間に切られたとき。
    private func watchConnection() {
        connectionTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                switch self.repository.connectionState {
                case .local: timer.invalidate()
                case .connected: break
                case let .closed(reason):
                    timer.invalidate()
                    self.autoFetchTimer?.invalidate()
                    EventLog.add(repo: self.location, "Disconnected: \(reason)")
                    // コアの理由と同じ `user@host`（同じ見出しで始まれば 2 行目に繰り返さない）。
                    let url = URL(string: self.location)
                    let host = url?.host.map { host in url?.user.map { "\($0)@\(host)" } ?? host } ?? self.location
                    self.banner.showDisconnected(host: host, reason: reason)
                    self.banner.isHidden = false
                    self.view.bringSubviewToFront(self.banner)
                    self.fitBanner()
                }
            }
        }
    }

    /// Reconnect: 同じ場所を開き直し、この画面と替える。
    private func reconnect() {
        replace(with: location, waiting: "Reconnecting…", failure: "Couldn’t Reconnect")
    }

    /// Settings の「Fetch automatically」の間隔で、開いている間 fetch する（macOS と同じ。アプリが裏にある間は
    /// タイマーが止まる）。閉じたリポジトリのタイマーは、次に鳴ったときに止める。
    private func scheduleAutoFetch() {
        autoFetchTimer?.invalidate()
        autoFetchTimer = nil
        let minutes = AutoFetch.minutes
        guard minutes > 0 else { return }
        autoFetchTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.view.window != nil else { return timer.invalidate() }
                EventLog.add(repo: self.location, L("Automatic fetch"))
                self.actions.autoFetch()
            }
        }
    }

    /// Refresh（History を下に引く・Fetch の長押し）: History・サイドバー・Working Copy・バーを読み直す。
    private func refreshAll() {
        history.reload()
        workingCopy.reload()
        actions.refresh()
    }

    /// リポジトリの形を読み直してサイドバーに出す（shallow の境界は fetch で、partial clone と sparse checkout は
    /// 設定で変わる。どれも History を読み直すので、そのたびに読む）。
    private func loadForm() {
        DispatchQueue.global(qos: .utility).async { [repository] in
            let form = try? repository.info(["op": "repositoryForm"], as: RepositoryShape.self)
            DispatchQueue.main.async { [weak self] in
                self?.sidebar.show(form: form)
                self?.workingCopy.setSparse(form?.sparse)
            }
        }
    }

    /// worktree の一覧と変更の数を読み直してサイドバーに出す（History を読み直すたびに）。
    private func loadWorktrees() {
        DispatchQueue.global(qos: .utility).async { [repository] in
            let read = RepositoryActions.readWorktrees(repository)
            DispatchQueue.main.async { [weak self] in
                guard let self, let read else { return }
                actions.worktrees = read.list
                sidebar.show(worktrees: read.list, changes: read.changes)
                // History に、各 worktree の HEAD の札（✎ は開いているもの、数は変更のあるファイル）。
                history.show(worktreeHeads: read.list.count < 2 ? [] : read.list.compactMap { w in
                    guard let hex = w.head, let head = Data(hex: hex) else { return nil }
                    let changes = read.changes[w.path] ?? 0
                    return (head, "\(w.mark) \(w.name)" + (changes > 0 ? " · \(changes)" : ""), w.current)
                })
            }
        }
    }

    /// 開いてから commit-graph を最新にしたか。
    private var commitGraphChecked = false
    /// 前に GitHub を読んだとき（History を読み直すたびに読むが、30 秒は読み直さない。macOS と同じ）。
    private var gitHubLoadedAt: Date?
    /// GitHub のアバターの URL を読んだか（Settings の Read avatar URLs only once なら 2 回目から読まない）。
    private var gitHubAvatarsRead = false
    private var gitHubObserver: NSObjectProtocol?

    /// Settings の GitHub を変えたら読み直す（切ったものは消す）。
    private func observeGitHubSettings() {
        guard gitHubObserver == nil else { return }
        gitHubObserver = NotificationCenter.default.addObserver(forName: AppSettings.gitHubChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !AppSettings.gitHubCIStatus { self.history.ciStatus = [:] }
                if !AppSettings.gitHubAvatars { Avatars.shared.dropGitHub() }
                self.gitHubAvatarsRead = false
                self.gitHubLoadedAt = nil
                self.loadGitHub()
            }
        }
    }

    /// origin が GitHub なら、SSH 先の gh で開いているプルリクエストを読んでサイドバーに出す。gh がなければ出さない。
    private func loadGitHub() {
        observeGitHubSettings()
        if let at = gitHubLoadedAt, Date().timeIntervalSince(at) < 30 { return }
        gitHubLoadedAt = Date()
        let options = StatusOptions(
            ci: AppSettings.gitHubCIStatus,
            avatars: AppSettings.gitHubAvatars && !(AppSettings.gitHubAvatarsOnce && gitHubAvatarsRead),
            defaultBranch: AppSettings.gitHubCIDefaultBranch, count: AppSettings.gitHubCICommits)
        DispatchQueue.global(qos: .utility).async { [repository] in
            var target: PullRequestTarget?
            var list: [PullRequest]?
            var merged: [MergedPullRequest]?
            var link = GitHub.link(of: repository)
            if let gitHub = link?.repo {
                target = try? GitHub.target(gitHub, in: repository)
                link?.target = target
                list = target.flatMap { try? GitHub.pullRequests($0, in: repository) }
                merged = target.flatMap { try? GitHub.mergedPullRequests($0, in: repository) }
            }
            let statuses = target == nil ? nil : link.flatMap { Self.commitStatuses($0, options, in: repository) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // gh で読めないときは GitHub の操作を出さない（macOS と同じ）。
                actions.gitHub = target == nil ? nil : link
                // 読めなかったときは、前の一覧のまま（gh がない・GitHub でないなら空）。
                guard list != nil || target == nil else { return }
                sidebar.show(pullRequests: list ?? [], target: target)
                // マージされたものが変わったら、ブランチの分け方を読み直して印を出す。
                if let merged { sidebar.show(mergedPullRequests: merged) } else if target == nil { sidebar.show(mergedPullRequests: []) }
                if let statuses {
                    if options.ci { history.ciStatus = statuses.ci }
                    if options.avatars {
                        gitHubAvatarsRead = true
                        Avatars.shared.useGitHub(statuses.avatars)
                    }
                } else if target == nil {
                    history.ciStatus = [:]
                }
            }
        }
    }

    /// 吹き出しは iPhone でも吹き出しのまま（シートにしない）。
    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }

    /// コミットのチェックの一覧の吹き出し（History の CI の印・プルリクエストの Show Checks）。
    func presentChecks(status: PullRequest.CI, sha: String, repo: GitHubRepository, from view: UIView, on host: UIViewController) {
        let repository = repository
        let controller = UIHostingController(rootView: CIChecksView(status: status, sha: sha, repo: repo) {
            try GitHub.commitChecks(repo, sha: sha, in: repository)
        })
        controller.sizingOptions = .preferredContentSize
        controller.modalPresentationStyle = .popover
        controller.popoverPresentationController?.sourceView = view
        controller.popoverPresentationController?.delegate = self
        controller.popoverPresentationController?.permittedArrowDirections = [.up, .down]
        host.present(controller, animated: true)
    }

    /// 今のブランチと既定のブランチの、直近のコミットの CI の状態（History の行の印）と作者のアバター（macOS と同じ。
    /// 裏のスレッドで呼ぶ）。読み始めるのは GitHub の先と、手元の先・その上流の先（手元が遅れていても History に
    /// 出ている行に、進んでいても push した分に印が付く）。
    /// GitHub から読むもの（Settings の GitHub）。
    private struct StatusOptions: Sendable {
        let ci: Bool
        let avatars: Bool
        let defaultBranch: Bool
        let count: Int
    }

    nonisolated private static func commitStatuses(_ link: GitHubLink, _ options: StatusOptions, in repository: Repository)
        -> (ci: [Data: PullRequest.CI], avatars: [String: URL])? {
        guard options.ci || options.avatars, let refs = try? repository.loadRefs() else { return nil }
        let defaultBranch = options.defaultBranch ? GitHub.defaultBranch(link.repo, in: repository) : nil
        let branches = Array(Set([refs.headBranch, defaultBranch].compactMap { $0 })).sorted()
        func target(_ kind: RefKind, _ name: String) -> Data? { refs.items.first { $0.kind == kind && $0.name == name }?.target }
        var tips: [Data] = []
        for branch in branches {
            let local = refs.items.first { $0.kind == .local && $0.name == branch }
            let upstream = local.flatMap { $0.gone ? nil : $0.detail } ?? "\(link.remote)/\(branch)"
            tips += [local?.target, target(.remote, upstream)].compactMap { $0 }
        }
        var seen = Set<Data>()
        let hexes = tips.filter { seen.insert($0).inserted }.map { $0.map { String(format: "%02x", $0) }.joined() }
        guard let read = try? GitHub.commitStatuses(link.repo, branches: branches, tips: hexes, count: options.count,
                                                         ci: options.ci, avatars: options.avatars, in: repository) else { return nil }
        let ci = Dictionary(read.ci.compactMap { key, value in Data(hex: key).map { ($0, value) } }, uniquingKeysWith: { a, _ in a })
        return (ci, read.avatars)
    }

    /// 同じ SSH 先の `path` のリポジトリの場所。
    private func location(of path: String) -> String? {
        let (location, via) = SSHHosts.splitVia(location)
        let rest = location.dropFirst("ssh://".count)
        guard location.hasPrefix("ssh://"), let slash = rest.firstIndex(of: "/") else { return nil }
        return "ssh://" + rest[..<slash] + (path.hasPrefix("/") ? path : "/" + path) + via
    }

    /// 別の worktree をリポジトリとして開き、この画面と替える（閉じると同じく接続の画面に戻る）。macOS は同じ窓の中で
    /// 書き込む先を替えるが、iOS ではその worktree のリポジトリを開き直す。
    private func openWorktree(_ path: String, failure: String = "Couldn’t Open the Worktree") {
        guard let target = location(of: path) else { return }
        let name = path.split(separator: "/").last.map(String.init) ?? path
        replace(with: target, waiting: L("Opening “%@”…", name), failure: failure)
    }

    /// `target` のリポジトリを開き、この画面と替える。
    private func replace(with target: String, waiting title: String, failure: String) {
        let waiting = UIAlertController(title: title, message: nil, preferredStyle: .alert)
        present(waiting, animated: true)
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Session.shared.open(target) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                waiting.dismiss(animated: true) { [self] in
                    switch result {
                    case let .success(opened):
                        guard let window = self.view.window else { return }
                        (window.windowScene?.delegate as? SceneDelegate)?.openLocation = target
                        window.rootViewController = RepositoryViewController(
                            repository: opened, location: target, connected: Date().timeIntervalSince(started), close: self.close)
                    case let .failure(error):
                        self.actions.inform(failure, "\(error)")
                    }
                }
            }
        }
    }

    private lazy var patchDrop = PatchDrop { [weak self] in self?.actions }

    override func viewDidLoad() {
        super.viewDidLoad()
        // パッチのファイルを窓に落とすと Apply Patch…（macOS と同じ）。
        view.addInteraction(UIDropInteraction(delegate: patchDrop))
        banner.isHidden = true
        banner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(banner)
        // 帯は窓の下の端に置き、高さは中身で決まる。中身はそのぶん `additionalSafeAreaInsets` で縮める（帯の
        // 位置は safe area によらないので、互いに決め合わない）。
        NSLayoutConstraint.activate([
            banner.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            banner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            banner.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        // 背景画像を中身の上に薄く重ね、ツールバーに色を敷く（macOS の Settings > Theme）。
        backdrop.frame = view.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(backdrop)
        applyBackdrop()
        backdropObserver = NotificationCenter.default.addObserver(forName: .backdropChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyBackdrop() }
        }
    }

    private let backdrop = BackdropOverlay()
    private var backdropObserver: NSObjectProtocol?

    private func applyBackdrop() {
        // このリポジトリの上書きがあればそれ（macOS のリポジトリの一覧の Window Background…）。
        let (settings, image) = Backdrop.resolved(for: location)
        backdrop.update(settings, image: image)
        view.bringSubviewToFront(backdrop)
        for nav in [sidebar.navigationController, middle, right] { nav?.applyBackdropToolbar(settings) }
    }

    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: nil) { [weak self] _ in self?.fitBanner() }
    }

    // MARK: - メニューバーとキーの届け先

    /// メニューバーの項目とキーは first responder から順に呼び先を探すので、何も選ばれていない（開いた直後、
    /// 文字の欄やシートを閉じた後）と、どれも届かない。そのときはこの画面が受ける（macOS の窓と同じく、
    /// いつも届く）。
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if focusObservers.isEmpty {
            let center = NotificationCenter.default
            let names = [UITextField.textDidEndEditingNotification, UITextView.textDidEndEditingNotification,
                         UIWindow.didBecomeKeyNotification, UIScene.didActivateNotification]
            focusObservers = names.map { name in
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.takeKeysSoon() }
                }
            }
        }
        takeKeysSoon()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        focusObservers.forEach(NotificationCenter.default.removeObserver)
        focusObservers = []
    }

    override func dismiss(animated flag: Bool, completion: (() -> Void)? = nil) {
        super.dismiss(animated: flag) { [weak self] in
            completion?()
            self?.takeKeysSoon()
        }
    }

    private var focusObservers: [any NSObjectProtocol] = []

    /// 次の回で、窓に first responder がなければこの画面がなる（閉じる途中の欄・シートが手放すのを待つ）。
    private func takeKeysSoon() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = view.window, window.isKeyWindow, presentedViewController == nil,
                  UIResponder.current == nil else { return }
            becomeFirstResponder()
        }
    }

    /// 帯の高さだけ中身の safe area を縮める。出し入れと回転のときに測る（配置のたびに測ると、safe area を変える
    /// たびに配置し直して回り続ける）。
    private func fitBanner() {
        let window = view.window?.safeAreaInsets ?? .zero
        banner.windowInsets = window
        // 帯の位置と高さは safe area によらないので、配置してから中身の高さを読める（複数行のラベルは幅が決まら
        // ないと高さを測れない）。
        view.layoutIfNeeded()
        let height = banner.isHidden ? 0 : ceil(banner.content.frame.height)
        if additionalSafeAreaInsets.bottom != height { additionalSafeAreaInsets.bottom = height }
    }

    /// 途中の操作の帯を出す・隠す。
    private func showSequence(_ sequence: SequenceInfo?, conflicts: Int, withoutMarkers: [String]) {
        inSequence = sequence != nil
        sidebar.show(conflicts: conflicts)
        if let sequence { banner.show(sequence, conflicts: conflicts, withoutMarkers: withoutMarkers) }
        banner.isHidden = sequence == nil && !banner.disconnected
        view.bringSubviewToFront(banner)
        fitBanner()
    }

    private func select(_ commit: Data) {
        details.show(commit: commit)
        // 前のコミットのファイルや Working Copy の差分を開いていたら、詳細に戻す。
        showRight(details)
    }

    /// 右の列の中身だけを替える（前には出さない）。たたんだ形（iPhone）では右の列が見えていないので何もしない。
    private func replaceRight(_ page: UIViewController) {
        guard !isCollapsed else { return }
        right.setViewControllers([page], animated: false)
    }

    /// 右の列に `page` だけを置く。1 列のときはそのページへ進む。
    private func showRight(_ page: UIViewController) {
        if right.viewControllers != [page] { right.setViewControllers([page], animated: false) }
        show(.secondary)
    }

    // MARK: - キーボード

    /// iPad のメニューバーの項目の呼び先（`AppDelegate.buildMenu` が、macOS と同じ共有の命令の表 `crates/commands` の
    /// 名前・ショートカット・並びで置く。⌘ を押し続けると iPadOS が一覧を出す）。
    @objc func keyFetch() { actions.fetch() }
    @objc func keyPull() { actions.pull() }
    @objc func keyPush() { actions.push() }
    @objc func keySwitchBranch() { actions.switchBranch() }
    @objc func keyGoToHead() { actions.onGoToHead?() }
    @objc func keyNewBranch() { actions.newBranch() }
    @objc func keyApplyPatch() { actions.chooseAndApplyPatches() }
    @objc func keySaveBundle() { actions.saveBundle(refs: [], names: [], label: "all") }
    @objc func keyFetchBundle() { actions.fetchFromBundle() }
    @objc func keyStash() { actions.stash() }
    @objc func keyPop() { actions.popLatestStash() }
    @objc func keyUndo() { actions.undoWithConfirmation() }
    @objc func keyCustomizeToolbar() { actions.customizeToolbar() }
    @objc func keyMerge() { actions.chooseAndIntegrate(rebase: false) }
    @objc func keyRebase() { actions.chooseAndIntegrate(rebase: true) }
    @objc func keyWorkingCopy() { showMiddle(.workingCopy) }
    @objc func keyHistory() { showMiddle(.history) }
    @objc func keyStashes() { showMiddle(.stashes) }
    @objc func keyReflog() { showMiddle(.reflog) }
    @objc func keyRefresh() { refreshAll() }
    @objc func keyRebuildHistory() { actions.onRebuildHistory?() }
    @objc func keyVerifySignaturesAgain() { actions.onVerifySignaturesAgain?() }
    @objc func keyActivity() { showMiddle(.activity) }
    @objc func keySettings() { showMiddle(.settings) }
    @objc func keyRepositories() { close() }
    @objc func keyNewTag() { actions.newTag(at: "HEAD") }
    @objc func keyWrapLongLines() { DiffWrap.on.toggle() }
    @objc func keyAppSettings() {
        let settings = AppSettingsViewController()
        settings.repository = repository
        settings.repositoryHost = URL(string: location)?.host
        present(UINavigationController(rootViewController: settings), animated: true)
    }
    /// merge・rebase・cherry-pick などの途中か（メニューの Continue・Skip・Abort を押せるか）。
    private var inSequence = false

    @objc func keyForcePush() { actions.push(force: true) }
    @objc func keyNewOrphanBranch() { actions.newOrphanBranch() }
    @objc func keyRenameBranch() {
        guard let branch = actions.currentBranch else { return }
        actions.renameBranch(branch)
    }
    @objc func keyCleanUpBranches() { actions.cleanUpBranches() }
    @objc func keySetUpstream() {
        guard let branch = actions.currentBranch else { return }
        actions.setUpstream(of: branch)
    }
    @objc func keyNewWorktree() { actions.newWorktree() }
    @objc func keyPruneWorktrees() { actions.pruneWorktrees() }
    @objc func keyAddRemote() { actions.editRemote(nil) }
    @objc func keyAddSubmodule() { actions.addSubmodule() }
    @objc func keyUpdateSubmodules() { actions.updateSubmodules([]) }
    @objc func keyAddSubtree() { actions.addSubtree() }
    /// 今のブランチを、最後に書き換える前の版と比べる（macOS の Compare with Previous Version）。
    @objc func keyCompareWithPrevious() { actions.onRangeDiff?(nil, actions.currentBranch) }
    @objc func keyContinue() { actions.continueSequence() }
    @objc func keySkip() { actions.skipStep() }
    @objc func keyAbort() { actions.abortSequence() }
    @objc func keyDeleteIgnoredFiles() { actions.deleteIgnoredFiles() }
    @objc func keyCreatePullRequest() {
        guard let branch = actions.currentBranch else { return }
        actions.createPullRequest(from: branch)
    }
    @objc func keyOpenOnGitHub() { actions.openOnGitHub(branch: actions.currentBranch) }
    @objc func keyTranslateMessage() { details.translateMessage() }
    @objc func keyGoToParent() {
        showMiddle(.history)
        history.goToParent()
    }
    @objc func keyGoToChild() {
        showMiddle(.history)
        history.goToChild()
    }
    /// Commit メニュー（macOS と同じ）。Working Copy を出してから行う。
    @objc func keyCommit() {
        showMiddle(.workingCopy)
        workingCopy.commitFromMenu()
    }
    @objc func keyCommitAndPush() {
        showMiddle(.workingCopy)
        workingCopy.commitFromMenu(thenPush: true)
    }
    @objc func keyStageAll() { workingCopy.stageAllFromMenu() }
    /// History で選んでいるコミットをパッチにする（マージは除く。古い順）。
    @objc func keySavePatch() {
        let hexes = history.menuCommits.filter { !$0.isMerge }.map(\.hex)
        guard !hexes.isEmpty else { return }
        actions.savePatches(hexes.reversed())
    }
    /// History で 1 つ選んでいればそのコミット、なければ HEAD を書き出す（macOS と同じ）。
    @objc func keyExportArchive() {
        let selected = history.menuCommits
        if middle.viewControllers.first === history, selected.count == 1 {
            actions.exportArchive(commit: selected[0].hex, label: String(selected[0].hex.prefix(7)))
        } else {
            actions.exportArchive(commit: "HEAD", label: actions.currentBranch ?? "HEAD")
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(keyContinue), #selector(keySkip), #selector(keyAbort): inSequence
        case #selector(keyRenameBranch), #selector(keyCompareWithPrevious), #selector(keySetUpstream): actions.currentBranch != nil
        case #selector(keyCreatePullRequest): actions.gitHub?.target != nil && actions.currentBranch != nil
        case #selector(keyOpenOnGitHub): actions.gitHub != nil
        case #selector(keyAddSubtree): sidebar.subtreesAvailable
        case #selector(keyTranslateMessage): details.canTranslate
        case #selector(keySavePatch): history.menuCommits.contains { !$0.isMerge }
        case #selector(keyCommit), #selector(keyCommitAndPush): workingCopy.canCommit
        case #selector(keyStageAll): workingCopy.canStageAll
        default: super.canPerformAction(action, withSender: sender)
        }
    }

    /// 左の列（ブランチの一覧）を出す・隠す。
    /// AI の欄を開け閉めする（macOS の View > Show AI、⌥⌘0）。
    @objc func keyShowAssistant() {
        guard AssistSettings.assistant != .none else { return }
        assistant.toggle()
    }

    @objc func keyShowSidebar() {
        let shown = [.twoBesideSecondary, .twoOverSecondary, .twoDisplaceSecondary].contains(displayMode)
        UIView.animate(withDuration: 0.25) { self.preferredDisplayMode = shown ? .oneBesideSecondary : .twoBesideSecondary }
    }
    /// 左の列のブランチの絞り込みに入る（macOS の Filter Branches…）。
    @objc func keyFilterBranches() {
        show(.primary)
        if preferredDisplayMode == .oneBesideSecondary || preferredDisplayMode == .secondaryOnly { preferredDisplayMode = .twoBesideSecondary }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [sidebar] in
            guard let search = sidebar.navigationItem.searchController else { return }
            search.isActive = true
            search.searchBar.becomeFirstResponder()
        }
    }
    /// History を出して、その検索に入る（macOS の Find in History…）。
    @objc func keyFindInHistory() {
        showMiddle(.history)
        DispatchQueue.main.async { [history] in
            history.searchController.isActive = true
            history.searchController.searchBar.becomeFirstResponder()
        }
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        switch command.action {
        case #selector(keyWrapLongLines): command.state = DiffWrap.on ? .on : .off
        case #selector(keyTranslateMessage):
            command.title = details.showsTranslation ? L("Show Original") : L("Show the Message Translated")
        case #selector(keyShowSidebar):
            command.state = [.twoBesideSecondary, .twoOverSecondary, .twoDisplaceSecondary].contains(displayMode) ? .on : .off
        default: break
        }
    }

    /// 真ん中の列を History か Working Copy にする。
    /// Range Diff を閉じて History に戻る。
    private func closeRangeDiff() {
        let showing = middle.viewControllers.first === rangeDiff
        rangeDiff = nil
        sidebar.setRangeDiffShown(false)
        if showing { showMiddle(.history) }
    }

    private func showMiddle(_ page: SidebarViewController.Page) {
        let target: UIViewController = switch page {
        case .rangeDiff: rangeDiff ?? history
        case .history: history
        case .workingCopy: workingCopy
        case .stashes: stashes
        case .reflog: reflog
        case .activity: activity
        case .settings: settings
        }
        if middle.viewControllers.first !== target {
            middle.setViewControllers([target], animated: false)
            // 右の列は、その画面で選んだもの（まだなら空）にする。
            let first: UIViewController = switch page {
            case .history: details
            case .rangeDiff: placeholderPage("No Commit Selected")
            case .workingCopy: placeholderPage("No File Selected")
            case .stashes: placeholderPage("No Stash Selected")
            case .reflog: placeholderPage("No Entry Selected")
            case .activity: placeholderPage("No Operation Selected")
            case .settings: settings.page(.author)
            }
            right.setViewControllers([first], animated: false)
        }
        sidebar.select(page)
        show(.supplementary)
    }

    func splitViewController(_ svc: UISplitViewController,
                             topColumnForCollapsingToProposedTopColumn proposedTopColumn: UISplitViewController.Column)
        -> UISplitViewController.Column {
        // 1 列に畳むときは History を上に（詳細はコミットを選んでから）。
        .supplementary
    }
}

/// 右の列に何も選んでいないときのページ。
func placeholderPage(_ title: String) -> UIViewController {
    let page = UIViewController()
    page.view.backgroundColor = .systemGroupedBackground
    page.title = title
    return page
}

/// 左の列。Workspace（History）と、ブランチ・リモート・タグ。押すとそのコミットを History で選ぶ。
final class SidebarViewController: UICollectionViewController, UIPopoverPresentationControllerDelegate, UISearchResultsUpdating {
    enum Section: Int, CaseIterable {
        case workspace, branches, remotes, tags, subtrees, submodules

        var title: String {
            switch self {
            case .workspace: "Workspace"
            case .branches: "Branches"
            case .remotes: "Remotes"
            case .tags: "Tags"
            case .subtrees: "Subtrees"
            case .submodules: "Submodules"
            }
        }
    }

    struct Item: Hashable {
        let section: Section
        let name: String
        let target: Data?
        let isHead: Bool
        let detail: String?
        /// 右端に出す印（SF Symbols の名前と、その説明）。リポジトリの形（shallow・partial・sparse）。
        var marks: [Mark] = []
        /// 出す名前（nil なら `name`）。リモートの下のブランチは、リモートの名前を除いて出す。
        var title: String?
        /// Remotes の下のリモートそのもの（下にそのブランチを並べる）。
        var isRemote = false
        /// 下に行がある（開閉の印を出す）。
        var hasChildren = false
        /// タグの、リモートでの様子の印（押すと吹き出し）。
        var tagMark: TagMark?
        /// タグの署名の印（押すと署名の吹き出し）。署名がない・まだ確かめていなければ nil。
        var signature: SignatureStatus?
        /// Branches の分け方のフォルダ（`inactive`・`archived`）。
        var group: String?
        /// 右端に出す数（分け方のフォルダの中の数）。
        var badge: String?
        /// ほかのブランチの上に積んだブランチの、土台の名前（↳ の印）。
        var stackedOn: String?
        /// お気に入りのブランチ（★）。
        var isPinned = false
        /// Working Copy の下の worktree の行。
        var worktree: WorktreeInfo?
        /// Pull Requests の下のプルリクエストの行。
        var pullRequest: PullRequest?
    }

    struct Mark: Hashable {
        let symbol: String
        let help: String
        /// 緑で出す（追加した worktree が checkout しているブランチの印）。
        var green = false
    }

    var onSelect: ((Data) -> Void)?
    /// History（ref の長押しで、History に出す範囲を変える）。
    weak var history: HistoryViewController?
    /// Workspace の行を選んだとき。
    var onWorkspace: ((Page) -> Void)?
    /// Conflicts の行を選んだとき（Working Copy で最初のコンフリクトのファイルを開く）。
    var onConflicts: (() -> Void)?
    /// Workspace の行の長押しのメニューの操作。
    weak var actions: RepositoryActions?

    enum Page { case workingCopy, history, stashes, rangeDiff, reflog, activity, settings }
    /// Range Diff を開いている（Workspace に行を出す。macOS と同じ）。
    private var showsRangeDiff = false

    func setRangeDiffShown(_ shown: Bool) {
        guard shown != showsRangeDiff else { return }
        showsRangeDiff = shown
        if isViewLoaded { applyWorkspace() }
    }
    private let close: () -> Void
    private var data: UICollectionViewDiffableDataSource<Section, Item>!
    /// 最後に出した ref（ブランチの長押しのメニューで、今のブランチと手元のブランチを見る）。
    private var refs: Refs?
    /// リモートごとのタグの様子（タグの長押しのメニューで、Push・Replace・Delete from を出し分ける）。
    private var tagRemotes: TagRemotes?
    /// タグの署名を確かめた結果と、確かめたときの refs の代（refs が変わったら、出ている行から確かめ直す）。
    private var tagSignatures: [String: (status: SignatureStatus?, tag: TagSignature, epoch: Int)] = [:]
    /// 確かめられなかったタグと、そのときの refs の代（refs が変わるまで確かめ直さない）。
    private var tagSignaturesFailed: [String: Int] = [:]
    private var tagSignatureEpoch = 0
    private var refsGeneration: UInt64?
    private var tagsToVerify: Set<String> = []
    private var verifyingTags: Set<String> = []
    private var verifyTagsWork: DispatchWorkItem?
    /// 署名を検証する SSH 先（吹き出しに出す）。
    var signatureHost = ""
    /// ローカルブランチの分け方（まだ読んでいなければ nil。そのときは名前のフォルダだけ）。
    private var branchGroups: BranchGroups?
    /// 絞り込みの語（空白で分けた、小文字）。どれも名前に含むブランチ・リモートブランチ・タグだけ出す（macOS と同じ）。
    private var filterWords: [String] = []
    /// 絞り込む前の開き方（絞り込みをやめたら戻す）。
    private var unfiltered: [Section: NSDiffableDataSourceSectionSnapshot<Item>] = [:]
    /// 最後のコミットからこの日数より古いブランチは Inactive に（macOS と同じ）。
    private static let staleDays: Int64 = 90
    /// リモートの名前（読んだ様子になければ、リモートブランチの名前から）。
    private var remoteNames: [String] {
        if let tagRemotes { return tagRemotes.remotes.map(\.name) }
        var names: [String] = []
        for ref in refs?.items ?? [] where ref.kind == .remote {
            if let name = ref.name.split(separator: "/").first.map(String.init), !names.contains(name) { names.append(name) }
        }
        return names
    }

    init(close: @escaping () -> Void) {
        self.close = close
        var layout = UICollectionLayoutListConfiguration(appearance: .sidebar)
        layout.headerMode = .firstItemInSection
        super.init(collectionViewLayout: UICollectionViewCompositionalLayout.list(using: layout))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 隠れている間に確かめ直しを頼まれたタグ（iPhone でサイドバーを閉じていたとき）を、出たときに確かめる。
    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        for indexPath in collectionView.indexPathsForVisibleItems {
            if let item = data.itemIdentifier(for: indexPath), item.section == .tags, item.target != nil { verifyTagSoon(item.name) }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        // 出ている画面の行は選んだままにする（既定では出るたびに選択が外れる）。
        clearsSelectionOnViewWillAppear = false
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "xmark"), primaryAction: UIAction { [weak self] _ in self?.close() })
        let search = UISearchController()
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "Filter Branches"
        search.searchBar.autocapitalizationType = .none
        search.searchBar.autocorrectionType = .no
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        let header = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { cell, _, item in
            var content = UIListContentConfiguration.sidebarHeader()
            content.text = item.name
            cell.contentConfiguration = content
            cell.accessories = [.outlineDisclosure()]
        }
        let row = UICollectionView.CellRegistration<UICollectionViewListCell, Item> { cell, _, item in
            var content = UIListContentConfiguration.sidebarCell()
            content.text = item.title ?? item.name
            content.secondaryText = item.detail
            content.image = UIImage(systemName: Self.symbol(item))
            if item.isHead {
                content.textProperties.font = .preferredFont(forTextStyle: .headline)
            }
            cell.contentConfiguration = content
            if item.section == .tags, item.target != nil { self.verifyTagSoon(item.name) }
            // 選ぶとき（Select）は、選べる ref の行に丸を出す。
            let select: [UICellAccessory] = Self.selectable(item) ? [.multiselect(displayed: .whenEditing)] : []
            if item.tagMark != nil || item.signature != nil {
                cell.accessories = select + [.customView(configuration: self.tagMarkButtons(item))]
            } else {
                var accessories: [UICellAccessory] = []
                if let badge = item.badge {
                    // プルリクエストの CI の印は、成功を緑・失敗を赤に（macOS と同じ）。
                    let ci = item.pullRequest?.ci
                    let color: UIColor = ci == .failing ? .systemRed : ci == .passing ? .systemGreen : .secondaryLabel
                    accessories.append(.label(text: badge, options: .init(tintColor: color)))
                }
                if !item.marks.isEmpty {
                    // ブランチの印は押すと状態の吹き出し（macOS と同じ）。
                    accessories.append(.customView(configuration: item.section == .branches && item.target != nil
                        ? self.branchMarkButtons(item) : Self.marks(item.marks)))
                }
                if item.hasChildren { accessories.append(.outlineDisclosure(options: .init(style: .cell))) }
                cell.accessories = select + accessories
            }
            // 分け方のフォルダとブランチの名前のフォルダは、見出しより弱い字で（選べない行）。
            if item.section == .branches, item.target == nil { cell.contentConfiguration = {
                var folder = content
                folder.textProperties.color = .secondaryLabel
                return folder
            }() }
        }
        data = UICollectionViewDiffableDataSource(collectionView: collectionView) { view, path, item in
            path.item == 0
                ? view.dequeueConfiguredReusableCell(using: header, for: path, item: item)
                : view.dequeueConfiguredReusableCell(using: row, for: path, item: item)
        }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        snapshot.appendSections(Section.allCases)
        data.apply(snapshot, animatingDifferences: false)
        show(changes: nil)
        select(.history)
    }

    private func workspaceItem(_ page: Page) -> Item {
        switch page {
        case .workingCopy:
            Item(section: .workspace, name: "Working Copy", target: nil, isHead: false,
                 detail: changes.map { $0 == 0 ? L("No changes") : L("%ld changed", Int($0)) }, marks: formMarks(.workingCopy))
        case .history: Item(section: .workspace, name: "History", target: nil, isHead: false, detail: nil, marks: formMarks(.history))
        case .stashes:
            Item(section: .workspace, name: "Stashes", target: nil, isHead: false, detail: stashCount.flatMap { $0 == 0 ? nil : "\($0)" })
        case .rangeDiff: Item(section: .workspace, name: "Range Diff", target: nil, isHead: false, detail: nil)
        case .reflog: Item(section: .workspace, name: "Reflog", target: nil, isHead: false, detail: nil)
        case .activity: Item(section: .workspace, name: "Activity", target: nil, isHead: false, detail: nil)
        case .settings: Item(section: .workspace, name: "Settings", target: nil, isHead: false, detail: nil)
        }
    }

    private static func page(of item: Item) -> Page {
        switch item.name {
        case "History": .history
        case "Stashes": .stashes
        case "Reflog": .reflog
        case "Activity": .activity
        case "Range Diff": .rangeDiff
        case "Settings": .settings
        default: .workingCopy
        }
    }

    private var changes: Int?
    private var stashCount: Int?
    /// worktree（2 つ以上あるときだけ Working Copy の下に並べる）と、ほかの worktree の変更の数。
    private var worktrees: [WorktreeInfo] = []
    private var worktreeChanges: [String: Int] = [:]

    func show(worktrees: [WorktreeInfo], changes: [String: Int]) {
        guard isViewLoaded, worktrees != self.worktrees || changes != worktreeChanges else { return }
        // ブランチの行の worktree の印（⌂・⑂）は、どの worktree が何を checkout しているかで変わる。
        let branchesChanged = worktrees.map { [$0.branch, $0.current ? "1" : "0"] } != self.worktrees.map { [$0.branch, $0.current ? "1" : "0"] }
        self.worktrees = worktrees
        worktreeChanges = changes
        applyWorkspace()
        if branchesChanged { applyBranches() }
    }

    /// worktree の行: 印（✎ ⌂ ⑂）と名前、ブランチと変更の数（macOS のサイドバーと同じ）。
    private func worktreeItem(_ w: WorktreeInfo) -> Item {
        var detail = w.bare ? "bare" : w.branch ?? (w.head.map { L("detached at %@", String($0.prefix(8))) } ?? "detached")
        if w.prunable != nil {
            detail = "Folder missing"
        } else if !w.current, let count = worktreeChanges[w.path], count > 0 {
            detail += " · " + L("%ld changed", Int(count))
        }
        var marks: [Mark] = []
        if let reason = w.locked { marks.append(Mark(symbol: "lock", help: reason.isEmpty ? L("Locked") : L("Locked: %@", "\(reason)"))) }
        return Item(section: .workspace, name: w.path, target: nil, isHead: w.current, detail: detail, marks: marks,
                    title: "\(w.mark) \(w.name)", worktree: w)
    }
    /// 開いているプルリクエスト（あるときだけ Workspace に Pull Requests の行を出し、その下に並べる。macOS と同じ）。
    private var pullRequests: [PullRequest] = []
    private var pullRequestTarget: PullRequestTarget?
    /// Pull Requests の行を初めて出すときは開いておく。
    private var pullRequestsFirstShown = true

    func show(pullRequests: [PullRequest], target: PullRequestTarget?) {
        pullRequestTarget = target
        guard isViewLoaded, pullRequests != self.pullRequests else { return }
        self.pullRequests = pullRequests
        applyWorkspace()
    }

    private var pullRequestsItem: Item {
        Item(section: .workspace, name: "Pull Requests", target: nil, isHead: false, detail: nil,
             hasChildren: true, badge: "\(pullRequests.count)")
    }

    private func pullRequestItem(_ pr: PullRequest) -> Item {
        let badge = [pr.isDraft ? "draft" : nil, pr.ciMark.isEmpty ? nil : pr.ciMark].compactMap { $0 }.joined(separator: " ")
        return Item(section: .workspace, name: "#\(pr.number)", target: nil, isHead: false, detail: pr.summary,
                    title: "#\(pr.number) \(pr.title)", badge: badge.isEmpty ? nil : badge, pullRequest: pr)
    }

    /// コンフリクトのファイルの数（0 なら Conflicts の行を出さない）。
    private var conflicts = 0

    /// Conflicts の行に数を出す（0 なら行を隠す）。
    func show(conflicts: Int) {
        guard isViewLoaded, conflicts != self.conflicts else { return }
        self.conflicts = conflicts
        applyWorkspace()
    }

    private var conflictsItem: Item {
        Item(section: .workspace, name: "Conflicts", target: nil, isHead: false, detail: "\(conflicts)")
    }
    /// リポジトリの形（History の行に shallow clone・partial clone、Working Copy の行に sparse checkout の印）。
    private var form: RepositoryShape?

    func show(form: RepositoryShape?) {
        guard isViewLoaded, form != self.form else { return }
        self.form = form
        applyWorkspace()
    }

    private func formMarks(_ page: Page) -> [Mark] {
        guard let form else { return [] }
        switch page {
        case .history:
            return [form.shallow ? Mark(symbol: "scissors", help: L("Shallow clone: older history isn’t fetched")) : nil,
                    form.partial.map { Mark(symbol: "icloud.and.arrow.down",
                                            help: "Partial clone: file contents are fetched when you ask for them or an operation needs them (\($0.filter ?? "?"))") }]
                .compactMap { $0 }
        case .workingCopy:
            guard let sparse = form.sparse else { return [] }
            let help = !sparse.cone ? L("Sparse checkout: only the files matching its patterns are checked out.")
                : sparse.folders.isEmpty ? L("Sparse checkout: only the files at the top are checked out.")
                : sparse.folders.count == 1 ? L("Sparse checkout: only 1 folder is checked out.")
                : L("Sparse checkout: only %ld folders are checked out.", Int(sparse.folders.count))
            return [Mark(symbol: "folder.badge.minus", help: help)]
        default:
            return []
        }
    }

    /// 行の右端の印（薄い色の小さなアイコンを並べる）。
    private static func marks(_ marks: [Mark]) -> UICellAccessory.CustomViewConfiguration {
        let stack = UIStackView(arrangedSubviews: marks.map { mark in
            let image = UIImageView(image: UIImage(systemName: mark.symbol,
                                                   withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote)))
            image.tintColor = mark.green ? .systemGreen : .tertiaryLabel
            return image
        })
        stack.spacing = 6
        stack.isAccessibilityElement = true
        stack.accessibilityLabel = marks.map(\.help).joined(separator: ". ")
        return .init(customView: stack, placement: .trailing(), reservedLayoutWidth: .actual)
    }
    /// 中央の列に出ている画面。
    private var page: Page = .history

    /// Working Copy の行に変更の数を出す。
    func show(changes: Int?) {
        guard isViewLoaded, changes != self.changes || data.snapshot(for: .workspace).items.isEmpty else { return }
        self.changes = changes
        applyWorkspace()
    }

    /// Stashes の行に stash の数を出す。
    private func show(stashes: Int) {
        guard isViewLoaded, stashes != stashCount else { return }
        stashCount = stashes
        applyWorkspace()
    }

    /// Stashes の行は stash があるときだけ（macOS と同じ）。最後の stash を消しても、開いている間は残す。
    private var showsStashes: Bool { (stashCount ?? 0) > 0 || page == .stashes }

    /// Pull Requests の行を開いている（作り直した後に開き直す）。
    private var pullRequestsOpen: Bool {
        let snapshot = data.snapshot(for: .workspace)
        return snapshot.items.contains { $0.name == "Pull Requests" && $0.hasChildren && snapshot.isExpanded($0) }
    }

    private func applyWorkspace() {
        let selected = collectionView.indexPathsForSelectedItems?.first.flatMap { data.itemIdentifier(for: $0) }
        let wasWorkspace = selected.map { $0.section == .workspace } ?? false
        // 作り直すと開閉が消えるので、先に読んでおく。
        let pullRequestsWereOpen = pullRequestsOpen
        // macOS と同じく、Conflicts はあるときだけ History の下に出す。
        let workingCopy = workspaceItem(.workingCopy)
        apply(section: .workspace, [workingCopy, workspaceItem(.history)] + (conflicts > 0 ? [conflictsItem] : [])
            + (showsStashes ? [workspaceItem(.stashes)] : []) + (showsRangeDiff ? [workspaceItem(.rangeDiff)] : [])
            + [workspaceItem(.reflog)] + (pullRequests.isEmpty ? [] : [pullRequestsItem]) + [workspaceItem(.activity), workspaceItem(.settings)])
        // worktree が 2 つ以上なら、Working Copy の下に並べる（macOS と同じ）。
        if worktrees.count > 1 || !pullRequests.isEmpty {
            var snapshot = data.snapshot(for: .workspace)
            if worktrees.count > 1 {
                snapshot.append(worktrees.map(worktreeItem), to: workingCopy)
                snapshot.expand([workingCopy])
            }
            // プルリクエストは Pull Requests の下に。初めて出すときは開き、後は開閉をそのままに。
            if !pullRequests.isEmpty {
                snapshot.append(pullRequests.map(pullRequestItem), to: pullRequestsItem)
                if pullRequestsFirstShown || pullRequestsWereOpen { snapshot.expand([pullRequestsItem]) }
                pullRequestsFirstShown = false
            }
            data.apply(snapshot, to: .workspace, animatingDifferences: false)
        }
        if wasWorkspace { select(page) }
    }

    /// Workspace の行を選んだ形にする。
    func select(_ page: Page) {
        let leftEmptyStashes = self.page == .stashes && page != .stashes && (stashCount ?? 0) == 0
        self.page = page
        // 空になった Stashes から離れたら、その行を消す。
        if leftEmptyStashes { return applyWorkspace() }
        let item = workspaceItem(page)
        if let path = data.indexPath(for: item) {
            collectionView.selectItem(at: path, animated: false, scrollPosition: [])
        }
    }

    private static func symbol(_ item: Item) -> String {
        switch item.section {
        case .workspace:
            if let w = item.worktree { return w.prunable != nil ? "questionmark.folder" : "folder" }
            if item.name == "Conflicts" { return "exclamationmark.triangle" }
            if item.pullRequest != nil || item.name == "Pull Requests" { return "arrow.triangle.pull" }
            return switch page(of: item) {
            case .history: "clock"
            case .workingCopy: "square.and.pencil"
            case .stashes: "archivebox"
            case .reflog: "clock.arrow.circlepath"
            case .activity: "list.bullet.rectangle"
            case .rangeDiff: "arrow.left.arrow.right"
            case .settings: "gearshape"
            }
        case .branches:
            if item.target == nil { return item.group == "archived" ? "archivebox" : item.group == "inactive" ? "moon.zzz" : "folder" }
            if item.isHead { return "checkmark.circle.fill" }
            if item.isPinned { return "star.fill" }
            return item.stackedOn != nil ? "arrow.turn.down.right" : "arrow.triangle.branch"
        case .remotes: return item.isRemote ? "network" : "arrow.triangle.branch"
        case .tags: return "tag"
        case .subtrees: return "square.stack.3d.down.right"
        case .submodules: return "shippingbox"
        }
    }

    func updateSearchResults(for searchController: UISearchController) {
        let words = (searchController.searchBar.text ?? "").lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard words != filterWords else { return }
        if filterWords.isEmpty {
            unfiltered = Dictionary(uniqueKeysWithValues: [Section.branches, .remotes, .tags].map { ($0, data.snapshot(for: $0)) })
        }
        filterWords = words
        applyBranches()
        applyRemotes()
        applyTags()
        if words.isEmpty { unfiltered = [:] }
    }

    /// 絞り込む前の開き方（絞り込みをやめた直後）か、今の開き方。
    private func previous(_ section: Section) -> NSDiffableDataSourceSectionSnapshot<Item> {
        unfiltered[section] ?? data.snapshot(for: section)
    }

    /// 絞り込み中は、合うものを名前のまま平らに（フォルダ・積み重ね・分け方にしない）、見出しを開いて出す。
    /// 合うものがなければ見出しごと出さない。
    private func applyFiltered(_ section: Section, _ items: [Item]) {
        var snapshot = NSDiffableDataSourceSectionSnapshot<Item>()
        if !items.isEmpty {
            let header = Item(section: section, name: section.title, target: nil, isHead: false, detail: nil)
            snapshot.append([header])
            snapshot.append(items.sorted { $0.name < $1.name }, to: header)
            snapshot.expand([header])
        }
        data.apply(snapshot, to: section, animatingDifferences: false)
    }

    private func matchesFilter(_ name: String) -> Bool {
        let lower = name.lowercased()
        return filterWords.allSatisfy { lower.contains($0) }
    }

    func show(refs: Refs) {
        self.refs = refs
        if refs.generation != refsGeneration {
            refsGeneration = refs.generation
            tagSignatureEpoch += 1
        }
        applyBranches()
        applyRemotes()
        applyTags()
        applySubmodules()
        show(stashes: refs.items.filter { $0.kind == .stash }.count)
        // subtree（読んだ HEAD をコアが覚えるので、2 回目からは新しいコミットだけを読む）。
        if let repository = actions?.repository {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let list = RepositoryActions.readSubtrees(repository) else { return }
                DispatchQueue.main.async {
                    guard let self, list.available != self.subtreesAvailable || list.subtrees != self.subtrees else { return }
                    self.subtreesAvailable = list.available
                    self.subtrees = list.subtrees
                    self.applySubtrees()
                }
            }
        }
        // submodule の様子（取り出してあるか・記録と違うコミットか・中の変更）。submodule がなければ読まない。
        if let repository = actions?.repository, refs.items.contains(where: { $0.kind == .submodule }) {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                guard let list = RepositoryActions.readSubmodules(repository) else { return }
                DispatchQueue.main.async {
                    guard let self else { return }
                    let states = Dictionary(list.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
                    guard states != self.submoduleStates else { return }
                    self.submoduleStates = states
                    self.applySubmodules()
                }
            }
        }
        // リモートの一覧（ブランチのないリモートも）と、それぞれのタグの様子（最後の fetch のときに読んだもの）。
        guard let repository = actions?.repository else { return }
        let merged = mergedPullRequests
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let tagRemotes = try? repository.info(["op": "tagRemotes"], as: TagRemotes.self)
            // ブランチの分け方（SSH 先の gh で読んだ、マージされたプルリクエストも渡す）。
            let groups = Self.readBranchGroups(repository, merged)
            DispatchQueue.main.async {
                if let self, let groups, groups != self.branchGroups {
                    self.branchGroups = groups
                    self.applyBranches()
                }
                guard let self, tagRemotes != self.tagRemotes else { return }
                self.tagRemotes = tagRemotes
                self.applyRemotes()
                self.applyTags()
            }
        }
    }

    /// subtree（`git subtree` で取り込んだフォルダ）と、SSH 先の git に subtree があるか。
    private var subtrees: [SubtreeInfo] = []
    private(set) var subtreesAvailable = false

    /// Subtrees（あるときだけ見出しごと出す。macOS と同じ）。
    private func applySubtrees() {
        let items = subtrees.map { info in
            let source = info.url.map { [$0, info.ref].compactMap { $0 }.joined(separator: " ") }
            return Item(section: .subtrees, name: info.dir, target: nil, isHead: false,
                        detail: [source, info.squashed ? "squashed" : nil].compactMap { $0 }.joined(separator: " · "))
        }
        guard !items.isEmpty else {
            return data.apply(NSDiffableDataSourceSectionSnapshot<Item>(), to: .subtrees, animatingDifferences: false)
        }
        apply(section: .subtrees, items)
    }

    /// subtree の行の長押し（macOS のサイドバーの subtree の右クリック）。
    private func subtreeMenu(_ item: Item) -> UIContextMenuConfiguration? {
        guard let actions, let info = subtrees.first(where: { $0.dir == item.name }) else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: [
            UIMenu(options: .displayInline, children: [
                UIAction(title: L("Pull…"), image: UIImage(systemName: "arrow.down")) { _ in actions.pullOrPushSubtree(info, push: false) },
                UIAction(title: "Push…", image: UIImage(systemName: "arrow.up")) { _ in actions.pullOrPushSubtree(info, push: true) },
                UIAction(title: "Split…", image: UIImage(systemName: "scissors")) { _ in actions.splitSubtree(info) },
            ]),
            UIAction(title: L("Copy URL"), image: UIImage(systemName: "doc.on.doc"), attributes: info.url == nil ? .disabled : []) { _ in
                UIPasteboard.general.string = info.url
            },
        ]) })
    }

    /// submodule の様子（場所 → 様子。まだ読んでいなければ空）。
    private var submoduleStates: [String: SubmoduleState] = [:]

    /// Submodules（あるときだけ見出しごと出す。macOS と同じ）。
    private func applySubmodules() {
        let items = (refs?.items ?? []).filter { $0.kind == .submodule }.map { ref in
            let state = submoduleStates[ref.name]
            return Item(section: .submodules, name: ref.name, target: nil, isHead: false,
                        detail: state.map { $0.initialized ? $0.branch.map { L("Follows %@", "\($0)") } : "Not checked out" } ?? nil,
                        marks: (state?.marks ?? []).map { Mark(symbol: $0.symbol, help: $0.help) })
        }
        guard !items.isEmpty else {
            return data.apply(NSDiffableDataSourceSectionSnapshot<Item>(), to: .submodules, animatingDifferences: false)
        }
        apply(section: .submodules, items)
    }

    /// Submodules の見出しの長押し（macOS のサイドバーの Submodules の右クリック）。
    private func submodulesMenu() -> UIContextMenuConfiguration? {
        guard let actions else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: [
            UIMenu(options: .displayInline, children: [
                UIAction(title: L("Update All"), image: UIImage(systemName: "arrow.down.circle")) { _ in actions.updateSubmodules([]) },
                actions.updateSubmodulesMenu([], title: "Update All With Options"),
                UIAction(title: L("Sync URLs"), image: UIImage(systemName: "link")) { _ in actions.syncSubmoduleURLs() },
                UIAction(title: L("Run in Each Submodule…"), image: UIImage(systemName: "terminal")) { _ in actions.runInEachSubmodule() },
            ]),
            UIAction(title: L("Add Submodule…"), image: UIImage(systemName: "plus")) { _ in actions.addSubmodule() },
        ]) })
    }

    /// submodule の行の長押し（macOS のサイドバーの submodule の右クリック）。
    private func submoduleMenu(_ item: Item) -> UIContextMenuConfiguration? {
        guard let actions else { return nil }
        let name = item.name
        let state = submoduleStates[name]
            ?? SubmoduleState(path: name, name: name, url: nil, branch: nil, initialized: true, moved: false, changed: false, conflict: false)
        return UIContextMenuConfiguration(actionProvider: { _ in
            var open: [UIMenuElement] = []
            if state.initialized {
                open.append(UIAction(title: L("Open"), image: UIImage(systemName: "arrow.up.forward.app")) { _ in actions.openSubmodule(name) })
                // macOS の Open in New Window（窓をいくつも開ける iPad だけ）。
                if SceneDelegate.canOpenWindows {
                    open.append(UIAction(title: L("Open in New Window"), image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                        actions.openSubmodule(name, newWindow: true)
                    })
                }
            }
            open.append(UIAction(title: L("Update %@", "\(name)"), image: UIImage(systemName: "arrow.down.circle")) { _ in
                actions.updateSubmodules([name])
            })
            open.append(actions.updateSubmodulesMenu([name], title: "Update With Options"))
            var edit: [UIMenuElement] = [
                UIAction(title: L("Edit URL…"), image: UIImage(systemName: "link")) { _ in actions.editSubmoduleURL(state) },
                UIAction(title: L("Branch to Follow…"), image: UIImage(systemName: "arrow.triangle.branch")) { _ in
                    actions.setSubmoduleBranch(state)
                },
            ]
            if state.ownGitDir == true {
                edit.append(UIAction(title: L("Move Repository Data into .git/modules"), image: UIImage(systemName: "tray.and.arrow.down")) { _ in
                    actions.absorbSubmodule(name)
                })
            }
            return UIMenu(children: [
                UIMenu(options: .displayInline, children: open),
                UIMenu(options: .displayInline, children: edit),
                UIAction(title: L("Copy URL"), image: UIImage(systemName: "doc.on.doc"), attributes: state.url == nil ? .disabled : []) { _ in
                    UIPasteboard.general.string = state.url
                },
                UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Remove…"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                        actions.removeSubmodule(state)
                    },
                ]),
            ])
        })
    }

    /// タグ。リモートにない・別のタグがあるリモートがあれば、行の右端に印。
    private func applyTags() {
        let tags = (refs?.items ?? []).filter { $0.kind == .tag && matchesFilter($0.name) }.map {
            Item(section: .tags, name: $0.name, target: $0.target, isHead: false, detail: nil,
                 tagMark: TagMark($0.name, tagRemotes), signature: tagSignatures[$0.name]?.status)
        }
        if !filterWords.isEmpty { return applyFiltered(.tags, tags) }
        apply(section: .tags, tags, expanded: false)
    }

    /// タグの行の右端の印: 署名（左）とリモートでの様子（右）。それぞれ押すと吹き出し（macOS と同じ並び）。
    private func tagMarkButtons(_ item: Item) -> UICellAccessory.CustomViewConfiguration {
        func button(_ symbol: String, _ color: UIColor, _ label: String, _ action: @escaping (UIView) -> Void) -> UIButton {
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote)), for: .normal)
            button.tintColor = color
            button.accessibilityLabel = label
            button.addAction(UIAction { [weak button] _ in
                if let button { action(button) }
            }, for: .primaryActionTriggered)
            return button
        }
        var buttons: [UIButton] = []
        if let status = item.signature {
            buttons.append(button(status.symbol, status.color, status.label) { [weak self] in self?.showTagSignature(item, from: $0) })
        }
        if let mark = item.tagMark {
            buttons.append(button(mark.symbol, mark.color, mark.title) { [weak self] in self?.showTagStatus(item, mark: mark, from: $0) })
        }
        let stack = UIStackView(arrangedSubviews: buttons)
        stack.spacing = 8
        return .init(customView: stack, placement: .trailing(), reservedLayoutWidth: .actual)
    }

    /// 覚えていたタグの署名の検証の結果を捨て、出ている行を確かめ直す（Verify Signatures Again）。
    func forgetSignatures() {
        tagSignatureEpoch += 1
        verifyTagsWork?.cancel()
        tagSignatures = [:]
        tagSignaturesFailed = [:]
        tagsToVerify.removeAll()
        verifyingTags.removeAll()
        // 印を消すので行が変わり、出ている行は描き直しで確かめ直す（隠れていれば、次に出たとき）。
        applyTags()
    }

    /// 出ているタグの行の署名を、落ち着いてから 8 件ずつ裏で確かめ、終わった分から印を出す（macOS と同じ。
    /// タグごとに SSH 先で git と gpg が動くので、出ている行だけ）。
    private func verifyTagSoon(_ name: String) {
        if tagSignatures[name]?.epoch == tagSignatureEpoch || tagSignaturesFailed[name] == tagSignatureEpoch
            || verifyingTags.contains(name) { return }
        tagsToVerify.insert(name)
        verifyTagsWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let repository = actions?.repository else { return }
            // まだ出ている行のタグだけ（スクロールで外れたものは、また出たときに確かめる）。
            let visible = Set(collectionView.indexPathsForVisibleItems.compactMap { self.data.itemIdentifier(for: $0) }
                .filter { $0.section == .tags && $0.target != nil }.map(\.name))
            let pending = tagsToVerify.intersection(visible).sorted()
            tagsToVerify.removeAll()
            guard !pending.isEmpty else { return }
            verifyingTags.formUnion(pending)
            let epoch = tagSignatureEpoch
            Task {
                for start in stride(from: 0, to: pending.count, by: 8) {
                    let batch = Array(pending[start..<min(pending.count, start + 8)])
                    let found = await Task.detached(priority: .utility) {
                        (try? repository.tagSignatures(batch)) ?? []
                    }.value
                    // 確かめ直し（Verify Signatures Again）や ref の変化の後に届いた古い結果は捨てる（出ていれば確かめ直す）。
                    guard epoch == self.tagSignatureEpoch else {
                        self.verifyingTags.subtract(pending)
                        return
                    }
                    let answered = Set(found.map(\.name))
                    for name in batch where !answered.contains(name) { self.tagSignaturesFailed[name] = epoch }
                    for tag in found {
                        let status = tag.signed.map { kind in
                            tag.signature.map {
                                SignatureStatus(status: $0.status, trust: $0.trust, emails: $0.emails,
                                                committerEmail: tag.taggerEmail ?? "", kind: kind)
                            } ?? .noKey
                        }
                        self.tagSignatures[tag.name] = (status, tag, epoch)
                    }
                    self.verifyingTags.subtract(batch)
                    self.applyTags()
                }
            }
        }
        verifyTagsWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// タグの署名の吹き出し（History の署名の吹き出しと同じもの）。
    private func showTagSignature(_ item: Item, from view: UIView) {
        guard let known = tagSignatures[item.name], let status = known.status else { return }
        let tag = known.tag
        let controller = UIHostingController(rootView: SignatureDetailView(
            status: status, signature: tag.signature, kind: tag.signed ?? "gpg", committerEmail: tag.taggerEmail ?? "",
            host: signatureHost, tag: .init(name: item.name, message: tag.message ?? "")))
        // 折り返す行が多いので、幅を決めて高さを測る（preferredContentSize の自動では低く出て切れる）。
        controller.preferredContentSize = controller.sizeThatFits(in: CGSize(width: 340, height: CGFloat.greatestFiniteMagnitude))
        controller.modalPresentationStyle = .popover
        controller.popoverPresentationController?.sourceView = view
        controller.popoverPresentationController?.delegate = self
        // 横に出すと幅が足りず中身が切れるので、行の上か下に。
        controller.popoverPresentationController?.permittedArrowDirections = [.up, .down]
        present(controller, animated: true)
    }

    /// 印を押したときの吹き出し（iPhone でも吹き出しのまま）。
    private func showTagStatus(_ item: Item, mark: TagMark, from button: UIView) {
        guard let actions else { return }
        let rows = remoteNames.map { remote in
            TagStatusView.Row(remote: remote, state: tagRemotes?.state(of: item.name, on: remote),
                              checked: tagRemotes?.checked(remote).map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) })
        }
        let commit = item.target.map { String($0.map { String(format: "%02x", $0) }.joined().prefix(12)) }
        weak var popover: UIViewController?
        let controller = UIHostingController(rootView: TagStatusView(
            name: item.name, commit: commit, mark: mark, rows: rows,
            onPush: { remote in popover?.dismiss(animated: true) { actions.pushTag(item.name, to: remote) } },
            onReplace: { remote in popover?.dismiss(animated: true) { actions.replaceTag(item.name, on: remote) } }))
        popover = controller
        controller.sizingOptions = .preferredContentSize
        controller.modalPresentationStyle = .popover
        controller.popoverPresentationController?.sourceView = button
        controller.popoverPresentationController?.delegate = self
        // 横に出すと幅が足りず中身が切れるので、行の上か下に。
        controller.popoverPresentationController?.permittedArrowDirections = [.up, .down]
        present(controller, animated: true)
    }

    /// ブランチの行の右端の印（取り込み済み・gone）。押すと状態の吹き出し。
    private func branchMarkButtons(_ item: Item) -> UICellAccessory.CustomViewConfiguration {
        let buttons = item.marks.map { mark in
            let button = UIButton(type: .system)
            button.setImage(UIImage(systemName: mark.symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote)), for: .normal)
            button.tintColor = mark.green ? .systemGreen : .tertiaryLabel
            button.accessibilityLabel = mark.help
            button.addAction(UIAction { [weak self, weak button] _ in
                if let self, let button { showBranchStatus(item.name, from: button) }
            }, for: .primaryActionTriggered)
            return button
        }
        let stack = UIStackView(arrangedSubviews: buttons)
        stack.spacing = 6
        return .init(customView: stack, placement: .trailing(), reservedLayoutWidth: .actual)
    }

    /// ブランチの状態の吹き出し（印を押したときと、長押しの Show Status）。
    private func showBranchStatus(_ name: String, from view: UIView) {
        guard let actions, let refs, let ref = refs.items.first(where: { $0.kind == .local && $0.name == name }) else { return }
        var facts = BranchStatusView.Facts(item: ref, branch: branchGroups?.branches.first { $0.name == name },
                                           base: branchGroups?.base, isHead: name == refs.headBranch)
        facts.otherWorktree = worktrees.first { $0.branch == name && !$0.current }
        facts.pullRequest = pullRequests.first { $0.headRefName == name }
        facts.canCreatePullRequest = actions.canCreatePullRequest(from: name, defaultBranch: defaultBranchName)
        let repository = actions.repository
        let predict: (@Sendable () -> MergeForecast?)? = branchGroups?.base.map { base in
            { try? repository.info(["op": "predictMerge", "ours": base, "theirs": name], as: MergeForecast.self) }
        }
        weak var popover: UIViewController?
        let then = { (work: @escaping () -> Void) in
            if let popover { popover.dismiss(animated: true, completion: work) } else { work() }
        }
        let controller = UIHostingController(rootView: BranchStatusView(
            facts: facts, predictMergeIntoBase: predict,
            onDelete: { then { actions.deleteBranch(name) } },
            onArchive: {
                then {
                    actions.perform([["op": "configSet", "key": "branch.\(name).amonhenArchived", "value": "true"]],
                                    failure: L("Couldn’t archive %@", name)) { [weak self] in self?.reloadBranchGroups() }
                }
            },
            onOpenWorktree: { path in then { actions.onOpenWorktree?(path) } },
            onCreatePullRequest: { then { actions.createPullRequest(from: name) } }))
        popover = controller
        controller.sizingOptions = .preferredContentSize
        controller.modalPresentationStyle = .popover
        controller.popoverPresentationController?.sourceView = view
        controller.popoverPresentationController?.delegate = self
        controller.popoverPresentationController?.permittedArrowDirections = [.up, .down]
        present(controller, animated: true)
    }

    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle {
        .none
    }

    /// お気に入りのブランチ（上から順）。
    private var pinnedOrder: [String] {
        (branchGroups?.branches ?? []).filter { $0.pinned != nil }
            .sorted { ($0.pinned ?? 0, $0.name) < ($1.pinned ?? 0, $1.name) }.map(\.name)
    }

    /// ブランチのメニューの管理の項目: お気に入り（と、その中の並べ替え）とアーカイブ。macOS と同じく git の設定に
    /// 書く（ブランチを消せば一緒に消え、名前を変えればついていく）。macOS はドラッグで並べ替えるが、iOS は項目で。
    private func manageItems(_ name: String, actions: RepositoryActions) -> [UIMenuElement] {
        let order = pinnedOrder
        let pinned = order.contains(name)
        let archived = branchGroups?.branches.first { $0.name == name }?.archived ?? false
        func run(_ commands: [[String: Any]], _ failure: String) {
            actions.perform(commands, failure: failure) { [weak self] in self?.reloadBranchGroups() }
        }
        /// お気に入りの順を書き直す（1 から振り直す）。
        func save(_ names: [String], removing: String? = nil) {
            var commands = names.enumerated().map { i, name -> [String: Any] in
                ["op": "configSet", "key": "branch.\(name).amonhenPinned", "value": "\(i + 1)"]
            }
            if let removing { commands.append(["op": "configSet", "key": "branch.\(removing).amonhenPinned", "value": NSNull()]) }
            run(commands, "Couldn’t change Favorites")
        }
        var items: [UIMenuElement] = [
            UIAction(title: pinned ? L("Remove from Favorites") : L("Add to Favorites"),
                     image: UIImage(systemName: pinned ? "star.slash" : "star")) { _ in
                pinned ? save(order.filter { $0 != name }, removing: name) : save(order + [name])
            },
        ]
        if pinned, let index = order.firstIndex(of: name), order.count > 1 {
            var moved = order
            if index > 0 {
                items.append(UIAction(title: "Move Up", image: UIImage(systemName: "arrow.up")) { _ in
                    moved.swapAt(index, index - 1)
                    save(moved)
                })
            }
            if index < order.count - 1 {
                items.append(UIAction(title: "Move Down", image: UIImage(systemName: "arrow.down")) { _ in
                    moved.swapAt(index, index + 1)
                    save(moved)
                })
            }
        }
        items.append(UIAction(title: archived ? L("Unarchive") : L("Archive"),
                              image: UIImage(systemName: archived ? "tray.and.arrow.up" : "archivebox")) { _ in
            run([["op": "configSet", "key": "branch.\(name).amonhenArchived", "value": archived ? NSNull() : "true"]],
                archived ? L("Couldn’t unarchive %@", name) : L("Couldn’t archive %@", name))
        })
        return items
    }

    /// マージされたプルリクエスト（squash・rebase で取り込んだブランチに、取り込み済みの印を付ける。macOS と同じ）。
    private var mergedPullRequests: [MergedPullRequest] = []

    func show(mergedPullRequests: [MergedPullRequest]) {
        guard mergedPullRequests != self.mergedPullRequests else { return }
        self.mergedPullRequests = mergedPullRequests
        reloadBranchGroups()
    }

    /// ブランチの分け方（`merged` はマージされたプルリクエスト。裏のスレッドで呼ぶ）。
    nonisolated private static func readBranchGroups(_ repository: Repository, _ merged: [MergedPullRequest]) -> BranchGroups? {
        let prs = merged.map { ["number": $0.number, "branch": $0.headRefName, "oid": $0.headRefOid] as [String: Any] }
        return try? repository.info(["op": "branchGroups", "pullRequests": prs], as: BranchGroups.self)
    }

    /// ブランチの分け方を読み直す（お気に入り・アーカイブは git の設定なので、ref が変わらなくても）。
    private func reloadBranchGroups() {
        guard let repository = actions?.repository else { return }
        let merged = mergedPullRequests
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let groups = Self.readBranchGroups(repository, merged)
            DispatchQueue.main.async {
                guard let self, let groups, groups != self.branchGroups else { return }
                self.branchGroups = groups
                self.applyBranches()
            }
        }
    }

    /// ローカルブランチを macOS のサイドバーと同じ形に並べる:
    /// - お気に入り（★、決めた順）
    /// - 今のブランチ（積み重ねの根元ごと）と既定のブランチ
    /// - 動いているブランチ（新しい順。`/` の名前はフォルダ。取り込み済み・upstream がないものは右端に印）
    /// - Inactive（最後のコミットから 90 日以上）と Archived（手でアーカイブしたもの）。どちらも初めは畳む
    /// ほかのブランチの上に積んだブランチは、土台のブランチの下に入れ子で出す（↳）。分け方をまだ読んでいなければ
    /// 名前のフォルダだけ。
    private func applyBranches() {
        let old = previous(.branches)
        let locals = refs?.items.filter { $0.kind == .local } ?? []
        let head = refs?.headBranch
        if !filterWords.isEmpty {
            return applyFiltered(.branches, locals.filter { matchesFilter($0.name) }.map {
                Item(section: .branches, name: $0.name, target: $0.target, isHead: $0.name == head, detail: nil)
            })
        }
        let groups = branchGroups
        let facts = Dictionary((groups?.branches ?? []).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let baseName = groups?.base.map { base in
            locals.contains { $0.name == base } ? base : String(base.split(separator: "/", maxSplits: 1).last ?? "")
        }
        let byName = Dictionary(locals.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        func isArchived(_ ref: RefItem) -> Bool { facts[ref.name]?.archived == true }
        func isPinned(_ ref: RefItem) -> Bool { facts[ref.name]?.pinned != nil }
        func newest(_ a: RefItem, _ b: RefItem) -> Bool { (facts[a.name]?.time ?? 0) > (facts[b.name]?.time ?? 0) }

        func row(_ ref: RefItem, title: String? = nil, stackedOn: String? = nil, pinned: Bool = false) -> Item {
            var detail: String?
            if !ref.gone, ref.ahead > 0 || ref.behind > 0 { detail = "↑\(ref.ahead) ↓\(ref.behind)" }
            var marks: [Mark] = []
            let f = facts[ref.name]
            // ほかのブランチ（積んだ土台）に取り込み済みのものも、同じ印で（その土台の下に出る）。
            if let f, (f.merged && !f.atBase) || f.pullRequest != nil || f.mergedInto != nil, ref.name != head, ref.name != baseName {
                let into = (f.merged && !f.atBase) ? nil : f.mergedInto
                marks.append(Mark(symbol: "arrow.triangle.merge",
                                  help: f.pullRequest.map { L("Merged by pull request #%ld", Int($0)) }
                                      ?? L("Merged into %@", into ?? groups?.base ?? "main")))
            }
            if ref.gone { marks.append(Mark(symbol: "icloud.slash", help: "Its upstream \(ref.detail ?? "") no longer exists on the remote")) }
            // ほかの worktree が checkout している: ほかの印の後ろに、メインの作業ツリーは家、追加した worktree は緑の枝
            // （macOS の ⌂・⑂ と同じ）。
            if let w = worktrees.first(where: { $0.branch == ref.name && !$0.current }) {
                marks.append(Mark(symbol: w.main ? "house" : "arrow.triangle.branch",
                                  help: L("Checked out in the worktree “%@”", "\(w.name)"), green: !w.main))
            }
            return Item(section: .branches, name: ref.name, target: ref.target, isHead: ref.name == head, detail: detail,
                        marks: marks, title: title, stackedOn: stackedOn, isPinned: pinned)
        }

        var snapshot = NSDiffableDataSourceSectionSnapshot<Item>()
        let header = Item(section: .branches, name: Section.branches.title, target: nil, isHead: false, detail: nil)
        snapshot.append([header])
        // 開いたり閉じたりしたのは、読み直しても保つ（初めは、分け方のフォルダは畳み、ほかは開く）。
        var expand: [Item] = []
        func add(_ item: Item, to parent: Item, children: () -> Void) {
            snapshot.append([item], to: parent)
            children()
            let has = !snapshot.snapshot(of: item, includingParent: false).items.isEmpty
            if has, old.contains(item) ? old.isExpanded(item) : item.group == nil { expand.append(item) }
        }

        // 今のブランチがほかのブランチの上に積んであれば、その積み重ねの根元ごと上に出す（積み重ねを切らない）。
        var stackRoot = head
        var seen: Set<String> = []
        while let name = stackRoot, let parent = facts[name]?.parent, !seen.contains(parent),
              let under = byName[parent], !isArchived(under) {
            seen.insert(name)
            stackRoot = parent
        }
        func isTop(_ ref: RefItem) -> Bool { (ref.name == stackRoot && !isPinned(ref)) || ref.name == baseName }
        var stacked: [String: [RefItem]] = [:]
        var nested: Set<String> = []
        if groups != nil {
            for ref in locals where !isTop(ref) && !isArchived(ref) && !isPinned(ref) {
                guard let parent = facts[ref.name]?.parent, let under = byName[parent], !isArchived(under) else { continue }
                stacked[parent, default: []].append(ref)
                nested.insert(ref.name)
            }
        }
        // 積んだブランチを土台の下に（さらに積んだものはその下に）。名前は全部出す。
        func tree(_ item: Item, _ ref: RefItem, under parent: Item) {
            var item = item
            item.hasChildren = !(stacked[ref.name] ?? []).isEmpty
            add(item, to: parent) {
                for child in (stacked[ref.name] ?? []).sorted(by: newest) {
                    tree(row(child, stackedOn: ref.name), child, under: item)
                }
            }
        }
        // `/` の名前はフォルダにまとめる。フォルダは中でいちばん先のブランチの位置に出る。
        func folders(_ refs: [RefItem], under parent: Item, prefix: String = "") {
            var order: [String] = []
            var inside: [String: [RefItem]] = [:]
            var leaves: [String: RefItem] = [:]
            for ref in refs {
                let rest = String(ref.name.dropFirst(prefix.count))
                if let slash = rest.firstIndex(of: "/") {
                    let folder = String(rest[..<slash])
                    if inside[folder] == nil { order.append("/" + folder) }
                    inside[folder, default: []].append(ref)
                } else {
                    order.append(rest)
                    leaves[rest] = ref
                }
            }
            for key in order {
                if key.hasPrefix("/") {
                    let folder = String(key.dropFirst())
                    let path = prefix + folder + "/"
                    let node = Item(section: .branches, name: path, target: nil, isHead: false, detail: nil, title: folder, hasChildren: true)
                    add(node, to: parent) { folders(inside[folder] ?? [], under: node, prefix: path) }
                } else if let ref = leaves[key] {
                    tree(row(ref, title: prefix.isEmpty ? nil : key), ref, under: parent)
                }
            }
        }

        guard groups != nil else {
            folders(locals, under: header)
            if !old.contains(header) || old.isExpanded(header) { expand.append(header) }
            snapshot.expand(expand)
            data.apply(snapshot, to: .branches, animatingDifferences: false)
            return
        }
        let now = Int64(Date().timeIntervalSince1970)
        var pinned: [RefItem] = [], top: [RefItem] = [], active: [RefItem] = []
        var inactive: [RefItem] = [], archived: [RefItem] = []
        for ref in locals where !nested.contains(ref.name) {
            if isPinned(ref) {
                pinned.append(ref)
            } else if isTop(ref) {
                top.append(ref)
            } else if isArchived(ref) {
                archived.append(ref)
            } else if facts[ref.name]?.time.map({ now - $0 > Self.staleDays * 86_400 }) ?? false {
                inactive.append(ref)
            } else {
                active.append(ref)
            }
        }
        // お気に入りは決めた順（同じなら名前順）。積んだブランチでも平らに出す（土台は ↳ の印だけ）。
        pinned.sort { (facts[$0.name]?.pinned ?? 0, $0.name) < (facts[$1.name]?.pinned ?? 0, $1.name) }
        for ref in pinned {
            let on = facts[ref.name]?.parent.flatMap { byName[$0] }.map(\.name)
            var item = row(ref, pinned: true)
            item.stackedOn = on
            tree(item, ref, under: header)
        }
        for ref in top.sorted(by: { a, _ in a.name == stackRoot }) { tree(row(ref), ref, under: header) }
        folders(active.sorted(by: newest), under: header)
        func group(_ key: String, _ title: String, _ list: [RefItem]) {
            guard !list.isEmpty else { return }
            let node = Item(section: .branches, name: title, target: nil, isHead: false, detail: nil,
                            hasChildren: true, group: key, badge: "\(list.count)")
            add(node, to: header) { for ref in list { tree(row(ref), ref, under: node) } }
        }
        group("inactive", "Inactive", inactive.sorted(by: newest))
        group("archived", "Archived", archived.sorted { $0.name < $1.name })
        if !old.contains(header) || old.isExpanded(header) { expand.append(header) }
        snapshot.expand(expand)
        data.apply(snapshot, to: .branches, animatingDifferences: false)
    }

    /// Remotes の下にリモート、その下にそのブランチ（macOS のサイドバーと同じ形）。
    private func applyRemotes() {
        if !filterWords.isEmpty {
            return applyFiltered(.remotes, (refs?.items ?? []).filter { $0.kind == .remote && matchesFilter($0.name) }.map {
                Item(section: .remotes, name: $0.name, target: $0.target, isHead: false, detail: nil)
            })
        }
        let old = previous(.remotes)
        var snapshot = NSDiffableDataSourceSectionSnapshot<Item>()
        let header = Item(section: .remotes, name: Section.remotes.title, target: nil, isHead: false, detail: nil)
        snapshot.append([header])
        let branches = refs?.items.filter { $0.kind == .remote } ?? []
        for remote in remoteNames {
            let prefix = remote + "/"
            let children = branches.filter { $0.name.hasPrefix(prefix) }.map {
                Item(section: .remotes, name: $0.name, target: $0.target, isHead: false, detail: nil, title: String($0.name.dropFirst(prefix.count)))
            }
            let node = Item(section: .remotes, name: remote, target: nil, isHead: false, detail: nil,
                            isRemote: true, hasChildren: !children.isEmpty)
            snapshot.append([node], to: header)
            snapshot.append(children, to: node)
            if !old.contains(node) || old.isExpanded(node) { snapshot.expand([node]) }
        }
        if !old.contains(header) || old.isExpanded(header) { snapshot.expand([header]) }
        data.apply(snapshot, to: .remotes, animatingDifferences: false)
    }

    private func apply(section: Section, _ items: [Item], expanded: Bool = true) {
        let old = previous(section)
        var snapshot = NSDiffableDataSourceSectionSnapshot<Item>()
        let header = Item(section: section, name: section.title, target: nil, isHead: false, detail: nil)
        snapshot.append([header])
        snapshot.append(items, to: header)
        // 開いたり閉じたりしたのは、読み直しても保つ。
        if section == .workspace || (old.contains(header) ? old.isExpanded(header) : expanded) { snapshot.expand([header]) }
        data.apply(snapshot, to: section, animatingDifferences: false)
        // 選んでいる間に読み直したら（消したブランチなど）、帯の数を合わせる。
        if collectionView.isEditing { updateSelectionBar() }
    }

    /// Working Copy・Stashes の行の長押し（macOS のサイドバーの Working Copy の行の右クリックと、メニューバーの Stash・Pop）。
    override func collectionView(_ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath],
                                 point: CGPoint) -> UIContextMenuConfiguration? {
        guard indexPaths.count == 1, let item = data.itemIdentifier(for: indexPaths[0]) else { return nil }
        if collectionView.isEditing {
            return Self.selectable(item) ? UIContextMenuConfiguration(actionProvider: { [weak self] _ in
                UIMenu(children: self?.selectionMenu() ?? [])
            }) : nil
        }
        if indexPaths[0].item == 0 {
            switch item.section {
            case .remotes: return remotesMenu()
            case .branches: return branchesMenu()
            case .submodules: return submodulesMenu()
            case .subtrees:
                guard let actions else { return nil }
                return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: [
                    UIAction(title: L("Add Subtree…"), image: UIImage(systemName: "plus")) { _ in actions.addSubtree() },
                ]) })
            default: return nil
            }
        }
        if item.section == .submodules { return submoduleMenu(item) }
        if item.section == .subtrees { return subtreeMenu(item) }
        if item.isRemote { return remoteMenu(item.name) }
        if item.section == .branches, item.target == nil { return nil }
        guard item.section == .workspace else { return refMenu(item) }
        if let w = item.worktree { return worktreeMenu(w) }
        if let pr = item.pullRequest { return pullRequestMenu(pr) }
        guard item.name != "Conflicts", item.name != "Pull Requests" else { return nil }
        let page = Self.page(of: item)
        guard page == .workingCopy || page == .stashes else { return nil }
        let hasStashes = (stashCount ?? 0) > 0
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            var children: [UIMenuElement] = [
                UIAction(title: L("Stash Changes…"), image: UIImage(systemName: "archivebox")) { _ in self?.actions?.stash() },
            ]
            if page == .workingCopy, let actions = self?.actions {
                // submodule・subtree を足す（macOS は Repository のメニュー。どちらの組も、ないときは出ない）。
                var add: [UIMenuElement] = [
                    UIAction(title: L("Add Submodule…"), image: UIImage(systemName: "shippingbox")) { _ in actions.addSubmodule() },
                ]
                if self?.subtreesAvailable == true {
                    add.append(UIAction(title: L("Add Subtree…"), image: UIImage(systemName: "square.stack.3d.down.right")) { _ in
                        actions.addSubtree()
                    })
                }
                children.append(UIMenu(options: .displayInline, children: add))
            }
            if page == .workingCopy {
                children.append(UIAction(title: L("Delete Ignored Files…"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self?.actions?.deleteIgnoredFiles()
                })
            }
            if page == .stashes {
                children.append(UIAction(title: "Pop Latest Stash…", image: UIImage(systemName: "tray.and.arrow.up"),
                                         attributes: hasStashes ? [] : .disabled) { _ in self?.actions?.popLatestStash() })
            }
            return UIMenu(children: children)
        })
    }

    /// コミットのチェックの一覧を出す（RepositoryViewController の吹き出し）。
    var onShowChecks: ((PullRequest.CI, String, GitHubRepository, UIView) -> Void)?

    private func pullRequestCell(_ pr: PullRequest) -> UIView? {
        data.indexPath(for: pullRequestItem(pr)).flatMap { collectionView.cellForItem(at: $0) }
    }

    /// プルリクエストの行の長押し（macOS のサイドバーの右クリック）。
    private func pullRequestMenu(_ pr: PullRequest) -> UIContextMenuConfiguration? {
        let actions = actions
        let target = pullRequestTarget
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
            var children: [UIMenuElement] = [UIMenu(options: .displayInline, children: [
                UIAction(title: L("Copy Branch Name"), image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = pr.headRefName },
                UIAction(title: L("Copy URL"), image: UIImage(systemName: "link")) { _ in UIPasteboard.general.string = pr.url },
            ])]
            if let actions, let target {
                children.append(UIAction(title: L("Checkout #%ld…", Int(pr.number)), image: UIImage(systemName: "arrow.down.to.line")) { _ in
                    actions.checkoutPullRequest(pr, target: target)
                })
            }
            children.append(UIAction(title: L("Open in Browser"), image: UIImage(systemName: "safari")) { _ in
                if let url = URL(string: pr.url) { UIApplication.shared.open(url) }
            })
            // CI があれば、head のコミットのチェックの一覧（macOS の CI の印を押したときと同じ吹き出し）。
            if pr.ci != .none, let sha = pr.headRefOid, let target {
                children.append(UIAction(title: "Show Checks", image: UIImage(systemName: "checklist")) { _ in
                    guard let self, let cell = self.pullRequestCell(pr) else { return }
                    self.onShowChecks?(pr.ci, sha, target.repo, cell)
                })
            }
            return UIMenu(title: "#\(pr.number) \(pr.title)", children: children)
        })
    }

    /// worktree の行の長押し（macOS のサイドバーの worktree の右クリック）。
    private func worktreeMenu(_ w: WorktreeInfo) -> UIContextMenuConfiguration? {
        guard let actions else { return nil }
        let anyMissing = worktrees.contains { $0.prunable != nil }
        return UIContextMenuConfiguration(actionProvider: { _ in
            var children: [UIMenuElement] = []
            if !w.current, w.prunable == nil {
                children.append(UIAction(title: L("Open"), image: UIImage(systemName: "arrow.right.circle")) { _ in
                    actions.onOpenWorktree?(w.path)
                })
                // iPad では新しい窓でも開ける（macOS の窓・タブのように 2 つの worktree を並べる）。
                if SceneDelegate.canOpenWindows {
                    children.append(UIAction(title: L("Open in New Window"), image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                        actions.onOpenInNewWindow?(w.path)
                    })
                }
            }
            var manage: [UIMenuElement] = []
            if w.locked != nil {
                manage.append(UIAction(title: L("Unlock"), image: UIImage(systemName: "lock.open")) { _ in actions.unlockWorktree(w) })
            } else if !w.main {
                manage.append(UIAction(title: L("Lock…"), image: UIImage(systemName: "lock")) { _ in actions.lockWorktree(w) })
            }
            if w.prunable != nil {
                manage.append(UIAction(title: "Locate…", image: UIImage(systemName: "magnifyingglass")) { _ in actions.locateWorktree(w) })
            } else if !w.main, !w.current {
                manage.append(UIAction(title: L("Move…"), image: UIImage(systemName: "folder")) { _ in actions.moveWorktree(w) })
            }
            children.append(UIMenu(options: .displayInline, children: manage))
            if anyMissing {
                children.append(UIAction(title: L("Prune Worktrees"), image: UIImage(systemName: "scissors")) { _ in actions.pruneWorktrees() })
            }
            if !w.main, !w.current {
                children.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Remove Worktree…"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                        actions.removeWorktree(w)
                    },
                ]))
            }
            return UIMenu(children: children)
        })
    }

    /// Branches の見出しの長押し（macOS のサイドバーの Branches の右クリック）。
    private func branchesMenu() -> UIContextMenuConfiguration? {
        guard let actions else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: [
            UIAction(title: L("New Branch…"), image: UIImage(systemName: "plus")) { _ in actions.newBranch() },
            UIAction(title: L("New Orphan Branch…"), image: UIImage(systemName: "leaf")) { _ in actions.newOrphanBranch() },
            UIAction(title: L("New Worktree…"), image: UIImage(systemName: "folder.badge.plus")) { _ in actions.newWorktree() },
            UIAction(title: L("Prune Worktrees"), image: UIImage(systemName: "scissors")) { _ in actions.pruneWorktrees() },
            UIAction(title: L("Clean Up Branches…"), image: UIImage(systemName: "wand.and.sparkles")) { _ in actions.cleanUpBranches() },
        ]) })
    }

    /// Remotes の見出しの長押し（macOS のサイドバーの Remotes の右クリック）。
    private func remotesMenu() -> UIContextMenuConfiguration? {
        guard let actions else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: [
            UIAction(title: L("Fetch All Remotes"), image: UIImage(systemName: "arrow.trianglehead.2.clockwise")) { _ in
                actions.perform([["op": "fetch"]], failure: L("Couldn’t Fetch"))
            },
            UIAction(title: L("Add Remote…"), image: UIImage(systemName: "plus")) { _ in actions.editRemote(nil) },
        ]) })
    }

    /// リモートの長押し（設定の Remotes のページと同じ操作）。
    private func remoteMenu(_ remote: String) -> UIContextMenuConfiguration? {
        guard let actions else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: [
            UIAction(title: L("Copy URL"), image: UIImage(systemName: "doc.on.doc")) { _ in actions.copyURL(of: remote) },
        ] + (actions.gitHub?.remote == remote ? [
            UIAction(title: L("Open on GitHub"), image: UIImage(systemName: "safari")) { _ in actions.openOnGitHub() },
        ] : []) + [
            UIMenu(options: .displayInline, children: [
                UIAction(title: L("Fetch %@", remote), image: UIImage(systemName: "arrow.trianglehead.2.clockwise")) { _ in
                    actions.fetch(remote: remote)
                },
                UIAction(title: L("Edit…"), image: UIImage(systemName: "pencil")) { _ in actions.editRemote(remote) },
                UIAction(title: "Prune…", image: UIImage(systemName: "scissors")) { _ in actions.pruneRemote(remote) },
            ]),
            UIMenu(options: .displayInline, children: [
                UIAction(title: L("Remove…"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    actions.removeRemote(remote)
                },
            ]),
        ]) })
    }

    /// ブランチ・リモートブランチ・タグの長押し（macOS のサイドバーの右クリックの Checkout・Rename…・Delete…）。
    /// ブランチの上流との行き来（macOS のサイドバーの Upstream の節）。Pull と Push はどのブランチでも同じシートで、
    /// checkout していないブランチも動かせる。上流がなければ Publish（リモートがなければ先がないので出さない）。
    private func upstreamItems(_ name: String, actions: RepositoryActions) -> UIMenu? {
        guard let ref = refs?.items.first(where: { $0.kind == .local && $0.name == name }) else { return nil }
        var items: [UIMenuElement] = []
        if let upstream = ref.detail, !ref.gone {
            if ref.behind > 0 {
                items.append(UIAction(title: L("Pull %@ from %@…", "\(name)", "\(upstream)"), image: UIImage(systemName: "arrow.down")) { _ in
                    actions.pullBranch(name)
                })
            }
            if ref.ahead > 0 {
                items.append(UIAction(title: L("Push %@ to %@…", "\(name)", "\(upstream)"), image: UIImage(systemName: "arrow.up")) { _ in
                    actions.push(branch: name)
                })
            }
        } else if !remoteNames.isEmpty {
            items.append(UIAction(title: L("Publish %@…", "\(name)"), image: UIImage(systemName: "icloud.and.arrow.up")) { _ in
                actions.publish(branch: name)
            })
        }
        return items.isEmpty ? nil : UIMenu(title: L("Upstream"), options: .displayInline, children: items)
    }

    /// ブランチの GitHub の節（macOS のサイドバーの右クリックと Repository メニュー）: 開いているプルリクエストがあれば
    /// それを開き、なければ作る。ブランチのページを開く。
    private func gitHubItems(_ name: String, actions: RepositoryActions) -> UIMenu? {
        guard actions.gitHub != nil else { return nil }
        var items: [UIMenuElement] = []
        if let pr = pullRequests.first(where: { $0.headRefName == name }) {
            items.append(UIAction(title: L("Open Pull Request #%ld", Int(pr.number)), image: UIImage(systemName: "arrow.triangle.pull")) { _ in
                if let url = URL(string: pr.url) { UIApplication.shared.open(url) }
            })
        } else if actions.canCreatePullRequest(from: name, defaultBranch: defaultBranchName) {
            items.append(UIAction(title: L("Create Pull Request…"), image: UIImage(systemName: "arrow.triangle.pull")) { _ in
                actions.createPullRequest(from: name)
            })
        }
        items.append(UIAction(title: L("Open on GitHub"), image: UIImage(systemName: "safari")) { _ in actions.openOnGitHub(branch: name) })
        return UIMenu(options: .displayInline, children: items)
    }

    /// 既定のブランチの手元の名前（`origin/main` なら `main`）。
    private var defaultBranchName: String? {
        guard let base = branchGroups?.base else { return nil }
        let locals = refs?.items.filter { $0.kind == .local }.map(\.name) ?? []
        return locals.contains(base) ? base : base.split(separator: "/", maxSplits: 1).last.map(String.init)
    }

    private func refMenu(_ item: Item) -> UIContextMenuConfiguration? {
        guard let actions, let refs else { return nil }
        let name = item.name
        let head = refs.headBranch
        let locals = Set(refs.items.filter { $0.kind == .local }.map(\.name))
        var children: [UIMenuElement] = []
        func checkout(_ target: RepositoryActions.CheckoutTarget) {
            children.append(UIAction(title: L("Checkout %@", name), image: UIImage(systemName: "arrow.right.circle")) { _ in
                actions.checkout(target)
            })
        }
        switch item.section {
        case .branches:
            if name != head { checkout(.branch(name)) }
            children.append(UIAction(title: "Show Status", image: UIImage(systemName: "info.circle")) { [weak self] _ in
                guard let self, let path = data.indexPath(for: item), let cell = collectionView.cellForItem(at: path) else { return }
                showBranchStatus(name, from: cell)
            })
            // 上流の節は Current Branch の節のすぐ下（macOS と同じ並び。下に置くと iPhone ではメニューの外に隠れる）。
            if let upstream = upstreamItems(name, actions: actions) { children.append(upstream) }
            // GitHub の節も上の方に（iPhone では長いメニューの下が隠れる）。
            if let gitHub = gitHubItems(name, actions: actions) { children.append(gitHub) }
            children.append(UIMenu(options: .displayInline, children: manageItems(name, actions: actions)))
            children.append(UIAction(title: L("Rename…"), image: UIImage(systemName: "pencil")) { _ in actions.renameBranch(name) })
            children.append(UIAction(title: L("Compare with Previous Version"), image: UIImage(systemName: "rectangle.split.2x1")) { _ in
                actions.onRangeDiff?(nil, name)
            })
            // ほかの worktree が checkout しているブランチは、そこを開く。していなければ新しい worktree で checkout できる。
            if let other = worktrees.first(where: { $0.branch == name && !$0.current }) {
                children.append(UIAction(title: L("Open Worktree “%@”", other.name), image: UIImage(systemName: "folder")) { _ in
                    actions.onOpenWorktree?(other.path)
                })
            } else if name != head {
                children.append(UIAction(title: "Check Out in New Worktree…", image: UIImage(systemName: "folder.badge.plus")) { _ in
                    actions.newWorktree(from: name, existingBranch: true)
                })
            }
            if name != head {
                children.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Delete %@…", "\(name)"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                        actions.deleteBranch(name)
                    },
                ]))
            }
        case .remotes:
            guard !name.hasSuffix("/HEAD") else { return nil }
            // 同じ名前の手元のブランチがあれば git は作るのを断るので、そのブランチへ移る（今のブランチなら Checkout はない）。
            let local = String(name.split(separator: "/", maxSplits: 1).last ?? "")
            if locals.contains(local) {
                if local != head { children.append(UIAction(title: L("Checkout %@", local), image: UIImage(systemName: "arrow.right.circle")) { _ in
                    actions.checkout(.branch(local))
                }) }
            } else {
                checkout(.track(name))
            }
        case .tags:
            guard let target = item.target else { return nil }
            checkout(.detach(oid: target.map { String(format: "%02x", $0) }.joined(), name: name))
            children += actions.tagMenu(name, remotes: remoteNames, tagRemotes: tagRemotes)
        case .workspace, .subtrees, .submodules:
            return nil
        }
        // History に出す範囲（macOS のサイドバーで ref を選ぶ・⌘ で足す）。
        let kind: RefKind? = switch item.section {
        case .branches: .local
        case .remotes: .remote
        case .tags: .tag
        default: nil
        }
        let scopeMenu = kind.flatMap { kind in
            history.map { UIMenu(title: "History", options: .displayInline,
                                 children: $0.scopeItems(for: .init(kind: kind, name: name), target: item.target)) }
        }
        // 今のブランチに: この ref で今のブランチを書き換える（macOS の「Current Branch」の節）。
        if item.section != .branches || name != head {
            let current = head ?? "HEAD"
            var rewrite: [UIMenuElement] = [
                UIAction(title: L("Merge %@ into %@…", "\(name)", "\(current)"), image: UIImage(systemName: "arrow.triangle.merge")) { _ in
                    actions.merge(name, into: current)
                },
                UIAction(title: L("Rebase %@ onto %@…", "\(current)", "\(name)"), image: UIImage(systemName: "arrow.up.and.down.text.horizontal")) { _ in
                    actions.rebase(current, onto: name)
                },
            ]
            if let target = item.target {
                let hex = target.map { String(format: "%02x", $0) }.joined()
                rewrite.append(UIAction(title: L("Reset %@ to %@…", "\(current)", "\(name)"), image: UIImage(systemName: "arrow.counterclockwise")) { _ in
                    actions.reset(to: hex, label: name)
                })
            }
            children.insert(UIMenu(title: L("Current Branch (%@)", "\(current)"), identifier: RepositoryViewController.currentBranchMenu, options: .displayInline,
                                   children: rewrite),
                            at: min(children.count, 1))
        }
        // 上の方に置く（iPhone では長いメニューの下が隠れる）。Checkout と Current Branch の節のすぐ下。
        // 書き出す（macOS の ref の右クリックの Export Archive…）。
        if kind != nil, let target = item.target {
            let hex = target.map { String(format: "%02x", $0) }.joined()
            children.append(UIMenu(options: .displayInline, children: [
                UIAction(title: L("Export Archive…"), image: UIImage(systemName: "archivebox")) { _ in
                    actions.exportArchive(commit: hex, label: name)
                },
                UIAction(title: L("Save as Bundle…"), image: UIImage(systemName: "shippingbox")) { _ in
                    let prefix = switch kind {
                    case .local: "refs/heads/"
                    case .remote: "refs/remotes/"
                    default: "refs/tags/"
                    }
                    actions.saveBundle(refs: [prefix + name], names: [name], label: name)
                },
            ]))
        }
        if let scopeMenu {
            let index = children.firstIndex { ($0 as? UIMenu)?.identifier == RepositoryViewController.currentBranchMenu }.map { $0 + 1 }
                ?? min(children.count, 1)
            children.insert(scopeMenu, at: index)
        }
        // まとめて扱うために選ぶ（上の方に。iPhone では長いメニューの下が隠れる）。
        if Self.selectable(item) {
            children.insert(UIAction(title: "Select", image: UIImage(systemName: "checkmark.circle")) { [weak self] _ in
                self?.startSelecting(item)
            }, at: item.section == .tags || item.section == .remotes || item.name != refs.headBranch ? min(children.count, 1) : 0)
        }
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: children) })
    }

    // MARK: - いくつも選ぶ（macOS のサイドバーの ⌘・⇧ クリック）

    /// まとめて扱える行: ブランチ・リモートブランチ・タグ（フォルダ・リモートそのもの・HEAD は除く）。
    private static func selectable(_ item: Item) -> Bool {
        guard item.target != nil, !item.isRemote else { return false }
        switch item.section {
        case .branches, .tags: return true
        case .remotes: return !item.name.hasSuffix("/HEAD")
        default: return false
        }
    }

    /// 長押しの Select から: その行を選んだ形で、選ぶ形に入る。下の帯に数と、まとめての操作のメニュー。
    /// 選ぶ前の下の帯（iOS 26 では絞り込みの欄が帯にある）。選び終えたら戻す。
    private var toolbarBeforeSelecting: (items: [UIBarButtonItem]?, hidden: Bool)?

    private func startSelecting(_ item: Item) {
        if toolbarBeforeSelecting == nil {
            toolbarBeforeSelecting = (toolbarItems, navigationController?.isToolbarHidden ?? true)
        }
        collectionView.allowsMultipleSelectionDuringEditing = true
        setEditing(true, animated: true)
        for path in collectionView.indexPathsForSelectedItems ?? [] { collectionView.deselectItem(at: path, animated: false) }
        if let path = data.indexPath(for: item) { collectionView.selectItem(at: path, animated: false, scrollPosition: []) }
        navigationController?.setToolbarHidden(false, animated: true)
        updateSelectionBar()
    }

    private func stopSelecting() {
        setEditing(false, animated: true)
        if let saved = toolbarBeforeSelecting {
            setToolbarItems(saved.items, animated: true)
            navigationController?.setToolbarHidden(saved.hidden, animated: true)
            toolbarBeforeSelecting = nil
        }
        for path in collectionView.indexPathsForSelectedItems ?? [] { collectionView.deselectItem(at: path, animated: false) }
        select(page)
    }

    /// 選んだ ref（上から）。
    private var selectedRefs: [Item] {
        (collectionView.indexPathsForSelectedItems ?? []).sorted().compactMap { data.itemIdentifier(for: $0) }.filter(Self.selectable)
    }

    private func updateSelectionBar() {
        let count = selectedRefs.count
        let label = UILabel()
        label.text = L("%ld Selected", Int(count))
        label.font = .preferredFont(forTextStyle: .subheadline)
        let more = UIBarButtonItem(image: UIImage(systemName: "ellipsis.circle"), menu: UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] done in done(self?.selectionMenu() ?? []) },
        ]))
        more.isEnabled = count > 1
        more.accessibilityLabel = "Actions for the Selected Refs"
        toolbarItems = [
            UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in self?.stopSelecting() }),
            .flexibleSpace(), UIBarButtonItem(customView: label), .flexibleSpace(), more,
        ]
    }

    /// 選んだ ref をまとめて扱う項目（macOS と同じ）: 名前のコピー、今のブランチへの merge（octopus）、bundle。
    /// ローカルブランチだけならお気に入り・アーカイブ・Push・削除、タグだけなら Push・Replace・削除。
    private func selectionMenu() -> [UIMenuElement] {
        let selected = selectedRefs
        guard selected.count > 1, let actions, let refs else { return [] }
        let head = refs.headBranch
        let names = selected.map(\.name)
        var top: [UIMenuElement] = [
            UIAction(title: L("Copy %ld Names", Int(names.count)), image: UIImage(systemName: "doc.on.doc")) { _ in
                UIPasteboard.general.string = names.joined(separator: "\n")
            },
        ]
        // 今のブランチ以外を、選んだ順（上から）に 1 つのコミットで merge する。
        let sources: [MergeSource] = selected.compactMap { item in
            switch item.section {
            case .branches where item.name != head: MergeSource(rev: item.name, kind: .branch)
            case .remotes: MergeSource(rev: item.name, kind: .remoteBranch)
            case .tags: MergeSource(rev: item.name, kind: .tag)
            default: nil
            }
        }
        if sources.count > 1 {
            top.append(UIAction(title: "Merge \(sources.count) into \(head ?? "HEAD")…", image: UIImage(systemName: "arrow.triangle.merge")) { _ in
                actions.mergeSeveral(sources, into: head)
            })
        }
        let full = selected.map { item in
            (item.section == .branches ? "refs/heads/" : item.section == .remotes ? "refs/remotes/" : "refs/tags/") + item.name
        }
        top.append(UIAction(title: L("Save %ld as Bundle…", Int(full.count)), image: UIImage(systemName: "shippingbox")) { _ in
            actions.saveBundle(refs: full, names: names, label: names[0])
        })
        var menu: [UIMenuElement] = [UIMenu(options: .displayInline, children: top)]
        if selected.allSatisfy({ $0.section == .branches }) {
            let order = pinnedOrder
            let allPinned = names.allSatisfy(order.contains)
            let archived = Set((branchGroups?.branches ?? []).filter(\.archived).map(\.name))
            let allArchived = names.allSatisfy(archived.contains)
            let reload: () -> Void = { [weak self] in self?.reloadBranchGroups() }
            var manage: [UIMenuElement] = [
                UIAction(title: allPinned ? L("Remove %ld from Favorites", Int(names.count)) : L("Add %ld to Favorites", Int(names.count)),
                         image: UIImage(systemName: allPinned ? "star.slash" : "star")) { _ in
                    // お気に入りの順を 1 から振り直す（外したものは消す）。
                    let kept = allPinned ? order.filter { !names.contains($0) } : order + names.filter { !order.contains($0) }
                    var commands = kept.enumerated().map { i, name -> [String: Any] in
                        ["op": "configSet", "key": "branch.\(name).amonhenPinned", "value": "\(i + 1)"]
                    }
                    if allPinned { commands += names.map { ["op": "configSet", "key": "branch.\($0).amonhenPinned", "value": NSNull()] } }
                    actions.perform(commands, failure: "Couldn’t change Favorites", succeeded: reload)
                },
                UIAction(title: allArchived ? L("Unarchive %ld Branches", Int(names.count)) : L("Archive %ld Branches", Int(names.count)),
                         image: UIImage(systemName: allArchived ? "tray.and.arrow.up" : "archivebox")) { _ in
                    actions.perform(names.map {
                        ["op": "configSet", "key": "branch.\($0).amonhenArchived", "value": allArchived ? NSNull() : "true"]
                    }, failure: "Couldn’t archive the branches", succeeded: reload)
                },
            ]
            // 上流より先にだけあるブランチは、まとめて上流へ Push する。
            let items = names.compactMap { name in refs.items.first { $0.kind == .local && $0.name == name } }
            if items.count == names.count, items.allSatisfy({ $0.detail != nil && !$0.gone && $0.ahead > 0 && $0.behind == 0 }) {
                manage.append(UIAction(title: L("Push %ld Branches…", Int(items.count)), image: UIImage(systemName: "arrow.up")) { _ in
                    actions.pushBranches(items)
                })
            }
            menu.append(UIMenu(options: .displayInline, children: manage))
            // 今のブランチと、ほかの worktree が checkout しているブランチは消せない（git が断る）。
            if names.allSatisfy({ name in name != head && !worktrees.contains { $0.branch == name && !$0.current } }) {
                menu.append(UIMenu(options: .displayInline, children: [
                    UIAction(title: L("Delete %ld Branches…", Int(names.count)), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                        actions.deleteBranches(names)
                    },
                ]))
            }
        }
        if selected.allSatisfy({ $0.section == .tags }) {
            menu += actions.severalTagsMenu(names, remotes: remoteNames, tagRemotes: tagRemotes)
        }
        return menu
    }

    override func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard collectionView.isEditing else { return true }
        return data.itemIdentifier(for: indexPath).map(Self.selectable) ?? false
    }

    override func collectionView(_ collectionView: UICollectionView, didDeselectItemAt indexPath: IndexPath) {
        if collectionView.isEditing { updateSelectionBar() }
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if collectionView.isEditing { return updateSelectionBar() }
        guard let item = data.itemIdentifier(for: indexPath) else { return }
        if let w = item.worktree {
            // 開いている worktree は Working Copy を出す。ほかはその worktree をリポジトリとして開く。
            if w.current { return onWorkspace?(.workingCopy) ?? () }
            collectionView.deselectItem(at: indexPath, animated: true)
            if w.prunable == nil { actions?.onOpenWorktree?(w.path) }
        } else if item.section == .workspace, item.name == "Conflicts" {
            onConflicts?()
        } else if let pr = item.pullRequest {
            // プルリクエストのブランチが手元にあれば、History でそこを選ぶ（macOS と同じ）。
            collectionView.deselectItem(at: indexPath, animated: true)
            let refs = refs?.items ?? []
            let branch = refs.first { $0.kind == .remote && $0.name.hasSuffix("/" + pr.headRefName) }
                ?? refs.first { $0.kind == .local && $0.name == pr.headRefName }
            if let target = branch?.target { onSelect?(target) }
        } else if item.section == .workspace, item.hasChildren {
            collectionView.deselectItem(at: indexPath, animated: false)
            var snapshot = data.snapshot(for: item.section)
            if snapshot.isExpanded(item) { snapshot.collapse([item]) } else { snapshot.expand([item]) }
            data.apply(snapshot, to: item.section, animatingDifferences: true)
        } else if item.section == .workspace {
            onWorkspace?(Self.page(of: item))
        } else if item.section == .subtrees {
            collectionView.deselectItem(at: indexPath, animated: true)
        } else if item.section == .submodules, indexPath.item > 0 {
            // submodule の行は、取り出してあればそのリポジトリとして開く（TUI の Enter と同じ）。
            collectionView.deselectItem(at: indexPath, animated: true)
            if submoduleStates[item.name]?.initialized != false { actions?.openSubmodule(item.name) }
        } else if let target = item.target {
            onSelect?(target)
        } else if item.hasChildren {
            // フォルダ（分け方・名前・リモート）の行は、どこを押しても開閉する（選んだままにしない）。
            collectionView.deselectItem(at: indexPath, animated: false)
            var snapshot = data.snapshot(for: item.section)
            if snapshot.isExpanded(item) { snapshot.collapse([item]) } else { snapshot.expand([item]) }
            data.apply(snapshot, to: item.section, animatingDifferences: true)
        }
    }
}

/// 右の列。コミットの見出し（件名・作者・日時・ID・親）、メッセージ、変わったファイル。
final class CommitDetailViewController: UITableViewController, UISearchResultsUpdating, UISearchBarDelegate {
    var repository: Repository?
    /// ファイルの長押しの File History・Blame・別の版に戻す。
    var fileTools: FileToolHost?
    /// 親・子の行を押したとき（History のその行を選ぶ）。
    var onGoTo: ((Data) -> Void)?
    /// 子（History にあるコミットのうち、これを親に持つもの）。
    private var childCommits: [String] = []
    /// origin の URL（本文の `#123` をそのホストの issue へのリンクにする）。
    private var originURL: String?
    private var commit: Data?
    /// stash を出している（中身は土台からの変更、未追跡のファイルも）。
    private var stash = false
    private var info: CommitInfo?
    private var changes: CommitChanges?
    private var failure: String?
    /// 変わったファイルを木で出す（macOS の History の List / Tree と同じく、覚えておく）。
    private var asTree = UserDefaults.standard.bool(forKey: "historyFileTree")
    /// 木で畳んだフォルダ（パス）。
    private var folded: Set<String> = []
    /// Files の節の行: フォルダか、ファイル（`changes.items` の番号）。木でなければファイルだけ。
    private enum FileRow { case folder(path: String, name: String, depth: Int, count: Int), file(index: Int, depth: Int) }
    private var fileRows: [FileRow] = []
    /// メッセージの訳（macOS の Show the Message Translated）。訳している途中（AI なら流れてきた途中の訳）・
    /// 訳（訳したものの名前つき）・失敗。nil なら原文。
    private enum Translation { case working(String?), done(String, engine: String), failed(String) }
    /// 出している訳（途中の訳も）。
    private var translatedText: String? {
        switch translation {
        case let .done(text, _): text
        case let .working(text): text
        default: nil
        }
    }
    private var translation: Translation?
    private var translationTask: Task<Void, Never>?
    /// Apple の翻訳の口（iOS 18 から。型は `AppleTranslationHost`）。
    private var appleTranslation: AnyObject?
    private let dates: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    init() {
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        tableView.register(MessageCell.self, forCellReuseIdentifier: "message")
        if #available(iOS 18.0, *) {
            let host = AppleTranslationHost()
            addChild(host.controller)
            tableView.addSubview(host.controller.view)
            host.controller.didMove(toParent: self)
            appleTranslation = host
        }
        updateTitle()
        // 作者のアバターを読み終えたら、その行を描き直す。
        Avatars.shared.onLoad.append { [weak self] email in
            guard let self, isViewLoaded, info?.authorEmail.lowercased() == email,
                  tableView.numberOfSections > Section.header.rawValue, tableView.numberOfRows(inSection: Section.header.rawValue) > 1
            else { return }
            tableView.reloadRows(at: [IndexPath(row: 1, section: Section.header.rawValue)], with: .none)
        }
        // Show Avatars を切り替えたら、作者の行を描き直す。
        NotificationCenter.default.addObserver(forName: HistoryDisplay.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isViewLoaded, self.info != nil,
                      self.tableView.numberOfSections > Section.header.rawValue,
                      self.tableView.numberOfRows(inSection: Section.header.rawValue) > 1
                else { return }
                self.tableView.reloadRows(at: [IndexPath(row: 1, section: Section.header.rawValue)], with: .none)
            }
        }
        // Find inside the details（macOS の ⌘F）: 件名・作者・本文・ファイル名の一致に色を付け、最初の一致へ送る。
        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "Find in Details"
        search.searchBar.autocapitalizationType = .none
        search.searchBar.delegate = self
        // 探している間も帯（次・前のボタン）を出したままにする。
        search.hidesNavigationBarDuringPresentation = false
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = true
        navigationItem.leftItemsSupplementBackButton = true
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        updateExpandButton()
    }

    /// ⤢: 詳細を窓いっぱいに広げる・戻す（macOS の詳細の欄の ⤢）。列が並んでいるとき（iPad など）だけ。
    private func updateExpandButton() {
        guard let split = splitViewController, !split.isCollapsed else {
            if navigationItem.leftBarButtonItem != nil { navigationItem.leftBarButtonItem = nil }
            return
        }
        let expanded = split.displayMode == .secondaryOnly
        let symbol = expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right"
        if navigationItem.leftBarButtonItem?.image == UIImage(systemName: symbol) { return }
        let item = UIBarButtonItem(image: UIImage(systemName: symbol), primaryAction: UIAction { [weak self] _ in
            guard let split = self?.splitViewController else { return }
            UIView.animate(withDuration: 0.25) {
                split.preferredDisplayMode = split.displayMode == .secondaryOnly ? .twoBesideSecondary : .secondaryOnly
            }
            self?.updateExpandButton()
        })
        item.accessibilityLabel = expanded ? "Restore Columns" : "Expand Details"
        navigationItem.leftBarButtonItem = item
    }

    /// 今の一致の行（macOS の Find の次・前）。その行の一致は濃い色で出す。
    private var currentFind: IndexPath?

    /// 一致する行（上から順）。
    private func findMatches() -> [IndexPath] {
        guard !findText.isEmpty, info != nil else { return [] }
        var result: [IndexPath] = []
        for section in 0..<tableView.numberOfSections {
            for row in 0..<tableView.numberOfRows(inSection: section) {
                let path = IndexPath(row: row, section: section)
                if texts(at: path).contains(where: { $0.localizedCaseInsensitiveContains(findText) }) { result.append(path) }
            }
        }
        return result
    }

    /// 次（`forward`）か前の一致の行へ送る。端では反対の端へ回る。
    private func stepFind(forward: Bool) {
        let matches = findMatches()
        guard !matches.isEmpty else { return updateFindButtons() }
        let next: IndexPath
        if let current = currentFind {
            next = forward ? (matches.first { $0 > current } ?? matches[0]) : (matches.last { $0 < current } ?? matches[matches.count - 1])
        } else {
            next = forward ? matches[0] : matches[matches.count - 1]
        }
        let old = currentFind
        currentFind = next
        tableView.reloadRows(at: [old, next].compactMap { $0 }.filter { $0.section < tableView.numberOfSections
            && $0.row < tableView.numberOfRows(inSection: $0.section) }, with: .none)
        tableView.scrollToRow(at: next, at: .middle, animated: true)
        updateFindButtons()
    }

    /// 探している間の帯のボタン: 何件目か・前・次。
    private func updateFindButtons() {
        guard isViewLoaded else { return }
        let matches = findMatches()
        guard !findText.isEmpty else { navigationItem.rightBarButtonItems = nil; return }
        let up = UIBarButtonItem(image: UIImage(systemName: "chevron.up"), primaryAction: UIAction { [weak self] _ in self?.stepFind(forward: false) })
        up.accessibilityLabel = "Previous Match"
        let down = UIBarButtonItem(image: UIImage(systemName: "chevron.down"), primaryAction: UIAction { [weak self] _ in self?.stepFind(forward: true) })
        down.accessibilityLabel = "Next Match"
        up.isEnabled = !matches.isEmpty
        down.isEnabled = !matches.isEmpty
        let position = currentFind.flatMap { matches.firstIndex(of: $0) }
        let count = UIBarButtonItem(title: matches.isEmpty ? L("Not Found") : position.map { L("%ld of %ld", $0 + 1, matches.count) } ?? L("%ld Found", matches.count))
        count.isEnabled = false
        navigationItem.rightBarButtonItems = [down, up, count]
    }

    /// Return で次の一致へ。
    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        stepFind(forward: true)
    }

    /// 探している語（空なら探していない）。
    private var findText = ""

    func updateSearchResults(for searchController: UISearchController) {
        let text = searchController.searchBar.text ?? ""
        guard text != findText else { return }
        findText = text
        currentFind = findMatches().first
        tableView.reloadData()
        updateFindButtons()
        if let currentFind { tableView.scrollToRow(at: currentFind, at: .middle, animated: true) }
    }

    /// 行に出す文字（探す対象）。
    private func texts(at path: IndexPath) -> [String] {
        guard let info else { return [] }
        switch Section(rawValue: path.section)! {
        case .header:
            switch path.row {
            case 0: return [subject]
            case 1: return [info.author, info.authorEmail]
            case 2: return [info.oid]
            default: return []
            }
        case .message: return [body ?? ""]
        case .files:
            switch fileRows[path.row] {
            case let .folder(_, name, _, _): return [name]
            case let .file(index, _): return [changes?.items[index].label ?? ""]
            }
        }
    }

    private static let revScheme = "amonhen-rev:"

    /// 本文（トレーラーを除く）と、その後に「キー: 値」で並べたトレーラー。URL・コミット ID・`#123` はリンクに
    /// （macOS の詳細と同じ）。探している語には色を付ける。
    private func messageText(current: Bool) -> NSAttributedString {
        let font = UIFont.preferredFont(forTextStyle: .callout)
        let text = NSMutableAttributedString()
        let trailers = info?.trailers ?? []
        // トレーラーは本文の最後の段落（訳しているときは訳した本文）。
        let main = mainBody
        if !main.isEmpty {
            text.append(marked(main.trimmingCharacters(in: .newlines), font: font, current: current))
        }
        let small = UIFont.preferredFont(forTextStyle: .footnote)
        for (i, trailer) in trailers.enumerated() {
            if text.length > 0 { text.append(NSAttributedString(string: i == 0 ? "\n\n" : "\n", attributes: [.font: small])) }
            text.append(NSAttributedString(string: "\(trailer.key): ", attributes: [
                .font: UIFont.systemFont(ofSize: small.pointSize, weight: .medium), .foregroundColor: UIColor.secondaryLabel,
            ]))
            let value = NSMutableAttributedString(attributedString: marked(trailer.value, font: small, current: current))
            value.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: NSRange(location: 0, length: value.length))
            text.append(value)
        }
        linkReferences(in: text)
        return text
    }

    /// URL・コミット ID（7〜40 桁の 16 進）・`#番号`（origin が GitHub・GitLab などのとき）をリンクにする。
    private func linkReferences(in text: NSMutableAttributedString) {
        let string = text.string, ns = string as NSString
        let all = NSRange(location: 0, length: ns.length)
        if let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            for match in detector.matches(in: string, range: all) {
                if let url = match.url { text.addAttribute(.link, value: url, range: match.range) }
            }
        }
        let free = { (range: NSRange) in text.attribute(.link, at: range.location, effectiveRange: nil) == nil }
        if let regex = try? NSRegularExpression(pattern: "(?<![0-9A-Za-z/])[0-9a-f]{7,40}(?![0-9A-Za-z])") {
            for match in regex.matches(in: string, range: all) where free(match.range) {
                text.addAttribute(.link, value: Self.revScheme + ns.substring(with: match.range), range: match.range)
            }
        }
        if let web = Self.webURL(originURL),
           let regex = try? NSRegularExpression(pattern: "(?<![0-9A-Za-z&])#([0-9]+)\\b") {
            for match in regex.matches(in: string, range: all) where free(match.range) {
                let path = web.host?.contains("gitlab") == true ? "-/issues" : "issues"
                text.addAttribute(.link, value: web.appendingPathComponent("\(path)/\(ns.substring(with: match.range(at: 1)))"),
                                  range: match.range)
            }
        }
    }

    /// `git@github.com:a/b.git`・`ssh://git@host/a/b`・`https://host/a/b.git` を、ブラウザで開ける URL にする
    /// （macOS の `CommitHeaderRenderer.webURL` と同じ）。
    static func webURL(_ remote: String?) -> URL? {
        guard var s = remote?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return nil }
        if s.hasSuffix(".git") { s.removeLast(4) }
        if s.hasPrefix("http://") || s.hasPrefix("https://") { return URL(string: s) }
        if s.hasPrefix("ssh://") {
            s.removeFirst("ssh://".count)
            guard let slash = s.firstIndex(of: "/") else { return nil }
            var host = String(s[..<slash])
            if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
            if let colon = host.firstIndex(of: ":") { host = String(host[..<colon]) }
            return URL(string: "https://\(host)\(s[slash...])")
        }
        guard let colon = s.firstIndex(of: ":"), !s.contains("://") else { return nil }
        var host = String(s[..<colon])
        if let at = host.lastIndex(of: "@") { host = String(host[host.index(after: at)...]) }
        let path = s[s.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return URL(string: "https://\(host)/\(path)")
    }

    /// 本文のリンクを押した: コミット ID はそのコミットへ、ほかはブラウザで。
    private func open(link: URL) {
        let s = link.absoluteString
        guard s.hasPrefix(Self.revScheme) else { return UIApplication.shared.open(link) }
        let rev = String(s.dropFirst(Self.revScheme.count))
        guard let repository else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let hex = try? repository.resolveCommit(rev)
            DispatchQueue.main.async { [weak self] in
                if let hex, let id = Data(hex: hex) { self?.onGoTo?(id) }
            }
        }
    }

    /// 一致する所に色を付けた文字。
    private func marked(_ text: String, font: UIFont, current: Bool = false) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: UIColor.label])
        guard !findText.isEmpty else { return result }
        var range = text.startIndex..<text.endIndex
        while let found = text.range(of: findText, options: [.caseInsensitive, .diacriticInsensitive], range: range) {
            result.addAttribute(.backgroundColor, value: current ? UIColor.systemOrange : UIColor.systemYellow.withAlphaComponent(0.5),
                                range: NSRange(found, in: text))
            range = found.upperBound..<text.endIndex
        }
        return result
    }

    func show(commit: Data, stash: Bool = false) {
        guard commit != self.commit || stash != self.stash, let repository else { return }
        self.commit = commit
        self.stash = stash
        resetTranslation()
        info = nil
        changes = nil
        fileRows = []
        childCommits = []
        failure = nil
        updateTitle()
        tableView?.reloadData()
        let oid = commit.map { String(format: "%02x", $0) }.joined()
        DispatchQueue.global(qos: .userInitiated).async {
            let info = Result { try repository.commitInfo(oid: oid) }
            let changes = Result { try stash ? repository.stashChanges(of: commit) : repository.changes(of: commit) }
            let extras = stash ? nil : try? repository.commitExtras(oid: oid)
            DispatchQueue.main.async { [self] in
                guard self.commit == commit else { return }
                self.childCommits = extras?.children ?? []
                self.originURL = extras?.originUrl
                self.info = try? info.get()
                self.changes = try? changes.get()
                folded = []
                buildFileRows()
                if case let .failure(error) = info { failure = "\(error)" }
                updateTitle()
                tableView.reloadData()
                currentFind = findMatches().first
                if currentFind != nil { tableView.reloadData() }
                updateFindButtons()
            }
        }
    }

    private func updateTitle() {
        guard isViewLoaded else { return }
        title = info.map { String($0.oid.prefix(10)) } ?? (commit == nil ? "No Commit Selected" : nil)
    }

    private var subject: String {
        if let text = translatedText { return text.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? "" }
        return info.map { $0.message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? "" } ?? ""
    }

    /// 本文のうちトレーラーの前まで（訳すのはここと件名。トレーラーはそのまま）。
    private var mainBody: String {
        if let text = translatedText {
            let parts = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            return parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }
        let body = self.body ?? ""
        guard !(info?.trailers ?? []).isEmpty else { return body }
        return body.range(of: "\n\n", options: .backwards).map { String(body[..<$0.lowerBound]) } ?? ""
    }

    // MARK: - 翻訳

    /// 訳せるとき（Apple の翻訳がある iOS で、stash ではないコミットを出している）。
    /// AI の入力の箱の「＋」: 出しているコミット（メッセージと差分）を添える。何も出していなければ nil。
    func assistantAttachment() -> AssistantAttachmentSource? {
        guard let info, let changes else { return nil }
        let short = String(info.oid.prefix(8))
        let message = info.message
        let subject = message.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? ""
        return AssistantAttachmentSource(title: L("Selected Commit (%@)", short), symbol: "point.3.connected.trianglepath.dotted") {
            let diff = await Task.detached(priority: .userInitiated) { () -> String in
                var out = ""
                for i in changes.items.indices where out.utf8.count < DiffText.limit {
                    if let d = try? changes.diff(at: i) { out += DiffText.make(d, path: changes.items[i].path) }
                }
                return out
            }.value
            let name = subject.isEmpty ? short : "\(short) \(subject)"
            return AssistFile(path: name, text: "# メッセージ\n\(message)\n\n# 差分\n\(diff)")
        }
    }

    /// 訳せるか（Apple の翻訳なら翻訳の口があるとき。macOS と同じく、使えるものがなければ出さない）。
    var canTranslate: Bool {
        guard info != nil, !stash, let engine = Translator.engine else { return false }
        return engine == .ai || appleTranslation != nil
    }
    /// 訳を出しているか（メニューの題を Show Original にする）。
    var showsTranslation: Bool { translation != nil }

    private func resetTranslation() {
        translationTask?.cancel()
        translationTask = nil
        translation = nil
    }

    /// 件名の「訳す」・長押し・⌃⌘T: 訳して出す。訳を出していれば原文に戻す。
    @objc func translateMessage() {
        if translation != nil {
            resetTranslation()
            tableView.reloadData()
            return
        }
        guard canTranslate, let info, let engine = Translator.engine else { return }
        let original = mainBody
        let message = subject + (original.isEmpty ? "" : "\n\n" + original)
        guard !message.isEmpty else { return }
        let oid = info.oid, repository = repository
        // 許可を聞いている間に押し直しても、もう一つは始めない。
        guard translationTask == nil else { return }
        let name = engine == .apple ? L("Apple Translation") : AssistSettings.assistant.title
        translationTask = Task { [weak self] in
            // 外に送る AI なら、このリポジトリで初めて使うときに確かめてから訳し始める（macOS と同じ）。
            if engine == .ai, let repository,
               !(await Assistant.confirm(repository, summary: L("The message (%ld characters)", message.count))) {
                self?.translationTask = nil
                return
            }
            guard let self, !Task.isCancelled, self.info?.oid == oid else { return }
            translation = .working(nil)
            tableView.reloadData()
            let result: Translation
            do {
                switch engine {
                case .apple:
                    guard #available(iOS 18.0, *), let host = appleTranslation as? AppleTranslationHost else { return }
                    result = .done(try await host.translate(message), engine: name)
                case .ai:
                    let text = try await Assistant.run(.translate, variables: ["message": message], repository: repository) { [weak self] partial in
                        guard let self, self.info?.oid == oid, case .working = self.translation else { return }
                        self.translation = .working(partial)
                        self.tableView.reloadData()
                    }
                    result = .done(text, engine: name)
                }
            } catch {
                guard !(error is CancellationError) else { return }
                result = .failed((error as? Translator.Failure)?.description ?? (error as? Assistant.Failure)?.description
                    ?? error.localizedDescription)
            }
            guard !Task.isCancelled, self.info?.oid == oid, translation != nil else { return }
            translation = result
            tableView.reloadData()
        }
    }

    private var body: String? {
        guard let message = info?.message else { return nil }
        let parts = message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count > 1 else { return nil }
        let text = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private enum Section: Int, CaseIterable { case header, message, files }

    override func numberOfSections(in tableView: UITableView) -> Int {
        info == nil ? (failure == nil ? 0 : 1) : Section.allCases.count
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        guard let info else { return 1 }
        switch Section(rawValue: section)! {
        case .header: return 3 + info.parents.count + childCommits.count
        case .message: return body == nil ? 0 : 1
        case .files: return fileRows.count
        }
    }

    // MARK: - List / Tree

    /// Files の節の行を作り直す。木では、フォルダを先に名前の順、続けてファイル。ファイルが 1 つもなくフォルダが
    /// 1 つだけのフォルダは、つないで 1 行にする（a/b/c）。
    private func buildFileRows() {
        guard let changes else { fileRows = []; return }
        guard asTree else {
            fileRows = changes.items.indices.map { .file(index: $0, depth: 0) }
            return
        }
        final class Node { var dirs: [String: Node] = [:]; var files: [Int] = []; var count = 0 }
        let root = Node()
        for (index, item) in changes.items.enumerated() {
            var node = root
            for part in item.path.split(separator: "/").dropLast().map(String.init) {
                let next = node.dirs[part] ?? Node()
                node.dirs[part] = next
                node = next
                node.count += 1
            }
            node.files.append(index)
        }
        var rows: [FileRow] = []
        func walk(_ node: Node, prefix: String, depth: Int) {
            for name in node.dirs.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                var child = node.dirs[name]!
                var label = name
                while child.files.isEmpty, child.dirs.count == 1, let (next, grandchild) = child.dirs.first {
                    label += "/" + next
                    child = grandchild
                }
                let path = prefix + label
                rows.append(.folder(path: path, name: label, depth: depth, count: child.count))
                if !folded.contains(path) { walk(child, prefix: path + "/", depth: depth + 1) }
            }
            let files = node.files.sorted { changes.items[$0].path.localizedStandardCompare(changes.items[$1].path) == .orderedAscending }
            rows += files.map { .file(index: $0, depth: depth) }
        }
        walk(root, prefix: "", depth: 0)
        fileRows = rows
    }

    /// Files の行のファイルの番号（フォルダなら nil）。
    private func fileIndex(_ row: Int) -> Int? {
        guard row < fileRows.count, case let .file(index, _) = fileRows[row] else { return nil }
        return index
    }

    override func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        guard info != nil, Section(rawValue: section) == .files, let changes else { return nil }
        var label = UIListContentConfiguration.groupedHeader()
        label.text = L("%ld Changed Files", changes.items.count)
        let header = UIListContentView(configuration: label)
        // 狭い列では見出しの文が縮む（ボタンと切り替えは縮めない）。どれも縮めてよいと、ボタンが 1 字ずつ折り返したり
        // 切り替えが潰れたりして、配置が決まらない（iPad で配置のくり返しからスタックがあふれて落ちた）。
        header.setContentHuggingPriority(.defaultLow, for: .horizontal)
        header.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let control = UISegmentedControl(items: [UIImage(systemName: "list.bullet")!, UIImage(systemName: "list.bullet.indent")!])
        control.selectedSegmentIndex = asTree ? 1 : 0
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        control.accessibilityLabel = "List or Tree"
        control.addAction(UIAction { [weak self, weak control] _ in
            guard let self, let control else { return }
            asTree = control.selectedSegmentIndex == 1
            UserDefaults.standard.set(asTree, forKey: "historyFileTree")
            buildFileRows()
            tableView.reloadSections([Section.files.rawValue], with: .automatic)
            updateFindButtons()
        }, for: .valueChanged)
        var views: [UIView] = [header, control]
        // All Files: このコミットの木（macOS の詳細の Changes ／ All Files）。stash にはない。
        if !stash, let repository, let commit {
            let all = UIButton(configuration: .plain(), primaryAction: UIAction(title: L("All Files")) { [weak self] _ in
                let page = CommitTreeViewController(repository: repository, commit: commit, changes: changes)
                self?.navigationController?.pushViewController(page, animated: true)
            })
            all.configuration?.titleLineBreakMode = .byTruncatingTail
            all.setContentHuggingPriority(.required, for: .horizontal)
            all.setContentCompressionResistancePriority(.required, for: .horizontal)
            views.insert(all, at: 1)
        }
        let stack = UIStackView(arrangedSubviews: views)
        stack.spacing = 8
        stack.alignment = .center
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 20)
        return stack
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard info != nil else { return nil }
        switch Section(rawValue: section)! {
        case .header: return nil
        case .message: return body == nil ? nil : L("Message")
        case .files: return changes.map { L("%ld Changed Files", $0.items.count) }
        }
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        cell.selectionStyle = .none
        cell.accessoryType = .none
        cell.accessoryView = nil
        var content = UIListContentConfiguration.valueCell()
        guard let info else {
            content = .cell()
            content.text = failure
            cell.contentConfiguration = content
            return cell
        }
        switch Section(rawValue: indexPath.section)! {
        case .header:
            switch indexPath.row {
            case 0:
                content = .cell()
                content.text = subject
                content.textProperties.font = .preferredFont(forTextStyle: .headline)
                // 訳している間と訳した後は、件名の下に状態を出す（macOS の件名の上の一行）。
                switch translation {
                case .working: content.secondaryText = L("Translating…")
                case let .done(_, engine): content.secondaryText = L("Translated with %@", engine)
                case let .failed(message):
                    content.secondaryText = message
                    content.secondaryTextProperties.color = .systemRed
                case nil: break
                }
                if translation != nil, content.secondaryTextProperties.color != .systemRed {
                    content.secondaryTextProperties.color = .secondaryLabel
                }
                content.secondaryTextProperties.font = .preferredFont(forTextStyle: .footnote)
                cell.accessoryView = canTranslate ? translateButton() : nil
            case 1:
                content = .subtitleCell()
                content.text = info.author
                content.secondaryText = "\(info.authorEmail) · \(dates.string(from: Date(timeIntervalSince1970: TimeInterval(info.authorTime))))"
                // 作者のアバター（GitHub か Gravatar。読むまでは頭文字の丸。macOS の詳細と同じ）。
                content.image = HistoryDisplay.showAvatars
                    ? Avatars.shared.circle(for: info.authorEmail, name: info.author, size: 32) : nil
                content.imageProperties.maximumSize = CGSize(width: 32, height: 32)
            case 2:
                content.text = L("Commit")
                content.secondaryText = info.oid
                content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
            default:
                // 親・子は押すとそのコミットへ（macOS の Go to Parent・Go to Child）。stash の親は History へ。
                let index = indexPath.row - 3
                let isParent = index < info.parents.count
                content.text = isParent ? "Parent" : "Child"
                content.secondaryText = String((isParent ? info.parents[index] : childCommits[index - info.parents.count]).prefix(10))
                content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
                if onGoTo != nil {
                    cell.selectionStyle = .default
                    cell.accessoryType = .disclosureIndicator
                }
            }
        case .message:
            let message = tableView.dequeueReusableCell(withIdentifier: "message", for: indexPath) as! MessageCell
            message.text.attributedText = messageText(current: indexPath == currentFind)
            message.onLink = { [weak self] url in self?.open(link: url) }
            return message
        case .files:
            cell.selectionStyle = .default
            switch fileRows[indexPath.row] {
            case let .folder(path, name, depth, count):
                // フォルダは押すと畳む・開く（数は中の変わったファイル）。
                content = .valueCell()
                content.text = name
                content.secondaryText = "\(count)"
                content.image = UIImage(systemName: folded.contains(path) ? "folder" : "folder.fill")
                content.imageProperties.tintColor = .secondaryLabel
                content.directionalLayoutMargins.leading += CGFloat(depth) * 18
                cell.accessoryView = UIImageView(image: UIImage(systemName: folded.contains(path) ? "chevron.right" : "chevron.down"))
                cell.accessoryView?.tintColor = .tertiaryLabel
            case let .file(index, depth):
                let item = changes!.items[index]
                cell.accessoryView = nil
                cell.accessoryType = .disclosureIndicator
                content = .cell()
                // 木ではファイルの名前だけ（名前を変えたら元のパスも）。
                content.text = asTree
                    ? (item.path as NSString).lastPathComponent + (item.oldPath.map { " ← \($0)" } ?? "")
                    : item.label
                content.textProperties.numberOfLines = 1
                content.textProperties.lineBreakMode = .byTruncatingHead
                let (symbol, color) = Self.mark(item.kind)
                content.image = UIImage(systemName: symbol)
                content.imageProperties.tintColor = color
                content.directionalLayoutMargins.leading += CGFloat(depth) * 18
            }
        }
        if !findText.isEmpty {
            let current = indexPath == currentFind
            if let text = content.text {
                content.attributedText = marked(text, font: content.textProperties.font, current: current)
            }
            if let text = content.secondaryText {
                let attributed = NSMutableAttributedString(attributedString: marked(text, font: content.secondaryTextProperties.font, current: current))
                attributed.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: NSRange(location: 0, length: attributed.length))
                content.secondaryAttributedText = attributed
            }
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        if let info, Section(rawValue: indexPath.section) == .header, indexPath.row >= 3 {
            tableView.deselectRow(at: indexPath, animated: true)
            let index = indexPath.row - 3
            let hex = index < info.parents.count ? info.parents[index] : childCommits[index - info.parents.count]
            if let id = Data(hex: hex) { onGoTo?(id) }
            return
        }
        guard info != nil, Section(rawValue: indexPath.section) == .files, let changes else { return }
        tableView.deselectRow(at: indexPath, animated: true)
        if case let .folder(path, _, _, _) = fileRows[indexPath.row] {
            if folded.remove(path) == nil { folded.insert(path) }
            buildFileRows()
            tableView.reloadSections([Section.files.rawValue], with: .automatic)
            return updateFindButtons()
        }
        guard let index = fileIndex(indexPath.row), let repository else { return }
        // 画像・SVG・Markdown・VectorDrawable は、1 つのファイルの画面で前後を絵や整形で見せる（macOS の差分の
        // プレビュー。iOS の縦に並べた差分には出せないので）。
        if CommitTreeViewController.previewable(changes.items[index].path) {
            let page = DiffViewController(changes: changes, index: index)
            page.imageBlobs = { (changes.blob(at: index, after: false), changes.blob(at: index, after: true)) }
            if let commit {
                page.previewImage = CommitTreeViewController.fileReader(repository: repository, commit: commit)
                page.drawableSource = CommitTreeViewController.drawableSource(repository: repository, commit: commit)
            }
            return navigationController?.pushViewController(page, animated: true) ?? ()
        }
        // macOS と同じく、全ファイルを縦に並べて押したファイルの見出しから見せる（見出しで畳む・開く）。
        let page = DiffViewController(stacking: changes, in: repository,
                                      title: subject.isEmpty ? L("Changes") : String(subject.prefix(60)), opening: index)
        page.stackedFileMenu = { [weak self] file in self?.fileMenu(file) }
        let message = info?.message ?? ""
        page.explainHunk = { [weak page] path, hunk in
            guard let page else { return }
            let index = changes.items.firstIndex { $0.path == path }
            AssistantViewController.explainHunk(
                path: path, hunk: hunk, message: message, file: index.map { i in { changes.blob(at: i, after: true) } },
                in: repository, from: page)
        }
        // 詳細を探しているなら、差分の中も同じ語で探す。
        page.initialFind = findText
        navigationController?.pushViewController(page, animated: true)
    }

    /// ファイルの長押し: Blame（このコミットの版）・File History・このコミットの版かその前の版に戻す・パスのコピー。
    /// 戻すのは stash ではないコミットだけ。このコミットで消したファイルには、このコミットの版はない。
    /// 件名の行末の「訳す」（訳していれば「原文に戻す」）。macOS では件名にマウスが乗ると出る。
    private func translateButton() -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = translation == nil ? L("Translate") : L("Show Original")
        configuration.image = translation == nil ? UIImage(systemName: "translate") : nil
        configuration.imagePadding = 4
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 0)
        configuration.buttonSize = .small
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.translateMessage() })
        button.sizeToFit()
        return button
    }

    override func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
        -> UIContextMenuConfiguration? {
        if info != nil, !stash, Section(rawValue: indexPath.section) == .message
            || (Section(rawValue: indexPath.section) == .header && indexPath.row == 0) {
            let title = translation == nil ? L("Show the Message Translated") : L("Show Original")
            let translates = canTranslate
            return UIContextMenuConfiguration(actionProvider: { [weak self] _ in
                var items: [UIMenuElement] = []
                if translates {
                    items.append(UIAction(title: title, image: UIImage(systemName: "translate")) { _ in self?.translateMessage() })
                }
                items.append(UIAction(title: L("AI: Explain This Commit"), image: UIImage(systemName: "sparkles")) { _ in
                    guard let self, let commit = self.commit, let repository = self.repository else { return }
                    AssistantViewController.explainCommit(commit, in: repository, from: self)
                })
                return UIMenu(children: items)
            })
        }
        guard info != nil, Section(rawValue: indexPath.section) == .files, let index = fileIndex(indexPath.row),
              let menu = fileMenu(index) else { return nil }
        return UIContextMenuConfiguration(actionProvider: { _ in UIMenu(children: menu) })
    }

    /// `index` 番目のファイルのメニュー（長押しと、差分の画面の見出しの ⋯ で同じ）。
    private func fileMenu(_ index: Int) -> [UIMenuElement]? {
        guard let changes, let repository, let tools = fileTools, let oid = info?.oid, index < changes.items.count else { return nil }
        let item = changes.items[index]
        let short = String(oid.prefix(8))
        let stash = self.stash
        do {
            var look: [UIMenuElement] = []
            if !item.isSubmodule {
                if item.kind != .deleted {
                    look.append(UIAction(title: L("Blame at %@", "\(short)"), image: UIImage(systemName: "text.line.first.and.arrowtriangle.forward")) { _ in
                        tools.blame(item.path, rev: oid, repository: repository)
                    })
                }
                look.append(UIAction(title: "File History", image: UIImage(systemName: "clock.arrow.circlepath")) { _ in
                    tools.fileHistory(item.path, repository: repository)
                })
            }
            var restore: [UIMenuElement] = []
            if !stash, !item.isSubmodule {
                if item.kind != .deleted {
                    restore.append(UIAction(title: L("Restore This Version…"), image: UIImage(systemName: "arrow.uturn.backward")) { _ in
                        tools.restore(item.path, [item.path], oid, false)
                    })
                }
                let paths = [item.oldPath, item.path].compactMap { $0 }
                restore.append(UIAction(title: L("Restore Version Before This Commit…")) { _ in
                    tools.restore(item.path, paths, oid + "^", true)
                })
            }
            return [
                UIMenu(options: .displayInline, children: look),
                UIMenu(options: .displayInline, children: restore),
                UIAction(title: L("Copy Path"), image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = item.path },
            ]
        }
    }

    /// 変わり方の印（macOS と同じ色: 足したら緑、消したら赤、変えたら橙、名前を変えたら青）。
    static func mark(_ kind: ChangeKind) -> (String, UIColor) {
        switch kind {
        case .added: ("plus.square.fill", .systemGreen)
        case .deleted: ("minus.square.fill", .systemRed)
        case .modified: ("pencil.circle.fill", .systemOrange)
        case .renamed: ("arrow.right.square.fill", .systemBlue)
        case .copied: ("doc.on.doc.fill", .systemBlue)
        }
    }
}

/// コミットのメッセージ（リンクを押せる、選んでコピーできる文字）。
final class MessageCell: UITableViewCell, UITextViewDelegate {
    let text = UITextView()
    var onLink: ((URL) -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        selectionStyle = .none
        text.isEditable = false
        text.isScrollEnabled = false
        text.backgroundColor = .clear
        text.textContainerInset = .zero
        text.textContainer.lineFragmentPadding = 0
        text.dataDetectorTypes = []
        text.delegate = self
        text.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(text)
        let margins = contentView.layoutMarginsGuide
        NSLayoutConstraint.activate([
            text.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            text.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            text.topAnchor.constraint(equalTo: margins.topAnchor),
            text.bottomAnchor.constraint(equalTo: margins.bottomAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case let .link(url) = textItem.content else { return defaultAction }
        return UIAction { [weak self] _ in self?.onLink?(url) }
    }
}

/// #123 の候補を 5 分覚える（裏のスレッドから引く）。
final class IssueCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cached: (at: Date, items: [(number: Int, title: String)])?

    func items(_ read: () -> [(number: Int, title: String)]) -> [(number: Int, title: String)] {
        if let cached = lock.withLock({ cached }), Date().timeIntervalSince(cached.at) < 300 { return cached.items }
        let items = read()
        lock.withLock { cached = (Date(), items) }
        return items
    }
}
