import AmonhenKit
import AppKit
import SwiftUI

/// コミットのメッセージのテンプレート（Settings > Git の一覧の 1 つ）。
struct CommitTemplate: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var text: String
}

/// 利用者の設定。
enum Settings {
    /// commit-graph がないリポジトリで `git commit-graph write --reachable` を実行するか。
    /// リポジトリの `.git` に書き込むので、既定では行わない。
    static var writeCommitGraph: Bool {
        get { UserDefaults.standard.bool(forKey: "writeCommitGraph") }
        set { UserDefaults.standard.set(newValue, forKey: "writeCommitGraph") }
    }

    /// 手元のリポジトリの status で git の fsmonitor を使うか（既定は使う）。リポジトリごとに
    /// `git fsmonitor--daemon` が常駐し、status が速くなる。
    static var useFSMonitor: Bool {
        get { UserDefaults.standard.object(forKey: "useFSMonitor") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "useFSMonitor")
            Repository.setFSMonitor(newValue)
        }
    }

    /// SSH 先のリポジトリのコミットの署名を、手元の鍵で検証するか（既定は手元）。false なら SSH 先の git と鍵で
    /// 検証する。SSH 先ごとに決める（Settings > SSH Hosts の「接続」）。決めていない SSH 先は、前からの 1 つの値。
    /// 変えたら `signatureCheckChanged` を知らせる。
    static var checkRemoteSignaturesLocally: Bool {
        get { UserDefaults.standard.object(forKey: "checkRemoteSignaturesLocally") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "checkRemoteSignaturesLocally")
            NotificationCenter.default.post(name: .signatureCheckChanged, object: nil)
        }
    }

    nonisolated private static let signatureCheckByHostKey = "checkRemoteSignaturesLocallyByHost"

    /// `host` のリポジトリの署名を手元の鍵で検証するか。
    static func checkSignaturesLocally(on host: String) -> Bool {
        (UserDefaults.standard.dictionary(forKey: signatureCheckByHostKey) as? [String: Bool])?[host] ?? checkRemoteSignaturesLocally
    }

    /// `location`（SSH 先のリポジトリ）の署名を手元の鍵で検証するか。リポジトリを開くとき（裏のスレッド）に読む。
    nonisolated static func checksSignaturesLocally(at location: String) -> Bool {
        let defaults = UserDefaults.standard
        let fallback = defaults.object(forKey: "checkRemoteSignaturesLocally") as? Bool ?? true
        guard let host = sshHost(of: location) else { return fallback }
        return (defaults.dictionary(forKey: signatureCheckByHostKey) as? [String: Bool])?[host] ?? fallback
    }

    static func setCheckSignaturesLocally(_ value: Bool, on host: String) {
        var byHost = UserDefaults.standard.dictionary(forKey: signatureCheckByHostKey) as? [String: Bool] ?? [:]
        byHost[host] = value
        UserDefaults.standard.set(byHost, forKey: signatureCheckByHostKey)
        NotificationCenter.default.post(name: .signatureCheckChanged, object: nil)
    }

    /// 場所の SSH 先（`ssh://host/path`・`daemon:ssh://host/path` の host）。手元なら nil。
    nonisolated static func sshHost(of location: String) -> String? {
        let rest = location.hasPrefix("daemon:") ? String(location.dropFirst("daemon:".count)) : location
        guard rest.hasPrefix("ssh://") else { return nil }
        return String(rest.dropFirst("ssh://".count).prefix { $0 != "/" })
    }

    /// Settings > SSH Hosts で ＋ で加えた SSH 先（リポジトリやスキャンするフォルダがなくても一覧に残すもの）。
    static var sshHosts: [String] {
        get { UserDefaults.standard.stringArray(forKey: "sshHosts") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "sshHosts") }
    }

    nonisolated private static let hostOptionsKey = "sshHostOptions"

    /// SSH 先ごとの選択（エンジンと git。Settings > SSH Hosts）。つなぐたびにコアに渡す。
    nonisolated static func hostOptions(for host: String) -> HostOptions {
        guard let json = (UserDefaults.standard.dictionary(forKey: hostOptionsKey) as? [String: String])?[host],
              let options = try? JSONDecoder().decode(HostOptions.self, from: Data(json.utf8)) else { return HostOptions() }
        return options
    }

    /// `location` の SSH 先の選択を、コアに渡す JSON で（手元の場所や、何も選んでいなければ nil）。
    nonisolated static func hostOptionsJSON(for location: String) -> String? {
        sshHost(of: location).flatMap { hostOptions(for: $0).json }
    }

    /// 前の版が SSH 先ごとの選択に持っていた git を、SSH 先の Amon Hen の設定（`repository` はその SSH 先に
    /// リポジトリなしでつないだもの）へ移す。SSH 先の設定にもう git があれば、そちらを残す。移せたら（または
    /// 残すなら）アプリの側からは消す。つなぎ直さないよう、`hostOptionsChanged` は知らせない。
    static func moveHostGit(_ host: String, to repository: Repository) async {
        guard let old = hostOptions(for: host).git else { return }
        let moved = await Task.detached(priority: .utility) { () -> Bool in
            guard let current = try? repository.info(["op": "machineGit"], as: MachineGit.self) else { return false }
            if current.chosen != nil { return true }
            return (try? repository.run(["op": "setMachineGit", "git": old])) != nil
        }.value
        guard moved else { return }
        var options = hostOptions(for: host)
        options.git = nil
        storeHostOptions(options, for: host)
    }

    /// 変えたら `hostOptionsChanged`（object は SSH 先の名前）を知らせる。次につなぐときから効く。
    static func setHostOptions(_ options: HostOptions, for host: String) {
        storeHostOptions(options, for: host)
        NotificationCenter.default.post(name: .hostOptionsChanged, object: host)
    }

    /// 選択をそのまま（まだ移していない git も）残す。`hostOptionsChanged` は知らせない（どの糸からも呼べる。つなぐ
    /// 途中で決めた、エンジンを送るかの答えも。つなぎ直さないように）。
    nonisolated static func storeHostOptions(_ options: HostOptions, for host: String) {
        var all = UserDefaults.standard.dictionary(forKey: hostOptionsKey) as? [String: String] ?? [:]
        all[host] = options.isEmpty ? nil : (try? JSONEncoder().encode(options)).flatMap { String(data: $0, encoding: .utf8) }
        UserDefaults.standard.set(all, forKey: hostOptionsKey)
    }

    /// コミットの詳細に作者・コミッターの Gravatar のアバターを出すか（既定は出す。メールアドレスの SHA-256 を
    /// gravatar.com に送る）。変えたら `commitMessageStyleChanged` を知らせる。
    static var showAvatars: Bool {
        get { UserDefaults.standard.object(forKey: "showAvatars") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "showAvatars")
            NotificationCenter.default.post(name: .commitMessageStyleChanged, object: nil)
        }
    }

    // MARK: GitHub（gh で読む。変えたら `gitHubSettingsChanged` を知らせる）

    private static func gitHubBool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }

    private static func setGitHub(_ value: Any, _ key: String) {
        UserDefaults.standard.set(value, forKey: key)
        NotificationCenter.default.post(name: .gitHubSettingsChanged, object: nil)
    }

    /// History のコミットごとに CI の状態を読んで出すか（既定は出す）。
    static var gitHubCIStatus: Bool {
        get { gitHubBool("gitHubCIStatus", default: true) }
        set { setGitHub(newValue, "gitHubCIStatus") }
    }

    /// コミットの作者の GitHub のアバターを使うか（既定は使う。使わなければ Gravatar だけ）。
    static var gitHubAvatars: Bool {
        get { gitHubBool("gitHubAvatars", default: true) }
        set { setGitHub(newValue, "gitHubAvatars") }
    }

    /// CI を読むブランチに、既定のブランチも含めるか（既定は含める。外すと今のブランチだけ）。
    static var gitHubCIDefaultBranch: Bool {
        get { gitHubBool("gitHubCIDefaultBranch", default: true) }
        set { setGitHub(newValue, "gitHubCIDefaultBranch") }
    }

    /// ブランチごとに読む直近のコミットの数（既定は 100）。
    static var gitHubCICommits: Int {
        get { [30, 50, 100].contains(UserDefaults.standard.integer(forKey: "gitHubCICommits")) ? UserDefaults.standard.integer(forKey: "gitHubCICommits") : 100 }
        set { setGitHub(newValue, "gitHubCICommits") }
    }

    /// アバターの URL は、ウィンドウを開いて最初の 1 回だけ読むか（既定はそうする。2 回目からは CI の状態だけを読む）。
    static var gitHubAvatarsOnce: Bool {
        get { gitHubBool("gitHubAvatarsOnce", default: true) }
        set { setGitHub(newValue, "gitHubAvatarsOnce") }
    }

    /// コミットの本文を等幅で出すか（既定は等幅）。変えたら `commitMessageStyleChanged` を知らせる。
    static var monospacedCommitMessage: Bool {
        get { UserDefaults.standard.object(forKey: "monospacedCommitMessage") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "monospacedCommitMessage")
            NotificationCenter.default.post(name: .commitMessageStyleChanged, object: nil)
        }
    }

    /// 選んだコミットの祖先を強調するか（既定はする）。変えたら `highlightAncestorsChanged` を知らせる。
    static var highlightAncestors: Bool {
        get { UserDefaults.standard.object(forKey: "highlightAncestors") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "highlightAncestors")
            NotificationCenter.default.post(name: .highlightAncestorsChanged, object: nil)
        }
    }

    /// 開いているすべてのリポジトリを、何分ごとに自動で fetch するか（0 ならしない）。変えたら
    /// `autoFetchChanged` を知らせ、開いているウィンドウがタイマーを組み直す。
    static var autoFetchMinutes: Int {
        get { UserDefaults.standard.integer(forKey: "autoFetchMinutes") }
        set {
            UserDefaults.standard.set(newValue, forKey: "autoFetchMinutes")
            NotificationCenter.default.post(name: .autoFetchChanged, object: nil)
        }
    }

    /// コミットのメッセージのテンプレートの一覧（この Mac。Settings > Git）。リポジトリは `amonhen.commitTemplate` に
    /// 名前を書いて選ぶ（docs/ux.md の 4.5）。
    static var commitTemplates: [CommitTemplate] {
        get {
            UserDefaults.standard.data(forKey: "commitTemplates")
                .flatMap { try? JSONDecoder().decode([CommitTemplate].self, from: $0) } ?? []
        }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "commitTemplates") }
    }

    /// History の変更ファイルを、差分の左に木で出すか（既定はメッセージと差分の間に一覧）。
    /// 変えたら `historyFileTreeChanged` を知らせる。
    static var historyFileTree: Bool {
        get { UserDefaults.standard.bool(forKey: "historyFileTree") }
        set {
            UserDefaults.standard.set(newValue, forKey: "historyFileTree")
            NotificationCenter.default.post(name: .historyFileTreeChanged, object: nil)
        }
    }

    /// 差分の長い行を、横にスクロールさせずに折り返すか（アプリ全体。History・Working Copy などすべての差分）。
    /// 変えたら `diffWrapLinesChanged` を知らせる。起動の引数 `-wrapDiffLines YES` でも入れられる。
    static var wrapDiffLines: Bool {
        get { UserDefaults.standard.bool(forKey: "wrapDiffLines") }
        set {
            UserDefaults.standard.set(newValue, forKey: "wrapDiffLines")
            NotificationCenter.default.post(name: .diffWrapLinesChanged, object: nil)
        }
    }


    /// 複数のファイルを並べた差分（History のコミット、Working Copy で選んだファイル）で、開いて並べるファイルの数。
    static let diffOpenFilesChoices = [5, 10, 20, 50, 100]
    static var diffOpenFiles: Int {
        get {
            let value = UserDefaults.standard.integer(forKey: "diffOpenFiles")
            return diffOpenFilesChoices.contains(value) ? value : 20
        }
        set { UserDefaults.standard.set(newValue, forKey: "diffOpenFiles") }
    }

    /// Working Copy の差分で行を stage・unstage する形: 選んでから見出しの行・Space・右クリックで（`select`）、
    /// 行の左の変更の帯・行番号を押して（`bar`）。変えたら `lineStageStyleChanged` を知らせる。
    enum LineStageStyle: String, CaseIterable { case select, bar }
    static var lineStageStyle: LineStageStyle {
        get { UserDefaults.standard.string(forKey: "lineStageStyle").flatMap(LineStageStyle.init) ?? .select }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "lineStageStyle")
            NotificationCenter.default.post(name: .lineStageStyleChanged, object: nil)
        }
    }

    /// File History にマージのコミットも出すか（既定は出さない）。変えたら `fileHistoryMergesChanged` を知らせる。
    static var fileHistoryMerges: Bool {
        get { UserDefaults.standard.bool(forKey: "fileHistoryMerges") }
        set {
            UserDefaults.standard.set(newValue, forKey: "fileHistoryMerges")
            NotificationCenter.default.post(name: .fileHistoryMergesChanged, object: nil)
        }
    }

    /// リポジトリ（手元も SSH 先も）を、共有の daemon 越しに開くか（既定は開かない。このアプリの中で開く）。
    static var openThroughDaemon: Bool {
        get { UserDefaults.standard.bool(forKey: "openThroughDaemon") }
        set { UserDefaults.standard.set(newValue, forKey: "openThroughDaemon") }
    }

    /// git と ssh にほかに渡す環境変数の名前（コンマ区切り。設定の「環境変数」の表で選ぶ。`AMONHEN_PASS_ENV`）。
    static var addedEnvironmentNames: String {
        get { UserDefaults.standard.string(forKey: "addedEnvironmentNames") ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: "addedEnvironmentNames") }
    }

    /// `addedEnvironmentNames` の名前の一覧。
    nonisolated static var addedEnvironmentNameList: [String] {
        (UserDefaults.standard.string(forKey: "addedEnvironmentNames") ?? "")
            .split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init)
    }

    /// ログインシェルの環境変数（PATH・SSH_AUTH_SOCK・GIT_* など）を使うか（既定は使う。`ShellEnvironment`）。
    static var importShellEnvironment: Bool {
        get { UserDefaults.standard.object(forKey: "importShellEnvironment") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "importShellEnvironment") }
    }

    /// 開いたリポジトリを、まだ一覧のどこにもなければブックマークに入れるか（既定は入れる）。
    static var autoBookmark: Bool {
        get { UserDefaults.standard.object(forKey: "autoBookmark") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoBookmark") }
    }

    /// 前の版がアプリの defaults に持っていた git（`gitExecutable`）を、この Mac の Amon Hen の設定
    /// （`settings.json`。CLI・daemon・VSCode 拡張も従う）に移す（起動時）。設定にもう git があれば、そちらを残す。
    static func moveGitExecutable() {
        guard let old = UserDefaults.standard.string(forKey: "gitExecutable") else { return }
        if !old.isEmpty, MachineGit.thisMac?.chosen == nil {
            guard (try? MachineGit.setThisMac(old)) != nil else { return }
        }
        UserDefaults.standard.removeObject(forKey: "gitExecutable")
    }

    /// 外部のエディタ（.app のパス）。nil・空なら自動（`ExternalEditor.automatic`）。
    static var externalEditor: String? {
        get { UserDefaults.standard.string(forKey: "externalEditor") }
        set { UserDefaults.standard.set(newValue, forKey: "externalEditor") }
    }

    /// マージエディタを開いたときに、間違えようのないコンフリクトを Magic Merge で解くか（既定は解く）。
    static var autoMagicMerge: Bool {
        get { UserDefaults.standard.object(forKey: "autoMagicMerge") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoMagicMerge") }
    }

    /// History の行を 1 行にするか（既定は件名と作者・日時の 2 行）。変えたら `historyRowsChanged` を知らせる。
    static var compactHistoryRows: Bool {
        get { UserDefaults.standard.bool(forKey: "compactHistoryRows") }
        set {
            UserDefaults.standard.set(newValue, forKey: "compactHistoryRows")
            NotificationCenter.default.post(name: .historyRowsChanged, object: nil)
        }
    }

    /// History の行に出す項目（既定はすべて）。変えたら `historyRowsChanged` を知らせる。
    static var historyItems: HistoryItems {
        get {
            // 値がなければすべて（0 は「何も出さない」）。`integer(forKey:)` は引数（`-historyItems 3`）の文字列も数にする。
            let defaults = UserDefaults.standard
            return defaults.object(forKey: "historyItems") == nil ? .all : HistoryItems(rawValue: defaults.integer(forKey: "historyItems"))
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "historyItems")
            NotificationCenter.default.post(name: .historyRowsChanged, object: nil)
        }
    }

    /// History の行を実際に 1 行で出すか: 設定で 1 行にしたか、作者・日時の行に出す項目が 1 つもないとき。
    static var oneLineHistoryRows: Bool { compactHistoryRows || !historyItems.hasMeta }

    /// 構文の色のテーマ（明るい外観・暗い外観で別。`SyntaxTheme` の名前）。変えたら `syntaxThemeChanged` を知らせる。
    static var syntaxThemeLight: String {
        get { UserDefaults.standard.string(forKey: "syntaxThemeLight") ?? SyntaxTheme.system.name }
        set {
            UserDefaults.standard.set(newValue, forKey: "syntaxThemeLight")
            NotificationCenter.default.post(name: .syntaxThemeChanged, object: nil)
        }
    }

    static var syntaxThemeDark: String {
        get { UserDefaults.standard.string(forKey: "syntaxThemeDark") ?? SyntaxTheme.system.name }
        set {
            UserDefaults.standard.set(newValue, forKey: "syntaxThemeDark")
            NotificationCenter.default.post(name: .syntaxThemeChanged, object: nil)
        }
    }

    /// Markdown の図の配色（`syntax`: 構文の色のテーマから、`pele`、`mermaid`: 外観に合わせる。既定）。変えたら `syntaxThemeChanged` を知らせる。
    static var diagramColors: String {
        get { UserDefaults.standard.string(forKey: "diagramColors") ?? "mermaid" }
        set {
            UserDefaults.standard.set(newValue, forKey: "diagramColors")
            NotificationCenter.default.post(name: .syntaxThemeChanged, object: nil)
        }
    }

    /// gantt の日付を数える時間帯（IANA の名前。空なら OS の時間帯）。変えたら `ganttTimeZoneChanged` を知らせる。
    static var ganttTimeZone: String {
        get { UserDefaults.standard.string(forKey: "ganttTimeZone") ?? "" }
        set {
            UserDefaults.standard.set(newValue, forKey: "ganttTimeZone")
            NotificationCenter.default.post(name: .ganttTimeZoneChanged, object: nil)
        }
    }

    /// 本文に重ねた Markdown の目次の、後ろのぼかしの強さ（0...1）。変えたら `outlineLookChanged` を知らせる。
    static var outlineBlur: Double {
        get { UserDefaults.standard.object(forKey: "outlineBlur") == nil ? 0.4 : UserDefaults.standard.double(forKey: "outlineBlur") }
        set {
            UserDefaults.standard.set(newValue, forKey: "outlineBlur")
            NotificationCenter.default.post(name: .outlineLookChanged, object: nil)
        }
    }

    /// 本文に重ねた Markdown の目次の地の透過率（0...0.9）。変えたら `outlineLookChanged` を知らせる。
    static var outlineTransparency: Double {
        get {
            UserDefaults.standard.object(forKey: "outlineTransparency") == nil
                ? 0.25 : UserDefaults.standard.double(forKey: "outlineTransparency")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "outlineTransparency")
            NotificationCenter.default.post(name: .outlineLookChanged, object: nil)
        }
    }

    /// Markdown の数式の大きさ（本文の字に対する倍率）。変えたら `mathSettingsChanged` を知らせる。
    static var mathScale: Double {
        get {
            let value = UserDefaults.standard.double(forKey: "mathScale")
            return value > 0 ? value : MarkdownBlock.Formula.fontScale
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "mathScale")
            NotificationCenter.default.post(name: .mathSettingsChanged, object: nil)
        }
    }

    /// 1 つの Markdown のファイルで数式を描く時間の上限（秒。0 は上限なし）。変えたらコアに渡し、`mathSettingsChanged`
    /// を知らせる。
    static var mathTimeLimit: Int {
        get {
            // 起動の引数（`-mathTimeLimit 0`）は文字で届くので、integer で読む
            UserDefaults.standard.object(forKey: "mathTimeLimit") == nil
                ? MarkdownBlock.Formula.defaultTimeLimit : UserDefaults.standard.integer(forKey: "mathTimeLimit")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: "mathTimeLimit")
            MarkdownBlock.Formula.setTimeLimit(seconds: newValue)
            NotificationCenter.default.post(name: .mathSettingsChanged, object: nil)
        }
    }

    /// 起動したときに、数式の時間の上限をコアに渡す。
    static func applyMathTimeLimit() {
        MarkdownBlock.Formula.setTimeLimit(seconds: mathTimeLimit)
    }

    /// 今の gantt の時間帯（名前が読めなければ OS の時間帯）。
    static var ganttZone: TimeZone {
        let name = ganttTimeZone
        return name.isEmpty ? TimeZone.current : TimeZone(identifier: name) ?? TimeZone.current
    }

    /// 読み込んだ Mermaid のテーマ（名前 → 中身）。「図の配色」の `mermaid-import:名前` で選ぶ。
    static var importedMermaidThemes: [String: MermaidThemeConfig] {
        get {
            UserDefaults.standard.data(forKey: "importedMermaidThemes")
                .flatMap { try? JSONDecoder().decode([String: MermaidThemeConfig].self, from: $0) } ?? [:]
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "importedMermaidThemes")
            NotificationCenter.default.post(name: .syntaxThemeChanged, object: nil)
        }
    }

    /// 差分の色は、テーマに関係なく標準の色を使う（構文の色はテーマのまま）。
    static var diffStandardColors: Bool {
        get { UserDefaults.standard.bool(forKey: "diffStandardColors") }
        set {
            UserDefaults.standard.set(newValue, forKey: "diffStandardColors")
            NotificationCenter.default.post(name: .syntaxThemeChanged, object: nil)
        }
    }

    /// History の並び順（既定は日付順）。変えたら `historyOrderChanged` を知らせる。
    static var historyOrder: HistoryOrder {
        get { UserDefaults.standard.string(forKey: "historyOrder").flatMap(HistoryOrder.init(name:)) ?? .date }
        set {
            UserDefaults.standard.set(newValue.name, forKey: "historyOrder")
            NotificationCenter.default.post(name: .historyOrderChanged, object: nil)
        }
    }
}

