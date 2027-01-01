import AmonhenKit
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// git の設定の 1 項目と、どこで決まっているか。
struct ConfigEntry: Decodable, Hashable, Identifiable {
    let scope: String
    let origin: String
    let key: String
    let value: String
    var id: String { "\(scope)|\(origin)|\(key)|\(value)" }

    /// 設定元の段の強さ（git が後で読む段ほど強い。system < global < local < worktree）。
    nonisolated static func rank(_ scope: String) -> Int {
        ["system": 0, "global": 1, "local": 2, "worktree": 3][scope] ?? 0
    }
}

/// 署名に使える鍵（コアの `signingKeys`）。
struct SigningKey: Decodable, Hashable, Identifiable {
    let id: String
    let label: String
    let emails: [String]
}

struct RemoteEntry: Decodable, Hashable, Identifiable {
    let name: String
    let fetchUrl: String
    let pushUrl: String
    var id: String { name }
}



/// リポジトリの設定（サイドバーの Workspace の Settings、⌘;）の中身。読み書きはコアの命令を裏で呼ぶ。
@Observable
final class RepositorySettingsModel {
    /// どの段の設定か: このリポジトリ（`--local` に書く）か、機械のすべてのリポジトリ（`--global` に書く。Settings > Git。
    /// リポジトリは空のものを握り、local の値は見ない）。
    enum Level { case repository, allRepositories }

    let repository: Repository
    /// リポジトリの場所。
    let location: String
    let level: Level
    /// 設定の書き換えを積む Undo の記録（編集 > 取り消す ⌘Z・やり直す ⇧⌘Z。画面の SwiftUI が使うもの）。リポジトリの
    /// 操作の Undo（⌥⌘Z、コアの操作ログ）とは別。画面が出たときに入れる。
    var undo: UndoManager?
    /// この段で書く scope。
    var ownScope: String { level == .repository ? "local" : "global" }
    private(set) var hooksPath: String?
    private(set) var hooks: [HookEntry] = []
    /// リポジトリ自身の設定とフックが動かすプログラムと、許可したか（読めなければ nil）。
    private(set) var programs: RepositoryPrograms?
    private(set) var lfs = false
    private(set) var lfsPatterns: [String] = []
    /// LFS にあるファイルの数（git-lfs がなければ nil）。
    private(set) var lfsFiles: Int?
    private(set) var entries: [ConfigEntry] = []
    /// git が知っている設定の変数の名前（設定の有無は問わない。読めなければ空）。
    private(set) var knownKeys: [String] = []
    private(set) var remotes: [RemoteEntry] = []
    var gitignore = ""
    var exclude = ""
    private(set) var savedIgnore = ("", "")
    var error: String?
    /// 使う git が使えない理由（プログラムのページが読み、git の行の下に出す）。同じ文を下のエラーに重ねて出さない。
    var gitProblem: String?
    /// このリポジトリを扱う git の版（SSH 先なら SSH 先の git）。読めなければ nil。
    private(set) var gitVersion: String?
    /// 最初の読み込みが終わった（読めなくても）。それまでは git の版がなくても「ない」とは言わない。
    private(set) var readOnce = false
    /// rebase で積み重ねたブランチを一緒に動かせるか（git 2.38 から）。
    private(set) var updateRefsSupported = true
    /// `branch.autoSetupMerge` に `inherit`（git 2.35 から）・`simple`（git 2.37 から）を書けるか。
    private(set) var autoSetupMergeInherit = true
    private(set) var autoSetupMergeSimple = true
    /// `rr-cache` があるか（`rerere.enabled` が書かれていなければ、git はこれがあるとき rerere を使う）。
    private(set) var rerereCache = false
    /// ローカルブランチの名前と、判定した既定のブランチ（`branchGroups` の `base`。`amonhen.defaultBranch` も効いた後）。
    private(set) var localBranches: [String] = []
    private(set) var detectedBase: String?
    /// git の設定・リモートなどを変えた（画面を読み直す）。
    var onRepositoryChange: (() -> Void)?
    /// git config の表で「−」などで最後に消したキーと値（表の下の「戻す」の 1 行）。どのページのものでも、次の
    /// 書き換えで忘れる（「戻す」がほかの書き換えを戻さないように）。
    private(set) var removedConfig: [(key: String, value: String)] = []
    /// その削除の Undo の名前（Undo のいちばん上がこれなら「戻す」は ⌘Z と同じ）と、その書き換え。
    private(set) var removalName: String?
    private var removedChanges: [ConfigChange] = []
    /// リポジトリの形（shallow clone・partial clone・sparse checkout・maintenance）。このリポジトリの段だけ。
    private(set) var form: RepositoryForm?
    /// 取り足す・取り直す・取り出すフォルダを変える命令を、ウィンドウの操作として動かす（Fetch と同じく、進み具合は
    /// ツールバーと Activity、失敗はウィンドウの帯）。終わったら（失敗しても）`done` を呼んでもらう。
    var performOperation: (([String: Any], _ done: @escaping @MainActor () -> Void) -> Void)?
    /// その命令が走っている（ページのボタンを止める）。
    private(set) var operationRunning = false
    /// 外から開くように頼まれたページ（`show(_:)`）と、頼まれた回数（同じページを続けて頼まれても開く）。
    private(set) var requestedPage: SettingsPage?
    /// 出しているページ（worktree を替えて画面を作り直しても、同じページを出す）。
    var shownPage: SettingsPage?
    private(set) var pageRequests = 0

    /// `page` を開く（画面が出ていれば、すぐ切り替わる）。
    func show(_ page: SettingsPage) {
        requestedPage = page
        pageRequests += 1
    }

