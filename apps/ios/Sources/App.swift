import UIKit

/// iOS の試作。SSH 先のリポジトリだけを、プロセスの中の SSH で開き、History を出す。
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UINavigationController(rootViewController: ConnectViewController())
        window.makeKeyAndVisible()
        self.window = window
        return true
    }
}
