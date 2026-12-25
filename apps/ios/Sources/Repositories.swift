import AmonhenKit
import UIKit

/// 個別に登録したリポジトリ（macOS の `Bookmark` と同じ形。iOS では SSH 先の場所 `ssh://user@host/path`）。
struct Bookmark: Codable, Hashable {
    var path: String
    /// 表示名の上書き（なければフォルダの名前）。
    var name: String?
    var group: String?
    var favorite = false
    /// 色ラベル（`Bookmarks.colors` の名前）。
    var color: String?
    /// この窓の背景（なければアプリの設定。macOS と同じ）。
    var backdrop: BackdropSettings?
}

/// ブックマークと最近開いたリポジトリ。macOS と同じ形の `bookmarks.json`・`recent.json` を Application Support に
/// 置く（この端末のもの。macOS の設定のフォルダとは分かち合えない）。
/// リポジトリを探す SSH 先のフォルダ（macOS の Folders to Scan）。
struct ScanRoot: Codable, Hashable {
    var path: String
    /// フォルダから何段下まで探すか。
    var depth = 3
    /// 入らないフォルダの名前（macOS と同じ決まった並び）。
    var excludes = ["node_modules", "target", "build", ".build", "vendor", "Pods", "DerivedData", "dist"]
}

final class Bookmarks {
    static let shared = Bookmarks()

    private struct Data: Codable {
        var items: [Bookmark] = []
        var groups: [String] = []
        /// 前の版のファイルにはない。
        var scanRoots: [ScanRoot]?
    }

    private struct RecentEntry: Codable {
        var path: String
        var openedAt: Double
    }

    private struct RecentData: Codable {
        var repositories: [RecentEntry] = []
    }

    /// 覚えておく最近のリポジトリの数（macOS と同じ）。
    private static let recentLimit = 30

    private var data = Data()
    private var recentData = RecentData()

    private static var directory: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static var bookmarksFile: URL { directory.appendingPathComponent("bookmarks.json") }
    private static var recentFile: URL { directory.appendingPathComponent("recent.json") }

    private init() {
        if let raw = try? Foundation.Data(contentsOf: Self.bookmarksFile),
           let read = try? JSONDecoder().decode(Data.self, from: raw) { data = read }
        if let raw = try? Foundation.Data(contentsOf: Self.recentFile),
           let read = try? JSONDecoder().decode(RecentData.self, from: raw) { recentData = read }
    }

    var items: [Bookmark] { data.items }
    var recent: [(path: String, openedAt: Date)] {
        recentData.repositories.map { ($0.path, Date(timeIntervalSince1970: $0.openedAt)) }
    }

    func bookmark(_ path: String) -> Bookmark? { data.items.first { $0.path == path } }

    // MARK: - 探すフォルダ

    var scanRoots: [ScanRoot] { data.scanRoots ?? [] }
    /// フォルダごとの、見つけたリポジトリと、探せなかった理由（今の起動の間だけ）。
    private(set) var found: [String: [String]] = [:]
    private(set) var scanErrors: [String: String] = [:]
    private(set) var isScanning = false
    /// 探している間に探し直すよう頼まれた（フォルダを足した・深さを変えた）。終わったらもう一度探す。
    private var rescanAgain = false

    func addScanRoot(_ path: String) {
        guard !scanRoots.contains(where: { $0.path == path }) else { return }
        data.scanRoots = scanRoots + [ScanRoot(path: path)]
        save()
        rescan()
    }

    func removeScanRoot(_ path: String) {
        data.scanRoots = scanRoots.filter { $0.path != path }
        found[path] = nil
        scanErrors[path] = nil
        save()
    }

    func setDepth(_ depth: Int, of path: String) {
        guard let index = scanRoots.firstIndex(where: { $0.path == path }) else { return }
        var roots = scanRoots
        roots[index].depth = depth
        data.scanRoots = roots
        save()
        rescan()
    }