    /// 取得とフォルダのページの操作を動かし、終わったら読み直す。
    func runOperation(_ command: [String: Any]) {
        guard !operationRunning else { return }
        operationRunning = true
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            operationRunning = false
            load()
            onRepositoryChange?()
        }
        if let performOperation {
            performOperation(command, finish)
        } else {
            let repository = self.repository
            guard let json = try? Repository.json(command) else { return finish() }
            Task {
                do {
                    try await ProgramsConsent.allowing(repository, op: "", in: nil) { try repository.run(json: json) }
                    error = nil
                } catch {
                    if !AmonhenError.isProgramsHeld(error) { self.error = "\(error)" }
                }
                finish()
            }
        }
    }

    /// このリポジトリ専用のコミットのテンプレート: 中身（ファイルがなければ nil）と、`commit.template` に書くパス。
    private(set) var commitTemplate: (text: String?, path: String)?

    /// 専用のテンプレートを書く（`commit.template` もそれに向く）。
    func saveCommitTemplate(_ text: String) {
        run(["op": "saveCommitTemplate", "text": text])
    }

    /// 署名の形式ごとに集めた鍵（集めた順）。コアが集める（SSH 先のリポジトリなら SSH 先で）。並びはメール
    /// アドレスで決めるので、設定を読んだ後でも合うよう、出すときに並べる。
    private var gatheredKeys: [String: [SigningKey]] = [:]

    /// 署名に使える鍵（形式ごと）。`user.email` の合う鍵を先に（鍵が設定より先に届いても、読み終えた設定で並べる）。
    var signingKeys: [String: [SigningKey]] {
        let email = effective("user.email")?.value.lowercased() ?? ""
        return gatheredKeys.mapValues { keys in
            keys.sorted { a, b in
                let am = !email.isEmpty && a.emails.contains { $0.lowercased() == email }
                let bm = !email.isEmpty && b.emails.contains { $0.lowercased() == email }
                return am != bm ? am : false
            }
        }
    }

    /// `format`（`openpgp`・`ssh`・`x509`）の鍵を集める。集められなければ空。
    func loadSigningKeys(_ format: String) {
        let repository = self.repository
        Task {
            struct Keys: Decodable { let keys: [SigningKey] }
            let keys = (try? await Task.detached(priority: .userInitiated) {
                try repository.info(["op": "signingKeys", "format": format], as: Keys.self)
            }.value)?.keys ?? []
            gatheredKeys[format] = keys
        }
    }

    /// SSH 先のリポジトリなら、その SSH 先の名前。
    var host: String? { RepositoryLocation.isRemote(location) ? RepositoryLocation.host(location) : nil }

    init(repository: Repository, location: String, level: Level = .repository) {
        self.repository = repository
        self.location = location
        self.level = level
    }

    /// すべてのリポジトリの段での、無視するパターンのファイル（`core.excludesFile`。なければ git の既定
    /// `$XDG_CONFIG_HOME/git/ignore`、`~/.config/git/ignore`）。コアが決める（SSH 先ならその機械で）。
    private(set) var excludesPath = ""

    /// 読み直しの世代（書き換えのたびに読み直すので、先に始めた読み直しが後から届いても使わない）。
    private var loadGeneration = 0

    func load() {
        let repository = self.repository
        loadGeneration += 1
        let generation = loadGeneration
        Task {
            struct Entries: Decodable { let entries: [ConfigEntry] }
            struct Keys: Decodable { let keys: [String] }
            struct Remotes: Decodable { let remotes: [RemoteEntry] }
            struct Ignore: Decodable { let gitignore: String; let exclude: String }
            struct Excludes: Decodable { let path: String; let text: String? }
            struct Hooks: Decodable { let hooksPath: String?; let hooks: [HookEntry]; let lfs: Bool; let lfsPatterns: [String]; let lfsFiles: Int? }
            struct Version: Decodable {
                let version: String?; let updateRefs: Bool; let rerereCache: Bool?
                let autoSetupMergeInherit: Bool?; let autoSetupMergeSimple: Bool?
            }
            struct Template: Decodable { let text: String?; let path: String }
            struct Groups: Decodable { struct Branch: Decodable { let name: String }; let base: String?; let branches: [Branch] }
            do {
                let global = level == .allRepositories
                let programs = global ? nil : try? await Task.detached(priority: .userInitiated) { try repository.programs() }.value
                let (e, k, r, i, x, h, v, g, t, f) = try await Task.detached(priority: .userInitiated) {
                    (
                        try repository.info(["op": "configList"], as: Entries.self),
                        try? repository.info(["op": "configKeys"], as: Keys.self),
                        try repository.info(["op": "remotes"], as: Remotes.self),
                        try repository.info(["op": "ignoreFiles"], as: Ignore.self),
                        // すべてのリポジトリの段の「無視するパターン」は global excludes のファイル。
                        try global ? repository.info(["op": "excludesFile"], as: Excludes.self) : nil,
                        try repository.info(["op": "hooksAndLfs"], as: Hooks.self),
                        try repository.info(["op": "gitVersion"], as: Version.self),
                        try? repository.info(["op": "branchGroups"], as: Groups.self),
                        try? repository.info(["op": "commitTemplate"], as: Template.self),
                        global ? nil : try? repository.info(["op": "repositoryForm"], as: RepositoryForm.self)
                    )
                }.value
                guard generation == loadGeneration else { return }
                form = f
                commitTemplate = t.map { ($0.text, $0.path) }
                gitVersion = v.version
                updateRefsSupported = v.updateRefs
                autoSetupMergeInherit = v.autoSetupMergeInherit ?? true
                autoSetupMergeSimple = v.autoSetupMergeSimple ?? true
                rerereCache = level == .repository && v.rerereCache == true
                localBranches = g?.branches.map(\.name).sorted() ?? []
                detectedBase = g?.base
                hooksPath = h.hooksPath
                hooks = h.hooks
                self.programs = programs
                lfs = h.lfs
                lfsPatterns = h.lfsPatterns
                lfsFiles = h.lfsFiles
                // `command` は Amon Hen が git を起動するときの `-c`（色を切るなど）で、リポジトリの設定ではない。
                // `unknown` は git が組み込みで読むファイル（Apple の git の Xcode の gitconfig）で、機械全体のもの。
                entries = e.entries.filter { $0.scope != "command" }.map {
                    $0.scope == "unknown" ? ConfigEntry(scope: "system", origin: $0.origin, key: $0.key, value: $0.value) : $0
                }
                // すべてのリポジトリの段では、握っている空のリポジトリの local は見ない。
                if level == .allRepositories { entries.removeAll { $0.scope == "local" || $0.scope == "worktree" } }
                knownKeys = k?.keys ?? []
                remotes = r.remotes
                excludesPath = x?.path ?? ""
                let ignore = level == .repository ? (i.gitignore, i.exclude) : ("", x?.text ?? "")
                if (gitignore, exclude) == savedIgnore {
                    gitignore = ignore.0
                    exclude = ignore.1
                }
                savedIgnore = ignore
                readOnce = true
            } catch {
                self.error = "\(error)"
                readOnce = true
            }
        }
    }

    /// 今効いている値（後に出るものほど優先）と、その設定元。
    func effective(_ key: String) -> ConfigEntry? {
        entries.last { $0.key.lowercased() == key.lowercased() }
    }

    /// この段（このリポジトリなら local、すべてのリポジトリなら global）での値。
    func local(_ key: String) -> String? {
        entries.last { $0.key.lowercased() == key.lowercased() && $0.scope == ownScope }?.value
    }

    /// この段での値すべて（いくつも値を持てるキーなら、書かれている順に）。
    func localAll(_ key: String) -> [String] {
        entries.filter { $0.key.lowercased() == key.lowercased() && $0.scope == ownScope }.map(\.value)
    }

    /// この段以外で決まっている値（この段の値を消したときに効く値）。
    func inherited(_ key: String) -> ConfigEntry? {
        entries.last { $0.key.lowercased() == key.lowercased() && $0.scope != ownScope }
    }

    /// ユーザー全体（global）での値。
    func global(_ key: String) -> String? {
        entries.last { $0.key.lowercased() == key.lowercased() && $0.scope == "global" }?.value
    }

    /// この段の値を変える。nil か空なら消す（`keepEmpty` なら空の値を書く。広い段の値を打ち消すとき）。前の値に
    /// 戻す書き換えを、書けたら Undo に積む（`write`）。
    func set(_ key: String, _ value: String?, keepEmpty: Bool = false) {
        let value = value?.trimmingCharacters(in: .whitespaces)
        let new = (value?.isEmpty ?? true) && !(keepEmpty && value != nil) ? nil : value
        write([ConfigChange(key: key, old: local(key), new: new)], name: L("Change %@", key))
    }

    /// この段の値の書き換え 1 つ（`new` が nil なら消す）。いくつも値を持てるキー（`remote.origin.fetch` など）に
    /// 値がいくつもあったときは、`oldAll` にそのすべて（`old` は最後のもの）。戻すときは `newAll` のすべてを書く。
    struct ConfigChange {
        let key: String
        let old: String?
        let new: String?
        var oldAll: [String] = []
        var newAll: [String] = []
        var inverse: ConfigChange { ConfigChange(key: key, old: new, new: old, oldAll: newAll, newAll: oldAll) }
    }

    /// この出来事で頼まれた書き換え（次の出来事でまとめて書く）と、その Undo の名前・表の下に出す消したもの。
    private var pending: [ConfigChange] = []
    private var pendingName = ""
    private var pendingRemoved: [(key: String, value: String)]?

    /// この段の値を書き換える。同じ出来事で頼まれたもの（1 つの選択で変える 2 つのキーなど）はまとめて順に書き、
    /// すべて書けたら、逆の書き換えを Undo に 1 段として積む（失敗した書き換えは積まない。名前は最後に頼まれたもの）。
    /// `removed` があれば、表の下の「戻す」の 1 行に出す。
    func write(_ changes: [ConfigChange], name: String, removed: [(key: String, value: String)]? = nil) {
        let changes = changes.filter { $0.old != $0.new }.map { change in
            var change = change
            let all = localAll(change.key)
            if all.count > 1 { change.oldAll = all }
            return change
        }
        guard !changes.isEmpty else { return }
        if pending.isEmpty { DispatchQueue.main.async { [weak self] in self?.flush() } }
        pending += changes
        pendingName = name
        pendingRemoved = removed
    }

    private func flush() {
        let changes = pending, name = pendingName, removed = pendingRemoved ?? []
        pending = []
        pendingRemoved = nil
        // 書いている間に「戻す」を押させない（書けたら、消したものなら出し直す）。
        removedConfig = []
        removalName = nil
        removedChanges = []
        enqueue(changes.map(command)) { [weak self] ok in
            guard let self, ok else { return }
            if !removed.isEmpty {
                removedConfig = removed
                removalName = name
                removedChanges = changes
            }
            guard let undo else { return }
            undo.registerUndo(withTarget: self) { m in m.replay(changes.reversed().map(\.inverse), name: name) }
            undo.setActionName(name)
        }
    }

    /// 表の下の「戻す」: 最後の削除を戻す。Undo のいちばん上がその削除なら ⌘Z と同じ（やり直せる）。そうでなければ
    /// 消した値を書き戻す（ほかの書き換えを戻さない）。
    func restoreRemoved() {
        if let undo, undo.canUndo, let removalName, undo.undoActionName == removalName {
            undo.undo()
        } else {
            write(removedChanges.reversed().map(\.inverse), name: L("Restore"))
        }
    }

    /// ⌘Z・⇧⌘Z: 逆の書き換えを書く。その逆はここで積む（Undo の中で積むので、⇧⌘Z でやり直せる・⌘Z で戻せる）。
    private func replay(_ changes: [ConfigChange], name: String) {
        undo?.registerUndo(withTarget: self) { m in m.replay(changes.reversed().map(\.inverse), name: name) }
        undo?.setActionName(name)
        removedConfig = []
        removalName = nil
        removedChanges = []
        enqueue(changes.map(command))
    }

    private func command(_ change: ConfigChange) -> [String: Any] {
        var command: [String: Any] = ["op": "configSet", "key": change.key, "value": change.new.map { $0 as Any } ?? NSNull()]
        // いくつもの値はすべて書き戻す（最後の値だけにしない）。
        if change.newAll.count > 1 { command["values"] = change.newAll }
        if level == .allRepositories { command["scope"] = "global" }
        return command
    }

    /// ユーザー全体（global。SSH 先のリポジトリなら SSH 先のユーザー）の値を変える。nil か空なら消す。
    func setGlobal(_ key: String, _ value: String?) {
        let value = value?.trimmingCharacters(in: .whitespaces)
        run(["op": "configSet", "key": key, "value": (value?.isEmpty ?? true) ? NSNull() : value!, "scope": "global"])
    }

    func changeRemote(_ change: [String: Any]) {
        run(["op": "changeRemote", "change": change])
    }

    /// いくつかの命令を順に実行する（リモートのシートが組んだもの）。失敗したらそこで止めて、エラーを出す。
    func perform(_ commands: [[String: Any]]) {
        enqueue(commands)
    }

    /// 書き込みの列の最後（書き込みは 1 つずつ、頼んだ順に。1 つの選択で変える 2 つのキーを同時に書くと、
    /// 2 つ目が `.git/config.lock` で失敗して半分だけ変わる）。
    private var lastWrite: Task<Void, Never>?

    /// `commands` を、前の書き込みが終わってから順に実行する。失敗したらそこで止めて、エラーを出す。終わったら
    /// 読み直し、`done(書けたか)` を呼ぶ。
    private func enqueue(_ commands: [[String: Any]], done: ((Bool) -> Void)? = nil) {
        let repository = self.repository
        let previous = lastWrite
        lastWrite = Task {
            await previous?.value
            var ok = false
            do {
                for command in commands {
                    let json = try Repository.json(command)
                    try await ProgramsConsent.allowing(repository, op: "", in: nil) { try repository.run(json: json) }
                }
                error = nil
                ok = true
            } catch {
                if !AmonhenError.isProgramsHeld(error) { self.error = "\(error)" }
            }
            load()
            onRepositoryChange?()
            // 検証の設定（`gpg.ssh.allowedSignersFile`・`gpg.minTrustLevel` など）を変えたら、覚えていた検証の
            // 結果を捨てて検証し直す（すべての窓。「すべてのリポジトリ」の段の書き換えはどのリポジトリにも効く）。
            if commands.contains(where: { ($0["key"] as? String)?.lowercased().hasPrefix("gpg.") == true }) {
                NotificationCenter.default.post(name: .signatureCheckChanged, object: nil)
            }
            done?(ok)
        }
    }

    /// リポジトリのプログラムを動かしてよいかを決める（この機械での選択。リポジトリには書かない）。
    func allowPrograms(_ allow: Bool) {
        let repository = self.repository
        Task {
            await ProgramsConsent.allow(allow, repository, in: nil)
            load()
        }
    }

    /// フックの実行の許可を付ける・外す。
    func setHookEnabled(_ name: String, _ enabled: Bool) {
        run(["op": "setHookEnabled", "name": name, "enabled": enabled])
    }

    /// フックの中身（なければ nil）。
    func hookText(_ name: String) async -> String? {
        let repository = self.repository
        return await Task.detached(priority: .userInitiated) { repository.hookText(name) }.value
    }

    /// フックの雛形を置く。できたら `then`。
    func createHook(_ name: String, then: @escaping () -> Void) {
        run(["op": "createHook", "name": name], then: then)
    }

    /// `git lfs track`（`track` が false なら `untrack`）。
    func lfsTrack(_ pattern: String, _ track: Bool) {
        run(["op": "lfsTrack", "pattern": pattern, "track": track])
    }

    func saveIgnore() {
        if level == .allRepositories {
            let text = exclude
            run(["op": "saveExcludesFile", "text": text]) { [self] in savedIgnore = ("", text) }
            return
        }
        run(["op": "saveIgnoreFiles", "gitignore": gitignore, "exclude": exclude])
    }

    var ignoreChanged: Bool { (gitignore, exclude) != savedIgnore }

    /// Revert: 保存してある中身に戻してから読み直す（load は、書き換えていない欄だけを読んだ中身にする）。
    func revertIgnore() {
        (gitignore, exclude) = savedIgnore
        load()
    }

    private func run(_ command: [String: Any], then: (() -> Void)? = nil) {
        enqueue([command]) { ok in if ok { then?() } }
    }
}

struct HookEntry: Decodable, Hashable, Identifiable {
    let name: String
    let enabled: Bool
    var id: String { name }

    /// フックが動くとき（git の説明の要約）。
    static func when(_ hook: String) -> String {
        switch hook {
        case "pre-commit": L("Before a commit")
        case "pre-merge-commit": L("Before a merge commit")
        case "prepare-commit-msg": L("Before the message is edited")
        case "commit-msg": L("On the commit message")
        case "post-commit": L("After a commit")
        case "pre-rebase": L("Before a rebase")
        case "post-checkout": L("After a checkout")
        case "post-merge": L("After a merge")
        case "pre-push": L("Before a push")
        case "pre-auto-gc": L("Before an automatic gc")
        case "post-rewrite": L("After commits are rewritten")
        case "applypatch-msg", "pre-applypatch", "post-applypatch": L("Around git am")
        case "post-index-change": L("After the index changes")
        case "fsmonitor-watchman": L("For fsmonitor")
        case "reference-transaction": L("When refs change")
        case "push-to-checkout", "pre-receive", "update", "post-receive", "post-update", "proc-receive", "sendemail-validate": L("On the receiving side")
        default: ""
        }
    }

    /// git が呼ぶフックの名前（`git help hooks` の順。コアの一覧と同じ）。
    static let allNames = [
        "applypatch-msg", "pre-applypatch", "post-applypatch", "pre-commit", "pre-merge-commit",
        "prepare-commit-msg", "commit-msg", "post-commit", "pre-rebase", "post-checkout", "post-merge",
        "pre-push", "pre-receive", "update", "proc-receive", "post-receive", "post-update",
        "reference-transaction", "push-to-checkout", "pre-auto-gc", "post-rewrite", "sendemail-validate",
        "fsmonitor-watchman", "p4-changelist", "p4-prepare-changelist", "p4-post-changelist",
        "p4-pre-submit", "post-index-change",
    ]
}

/// 設定が書かれているファイル（`file:` を取り、ホームは ~ にする）。
private func configFile(_ entry: ConfigEntry) -> String {
    var origin = entry.origin
    if origin.hasPrefix("file:") { origin = String(origin.dropFirst(5)) }
    return (origin as NSString).abbreviatingWithTildeInPath
}

/// 表のページ（リモート・git config）に、ほかのページのグループ化した Form と同じ地を敷く。Form の地は素材
/// （単色では同じにならない）なので、空の Form を後ろに置く。
struct GroupedPage<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        ZStack {
            Form { EmptyView() }.formStyle(.grouped)
            content.padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        // 表のページは中身の高さが決まらないので、設定の窓では決まった高さにする。
        .settingsFixedHeight(560)
    }
}

private struct RemotesTab: View {
    let model: RepositorySettingsModel
    @State private var selection: String?

    private var selected: RemoteEntry? { model.remotes.first { $0.name == selection } }

    var body: some View {
        GroupedPage {
        VStack(alignment: .leading) {
            Table(model.remotes, selection: $selection) {
                TableColumn(L("Name"), value: \.name).width(min: 80, ideal: 100)
                TableColumn("URL", value: \.fetchUrl)
                TableColumn(L("Push URL")) { r in
                    Text(r.pushUrl == r.fetchUrl ? L("(same)") : r.pushUrl).foregroundStyle(r.pushUrl == r.fetchUrl ? .secondary : .primary)
                }
                TableColumn(L("Points to")) { r in Text(RemoteSheet.kind(of: r.fetchUrl)).foregroundStyle(.secondary) }
                    .width(min: 90, ideal: 130)
            }
            .contextMenu(forSelectionType: String.self) { names in
                Button(L("Edit…")) { names.first.map(edit) }.disabled(names.count != 1)
                Button("Prune…") { prune(Array(names)) }.disabled(names.isEmpty)
                Divider()
                Button(L("Remove…")) { names.first.map(remove) }.disabled(names.count != 1)
            } primaryAction: { names in
                if names.count == 1, let name = names.first { edit(name) }
            }
            HStack {
                Button(L("Add…")) { present(nil) }
                Button(L("Edit…")) { selection.map(edit) }.disabled(selection == nil)
                Button("Prune…") { selection.map { prune([$0]) } }
                    .disabled(selection == nil)
                    .help(L("Remove remote-tracking branches that no longer exist on the remote."))
                Spacer()
                Button(L("Remove…"), role: .destructive) { selection.map(remove) }.disabled(selection == nil)
            }
        }
        }
    }

