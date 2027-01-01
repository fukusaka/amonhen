import AmonhenKit
import Observation
import SwiftUI
import UIKit

/// リポジトリの設定（サイドバーの Workspace の Settings。macOS の Repository Settings と同じページ・質問・説明）。
/// 読み書きはコアの命令（`configList`・`configSet` など）を裏のスレッドで呼ぶ。書くのはこのリポジトリの段だけ。

/// git の設定の 1 項目と、どこで決まっているか（コアの `configList`）。
struct ConfigEntry: Decodable, Hashable {
    let key: String
    let value: String
    /// `local`・`global`・`system`・`worktree`・`command` など。
    let scope: String
    /// `file:<path>` など。
    let origin: String
}

/// 設定のページ（macOS のこのリポジトリの段と同じ並び）。
enum SettingsPage: String, CaseIterable, Identifiable {
    case author, commits, operations, branches, workingCopy, fetching, remotes, hooks, programs, config
    var id: String { rawValue }

    var title: String {
        switch self {
        case .author: L("Author and Signing")
        case .commits: L("Commits")
        case .operations: L("Operations")
        case .branches: L("Branches")
        case .workingCopy: "Working Copy"
        case .fetching: L("Fetching and Folders")
        case .remotes: L("Remotes")
        case .hooks: "Hooks · LFS"
        case .programs: L("Programs")
        case .config: L("Keys and Values")
        }
    }

    var symbol: String {
        switch self {
        case .author: "person.crop.circle"
        case .commits: "text.alignleft"
        case .operations: "arrow.triangle.pull"
        case .branches: "arrow.triangle.branch"
        case .workingCopy: "square.and.pencil"
        case .fetching: "square.and.arrow.down"
        case .remotes: "network"
        case .hooks: "link"
        case .programs: "hammer"
        case .config: "list.bullet.rectangle"
        }
    }

    /// SSH 先のすべてのリポジトリの段（`--global`）にもあるページ（macOS のマシンの git のページ）。
    static let hostWide: [SettingsPage] = [.author, .commits, .operations, .workingCopy, .programs, .config]

    /// iOS にまだないページ（一覧に出さない）。
    static let available: [SettingsPage] = [.author, .commits, .operations, .branches, .workingCopy, .fetching, .remotes, .hooks, .config]
}

@Observable
final class RepositorySettingsModel {
    @ObservationIgnored let repository: Repository
    /// SSH 先の名前（git の行に出す）。
    let host: String?
    /// SSH 先のすべてのリポジトリの段（`git config --global`）を読み書きする（macOS の SSH Hosts の git のページ）。
    /// このときは `.git/config` の段（local・worktree）を見ない。
    let hostWide: Bool
    /// このモデルが書く段。
    var ownScope: String { hostWide ? "global" : "local" }
    private(set) var entries: [ConfigEntry] = []
    private(set) var gitVersion: String?
    /// rebase で積み重ねたブランチを一緒に動かせるか（git 2.38 から）。
    private(set) var updateRefsSupported = true
    /// `branch.autoSetupMerge` に `inherit`（git 2.35 から）・`simple`（git 2.37 から）を書けるか。
    private(set) var autoSetupMergeInherit = true
    private(set) var autoSetupMergeSimple = true
    /// `rr-cache` があるか（`rerere.enabled` が書かれていなければ、git はこれがあるとき rerere を使う）。
    private(set) var rerereCache = false
    /// リポジトリの形の一言（shallow clone など）と、その説明。
    private(set) var form: [(title: String, help: String)] = []
    /// リポジトリの形そのもの（Fetching and Folders のページ）。
    private(set) var shape: RepositoryShape?
    private(set) var branches: [String] = []
    /// 判定した既定のブランチ（`amonhen.defaultBranch` も効いた後）。
    private(set) var detectedBase: String?
    /// `.git/info/exclude` の中身。
    private(set) var exclude = ""
    /// git が知っている設定の変数の名前。
    private(set) var knownKeys: [String] = []
    private(set) var remotes: [RemoteEntry] = []
    private(set) var hooks: [HookEntry] = []
    /// `core.hooksPath`（なければ `.git/hooks`）。
    private(set) var hooksPath: String?
    /// git-lfs が入っているか（`filter.lfs` があるか）、LFS にあるファイルの数、`.gitattributes` の追跡パターン。
    private(set) var lfs = false
    private(set) var lfsFiles: Int?
    private(set) var lfsPatterns: [String] = []
    /// このリポジトリ専用のコミットのテンプレート: 中身（ファイルがなければ nil）と、`commit.template` に書くパス。
    private(set) var commitTemplate: (text: String?, path: String)?
    /// 署名の形式ごとに集めた鍵（コアが SSH 先で集める）。
    var gatheredKeys: [String: [SigningKey]] = [:]
    private(set) var loaded = false
    var error: String?
    /// 書き込み中（書き込みは 1 つずつ、頼んだ順に）。
    private(set) var writing = 0
    /// 設定を変えた（History などを読み直してもらう）。
    @ObservationIgnored var onChanged: (() -> Void)?
    /// もう一方の段のモデル（このリポジトリと、SSH 先のすべてのリポジトリ）。書いたら、効いている値が変わるので読み直す。
    @ObservationIgnored weak var partner: RepositorySettingsModel?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let queue = DispatchQueue(label: "settings.write", qos: .userInitiated)

    init(repository: Repository, host: String?, hostWide: Bool = false) {
        self.repository = repository
        self.host = host
        self.hostWide = hostWide
    }

    // MARK: 読む

