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

    /// iPad で、新しい窓を Repositories の画面で開く（macOS の New Window）。
    static func openNewWindow() {
        UIApplication.shared.requestSceneSessionActivation(nil, userActivity: NSUserActivity(activityType: openActivity), options: nil)
    }

    /// New Window の項目（窓をいくつも開ける iPad だけ）。
    static var newWindowAction: UIAction? {
        guard canOpenWindows else { return nil }
        return UIAction(title: "New Window", image: UIImage(systemName: "macwindow.badge.plus")) { _ in openNewWindow() }
    }

    /// 窓をいくつも開けるか（iPad。iPhone は 1 つ）。
    static var canOpenWindows: Bool { UIApplication.shared.supportsMultipleScenes && UIDevice.current.userInterfaceIdiom == .pad }
}