extension HistoryOrder {
    /// 設定・メニューで使う名前。
    var name: String {
        switch self {
        case .date: "date"
        case .topo: "topo"
        }
    }

    init?(name: String) {
        guard let order = Self.allCases.first(where: { $0.name == name }) else { return nil }
        self = order
    }

    var title: String {
        switch self {
        case .date: L("Date Order")
        case .topo: L("Topological Order")
        }
    }

    var toolTip: String {
        switch self {
        case .date: L("Newest first wherever the graph allows (like git log --date-order)")
        case .topo: L("Keep a branch’s commits together under the merge that brought them in (like git log --topo-order)")
        }
    }
}

/// History の行に出す項目。件名はいつも出す。
nonisolated struct HistoryItems: OptionSet, Sendable, Hashable {
    let rawValue: Int
    /// ブランチ・タグ（と worktree）のラベル。
    static let refs = HistoryItems(rawValue: 1)
    static let author = HistoryItems(rawValue: 2)
    static let date = HistoryItems(rawValue: 4)
    /// 短いコミット ID。
    static let id = HistoryItems(rawValue: 8)
    /// 署名の検証結果の印。
    static let signature = HistoryItems(rawValue: 16)
    /// GitHub の CI の状態の印。
    static let ci = HistoryItems(rawValue: 32)
    static let all: HistoryItems = [.refs, .author, .date, .id, .signature, .ci]
    /// 作者・日時の行に出すものがあるか。
    var hasMeta: Bool { !isDisjoint(with: [.author, .date, .id]) }
}

