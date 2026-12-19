import AmonhenKit
import SwiftUI
import UIKit

/// アプリが知っている SSH 先（macOS の Settings > SSH Hosts の左の一覧）: Repositories の画面にあるもの（ブックマーク・
/// 最近・探すフォルダ）と、＋ で加えたもの。名前は `user@host:port`。
enum SSHHosts {
    /// ＋ で加えた SSH 先（リポジトリや探すフォルダがなくても一覧に残す。macOS と同じ鍵）。
    static var added: [String] {
        get { UserDefaults.standard.stringArray(forKey: "sshHosts") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "sshHosts") }
    }

    /// Repositories の画面にある場所（ブックマーク・最近・探すフォルダ）。
    private static var places: [String] {
        let store = Bookmarks.shared
        return store.items.map(\.path) + store.recent.map(\.path) + store.scanRoots.map(\.path)
    }

    static func known() -> [String] {
        let fromPlaces = places.compactMap(Session.authority(of:))
        return Set(added + fromPlaces).sorted { $0.lowercased() < $1.lowercased() }
    }

    /// SSH 先のリポジトリなしの場所（エンジンだけを動かす）。
    static func location(_ host: String) -> String { "ssh://" + host }

    /// 場所の終わりの中継（`?via=user@host:port`）と、それを除いた場所。中継しない場所なら `via` は空。
    static func splitVia(_ location: String) -> (location: String, via: String) {
        guard let range = location.range(of: "?via=") else { return (location, "") }
        return (String(location[..<range.lowerBound]), String(location[range.lowerBound...]))
    }

    /// 書いた名前を `user@host:port` にそろえる（ユーザーがなければ既定のユーザー）。だめな名前は nil。
    static func normalize(_ text: String) -> String? {
        let name = text.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains(where: { $0 == "/" || $0.isWhitespace }) else { return nil }
        return Session.authority(of: location(name))
    }

    /// その SSH 先のブックマーク・最近・探すフォルダの数。
    static func uses(of host: String) -> (repositories: [String], folders: [String]) {
        let store = Bookmarks.shared
        let repositories = Set(store.items.map(\.path) + store.recent.map(\.path)).filter { Session.authority(of: $0) == host }
        let folders = store.scanRoots.map(\.path).filter { Session.authority(of: $0) == host }
        return (repositories.sorted(), folders)
    }

    /// SSH 先を忘れる。そのリポジトリ・探すフォルダも Repositories の画面から外す。
    static func forget(_ host: String) {
        let (repositories, folders) = uses(of: host)
        for path in repositories {
            Bookmarks.shared.remove(path)
            Bookmarks.shared.forget(path)
        }
        for root in folders { Bookmarks.shared.removeScanRoot(root) }
        added.removeAll { $0 == host }
        PairedMacs.shared.forget(host)
    }
}

/// SSH 先のページの一覧（macOS の SSH Hosts で SSH 先を選んだときの真ん中）: 接続・環境変数・すべてのリポジトリの git。
final class HostSettingsViewController: UIHostingController<HostSettingsView> {
    init(host: String, repository: Repository) {
        let location = SSHHosts.location(host)
        let model = RepositorySettingsModel(repository: repository, host: URL(string: location)?.host ?? host, hostWide: true)
        super.init(rootView: HostSettingsView(host: host, open: { _ in }))
        rootView = HostSettingsView(host: host, open: { [weak self] controller in
            controller.navigationItem.prompt = host
            self?.navigationController?.pushViewController(controller, animated: true)
        }, connection: {
            let page = UIHostingController(rootView: HostConnectionView(location: location, repository: repository))
            page.title = L("Connection")
            return page
        }, environment: {
            HostEnvironmentView.controller(location: location, repository: repository)
        }, page: { settingsPage in
            let page = SettingsPageController(model: model, rootView: SettingsPageView(model: model, page: settingsPage))
            page.title = settingsPage.title
            return page
        })
        title = host
        model.load()
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) { fatalError() }
}

struct HostSettingsView: View {
    let host: String
    let open: (UIViewController) -> Void
    var connection: () -> UIViewController = { UIViewController() }
    var environment: () -> UIViewController = { UIViewController() }
    var page: (SettingsPage) -> UIViewController = { _ in UIViewController() }

    var body: some View {
        Form {
            Section {
                row(L("Connection"), "antenna.radiowaves.left.and.right") { open(connection()) }
                row(L("Environment Variables"), "terminal") { open(environment()) }
            }
            Section {
                ForEach(SettingsPage.hostWide) { p in row(p.title, p.symbol) { open(page(p)) } }
            } header: {
                Text(L("All Repositories on %@", host)).textCase(nil)
            } footer: {
                Text("Written to ~/.gitconfig on the host. A repository’s own settings win over these.")
            }
        }
    }

    private func row(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: symbol).foregroundStyle(Color.primary)
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(uiColor: .tertiaryLabel))
            }
        }
    }
}