    private struct List: Decodable { let entries: [ConfigEntry] }
    private struct Version: Decodable {
        let version: String?; let updateRefs: Bool?; let rerereCache: Bool?
        let autoSetupMergeInherit: Bool?; let autoSetupMergeSimple: Bool?
    }
    private struct Groups: Decodable { struct Branch: Decodable { let name: String }; let branches: [Branch]?; let base: String? }
    private struct Ignore: Decodable { let exclude: String? }
    private struct Keys: Decodable { let keys: [String] }
    private struct Remotes: Decodable { let remotes: [RemoteEntry] }
    private struct Hooks: Decodable {
        let hooks: [HookEntry]
        let hooksPath: String?
        let lfs: Bool
        let lfsFiles: Int?
        let lfsPatterns: [String]
    }
    private struct Template: Decodable { let text: String?; let path: String }

    func load() {
        generation += 1
        let generation = generation
        let repository = repository
        DispatchQueue.global(qos: .userInitiated).async {
            let list = Result { try repository.info(["op": "configList"], as: List.self) }
            let version = try? repository.info(["op": "gitVersion"], as: Version.self)
            let form = try? repository.info(["op": "repositoryForm"], as: RepositoryShape.self)
            let groups = try? repository.info(["op": "branchGroups"], as: Groups.self)
            let ignore = try? repository.info(["op": "ignoreFiles"], as: Ignore.self)
            let keys = try? repository.info(["op": "configKeys"], as: Keys.self)
            let remotes = try? repository.info(["op": "remotes"], as: Remotes.self)
            let hooks = try? repository.info(["op": "hooksAndLfs"], as: Hooks.self)
            let template = try? repository.info(["op": "commitTemplate"], as: Template.self)
            DispatchQueue.main.async { [self] in
                guard generation == self.generation else { return }
                loaded = true
                switch list {
                case let .success(list):
                    entries = hostWide ? list.entries.filter { $0.scope != "local" && $0.scope != "worktree" } : list.entries
                    error = nil
                case let .failure(failure): error = "\(failure)"
                }
                gitVersion = version?.version
                updateRefsSupported = version?.updateRefs ?? true
                autoSetupMergeInherit = version?.autoSetupMergeInherit ?? true
                autoSetupMergeSimple = version?.autoSetupMergeSimple ?? true
                rerereCache = version?.rerereCache ?? false
                self.form = Self.items(form)
                shape = form
                branches = (groups?.branches ?? []).map(\.name).sorted()
                detectedBase = groups?.base
                exclude = ignore?.exclude ?? ""
                knownKeys = keys?.keys ?? []
                self.remotes = remotes?.remotes ?? []
                self.hooks = hooks?.hooks ?? []
                hooksPath = hooks?.hooksPath
                lfs = hooks?.lfs ?? false
                lfsFiles = hooks?.lfsFiles
                lfsPatterns = hooks?.lfsPatterns ?? []
                commitTemplate = template.map { ($0.text, $0.path) }
            }
        }
    }

    private static func items(_ form: RepositoryShape?) -> [(title: String, help: String)] {
        guard let form else { return [] }
        var items: [(String, String)] = []
        if form.shallow { items.append(("Shallow clone", "Older history isn’t fetched. Fetch more in Fetching and Folders.")) }
        if let partial = form.partial {
            items.append(("Partial clone (\(partial.filter ?? "?"))",
                          L("Contents are fetched from %@ when needed. Fetch all of them in Fetching and Folders.", partial.remote)))
        }
        if let sparse = form.sparse {
            items.append(("Sparse checkout (\(sparse.folders.count) \(sparse.cone ? "folders" : "patterns"))",
                          sparse.folders.joined(separator: "\n")))
        }
        if form.maintenance { items.append(("git maintenance on", "git maintenance runs for this repository in the background.")) }
        return items
    }

    // MARK: 値

    /// 今効いている値（後に出るものほど優先）。どこにもなければ nil（git の既定）。
    func effective(_ key: String) -> ConfigEntry? {
        let k = key.lowercased()
        return entries.last { $0.key.lowercased() == k }
    }

    /// このモデルの段の値（このリポジトリなら `.git/config`、SSH 先のすべてのリポジトリなら `~/.gitconfig`）。
    func local(_ key: String) -> String? {
        let k = key.lowercased()
        return entries.last { $0.key.lowercased() == k && $0.scope == ownScope }?.value
    }

    /// この段に書かなければ効く値。
    func inherited(_ key: String) -> ConfigEntry? {
        let k = key.lowercased()
        return entries.last { $0.key.lowercased() == k && $0.scope != ownScope && $0.scope != "local" && $0.scope != "worktree" }
    }

    /// 設定元の言い方とファイル。どこにも書かれていなければ「git の既定」。
    func origin(of key: String) -> (label: String, file: String?) {
        guard let e = effective(key) else { return (L("git’s default"), nil) }
        let file = e.origin.hasPrefix("file:") ? String(e.origin.dropFirst(5)) : e.origin
        return (scopeLabel(e.scope), file)
    }

    func scopeLabel(_ scope: String) -> String {
        switch scope {
        case "local": L("this repository")
        case "global": host.map { L("all repositories on %@", "\($0)") } ?? L("all repositories")
        case "worktree": L("this worktree")
        case "system": "system-wide"
        default: scope
        }
    }

    // MARK: 書く

    /// 書き換えの Undo・Redo（macOS の設定のページの ⌘Z と同じ。ページの Undo のボタン・⌘Z・3 本指で戻す）。
    @ObservationIgnored let undo = UndoManager()

    /// 1 つのキーの書き換え（前と後の、この段のすべての値。空なら書かれていない）。
    private struct Change {
        let key: String
        let old: [String]
        let new: [String]
        var inverse: Change { Change(key: key, old: new, new: old) }
    }

    /// この段に書かれている `key` の値（いくつもあればすべて）。
    private func localAll(_ key: String) -> [String] {
        let k = key.lowercased()
        return entries.filter { $0.key.lowercased() == k && $0.scope == ownScope }.map(\.value)
    }