extension Notification.Name {
    static let historyRowsChanged = Notification.Name("historyRowsChanged")
    static let historyOrderChanged = Notification.Name("historyOrderChanged")
    static let highlightAncestorsChanged = Notification.Name("highlightAncestorsChanged")
    static let signatureCheckChanged = Notification.Name("signatureCheckChanged")
    static let commitMessageStyleChanged = Notification.Name("commitMessageStyleChanged")
    static let historyFileTreeChanged = Notification.Name("historyFileTreeChanged")
    static let diffWrapLinesChanged = Notification.Name("diffWrapLinesChanged")
    static let lineStageStyleChanged = Notification.Name("lineStageStyleChanged")
    static let fileHistoryMergesChanged = Notification.Name("fileHistoryMergesChanged")
    static let gitHubSettingsChanged = Notification.Name("gitHubSettingsChanged")
    static let autoFetchChanged = Notification.Name("autoFetchChanged")
    /// AI の CLI の選択が変わった（AI のボタンを出す・隠す）。
    static let assistantChanged = Notification.Name("assistantChanged")
    /// SSH 先ごとの選択（エンジン・git）が変わった（object は SSH 先の名前）。
    static let hostOptionsChanged = Notification.Name("hostOptionsChanged")
}


/// SSH 先ごとの選択（Settings > SSH Hosts の「接続」のエンジンと、「環境変数」のログインシェル）。コアの `HostOptions`
/// （`crates/remote/src/ssh.rs`）と同じ形で、JSON にして渡す。SSH 先で使う git は SSH 先の Amon Hen の設定にある。
nonisolated struct HostOptions: Codable, Equatable, Sendable {
    /// 前の版がここに持っていた、SSH 先で使う git（つないだときに SSH 先の設定へ移す。`Settings.moveHostGit`）。
    var git: String?
    /// `installed`（PATH の amonhen）・`sent`（Amon Hen が送り込むもの）・`/` で始まるパス。nil なら自動。
    var engine: String?
    /// 合うものがなければ送り込むか。true なら聞かずに送り、false なら送らない。nil なら送る前に聞く
    /// （`EngineConsent`）。
    var push: Bool?
    /// エンジンを SSH 先のログインシェル経由で起動するか（`~/.profile` などの PATH・`GIT_*` を受け取る）。nil なら
    /// 起動しない。
    var loginShell: Bool?
    /// 利用者が送ってよいと答えたエンジン（中身のハッシュ）。つなぐ 1 回だけのもので、残さない。
    var sendEngine: String?

    var isEmpty: Bool { git == nil && engine == nil && push == nil && loginShell == nil && sendEngine == nil }

    /// コアに渡す JSON（エンジンの起動に使うものを何も選んでいなければ nil。git は渡さない）。
    var json: String? {
        var sent = self
        sent.git = nil
        guard !sent.isEmpty, let data = try? JSONEncoder().encode(sent) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

/// pull での上流の取り込み方（`crates/model` の `PullMode`）。
enum PullMode: String, CaseIterable {
    /// git の設定（`pull.rebase`・`pull.ff`）に任せる。端末の `git pull` と同じ。
    case git
    case merge, rebase, fastForwardOnly

    var title: String {
        switch self {
        case .git: L("Follow git’s settings")
        case .merge: "Merge"
        case .rebase: "Rebase"
        case .fastForwardOnly: "Fast-Forward Only"
        }
    }

    /// 取り込み方そのもの（`.git` 以外）。
    static let methods: [PullMode] = [.merge, .rebase, .fastForwardOnly]
}

/// Merge の取り込み方（コアの `merge`・`mergeInto` の `mode`）。覚えず、毎回 git の設定から始める。
enum MergeMode: String, CaseIterable {
    /// git の設定（`merge.ff`）に任せる。端末の `git merge` と同じ。
    case git
    case fastForwardOnly, noFastForward, squash

    var title: String {
        switch self {
        case .git: L("Follow git’s settings")
        case .fastForwardOnly: "Fast-Forward Only"
        case .noFastForward: L("Always Create a Merge Commit")
        case .squash: L("Squash into One Commit")
        }
    }

    var toolTip: String {
        switch self {
        case .git: L("Uses merge.ff, as git merge in a terminal does: fast-forward when possible, otherwise a merge commit.")
        case .fastForwardOnly: L("Only moves the branch forward; stops if the branches have diverged (git merge --ff-only).")
        case .noFastForward: L("Makes a merge commit even when the branch could move forward (git merge --no-ff).")
        case .squash: L("Makes one ordinary commit with all the changes (git merge --squash, then commit). The branch isn’t marked as merged.")
        }
    }
}

/// Settings ウィンドウ（⌘,）の中身。開くたびに `Settings` から読み直し、変えたらすぐ書き戻す。
@Observable
final class SettingsModel {
    var autoFetchMinutes = Settings.autoFetchMinutes { didSet { Settings.autoFetchMinutes = autoFetchMinutes } }
    var diffOpenFiles = Settings.diffOpenFiles { didSet { Settings.diffOpenFiles = diffOpenFiles } }
    var lineStageStyle = Settings.lineStageStyle { didSet { Settings.lineStageStyle = lineStageStyle } }
    var monospacedCommitMessage = Settings.monospacedCommitMessage {
        didSet { Settings.monospacedCommitMessage = monospacedCommitMessage }
    }
    var showAvatars = Settings.showAvatars { didSet { Settings.showAvatars = showAvatars } }
    var gitHubCIStatus = Settings.gitHubCIStatus { didSet { Settings.gitHubCIStatus = gitHubCIStatus } }
    var gitHubAvatars = Settings.gitHubAvatars { didSet { Settings.gitHubAvatars = gitHubAvatars } }
    var gitHubCIDefaultBranch = Settings.gitHubCIDefaultBranch { didSet { Settings.gitHubCIDefaultBranch = gitHubCIDefaultBranch } }
    var gitHubCICommits = Settings.gitHubCICommits { didSet { Settings.gitHubCICommits = gitHubCICommits } }
    var gitHubAvatarsOnce = Settings.gitHubAvatarsOnce { didSet { Settings.gitHubAvatarsOnce = gitHubAvatarsOnce } }
    var autoBookmark = Settings.autoBookmark { didSet { Settings.autoBookmark = autoBookmark } }
    var externalEditor = Settings.externalEditor ?? "" { didSet { Settings.externalEditor = externalEditor } }
    var openThroughDaemon = Settings.openThroughDaemon { didSet { Settings.openThroughDaemon = openThroughDaemon } }
    var historyFileTree = Settings.historyFileTree { didSet { Settings.historyFileTree = historyFileTree } }
    var fileHistoryMerges = Settings.fileHistoryMerges { didSet { Settings.fileHistoryMerges = fileHistoryMerges } }
    var autoMagicMerge = Settings.autoMagicMerge { didSet { Settings.autoMagicMerge = autoMagicMerge } }
    var writeCommitGraph = Settings.writeCommitGraph { didSet { Settings.writeCommitGraph = writeCommitGraph } }
    var useFSMonitor = Settings.useFSMonitor { didSet { Settings.useFSMonitor = useFSMonitor } }
    var assistant = Settings.assistant {
        didSet {
            Settings.assistant = assistant
            assistantModel = Settings.assistantModel(assistant)
            NotificationCenter.default.post(name: .assistantChanged, object: nil)
        }
    }
    var assistantModel = Settings.assistantModel(Settings.assistant) {
        didSet { Settings.setAssistantModel(assistantModel, for: assistant) }
    }
    var assistantLayout = Settings.assistantLayout { didSet { Settings.assistantLayout = assistantLayout } }
    var assistantLanguage = Settings.assistantLanguage { didSet { Settings.assistantLanguage = assistantLanguage } }
    var translationEngine = Settings.translationEngine { didSet { Settings.translationEngine = translationEngine } }
    var assistantVersion: String?
    var backdrop = BackdropSettings.app { didSet { if backdrop != oldValue { BackdropSettings.app = backdrop } } }
    var syntaxThemeLight = Settings.syntaxThemeLight { didSet { Settings.syntaxThemeLight = syntaxThemeLight } }
    var syntaxThemeDark = Settings.syntaxThemeDark { didSet { Settings.syntaxThemeDark = syntaxThemeDark } }
    var importedThemes = SyntaxTheme.imported { didSet { SyntaxTheme.imported = importedThemes } }
    var diffStandardColors = Settings.diffStandardColors { didSet { Settings.diffStandardColors = diffStandardColors } }
    var diagramColors = Settings.diagramColors { didSet { Settings.diagramColors = diagramColors } }
    var ganttTimeZone = Settings.ganttTimeZone { didSet { Settings.ganttTimeZone = ganttTimeZone } }
    var outlineTransparency = Settings.outlineTransparency {
        didSet { if outlineTransparency != oldValue { Settings.outlineTransparency = outlineTransparency } }
    }
    var outlineBlur = Settings.outlineBlur { didSet { if outlineBlur != oldValue { Settings.outlineBlur = outlineBlur } } }
    var mathScale = Settings.mathScale { didSet { if mathScale != oldValue { Settings.mathScale = mathScale } } }
    var mathTimeLimit = Settings.mathTimeLimit {
        didSet { if mathTimeLimit != oldValue { Settings.mathTimeLimit = mathTimeLimit } }
    }
    var importedMermaidThemes = Settings.importedMermaidThemes {
        didSet { Settings.importedMermaidThemes = importedMermaidThemes }
    }
    var checkRemoteSignaturesLocally = Settings.checkRemoteSignaturesLocally {
        didSet { Settings.checkRemoteSignaturesLocally = checkRemoteSignaturesLocally }
    }

    /// メニューで変えた分を拾う（同じ値なら書き戻さない）。
    func reload() {
        if autoFetchMinutes != Settings.autoFetchMinutes { autoFetchMinutes = Settings.autoFetchMinutes }
        if monospacedCommitMessage != Settings.monospacedCommitMessage {
            monospacedCommitMessage = Settings.monospacedCommitMessage
        }
        if showAvatars != Settings.showAvatars { showAvatars = Settings.showAvatars }
        if openThroughDaemon != Settings.openThroughDaemon { openThroughDaemon = Settings.openThroughDaemon }
        if gitHubCIStatus != Settings.gitHubCIStatus { gitHubCIStatus = Settings.gitHubCIStatus }
        if gitHubAvatars != Settings.gitHubAvatars { gitHubAvatars = Settings.gitHubAvatars }
        if gitHubCIDefaultBranch != Settings.gitHubCIDefaultBranch { gitHubCIDefaultBranch = Settings.gitHubCIDefaultBranch }
        if gitHubCICommits != Settings.gitHubCICommits { gitHubCICommits = Settings.gitHubCICommits }
        if gitHubAvatarsOnce != Settings.gitHubAvatarsOnce { gitHubAvatarsOnce = Settings.gitHubAvatarsOnce }
        if historyFileTree != Settings.historyFileTree { historyFileTree = Settings.historyFileTree }
        if fileHistoryMerges != Settings.fileHistoryMerges { fileHistoryMerges = Settings.fileHistoryMerges }
        if autoMagicMerge != Settings.autoMagicMerge { autoMagicMerge = Settings.autoMagicMerge }
        if writeCommitGraph != Settings.writeCommitGraph { writeCommitGraph = Settings.writeCommitGraph }
        if useFSMonitor != Settings.useFSMonitor { useFSMonitor = Settings.useFSMonitor }
        if checkRemoteSignaturesLocally != Settings.checkRemoteSignaturesLocally {
            checkRemoteSignaturesLocally = Settings.checkRemoteSignaturesLocally
        }
    }
}

/// 項目の下に添える説明。
struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// General: アプリの挙動。エディタは、アプリのどこから「エディタで開く」ときも同じものを使う。
struct GeneralSettings: View {
    @Bindable var model: SettingsModel
    @State private var installed = ExternalEditor.installed

    var body: some View {
        Form {
            Section {
                Toggle(L("Bookmark repositories you open"), isOn: $model.autoBookmark)
                Picker(L("Fetch automatically"), selection: $model.autoFetchMinutes) {
                    Text(L("Never")).tag(0)
                    ForEach([5, 15, 30, 60], id: \.self) { Text(L("Every %ld minutes", $0)).tag($0) }
                }
            }
            Section {
                Picker(L("External Editor"), selection: $model.externalEditor) {
                    Text(ExternalEditor.automatic.map { L("Automatic (%@)", $0.name) } ?? L("Automatic")).tag("")
                    Divider()
                    ForEach(installed) { app in Text(app.name).tag(app.url.path) }
                    if !model.externalEditor.isEmpty, !installed.contains(where: { $0.url.path == model.externalEditor }) {
                        Text(ExternalEditor.displayName(URL(fileURLWithPath: model.externalEditor))).tag(model.externalEditor)
                    }
                    Divider()
                    Text(L("Other…")).tag("other")
                }
                .onChange(of: model.externalEditor) { previous, value in
                    // 選んでいる間も、今の値を出しておく（選んだら変える）。
                    if value == "other" {
                        model.externalEditor = previous == "other" ? "" : previous
                        chooseOther()
                    }
                }
            }
            if let updater = Updater.controller?.updater {
                UpdateSettingsSection(updater: updater)
            }
        }
        .settingsForm()
        .onAppear { installed = ExternalEditor.installed }
    }

    private func chooseOther() {
        let model = model
        Self.chooseEditor(in: nil) { path in
            if let path { model.externalEditor = path }
        }
    }

    /// この Mac のアプリを選ぶシート。
    static func chooseEditor(in window: NSWindow?, done: @escaping (String?) -> Void) {
        let places: [String] = ["/Applications", "~/Applications", "/System/Applications"].filter {
            FileManager.default.fileExists(atPath: ($0 as NSString).expandingTildeInPath)
        }
        FilePicker.presentLocal(title: L("External Editor"), message: L("Choose the app to open files in."),
                                kind: .application, initial: "/Applications", places: places, in: window) { done($0?.first) }
    }
}

/// Accounts: 外部サービス。今は GitHub の表示だけ（アカウントとトークンは後）。
private struct AccountsSettings: View {
    @Bindable var model: SettingsModel
    var body: some View {
        Form {
            Section("GitHub") {
                Toggle(L("Show each commit’s CI status in History"), isOn: $model.gitHubCIStatus)
                Toggle(L("Use commit authors’ GitHub avatars"), isOn: $model.gitHubAvatars)
                Picker(L("Branches to read CI for"), selection: $model.gitHubCIDefaultBranch) {
                    Text(L("Current and default branch")).tag(true)
                    Text(L("Current branch only")).tag(false)
                }
                .disabled(!model.gitHubCIStatus && !model.gitHubAvatars)
                Picker(L("Commits to read per branch"), selection: $model.gitHubCICommits) {
                    ForEach([100, 50, 30], id: \.self) { Text(L("Last %ld", $0)).tag($0) }
                }
                .disabled(!model.gitHubCIStatus && !model.gitHubAvatars)
                Toggle(L("Read avatar URLs only once per window"), isOn: $model.gitHubAvatarsOnce)
                    .disabled(!model.gitHubAvatars)
            }
        }
        .settingsForm()
    }
}

/// Diff & Merge: マージエディタ。
private struct DiffMergeSettings: View {
    @Bindable var model: SettingsModel
    var body: some View {
        Form {
            Section(L("Diff")) {
                Picker(L("Files to open together"), selection: $model.diffOpenFiles) {
                    ForEach(Settings.diffOpenFilesChoices, id: \.self) { Text("\($0)").tag($0) }
                }
                Text(L("When a diff lists several files (a commit in History, files selected in Working Copy), this many are shown open from the top."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Picker(L("Staging lines"), selection: $model.lineStageStyle) {
                    Text(L("Select lines, then use the hunk header")).tag(Settings.LineStageStyle.select)
                    Text(L("Click the change bar or line numbers")).tag(Settings.LineStageStyle.bar)
                }
                Text(L("How lines are staged and unstaged in the Working Copy diff. Space and the right-click menu work either way."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section(L("Merge Editor")) {
                Toggle(L("Resolve unambiguous conflicts when the merge editor opens"), isOn: $model.autoMagicMerge)
            }
        }
        .settingsForm()
    }
}

/// 共有のテンプレートの一覧（この Mac。`Settings.commitTemplates` に置く）。Settings > Git > コミットで編集し、
/// リポジトリはその Settings > コミットで 1 つを選ぶ。
@Observable
final class TemplateLibrary {
    static let shared = TemplateLibrary()
    var templates = Settings.commitTemplates { didSet { Settings.commitTemplates = templates } }
}

/// Settings > Git > コミットの、共有のテンプレートの一覧。名前の一覧と ＋／−／編集…。本文はシートで書く。
struct TemplateLibrarySection: View {
    @State private var library = TemplateLibrary.shared
    @State private var selected: UUID?
    @State private var editing: UUID?

    var body: some View {
        Section(L("Shared Templates")) {
            List(selection: $selected) {
                ForEach(library.templates) { t in
                    Text(t.name.isEmpty ? L("Untitled") : t.name).tag(t.id)
                }
            }
            .frame(height: 140)
            .contextMenu(forSelectionType: UUID.self) { ids in
                if let id = ids.first { Button(L("Edit…")) { editing = id } }
            } primaryAction: { ids in
                editing = ids.first
            }
            HStack(spacing: 8) {
                Button { add() } label: { Image(systemName: "plus") }
                Button { remove() } label: { Image(systemName: "minus") }.disabled(selected == nil)
                Spacer()
                Button(L("Edit…")) { editing = selected }.disabled(selected == nil)
            }
            .buttonStyle(.borderless)
        }
        .sheet(item: Binding(get: { editing.flatMap { id in library.templates.first { $0.id == id } } }, set: { editing = $0?.id })) { t in
            TemplateSheet(library: library, id: t.id)
        }
    }

    private func add() {
        let t = CommitTemplate(name: L("Untitled"), text: "")
        library.templates.append(t)
        selected = t.id
        editing = t.id
    }

    private func remove() {
        library.templates.removeAll { $0.id == selected }
        selected = nil
    }
}

/// テンプレートの名前と本文を書くシート。
private struct TemplateSheet: View {
    @Bindable var library: TemplateLibrary
    let id: UUID
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let i = library.templates.firstIndex(where: { $0.id == id }) {
                TextField(L("Name"), text: $library.templates[i].name)
                TextEditor(text: $library.templates[i].text)
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 480, height: 240)
            }
            HStack {
                Spacer()
                Button(L("Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding()
    }
}

private struct AppearanceSettings: View {
    @Bindable var model: SettingsModel
    var body: some View {
        Form {
            // History の並び順・1 行表示・祖先の強調・行に出す項目は、History の上の表示のボタンで変える（ここには置かない）。
            Section(L("Commit Details")) {
                Toggle(L("Show the message in a monospaced font"), isOn: $model.monospacedCommitMessage)
                Toggle(L("Show avatars"), isOn: $model.showAvatars)
                Note(L("Fetched from Gravatar (sends a hash of the email address to gravatar.com)."))
                Toggle(L("Show changed files as a tree"), isOn: $model.historyFileTree)
            }
            Section("File History") {
                Toggle(L("Show merge commits"), isOn: $model.fileHistoryMerges)
            }
        }
        .settingsForm()
    }
}

/// キャッシュのファイルの大きさと消去（Settings > Performance）。
enum CacheFiles {
    /// History のキャッシュの置き場所: アプリのものと、共有の daemon のもの（snapshot 版では別のフォルダ）。
    /// 中の `history-` で始まるもの（コアの `cache::total_size`・`cache::remove_all` と同じ）。
    static var historyCaches: [URL] {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dirs = Set([Bundle.main.bundleIdentifier ?? "io.github.fukusaka.amonhen", "io.github.fukusaka.amonhen"])
            .map { caches.appendingPathComponent($0) }
        return dirs.flatMap { dir in
            ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("history-") || $0.lastPathComponent == "history.bin" }
        }
    }

    /// `urls`（ファイルかフォルダ）の大きさの合計。
    static func size(of urls: [URL]) -> Int64 {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey]
        return urls.reduce(0) { total, url in
            let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))?
                .compactMap { $0 as? URL } ?? [url]
            return total + files.reduce(0) { sum, file in
                guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true else { return sum }
                return sum + Int64(values.fileSize ?? 0)
            }
        }
    }

    /// 大きさの表示（0 も「Zero KB」ではなく数で出す）。
    static func format(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowsNonnumericFormatting = false
        return f.string(fromByteCount: bytes)
    }

    static func remove(_ urls: [URL]) throws {
        for url in urls where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}

/// キャッシュの行: 名前を左に、大きさと消すボタンを右に。大きさは、出すたびと消したあとに数え直す。
private struct CacheRow: View {
    let title: String
    let note: String
    let size: () -> Int64
    let clear: () throws -> Void
    @State private var bytes: Int64 = 0

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text(title)
                Spacer()
                Text(CacheFiles.format(bytes)).foregroundStyle(.secondary)
                Button(L("Clear")) {
                    do {
                        try clear()
                    } catch {
                        let alert = NSAlert()
                        alert.messageText = L("Couldn’t clear the cache")
                        alert.informativeText = error.localizedDescription
                        if let window = NSApp.keyWindow { alert.beginSheetModal(for: window) } else { alert.runModal() }
                    }
                    bytes = size()
                }
                .disabled(bytes == 0)
            }
            Note(note)
        }
        .onAppear { bytes = size() }
    }
}

private struct PerformanceSettings: View {
    @Bindable var model: SettingsModel
    var body: some View {
        Form {
            Section {
                Toggle(L("Write commit-graph automatically"), isOn: $model.writeCommitGraph)
                Note(L("Writes to .git, except in repositories git maintenance looks after."))
                Toggle(L("Speed up status with fsmonitor"), isOn: $model.useFSMonitor)
                Note(L("A git fsmonitor--daemon runs for each repository."))
            }
            Section(L("Shared daemon")) {
                Toggle(L("Open repositories through the shared daemon (SSH hosts too)"), isOn: $model.openThroughDaemon)
            }
            Section(L("Caches")) {
                CacheRow(title: L("History"), note: L("Opens History right away next time. Cleared, it is read from git again."),
                         size: { CacheFiles.size(of: CacheFiles.historyCaches) },
                         clear: { try CacheFiles.remove(CacheFiles.historyCaches) })
                CacheRow(title: L("AI Results"), note: L("Answers the same question again without asking the AI."),
                         size: Assistant.cacheSize, clear: Assistant.clearCache)
            }
        }
        .settingsForm()
    }
}

private struct AISettings: View {
    @Bindable var model: SettingsModel
    @State private var customized: Set<String> = []
    /// プロンプトを書き換えている用途と、その中身。
    @State private var purpose: AssistPurpose = .translate
    @State private var promptText = ""
    /// モデルの「その他…」を選んだ（名前を書く欄を出す）。
    @State private var otherModel = false
    /// 許可を消した（消したことをボタンの隣に出す）。
    @State private var forgotPermissions = false

    private var purposePicker: some View {
        Picker(L("Purpose"), selection: $purpose) {
            ForEach(AssistPurpose.allCases) { Text($0.shortTitle).tag($0) }
        }
    }

    /// 残した会話をすべて消す。戻せないので先に確かめる。
    private func deleteConversations() {
        let alert = NSAlert()
        alert.messageText = L("Delete Saved Conversations?")
        alert.informativeText = L("Deletes the AI conversations kept on this Mac for every repository.") + sentenceGap + Actions.cantUndo
        // 戻せないので、赤く、↩ では押せない（↩ は Cancel）。
        alert.addButton(withTitle: L("Delete")).markDestructive()
        alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\r"
        let run = { (response: NSApplication.ModalResponse) in
            if response == .alertFirstButtonReturn { AssistantStore.removeAll() }
        }
        // 窓のシートで聞く（docs/ux.md: アプリ全体を止めない）。
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: run)
        } else {
            run(alert.runModal())
        }
    }

    var body: some View {
        Form {
            Section {
                Picker(L("AI to use"), selection: $model.assistant) {
                    ForEach(AssistantCLI.allCases) { Text($0.title).tag($0) }
                }
                if model.assistant == .apple {
                    if let reason = AppleModel.unavailableReason {
                        Note(reason).foregroundStyle(.red)
                    } else {
                        Note(L("Runs on this Mac and sends nothing out."))
                    }
                } else if model.assistant != .none {
                    if let path = model.assistant.path {
                        Note(model.assistantVersion.map { L("%@ (%@)", path, $0) } ?? path)
                    } else {
                        Note(model.assistant == .claude
                             ? L("Not found. Install %@ (%@) and sign in with the CLI.", "Claude Code", "claude")
                             : L("Not found. Install %@ (%@) and sign in with the CLI.", "Codex", "codex"))
                            .foregroundStyle(.red)
                    }
                    // 一覧から選ぶ。一覧にない名前は「その他…」で書く。
                    let models = model.assistant.models
                    let custom = !model.assistantModel.isEmpty && !models.contains { $0.id == model.assistantModel }
                    Picker(L("Model"), selection: Binding(
                        get: { custom || otherModel ? "\u{0}other" : model.assistantModel },
                        set: { value in
                            otherModel = value == "\u{0}other"
                            if !otherModel { model.assistantModel = value }
                        })) {
                        Text(L("CLI default")).tag("")
                        ForEach(models, id: \.id) { Text("\($0.title)  (\($0.id))").tag($0.id) }
                        Divider()
                        Text(L("Other…")).tag("\u{0}other")
                    }
                    if custom || otherModel {
                        TextField(L("Model name"), text: $model.assistantModel, prompt: Text(L("CLI default")))
                    }
                }
                Picker(L("Show conversations in"), selection: $model.assistantLayout) {
                    ForEach(AssistantLayout.allCases) { Text($0.title).tag($0) }
                }
                .onReceive(NotificationCenter.default.publisher(for: .assistantLayoutChanged)) { _ in
                    if model.assistantLayout != Settings.assistantLayout { model.assistantLayout = Settings.assistantLayout }
                }
            } footer: {
                if model.assistant.sendsOut {
                    Note(L("Asks before sending anything from a repository the first time."))
                }
            }
            Section(L("Translation")) {
                Picker(L("Translate messages with"), selection: $model.translationEngine) {
                    ForEach(TranslationEngine.allCases) { Text($0.title).tag($0) }
                }
                if model.translationEngine == .apple, !Translator.appleSupported {
                    Note(L("Apple Translation needs macOS 15 or later. The AI above is used instead.")).foregroundStyle(.red)
                } else if model.translationEngine == .apple {
                    Note(L("Translates on this Mac. Languages are downloaded the first time they are used."))
                } else if !model.assistant.isAvailable {
                    Note(L("No AI is available. Apple Translation is used instead.")).foregroundStyle(.red)
                }
                TextField(L("Language for translations and explanations"), text: $model.assistantLanguage)
                if model.translationEngine == .apple, Translator.resolveLanguage(model.assistantLanguage) == nil {
                    Note(L("Apple Translation doesn’t know this language and uses the app’s language."))
                        .foregroundStyle(.orange)
                }
            }
            Section(L("Prompts by Purpose")) {
                // 用途は横のタブで切り替え、プロンプトはその下で直接書き換える（打つたびに保存）。
                // 小さくして、ほかの箱と同じ幅に収める。
                purposePicker.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                TextEditor(text: Binding(get: { promptText }, set: { text in
                    promptText = text
                    Assistant.savePrompt(purpose, text)
                    refresh()
                }))
                .font(.system(size: 12, design: .monospaced))
                .scrollContentBackground(.hidden)
                .frame(height: 240)
                HStack {
                    Note(L("Variables: %@", purpose.variables.map { "{{\($0)}}" }.joined(separator: " ")))
                    Spacer()
                    if customized.contains(purpose.rawValue) { Text(L("Customized")).font(.caption).foregroundStyle(.orange) }
                    Button(L("Restore Default")) {
                        Assistant.resetPrompt(purpose)
                        promptText = purpose.defaultPrompt
                        refresh()
                    }
                    .disabled(!customized.contains(purpose.rawValue))
                    Button(L("Try")) {
                        // 見本の値で、今のプロンプト（書き換えていればそれ）を送る。キャッシュは使わない。
                        let purpose = purpose
                        AssistantPanel.show(
                            title: L("%@ (Try with Sample)", purpose.title), over: NSApp.keyWindow, directory: nil
                        ) { _, session, onText in
                            try await Assistant.run(
                                purpose, variables: purpose.sampleVariables, workdir: nil, useCache: false, session: session,
                                onText: onText)
                        }
                    }
                    .disabled(!model.assistant.isAvailable)
                    .help(L("Send the current prompt with a sample diff and message, and see the reply."))
                }
                Note(L("Stored in ~/Library/Application Support/Amon Hen/prompts."))
            }
            .onChange(of: purpose, initial: true) { _, now in promptText = Assistant.userPrompt(now) }
            Section {
                HStack {
                    // 次に使うときに聞き直すだけなので、確かめずに消して、消したことを隣に出す。
                    Button(L("Forget Per-Repository Permissions")) {
                        Assistant.forgetRepositoryDecisions()
                        forgotPermissions = true
                        AccessibilityNotification.Announcement(L("Forgot the per-repository permissions.")).post()
                    }
                    if forgotPermissions { Note(L("Forgot the per-repository permissions.")) }
                }
                Button(L("Delete Saved Conversations…")) { deleteConversations() }
                    .help(L("Conversations are kept on this Mac per repository (the latest 20)."))
            }
        }
        .settingsForm()
        .onAppear { refresh() }
        .task(id: model.assistant) {
            otherModel = false
            model.assistantVersion = await Assistant.version(model.assistant)
        }
    }

    private func refresh() {
        customized = Set(AssistPurpose.allCases.filter(Assistant.isCustomized).map(\.rawValue))
    }
}

