import AmonhenKit
import SwiftUI
import UIKit

/// リポジトリの一覧（macOS の Repositories のページと Quick Open）と、SSH 先の場所を入れて開く欄。一覧はお気に入り・
/// ブックマーク・最近開いたもので、上の検索で名前・場所をあいまいに絞る。知らない SSH 先なら指紋を見せ、確かめたら覚える。
final class ConnectViewController: UIViewController, UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating,
    UITableViewDragDelegate, UITableViewDropDelegate {
    private let location = UITextField()
    private let open = UIButton(configuration: .filled())
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    /// つないでいる間の Cancel（macOS のつなぐ途中のタブと同じ）。つなぐ処理は止められないので、答えを捨てる。
    private let cancel = UIButton(configuration: .gray())
    /// 何回目のつなぎか。Cancel したら進め、前のつなぎの答えを捨てる。
    private var attempt = 0
    /// 開いたらすぐつなぐ場所（この窓が前に開いていたもの、新しい窓で開くよう頼まれたもの）。
    private let initial: String?
    private let table = UITableView(frame: .zero, style: .insetGrouped)
    private let search = UISearchController(searchResultsController: nil)
    /// 一覧の節（見出しと場所の並び）。
    private var sections: [(title: String, paths: [String])] = []
    /// 探すフォルダの節（節の番号 → フォルダ）。
    private var scanSections: [Int: String] = [:]
    /// グループの節（節の番号からグループの名前）。
    private var groupSections: [Int: String] = [:]
    /// お気に入りの節の番号（ドラッグしてお気に入りに入れる先）。
    private var favoritesSection: Int?
    /// ペアリングした Mac の節（節の番号 → `user@host`）。読めなかったときは理由を下に書く。
    private var macSections: [Int: String] = [:]
    /// ペアリングした Mac の探すフォルダの節（節の番号 → Mac と、この端末から開くフォルダの場所）。
    private var macScanSections: [Int: (host: String, root: String)] = [:]
    /// 探すフォルダの節の木（macOS の Places の下のフォルダの木）: 行の段と、フォルダの行ならその名前。
    private var treeRows: [String: (depth: Int, folder: String?)] = [:]
    /// たたんだフォルダの行（起動の間だけ覚える）。
    private var collapsed: Set<String> = []
    /// 見せる範囲（macOS の Repositories の左の木: すべて・お気に入り・場所・グループ）。
    private enum Scope: Equatable {
        case all, favorites, host(String), group(String)
    }
    private var scope = Scope.all

    init(initial: String? = nil) {
        self.initial = initial
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// ⇧⌘O（macOS の Quick Open…）: 絞り込みの欄に入る。
    @objc func keyQuickOpen() {
        search.isActive = true
        DispatchQueue.main.async { [search] in search.searchBar.becomeFirstResponder() }
    }

    /// ⌘,（macOS の Settings…）: アプリの設定。リポジトリを開く前でも開ける（右上の歯車と同じ）。
    @objc func keyAppSettings() {
        present(UINavigationController(rootViewController: AppSettingsViewController()), animated: true)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Repositories"
        view.backgroundColor = .systemGroupedBackground
        location.placeholder = "ssh://user@host/path/to/repo"
        location.borderStyle = .roundedRect
        location.autocapitalizationType = .none
        location.autocorrectionType = .no
        location.keyboardType = .URL
        location.text = ProcessInfo.processInfo.environment["AMONHEN_LOCATION"]
            ?? UserDefaults.standard.string(forKey: "location")
        open.setTitle(L("Open"), for: .normal)
        open.addAction(UIAction { [weak self] _ in self?.connect() }, for: .touchUpInside)
        cancel.setTitle(L("Cancel"), for: .normal)
        cancel.isHidden = true
        cancel.addAction(UIAction { [weak self] _ in self?.cancelConnecting() }, for: .touchUpInside)
        status.numberOfLines = 0
        status.font = .preferredFont(forTextStyle: .footnote)
        status.textColor = .secondaryLabel
        let stack = UIStackView(arrangedSubviews: [location, open, cancel, spinner, status])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        table.translatesAutoresizingMaskIntoConstraints = false
        table.dataSource = self
        table.delegate = self
        table.keyboardDismissMode = .onDrag
        // 行をお気に入り・グループの節へドラッグして入れる（macOS の左の木へのドラッグ）。
        table.dragDelegate = self
        table.dropDelegate = self
        table.dragInteractionEnabled = true
        view.addSubview(table)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 12),
            stack.leadingAnchor.constraint(equalTo: view.readableContentGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.readableContentGuide.trailingAnchor),
            table.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 4),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        // Quick Open: 名前・場所をあいまいに絞る（macOS の Quick Open と同じ点の付け方）。
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.searchBar.placeholder = "Quick Open"
        search.searchBar.autocapitalizationType = .none
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false
        navigationItem.rightBarButtonItems = [
            UIBarButtonItem(title: L("Add"), image: UIImage(systemName: "plus"), menu: UIMenu(children: [
                UIAction(title: "Pair with a Mac…", image: UIImage(systemName: "qrcode.viewfinder")) { [weak self] _ in self?.pairWithMac() },
                UIAction(title: "Add Bookmark…", image: UIImage(systemName: "bookmark")) { [weak self] _ in self?.addBookmark() },
                UIAction(title: "Add a Folder to Scan…", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
                    self?.addScanRoot()
                },
                UIMenu(options: .displayInline, children: [SceneDelegate.newWindowAction].compactMap { $0 }),
            ])),
            sortButton(),
            scopeButton(),
            UIBarButtonItem(title: L("Settings"), image: UIImage(systemName: "gearshape"),
                            primaryAction: UIAction { [weak self] _ in
                                self?.present(UINavigationController(rootViewController: AppSettingsViewController()), animated: true)
                            }),
        ]
        table.allowsMultipleSelectionDuringEditing = true
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "Select", primaryAction: UIAction { [weak self] _ in self?.setSelecting(true) })
        navigationController?.toolbar.isHidden = true
        NotificationCenter.default.addObserver(forName: .bookmarksChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadList() }
        }
        NotificationCenter.default.addObserver(forName: PairedMacs.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadList() }
        }
        // ペアリングした Mac の候補は、開くたびに Mac から読み直す。
        PairedMacs.shared.refreshAll()
        // 下に引くと、探すフォルダを探し直す。
        table.refreshControl = UIRefreshControl(frame: .zero, primaryAction: UIAction { [weak self] _ in
            Bookmarks.shared.rescan()
            PairedMacs.shared.refreshAll()
            self?.table.refreshControl?.endRefreshing()
        })
        reloadList()
        if !Bookmarks.shared.isScanning, Bookmarks.shared.found.isEmpty { Bookmarks.shared.rescan() }
        if let open = initial {
            // 前に開いたまま終えたリポジトリ（窓ごと）か、新しい窓で開くもの。つなげなければこの画面に残る（Open で
            // やり直せる）。
            location.text = open
            connect()
        } else if ProcessInfo.processInfo.environment["AMONHEN_LOCATION"] != nil {
            connect()
        }
    }

    private func connect() {
        guard let text = location.text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
        UserDefaults.standard.set(text, forKey: "location")
        setBusy(true, L("Connecting to %@…", "\(URL(string: text)?.host ?? text)"))
        let started = Date()
        attempt += 1
        let attempt = attempt
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Session.shared.open(text) }
            DispatchQueue.main.async { [self] in
                // Cancel した後に届いた答え（つながっていても使わない。リポジトリは捨てると閉じる）。
                guard attempt == self.attempt else { return }
                setBusy(false, "")
                switch result {
                case let .success(repository):
                    let connected = Date().timeIntervalSince(started)
                    // リポジトリの窓に替える。閉じたらこの画面に戻る。
                    guard let window = view.window else { return }
                    let connect = window.rootViewController
                    let scene = window.windowScene?.delegate as? SceneDelegate
                    scene?.openLocation = text
                    window.rootViewController = RepositoryViewController(
                        repository: repository, location: text, connected: connected,
                        close: { [weak window] in
                            UserDefaults.standard.removeObject(forKey: "openLocation")
                            scene?.openLocation = nil
                            window?.rootViewController = connect
                        })
                case let .failure(error):
                    failed(error, location: text)
                }
            }
        }
    }

    private func cancelConnecting() {
        attempt += 1
        setBusy(false, "Canceled.")
        open.setTitle(L("Try Again"), for: .normal)
    }

    private func failed(_ error: Error, location text: String) {
        let message = (error as? AmonhenError)?.description ?? "\(error)"
        print("open failed: \(message)")
        guard message.contains("SHA256:") else {
            status.text = message
            // 同じ場所でやり直す（macOS のつなぐ途中のタブの Try Again）。場所を直してから押してもよい。
            open.setTitle(L("Try Again"), for: .normal)
            return
        }
        // 知らない SSH 先。指紋を見せ、確かめたら覚えてつなぎ直す。
        let alert = UIAlertController(title: "Unknown SSH Host", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Trust"), style: .default) { [self] _ in
            do {
                _ = try Session.shared.ssh().trustHost(location: text)
                connect()
            } catch {
                status.text = "\(error)"
            }
        })
        if ProcessInfo.processInfo.environment["AMONHEN_TRUST"] == "1" {
            // 試しの自動化: 聞かずに覚える。
            _ = try? Session.shared.ssh().trustHost(location: text)
            connect()
            return
        }
        present(alert, animated: true)
    }

    private func setBusy(_ busy: Bool, _ text: String) {
        open.isEnabled = !busy
        open.isHidden = busy
        cancel.isHidden = !busy
        if busy { open.setTitle(L("Open"), for: .normal) }
        busy ? spinner.startAnimating() : spinner.stopAnimating()
        status.text = text
    }

    // MARK: - 選んだリポジトリの fetch

    /// Select: 行を選んで、まとめて fetch する（macOS の一覧で選んだ行の Fetch）。
    private func setSelecting(_ on: Bool) {
        table.setEditing(on, animated: true)
        let toggle = UIBarButtonItem(title: on ? L("Done") : "Select", primaryAction: UIAction { [weak self] _ in self?.setSelecting(!on) })
        toggle.style = on ? .done : .plain
        navigationItem.leftBarButtonItem = toggle
        navigationController?.setToolbarHidden(!on, animated: true)
        updateSelectionBar()
    }

    func tableView(_ tableView: UITableView, didDeselectRowAt indexPath: IndexPath) {
        if tableView.isEditing { updateSelectionBar() }
    }

    private var selectedPaths: [String] {
        (table.indexPathsForSelectedRows ?? []).sorted().map { sections[$0.section].paths[$0.row] }
            .filter { treeRows[$0]?.folder == nil }
    }

    private func updateSelectionBar() {
        let count = selectedPaths.count
        let fetch = UIBarButtonItem(title: count == 0 ? "Fetch" : L("Fetch %ld", Int(count)), image: nil,
                                    primaryAction: UIAction { [weak self] _ in self?.fetchSelected() })
        fetch.isEnabled = count > 0
        let label = UIBarButtonItem(title: count == 0 ? L("Select Repositories") : L("%ld Selected", Int(count)))
        label.isEnabled = false
        toolbarItems = [label, .flexibleSpace(), fetch]
    }

    /// 選んだリポジトリを 1 つずつ開いて fetch する（開いたものは終えたら閉じる）。終えたら結果をまとめて知らせる。
    private func fetchSelected() {
        let paths = selectedPaths
        guard !paths.isEmpty else { return }
        setSelecting(false)
        let store = Bookmarks.shared
        let progress = UIAlertController(title: L("Fetching %ld Repositories…", paths.count), message: nil, preferredStyle: .alert)
        present(progress, animated: true)
        DispatchQueue.global(qos: .userInitiated).async {
            var failures: [(String, String)] = []
            for (index, path) in paths.enumerated() {
                DispatchQueue.main.async { progress.message = "\(index + 1) of \(paths.count): \(store.displayName(path))" }
                do {
                    let repository = try Session.shared.open(path)
                    _ = try repository.run(json: #"{"op":"fetch"}"#)
                } catch {
                    failures.append((store.displayName(path), (error as? AmonhenError)?.description ?? "\(error)"))
                }
            }
            DispatchQueue.main.async { [weak self] in
                progress.dismiss(animated: true) {
                    let done = paths.count - failures.count
                    let alert = UIAlertController(
                        title: failures.isEmpty ? L("Fetched %ld Repositories", Int(done)) : L("Fetched %ld of %ld Repositories", Int(done), paths.count),
                        message: failures.map { "\($0.0): \($0.1)" }.joined(separator: "\n\n"), preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    self?.present(alert, animated: true)
                }
            }
        }
    }

    // MARK: - 一覧

    /// 並べ方（macOS の Repositories の列の見出しを押して並べ替えるのに当たる）。お気に入り・グループ・ブックマークの
    /// 節に効く。Manual は加えた順（ドラッグで並べた順）。Recent はいつも開いた順。
    private enum SortOrder: String, CaseIterable {
        case manual, name, opened
        var title: String { switch self { case .manual: "Manual"; case .name: L("Name"); case .opened: "Last Opened" } }
    }
    private static let sortKey = "repositoriesSort"
    private var sortOrder: SortOrder {
        get { SortOrder(rawValue: UserDefaults.standard.string(forKey: Self.sortKey) ?? "") ?? .manual }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: Self.sortKey) }
    }

    private func sortButton() -> UIBarButtonItem {
        let item = UIBarButtonItem(title: "Sort By", image: UIImage(systemName: "arrow.up.arrow.down"), menu: nil)
        item.menu = UIMenu(title: "Sort By", children: [UIDeferredMenuElement.uncached { [weak self] provide in
            guard let self else { return provide([]) }
            provide(SortOrder.allCases.map { order in
                UIAction(title: order.title, state: order == self.sortOrder ? .on : .off) { [weak self] _ in
                    self?.sortOrder = order
                    self?.reloadList()
                    self?.table.reloadData()
                }
            })
        }])
        return item
    }

    /// 見せる範囲を選ぶメニュー（macOS の左の木に当たる。場所は SSH のホストとペアリングした Mac ごと）。
    private func scopeButton() -> UIBarButtonItem {
        let item = UIBarButtonItem(title: L("Show"), image: UIImage(systemName: "line.3.horizontal.decrease.circle"), menu: nil)
        item.menu = UIMenu(title: L("Show"), children: [UIDeferredMenuElement.uncached { [weak self] provide in
            guard let self else { return provide([]) }
            func action(_ title: String, _ image: String, _ scope: Scope) -> UIAction {
                UIAction(title: title, image: UIImage(systemName: image), state: scope == self.scope ? .on : .off) { [weak self] _ in
                    self?.setScope(scope)
                }
            }
            let store = Bookmarks.shared
            var menus: [UIMenuElement] = [UIMenu(options: .displayInline, children: [
                action(L("All"), "tray.full", .all), action(L("Favorites"), "star", .favorites),
            ])]
            let hosts = self.knownHosts()
            if !hosts.isEmpty {
                menus.append(UIMenu(title: L("Places"), options: .displayInline,
                                    children: hosts.map { action($0, "network", .host($0)) }))
            }
            if !store.groups.isEmpty {
                menus.append(UIMenu(title: L("Groups"), options: .displayInline,
                                    children: store.groups.map { action($0, "folder", .group($0)) }))
            }
            provide(menus)
        }])
        return item
    }

    private func setScope(_ scope: Scope) {
        self.scope = scope
        navigationItem.title = switch scope {
        case .all: "Repositories"
        case .favorites: L("Favorites")
        case .host(let host), .group(let host): host
        }
        reloadList()
    }

    private static func host(_ path: String) -> String? { URL(string: path)?.host }

    /// `path` が探すフォルダ `root` そのものかその下か（Mac を中継する場所は、同じ中継のときだけ）。
    private static func isUnder(_ path: String, _ root: String) -> Bool {
        let (p, pv) = SSHHosts.splitVia(path), (r, rv) = SSHHosts.splitVia(root)
        return pv == rv && (p == r || p.hasPrefix(r + "/"))
    }

    /// ペアリングした Mac の探すフォルダごとの節（見つからなくても出す。探している・探せなかったことを下に書く）。
    private func addMacScanSections(_ mac: PairedMacs.Mac) {
        for root in mac.scanRoots ?? [] {
            macScanSections[sections.count] = (mac.host, root.path)
            sections.append((Bookmarks.detail(root.path), tree(mac.found?[root.path] ?? [], under: root.path)))
        }
    }

    /// 場所の候補: ブックマーク・最近・探すフォルダのホストと、ペアリングした Mac。
    private func knownHosts() -> [String] {
        let store = Bookmarks.shared
        let paths = store.items.map(\.path) + store.recent.map(\.path) + store.scanRoots.map(\.path)
        let hosts = Set(paths.compactMap(Self.host) + PairedMacs.shared.macs.map(\.host))
        return hosts.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// すべて以外の範囲の節。場所は、そのホストの探すフォルダごとの木と、それ以外をフォルダごとに（macOS の場所の木）。
    private func scopedSections() {
        let store = Bookmarks.shared
        switch scope {
        case .all: return
        case .favorites:
            favoritesSection = 0
            sections = [(L("Favorites"), sorted(store.items.filter(\.favorite).map(\.path)))]
        case .group(let group):
            groupSections[0] = group
            sections = [(group, sorted(store.items.filter { $0.group == group }.map(\.path)))]
        case .host(let host):
            sections = []
            let roots = store.scanRoots.filter { Self.host($0.path) == host }
            for root in roots {
                scanSections[sections.count] = root.path
                sections.append((Bookmarks.detail(root.path), tree(store.found[root.path] ?? [], under: root.path)))
            }
            let paired = PairedMacs.shared.macs.first { $0.host == host }
            let mac = paired?.repositories ?? []
            let macRoots = paired?.scanRoots ?? []
            if let paired { addMacScanSections(paired) }
            var seen = Set<String>()
            let others = (store.items.map(\.path) + store.recent.map(\.path) + mac).filter { path in
                (Self.host(path) == host || mac.contains(path)) && seen.insert(path).inserted
                    && !(roots + macRoots).contains { Self.isUnder(path, $0.path) }
            }
            let folders = Dictionary(grouping: others) { ((URL(string: $0)?.path ?? $0) as NSString).deletingLastPathComponent }
            for folder in folders.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                sections.append((host + ":" + Bookmarks.shownPath(folder), sorted(folders[folder]!)))
            }
        }
    }

    private func sorted(_ paths: [String]) -> [String] {
        let store = Bookmarks.shared
        switch sortOrder {
        case .manual: return paths
        case .name:
            return paths.sorted { store.displayName($0).localizedStandardCompare(store.displayName($1)) == .orderedAscending }
        case .opened:
            let opened = Dictionary(store.recent.map { ($0.path, $0.openedAt) }, uniquingKeysWith: { a, _ in a })
            return paths.enumerated().sorted { a, b in
                let (x, y) = (opened[a.element] ?? .distantPast, opened[b.element] ?? .distantPast)
                return x != y ? x > y : a.offset < b.offset
            }.map(\.element)
        }
    }

    /// 最後に開いた時（macOS の Opened の列）。
    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    /// 節を作り直す。絞っている間は、お気に入り・ブックマーク・最近のものを合わせて合い方の良い順に（名前で合えば
    /// 場所だけで合うものより上）。
    private func reloadList() {
        let store = Bookmarks.shared
        let query = (search.searchBar.text ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        let bookmarks = store.items.map(\.path)
        let recent = store.recent.map(\.path).filter { store.bookmark($0) == nil }
        treeRows = [:]
        groupSections = [:]
        favoritesSection = nil
        macSections = [:]
        macScanSections = [:]
        if case .group(let group) = scope, !store.groups.contains(group) { scope = .all }
        if query.isEmpty, scope != .all {
            scanSections = [:]
            scopedSections()
        } else if query.isEmpty {
            // お気に入り、グループ（空でも出す。macOS のサイドバーと同じ）、グループのないブックマーク、最近。
            // お気に入りは空でも出す（ドラッグして入れる先。macOS の左の木と同じ）。ブックマークがなければ出さない。
            sections = [(L("Favorites"), sorted(store.items.filter(\.favorite).map(\.path)))].filter { !$0.paths.isEmpty || !store.items.isEmpty }
            if !sections.isEmpty { favoritesSection = 0 }
            for group in store.groups {
                groupSections[sections.count] = group
                sections.append((group, sorted(store.items.filter { !$0.favorite && $0.group == group }.map(\.path))))
            }
            let grouped = Set(store.groups)
            sections += [
                ("Bookmarks", sorted(store.items.filter { !$0.favorite && !($0.group.map(grouped.contains) ?? false) }.map(\.path))),
                ("Recent", recent),
            ].filter { !$0.paths.isEmpty }
            // ペアリングした Mac ごとに、Mac のブックマーク・最近開いたもの（ここでブックマークしたものは除く）。
            for mac in PairedMacs.shared.macs {
                let title = PairedMacs.shared.isReading(mac.host) ? L("%@ (reading…)", mac.host)
                    : mac.failure != nil ? L("%@ (unreachable)", mac.host) : mac.host
                macSections[sections.count] = mac.host
                sections.append((title, mac.repositories.filter { store.bookmark($0) == nil }))
                addMacScanSections(mac)
            }
            // 探すフォルダは、見つからなくても節を出す（探している・探せなかったことを下に書く）。
            scanSections = [:]
            for root in store.scanRoots {
                scanSections[sections.count] = root.path
                sections.append((Bookmarks.detail(root.path), tree(store.found[root.path] ?? [], under: root.path)))
            }
        } else {
            scanSections = [:]
            let macs = PairedMacs.shared.macs
            let scanned = (store.scanRoots.flatMap { store.found[$0.path] ?? [] } + macs.flatMap(\.repositories)
                + macs.flatMap { $0.found?.values.flatMap { $0 } ?? [] })
                .filter { store.bookmark($0) == nil && !recent.contains($0) }
            let found = (bookmarks + recent + Array(Set(scanned))).compactMap { path -> (String, Int)? in
                if let s = Bookmarks.score(query, in: store.displayName(path).lowercased()) { return (path, s + 1000) }
                return Bookmarks.score(query, in: path.lowercased()).map { (path, $0) }
            }
            sections = [("Results", found.sorted { $0.1 > $1.1 }.map(\.0))]
        }
        table.reloadData()
        let empty = sections.isEmpty || (scanSections.isEmpty && macScanSections.isEmpty && sections.allSatisfy(\.paths.isEmpty))
        table.backgroundView = !empty ? nil : query.isEmpty && PairedMacs.shared.macs.isEmpty ? pairingInvite()
            : emptyLabel(query.isEmpty ? "Repositories you open and bookmark are listed here." : L("No Matches"))
    }

    /// 見つけたリポジトリを、探すフォルダの下の木の並びにする。リポジトリのない 1 本道のフォルダは 1 行にまとめ
    /// （macOS と同じ）、たたんだフォルダの下は出さない。直下だけなら今までどおりの平らな並び。
    private func tree(_ found: [String], under location: String) -> [String] {
        final class Node {
            var children: [String: Node] = [:]
            var repository: String?
        }
        // Mac を中継する場所（`?via=`）は、中継を除いたパスで木にする（フォルダの行には中継を付け直す）。
        let (root, via) = SSHHosts.splitVia(location)
        let top = Node()
        for path in found {
            let (base, pathVia) = SSHHosts.splitVia(path)
            guard pathVia == via, base.hasPrefix(root + "/") else { continue }
            var node = top
            for part in base.dropFirst(root.count + 1).split(separator: "/") {
                let next = node.children[String(part)] ?? Node()
                node.children[String(part)] = next
                node = next
            }
            node.repository = path
        }
        // 探すフォルダそのものがリポジトリなら先頭に。
        var rows: [String] = found.contains(location) ? [location] : []
        func walk(_ node: Node, prefix: String, depth: Int) {
            for name in node.children.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                var child = node.children[name]!
                var label = name
                while child.repository == nil, child.children.count == 1, let (next, grand) = child.children.first {
                    label += "/" + next
                    child = grand
                }
                let path = prefix + "/" + label
                if let repository = child.repository {
                    rows.append(repository)
                    treeRows[repository] = (depth, nil)
                } else {
                    rows.append(path + via)
                    treeRows[path + via] = (depth, label)
                }
                if !collapsed.contains(path + via) { walk(child, prefix: path, depth: depth + 1) }
            }
        }
        walk(top, prefix: root, depth: 0)
        return rows
    }

    /// 初めての一覧: Mac とペアリングするよう勧める（SSH の鍵・ホストの鍵・候補をまとめて済ませる）。
    private func pairingInvite() -> UIView {
        let label = emptyLabel("Pair with Amon Hen on a Mac to open its repositories over SSH. Or type an ssh:// location above.")
        var configuration = UIButton.Configuration.borderedProminent()
        configuration.title = "Pair with a Mac…"
        configuration.image = UIImage(systemName: "qrcode.viewfinder")
        configuration.imagePadding = 6
        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in self?.pairWithMac() })
        let stack = UIStackView(arrangedSubviews: [label, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        let container = UIView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: container.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: container.readableContentGuide.widthAnchor),
        ])
        return container
    }

    private func emptyLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textAlignment = .center
        label.numberOfLines = 0
        label.textColor = .secondaryLabel
        label.font = .preferredFont(forTextStyle: .footnote)
        return label
    }

    func updateSearchResults(for searchController: UISearchController) { reloadList() }

    // MARK: - ドラッグ（お気に入り・グループに入れる）

    func tableView(_ tableView: UITableView, itemsForBeginning session: UIDragSession, at indexPath: IndexPath) -> [UIDragItem] {
        let path = sections[indexPath.section].paths[indexPath.row]
        guard treeRows[path]?.folder == nil else { return [] }
        let item = UIDragItem(itemProvider: NSItemProvider(object: path as NSString))
        item.localObject = DraggedRow(path: path, fromFavorites: indexPath.section == favoritesSection)
        return [item]
    }

    func tableView(_ tableView: UITableView, itemsForAddingTo session: UIDragSession, at indexPath: IndexPath, point: CGPoint) -> [UIDragItem] {
        self.tableView(tableView, itemsForBeginning: session, at: indexPath)
    }

    /// 落とす先の節（空の節にも落とせるよう、行ではなく節の範囲で決める）。お気に入りかグループの節だけ。
    private func dropTarget(_ session: UIDropSession) -> Int? {
        guard session.localDragSession != nil else { return nil }
        let point = session.location(in: table)
        guard let section = (0..<sections.count).first(where: { table.rect(forSection: $0).contains(point) }) else { return nil }
        return section == favoritesSection || groupSections[section] != nil ? section : nil
    }

    func tableView(_ tableView: UITableView, dropSessionDidUpdate session: UIDropSession, withDestinationIndexPath destinationIndexPath: IndexPath?) -> UITableViewDropProposal {
        dropTarget(session) == nil ? UITableViewDropProposal(operation: .forbidden)
            : UITableViewDropProposal(operation: .move, intent: .unspecified)
    }

    func tableView(_ tableView: UITableView, performDropWith coordinator: UITableViewDropCoordinator) {
        guard let section = dropTarget(coordinator.session) else { return }
        let rows = coordinator.items.compactMap { $0.dragItem.localObject as? DraggedRow }
        let store = Bookmarks.shared
        for row in rows {
            if section == favoritesSection {
                store.update(row.path) { $0.favorite = true }
            } else if let group = groupSections[section] {
                // お気に入りの節から動かしたら、お気に入りからも出す（この一覧ではお気に入りはグループの節に出ないので、
                // 入れたのが見えるように）。
                store.update(row.path) {
                    $0.group = group
                    if row.fromFavorites { $0.favorite = false }
                }
            }
        }
    }

    private struct DraggedRow {
        let path: String
        let fromFavorites: Bool
    }

    func numberOfSections(in tableView: UITableView) -> Int { sections.count }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        sections.count == 1 && sections[0].title == "Results" ? nil : sections[section].title
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { sections[section].paths.count }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if groupSections[section] != nil, sections[section].paths.isEmpty { return "Drag a repository here, or use Group in its menu." }
        if section == favoritesSection, sections[section].paths.isEmpty { return "Drag a repository here, or use Favorite in its menu." }
        if let host = macSections[section] {
            return PairedMacs.shared.macs.first { $0.host == host }?.failure.map { L("Couldn’t read the repositories: %@", $0) }
        }
        if let (host, root) = macScanSections[section] {
            let macs = PairedMacs.shared
            guard let mac = macs.macs.first(where: { $0.host == host }) else { return nil }
            let scanning = macs.isScanning(host) || macs.isReading(host)
            if let error = mac.scanErrors?[root] { return error }
            guard let found = mac.found?[root] else { return scanning ? L("Searching…") : nil }
            let depth = mac.scanRoots?.first { $0.path == root }?.depth ?? 3
            return (found.isEmpty ? L("No repositories") : L("%ld repositories", found.count))
                + (depth == 1 ? L(" directly in the folder") : L(" up to %ld levels below the folder", depth)) + (scanning ? L(" · Searching…") : "")
        }
        guard let root = scanSections[section] else { return nil }
        let store = Bookmarks.shared
        if let error = store.scanErrors[root] { return error }
        if store.found[root] == nil { return store.isScanning ? L("Searching…") : nil }
        let depth = store.scanRoots.first { $0.path == root }?.depth ?? 3
        let count = store.found[root]?.count ?? 0
        return (count == 0 ? L("No repositories") : L("%ld repositories", Int(count)))
            + (depth == 1 ? L(" directly in the folder") : L(" up to %ld levels below the folder", Int(depth))) + (store.isScanning ? L(" · Searching…") : "")
    }

    func tableView(_ tableView: UITableView, viewForHeaderInSection section: Int) -> UIView? {
        if let group = groupSections[section] {
            return header(group, menu: UIMenu(children: [
                UIAction(title: "Rename Group…", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.renameGroup(group) },
                UIAction(title: L("Delete Group"), image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    Bookmarks.shared.removeGroup(group)
                },
            ]))
        }
        if let (host, root) = macScanSections[section] {
            // Mac の探すフォルダ。深さは Mac の設定を変える（外すのは Mac で）。
            let depth = PairedMacs.shared.macs.first { $0.host == host }?.scanRoots?.first { $0.path == root }?.depth ?? 3
            return header(Bookmarks.detail(root), menu: UIMenu(children: [
                UIAction(title: L("Scan Again"), image: UIImage(systemName: "arrow.clockwise")) { _ in PairedMacs.shared.refresh(host) },
                UIMenu(title: "Depth", image: UIImage(systemName: "arrow.down.to.line"), children: (1...6).map { n in
                    UIAction(title: n == 1 ? "1 level" : L("%ld levels", Int(n)), state: n == depth ? .on : .off) { _ in
                        PairedMacs.shared.setDepth(n, of: root, on: host)
                    }
                }),
                UIAction(title: "Copy Location", image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = root },
            ]))
        }
        guard let root = scanSections[section] else { return nil }
        let depth = Bookmarks.shared.scanRoots.first { $0.path == root }?.depth ?? 3
        return header(Bookmarks.detail(root), menu: UIMenu(children: [
            UIAction(title: L("Scan Again"), image: UIImage(systemName: "arrow.clockwise")) { _ in Bookmarks.shared.rescan() },
            UIMenu(title: "Depth", image: UIImage(systemName: "arrow.down.to.line"), children: (1...6).map { n in
                UIAction(title: n == 1 ? "1 level" : L("%ld levels", Int(n)), state: n == depth ? .on : .off) { _ in
                    Bookmarks.shared.setDepth(n, of: root)
                }
            }),
            UIAction(title: "Copy Location", image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = root },
            UIAction(title: "Remove Folder", image: UIImage(systemName: "minus.circle"), attributes: .destructive) { _ in
                Bookmarks.shared.removeScanRoot(root)
            },
        ]))
    }

    /// 節の見出し（押すとその節のメニュー）。
    private func header(_ title: String, menu: UIMenu) -> UIView {
        var config = UIButton.Configuration.plain()
        config.title = title
        config.image = UIImage(systemName: "ellipsis.circle")
        config.imagePlacement = .trailing
        config.imagePadding = 6
        config.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0)
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .preferredFont(forTextStyle: .footnote)
            return attributes
        }
        let button = UIButton(configuration: config)
        button.tintColor = .secondaryLabel
        button.contentHorizontalAlignment = .leading
        button.showsMenuAsPrimaryAction = true
        button.menu = menu
        let container = UIView()
        button.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(button)
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: container.layoutMarginsGuide.leadingAnchor),
            button.trailingAnchor.constraint(lessThanOrEqualTo: container.layoutMarginsGuide.trailingAnchor),
            button.topAnchor.constraint(equalTo: container.topAnchor),
            button.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        return container
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let path = sections[indexPath.section].paths[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "repo") ?? UITableViewCell(style: .subtitle, reuseIdentifier: "repo")
        let depth = treeRows[path]?.depth ?? 0
        if let folder = treeRows[path]?.folder {
            // フォルダの行: 押すとたたむ・開く。
            var content = UIListContentConfiguration.cell()
            content.text = folder
            content.image = UIImage(systemName: collapsed.contains(path) ? "chevron.right" : "chevron.down")
            content.imageProperties.tintColor = .secondaryLabel
            content.imageProperties.maximumSize = CGSize(width: 14, height: 14)
            content.directionalLayoutMargins.leading += CGFloat(depth) * 20
            cell.contentConfiguration = content
            cell.accessoryType = .none
            return cell
        }
        var content = UIListContentConfiguration.subtitleCell()
        content.directionalLayoutMargins.leading += CGFloat(depth) * 20
        content.text = Bookmarks.shared.displayName(path)
        // 場所と、最後に開いた時（macOS の Opened の列。SSH 先の状態は macOS も開くまで読まない）。
        let opened = Bookmarks.shared.recent.first { $0.path == path }?.openedAt
        content.secondaryText = Bookmarks.detail(path)
            + (opened.map { " · " + Self.relative.localizedString(for: $0, relativeTo: Date()) } ?? "")
        content.secondaryTextProperties.color = .secondaryLabel
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .footnote)
        let bookmark = Bookmarks.shared.bookmark(path)
        if let color = Bookmarks.color(named: bookmark?.color) {
            content.image = UIImage(systemName: "circle.fill")
            content.imageProperties.tintColor = color
            content.imageProperties.maximumSize = CGSize(width: 12, height: 12)
        } else {
            content.image = UIImage(systemName: bookmark?.favorite == true ? "star.fill" : "folder")
            content.imageProperties.tintColor = bookmark?.favorite == true ? .systemYellow : .secondaryLabel
        }
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let path = sections[indexPath.section].paths[indexPath.row]
        if treeRows[path]?.folder != nil {
            tableView.deselectRow(at: indexPath, animated: !tableView.isEditing)
            if collapsed.remove(path) == nil { collapsed.insert(path) }
            return reloadList()
        }
        if tableView.isEditing { return updateSelectionBar() }
        tableView.deselectRow(at: indexPath, animated: true)
        location.text = path
        if search.isActive { search.isActive = false }
        connect()
    }

    func tableView(_ tableView: UITableView, contextMenuConfigurationForRowAt indexPath: IndexPath, point: CGPoint)
        -> UIContextMenuConfiguration? {
        let path = sections[indexPath.section].paths[indexPath.row]
        if treeRows[path]?.folder != nil { return nil }
        return UIContextMenuConfiguration(actionProvider: { [weak self] _ in UIMenu(children: self?.menu(for: path) ?? []) })
    }

    func tableView(_ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath)
        -> UISwipeActionsConfiguration? {
        let path = sections[indexPath.section].paths[indexPath.row]
        if treeRows[path]?.folder != nil { return nil }
        let bookmarked = Bookmarks.shared.bookmark(path) != nil
        let remove = UIContextualAction(style: .destructive, title: bookmarked ? L("Remove") : "Forget") { _, _, done in
            bookmarked ? Bookmarks.shared.remove(path) : Bookmarks.shared.forget(path)
            done(true)
        }
        return UISwipeActionsConfiguration(actions: [remove])
    }

    /// 行の長押し: 開く・新しい窓で開く、お気に入り・表示名・色ラベル、ブックマークに足す・外す、最近から消す、場所のコピー
    /// （macOS の一覧の右クリックと同じ並び）。
    private func menu(for path: String) -> [UIMenuElement] {
        let store = Bookmarks.shared
        let bookmark = store.bookmark(path)
        var open: [UIMenuElement] = [UIAction(title: L("Open"), image: UIImage(systemName: "arrow.right.circle")) { [weak self] _ in
            self?.location.text = path
            self?.connect()
        }]
        if SceneDelegate.canOpenWindows {
            open.append(UIAction(title: L("Open in New Window"), image: UIImage(systemName: "macwindow.badge.plus")) { _ in
                SceneDelegate.openInNewWindow(path)
            })
        }
        let colors = UIMenu(title: L("Color Label"), image: UIImage(systemName: "circle.fill"), children:
            [UIAction(title: L("None"), state: bookmark?.color == nil ? .on : .off) { _ in store.update(path) { $0.color = nil } }]
            + Bookmarks.colors.map { color in
                UIAction(title: color.title, image: UIImage(systemName: "circle.fill")?.withTintColor(color.color, renderingMode: .alwaysOriginal),
                         state: bookmark?.color == color.name ? .on : .off) { _ in store.update(path) { $0.color = color.name } }
            })
        let edit: [UIMenuElement] = [
            UIAction(title: bookmark?.favorite == true ? L("Remove from Favorites") : L("Add to Favorites"),
                     image: UIImage(systemName: bookmark?.favorite == true ? "star.slash" : "star")) { _ in
                store.update(path) { $0.favorite.toggle() }
            },
            UIAction(title: L("Rename…"), image: UIImage(systemName: "pencil")) { [weak self] _ in self?.rename(path) },
            groupMenu(path, current: bookmark?.group),
            colors,
            UIAction(title: L("Window Background…"), image: UIImage(systemName: "photo")) { [weak self] _ in
                self?.showBackdrop(for: path)
            },
        ]
        var keep: [UIMenuElement] = []
        if bookmark == nil {
            keep.append(UIAction(title: "Add Bookmark", image: UIImage(systemName: "bookmark")) { _ in store.add(path) })
        } else {
            keep.append(UIAction(title: "Remove Bookmark", image: UIImage(systemName: "bookmark.slash"), attributes: .destructive) { _ in
                store.remove(path)
            })
        }
        if store.recent.contains(where: { $0.path == path }) {
            keep.append(UIAction(title: "Remove from Recent", image: UIImage(systemName: "clock.badge.xmark")) { _ in store.forget(path) })
        }
        let copy = UIAction(title: "Copy Location", image: UIImage(systemName: "doc.on.doc")) { _ in UIPasteboard.general.string = path }
        return [UIMenu(options: .displayInline, children: open), UIMenu(options: .displayInline, children: edit),
                UIMenu(options: .displayInline, children: keep), copy]
    }

    /// このリポジトリの窓の背景を、アプリの設定から変えるページ（macOS の Window Background…）。
    private func showBackdrop(for path: String) {
        weak var page: UIViewController?
        let view = RepositoryBackdropView(location: path, title: Bookmarks.shared.displayName(path)) {
            page?.dismiss(animated: true)
        }
        let host = UIHostingController(rootView: NavigationStack { view })
        page = host
        host.modalPresentationStyle = .formSheet
        present(host, animated: true)
    }

    /// 行のグループ（macOS の一覧の Group）: なし・あるグループ・新しいグループ。
    private func groupMenu(_ path: String, current: String?) -> UIMenu {
        let store = Bookmarks.shared
        let choices = [UIAction(title: L("None"), state: current == nil ? .on : .off) { _ in store.move(path, to: nil) }]
            + store.groups.map { group in
                UIAction(title: group, state: current == group ? .on : .off) { _ in store.move(path, to: group) }
            }
        let new = UIAction(title: L("New Group…"), image: UIImage(systemName: "folder.badge.plus")) { [weak self] _ in
            self?.askGroupName(title: L("New Group"), initial: "", ok: L("Create")) { name in
                store.addGroup(name)
                store.move(path, to: name)
            }
        }
        return UIMenu(title: L("Group"), image: UIImage(systemName: "folder"), children: [
            UIMenu(options: .displayInline, children: choices), UIMenu(options: .displayInline, children: [new]),
        ])
    }

    private func renameGroup(_ group: String) {
        askGroupName(title: L("Rename Group"), initial: group, ok: L("Rename")) { Bookmarks.shared.renameGroup(group, to: $0) }
    }

    /// グループの名前を聞く（空なら何もしない）。
    private func askGroupName(title: String, initial: String, ok: String, done: @escaping (String) -> Void) {
        let alert = UIAlertController(title: title, message: L("Group name"), preferredStyle: .alert)
        alert.addTextField { $0.text = initial }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: ok, style: .default) { [weak alert] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            if !name.isEmpty { done(name) }
        })
        present(alert, animated: true)
    }

    /// 表示名を変える（空にするとフォルダの名前に戻る）。名前を付けるとブックマークになる（macOS と同じ）。
    private func rename(_ path: String) {
        let alert = UIAlertController(title: L("Rename “%@”", Bookmarks.shared.displayName(path)), message: nil, preferredStyle: .alert)
        alert.addTextField { field in
            field.text = Bookmarks.shared.bookmark(path)?.name
            field.placeholder = Bookmarks.folderName(path)
            field.clearButtonMode = .whileEditing
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Rename"), style: .default) { [weak alert] _ in
            let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            Bookmarks.shared.update(path) { $0.name = name.isEmpty ? nil : name }
        })
        present(alert, animated: true)
    }

    /// + > Pair with a Mac…: Mac のアプリの QR を読んで、その Mac を SSH 先にする。
    private func pairWithMac() {
        present(UIHostingController(rootView: PairWithMacView()), animated: true)
    }

    /// + : SSH 先のリポジトリをブックマークに足す（開かずに。macOS の Add Repository）。欄に入れた場所を初めに出す。
    private func addBookmark() {
        let alert = UIAlertController(title: "Add Bookmark", message: "The location of a repository on an SSH host.", preferredStyle: .alert)
        alert.addTextField { [location] field in
            field.placeholder = "ssh://user@host/path/to/repo"
            field.text = location.text
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Add"), style: .default) { [weak self, weak alert] _ in
            let text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            guard text.hasPrefix("ssh://"), URL(string: text)?.host != nil else {
                self?.status.text = "Not an ssh:// location"
                return
            }
            Bookmarks.shared.add(text)
        })
        present(alert, animated: true)
    }

    /// SSH 先のフォルダを、リポジトリを探すフォルダに足す（macOS の Add a Folder to Scan）。
    private func addScanRoot() {
        let alert = UIAlertController(title: L("Add a Folder to Scan"),
                                      message: L("The engine on the host searches up to 3 levels below the folder."), preferredStyle: .alert)
        alert.addTextField { [location] field in
            field.placeholder = "ssh://user@host/path/to/folder"
            if let text = location.text, let url = URL(string: text), url.host != nil {
                field.text = (text as NSString).deletingLastPathComponent.replacingOccurrences(of: "ssh:/", with: "ssh://")
            }
            field.keyboardType = .URL
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
        }
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: L("Add"), style: .default) { [weak self, weak alert] _ in
            var text = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            while text.count > 1, text.hasSuffix("/") { text.removeLast() }
            guard text.hasPrefix("ssh://"), URL(string: text)?.host != nil else {
                self?.status.text = "Not an ssh:// location"
                return
            }
            Bookmarks.shared.addScanRoot(text)
        })
        present(alert, animated: true)
    }
}