    private func edit(_ name: String) {
        guard let remote = model.remotes.first(where: { $0.name == name }) else { return }
        present(remote)
    }

    /// 追加・編集・削除は 1 つのシートで（docs/ux.md の 4.5）。
    private func present(_ remote: RemoteEntry?) {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        RemoteSheet.present(in: window, repository: model.repository, remote: remote) { model.perform($0) }
    }

    /// Prune もリモートと話す（消えたブランチを読む）ので、サイドバーと同じく先に聞く（docs/ux.md）。
    private func prune(_ names: [String]) {
        guard !names.isEmpty else { return }
        let list = names.sorted().joined(separator: ", ")
        let alert = NSAlert()
        alert.messageText = L("Prune %@?", list)
        alert.informativeText = L("Removes the remote-tracking branches whose branches are gone from %@ (git remote prune).", list)
            + sentenceGap + Actions.cantUndo
        // 戻せないので、赤く、↩ では押せない（↩ は Cancel）。
        alert.addButton(withTitle: "Prune").markDestructive()
        alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\r"
        let run = { (response: NSApplication.ModalResponse) in
            guard response == .alertFirstButtonReturn else { return }
            for name in names { model.changeRemote(["kind": "prune", "name": name]) }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: run)
        } else {
            run(alert.runModal())
        }
    }

    private func remove(_ name: String) {
        Task { @MainActor in
            guard await RemoteSheet.confirmRemove(name, in: NSApp.keyWindow ?? NSApp.mainWindow) else { return }
            model.changeRemote(["kind": "remove", "name": name])
            selection = nil
        }
    }
}

/// git config の表の 1 行: 1 つのキーと、設定元（段）ごとの値（docs/ux.md の 4.5）。同じ段に同じキーが
/// 複数あれば（`remote.origin.fetch` など）、改行で並べる。
nonisolated struct ConfigRow: Identifiable, Hashable, Sendable {
    let key: String
    /// 今効いている値（後の段ほど優先）と、その段。どの段にもなければ空。
    let effective: String
    let effectiveScope: String
    /// 段ごとの値と、その段のファイル。
    let values: [String: String]
    let files: [String: String]
    /// 組（section か subsection）の見出しの行。`key` はその組までのキー（`remote`・`remote.origin`）。
    var isGroup = false
    /// 表のキーの列に出す字。葉は組からの相対の名前（`remote.origin.url` なら `url`）、組はその名前。
    var label: String?
    var id: String { key }
    /// キーの 3 つの部分。`section.name` か `section.subsection.name` で、subsection にはドットが入りうる
    /// （`url.https://….insteadOf`）ので、最初と最後のドットで切る。
    var parts: (section: String, subsection: String?, name: String) {
        guard let first = key.firstIndex(of: "."), let last = key.lastIndex(of: ".") else { return (key, nil, "") }
        let section = String(key[..<first]), name = String(key[key.index(after: last)...])
        let subsection = first == last ? nil : String(key[key.index(after: first)..<last])
        return (section, subsection, name)
    }
    var system: String { values["system"] ?? "" }
    var global: String { values["global"] ?? "" }
    var local: String { values["local"] ?? "" }
    var worktree: String { values["worktree"] ?? "" }
}

extension RepositorySettingsModel {
    /// git が知っている変数の綴り（`core.fileMode`）を、小文字のキーから引く。`git config --list` は小文字で出す。
    var canonicalKeys: [String: String] {
        Dictionary(knownKeys.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
    }

    /// `entries` をキーごとに 1 行にまとめる。順は git が出した順（表はこれを見出しで並べ替える）。
    /// キーは git が知っている綴り（`core.fileMode`）にそろえる。
    var configRows: [ConfigRow] {
        let canonical = canonicalKeys
        var order: [String] = []
        var byKey: [String: [ConfigEntry]] = [:]
        for e in entries {
            let key = canonical[e.key.lowercased()] ?? e.key
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(e)
        }
        return order.map { key in
            let es = byKey[key] ?? []
            var values: [String: String] = [:], files: [String: String] = [:]
            for e in es {
                values[e.scope] = values[e.scope].map { $0 + "\n" + e.value } ?? e.value
                files[e.scope] = configFile(e)
            }
            let scope = es.last?.scope ?? ""
            return ConfigRow(key: key, effective: values[scope] ?? "", effectiveScope: scope, values: values, files: files)
        }
    }
}

/// `git config` のページ: Xcode の Build Settings のような表。列はキー、効いている値、そして段ごと（システム全体・
/// すべてのリポジトリ・このリポジトリ・この worktree）の値。効いている段の値は太字。「このリポジトリ」の列だけ
/// 書ける: 行をダブルクリック（か右クリックの「編集」）で欄になり、Return で書く。空にするとここでは消える。
/// 「+」で新しい行が出て、キーと値を入れる（キーと値がそろわないまま離れたら消える）。「−」と ⌫ で選んだ行の
/// このリポジトリの値を消す。表からの書き換え（編集・追加・削除）はすべてウィンドウの UndoManager に逆の書き換えと
/// 一緒に登録するので、⌘Z／⇧⌘Z で何段でも行き来できる（ページを開いている間）。最後の削除は下の 1 行にも出て、
/// その「戻す」は 1 段の ⌘Z と同じ。⌘C で選んだ行を `key = value` の形でコピーする。
/// 上の切り替えも Xcode と同じで、語も Xcode のまま（ページ名と同じく訳さない）: 行は Basic（ページが尋ねるキー。
/// 未設定でも出す）／Customized（このリポジトリで設定したもの）／All、列は Combined（効いている値と設定元）／Levels。
/// All は git が知っているすべての変数（未設定は空欄で、設定元は git の既定）。
/// 行は Xcode が分類ごとにまとめるのと同じく、キーのドットで開閉できる組にする（section、その下に subsection。
/// `DisclosureTableRow`。初めはすべて開いている）。
private struct AllSettingsTab: View {
    let model: RepositorySettingsModel
    @State private var filter = ""
    @State private var selection = Set<String>()
    /// 見出しで並べ替える。初めはキーの順（`onAppear` で入れる。`@State` の初期値にキーパスは置けない）。
    @State private var sortOrder: [KeyPathComparator<ConfigRow>] = []
    @State private var columns = TableColumnCustomization<ConfigRow>()
    /// 切り替えはアプリ全体で 1 つ（リポジトリをまたいで覚える）。初めは Customized。
    @AppStorage("configTableRows") private var rowsMode = RowsMode.customized
    @AppStorage("configTableColumns") private var columnsMode = ColumnsMode.levels
    /// 「このリポジトリ」の列を編集しているキーと、欄の中身。
    @State private var editing: String?
    @State private var draft = ""
    /// 「+」で足している途中（表の最後に、キーと値の欄だけの行が出る）。
    @State private var adding = false
    @State private var newKey = ""
    /// 閉じた section（初めはすべて開いている）。
    @State private var collapsed = Set<String>()
    @FocusState private var focus: Field?

    private enum Field: Hashable { case value, newKey, newValue }
    private enum RowsMode: String { case basic, customized, all }
    private enum ColumnsMode: String { case combined, levels }
    /// 足している途中の行の id（キーは空）。
    private static let newRowID = ""
    /// 「基本」のキー: このページ群が尋ねるもの（docs/ux.md の 4.5）。git が出す形（小文字）で。
    private static let basicKeys = [
        "user.name", "user.email", "commit.gpgsign", "gpg.format", "user.signingkey", "gpg.ssh.allowedsignersfile",
        "commit.template",
        "amonhen.defaultbranch", "branch.autosetupmerge", "pull.rebase", "pull.ff", "fetch.prune", "rebase.autostash", "rebase.updaterefs",
        "merge.conflictstyle", "rerere.enabled", "rerere.autoupdate", "core.autocrlf", "core.filemode",
    ]

    /// 組（section か subsection）: 見出しの行と、その中の行と組。
    private struct Group: Identifiable {
        let header: ConfigRow
        var rows: [ConfigRow] = []
        var groups: [Group] = []
        var id: String { header.key }
    }

