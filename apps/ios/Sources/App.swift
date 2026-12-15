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
        func key(_ title: String, _ input: String?, _ flags: UIKeyModifierFlags, _ action: Selector) -> UIMenuElement {
            guard let input else { return UICommand(title: title, action: action) }
            let command = UIKeyCommand(title: title, action: action, input: input, modifierFlags: flags)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
        func section(_ children: [UIMenuElement]) -> UIMenu { UIMenu(options: .displayInline, children: children) }
        let view = [
            section([
                key("Working Copy", "1", .command, #selector(R.keyWorkingCopy)),
                key(L("History"), "2", .command, #selector(R.keyHistory)),
                key("Stashes", "4", .command, #selector(R.keyStashes)),
                key("Reflog", "5", .command, #selector(R.keyReflog)),
            ]),
            section([
                key(L("Show Sidebar"), "s", [.command, .control], #selector(R.keyShowSidebar)),
                key(L("Show AI"), "0", [.command, .alternate], #selector(R.keyShowAssistant)),
                key(L("Wrap Long Lines"), "z", .alternate, #selector(R.keyWrapLongLines)),
            ]),
            section([key(L("Customize Toolbar…"), nil, [], #selector(R.keyCustomizeToolbar))]),
            section([
                key(L("Refresh"), "r", .command, #selector(R.keyRefresh)),
                key(L("Rebuild History"), nil, [], #selector(R.keyRebuildHistory)),
                key(L("Verify Signatures Again"), nil, [], #selector(R.keyVerifySignaturesAgain)),
            ]),
        ]
        for menu in view.reversed() { builder.insertChild(menu, atStartOfMenu: .view) }
        let navigate = UIMenu(title: "Navigate", identifier: UIMenu.Identifier("\(SceneDelegate.openActivity).navigate"), children: [
            section([
                key(L("Filter Branches…"), "f", [.command, .alternate], #selector(R.keyFilterBranches)),
                key(L("Switch Branch…"), "b", [.command, .shift], #selector(R.keySwitchBranch)),
            ]),
            section([
                key(L("Go to HEAD"), "h", [.command, .shift], #selector(R.keyGoToHead)),
                key(L("Find in History…"), "f", [.command, .shift], #selector(R.keyFindInHistory)),
            ]),
        ])
        let repository = UIMenu(title: "Repository", identifier: UIMenu.Identifier("\(SceneDelegate.openActivity).repository"), children: [
            section([
                key("Fetch…", "f", [.command, .control], #selector(R.keyFetch)),
                key(L("Pull…"), "l", [.command, .control], #selector(R.keyPull)),
                key("Push…", "p", [.command, .control], #selector(R.keyPush)),
            ]),
            section([
                key(L("New Branch…"), "b", [.command, .alternate], #selector(R.keyNewBranch)),
                key(L("New Tag…"), "t", [.command, .alternate], #selector(R.keyNewTag)),
            ]),
            section([
                key("Merge…", "m", [.command, .alternate], #selector(R.keyMerge)),
                key("Rebase…", "r", [.command, .alternate], #selector(R.keyRebase)),
                key(L("Apply Patch…"), nil, [], #selector(R.keyApplyPatch)),
                key(L("Save Repository as Bundle…"), nil, [], #selector(R.keySaveBundle)),
                key(L("Fetch from Bundle…"), nil, [], #selector(R.keyFetchBundle)),
            ]),
            section([
                key("Stash…", "s", [.command, .alternate], #selector(R.keyStash)),
                key("Pop…", "s", [.command, .alternate, .shift], #selector(R.keyPop)),
            ]),
            section([key("Undo…", "z", [.command, .alternate], #selector(R.keyUndo))]),
            section([key(L("Repository Settings"), ";", .command, #selector(R.keySettings))]),
        ])
        // Quick Open（macOS の File メニュー）。iOS では Repositories の画面の絞り込みの欄に入る。
        builder.insertChild(section([key("Quick Open…", "o", [.command, .shift], #selector(ConnectViewController.keyQuickOpen))]),
                            atStartOfMenu: .file)
        // アプリの設定（macOS の Settings…）。
        builder.insertSibling(UIMenu(options: .displayInline, children: [key(L("Settings…"), ",", .command, #selector(R.keyAppSettings))]),
                              afterMenu: .about)
        builder.insertSibling(navigate, afterMenu: .view)
        builder.insertSibling(repository, afterMenu: navigate.identifier)
        builder.insertChild(section([
            key("Repositories", "r", [.command, .shift], #selector(R.keyRepositories)),
            key("Activity", "a", [.command, .alternate], #selector(R.keyActivity)),
        ]), atStartOfMenu: .window)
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
