import SwiftUI
import UIKit

/// iOS の試作。SSH 先のリポジトリだけを、プロセスの中の SSH で開き、History を出す。
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = SceneDelegate.self
        return configuration
    }

    /// iPad のメニューバー（macOS のメニューと同じ名前・ショートカット・並び。元は共有の命令の表 `crates/commands`）。
    /// 呼び先は開いているリポジトリの画面（`RepositoryViewController` の `key…`）で、Repositories の画面では押せない。
    override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .main else { return }
        typealias R = RepositoryViewController
        // 名前・ショートカット・並びは共有の操作の表（crates/commands から作った `CommandTable`）から取り、
        // iOS にある操作だけを置く（呼び先のない操作は出さない）。
        let actions: [String: Selector] = [
            "show-working-copy": #selector(R.keyWorkingCopy), "show-history": #selector(R.keyHistory),
            "show-stashes": #selector(R.keyStashes), "show-reflog": #selector(R.keyReflog),
            "refresh": #selector(R.keyRefresh), "rebuild-history": #selector(R.keyRebuildHistory),
            "verify-signatures-again": #selector(R.keyVerifySignaturesAgain),
            "show-sidebar": #selector(R.keyShowSidebar), "show-assistant": #selector(R.keyShowAssistant),
            "wrap-long-lines": #selector(R.keyWrapLongLines), "translate-message": #selector(R.keyTranslateMessage),
            "switch-branch": #selector(R.keySwitchBranch), "filter-branches": #selector(R.keyFilterBranches),
            "go-to-head": #selector(R.keyGoToHead), "go-to-parent": #selector(R.keyGoToParent),
            "go-to-child": #selector(R.keyGoToChild), "find-in-history": #selector(R.keyFindInHistory),
            "fetch": #selector(R.keyFetch), "pull": #selector(R.keyPull), "push": #selector(R.keyPush),
            "force-push": #selector(R.keyForcePush), "set-upstream": #selector(R.keySetUpstream),
            "new-branch": #selector(R.keyNewBranch), "new-orphan-branch": #selector(R.keyNewOrphanBranch),
            "rename-branch": #selector(R.keyRenameBranch), "clean-up-branches": #selector(R.keyCleanUpBranches),
            "new-tag": #selector(R.keyNewTag),
            "new-worktree": #selector(R.keyNewWorktree), "prune-worktrees": #selector(R.keyPruneWorktrees),
            "add-remote": #selector(R.keyAddRemote), "add-submodule": #selector(R.keyAddSubmodule),
            "update-submodules": #selector(R.keyUpdateSubmodules), "add-subtree": #selector(R.keyAddSubtree),
            "merge": #selector(R.keyMerge), "rebase": #selector(R.keyRebase),
            "compare-with-previous": #selector(R.keyCompareWithPrevious), "apply-patch": #selector(R.keyApplyPatch),
            "save-bundle": #selector(R.keySaveBundle), "fetch-bundle": #selector(R.keyFetchBundle),
            "continue": #selector(R.keyContinue), "skip": #selector(R.keySkip), "abort": #selector(R.keyAbort),
            "stash": #selector(R.keyStash), "pop-stash": #selector(R.keyPop),
            "delete-ignored-files": #selector(R.keyDeleteIgnoredFiles), "undo": #selector(R.keyUndo),
            "create-pull-request": #selector(R.keyCreatePullRequest), "open-on-github": #selector(R.keyOpenOnGitHub),
            "commit": #selector(R.keyCommit), "commit-and-push": #selector(R.keyCommitAndPush),
            "stage-all": #selector(R.keyStageAll), "save-patch": #selector(R.keySavePatch),
            "export-archive": #selector(R.keyExportArchive),
            "repository-settings": #selector(R.keySettings),
            "quick-open": #selector(ConnectViewController.keyQuickOpen),
            "repositories": #selector(R.keyRepositories), "activity": #selector(R.keyActivity),
            "settings": #selector(R.keyAppSettings),
        ]
        // システムの項目のうち、表の操作と重なるものを外す（macOS に合わせる）: サイドバーとツールバーは表の
        // Show Sidebar とアプリのカスタマイズ、設定は iOS の設定アプリではなくアプリの Settings…、
        // 「検索と置換」（⌥⌘F は表の Filter Branches…。macOS の Edit にもない）。
        builder.remove(menu: .sidebar)
        builder.remove(menu: .toolbar)
        builder.remove(menu: .preferences)
        // フォーマット（フォント・文字の向き）は、macOS のメニューバーにない。
        builder.remove(menu: .format)
        // Amon Hen について（macOS のアプリのメニューの先頭）。
        if builder.menu(for: .about) != nil {
            builder.replaceChildren(ofMenu: .about) { _ in
                [UICommand(title: L("About Amon Hen"), action: #selector(AppDelegate.showAbout))]
            }
        }
        if #available(iOS 26.0, *), builder.menu(for: .findPanel) != nil {
            builder.replaceChildren(ofMenu: .findPanel) { children in
                children.filter { ($0 as? UICommand)?.action != #selector(UIResponder.findAndReplace(_:)) }
            }
        }
        // 同じキーの組み合わせが 2 つあると UIKit はメニューごと捨てるので、残ったシステムの項目と重なるものは
        // ショートカットなしで置く。
        var taken = Set<String>()
        func collect(_ element: UIMenuElement) {
            if let menu = element as? UIMenu { menu.children.forEach(collect) }
            if let key = element as? UIKeyCommand, let input = key.input { taken.insert("\(input) \(key.modifierFlags.rawValue)") }
        }
        if let root = builder.menu(for: .root) { collect(root) }
        func item(_ entry: CommandTable.Entry) -> UIMenuElement? {
            guard let action = actions[entry.id] else { return nil }
            let title = entry.localized ? L(entry.title) : entry.title
            guard !entry.key.isEmpty, taken.insert("\(entry.key) \(entry.modifiers.rawValue)").inserted else {
                return UICommand(title: title, action: action)
            }
            let command = UIKeyCommand(title: title, action: action, input: entry.key, modifierFlags: entry.modifiers)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        func section(_ children: [UIMenuElement]) -> UIMenu { UIMenu(options: .displayInline, children: children) }
        func sections(_ table: [[CommandTable.Entry]]) -> [UIMenu] {
            table.map { $0.compactMap(item) }.filter { !$0.isEmpty }.map(section)
        }
        // View: 表の区切りに、ツールバーのカスタマイズ（macOS は AppKit が View に置く）を足す。
        var view = sections(CommandTable.viewMenu)
        view.append(section([UICommand(title: L("Customize Toolbar…"), action: #selector(R.keyCustomizeToolbar))]))
        for menu in view.reversed() { builder.insertChild(menu, atStartOfMenu: .view) }
        // Find in History（macOS は Edit メニューの終わり）。
        if let find = item(CommandTable.findInHistory) { builder.insertChild(section([find]), atEndOfMenu: .edit) }
        let navigate = UIMenu(title: L("Navigate"), identifier: UIMenu.Identifier("\(SceneDelegate.openActivity).navigate"),
                              children: sections(CommandTable.navigateMenu))
        let repository = UIMenu(title: "Repository", identifier: UIMenu.Identifier("\(SceneDelegate.openActivity).repository"),
                                children: sections(CommandTable.repositoryMenu))
        // Quick Open（macOS の File メニュー）。iOS では Repositories の画面の絞り込みの欄に入る。
        if let open = item(CommandTable.quickOpen) { builder.insertChild(section([open]), atStartOfMenu: .file) }
        // アプリの設定（macOS の Settings…）。
        if let settings = item(CommandTable.settings) { builder.insertSibling(section([settings]), afterMenu: .about) }
        builder.insertSibling(navigate, afterMenu: .view)
        builder.insertSibling(repository, afterMenu: navigate.identifier)
        let commit = UIMenu(title: "Commit", identifier: UIMenu.Identifier("\(SceneDelegate.openActivity).commit"),
                            children: sections(CommandTable.commitMenu))
        builder.insertSibling(commit, afterMenu: repository.identifier)
        builder.insertChild(section([CommandTable.repositories, CommandTable.activity].compactMap(item)), atStartOfMenu: .window)
    }

    /// Amon Hen について: アイコン・名前・版（macOS の標準の About の窓と同じ中身）を、前の窓にシートで出す。
    @objc func showAbout() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
              var top = scene.keyWindow?.rootViewController ?? scene.windows.first?.rootViewController else { return }
        while let next = top.presentedViewController { top = next }
        let about = UIHostingController(rootView: AboutView())
        about.modalPresentationStyle = .formSheet
        about.preferredContentSize = CGSize(width: 320, height: 300)
        top.present(about, animated: true)
    }

    /// 閉じた窓の覚えを消す。
    func application(_ application: UIApplication, didDiscardSceneSessions sceneSessions: Set<UISceneSession>) {
        for session in sceneSessions { SceneDelegate.remember(nil, for: session.persistentIdentifier) }
    }
}

/// 窓ごとの入口（iOS 27 からは scene のない起動を許さない）。窓ごとに開いているリポジトリを覚え、次の起動で
/// それぞれ開き直す（macOS の窓の復元）。iPad では submodule を新しい窓で開ける。
final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    /// 窓で開くリポジトリを渡す・覚える NSUserActivity の種類（Info.plist の NSUserActivityTypes）。
    static let openActivity = "io.github.fukusaka.amonhen.ios.open"

    var window: UIWindow?
    private var sessionID = ""
    /// この窓で開いているリポジトリ（閉じたら nil）。開いたらすぐ覚える（アプリが落ちても次の起動で開き直す）。
    var openLocation: String? {
        didSet { Self.remember(openLocation, for: sessionID) }
    }

    /// 窓ごとに開いているリポジトリ（窓の persistentIdentifier から場所）。
    private static let windowsKey = "windowLocations"

    static func remember(_ location: String?, for session: String) {
        guard !session.isEmpty else { return }
        var windows = UserDefaults.standard.dictionary(forKey: windowsKey) as? [String: String] ?? [:]
        windows[session] = location
        UserDefaults.standard.set(windows, forKey: windowsKey)
    }

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        sessionID = session.persistentIdentifier
        // 新しい窓で開くよう頼まれたもの、この窓が前に開いていたもの。窓を覚えていない（初めての起動・前の版）で
        // 窓が 1 つなら、最後に開いていたもの。
        let windows = UserDefaults.standard.dictionary(forKey: Self.windowsKey) as? [String: String] ?? [:]
        let requested = connectionOptions.userActivities.first { $0.activityType == Self.openActivity }
        // 試しの起動の場所（AMONHEN_LOCATION）は、覚えている場所より先にする。
        // New Window で開いた窓（場所なし）は、Repositories の画面から始める。
        // エディタを出す窓（マージエディタの Open in New Window）。覚えて開き直す窓にはしない。
        if let id = requested?.userInfo?["editor"] as? String, let editor = Self.pendingEditors.removeValue(forKey: id) {
            sessionID = ""
            let window = UIWindow(windowScene: scene)
            let navigation = UINavigationController(rootViewController: editor)
            navigation.isToolbarHidden = requested?.userInfo?["toolbarHidden"] as? Bool ?? false
            window.rootViewController = navigation
            scene.title = editor.title
            window.makeKeyAndVisible()
            self.window = window
            return
        }
        let initial = requested.map { $0.userInfo?["location"] as? String }
            ?? ProcessInfo.processInfo.environment["AMONHEN_LOCATION"]
            ?? windows[sessionID]
            ?? (windows.isEmpty && UIApplication.shared.openSessions.count == 1
                ? UserDefaults.standard.string(forKey: "openLocation") : nil)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UINavigationController(rootViewController: ConnectViewController(initial: initial))
        window.makeKeyAndVisible()
        self.window = window
    }

    /// iPad で、`location` のリポジトリを新しい窓で開く。
    static func openInNewWindow(_ location: String) {
        let activity = NSUserActivity(activityType: openActivity)
        activity.userInfo = ["location": location]
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: nil)
    }

    /// 新しい窓に渡すのを待っている画面（窓の要求の userInfo の "editor" から）。
    private static var pendingEditors: [String: UIViewController] = [:]

    /// iPad で、`editor` を新しい窓に出す（同じプロセスなので、つないだリポジトリをそのまま使う）。
    static func openInNewWindow(editor: UIViewController, toolbarHidden: Bool = true) {
        let id = UUID().uuidString
        pendingEditors[id] = editor
        let activity = NSUserActivity(activityType: openActivity)
        activity.userInfo = ["editor": id, "toolbarHidden": toolbarHidden]
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: activity, options: nil) { _ in
            pendingEditors[id] = nil
        }
    }

    /// iPad で、新しい窓を Repositories の画面で開く（macOS の New Window）。
    static func openNewWindow() {
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: NSUserActivity(activityType: openActivity), options: nil)
    }

    /// New Window の項目（窓をいくつも開ける iPad だけ）。
    static var newWindowAction: UIAction? {
        guard canOpenWindows else { return nil }
        return UIAction(title: L("New Window"), image: UIImage(systemName: "macwindow.badge.plus")) { _ in openNewWindow() }
    }

    /// 窓をいくつも開けるか（iPad。iPhone は 1 つ）。
    static var canOpenWindows: Bool { UIApplication.shared.supportsMultipleScenes && UIDevice.current.userInterfaceIdiom == .pad }
}