    /// 出す行を、キーのドットで組にしたもの（section の下に subsection）。組の順はキーの並びと同じ向き、
    /// 中の行の順は並べ替えのまま。
    private var groups: [Group] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        var all = model.configRows
        let blank = { (key: String) in ConfigRow(key: key, effective: "", effectiveScope: "", values: [:], files: [:]) }
        switch rowsMode {
        case .all:
            let set = Set(all.map { $0.key.lowercased() })
            all += model.knownKeys.filter { !set.contains($0.lowercased()) }.map(blank)
        case .customized: all = all.filter { $0.values[model.ownScope] != nil || (model.level == .repository && $0.values["worktree"] != nil) }
        case .basic:
            let byKey = Dictionary(all.map { ($0.key.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
            let canonical = model.canonicalKeys
            all = Self.basicKeys.map { byKey[$0] ?? blank(canonical[$0] ?? $0) }
        }
        let sorted = all
            .filter { f.isEmpty || $0.key.localizedCaseInsensitiveContains(f) || $0.values.values.contains { $0.localizedCaseInsensitiveContains(f) } }
            .sorted(using: sortOrder)
        let reversed = sortOrder.first.map { $0.keyPath == \ConfigRow.key && $0.order == .reverse } ?? false
        let header = { (key: String, name: String) in
            ConfigRow(key: key, effective: "", effectiveScope: "", values: [:], files: [:], isGroup: true, label: name)
        }
        var sections: [String: Group] = [:]
        for var row in sorted {
            let p = row.parts
            row.label = p.name
            var section = sections[p.section] ?? Group(header: header(p.section, p.section))
            if let sub = p.subsection {
                let key = "\(p.section).\(sub)"
                if let i = section.groups.firstIndex(where: { $0.id == key }) {
                    section.groups[i].rows.append(row)
                } else {
                    section.groups.append(Group(header: header(key, sub), rows: [row]))
                }
            } else {
                section.rows.append(row)
            }
            sections[p.section] = section
        }
        let order = { (a: String, b: String) in reversed ? a > b : a < b }
        return sections.values.sorted { order($0.id, $1.id) }.map { section in
            var section = section
            section.groups.sort { order($0.id, $1.id) }
            return section
        }
    }

    /// 表に出ている行（見出しも含む。コピーの元）。
    private var rows: [ConfigRow] {
        groups.flatMap { [$0.header] + $0.rows + $0.groups.flatMap { [$0.header] + $0.rows } }
    }

    /// 組の見出しの行の id。
    private var groupIDs: Set<String> {
        Set(groups.flatMap { [$0.id] + $0.groups.map(\.id) })
    }

    var body: some View {
        GroupedPage {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("", selection: $rowsMode) {
                    Text("Basic").tag(RowsMode.basic)
                    Text("Customized").tag(RowsMode.customized)
                    Text("All").tag(RowsMode.all)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help(model.level == .repository
                      ? L("Basic: the settings the pages here ask about, set or not. Customized: the keys set in this repository or this worktree. All: every key git reads.")
                      : L("Basic: the settings the pages here ask about, set or not. Customized: the keys set for all repositories. All: every key git reads."))
                Picker("", selection: $columnsMode) {
                    Text("Combined").tag(ColumnsMode.combined)
                    Text("Levels").tag(ColumnsMode.levels)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help(L("Combined: the value in effect and where it comes from. Levels: a column per source, the one in effect in bold."))
                Spacer()
                TextField(L("Search by key or value"), text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 60, maxWidth: 240)
            }
            Table(of: ConfigRow.self, selection: $selection, sortOrder: $sortOrder, columnCustomization: $columns) {
                TableColumn(L("Key"), value: \.key) { row in
                    if row.key == Self.newRowID {
                        TextField(L("Key"), text: $newKey)
                            .textFieldStyle(.plain)
                            .focused($focus, equals: .newKey)
                            .onSubmit { focus = .newValue }
                            .onExitCommand { cancelAdding() }
                    } else if row.isGroup {
                        Text(row.label ?? row.key).fontWeight(.bold)
                    } else {
                        Text(row.label ?? row.key).help(row.key)
                    }
                }
                .width(min: 120, ideal: 200)
                .customizationID("key")
                .disabledCustomizationBehavior(.all)
                TableColumn(L("Value in effect"), value: \.effective) { row in
                    // まとめての表では、ここがこの段の値の欄にもなる（欄の見た目で、1 回のクリックで編集）。
                    if columnsMode == .combined {
                        editableCell(row, shown: row.effectiveScope.isEmpty ? nil : row.effective)
                            .help(row.effectiveScope.isEmpty ? "" : "\(scopeLabel(row.effectiveScope, host: model.host)) · \(row.files[row.effectiveScope] ?? "")")
                    } else if row.effectiveScope.isEmpty {
                        // どこにも設定がない（「基本」の未設定のキー）: 空の値とは違うので、何も出さない。
                        Text("")
                    } else {
                        valueText(row.effective)
                            .help(row.effectiveScope.isEmpty ? "" : "\(scopeLabel(row.effectiveScope, host: model.host)) · \(row.files[row.effectiveScope] ?? "")")
                    }
                }
                .width(min: 90, ideal: 140)
                .customizationID("effective")
                .disabledCustomizationBehavior(.all)
                if columnsMode == .combined {
                    TableColumn(L("Source"), value: \.effectiveScope) { row in
                        Text(row.isGroup || row.key == Self.newRowID ? "" : row.effectiveScope.isEmpty ? L("git’s default") : scopeLabel(row.effectiveScope, host: model.host))
                            .foregroundStyle(row.effectiveScope.isEmpty ? .secondary : .primary)
                            .help(row.effectiveScope.isEmpty ? "" : "\(row.effectiveScope) · \(row.files[row.effectiveScope] ?? "")")
                    }
                    .width(min: 110, ideal: 170)
                    .customizationID("source")
                    .disabledCustomizationBehavior(.all)
                } else {
                    TableColumn(header("system"), value: \.system) { row in cell(row, scope: "system") }
                        .width(min: 60, ideal: 90)
                        .customizationID("system")
                    TableColumn(header("global"), value: \.global) { row in
                        if model.level == .allRepositories { editableCell(row) } else { cell(row, scope: "global") }
                    }
                    .width(min: 60, ideal: 110)
                    .customizationID("global")
                    .disabledCustomizationBehavior(model.level == .allRepositories ? .all : [])
                    if model.level == .repository {
                        TableColumn(header("local"), value: \.local) { row in editableCell(row) }
                        .width(min: 80, ideal: 140)
                        .customizationID("local")
                        .disabledCustomizationBehavior(.all)
                        TableColumn(header("worktree"), value: \.worktree) { row in cell(row, scope: "worktree") }
                            .width(min: 80, ideal: 120)
                            .customizationID("worktree")
                    }
                }
            } rows: {
                ForEach(groups) { section in
                    DisclosureTableRow(section.header, isExpanded: expanded(section.id)) {
                        ForEach(section.rows) { TableRow($0) }
                        ForEach(section.groups) { sub in
                            DisclosureTableRow(sub.header, isExpanded: expanded(sub.id)) {
                                ForEach(sub.rows) { TableRow($0) }
                            }
                        }
                    }
                }
                if adding {
                    TableRow(ConfigRow(key: Self.newRowID, effective: "", effectiveScope: "", values: [:], files: [:]))
                }
            }
            .contextMenu(forSelectionType: String.self) { keys in
                let groupIDs = self.groupIDs
                let keys = keys.filter { $0 != Self.newRowID && !groupIDs.contains($0) }
                Button(model.level == .repository ? L("Edit in This Repository") : L("Edit for All Repositories")) { keys.first.map(beginEditing) }.disabled(keys.count != 1)
                Button(model.level == .repository ? L("Remove from This Repository") : L("Remove from All Repositories")) { remove(keys) }
                    .disabled(!keys.contains { model.local($0) != nil })
                Divider()
                Button(L("Copy")) { copy(keys) }.disabled(keys.isEmpty)
            } primaryAction: { keys in
                if keys.count == 1, let key = keys.first, key != Self.newRowID, !groupIDs.contains(key) { beginEditing(key) }
            }
            .copyable([copyText(selection)])
            .onDeleteCommand { remove(selection) }
            .onAppear { if sortOrder.isEmpty { sortOrder = [KeyPathComparator(\.key)] } }
            .onChange(of: focus) { _, now in
                // 欄から離れたら、編集中の値は書く。足している途中の行は、キーと値がそろっていれば書き、なければ消す。
                if now != .value, editing != nil { commitEditing() }
                if now != .newKey, now != .newValue, adding { commitAdding() }
            }
            HStack {
                Button { beginAdding() } label: { Image(systemName: "plus") }
                    .help(model.level == .repository ? L("Add a key to this repository") : L("Add a key for all repositories"))
                    .disabled(adding)
                Button { remove(selection) } label: { Image(systemName: "minus") }
                    .help(model.level == .repository ? L("Remove the selected keys from this repository (⌫)") : L("Remove the selected keys from all repositories (⌫)"))
                    .disabled(!selection.contains { model.local($0) != nil })
                if !model.removedConfig.isEmpty {
                    let r = model.removedConfig
                    Text(model.level == .repository
                         ? (r.count == 1 ? L("Removed %@ from this repository", "\(r[0].key) = \(r[0].value)") : L("Removed %ld keys from this repository", r.count))
                         : (r.count == 1 ? L("Removed %@ from all repositories", "\(r[0].key) = \(r[0].value)") : L("Removed %ld keys from all repositories", r.count)))
                        .foregroundStyle(.secondary).lineLimit(1).padding(.leading, 8)
                    Button(L("Restore")) { restore() }
                }
                Spacer()
            }
        }
        }
    }

    /// 段の列の見出し: 4.3 の設定元の言葉を、文の頭だけ大文字に（SSH 先の名前で始まるときはそのまま）。
    private func header(_ scope: String) -> String {
        let label = scopeLabel(scope, host: model.host)
        if let host = model.host, label.hasPrefix(host) { return label }
        return label.prefix(1).uppercased() + label.dropFirst()
    }

    /// 段の列のセル。効いている段なら太字。ツールチップに git の呼び名（global など）とファイル。
    @ViewBuilder private func cell(_ row: ConfigRow, scope: String) -> some View {
        if let value = row.values[scope] {
            valueText(value)
                .fontWeight(row.effectiveScope == scope ? .bold : .regular)
                .help("\(scope) · \(row.files[scope] ?? "")")
        } else {
            Text("")
        }
    }

    /// 書ける段の列のセル: 欄の見た目で、1 回のクリックで編集する。見出しの行は空。`shown` は欄に出す値
    /// （段ごとの表ではこの段の値、まとめての表では効いている値）。
    @ViewBuilder private func editableCell(_ row: ConfigRow, shown: String?? = .none) -> some View {
        if isEditing(row) {
            valueField(row).modifier(FieldLook())
        } else if row.isGroup {
            Text("")
        } else {
            let value: String? = shown ?? row.values[model.ownScope]
            EditableValue(text: value.map(valueText) ?? Text(""),
                          bold: shown == nil && row.effectiveScope == model.ownScope,
                          selected: selection == [row.key]) { beginEditing(row.key) }
                .help(model.level == .repository ? L("Click to edit in this repository") : L("Click to edit for all repositories"))
        }
    }

    /// 書けるセルの、編集していないときの見た目: 普段はほかの列と同じ文字だけ。マウスが載っているときと、その行
    /// だけを選んでいるときに枠を出す（マウスはテキストのカーソル）。1 回のクリックで編集する。
    private struct EditableValue: View {
        let text: Text
        let bold: Bool
        let selected: Bool
        let edit: () -> Void
        @State private var hovering = false

        var body: some View {
            HStack(spacing: 0) {
                text.fontWeight(bold ? .bold : .regular)
                Spacer(minLength: 0)
            }
            .modifier(FieldLook(visible: hovering || selected))
            .contentShape(Rectangle())
            .onHover { inside in
                hovering = inside
                if inside { NSCursor.iBeam.push() } else { NSCursor.pop() }
            }
            .onTapGesture(perform: edit)
        }
    }

    /// 編集できるセルの見た目（入力欄の枠）。出していないときも同じ余白を取り、文字の位置は動かさない。
    private struct FieldLook: ViewModifier {
        var visible = true
        func body(content: Content) -> some View {
            content
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .textBackgroundColor).opacity(visible ? 0.6 : 0)))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(visible ? 0.35 : 0)))
        }
    }

    /// 値の見せ方: 同じ段に複数あれば 1 行ずつ（行の高さが伸びる）、明示的に空の値は「(empty)」。
    private func valueText(_ value: String) -> Text {
        let lines = value.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.map { $0.isEmpty ? Text(L("(empty)")).foregroundStyle(.secondary) : Text($0) }
            .reduce(nil) { (acc: Text?, t: Text) in acc.map { $0 + Text("\n") + t } ?? t } ?? Text("")
    }

    /// 足している途中の行か、編集中の行か。
    private func isEditing(_ row: ConfigRow) -> Bool { row.key == Self.newRowID || editing == row.key }

    /// 組が開いているか（初めはすべて開いている）。
    private func expanded(_ id: String) -> Binding<Bool> {
        Binding(get: { !collapsed.contains(id) }, set: { open in if open { collapsed.remove(id) } else { collapsed.insert(id) } })
    }

    /// 「このリポジトリ」の値の欄（足している途中の行と、編集中の行）。
    @ViewBuilder private func valueField(_ row: ConfigRow) -> some View {
        if row.key == Self.newRowID {
            TextField(L("Value"), text: $draft)
                .textFieldStyle(.plain)
                .focused($focus, equals: .newValue)
                .onSubmit { commitAdding() }
                .onExitCommand { cancelAdding() }
        } else {
            TextField("", text: $draft)
                .textFieldStyle(.plain)
                .focused($focus, equals: .value)
                .onSubmit { commitEditing() }
                .onExitCommand { editing = nil }
        }
    }

    private func beginEditing(_ key: String) {
        cancelAdding()
        if editing != nil, editing != key { commitEditing() }
        draft = model.local(key) ?? ""
        editing = key
        selection = [key]
        DispatchQueue.main.async { focus = .value }
    }

    private func commitEditing() {
        guard let key = editing else { return }
        editing = nil
        let value = draft.trimmingCharacters(in: .whitespaces)
        let old = model.local(key)
        if value != (old ?? "") {
            write([ConfigChange(key: key, old: old, new: value.isEmpty ? nil : value)],
                  name: value.isEmpty ? L("Remove %@", key) : L("Change %@", key))
        }
    }

    private func beginAdding() {
        if editing != nil { commitEditing() }
        newKey = ""
        draft = ""
        adding = true
        selection = [Self.newRowID]
        DispatchQueue.main.async { focus = .newKey }
    }

    /// 足している行を書く。キーと値がそろっていなければ、行を消すだけ。
    private func commitAdding() {
        let key = newKey.trimmingCharacters(in: .whitespaces), value = draft.trimmingCharacters(in: .whitespaces)
        cancelAdding()
        guard !key.isEmpty, !value.isEmpty else { return }
        write([ConfigChange(key: key, old: model.local(key), new: value)], name: L("Add %@", key))
        selection = [key]
    }

    /// 選んだ行のこのリポジトリの値を消す。最後に消したものは下の 1 行に出す。
    private func remove(_ keys: Set<String>) {
        let gone = keys.sorted().compactMap { k in model.local(k).map { ConfigChange(key: k, old: $0, new: nil) } }
        guard !gone.isEmpty else { return }
        write(gone, name: gone.count == 1 ? L("Remove %@", gone[0].key) : L("Remove %ld keys", gone.count), showRemoved: true)
    }

    /// 下の 1 行の「戻す」: 最後の削除を戻す。
    private func restore() {
        model.restoreRemoved()
    }

    private typealias ConfigChange = RepositorySettingsModel.ConfigChange

    /// 表からの書き換えはすべてここを通す（Undo に 1 段として積む）。`showRemoved` なら消したものを下の 1 行に出す
    /// （それ以外の書き換えとやり直しでは消す）。
    private func write(_ changes: [ConfigChange], name: String, showRemoved: Bool = false) {
        model.write(changes, name: name,
                    removed: showRemoved ? changes.compactMap { c in c.old.map { (key: c.key, value: $0) } } : [])
    }

    private func cancelAdding() {
        adding = false
        newKey = ""
        if focus == .newKey || focus == .newValue { focus = nil }
    }

    /// 選んだ行を `key = value` の形に（効いている値。複数あれば 1 行ずつ。どこにも設定のない行は飛ばす）。
    private func copyText(_ keys: Set<String>) -> String {
        rows.filter { keys.contains($0.key) && $0.key != Self.newRowID && !$0.effectiveScope.isEmpty }
            .flatMap { row in row.effective.split(separator: "\n", omittingEmptySubsequences: false).map { "\(row.key) = \($0)" } }
            .joined(separator: "\n")
    }

    private func copy(_ keys: Set<String>) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(copyText(keys), forType: .string)
    }
}

// MARK: - 行の部品（docs/ux.md の 4 章）

/// git の真偽値を `true`・`false` にそろえる（`yes`・`on`・`1` も true）。
func normalizedBool(_ value: String) -> String? {
    switch value.lowercased() {
    case "true", "yes", "on", "1", "": "true"
    case "false", "no", "off", "0": "false"
    default: nil
    }
}

extension RepositorySettingsModel {
    /// `key` の今効いている値の設定元の言い方と、そのファイル。どこにも書かれていなければ「git の既定」。
    func origin(of key: String) -> (label: String, file: String?) {
        guard let e = effective(key) else { return (L("git’s default"), nil) }
        var file = e.origin
        if file.hasPrefix("file:") { file = String(file.dropFirst(5)) }
        file = (file as NSString).abbreviatingWithTildeInPath
        return (scopeLabel(e.scope, host: host), file)
    }