// MARK: - 窓の高さをタブの中身に合わせる

/// 設定の窓のタブの名前（そのタブの Form が、中身の高さを窓に知らせるのに使う）。設定の窓の外（リポジトリの設定）では nil。
private struct SettingsTabKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var settingsTab: String? {
        get { self[SettingsTabKey.self] }
        set { self[SettingsTabKey.self] = newValue }
    }
}

/// Form のスクロールの中身の高さ（インセットを含む）と、見えている高さ。
struct SettingsFit: Equatable {
    var needed: CGFloat
    var visible: CGFloat
}

/// タブごとの Form の中身の高さ。窓を作っている途中（`SettingsWindowController.shared` を作っている間）にも届くので、
/// 窓は直接呼ばず、ここに置いて知らせる。
@MainActor
enum SettingsFits {
    /// タブごとの、最後に届いた中身の高さと見えている高さ。見えている高さは、そのあと窓の高さを変えるまで正しい
    /// （窓の高さを変えると、Form がまた知らせる）。
    static var fits: [String: SettingsFit] = [:]
    /// Form の横に並べた一覧の高さ（Settings > Git のページの一覧）。Form が短くても、一覧の行が隠れないようにする。
    static var lists: [String: SettingsFit] = [:]
    /// 届いたら呼ぶ（窓ができてから入れる）。
    static var onChange: ((String) -> Void)?