/// アプリに 1 つの SSH と、そのファイルの置き場所。
final class Session: @unchecked Sendable {
    static let shared = Session()
    private var native: NativeSSH?
    private let lock = NSLock()

    private var support: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 鍵はこの端末の鍵（`DeviceKeys`）。試し用に、Application Support の `id_ed25519` があればそれ、環境変数
    /// `SSH_AUTH_SOCK` があれば ssh-agent（シミュレータに手元の agent を渡すとき）を使う。
    func ssh() throws -> NativeSSH {
        lock.lock()
        defer { lock.unlock() }
        if let native { return native }
        let key: String?
        if let file = try? String(contentsOf: support.appendingPathComponent("id_ed25519"), encoding: .utf8) {
            key = file
        } else if ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] != nil {
            key = nil
        } else {
            key = try DeviceKeys.privateKeys()
        }
        let user = ProcessInfo.processInfo.environment["AMONHEN_USER"] ?? "git"
        let made = try NativeSSH(key: key, knownHosts: support.appendingPathComponent("known_hosts"), user: user)
        native = made
        return made
    }

    /// SSH 先につなげるかを試す（リポジトリなしでエンジンを動かす。最近の一覧には加えず、エンジンを送る確認もしない）。
    func check(_ location: String) throws -> Repository {
        let engines = Bundle.main.bundleURL.appendingPathComponent("Engines").path
        do {
            return try Repository(location: location, ssh: ssh(), daemons: engines, hostOptions: Self.hostOptions(for: location))
        } catch {
            let message = "\(error)"
            guard let marker = message.range(of: "[amonhen:send-engine ") else { throw error }
            throw AmonhenError(description: String(message[..<marker.lowerBound]).trimmingCharacters(in: .whitespaces))
        }
    }

    func open(_ location: String) throws -> Repository {
        let engines = Bundle.main.bundleURL.appendingPathComponent("Engines").path
        let cache = HistoryCache.directory
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        let attempt = { (options: String?) in
            let repository = try Repository(location: location, ssh: self.ssh(), daemons: engines, cacheDirectory: cache, hostOptions: options)
            // 開けたものを最近の一覧の先頭に（worktree を開いたとき・Reconnect も）。
            DispatchQueue.main.async { Bookmarks.shared.opened(location) }
            return repository
        }
        return try withEngineConsent(location, attempt)
    }

    /// ペアリングした Mac の、ブックマーク・探すフォルダ・最近開いたもの（`amonhen places` の JSON）。
    func places(_ location: String) throws -> Data {
        let engines = Bundle.main.bundleURL.appendingPathComponent("Engines").path
        return try withEngineConsent(location) { options in
            try self.ssh().places(location: location, daemons: engines, hostOptions: options)
        }
    }

    /// SSH 先にエンジンを送る前は聞く（macOS の EngineConsent と同じ）。「いつも送る」は SSH 先ごとに覚える。
    /// `refused` は送らないと答えたときの文（`%@` は SSH 先）。
    func withEngineConsent<T>(_ location: String, refused: String? = nil, _ attempt: (String?) throws -> T) throws -> T {
        do {
            return try attempt(Self.hostOptions(for: location))
        } catch {
            guard let consent = EngineConsent.find(in: "\(error)") else { throw error }
            // 同じ SSH 先を続けて開いても、聞くのは 1 回。
            asking.lock()
            defer { asking.unlock() }
            do {
                return try attempt(Self.hostOptions(for: location))
            } catch {
                guard let consent = EngineConsent.find(in: "\(error)") ?? Optional(consent) else { throw error }
                switch EngineConsent.ask(consent) {
                case .dontSend:
                    if let refused { throw AmonhenError(description: L(refused, consent.host)) }
                    throw AmonhenError(description: L("Amon Hen didn’t send its engine to %@, so the repository can’t be opened. Open it again to be asked again, or install amonhen on the host’s PATH.", consent.host))
                case .always:
                    UserDefaults.standard.set(true, forKey: Self.pushKey(consent.host))
                    return try attempt(Self.hostOptions(for: location))
                case .once:
                    return try attempt(Self.hostOptions(for: location, sendEngine: consent))
                }
            }
        }
    }

    private let asking = NSLock()

    /// SSH 先ごとの「聞かずに送る」の鍵（`user@host:port`）。
    static func pushKey(_ host: String) -> String { "sendEngineWithoutAsking." + host }

    /// `location` の SSH 先の選択（JSON。コアの `HostOptions`）。合うエンジンがないときに送るか（決めていなければ聞く）、
    /// ログインシェルの環境で動かすか、送ってよいと答えたエンジン（`sendEngine` の SSH 先の分だけ）。中継する場所
    /// （`?via=`）なら、中継の Mac の選択を `via` に入れる。何もなければ nil。
    static func hostOptions(for location: String, sendEngine: EngineConsent? = nil) -> String? {
        let parts = location.components(separatedBy: "?via=")
        let relayed = parts.count == 2
        guard var options = options(for: parts[0], sendEngine: sendEngine, onlyFor: relayed) else { return nil }
        if relayed, let via = Self.options(for: SSHHosts.location(parts[1]), sendEngine: sendEngine, onlyFor: true), !via.isEmpty {
            options["via"] = via
        }
        guard !options.isEmpty, let data = try? JSONSerialization.data(withJSONObject: options) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// 1 つの SSH 先（中継なしの `location`）の選択。`onlyFor` なら、`sendEngine` はその SSH 先への承認のときだけ
    /// 使う（中継では、承認が中継の Mac と先の機械のどちらへのものか分ける）。
    private static func options(for location: String, sendEngine: EngineConsent?, onlyFor: Bool) -> [String: Any]? {
        guard let authority = authority(of: location) else { return nil }
        var options: [String: Any] = [:]
        // 試験用: 聞かずに送る（AMONHEN_PUSH）・SSH 先のこのエンジンを使う（AMONHEN_ENGINE。偽の gh を渡す包みなど）。
        let environment = ProcessInfo.processInfo.environment
        if let engine = environment["AMONHEN_ENGINE"], !engine.isEmpty {
            options["engine"] = engine
            options["push"] = true
        } else if environment["AMONHEN_PUSH"] == "1" {
            options["push"] = true
        } else {
            // 「いつも送る」はコアの名前（承認の `host`）で覚える。利用者名を書いていない SSH 先は、その名前でも引く。
            if let push = push(for: authority) ?? coreAuthority(of: location).flatMap(push(for:)) {
                // 送らないと決めた SSH 先には送らない（macOS の When none fits と同じ）。
                options["push"] = push
            }
            // 使うエンジン（macOS の Engine to use。`installed`・`sent`・SSH 先の絶対パス）。
            if let engine = engine(for: authority) { options["engine"] = engine }
        }
        if loginShell(for: authority) { options["loginShell"] = true }
        // コアの SSH 先の名前（`user@host:port`。利用者名・ポートは書いたものだけ）が、承認した SSH 先なら。
        if let sendEngine, !onlyFor || sendEngine.host == coreAuthority(of: location) {
            options["sendEngine"] = sendEngine.hash
        }
        return options
    }

    /// SSH 先のエンジンをログインシェル経由で起動するか（`~/.profile` などの PATH・`GIT_*` を受け取る）。
    static func loginShell(for authority: String) -> Bool {
        UserDefaults.standard.bool(forKey: "loginShell." + authority)
    }

    static func setLoginShell(_ on: Bool, for authority: String) {
        if on { UserDefaults.standard.set(true, forKey: "loginShell." + authority) }
        else { UserDefaults.standard.removeObject(forKey: "loginShell." + authority) }
    }

    /// コアが SSH 先を呼ぶ名前（`user@host:port`。利用者名・ポートは場所に書いたものだけ。承認の `host`）。
    static func coreAuthority(of location: String) -> String? {
        guard let rest = location.components(separatedBy: "?via=")[0].dropFirst("ssh://".count).split(separator: "/", maxSplits: 1).first
        else { return nil }
        return String(rest)
    }

    /// `location` の SSH 先（`user@host:port`）。
    static func authority(of location: String) -> String? {
        guard let url = URL(string: location), let host = url.host else { return nil }
        let user = url.user ?? ProcessInfo.processInfo.environment["AMONHEN_USER"] ?? "git"
        return "\(user)@\(host)" + (url.port.map { ":\($0)" } ?? "")
    }

    /// SSH 先で使うエンジン（nil は自動）。
    static func engine(for authority: String) -> String? {
        UserDefaults.standard.string(forKey: "engineToUse." + authority)
    }

    static func setEngine(_ engine: String?, for authority: String) {
        if let engine { UserDefaults.standard.set(engine, forKey: "engineToUse." + authority) }
        else { UserDefaults.standard.removeObject(forKey: "engineToUse." + authority) }
    }

    /// SSH 先の絶対パスか（`/…`、Windows の SSH 先の `C:/…`）。
    static func isAbsoluteHostPath(_ path: String) -> Bool {
        path.hasPrefix("/") || path.range(of: #"^[A-Za-z]:[/\\]"#, options: .regularExpression) != nil
    }

    /// 合うエンジンがないときに送るか（`true` は聞かずに送る、`false` は送らない、nil は聞く）。
    static func push(for authority: String) -> Bool? {
        UserDefaults.standard.object(forKey: pushKey(authority)) as? Bool
    }

    static func setPush(_ push: Bool?, for authority: String) {
        if let push { UserDefaults.standard.set(push, forKey: pushKey(authority)) }
        else { UserDefaults.standard.removeObject(forKey: pushKey(authority)) }
    }
}

/// SSH 先にエンジンを送る前の、利用者の承認（コアの `EngineConsent`）。コアは送ってよいかを決めていない SSH 先には
/// 送らず、エラーの文の終わりに `[amonhen:send-engine {JSON}]` を載せて返す。
struct EngineConsent: Decodable {
    let host: String
    let platform: String
    let size: UInt64
    let hash: String
    /// 前に送ったエンジンを新しい版に入れ替える。
    let update: Bool

    static func find(in message: String) -> EngineConsent? {
        guard let start = message.range(of: "[amonhen:send-engine ")?.upperBound,
              let end = message[start...].firstIndex(of: "}") else { return nil }
        return try? JSONDecoder().decode(EngineConsent.self, from: Data(message[start...end].utf8))
    }

    enum Answer { case once, always, dontSend }

    /// 利用者に聞く（いちばん上の画面に出す）。裏のスレッドから呼び、答えるまで待つ。
    static func ask(_ consent: EngineConsent) -> Answer {
        let done = DispatchSemaphore(value: 0)
        var answer = Answer.dontSend
        DispatchQueue.main.async {
            let size = String(format: "%.1f", Double(consent.size) / 1e6)
            let alert = UIAlertController(
                title: consent.update ? L("Send a new version of the engine to %@?", "\(consent.host)") : L("Send the engine to %@?", "\(consent.host)"),
                message: L("To open repositories on this host, Amon Hen puts its engine (amonhen, %@ MB, %@) on the host and runs it there.", size, consent.platform),
                preferredStyle: .alert)
            let finish = { (chosen: Answer) in answer = chosen; done.signal() }
            alert.addAction(UIAlertAction(title: L("Send"), style: .default) { _ in finish(.once) })
            alert.addAction(UIAlertAction(title: "Always Send to This Host", style: .default) { _ in finish(.always) })
            alert.addAction(UIAlertAction(title: L("Don’t Send"), style: .cancel) { _ in finish(.dontSend) })
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            var top = scene?.keyWindow?.rootViewController
            while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
            guard let top else { return finish(.dontSend) }
            top.present(alert, animated: true)
        }
        done.wait()
        return answer
    }
}