    /// このリポジトリの値を書く（nil なら消す。上の値に戻る）。1 つの選択で変える 2 つのキーは順に書く。
    /// すべて書けたら、逆の書き換えを Undo に 1 段として積む（失敗したら積まない）。
    func set(_ writes: [(key: String, value: String?)]) {
        let changes = writes.map { Change(key: $0.key, old: localAll($0.key), new: $0.value.map { [$0] } ?? []) }
            .filter { $0.old != $0.new }
        guard !changes.isEmpty else { return }
        let name = changes.count == 1 ? L("Change %@", "\(changes[0].key)") : "Change Settings"
        run(changes.map(command), failure: "Couldn’t Change the Setting") { [weak self] result in
            guard let self, case .success = result else { return }
            undo.registerUndo(withTarget: self) { m in m.replay(changes.reversed().map(\.inverse), name: name) }
            undo.setActionName(name)
        }
    }

    /// Undo・Redo: 逆の書き換えを書く。その逆はここで積む（Undo の中で積むので Redo になる）。
    private func replay(_ changes: [Change], name: String) {
        undo.registerUndo(withTarget: self) { m in m.replay(changes.reversed().map(\.inverse), name: name) }
        undo.setActionName(name)
        run(changes.map(command), failure: "Couldn’t Change the Setting")
    }

    private func command(_ change: Change) -> [String: Any] {
        var command: [String: Any] = ["op": "configSet", "key": change.key, "value": change.new.last.map { $0 as Any } ?? NSNull()]
        // いくつもの値はすべて書き戻す（最後の値だけにしない）。
        if change.new.count > 1 { command["values"] = change.new }
        if hostWide { command["scope"] = "global" }
        return command
    }

    func set(_ key: String, _ value: String?) { set([(key, value)]) }

    /// local の値を消す（上の値に戻る）。
    func revert(_ keys: [String]) {
        set(keys.filter { local($0) != nil }.map { ($0, nil) })
    }

    /// 命令を順に実行して読み直す。失敗したらそこで止めて、`then` に失敗を渡す。
    func run(_ commands: [[String: Any]], failure: String, then: ((Result<CommandResult?, Error>) -> Void)? = nil) {
        guard !commands.isEmpty, let json = try? commands.map(Repository.json) else { return }
        writing += 1
        let repository = repository
        queue.async {
            let result = Result<CommandResult?, Error> {
                var last: CommandResult?
                for command in json { last = try repository.run(json: command) }
                return last
            }
            DispatchQueue.main.async { [self] in
                writing -= 1
                if case let .failure(failure2) = result { error = "\(failure): \(failure2)" } else { error = nil }
                then?(result)
                load()
                partner?.load()
                onChanged?()
                // SSH 先の段を書いたら、このリポジトリの画面（History など）にも読み直してもらう。
                if hostWide { partner?.onChanged?() }
            }
        }
    }

    /// `.git/info/exclude` を書く（コアは `.gitignore` も一緒に書くので、今の中身を読んでそのまま渡す）。
    func saveExclude(_ text: String) {
        struct Files: Decodable { let gitignore: String? }
        let repository = repository
        writing += 1
        queue.async {
            let result = Result {
                let files = try repository.info(["op": "ignoreFiles"], as: Files.self)
                try repository.run(["op": "saveIgnoreFiles", "gitignore": files.gitignore ?? "", "exclude": text])
            }
            DispatchQueue.main.async { [self] in
                writing -= 1
                if case let .failure(failure) = result { error = L("Couldn’t Save .git/info/exclude: %@", "\(failure)") }
                load()
            }
        }
    }

    /// rerere が覚えた解決をすべて忘れる。忘れた数を `then` に。
    func forgetAllResolutions(then: @escaping (Int) -> Void) {
        struct Count: Decodable { let count: Int? }
        let repository = repository
        writing += 1
        queue.async {
            let result = Result { try repository.info(["op": "forgetAllResolutions"], as: Count.self) }
            DispatchQueue.main.async { [self] in
                writing -= 1
                switch result {
                case let .success(count): then(count.count ?? 0)
                case let .failure(failure): error = L("Couldn’t Forget the Resolutions: %@", "\(failure)")
                }
                load()
            }
        }
    }
}

/// git の真偽値の書き方を true・false にそろえる（それ以外は nil）。
func normalizedBool(_ value: String) -> String? {
    switch value.lowercased() {
    case "true", "yes", "on", "1", "": "true"
    case "false", "no", "off", "0": "false"
    default: nil
    }
}

// MARK: - 画面

/// サイドバーの Settings で真ん中に出す、ページの一覧（上に、このリポジトリを動かす git と、リポジトリの形）。
struct SettingsPagesView: View {
    let model: RepositorySettingsModel
    /// ページを開く（`true` なら SSH 先のすべてのリポジトリの段）。
    let open: (SettingsPage, Bool) -> Void
    /// SSH 先の「接続」のページを開く。
    var openConnection: () -> Void = {}
    /// SSH 先の「環境変数」のページを開く。
    var openEnvironment: () -> Void = {}
    @State private var showingForm: String?