    static func report(tab: String, _ fit: SettingsFit) {
        fits[tab] = fit
        onChange?(tab)
    }

    static func report(tab: String, list: SettingsFit) {
        lists[tab] = list
        onChange?(tab)
    }
}

/// 設定の Form: 中身の高さを窓に知らせ、窓の高さをタブの中身に合わせる（macOS 15 から。14 は窓の大きさを手で変える）。
private struct SettingsFormHeight: ViewModifier {
    @Environment(\.settingsTab) private var tab

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *), let tab {
            content.onScrollGeometryChange(for: SettingsFit.self) { geometry in
                SettingsFit(
                    needed: geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom,
                    visible: geometry.containerSize.height)
            } action: { _, fit in
                SettingsFits.report(tab: tab, fit)
            }
        } else {
            content
        }
    }
}

/// Form の横の一覧: 行がすべて見える高さを窓に知らせる。
private struct SettingsListHeight: ViewModifier {
    @Environment(\.settingsTab) private var tab

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *), let tab {
            content.onScrollGeometryChange(for: SettingsFit.self) { geometry in
                SettingsFit(
                    needed: geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom,
                    visible: geometry.containerSize.height)
            } action: { _, fit in
                SettingsFits.report(tab: tab, list: fit)
            }
        } else {
            content
        }
    }
}