    /// local の値を消す（上の値に戻る）。
    func revert(_ keys: [String]) {
        for key in keys where local(key) != nil { set(key, nil) }
    }
}

/// 設定元（`git config` の scope）の言い方。行の右と git config の表で同じ言葉を使う。
func scopeLabel(_ scope: String, host: String?) -> String {
    switch scope {
    case "local": L("this repository")
    case "global": host.map { L("all repositories on %@", $0) } ?? L("all repositories")
    case "worktree": L("this worktree")
    case "system": L("system-wide")
    default: scope
    }
}

/// 行の右に出す、値の設定元。
struct SourceLabel: View {
    let model: RepositorySettingsModel
    let key: String
    var body: some View {
        let o = model.origin(of: key)
        Text(o.label)
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(width: 118, alignment: .trailing)
            .help(o.file ?? L("Nothing is set anywhere, so git’s own default applies."))
    }
}

/// 行の共通の形: 左に質問とその下に 1 文の説明、右に効いている値の欄、このリポジトリが上書きしている間だけ ↩︎、
/// 最後に設定元。その横の ⓘ で、キーと値とファイル、上書きしなければ効く値が吹き出しに出る。
struct SettingRow<Control: View>: View {
    let model: RepositorySettingsModel
    let question: String
    let help: String
    /// この行が読み書きするキー。設定元は先頭のキーのもの。↩︎ はすべての local を消す。
    let keys: [String]
    /// 生の値を人の言葉にする（吹き出しの表示に使う）。
    var describe: (String) -> String = { $0 }
    /// 使えないときの理由（古い git など）。あれば欄を灰色にして、下に出す。
    var disabledReason: String?
    @ViewBuilder let control: () -> Control
    @State private var showingDetails = false