    /// すべてのフォルダを裏で探し直す（SSH 先のエンジンが探す）。フォルダごとに並べて探す。
    func rescan() {
        guard !isScanning else { rescanAgain = true; return }
        let roots = scanRoots
        guard !roots.isEmpty else { return }
        isScanning = true
        notify()
        let engines = Bundle.main.bundleURL.appendingPathComponent("Engines").path
        DispatchQueue.global(qos: .utility).async {
            var results: [(String, Result<[String], Error>)] = []
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: roots.count) { i in
                let root = roots[i]
                // エンジンを送ってよいか決めていない SSH 先は、開くときと同じく聞く（macOS と同じ）。
                let result = Result {
                    try Session.shared.withEngineConsent(
                        root.path,
                        refused: "Amon Hen didn’t send its engine to %@, so the folder can’t be scanned. Scan again to be asked again, or install amonhen on the host’s PATH."
                    ) { options in
                        try Session.shared.ssh(for: root.path).findRepositories(
                            location: root.path, depth: root.depth, excludes: root.excludes, daemons: engines, hostOptions: options)
                    }
                }
                lock.lock(); results.append((root.path, result)); lock.unlock()
            }
            DispatchQueue.main.async { [self] in
                for (path, result) in results {
                    switch result {
                    case .success(let paths): found[path] = paths.sorted(); scanErrors[path] = nil
                    case .failure(let error): scanErrors[path] = "\(error)"
                    }
                }
                isScanning = false
                notify()
                if rescanAgain { rescanAgain = false; rescan() }
            }
        }
    }

    /// 一覧に出す名前: 表示名か、場所の最後のフォルダの名前。
    func displayName(_ path: String) -> String {
        if let name = bookmark(path)?.name, !name.isEmpty { return name }
        return Self.folderName(path)
    }

    static func folderName(_ path: String) -> String {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        return trimmed.split(separator: "/").last.map(String.init) ?? path
    }

    /// 場所の URL のパスを、見せる形に（ホームからのパス `/~/src` は `~/src`）。
    static func shownPath(_ path: String) -> String {
        path == "/~" || path.hasPrefix("/~/") ? String(path.dropFirst()) : path
    }

    /// 一覧の 2 行目: SSH 先とパス（`user@` は省く）。
    static func detail(_ path: String) -> String {
        guard let url = URL(string: path), let host = url.host else { return path }
        let place = host + (url.port.map { ":\($0)" } ?? "") + ":" + shownPath(url.path)
        // ペアリングした Mac を中継する場所（`?via=`）は、どの Mac を通るかも添える。
        let via = path.components(separatedBy: "?via=")
        return via.count == 2 ? L("%@ (via %@)", place, via[1]) : place
    }

    func add(_ path: String) {
        guard bookmark(path) == nil else { return }
        data.items.append(Bookmark(path: path))
        save()
    }

    func remove(_ path: String) {
        data.items.removeAll { $0.path == path }
        save()
    }

    func update(_ path: String, _ change: (inout Bookmark) -> Void) {
        if bookmark(path) == nil { data.items.append(Bookmark(path: path)) }
        guard let index = data.items.firstIndex(where: { $0.path == path }) else { return }
        change(&data.items[index])
        save()
    }

    /// 開いたリポジトリを最近のものの先頭に置く（同じ場所は 1 つ）。
    func opened(_ path: String) {
        // macOS と同じく、開いたものをブックマークにも加える（Settings > General で切れる）。
        if AppSettings.autoBookmark { add(path) }
        recentData.repositories.removeAll { $0.path == path }
        recentData.repositories.insert(RecentEntry(path: path, openedAt: Date().timeIntervalSince1970), at: 0)
        if recentData.repositories.count > Self.recentLimit {
            recentData.repositories.removeLast(recentData.repositories.count - Self.recentLimit)
        }
        saveRecent()
    }

    // MARK: グループ（macOS の Repositories のグループ。同じ bookmarks.json の groups）

    var groups: [String] { data.groups }

    func move(_ path: String, to group: String?) { update(path) { $0.group = group } }

    func addGroup(_ name: String) {
        guard !data.groups.contains(name) else { return }
        data.groups.append(name)
        save()
    }

    /// グループの名前を変える（すでにある名前にすれば、そのグループに合わさる。macOS と同じ）。
    func renameGroup(_ old: String, to new: String) {
        guard old != new else { return }
        if data.groups.contains(new) {
            data.groups.removeAll { $0 == old }
        } else if let i = data.groups.firstIndex(of: old) {
            data.groups[i] = new
        } else {
            data.groups.append(new)
        }
        for i in data.items.indices where data.items[i].group == old { data.items[i].group = new }
        save()
    }

    /// グループを消す（中のリポジトリはグループなしに戻す）。
    func removeGroup(_ name: String) {
        data.groups.removeAll { $0 == name }
        for i in data.items.indices where data.items[i].group == name { data.items[i].group = nil }
        save()
    }

    func forget(_ path: String) {
        recentData.repositories.removeAll { $0.path == path }
        saveRecent()
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(data).write(to: Self.bookmarksFile, options: .atomic)
        notify()
    }

    private func saveRecent() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        try? encoder.encode(recentData).write(to: Self.recentFile, options: .atomic)
        notify()
    }

    /// 一覧を描き直してもらう（iPad では窓ごとに一覧がある）。
    private func notify() {
        let post = { NotificationCenter.default.post(name: .bookmarksChanged, object: nil) }
        if Thread.isMainThread { post() } else { DispatchQueue.main.async(execute: post) }
    }

    /// 色ラベルの名前と色（macOS と同じ、Finder のタグの並び）。
    static let colors: [(name: String, title: String, color: UIColor)] = [
        ("red", L("Red"), .systemRed), ("orange", L("Orange"), .systemOrange), ("yellow", L("Yellow"), .systemYellow),
        ("green", L("Green"), .systemGreen), ("blue", L("Blue"), .systemBlue), ("purple", L("Purple"), .systemPurple),
        ("gray", L("Gray"), .systemGray),
    ]

    static func color(named name: String?) -> UIColor? { colors.first { $0.name == name }?.color }

    /// `query` の文字を `text` の中に順に（飛び飛びでよい）見つけられれば点数、なければ nil（macOS の Quick Open と
    /// 同じ点の付け方。続いているほど・先頭や区切りの直後ほど高い）。
    static func score(_ query: String, in text: String) -> Int? {
        let q = Array(query), t = Array(text)
        var score = 0, ti = 0, previous = -2
        for c in q {
            while ti < t.count, t[ti] != c { ti += 1 }
            guard ti < t.count else { return nil }
            if ti == previous + 1 { score += 5 }
            if ti == 0 || "/-_. ".contains(t[ti - 1]) { score += 8 }
            previous = ti
            ti += 1
        }
        return score * 100 - t.count
    }
}

extension Notification.Name {
    static let bookmarksChanged = Notification.Name("bookmarksChanged")
}