/// 中身の高さが決まらないページ（表）: 設定の窓では、決まった高さを知らせる。
private struct SettingsFixedHeight: ViewModifier {
    let height: CGFloat
    @Environment(\.settingsTab) private var tab

    func body(content: Content) -> some View {
        if #available(macOS 15.0, *), let tab {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { visible in
                SettingsFits.report(tab: tab, SettingsFit(needed: height, visible: visible))
            }
        } else {
            content
        }
    }
}

extension View {
    /// 設定の窓で、このページの高さを `height` にする（中身の高さが決まらない表のページ）。
    func settingsFixedHeight(_ height: CGFloat) -> some View {
        modifier(SettingsFixedHeight(height: height))
    }

    /// Form の横の一覧の行がすべて見えるように、窓の高さを合わせる。
    func settingsList() -> some View {
        modifier(SettingsListHeight())
    }

    /// 設定の画面の Form の見た目（grouped）と、窓の高さを中身に合わせる知らせ。
    func settingsForm() -> some View {
        formStyle(.grouped).modifier(SettingsFormHeight())
    }
}

/// タブを選んだら知らせる（窓の高さを、そのタブの中身に合わせ直す）。
private final class SettingsTabs: NSTabViewController {
    var onSelect: (() -> Void)?

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        onSelect?()
    }
}