    private var overriding: Bool { keys.contains { model.local($0) != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(question).frame(minWidth: 72, alignment: .leading)
                Spacer()
                control().disabled(disabledReason != nil)
                if overriding {
                    Button { model.revert(keys) } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless)
                        .frame(width: 20)
                        .help(L("Stop overriding here. The value above takes over."))
                } else {
                    Color.clear.frame(width: 20, height: 1)
                }
                SourceLabel(model: model, key: keys[0])
                Button { showingDetails.toggle() } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.borderless)
                    .help(L("Where the value comes from"))
                    .popover(isPresented: $showingDetails, arrowEdge: .trailing) { details }
            }
            if !help.isEmpty {
                Text(help).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
            }
            if let disabledReason {
                Text("⚠ " + disabledReason).foregroundStyle(.orange).padding(.horizontal, 8)
            }
        }
        .padding(.vertical, 6)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(keys, id: \.self) { key in
                VStack(alignment: .leading, spacing: 2) {
                    if let e = model.effective(key) {
                        Text("\(key) = \(e.value)").font(.system(.body, design: .monospaced))
                        Text(model.origin(of: key).file.map { L("%@ (%@)", model.origin(of: key).label, $0) } ?? model.origin(of: key).label)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(L("%@ is not set", key)).font(.system(.body, design: .monospaced))
                        Text(L("git’s default")).foregroundStyle(.secondary)
                    }
                    if model.local(key) != nil, let above = model.inherited(key) {
                        Text(L("Without the override here: %@", describe(above.value))).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .font(.callout)
        .textSelection(.enabled)
        .padding(12)
        .frame(minWidth: 240, alignment: .leading)
    }
}

/// 選ぶ設定。欄には効いている値（なければ git の既定）を出す。
private struct ChoiceRow: View {
    let model: RepositorySettingsModel
    let question: String
    let help: String
    let key: String
    /// 生の値と、その言い方。
    let options: [(value: String, label: String)]
    /// git の既定（生の値）。
    let defaultValue: String
    var isBool = false
    var disabledReason: String?
    /// 選べない値と、その理由（項目はグレーアウトし、理由は行の説明に添える）。
    var unavailable: [(value: String, reason: String)] = []
    /// 値ごとの説明（選んでいる値のものを行の説明に添える）。
    var valueHelp: [String: String] = [:]

    private func label(_ value: String) -> String {
        let v = isBool ? (normalizedBool(value) ?? value) : value.lowercased()
        return options.first { $0.value == v }?.label ?? value
    }

    private var current: String {
        guard let value = model.effective(key)?.value else { return defaultValue }
        return isBool ? (normalizedBool(value) ?? value) : value.lowercased()
    }

    var body: some View {
        let reasons = unavailable.map(\.reason)
        SettingRow(model: model, question: question, help: ([help, valueHelp[current] ?? ""] + reasons).filter { !$0.isEmpty }.joined(separator: " "),
                   keys: [key], describe: label, disabledReason: disabledReason) {
            Picker("", selection: Binding(get: { current }, set: { model.set(key, $0) })) {
                ForEach(options, id: \.value) { option in
                    Text(option.label).tag(option.value)
                        .selectionDisabled(unavailable.contains { $0.value == option.value })
                }
                if !options.contains(where: { $0.value == current }) {
                    Text(current).tag(current)
                }
            }
            .labelsHidden()
            .fixedSize()
        }
    }
}

/// はい／いいえの設定。
private struct SwitchRow: View {
    let model: RepositorySettingsModel
    let question: String
    let help: String
    let key: String
    let defaultOn: Bool
    var disabledReason: String?

    var body: some View {
        SettingRow(model: model, question: question, help: help, keys: [key],
                   describe: { normalizedBool($0) == "true" ? L("On") : L("Off") }, disabledReason: disabledReason) {
            Toggle("", isOn: Binding(
                get: { model.effective(key).map { normalizedBool($0.value) == "true" } ?? defaultOn },
                set: { model.set(key, $0 ? "true" : "false") }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
        }
    }
}

/// 文字の設定。欄から離れたときか Return で書く。空にすると上書きを消す。
struct TextRow: View {
    let model: RepositorySettingsModel
    let question: String
    let help: String
    let key: String
    var placeholder = ""
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        SettingRow(model: model, question: question, help: help, keys: [key]) {
            TextField("", text: $text, prompt: Text(model.effective(key)?.value ?? placeholder))
                .labelsHidden()
                .frame(width: 260)
                .focused($focused)
                .onSubmit { commit() }
                .onChange(of: focused) { _, now in if !now { commit() } }
                .onAppear { text = model.local(key) ?? "" }
                .onChange(of: model.local(key)) { _, new in text = new ?? "" }
        }
    }

    private func commit() {
        let value = text.trimmingCharacters(in: .whitespaces)
        if value != (model.local(key) ?? "") { model.set(key, value.isEmpty ? nil : value) }
    }
}

/// pull のとき、どう取り込むか。`pull.rebase` と `pull.ff` の 2 つで決まる（コアの `syncDefaults` と同じ読み方）。
private struct PullMethodRow: View {
    let model: RepositorySettingsModel

    private enum Method: String { case merge, rebase, ffOnly }

    private func method(rebase: String?, ff: String?) -> Method {
        if ff?.lowercased() == "only" { return .ffOnly }
        if let r = rebase?.lowercased(), ["true", "yes", "on", "1", "merges", "interactive"].contains(r) { return .rebase }
        return .merge
    }

    private var current: Method { method(rebase: model.effective("pull.rebase")?.value, ff: model.effective("pull.ff")?.value) }
    /// 設定元に出すのは、取り込み方を決めているほうのキー。
    private var decidingKey: String { model.effective("pull.ff")?.value.lowercased() == "only" ? "pull.ff" : "pull.rebase" }

    private func label(_ m: Method) -> String {
        switch m {
        case .merge: L("Merge")
        case .rebase: L("Rebase")
        case .ffOnly: L("Fast-forward")
        }
    }

    private func choose(_ m: Method) {
        // fast-forward だけ → pull.ff=only。それ以外は pull.ff の only を消してから pull.rebase を書く。
        if model.local("pull.ff")?.lowercased() == "only" { model.set("pull.ff", nil) }
        switch m {
        case .merge: model.set("pull.rebase", "false")
        case .rebase: model.set("pull.rebase", "true")
        case .ffOnly:
            // pull.rebase=true が残っていると、どちらが勝つかが git の版で変わる。両方書いて曖昧さをなくす。
            model.set("pull.rebase", "false")
            model.set("pull.ff", "only")
        }
    }

    var body: some View {
        SettingRow(
            model: model, question: L("When pulling, how are the changes brought in?"),
            help: "",
            keys: [decidingKey, decidingKey == "pull.ff" ? "pull.rebase" : "pull.ff"]
        ) {
            Picker("", selection: Binding(get: { current }, set: { choose($0) })) {
                ForEach([Method.merge, .rebase, .ffOnly], id: \.self) { Text(label($0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
    }
}

// MARK: - ページ（docs/ux.md の 4.5）

/// 左の一覧の項目。組はなく、よく変えるものを先に、たまに見る 2 つを最後に。
enum SettingsPage: String, CaseIterable, Identifiable {
    case author, commits, operations, branches, workingCopy, fetching, remotes, hooks, programs, environment, config
    var id: String { rawValue }

    /// その段にあるページ。プログラムと環境変数はすべてのリポジトリの段（Settings > Git。この Mac のもの）だけ、リポジトリに
    /// しかないものはこのリポジトリの段だけ。
    static func cases(for level: RepositorySettingsModel.Level) -> [SettingsPage] {
        switch level {
        case .repository: [.author, .commits, .operations, .branches, .workingCopy, .fetching, .remotes, .hooks, .config]
        case .allRepositories: [.author, .commits, .operations, .workingCopy, .programs, .environment, .config]
        }
    }

    var title: String {
        switch self {
        case .programs: L("Programs")
        case .environment: L("Environment Variables")
        case .author: L("Author and Signing")
        case .commits: L("Commits")
        case .operations: L("Operations")
        case .branches: L("Branches")
        case .workingCopy: "Working Copy"
        case .fetching: L("Fetching and Folders")
        case .remotes: L("Remotes")
        case .hooks: "Hooks · LFS"
        case .config: L("Keys and Values")
        }
    }
}

/// 既定のブランチ（Amon Hen の `amonhen.defaultBranch`。なければ判定したもの）。
private struct DefaultBranchRow: View {
    let model: RepositorySettingsModel
    private let key = "amonhen.defaultBranch"

    var body: some View {
        let chosen = model.local(key)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(L("Default branch"))
                Spacer()
                Picker("", selection: Binding(get: { chosen ?? "" }, set: { model.set(key, $0.isEmpty ? nil : $0) })) {
                    Text(model.detectedBase.map { L("Detected (%@)", $0) } ?? L("Detected (none)")).tag("")
                    ForEach(model.localBranches, id: \.self) { Text($0).tag($0) }
                    if let chosen, !model.localBranches.contains(chosen) { Text(chosen).tag(chosen) }
                }
                .labelsHidden().fixedSize()
                if chosen != nil {
                    Button { model.set(key, nil) } label: { Image(systemName: "arrow.uturn.backward") }
                        .buttonStyle(.borderless).help(L("Go back to the detected branch."))
                } else {
                    Color.clear.frame(width: 20, height: 1)
                }
                Text(chosen == nil ? L("detected") : L("this repository"))
                    .font(.caption).foregroundStyle(.secondary).frame(width: 118, alignment: .trailing)
                Color.clear.frame(width: 16, height: 1)
            }
            Text(L("Branches measures the others against it. Detected from origin/HEAD, main or master; choose one when there is none."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
            if let chosen, !model.localBranches.contains(chosen) {
                Text("⚠ " + L("There is no branch named %@, so the detected branch is used.", chosen)).foregroundStyle(.orange).padding(.horizontal, 8)
            }
        }
        .padding(.vertical, 6)
    }
}

private struct BranchesPage: View {
    let model: RepositorySettingsModel
    var body: some View {
        Form {
            Section {
                DefaultBranchRow(model: model)
            }
        }
        .settingsForm()
    }
}

private struct AuthorSigningPage: View {
    let model: RepositorySettingsModel
    var body: some View {
        let format = model.effective("gpg.format")?.value.lowercased() ?? "openpgp"
        Form {
            Section {
                TextRow(model: model, question: L("Name"), help: "", key: "user.name")
                TextRow(model: model, question: L("Email"), help: "", key: "user.email")
            } header: {
                Text(L("Author"))
            }
            Section {
                SigningRow(model: model)
                SigningKeyRow(model: model, format: format)
                AllowedSignersRow(model: model)
            } header: {
                Text(L("Signing"))
            }
            Section {
                SwitchRow(model: model, question: L("Use the mailmap"),
                          help: L("Shows the names and emails from the mailmap instead of the recorded ones, like git log (Blame always does)."),
                          key: "log.mailmap", defaultOn: true)
                MailmapFileRow(model: model)
            } header: {
                Text("mailmap")
            }
        }
        .settingsForm()
        .task { for f in SigningRow.formats { model.loadSigningKeys(f) } }
    }
}

/// mailmap のファイル（`mailmap.file`）。リポジトリの `.mailmap` の後に読む。git が読むファイルなので、SSH 先の
/// リポジトリなら SSH 先のものを選ぶ。
private struct MailmapFileRow: View {
    let model: RepositorySettingsModel
    private static let key = "mailmap.file", pickFile = "\u{1}file"
    private let help = L("Read after the repository’s .mailmap.")

    private var current: String { model.effective(Self.key)?.value ?? "" }

    private func label(_ path: String) -> String {
        path.isEmpty ? L("None") : L("File: %@", (path as NSString).abbreviatingWithTildeInPath)
    }

    var body: some View {
        SettingRow(model: model, question: L("Mailmap file"), help: help, keys: [Self.key], describe: label) {
            Picker("", selection: Binding(get: { current }, set: { choose($0) })) {
                Text(L("None")).tag("")
                if !current.isEmpty { Text(label(current)).tag(current) }
                Divider()
                Text(L("A file…")).tag(Self.pickFile)
            }
            .labelsHidden()
            .frame(maxWidth: 320)
        }
    }

    private func choose(_ value: String) {
        if value == current { return }
        if value == Self.pickFile {
            let initial = current.isEmpty ? "~" : current
            if let host = model.host {
                FilePicker.present(title: L("Mailmap file"), message: L("Choose a mailmap file"),
                                   kind: .file, host: host, repository: model.repository, initial: initial) {
                    if let chosen = $0 { model.set(Self.key, chosen.path) }
                }
            } else {
                FilePicker.presentLocal(title: L("Mailmap file"), message: L("Choose a mailmap file"),
                                        kind: .file, initial: initial) {
                    if let path = $0?.first { model.set(Self.key, path) }
                }
            }
        } else if value.isEmpty {
            // 上の段で決めたものを消すことはできないので、ここでは上書きを消す（上の段にあればそれが効く）。
            model.set(Self.key, nil)
        }
    }
}

/// SSH の署名を検証する公開鍵の一覧（`gpg.ssh.allowedSignersFile`）。git が読むファイルなので、SSH 先の
/// リポジトリなら SSH 先のものを選ぶ。署名の形式によらず出す（ほかの人の SSH の署名を検証するのにも使う）。
private struct AllowedSignersRow: View {
    let model: RepositorySettingsModel
    private static let key = "gpg.ssh.allowedSignersFile", pickFile = "\u{1}file"
    private let help = L("Public keys trusted to verify SSH signatures.")

    private var current: String { model.effective(Self.key)?.value ?? "" }

    private func label(_ path: String) -> String {
        path.isEmpty ? L("None") : L("File: %@", (path as NSString).abbreviatingWithTildeInPath)
    }

    /// 署名をこの Mac の鍵で検証する SSH 先（そこではこの行の設定を読まない。docs/design.md の「Where to verify」）。
    /// SSH Hosts で検証する側を変えたら読み直す。
    @State private var hostCheckedHere: String?

    private func readHostCheckedHere() {
        hostCheckedHere = model.host.flatMap { Settings.checkSignaturesLocally(on: $0) ? $0 : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingRow(model: model, question: L("Allowed signers"), help: help, keys: [Self.key], describe: label) {
                Picker("", selection: Binding(get: { current }, set: { choose($0) })) {
                    Text(L("None")).tag("")
                    if !current.isEmpty { Text(label(current)).tag(current) }
                    Divider()
                    Text(L("A file…")).tag(Self.pickFile)
                }
                .labelsHidden()
                .frame(maxWidth: 320)
            }
            if let host = hostCheckedHere {
                VStack(alignment: .leading, spacing: 4) {
                    Text("⚠ " + L("Signatures on this host are checked with this Mac’s keys, so this setting isn’t used. Set it for Local in Settings > Git, or choose The host’s git and keys for Verify with under the host in Settings > Git."))
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Button(L("Open Git Settings for the Host")) {
                        SettingsWindowController.shared.show(tab: "Git", host: host)
                    }
                    .buttonStyle(.link)
                }
                .padding(.horizontal, 8).padding(.bottom, 6)
            }
        }
        .onAppear(perform: readHostCheckedHere)
        .onReceive(NotificationCenter.default.publisher(for: .signatureCheckChanged)) { _ in readHostCheckedHere() }
    }

    private func choose(_ value: String) {
        if value == current { return }
        if value == Self.pickFile {
            let initial = current.isEmpty ? "~/.ssh" : current
            if let host = model.host {
                FilePicker.present(title: L("Allowed signers"), message: L("Choose an allowed signers file"),
                                   kind: .file, host: host, repository: model.repository, initial: initial) {
                    if let chosen = $0 { model.set(Self.key, chosen.path) }
                }
            } else {
                FilePicker.presentLocal(title: L("Allowed signers"), message: L("Choose an allowed signers file"),
                                        kind: .file, initial: initial) {
                    if let path = $0?.first { model.set(Self.key, path) }
                }
            }
        } else if value.isEmpty {
            // 上の段で決めたものは消せないので、ここでは上書きを消す（上の段にあればそれが効く）。
            model.set(Self.key, nil)
        }
    }
}

/// 署名: 1 つの選択（署名しない／OpenPGP／SSH／X.509）で、`commit.gpgsign` と `gpg.format` を一緒に書く。
struct SigningRow: View {
    let model: RepositorySettingsModel
    static let formats = ["openpgp", "ssh", "x509"]

    static func name(_ format: String) -> String {
        switch format {
        case "openpgp": "OpenPGP"
        case "ssh": "SSH"
        case "x509": "X.509"
        default: format
        }
    }

    private var signing: Bool { model.effective("commit.gpgsign").map { normalizedBool($0.value) == "true" } ?? false }
    private var format: String {
        let f = model.effective("gpg.format")?.value.lowercased() ?? "openpgp"
        return Self.formats.contains(f) ? f : "openpgp"
    }
    private var current: String { signing ? format : "" }

    private func label(_ value: String) -> String { value.isEmpty ? L("No signing") : Self.name(value) }

    private func choose(_ value: String) {
        if value.isEmpty {
            model.set("commit.gpgsign", "false")
        } else {
            model.set("commit.gpgsign", "true")
            if format != value || model.local("gpg.format") != nil { model.set("gpg.format", value) }
        }
    }

    var body: some View {
        SettingRow(model: model, question: L("Signing"), help: "", keys: ["commit.gpgsign", "gpg.format"],
                   describe: { normalizedBool($0) == "true" ? L("On") : normalizedBool($0) == "false" ? L("Off") : label($0.lowercased()) }) {
            Picker("", selection: Binding(get: { current }, set: { choose($0) })) {
                ForEach([""] + Self.formats, id: \.self) { Text(label($0)).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
        }
    }
}

/// 鍵: コアが集めた鍵（OpenPGP・SSH・X.509 の種類ごと。`user.email` の鍵が先）から選ぶ。git の `user.signingkey` は
/// 1 つなので、鍵を選ぶとその種類を `gpg.format` にも書く。一覧にないものは「その他…」で入れる。
private struct SigningKeyRow: View {
    let model: RepositorySettingsModel
    let format: String
    private let key = "user.signingkey"
    private static let other = "\u{1}other"
    @State private var typing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    private var current: String { model.effective(key)?.value ?? "" }
    /// 値 `id` の鍵の種類（一覧にあれば）。
    private func kind(of id: String) -> String? {
        SigningRow.formats.first { f in (model.signingKeys[f] ?? []).contains { $0.id == id } }
    }

    private func label(_ value: String) -> String {
        if value.isEmpty { return format == "openpgp" ? L("Key for your email") : L("None") }
        return kind(of: value).flatMap { f in model.signingKeys[f]?.first { $0.id == value }?.label } ?? value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SettingRow(model: model, question: L("Key"), help: "",
                       keys: [key], describe: label) {
                Picker("", selection: Binding(get: { typing ? Self.other : current }, set: { choose($0) })) {
                    Text(label("")).tag("")
                    ForEach(SigningRow.formats, id: \.self) { f in
                        if let keys = model.signingKeys[f], !keys.isEmpty {
                            Section(SigningRow.name(f)) { ForEach(keys) { Text($0.label).tag($0.id) } }
                        }
                    }
                    if !current.isEmpty, kind(of: current) == nil {
                        Text(current).tag(current)
                    }
                    Divider()
                    Text(L("Other…")).tag(Self.other)
                }
                .labelsHidden()
                .frame(maxWidth: 360)
            }
            if let k = kind(of: current), k != format {
                Text("⚠ " + L("This is an %1$@ key, but the format is %2$@.", SigningRow.name(k), SigningRow.name(format)))
                    .foregroundStyle(.orange).padding(.horizontal, 8)
            }
            if typing {
                TextField("", text: $text, prompt: Text(format == "ssh" ? "~/.ssh/id_ed25519.pub" : L("Fingerprint or key ID")))
                    .focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { typing = false }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
            }
        }
    }

    private func choose(_ value: String) {
        if value == Self.other {
            text = current
            typing = true
            DispatchQueue.main.async { focused = true }
        } else {
            typing = false
            model.set(key, value.isEmpty ? nil : value)
            // 選んだ鍵の種類が今の形式と違えば、形式も合わせる。
            if let f = kind(of: value), f != format { model.set("gpg.format", f) }
        }
    }

    private func commit() {
        typing = false
        let value = text.trimmingCharacters(in: .whitespaces)
        if value != current { model.set(key, value.isEmpty ? nil : value) }
    }
}

private struct CommitsPage: View {
    let model: RepositorySettingsModel
    @State private var preview: String?
    /// 専用のテンプレートの編集中の文。
    @State private var draft = ""

    private var choice: TemplateRow.Choice { TemplateRow.choice(model) }
    private var saved: String { model.commitTemplate?.text ?? "" }

    var body: some View {
        // 専用のテンプレートの編集欄は窓の高さいっぱいに（行と説明、ボタンの分を引いた残り）。
        GeometryReader { geometry in
        Form {
            Section {
                TemplateRow(model: model)
                switch choice {
                case .own:
                    VStack(alignment: .leading, spacing: 6) {
                        TextEditor(text: $draft)
                            .font(.system(.body, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .frame(height: max(160, geometry.size.height - 250))
                        HStack {
                            Spacer()
                            Button(L("Revert")) { draft = saved }.disabled(draft == saved)
                            Button(L("Save")) { model.saveCommitTemplate(draft) }.disabled(draft == saved).keyboardShortcut("s")
                        }
                    }
                    .padding(.vertical, 6)
                    .onAppear { draft = saved }
                    .onChange(of: saved) { _, new in draft = new }
                case .shared(let name):
                    if model.level == .repository {
                        let text = TemplateLibrary.shared.templates.first { $0.name == name }?.text ?? ""
                        VStack(alignment: .leading, spacing: 6) {
                            Text(text.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(.system(.body, design: .monospaced)).foregroundStyle(.secondary).lineLimit(12).textSelection(.enabled)
                            HStack {
                                Spacer()
                                Button(L("Edit Shared Template…")) { SettingsWindowController.shared.show(tab: "Git", page: .commits) }
                                Button(L("Edit for This Repository")) {
                                    model.saveCommitTemplate(text)
                                    model.set(TemplateRow.libraryKey, nil)
                                }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                case .file:
                    if let preview, !preview.isEmpty {
                        Text(preview).font(.system(.body, design: .monospaced)).foregroundStyle(.secondary).lineLimit(12).textSelection(.enabled)
                    }
                case .none:
                    EmptyView()
                }
            } header: {
                Text(L("Message"))
            }
            if model.level == .allRepositories {
                TemplateLibrarySection()
            }
        }
        .settingsForm()
        .task(id: model.effective(TemplateRow.fileKey)?.value ?? "") { preview = await filePreview() }
        }
    }

    /// ファイルのテンプレートの中身（手元のリポジトリだけ。SSH 先は読まない）。
    private func filePreview() async -> String? {
        guard model.host == nil, var path = model.effective(TemplateRow.fileKey)?.value, !path.isEmpty else { return nil }
        path = (path as NSString).expandingTildeInPath
        if !path.hasPrefix("/") { path = (RepositoryLocation.path(model.location) as NSString).appendingPathComponent(path) }
        return (try? String(contentsOfFile: path, encoding: .utf8)).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
}

/// メッセージのテンプレートの決め方（設定のページとコミット欄で同じ）。
nonisolated enum MessageTemplate {
    /// 共有のテンプレート（`amonhen.commitTemplate`）が `commit.template` のファイルに譲るか: ファイルのほうが
    /// リポジトリに近い段で決まっていれば（すべてのリポジトリで共有のものを選び、このリポジトリでファイルを選んだなど）。
    /// 同じ段なら共有のもの。`shared`・`file` はそれぞれが決まっている段（`file` はなければ nil）。
    static func sharedYields(shared: String, file: String?) -> Bool {
        file.map { ConfigEntry.rank($0) > ConfigEntry.rank(shared) } ?? false
    }
}

/// メッセージのテンプレート: なし／Settings > Git > コミットの共有のテンプレート（`amonhen.commitTemplate` に名前。Amon Hen の
/// コミット欄だけが使う）／このリポジトリ専用（`<git dir>/amonhen/commit-template` に置き、git の `commit.template` を
/// 向ける。端末の git も使う）／ファイル…（`commit.template`）。
private struct TemplateRow: View {
    let model: RepositorySettingsModel
    static let libraryKey = "amonhen.commitTemplate", fileKey = "commit.template"
    private static let pickFile = "\u{1}file", own = "\u{1}own"

    /// 今の選び。
    enum Choice: Equatable { case none, shared(String), own, file(String) }

    static func choice(_ model: RepositorySettingsModel) -> Choice {
        let templates = TemplateLibrary.shared.templates
        let file = model.effective(fileKey).flatMap { $0.value.isEmpty ? nil : $0 }
        if let shared = model.effective(libraryKey), templates.contains(where: { $0.name == shared.value }),
           !MessageTemplate.sharedYields(shared: shared.scope, file: file?.scope) {
            return .shared(shared.value)
        }
        guard let file else { return .none }
        return isOwn(file.value, model) ? .own : .file(file.value)
    }


    /// `path` がこのリポジトリ専用のテンプレートのファイルか。
    private static func isOwn(_ path: String, _ model: RepositorySettingsModel) -> Bool {
        path == model.commitTemplate?.path || path.hasSuffix("/amonhen/commit-template")
    }

    private var templates: [CommitTemplate] { TemplateLibrary.shared.templates }
    private var choice: Choice { Self.choice(model) }
    private var current: String {
        switch choice {
        case .none: ""
        case .shared(let n): "lib:" + n
        case .own: Self.own
        case .file(let f): "file:" + f
        }
    }
    /// 設定元を出すキー: 共有のテンプレートか、それを空にして打ち消した「なし」なら `amonhen.commitTemplate`。
    private var decidingKey: String {
        switch choice {
        case .shared: Self.libraryKey
        case .none where model.local(Self.libraryKey) == "": Self.libraryKey
        default: Self.fileKey
        }
    }

    private func label(_ value: String) -> String {
        if value.hasPrefix("lib:") { return String(value.dropFirst(4)) }
        if value == Self.own { return L("This repository’s own") }
        if value.hasPrefix("file:") {
            let path = String(value.dropFirst(5))
            return Self.isOwn(path, model) ? L("This repository’s own") : L("File: %@", (path as NSString).abbreviatingWithTildeInPath)
        }
        return L("None")
    }

    /// 設定の値そのもの（共有のテンプレートの名前か、ファイルのパス）を言葉にする。ⓘ の「ここで上書きしなければ」に使う。
    private func describeValue(_ value: String) -> String {
        if value.isEmpty { return L("None") }
        if templates.contains(where: { $0.name == value }) { return value }
        if Self.isOwn(value, model) { return L("This repository’s own") }
        return value
    }

    var body: some View {
        SettingRow(model: model, question: L("Message template"), help: "",
                   keys: [decidingKey, decidingKey == Self.libraryKey ? Self.fileKey : Self.libraryKey], describe: describeValue) {
            Picker("", selection: Binding(get: { current }, set: { choose($0) })) {
                Text(L("None")).tag("")
                if !templates.isEmpty {
                    Section(L("Shared")) { ForEach(templates) { Text($0.name).tag("lib:" + $0.name) } }
                }
                if model.level == .repository { Text(L("This repository’s own")).tag(Self.own) }
                if case .file(let f) = choice { Text(label("file:" + f)).tag("file:" + f) }
                Divider()
                Text(L("A file…")).tag(Self.pickFile)
            }
            .labelsHidden()
            .frame(maxWidth: 320)
        }
    }

    private func choose(_ value: String) {
        // 今と同じ値なら何もしない（選び直しでなく、表示の都合で呼ばれることがある）。
        if value == current { return }
        if value == Self.own {
            // 専用のファイルがまだなければ空で作る（commit.template もそれを向く）。あれば向け直すだけ。
            if let t = model.commitTemplate, t.text != nil {
                model.set(Self.fileKey, t.path)
            } else {
                model.saveCommitTemplate("")
            }
            if model.local(Self.libraryKey) != nil { model.set(Self.libraryKey, nil) }
        } else if value == Self.pickFile {
            // git が読むファイルなので、SSH 先のリポジトリなら SSH 先のものを選ぶ。
            let initial = if case .file(let f) = choice { f } else { "~" }
            let picked = { (path: String) in
                model.set(Self.fileKey, path)
                if model.local(Self.libraryKey) != nil { model.set(Self.libraryKey, nil) }
            }
            if let host = model.host {
                FilePicker.present(title: L("Message template"), message: L("Choose a commit message template file"),
                                   kind: .file, host: host, repository: model.repository, initial: initial) {
                    if let chosen = $0 { picked(chosen.path) }
                }
            } else {
                FilePicker.presentLocal(title: L("Message template"), message: L("Choose a commit message template file"),
                                        kind: .file, initial: initial) {
                    if let path = $0?.first { picked(path) }
                }
            }
        } else if value.hasPrefix("lib:") {
            model.set(Self.libraryKey, String(value.dropFirst(4)))
            if model.local(Self.fileKey) != nil { model.set(Self.fileKey, nil) }
        } else if value.hasPrefix("file:") {
            if model.local(Self.libraryKey) != nil { model.set(Self.libraryKey, nil) }
        } else {
            if model.local(Self.fileKey) != nil { model.set(Self.fileKey, nil) }
            // 広い段（すべてのリポジトリ）で共有のテンプレートを選んでいれば、この段では空にして打ち消す（git は
            // amonhen.* を読まないので、端末の git には関わらない）。広い段の commit.template のファイルは打ち消せない
            // （空にすると git commit が止まる）ので、そのまま効く。
            if let shared = model.inherited(Self.libraryKey)?.value, !shared.isEmpty {
                if model.local(Self.libraryKey) != "" { model.set(Self.libraryKey, "", keepEmpty: true) }
            } else if model.local(Self.libraryKey) != nil {
                model.set(Self.libraryKey, nil)
            }
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}

/// Pull・Fetch・Rebase・Merge の設定。
private struct OperationsPage: View {
    let model: RepositorySettingsModel
    var body: some View {
        let tooOld = model.updateRefsSupported ? nil : L("Needs git 2.38 or later. This repository’s git is %@%@.", model.gitVersion ?? "?", model.host.map { " (\($0))" } ?? "")
        let gitVersion = "\(model.gitVersion ?? "?")\(model.host.map { " (\($0))" } ?? "")"
        Form {
            Section("Branch") {
                ChoiceRow(model: model, question: L("Upstream of a new branch"),
                          help: L("Whether and which upstream git sets when you create a branch (branch.autoSetupMerge)."),
                          key: "branch.autoSetupMerge",
                          options: ["true", "simple", "false", "inherit", "always"].map { ($0, $0) }, defaultValue: "true",
                          unavailable: (model.autoSetupMergeInherit ? [] : [("inherit", L("inherit needs git 2.35 or later; this git is %@.", gitVersion))])
                              + (model.autoSetupMergeSimple ? [] : [("simple", L("simple needs git 2.37 or later; this git is %@.", gitVersion))]),
                          valueHelp: autoSetupMergeHelp())
            }
            Section("Pull") {
                PullMethodRow(model: model)
            }
            Section("Fetch") {
                SwitchRow(model: model, question: L("Remove remote-tracking branches deleted on the remote"), help: "", key: "fetch.prune", defaultOn: false)
            }
            Section("Rebase") {
                SwitchRow(model: model, question: L("Stash changes before rebasing"), help: L("History edits always stash, whatever this says."), key: "rebase.autoStash", defaultOn: false)
                ChoiceRow(model: model, question: L("Move stacked branches along when rebasing or editing History"),
                          help: L("Branches whose tips are among the rewritten commits. Undo puts them back."),
                          key: "rebase.updateRefs", options: [("false", L("Leave them")), ("true", L("Move them along"))], defaultValue: "false", isBool: true, disabledReason: tooOld)
            }
            Section("Merge") {
                ChoiceRow(model: model, question: L("How conflicts are written in files"), help: L("With the base (diff3, zdiff3), the merge editor resolves one-sided conflicts by itself."), key: "merge.conflictStyle",
                          options: [("merge", L("Both sides")), ("diff3", L("Both sides and the common base")), ("zdiff3", L("Both sides and the base, shortened"))], defaultValue: "merge")
                SwitchRow(model: model, question: L("Reuse how conflicts were resolved before"),
                          help: L("When the same conflict comes back, git puts the earlier resolution in the file (rerere)."),
                          key: "rerere.enabled", defaultOn: model.rerereCache)
                SwitchRow(model: model, question: L("Stage files resolved that way"), help: L("Only while the switch above is on."),
                          key: "rerere.autoUpdate", defaultOn: false)
                // 覚えた解決が違っていたときに、まとめて忘れる（rr-cache を消す。戻せない）。
                if model.rerereCache {
                    HStack {
                        Spacer()
                        Button(L("Forget All Recorded Resolutions…")) {
                            let alert = NSAlert()
                            alert.messageText = L("Forget All Recorded Resolutions?")
                            alert.informativeText = L("git rerere then no longer reuses the resolutions it recorded in this repository.") + sentenceGap + Actions.cantUndo
                            let forget = alert.addButton(withTitle: L("Forget All"))
                            forget.markDestructive()
                            alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\r"
                            let run = { (response: NSApplication.ModalResponse) in
                                if response == .alertFirstButtonReturn { model.perform([["op": "forgetAllResolutions"]]) }
                            }
                            // 窓のシートで聞く（docs/ux.md: アプリ全体を止めない）。
                            if let window = NSApp.keyWindow ?? NSApp.mainWindow {
                                alert.beginSheetModal(for: window, completionHandler: run)
                            } else {
                                run(alert.runModal())
                            }
                        }
                    }
                }
            }
        }
        .settingsForm()
    }
}

private struct WorkingCopyPage: View {
    @Bindable var model: RepositorySettingsModel
    /// 設定の窓（Settings > Git）か。そこでは窓の高さを中身に合わせるので、欄は決まった高さにする。
    @Environment(\.settingsTab) private var settingsTab
    var body: some View {
        // exclude の欄は窓の高さいっぱいに（上の 2 行と見出し・ボタンの分を引いた残り）。設定の窓では、窓に合わせると
        // 欄が縮み、それに窓を合わせるとまた縮むので、決まった高さ。
        GeometryReader { geometry in
        Form {
            Section {
                ChoiceRow(model: model, question: L("Line endings"), help: "", key: "core.autocrlf",
                          options: [("false", L("Keep as committed")), ("true", L("CRLF in the working tree, LF in commits")), ("input", L("LF in commits, no change on checkout"))],
                          defaultValue: "false", isBool: false)
                SwitchRow(model: model, question: L("Track changes to the executable bit"), help: "", key: "core.fileMode", defaultOn: true)
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(model.level == .repository
                         ? L(".git/info/exclude, one pattern per line. Shared patterns go in .gitignore.")
                         : (model.excludesPath as NSString).abbreviatingWithTildeInPath)
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8)
                    TextEditor(text: $model.exclude)
                        .font(.system(.body, design: .monospaced))
                        .scrollContentBackground(.hidden)
                        .frame(height: settingsTab != nil ? 240 : max(160, geometry.size.height - 330))
                    HStack {
                        Spacer()
                        Button(L("Revert")) { model.revertIgnore() }.disabled(!model.ignoreChanged)
                        Button(L("Save")) { model.saveIgnore() }.disabled(!model.ignoreChanged).keyboardShortcut("s")
                    }
                }
                .padding(.vertical, 6)
            } header: {
                Text(model.level == .repository ? L("Ignore in this repository only") : L("Ignore everywhere"))
            }
        }
        .settingsForm()
        }
    }
}

/// リポジトリ自身の設定とフックが動かすプログラムを、動かしてよいか。
private struct ProgramsToggle: View {
    let programs: RepositoryPrograms
    let host: String?
    let onChange: @MainActor @Sendable (Bool) -> Void

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Run the programs this repository sets")).bold()
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            // クロージャーで包む（関数のまま渡すと、Swift 6.3 のコンパイラーが落ちる）。
            Toggle("", isOn: Binding(get: { programs.allowed }, set: { onChange($0) }))
                .labelsHidden().toggleStyle(.switch)
                .accessibilityLabel(L("Run the programs this repository sets"))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.4)))
    }

    private var detail: String {
        let count = L("Its hooks and the programs in .git/config (%ld now).", programs.programs.count)
        let place = host.map { L("Chosen for %@, and not written to the repository.", $0) }
            ?? L("Chosen for this Mac, and not written to the repository.")
        return L("%@ %@", count, place)
    }
}

/// hooks と LFS（docs/ux.md の 4.5）: フックは名前・いつ動くか・有効（実行の許可）・エディタで開く、の表。LFS は
/// git-lfs の有無、`.gitattributes` の追跡パターン（Track Pattern… と Remove）、LFS にあるファイルの数。
private struct HooksLFSPage: View {
    let model: RepositorySettingsModel
    @State private var hookSelection: String?
    @State private var hookText: AttributedString?
    @State private var editors = ExternalEditor.installed
    @State private var patternSelection: String?

    private var editorName: String { ExternalEditor.chosen?.name ?? L("Editor") }

    private var hooksDirectory: String? {
        guard model.host == nil else { return nil }
        let root = RepositoryLocation.path(model.location)
        // 既定は $GIT_COMMON_DIR/hooks（追加した worktree の `.git` はファイルなので、その中ではない）。
        guard let p = model.hooksPath else {
            return (RepositoryList.commonGitDirectory(of: root) as NSString).appendingPathComponent("hooks")
        }
        if p.hasPrefix("/") { return p }
        if p.hasPrefix("~") { return (p as NSString).expandingTildeInPath }
        return (root as NSString).appendingPathComponent(p)
    }

    var body: some View {
        GroupedPage {
        VStack(alignment: .leading, spacing: 8) {
            if let programs = model.programs {
                ProgramsToggle(programs: programs, host: model.host) { model.allowPrograms($0) }
                    .padding(.bottom, 8)
            }
            Text("Hooks").font(.headline)
            if model.hooks.isEmpty {
                Text(model.hooksPath.map { $0.hasPrefix("/") || $0.hasPrefix("~") ? L("core.hooksPath (%@) is outside the working tree, so its contents can’t be shown.", $0) : L("No hooks. .sample files aren’t counted.") } ?? L("No hooks. .sample files aren’t counted."))
                    .foregroundStyle(.secondary)
            } else {
                Table(model.hooks, selection: $hookSelection) {
                    TableColumn(L("Name")) { h in Text(h.name).font(.system(.body, design: .monospaced)) }.width(min: 140, ideal: 170)
                    TableColumn(L("Runs")) { h in Text(HookEntry.when(h.name)).foregroundStyle(.secondary) }
                    TableColumn(L("Enabled")) { h in
                        Toggle("", isOn: Binding(get: { h.enabled }, set: { model.setHookEnabled(h.name, $0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.small)
                            .help(L("The executable bit. git runs only executable hooks."))
                    }
                    .width(60)
                }
                .contextMenu(forSelectionType: String.self) { names in
                    if let name = names.first, hooksDirectory != nil {
                        Button(L("Edit in %@", editorName)) { edit(name) }
                        Menu(L("Edit With")) {
                            ForEach(editors) { app in Button(app.name) { edit(name, with: app) } }
                        }
                        Button(Titles.showInFinder) { reveal(name) }
                        Divider()
                    }
                    Button(L("Create Hook…")) { create() }
                        .disabled(model.hooks.count == HookEntry.allNames.count)
                }
                .frame(height: CGFloat(28 * model.hooks.count + 36))
            }
            HStack {
                Button(L("Create Hook…")) { create() }
                    .disabled(model.hooks.count == HookEntry.allNames.count)
                    .help(L("Puts a #!/bin/sh skeleton in place and makes it executable."))
                Text(L("Location: %@", model.hooksPath.map { "core.hooksPath = \($0)" } ?? ".git/hooks"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
            }
            if let name = hookSelection, model.hooks.contains(where: { $0.name == name }) {
                HStack {
                    Text(name).font(.system(.body, design: .monospaced)).bold()
                    Spacer()
                    if hooksDirectory != nil {
                        Menu {
                            ForEach(editors) { app in Button(L("Edit in %@", app.name)) { edit(name, with: app) } }
                        } label: {
                            Text(L("Edit in %@", editorName))
                        } primaryAction: {
                            edit(name)
                        }
                        .fixedSize()
                    }
                }
                .padding(.top, 8)
                ScrollView {
                    Text(hookText ?? AttributedString())
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(8)
                }
                .frame(height: 220)
                .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.5)))
                .task(id: name) { hookText = await loadScript(name) }
                .onChange(of: model.hooks) { Task { hookText = await loadScript(name) } }
            }

            Text("LFS").font(.headline).padding(.top, 12)
            if model.lfs {
                Text(model.lfsFiles.map { L("Installed. %ld files are in LFS.", $0) } ?? L("Installed (filter.lfs is set)"))
            } else {
                Text(L("Not installed. Install it with brew install git-lfs and git lfs install."))
                    .foregroundStyle(model.lfsPatterns.isEmpty ? Color.secondary : Color.orange)
            }
            if model.lfsPatterns.isEmpty {
                Text(L("No LFS patterns in .gitattributes.")).foregroundStyle(.secondary)
            } else {
                Table(model.lfsPatterns.map { PatternRow(pattern: $0) }, selection: $patternSelection) {
                    TableColumn(L("Pattern")) { r in Text(r.pattern).font(.system(.body, design: .monospaced)) }
                }
                .frame(height: CGFloat(28 * min(model.lfsPatterns.count, 8) + 36))
            }
            HStack {
                Button(L("Track Pattern…")) { track() }.disabled(!model.lfs)
                Button(L("Remove")) { patternSelection.map { model.lfsTrack($0, false) }; patternSelection = nil }
                    .disabled(patternSelection == nil || !model.lfs)
                Spacer()
            }
        }
        }
    }

    private struct PatternRow: Identifiable { let pattern: String; var id: String { pattern } }

    /// フックのスクリプトを読み、構文の色を付ける（言語は 1 行目の `#!` から。差分と同じ色）。
    private func loadScript(_ name: String) async -> AttributedString? {
        guard let text = await model.hookText(name) else { return nil }
        let palette = SyntaxColors.palette
        let spans = await Task.detached(priority: .utility) {
            SyntaxSpans.highlight(path: name, text: text)?.withSpans { Array($0) } ?? []
        }.value
        let result = NSMutableAttributedString(string: text)
        let length = result.length
        for span in spans where Int(span.end) <= length {
            result.addAttribute(
                .foregroundColor, value: palette[Int(span.kind) & 15],
                range: NSRange(location: Int(span.start), length: Int(span.end - span.start)))
        }
        return AttributedString(result)
    }

    private func path(of name: String) -> URL? {
        hooksDirectory.map { URL(fileURLWithPath: ($0 as NSString).appendingPathComponent(name)) }
    }

    /// エディタで開く（手元のリポジトリだけ。`app` がなければ Settings > General で選んだもの）。
    private func edit(_ name: String, with app: ExternalEditor.App? = nil) {
        guard let file = path(of: name) else { return }
        ExternalEditor.open([file], with: app)
    }

    private func reveal(_ name: String) {
        guard let file = path(of: name) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }

    /// まだないフックから 1 つ選んで雛形を置き、エディタで開く。
    private func create() {
        let present = Set(model.hooks.map(\.name))
        let names = HookEntry.allNames.filter { !present.contains($0) }
        guard !names.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = L("Create Hook")
        alert.informativeText = L("Puts a #!/bin/sh skeleton in place and makes it executable.")
        alert.addButton(withTitle: L("Create"))
        alert.addButton(withTitle: L("Cancel"))
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26), pullsDown: false)
        for name in names {
            let when = HookEntry.when(name)
            popup.addItem(withTitle: when.isEmpty ? name : "\(name) — \(when)")
            popup.lastItem?.representedObject = name
        }
        alert.accessoryView = popup
        Task { @MainActor in
            guard await Self.ask(alert) == .alertFirstButtonReturn,
                  let name = popup.selectedItem?.representedObject as? String else { return }
            model.createHook(name) {
                hookSelection = name
                edit(name)
            }
        }
    }

    /// 設定の窓のシートで聞く（窓がなければアプリ全体で）。
    @MainActor
    private static func ask(_ alert: NSAlert) async -> NSApplication.ModalResponse {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return alert.runModal() }
        return await alert.beginSheetModal(for: window)
    }

    private func track() {
        let alert = NSAlert()
        alert.messageText = L("Track Pattern")
        alert.informativeText = L("Files matching the pattern are stored in LFS from now on (git lfs track).")
        let button = alert.addButton(withTitle: L("Track"))
        alert.addButton(withTitle: L("Cancel"))
        let field = NSTextField(string: "")
        field.placeholderString = "*.psd"
        field.frame = NSRect(x: 0, y: 0, width: 300, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        let watching = AlertForm.require([field], for: button)
        Task { @MainActor in
            defer { AlertForm.release(watching) }
            guard await Self.ask(alert) == .alertFirstButtonReturn else { return }
            let pattern = field.stringValue.trimmingCharacters(in: .whitespaces)
            if !pattern.isEmpty { model.lfsTrack(pattern, true) }
        }
    }
}

struct RepositorySettingsView: View {
    let model: RepositorySettingsModel
    @State var page: SettingsPage
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: Binding(get: { Optional(page) }, set: { if let p = $0 { page = p } })) {
                    ForEach(SettingsPage.cases(for: model.level)) { Text($0.title).tag($0) }
                }
                .listStyle(.sidebar)
                if model.level == .repository {
                    // このリポジトリを動かしている git。機械（この Mac か SSH 先）のものなので、変えるのはその機械の設定で
                    // （Settings > Git か、Settings > SSH Hosts のその SSH 先）。
                    Button {
                        if let host = Settings.sshHost(of: model.location) {
                            SettingsWindowController.shared.show(tab: "Git", page: .programs, host: host)
                        } else {
                            SettingsWindowController.shared.show(tab: "Git", page: .programs)
                        }
                    } label: {
                        Text("git \(model.gitVersion ?? "?") · \(model.host ?? L("This Mac"))")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(model.host.map { L("The git on %@ runs this repository. Every repository on that host uses it. See it under that host in Settings > Git.", $0) }
                        ?? L("This Mac’s git runs this repository. Choose it in Settings > Git."))
                    .padding(.horizontal, 14).padding(.top, 8)
                    .padding(.bottom, model.form?.items.isEmpty == false ? 2 : 8)
                    // リポジトリの形（shallow clone・partial clone など）。押すと、それを扱うページへ。
                    if let items = model.form?.items, !items.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(items, id: \.title) { item in
                                Button { page = .fetching } label: {
                                    Text(item.title)
                                        .font(.caption).foregroundStyle(.secondary)
                                        .lineLimit(1).truncationMode(.tail)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .help(item.help)
                            }
                        }
                        .padding(.horizontal, 14).padding(.bottom, 8)
                    }
                }
            }
            .frame(width: 200)
            Divider()
            VStack(spacing: 0) {
                SettingsPageContent(model: model, page: page)
                if let error = model.error, page != .programs || error != model.gitProblem {
                    HStack {
                        Text(error).foregroundStyle(.red).lineLimit(2)
                        Spacer()
                    }
                    .padding([.horizontal, .bottom])
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { model.undo = undoManager }
        .onChange(of: undoManager) { _, now in model.undo = now }
        .onChange(of: page) { model.shownPage = page }
        .onAppear { if let p = model.requestedPage { page = p } }
        .onChange(of: model.pageRequests) { if let p = model.requestedPage { page = p } }
    }

}

/// 設定の 1 ページの中身（リポジトリの設定・Settings > Git・Settings > SSH Hosts で同じ）。
struct SettingsPageContent: View {
    let model: RepositorySettingsModel
    let page: SettingsPage

    var body: some View {
        switch page {
        case .programs: ProgramsPage(model: model)
        case .environment: EnvironmentPage(model: model)
        case .author: AuthorSigningPage(model: model)
        case .commits: CommitsPage(model: model)
        case .operations: OperationsPage(model: model)
        case .branches: BranchesPage(model: model)
        case .workingCopy: WorkingCopyPage(model: model)
        case .fetching: FetchingPage(model: model)
        case .remotes: RemotesTab(model: model)
        case .hooks: HooksLFSPage(model: model)
        case .config: AllSettingsTab(model: model)
        }
    }
}

/// リポジトリの設定の画面（サイドバーの Workspace の Settings）。
final class RepositorySettingsPage: NSHostingController<AnyView> {
    let model: RepositorySettingsModel

    init(repository: Repository, location: String, page: SettingsPage? = nil) {
        model = RepositorySettingsModel(repository: repository, location: location)
        let page = page ?? AppDelegate.option("--settings-page").flatMap(SettingsPage.init) ?? .author
        model.shownPage = page
        super.init(rootView: AnyView(RepositorySettingsView(model: model, page: page)))
    }

    @MainActor required dynamic init?(coder: NSCoder) { fatalError() }

    /// 開くたびに読み直す（端末などで変えたかもしれない。出している間の変化は窓が読み直させる）。
    override func viewWillAppear() {
        super.viewWillAppear()
        model.load()
    }
}

/// `branch.autoSetupMerge` の値ごとに、ブランチを作ったとき上流がどうなるか。
private func autoSetupMergeHelp() -> [String: String] {
    [
        "true": L("A branch made from a remote branch gets it as the upstream, even under another name; one made from a local branch gets none."),
        "simple": L("Only a branch made from a remote branch under the same name gets it as the upstream."),
        "false": L("No upstream is set."),
        "inherit": L("The new branch takes the upstream of the branch it is made from; one made from a remote branch gets none."),
        "always": L("The branch it is made from, local or remote, becomes the upstream."),
    ]
}