    var body: some View {
        List {
            Section {
                ForEach(SettingsPage.available) { page in
                    Button { open(page, false) } label: {
                        HStack {
                            Label(page.title, systemImage: page.symbol).foregroundStyle(Color.primary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(uiColor: .tertiaryLabel))
                        }
                    }
                }
            } header: {
                VStack(alignment: .leading, spacing: 4) {
                    // git の行: SSH 先のプログラムのページを開く（macOS の git の行と同じ）。
                    Button("git \(model.gitVersion ?? "?") · \(model.host ?? "This Device")") { open(.programs, true) }
                        .buttonStyle(.borderless)
                        .disabled(model.host == nil)
                    ForEach(model.form, id: \.title) { item in
                        Button(item.title) { open(.fetching, false) }.buttonStyle(.borderless)
                    }
                }
                .textCase(nil)
            } footer: {
                if let host = model.host {
                    Text(L("The git on %@ runs this repository. Every repository on that host uses it.", "\(host)"))
                }
            }
            if let host = model.host {
                Section {
                    Button(action: openConnection) {
                        HStack {
                            Label("Connection", systemImage: "antenna.radiowaves.left.and.right").foregroundStyle(Color.primary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(uiColor: .tertiaryLabel))
                        }
                    }
                    Button(action: openEnvironment) {
                        HStack {
                            Label("Environment Variables", systemImage: "terminal").foregroundStyle(Color.primary)
                            Spacer()
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(uiColor: .tertiaryLabel))
                        }
                    }
                    ForEach(SettingsPage.hostWide) { page in
                        Button { open(page, true) } label: {
                            HStack {
                                Label(page.title, systemImage: page.symbol).foregroundStyle(Color.primary)
                                Spacer()
                                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(uiColor: .tertiaryLabel))
                            }
                        }
                    }
                } header: {
                    Text(L("All Repositories on %@", host)).textCase(nil)
                } footer: {
                    Text(L("Written to ~/.gitconfig on %@. A repository’s own settings above win over these.", host))
                }
            }
            if let error = model.error {
                Section { Text(error).foregroundStyle(.red) }
            }
            Section {
                Picker("Fetch automatically", selection: $autoFetch) {
                    Text("Never").tag(0)
                    ForEach(AutoFetch.choices, id: \.self) { Text(L("Every %ld minutes", Int($0))).tag($0) }
                }
                .onChange(of: autoFetch) { NotificationCenter.default.post(name: AutoFetch.changed, object: nil) }
                Toggle(L("Resolve unambiguous conflicts when the merge editor opens"), isOn: $autoMagicMerge)
                Picker("Staging lines", selection: $lineStaging) {
                    Text("Select lines, then use the hunk header").tag(DiffViewController.LineStaging.select.rawValue)
                    Text("Tap the change bar or line numbers").tag(DiffViewController.LineStaging.bar.rawValue)
                }
            } header: {
                Text("This App")
            } footer: {
                Text("Every repository you open in this app fetches at this interval while it’s open. Staging lines is how lines are staged and unstaged in the Working Copy diff; Space and the long press work either way.")
            }
        }
    }

    @AppStorage(AutoFetch.key) private var autoFetch = 0
    @AppStorage(MergeEditorViewController.autoMagicKey) private var autoMagicMerge = true
    @AppStorage(DiffViewController.lineStagingKey) private var lineStaging = DiffViewController.LineStaging.select.rawValue
}

/// アプリの設定の「Fetch automatically」（分。0 なら取らない。macOS の Settings > General と同じ）。
enum AutoFetch {
    static let key = "autoFetchMinutes"
    static let choices = [5, 15, 30, 60]
    static let changed = Notification.Name("autoFetchChanged")
    static var minutes: Int { UserDefaults.standard.integer(forKey: key) }
}

/// 1 つのページ。
struct SettingsPageView: View {
    let model: RepositorySettingsModel
    let page: SettingsPage

    var body: some View {
        Group {
            switch page {
            case .author: AuthorPage(model: model)
            case .operations: OperationsPage(model: model)
            case .branches: BranchesPage(model: model)
            case .workingCopy: WorkingCopyPage(model: model)
            case .config: KeysAndValuesPage(model: model)
            case .remotes: RemotesPage(model: model)
            case .hooks: HooksLFSPage(model: model)
            case .commits: CommitsPage(model: model)
            case .fetching: FetchingPage(model: model)
            case .programs: ProgramsPage(model: model)
            }
        }
        .safeAreaInset(edge: .bottom) {
            if let error = model.error {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.bar)
            }
        }
    }
}

/// 行の共通の形: 欄（質問と値）、その下に設定元・このリポジトリが上書きしている間だけ「↩︎」・ⓘ、説明。
/// ⓘ で、キーと値とファイル、上書きしなければ効く値が吹き出しに出る（macOS の SettingRow と同じ）。
struct SettingRow<Control: View>: View {
    let model: RepositorySettingsModel
    let help: String
    /// この行が読み書きするキー。設定元は先頭のキーのもの。↩︎ はすべての local を消す。
    let keys: [String]
    var describe: (String) -> String = { $0 }
    var disabledReason: String?
    @ViewBuilder let control: () -> Control
    @State private var showingDetails = false