/// Settings ウィンドウ。上に項目の分類のタブを並べる（macOS 標準の形）。
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()
    private let model = SettingsModel()
    private static let minimumWidth: CGFloat = 960

    private init() {
        let tabs = SettingsTabs()
        tabs.tabStyle = .toolbar
        // 高さはタブの中身に合わせ（macOS 標準の設定画面と同じ。手では変えない）、幅は手で変えられる。中身が画面に
        // 収まらないときだけ、中でスクロールする。
        func add(_ title: String, _ symbol: String, _ view: some View) {
            let host = NSHostingController(rootView: view
                .environment(\.settingsTab, title)
                .frame(minWidth: Self.minimumWidth, maxWidth: .infinity, minHeight: 200, maxHeight: .infinity))
            host.sizingOptions = []
            // タブを選ぶと、ウィンドウのタイトルがタブの名前になる（macOS 標準の設定画面と同じ）。
            host.title = title
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = AppIcons.image(symbol: symbol, label: title)
            tabs.addTabViewItem(item)
        }
        add(L("General"), "gearshape", GeneralSettings(model: model))
        add("Git", "arrow.triangle.branch", GitSettings(model: model))
        add(L("Accounts"), "person.crop.circle", AccountsSettings(model: model))
        add(L("Appearance"), "paintbrush", AppearanceSettings(model: model))
        add(L("Theme"), "swatchpalette", ThemeSettings(model: model))
        add(L("Diff & Merge"), "arrow.triangle.merge", DiffMergeSettings(model: model))
        add("AI", "sparkles", AISettings(model: model))
        add(L("Performance"), "speedometer", PerformanceSettings(model: model))
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .resizable]
        // タイトルは選んでいるタブの名前（初めは先頭のタブ）。
        window.title = tabs.tabViewItems.first?.label ?? L("Settings")
        window.contentMinSize = NSSize(width: Self.minimumWidth, height: 200)
        window.setContentSize(NSSize(width: 960, height: 720))
        window.setFrameAutosaveName("Settings")
        super.init(window: window)
        tabs.onSelect = { [weak self] in
            self?.fitted = nil
            self?.applyFit(animate: true)
        }
        // 知らせはレイアウトの途中に届く。そこで窓の大きさを変えると、見えている高さが窓と食い違ったまま次の知らせが
        // 届き、高さが振れ続けて AppKit が落ちる（Update Constraints の回数の上限）。次の回に 1 度だけ合わせる。
        SettingsFits.onChange = { [weak self] tab in
            guard let self, tab == selectedTab, !fitScheduled else { return }
            fitScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.fitScheduled = false
                self?.applyFit(animate: false)
            }
        }
        // 開いている間に View・File History のメニューで変えた分も拾う（古い値のまま書き戻さない）。
        for name in [Notification.Name.historyRowsChanged, .historyOrderChanged, .fileHistoryMergesChanged,
                     .highlightAncestorsChanged, .commitMessageStyleChanged,
                     .historyFileTreeChanged] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.model.reload() }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 合わせ直しを次の回に頼んであるか。
    private var fitScheduled = false
    /// 最後に合わせたタブと中身の高さ、その高さで合わせた回数。中身の高さが変わらないのに窓を変え続けない
    /// （見積もりの食い違いを直す 1 回までは合わせ直す）。
    private var fitted: (tab: String, needed: CGFloat, count: Int)?

    private var selectedTab: String? {
        (window?.contentViewController as? NSTabViewController)?.tabView.selectedTabViewItem?.label
    }

    /// 選んでいるタブの中身に、窓の高さを合わせる（上の端を保つ）。画面に収まらなければ収まる高さに。
    private func applyFit(animate: Bool) {
        guard let window, let tab = selectedTab, let fit = SettingsFits.fits[tab] else { return }
        let current = window.contentLayoutRect.height
        // Form の外の高さ（タブの中の帯や説明）は、窓の中身の高さ − Form の見えている高さ。横の一覧も同じように数え、
        // 高いほうに合わせる。
        let list = SettingsFits.lists[tab]
        let wanted = max(fit.needed + current - fit.visible, list.map { $0.needed + current - $0.visible } ?? 0)
        // 合わせ直しを数えるときの、中身の高さ。
        let needed = fit.needed + (list?.needed ?? 0)
        // 窓の枠とツールバーの分。
        let frameExtra = window.frame.height - current
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        var height = max(200, min(wanted.rounded(.up), screen - frameExtra))
        if abs(height - current) >= 1 {
            if let fitted, fitted.tab == tab, fitted.needed == needed {
                // 同じ中身の高さで 2 回合わせたら、今の高さのままにする（足りなければ中でスクロールする）。
                if fitted.count < 2 { self.fitted = (tab, needed, fitted.count + 1) } else { height = current }
            } else {
                fitted = (tab, needed, 1)
            }
        }
        window.contentMinSize = NSSize(width: Self.minimumWidth, height: height)
        window.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: height)
        guard abs(height - current) >= 1 else { return }
        var frame = window.frame
        frame.origin.y -= height - current
        frame.size.height += height - current
        window.setFrame(frame, display: true, animate: animate)
    }

    /// `host` を渡すと、SSH Hosts のタブでその SSH 先を（`page` があればそのページを）選ぶ。
    func show(tab: String? = nil, page: SettingsPage? = nil, host: String? = nil) {
        if let host {
            GitSettings.pendingHost = (host, page)
            NotificationCenter.default.post(name: GitSettings.showHost, object: nil)
        } else if let page {
            // 機械を言わずにページだけなら、ローカルのそのページ。
            GitSettings.pendingHost = (GitSettings.local, page)
            NotificationCenter.default.post(name: GitSettings.showHost, object: nil)
        }
        model.reload()
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if let tab, let tabs = window?.contentViewController as? NSTabViewController,
           let index = tabs.tabViewItems.firstIndex(where: { $0.label == tab }) {
            tabs.selectedTabViewItemIndex = index
        }
        applyFit(animate: false)
    }

    /// 出している画面を撮る（`--app-settings` と `--snapshot`。見た目の確認用）。
    func snapshot() -> NSBitmapImageRep? {
        guard let view = (window?.attachedSheet ?? window)?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }
}
