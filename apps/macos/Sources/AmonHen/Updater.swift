import AppKit
import Sparkle
import SwiftUI

/// アプリの自動更新（Sparkle 2。docs/design.md の「Auto-update (Sparkle 2)」）。確かめる・ダウンロードする・入れ替えて
/// 起動し直すのは Sparkle の標準の UI に任せる。フィード（`SUFeedURL`）は Developer ID で署名した `.app` にだけ
/// `scripts/package-app.sh` が書くので、`swift build` のままの実行ファイルや ad-hoc のビルドでは何もしない。
enum Updater {
    /// 更新を受け取るか（フィードがあり、確認用の起動でない）。
    static let isAvailable = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil && !AppDelegate.isCheckRun

    /// 起動すると、Sparkle が設定の間隔（既定は 1 日）で確かめ始める。
    static let controller: SPUStandardUpdaterController? = isAvailable
        ? SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        : nil

    /// アプリのメニューの「Check for Updates…」。押せるかは Sparkle が決める（確かめている間は押せない）。
    static func menuItem() -> NSMenuItem? {
        guard let controller else { return nil }
        let item = NSMenuItem(title: L("Check for Updates…"),
                              action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
        item.target = controller
        return item
    }
}

/// General の設定の「Updates」。値は Sparkle が自分の defaults に持つ（更新の知らせの「今後は自動で…」でも変わるので、
/// 出すたびに読み直す）。
struct UpdateSettingsSection: View {
    let updater: SPUUpdater
    @State private var checks = false
    @State private var installs = false

    var body: some View {
        Section(L("Updates")) {
            Toggle(L("Check for updates automatically"), isOn: $checks)
                .onChange(of: checks) { _, value in updater.automaticallyChecksForUpdates = value }
            Toggle(L("Download and install updates automatically"), isOn: $installs)
                .onChange(of: installs) { _, value in updater.automaticallyDownloadsUpdates = value }
                .disabled(!checks)
        }
        .onAppear {
            checks = updater.automaticallyChecksForUpdates
            installs = updater.automaticallyDownloadsUpdates
        }
    }
}