    private var overriding: Bool { keys.contains { model.local($0) != nil } }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            control().disabled(disabledReason != nil || model.writing > 0)
            HStack(spacing: 12) {
                Text(model.origin(of: keys[0]).label)
                Spacer()
                if overriding {
                    Button { model.revert(keys) } label: { Image(systemName: "arrow.uturn.backward") }
                        .accessibilityLabel("Stop overriding here")
                }
                Button { showingDetails = true } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel(L("Where the value comes from"))
                    .popover(isPresented: $showingDetails) {
                        details.presentationCompactAdaptation(.popover)
                    }
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
            if !help.isEmpty {
                Text(help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let disabledReason {
                Text("⚠ " + disabledReason).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(keys, id: \.self) { key in
                VStack(alignment: .leading, spacing: 2) {
                    if let e = model.effective(key) {
                        Text("\(key) = \(e.value)").font(.system(.body, design: .monospaced))
                        let o = model.origin(of: key)
                        Text(o.file.map { "\(o.label) (\($0))" } ?? o.label).foregroundStyle(.secondary)
                    } else {
                        Text(L("%@ is not set", "\(key)")).font(.system(.body, design: .monospaced))
                        Text("git’s default").foregroundStyle(.secondary)
                    }
                    if model.local(key) != nil, let above = model.inherited(key) {
                        Text(L("Without the override here: %@", "\(describe(above.value))")).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .font(.callout)
        .textSelection(.enabled)
        .padding(14)
        .frame(minWidth: 260, alignment: .leading)
    }
}

/// はい／いいえの設定。`defaultOn` は git の既定。
struct SwitchRow: View {
    let model: RepositorySettingsModel
    let question: String
    var help = ""
    let key: String
    let defaultOn: Bool

    var body: some View {
        let value = model.effective(key)?.value
        let on = value.map { normalizedBool($0) == "true" } ?? defaultOn
        SettingRow(model: model, help: help, keys: [key], describe: { normalizedBool($0) == "true" ? L("On") : L("Off") }) {
            Toggle(question, isOn: Binding(get: { on }, set: { model.set(key, $0 ? "true" : "false") }))
        }
    }
}

/// 選ぶ設定。欄には効いている値（なければ git の既定）を出す。
struct ChoiceRow: View {
    let model: RepositorySettingsModel
    let question: String
    var help = ""
    let key: String
    /// 生の値と、その言い方。
    let options: [(value: String, label: String)]
    let defaultValue: String
    /// 真偽値のキー（yes・on なども true として選ぶ）。
    var bool = false
    var disabledReason: String?
    /// 選べない値と、その理由（項目は灰色にし、理由は説明に添える）。
    var unavailable: [(value: String, reason: String)] = []
    /// 値ごとの説明（選んでいる値のものを行の説明に添える）。
    var valueHelp: [String: String] = [:]

    var body: some View {
        let raw = model.effective(key)?.value ?? defaultValue
        let value = bool ? (normalizedBool(raw) ?? raw) : raw.lowercased()
        let known = options.contains { $0.value == value }
        SettingRow(model: model, help: ([help, valueHelp[value] ?? ""] + unavailable.map(\.reason)).filter { !$0.isEmpty }.joined(separator: " "), keys: [key],
                   describe: { v in options.first { $0.value == (bool ? normalizedBool(v) ?? v : v.lowercased()) }?.label ?? v },
                   disabledReason: disabledReason) {
            Picker(question, selection: Binding(get: { value }, set: { model.set(key, $0) })) {
                ForEach(options, id: \.value) { option in
                    Text(option.label).tag(option.value)
                        .selectionDisabled(unavailable.contains { $0.value == option.value })
                }
                if !known { Text(raw).tag(value) }
            }
            .pickerStyle(.menu)
        }
    }
}

/// 文字の設定。Return か欄から離れたときに書く。空にすると上書きを消す。
struct TextRow: View {
    let model: RepositorySettingsModel
    let question: String
    var help = ""
    let key: String
    var placeholder = ""
    var keyboard: UIKeyboardType = .default
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        SettingRow(model: model, help: help, keys: [key]) {
            LabeledContent(question) {
                TextField(placeholder.isEmpty ? question : placeholder, text: $text)
                    .keyboardType(keyboard)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focused)
                    .onSubmit(commit)
            }
        }
        .onAppear { text = model.effective(key)?.value ?? "" }
        .onChange(of: model.effective(key)?.value) { _, new in if !focused { text = new ?? "" } }
        .onChange(of: focused) { _, now in if !now { commit() } }
    }

    private func commit() {
        let value = text.trimmingCharacters(in: .whitespaces)
        guard value != (model.effective(key)?.value ?? "") else { return }
        model.set(key, value.isEmpty ? nil : value)
    }
}

// MARK: - ページ

private struct AuthorPage: View {
    let model: RepositorySettingsModel
    var body: some View {
        Form {
            Section(L("Author")) {
                TextRow(model: model, question: L("Name"), key: "user.name")
                TextRow(model: model, question: L("Email"), key: "user.email", keyboard: .emailAddress)
            }
            Section(L("Signing")) {
                SigningRow(model: model)
                SigningKeyRow(model: model)
                PathRow(model: model, question: L("Allowed signers"), help: L("Public keys trusted to verify SSH signatures."),
                        key: "gpg.ssh.allowedSignersFile", prompt: "~/.ssh/allowed_signers")
            }
            Section("mailmap") {
                SwitchRow(model: model, question: L("Use the mailmap"),
                          help: "History, the details, File History and search show people by the mailmap’s names and emails, as git log does. Blame always does.",
                          key: "log.mailmap", defaultOn: true)
                PathRow(model: model, question: L("Mailmap file"), help: L("Read after the repository’s .mailmap."),
                        key: "mailmap.file", prompt: "~/.mailmap")
            }
        }
        .task { for f in SigningRow.formats { model.loadSigningKeys(f) } }
    }
}

private struct OperationsPage: View {
    let model: RepositorySettingsModel
    @State private var confirmingForget = false
    @State private var forgot: Int?

    private enum Pull: String, CaseIterable { case merge, rebase, ffOnly }

    private var pull: Pull {
        if model.effective("pull.ff")?.value.lowercased() == "only" { return .ffOnly }
        let r = model.effective("pull.rebase")?.value.lowercased()
        if let r, ["true", "yes", "on", "1", "merges", "interactive"].contains(r) { return .rebase }
        return .merge
    }

    /// 取り込み方を選んだときに書く値（fast-forward だけなら pull.ff=only。pull.rebase=true が残っているとどちらが
    /// 勝つかが git の版で変わるので false も書く）。それ以外は pull.ff の only を消してから pull.rebase。
    private func writes(_ method: Pull) -> [(key: String, value: String?)] {
        var writes: [(key: String, value: String?)] = []
        if model.local("pull.ff")?.lowercased() == "only" { writes.append(("pull.ff", nil)) }
        switch method {
        case .merge: writes.append(("pull.rebase", "false"))
        case .rebase: writes.append(("pull.rebase", "true"))
        case .ffOnly: writes = [("pull.rebase", "false"), ("pull.ff", "only")]
        }
        return writes
    }

    var body: some View {
        let deciding = pull == .ffOnly ? "pull.ff" : "pull.rebase"
        let version = "\(model.gitVersion ?? "?")\(model.host.map { " (\($0))" } ?? "")"
        Form {
            Section("Branch") {
                ChoiceRow(model: model, question: L("Upstream of a new branch"),
                          help: L("Whether and which upstream git sets when you create a branch (branch.autoSetupMerge)."),
                          key: "branch.autoSetupMerge",
                          options: ["true", "simple", "false", "inherit", "always"].map { ($0, $0) }, defaultValue: "true",
                          unavailable: (model.autoSetupMergeSimple ? [] : [("simple", L("simple needs git 2.37 or later; this git is %@.", version))])
                              + (model.autoSetupMergeInherit ? [] : [("inherit", L("inherit needs git 2.35 or later; this git is %@.", version))]),
                          valueHelp: autoSetupMergeHelp())
            }
            Section("Pull") {
                SettingRow(model: model, help: "", keys: [deciding, deciding == "pull.ff" ? "pull.rebase" : "pull.ff"]) {
                    Picker("When pulling, how are the changes brought in?",
                           selection: Binding(get: { pull }, set: { model.set(writes($0)) })) {
                        Text("Merge").tag(Pull.merge)
                        Text("Rebase").tag(Pull.rebase)
                        Text("Fast-forward").tag(Pull.ffOnly)
                    }
                    .pickerStyle(.menu)
                }
            }
            Section("Fetch") {
                SwitchRow(model: model, question: L("Remove remote-tracking branches deleted on the remote"), key: "fetch.prune", defaultOn: false)
            }
            Section(L("Rebase")) {
                SwitchRow(model: model, question: L("Stash changes before rebasing"), help: L("History edits always stash, whatever this says."),
                          key: "rebase.autoStash", defaultOn: false)
                ChoiceRow(model: model, question: L("Move stacked branches along when rebasing or editing History"),
                          help: L("Branches whose tips are among the rewritten commits. Undo puts them back."),
                          key: "rebase.updateRefs", options: [("false", L("Leave them")), ("true", L("Move them along"))],
                          defaultValue: "false", bool: true,
                          disabledReason: model.updateRefsSupported ? nil
                              : "Needs git 2.38 or later. This repository’s git is \(model.gitVersion ?? "?")\(model.host.map { " (\($0))" } ?? "").")
            }
            Section(L("Merge")) {
                ChoiceRow(model: model, question: L("How conflicts are written in files"),
                          help: L("With the base (diff3, zdiff3), the merge editor resolves one-sided conflicts by itself."),
                          key: "merge.conflictStyle",
                          options: [("merge", L("Both sides")), ("diff3", L("Both sides and the common base")), ("zdiff3", L("Both sides and the base, shortened"))],
                          defaultValue: "merge")
                SwitchRow(model: model, question: L("Reuse how conflicts were resolved before"),
                          help: L("When the same conflict comes back, git puts the earlier resolution in the file (rerere)."),
                          key: "rerere.enabled", defaultOn: !model.hostWide && model.rerereCache)
                SwitchRow(model: model, question: L("Stage files resolved that way"), help: L("Only while the switch above is on."),
                          key: "rerere.autoUpdate", defaultOn: false)
                if !model.hostWide { forgetAll }
            }
        }
    }

    /// 覚えた解決を忘れる（このリポジトリの `.git/rr-cache`）。
    private var forgetAll: some View {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(model.rerereCache ? "Resolutions remembered" : "No resolutions remembered")
                        Spacer()
                        if model.rerereCache {
                            Button("Forget All…") { confirmingForget = true }.buttonStyle(.borderless)
                        }
                    }
                    Text("Forget All makes git forget every resolution it remembered (.git/rr-cache). Undo can’t bring them back.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .confirmationDialog("Forget every remembered conflict resolution?", isPresented: $confirmingForget, titleVisibility: .visible) {
                    Button(L("Forget All"), role: .destructive) { model.forgetAllResolutions { forgot = $0 } }
                } message: {
                    Text("git forgets the resolutions in .git/rr-cache. Undo can’t bring them back.")
                }
                .alert(forgot.map { "Forgot \($0) resolution\($0 == 1 ? "" : "s")" } ?? "", isPresented: Binding(get: { forgot != nil }, set: { if !$0 { forgot = nil } })) {
                    Button("OK") {}
                }
    }
}

private struct BranchesPage: View {
    let model: RepositorySettingsModel
    private let key = "amonhen.defaultBranch"

    var body: some View {
        let chosen = model.local(key)
        Form {
            Section(L("Default branch")) {
                SettingRow(model: model,
                           help: L("Branches measures the others against it. Detected from origin/HEAD, main or master; choose one when there is none."),
                           keys: [key],
                           disabledReason: nil) {
                    Picker("Default branch", selection: Binding(get: { chosen ?? "" }, set: { model.set(key, $0.isEmpty ? nil : $0) })) {
                        Text(chosen == nil ? (model.detectedBase.map { L("Detected (%@)", "\($0)") } ?? L("Detected (none)")) : "Detected").tag("")
                        ForEach(model.branches, id: \.self) { Text($0).tag($0) }
                        if let chosen, !model.branches.contains(chosen) { Text(chosen).tag(chosen) }
                    }
                    .pickerStyle(.menu)
                }
                if let chosen, model.loaded, !model.branches.contains(chosen) {
                    Text("⚠ " + L("There is no branch named %@, so the detected branch is used.", chosen)).font(.caption).foregroundStyle(.orange)
                }
            }
        }
    }
}

private struct WorkingCopyPage: View {
    let model: RepositorySettingsModel
    @State private var draft: String?

    var body: some View {
        Form {
            Section(L("Files")) {
                ChoiceRow(model: model, question: L("Line endings"), key: "core.autocrlf",
                          options: [("false", L("Keep as committed")), ("true", L("CRLF in the working tree, LF in commits")), ("input", L("LF in commits, no change on checkout"))],
                          defaultValue: "false")
                SwitchRow(model: model, question: L("Track changes to the executable bit"), key: "core.fileMode", defaultOn: true)
            }
            if !model.hostWide { exclude }
        }
    }

    /// このリポジトリだけで無視するもの（`.git/info/exclude`）。
    private var exclude: some View {
            Section {
                TextEditor(text: Binding(get: { draft ?? model.exclude }, set: { draft = $0 }))
                    .font(.system(.footnote, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .frame(minHeight: 180)
                HStack {
                    Button("Revert") { draft = nil }.disabled(draft == nil || draft == model.exclude)
                    Spacer()
                    Button(L("Save")) {
                        if let draft { model.saveExclude(draft) }
                        draft = nil
                    }
                    .disabled(draft == nil || draft == model.exclude || model.writing > 0)
                }
                .buttonStyle(.borderless)
            } header: {
                Text("Ignore in this repository only")
            } footer: {
                Text(".git/info/exclude, one pattern per line. Shared patterns go in .gitignore.")
            }
    }
}

/// Keys and Values（macOS の git の設定の表）。Basic はページ群が尋ねるキー（設定してあってもなくても）、Customized は
/// このリポジトリ（と worktree）で決めているキー、All は git が読むキーすべて。行は効いている値と設定元（macOS の
/// Combined）か、段ごとの値（macOS の Levels。表の列の代わりに段ごとの行で、効いている値は太字）。押すとこのリポジトリの
/// 値を書き、スワイプでこのリポジトリの値を消す。組はキーの最初の部分。
private struct KeysAndValuesPage: View {
    let model: RepositorySettingsModel
    @AppStorage("settings.config.mode") private var mode = "customized"
    /// 値の出し方: combined（効いている値と設定元）か levels（段ごと）。macOS と同じく初めは Levels。
    @AppStorage("settings.config.columns") private var columns = "levels"
    @State private var filter = ""
    @State private var editing: String?
    @State private var adding = false
    @State private var newKey = ""
    @State private var newValue = ""

    private static let basicKeys = [
        "user.name", "user.email", "commit.gpgsign", "gpg.format", "user.signingkey", "gpg.ssh.allowedsignersfile",
        "commit.template", "amonhen.defaultbranch", "branch.autosetupmerge", "pull.rebase", "pull.ff", "fetch.prune", "rebase.autostash",
        "rebase.updaterefs", "merge.conflictstyle", "rerere.enabled", "rerere.autoupdate", "core.autocrlf", "core.filemode",
        "log.mailmap", "mailmap.file",
    ]

    private struct Row: Identifiable {
        let key: String
        /// 効いている値（複数あれば改行で）と、その段。設定されていなければ空。
        let value: String
        let scope: String
        let local: Bool
        /// 段ごとの値（system・global・local・worktree の順。複数あれば改行で）。
        var levels: [(scope: String, value: String)] = []
        var id: String { key.lowercased() }
        var group: String { String(key.split(separator: ".").first ?? "") }
    }

    private var rows: [Row] {
        var byKey: [String: (key: String, scope: String, values: [String], local: Bool)] = [:]
        var levels: [String: [(scope: String, value: String)]] = [:]
        var order: [String] = []
        let canonical = Dictionary(model.knownKeys.map { ($0.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        for e in model.entries {
            let k = e.key.lowercased()
            if byKey[k] == nil { order.append(k); byKey[k] = (canonical[k] ?? e.key, e.scope, [], false) }
            // 効いている段は最後のもの。その段の値をすべて並べる。
            if byKey[k]!.scope != e.scope { byKey[k]!.values = [] }
            byKey[k]!.scope = e.scope
            byKey[k]!.values.append(e.value)
            if e.scope == model.ownScope || (!model.hostWide && e.scope == "worktree") { byKey[k]!.local = true }
            if let last = levels[k]?.last, last.scope == e.scope {
                levels[k]![levels[k]!.count - 1].value += "\n" + e.value
            } else {
                levels[k, default: []].append((e.scope, e.value))
            }
        }
        func blank(_ k: String) -> Row { Row(key: canonical[k] ?? k, value: "", scope: "", local: false) }
        func row(_ k: String) -> Row? {
            byKey[k].map { Row(key: $0.key, value: $0.values.joined(separator: "\n"), scope: $0.scope, local: $0.local, levels: levels[k] ?? []) }
        }
        var rows: [Row]
        switch mode {
        case "basic": rows = Self.basicKeys.map { row($0) ?? blank($0) }
        case "all":
            rows = order.compactMap(row)
            let present = Set(order)
            rows += model.knownKeys.map { $0.lowercased() }.filter { !present.contains($0) }.map(blank)
        default: rows = order.compactMap(row).filter(\.local)
        }
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        if !f.isEmpty { rows = rows.filter { $0.key.lowercased().contains(f) || $0.value.lowercased().contains(f) } }
        return rows.sorted { $0.key.lowercased() < $1.key.lowercased() }
    }

    var body: some View {
        let rows = rows
        let groups = Dictionary(grouping: rows, by: \.group).sorted { $0.key.lowercased() < $1.key.lowercased() }
        List {
            Picker("Keys", selection: $mode) {
                Text("Basic").tag("basic")
                Text("Customized").tag("customized")
                Text("All").tag("all")
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            Picker("Values", selection: $columns) {
                Text("Combined").tag("combined")
                Text("Levels").tag("levels")
            }
            .pickerStyle(.segmented)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            ForEach(groups, id: \.key) { group in
                Section(group.key) {
                    ForEach(group.value) { row in
                        Button { editing = row.key; newValue = model.local(row.key) ?? "" } label: { cell(row) }
                            .foregroundStyle(Color.primary)
                            .swipeActions {
                                if model.local(row.key) != nil {
                                    Button(L("Remove"), role: .destructive) { model.set(row.key, nil) }
                                }
                            }
                    }
                }
            }
            if rows.isEmpty {
                Text(mode == "customized" ? L("Nothing is set in %@.", place) : L("No keys.")).foregroundStyle(.secondary)
            }
        }
        .searchable(text: $filter, prompt: L("Search by key or value"))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { newKey = ""; newValue = ""; adding = true } label: { Image(systemName: "plus") }
                    .accessibilityLabel(L("Add a key to %@", place))
            }
        }
        .alert(editing ?? "", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField(L("Value in %@", place), text: $newValue)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Set")) { if let editing { model.set(editing, newValue.isEmpty ? nil : newValue) } }
        } message: {
            Text(L("Leave it empty to remove it from %@.", place))
        }
        .alert("Add a Key", isPresented: $adding) {
            TextField("Key (section.name)", text: $newKey)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Value", text: $newValue)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Add")) {
                let key = newKey.trimmingCharacters(in: .whitespaces)
                if !key.isEmpty { model.set(key, newValue) }
            }
        } message: {
            Text(model.hostWide ? "Written to ~/.gitconfig on \(model.host ?? "the host")." : "Written to this repository’s .git/config.")
        }
    }

    /// 書く段の言い方。
    private var place: String { model.hostWide ? model.scopeLabel("global") : L("this repository") }

    private func cell(_ row: Row) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(row.key.split(separator: ".").dropFirst().joined(separator: "."))
                .font(.system(.body, design: .monospaced).weight(.semibold))
            if row.scope.isEmpty {
                Text("git’s default").font(.caption).foregroundStyle(.secondary)
            } else if columns == "levels" {
                // 段ごとに「段: 値」。効いている段（最後の段）の値は太字。
                ForEach(Array(row.levels.enumerated()), id: \.offset) { item in
                    let effective = item.element.scope == row.scope
                    (Text(model.scopeLabel(item.element.scope) + ": ").font(.caption).foregroundStyle(.secondary)
                        + Text(item.element.value.isEmpty ? L("(empty)") : item.element.value)
                        .font(.system(.callout, design: .monospaced).weight(effective ? .bold : .regular))
                        .foregroundStyle(effective ? .primary : .secondary))
                }
            } else {
                Text(row.value.isEmpty ? L("(empty)") : row.value)
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(row.value.isEmpty ? .secondary : .primary)
                Text(model.scopeLabel(row.scope)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// サイドバーの Settings で真ん中に出す画面（ページの一覧）。ページは右の列に出す。
final class RepositorySettingsViewController: UIHostingController<SettingsPagesView> {
    let model: RepositorySettingsModel
    /// SSH 先のすべてのリポジトリの段（`--global`）のページのモデル。
    let hostModel: RepositorySettingsModel?
    /// ページを開く（右の列に出してもらう）。
    var onOpen: ((UIViewController) -> Void)?

    init(repository: Repository, host: String?, location: String? = nil) {
        let model = RepositorySettingsModel(repository: repository, host: host)
        self.model = model
        hostModel = host.map { RepositorySettingsModel(repository: repository, host: $0, hostWide: true) }
        var open: (SettingsPage, Bool) -> Void = { _, _ in }
        super.init(rootView: SettingsPagesView(model: model, open: { open($0, $1) }))
        open = { [weak self] page, hostWide in self.map { $0.onOpen?($0.page(page, hostWide: hostWide)) } }
        rootView = SettingsPagesView(model: model, open: open, openConnection: { [weak self] in
            guard let self, let location, let host else { return }
            let page = UIHostingController(rootView: HostConnectionView(location: location, repository: repository))
            page.title = L("Connection")
            page.navigationItem.prompt = host
            self.onOpen?(page)
        }, openEnvironment: { [weak self] in
            guard let self, let location, let host else { return }
            let page = HostEnvironmentView.controller(location: location, repository: repository)
            page.navigationItem.prompt = host
            self.onOpen?(page)
        })
        title = L("Settings")
        model.partner = hostModel
        hostModel?.partner = model
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) { fatalError() }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        model.load()
        hostModel?.load()
    }

    /// `page` の画面。`hostWide` なら SSH 先のすべてのリポジトリの段。
    func page(_ page: SettingsPage, hostWide: Bool = false) -> UIViewController {
        let target = hostWide ? hostModel ?? model : model
        let controller = SettingsPageController(model: target, rootView: SettingsPageView(model: target, page: page))
        controller.title = page.title
        if hostWide, let host = target.host { controller.navigationItem.prompt = L("All Repositories on %@", host) }
        return controller
    }
}

typealias SettingsPageController = UndoPageController<SettingsPageView>

extension UndoPageController where Content == SettingsPageView {
    convenience init(model: RepositorySettingsModel, rootView: SettingsPageView) {
        self.init(undo: model.undo, rootView: rootView)
    }
}

/// 設定のページ。書き換えを戻す Undo のボタン（長押しで Redo）を置き、⌘Z・3 本指もページの Undo に向ける
/// （macOS の設定のページの ⌘Z・⇧⌘Z と同じ）。
final class UndoPageController<Content: View>: UIHostingController<Content> {
    private let undo: UndoManager

    init(undo: UndoManager, rootView: Content) {
        self.undo = undo
        super.init(rootView: rootView)
        for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup, .NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
            NotificationCenter.default.addObserver(self, selector: #selector(undoChanged), name: name, object: undo)
        }
        layoutUndo()
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder: NSCoder) { fatalError() }

    override var undoManager: UndoManager? { undo }
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    @objc private func undoChanged() { layoutUndo() }

    private func layoutUndo() {
        let undo = undo
        let button = UIBarButtonItem(title: L("Undo"), image: UIImage(systemName: "arrow.uturn.backward"), primaryAction: UIAction { _ in
            if undo.canUndo { undo.undo() }
        }, menu: UIMenu(children: [UIAction(title: undo.canRedo ? undo.redoMenuItemTitle : L("Redo"), image: UIImage(systemName: "arrow.uturn.forward"),
                                            attributes: undo.canRedo ? [] : .disabled) { _ in undo.redo() }]))
        button.accessibilityLabel = undo.canUndo ? undo.undoMenuItemTitle : L("Undo")
        button.isEnabled = undo.canUndo || undo.canRedo
        navigationItem.rightBarButtonItems = [button]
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