extension UIResponder {
    private nonisolated(unsafe) static weak var found: UIResponder?

    /// 今の first responder（ないときは nil）。呼び先なしの操作を送り、受けたものを覚える。
    static var current: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(noteFirstResponder), to: nil, from: nil, for: nil)
        return found
    }

    @objc private func noteFirstResponder() { UIResponder.found = self }
}

/// Amon Hen について の中身。
private struct AboutView: View {
    @Environment(\.dismiss) private var dismiss
    private var info: [String: Any] { Bundle.main.infoDictionary ?? [:] }
    /// アプリのアイコン（アセットカタログのアプリのアイコンは名前では引けないので、Info.plist の一番大きいファイル）。
    private var icon: UIImage? {
        let key = UIDevice.current.userInterfaceIdiom == .pad ? "CFBundleIcons~ipad" : "CFBundleIcons"
        let icons = (info[key] ?? info["CFBundleIcons"]) as? [String: Any]
        let files = (icons?["CFBundlePrimaryIcon"] as? [String: Any])?["CFBundleIconFiles"] as? [String]
        return files?.reversed().lazy.compactMap { UIImage(named: $0) }.first
    }

    var body: some View {
        VStack(spacing: 12) {
            if let icon {
                Image(uiImage: icon).resizable().frame(width: 96, height: 96).clipShape(RoundedRectangle(cornerRadius: 22))
            }
            Text("Amon Hen").font(.title2.bold())
            Text(L("Version %@ (%@)", info["CFBundleShortVersionString"] as? String ?? "", info["CFBundleVersion"] as? String ?? ""))
                .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
            Button(L("OK")) { dismiss() }.buttonStyle(.borderedProminent).padding(.top, 8)
        }
        .padding(32)
    }
}
