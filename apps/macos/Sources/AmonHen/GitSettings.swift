import AmonhenKit
import AppKit
import SwiftUI

/// Settings > Git: 機械ごとの git の設定（docs/ux.md の 3 章「Git」）。3 列: 左に機械の一覧（先頭に「ローカル」、
/// その下に SSH 先。＋／−は SSH 先だけ）、真ん中に選んだ機械のページ（SSH 先は接続と、どちらもそこにあるすべての
/// リポジトリに効く git の設定のページ）、右にその中身。ローカルの git のページは `git config --global`、SSH 先のものは
/// SSH 先でリポジトリなしに動かしたエンジン（`ssh://host`）を通して SSH 先の `--global` を読み書きする。
struct GitSettings: View {
    @Bindable var model: SettingsModel
    @State private var hosts: [String] = []
    /// 選んでいる機械（`GitSettings.local` か SSH 先の名前）。
    @State private var selected: String? = GitSettings.local
    /// ローカルの git の設定のモデル（初めて出すときに作る）と、作れなかったわけ。
    @State private var local: RepositorySettingsModel?
    @State private var localError: String?
    @State private var page: HostPage = .connection
    @State private var sessions: [String: HostSession] = [:]
    @State private var appliedOption = false
    @Environment(\.undoManager) private var undoManager
    /// Places やリポジトリの設定から開くときに選ぶ機械（`local` か SSH 先）と、あればページ。
    static var pendingHost: (host: String, page: SettingsPage?)?
    static let showHost = Notification.Name("GitSettings.showHost")
    /// 一覧の「ローカル」の印（SSH 先の名前には `/`・空白・NUL が入らないので、かぶらない）。
    static let local = "\u{0}local"

    enum HostPage: Hashable {
        case connection
        case git(SettingsPage)
        /// ローカルだけ: この Mac とペアリングした iPhone・iPad。
        case devices
    }

    var body: some View {
        HStack(spacing: 0) {
            hostList.frame(width: 150)
            Divider()
            pageList.frame(width: 170)
            Divider()
            content.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: Self.showHost)) { _ in reload() }
        .onChange(of: selected) { _, host in
            if host == Self.local {
                // ローカルには接続のページがない。
                if page == .connection { page = .git(.author) }
                openLocal()
            } else if let host {
                // iPhone・iPad のページはローカルだけ。
                if page == .devices { page = .connection }
                session(for: host)
            }
        }
    }

    /// ローカルの git の設定のモデルを作る（作ってあれば読み直す）。
    private func openLocal() {
        if let local { local.load(); return }
        Task {
            switch await LocalGitSettings.open() {
            case .success(let model): local = model
            case .failure(let e): localError = "\(e)"
            }
        }
    }

    /// Amon Hen が知っている SSH 先: Places にあるもの（リポジトリかスキャンするフォルダ）と、＋ で加えたもの。
    static func knownHosts() -> [String] {
        let fromPlaces = Bookmarks.shared.allLocations.compactMap(Settings.sshHost(of:))
            + Bookmarks.shared.data.scanRoots.compactMap { Settings.sshHost(of: $0.path) }
        return Set(Settings.sshHosts + fromPlaces).sorted { $0.lowercased() < $1.lowercased() }
    }

    private func reload() {
        hosts = Self.knownHosts()
        // --settings-page NAME で、最初に出すページ（見た目の確認用。Settings > Git と同じ名前）。
        if !appliedOption, let p = AppDelegate.option("--settings-page").flatMap(SettingsPage.init) {
            appliedOption = true
            page = .git(p)
        }
        if let pending = Self.pendingHost {
            Self.pendingHost = nil
            if pending.host != Self.local, !hosts.contains(pending.host) {
                Settings.sshHosts.append(pending.host)
                hosts = Self.knownHosts()
            }
            selected = pending.host
            page = pending.page.map { .git($0) } ?? (pending.host == Self.local ? .git(.author) : .connection)
        } else if selected == nil || (selected != Self.local && !hosts.contains(selected!)) {
            selected = Self.local
        }
        if selected == Self.local {
            if page == .connection { page = .git(.author) }
            openLocal()
        } else if let selected {
            session(for: selected)
        }
    }

    /// その SSH 先につなぐ（初めて選んだとき）。
    private func session(for host: String) {
        guard sessions[host] == nil else { return }
        let session = HostSession(host: host)
        sessions[host] = session
        session.connect()
    }

    // MARK: - 左: SSH 先

    private var hostList: some View {
        VStack(spacing: 0) {
            List(selection: $selected) {
                Text(L("Local")).tag(Self.local)
                ForEach(hosts, id: \.self) { host in
                    let unreachable = if case .failed = sessions[host]?.state { true } else { false }
                    // 幅が狭いので、つながらないことは名前の下に小さく。
                    VStack(alignment: .leading, spacing: 1) {
                        Text(host).lineLimit(1).truncationMode(.middle)
                        if unreachable {
                            Text(L("unreachable")).font(.caption)
                        }
                    }
                    .foregroundStyle(unreachable ? .secondary : .primary)
                    .tag(host)
                }
            }
            .listStyle(.sidebar)
            HStack(spacing: 2) {
                Button { addHost() } label: { Image(systemName: "plus") }
                    .help(L("Add an SSH host"))
                Button { removeSelected() } label: { Image(systemName: "minus") }
                    .disabled(selected == nil || selected == Self.local)
                    .help(L("Forget this host"))
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 10).padding(.vertical, 6)
        }
    }

    /// 名前を聞いて SSH 先を加える（候補は ~/.ssh/config と known_hosts のもの）。
    private func addHost() {
        let alert = NSAlert()
        alert.messageText = L("Add an SSH host")
        alert.informativeText = L("Write it as ssh knows it: user@host:port, or a name in ~/.ssh/config.")
        let box = NSComboBox(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        box.addItems(withObjectValues: SSHHosts.candidates().filter { !hosts.contains($0) })
        box.numberOfVisibleItems = 12
        box.completes = true
        alert.accessoryView = box
        alert.window.initialFirstResponder = box
        let watching = AlertForm.require([box], for: alert.addButton(withTitle: L("Add")))
        alert.addButton(withTitle: L("Cancel"))
        // 設定の窓のシートで聞く（docs/ux.md: アプリ全体を止めない）。
        guard let window = NSApp.keyWindow else {
            let response = alert.runModal()
            AlertForm.release(watching)
            return added(response, box)
        }
        alert.beginSheetModal(for: window) {
            AlertForm.release(watching)
            added($0, box)
        }
    }

    private func added(_ response: NSApplication.ModalResponse, _ box: NSComboBox) {
        guard response == .alertFirstButtonReturn else { return }
        let host = box.stringValue.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !host.contains(where: { $0 == "/" || $0.isWhitespace }) else { return }
        if !Settings.sshHosts.contains(host) { Settings.sshHosts.append(host) }
        hosts = Self.knownHosts()
        selected = host
        page = .connection
    }

    /// 選んだ SSH 先を忘れる。リポジトリやスキャンするフォルダがあれば、Places から外すのと同じ確認をして同じように外す。
    private func removeSelected() {
        guard let host = selected, host != Self.local else { return }
        let paths = Bookmarks.shared.allLocations.filter { Settings.sshHost(of: $0) == host }
        let roots = Bookmarks.shared.data.scanRoots.map(\.path).filter { Settings.sshHost(of: $0) == host }
        Task { @MainActor in
            if !paths.isEmpty || !roots.isEmpty {
                guard await SSHConnectionSheet.confirmRemove(
                    host: host, repositories: paths.count, folders: roots.count, in: NSApp.keyWindow ?? NSApp.mainWindow)
                else { return }
                for path in paths {
                    RepositoryList.remove(path)
                    Bookmarks.shared.remove(path)
                }
                for root in roots { Bookmarks.shared.removeScanRoot(root) }
            }
            Settings.sshHosts.removeAll { $0 == host }
            sessions[host] = nil
            selected = Self.local
            reload()
        }
    }

    // MARK: - 真ん中: ページ

    private var pageList: some View {
        VStack(spacing: 0) {
            List(selection: Binding(get: { Optional(page) }, set: { if let p = $0 { page = p } })) {
                if selected != Self.local { Text(L("Connection")).tag(HostPage.connection) }
                ForEach(SettingsPage.cases(for: .allRepositories)) { Text($0.title).tag(HostPage.git($0)) }
                if selected == Self.local { Text(L("iPhone & iPad")).tag(HostPage.devices) }
            }
            .listStyle(.sidebar)
            .settingsList()
            .disabled(selected == nil)
            if selected == Self.local {
                Text("git \(local?.gitVersion ?? "?") · \(L("Local"))")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 8)
            } else if let selected {
                Text("git \(sessions[selected]?.model?.gitVersion ?? "?") · \(selected)")
                    .font(.caption).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 8)
            }
        }
    }

    // MARK: - 右: 中身

    /// ローカルの git の設定のページ（`git config --global`）。
    @ViewBuilder private var localContent: some View {
        if let local, case let .git(gitPage) = page {
            VStack(spacing: 0) {
                SettingsPageContent(model: local, page: gitPage)
                if let error = local.error, gitPage != .programs || error != local.gitProblem {
                    HStack {
                        Text(error).foregroundStyle(.red).lineLimit(2)
                        Spacer()
                    }
                    .padding([.horizontal, .bottom])
                }
            }
            .task(id: ObjectIdentifier(local)) { local.undo = undoManager }
            .onChange(of: undoManager) { _, now in local.undo = now }
        } else if let localError {
            Text(localError).foregroundStyle(.red).padding()
        } else {
            ProgressView().padding()
        }
    }

    @ViewBuilder private var content: some View {
        if selected == Self.local, page == .devices {
            PairedDevicesPage()
        } else if selected == Self.local {
            localContent
        } else if let selected, let session = sessions[selected] {
            switch page {
            case .connection, .devices:
                ConnectionPage(session: session)
            case let .git(gitPage):
                switch session.state {
                case let .connected(model):
                    VStack(spacing: 0) {
                        // 環境変数は ~/.gitconfig の設定ではない（ページの中で、何の環境かを書く）。
                        if gitPage != .environment {
                            Text(L("Applies to every repository on %@ (its ~/.gitconfig). git in a terminal there follows these too.", selected))
                                .font(.caption).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 20).padding(.top, 10)
                        }
                        // 環境変数は、この Mac のものではなく SSH 先のエンジンのもの。
                        if gitPage == .environment {
                            HostEnvironmentPage(host: selected, model: model)
                        } else {
                            SettingsPageContent(model: model, page: gitPage)
                        }
                        if let error = model.error, gitPage != .programs || error != model.gitProblem {
                            HStack {
                                Text(error).foregroundStyle(.red).lineLimit(2)
                                Spacer()
                            }
                            .padding([.horizontal, .bottom])
                        }
                    }
                    // ほかの設定のページと同じく ⌘Z で戻せるように（SSH 先ごとにモデルが違う）。
                    .task(id: ObjectIdentifier(model)) { model.undo = undoManager }
                    .onChange(of: undoManager) { _, now in model.undo = now }
                case .connecting:
                    ProgressView(L("Connecting to %@…", selected)).padding()
                case let .failed(reason):
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("Couldn’t connect to %@", selected))
                        Text(reason).foregroundStyle(.red).textSelection(.enabled)
                        Button(L("Check Connection")) { session.connect() }
                    }
                    .padding()
                }
            }
        } else {
            Text(L("Add an SSH host with +, or open one from Places."))
                .foregroundStyle(.secondary).padding()
        }
    }
}

/// 1 つの SSH 先へのつながり: リポジトリなしで動かしたエンジン（`ssh://host`、共有の daemon 越しなら `daemon:ssh://host`）と、
/// それを通してその SSH 先の `--global` を読み書きする設定のモデル。
@Observable @MainActor
final class HostSession {
    enum State {
        case connecting
        case connected(RepositorySettingsModel)
        case failed(String)
    }

    let host: String
    private(set) var state: State = .connecting
    /// SSH 先で使っているエンジンと、その用意のしかた（つながったとき。共有の daemon 越しなら nil）。
    private(set) var engine: String?
    /// 共有の daemon 越しにつないだか（エンジンは daemon が起動し、ほかの相手と共有する）。
    private(set) var throughDaemon = false
    /// 何回目のつなぎか（古いつなぎの結果は捨てる）。
    private var attempt = 0

    init(host: String) {
        self.host = host
        // エンジンの選択や起動のしかたを変えたら、つなぎ直す（新しい選択で SSH 先のエンジンを起動する）。
        observer = NotificationCenter.default.addObserver(forName: .hostOptionsChanged, object: nil, queue: .main) { [weak self] note in
            guard let host = note.object as? String else { return }
            MainActor.assumeIsolated {
                guard let self, host == self.host else { return }
                self.connect()
            }
        }
    }

    @ObservationIgnored nonisolated(unsafe) private var observer: NSObjectProtocol?

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    var model: RepositorySettingsModel? {
        if case let .connected(model) = state { model } else { nil }
    }

    /// つなぐ（つなぎ直す）。SSH でつないでエンジンを用意するので数秒かかる。
    func connect() {
        attempt += 1
        let attempt = attempt
        state = .connecting
        engine = nil
        throughDaemon = Settings.openThroughDaemon
        let location = (throughDaemon ? "daemon:" : "") + "ssh://\(host)"
        let daemon = Daemon.path, daemons = Daemon.bundledDirectory
        Task {
            let result: Result<Repository, Error> = await Task.detached(priority: .userInitiated) {
                Result { try RepositoryWindow.openRepository(location: location, daemon: daemon, daemons: daemons) }
            }.value
            guard attempt == self.attempt else { return }
            switch result {
            case let .success(repository):
                engine = repository.remoteEngine
                let model = RepositorySettingsModel(repository: repository, location: "ssh://\(host)", level: .allRepositories)
                state = .connected(model)
                let host = host
                Task {
                    await Settings.moveHostGit(host, to: repository)
                    model.load()
                }
            case let .failure(error):
                state = .failed("\(error)")
            }
        }
    }
}

/// 「接続」のページ: SSH 先と状態、使っているエンジン、署名の検証に使う鍵、探すフォルダ（Places と 1 つの設定）。
private struct ConnectionPage: View {
    let session: HostSession
    @State private var roots: [ScanRoot] = []

    var body: some View {
        Form {
            Section(L("Connection")) {
                LabeledContent(L("Host")) { Text(session.host).textSelection(.enabled) }
                LabeledContent(L("State")) {
                    HStack {
                        stateText
                        Spacer()
                        Button(L("Check Connection")) { session.connect() }
                            .disabled({ if case .connecting = session.state { true } else { false } }())
                    }
                }
            }
            Section(L("Engine")) {
                EngineChoice(host: session.host, repository: session.model?.repository)
                LabeledContent(L("In use")) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(session.engine ?? (session.model != nil ? L("Through the shared daemon") : L("Not connected")))
                            .foregroundStyle(.secondary).textSelection(.enabled)
                        // daemon 越しなら、エンジンは daemon が起動したもの（同じ SSH 先を開いたほかの相手と共有する）。
                        if session.engine != nil, session.throughDaemon {
                            Text(L("Started by the shared daemon")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                }
                if let overridden = EngineChoice.overriddenBy {
                    Note(L("%@ is set in the environment, so it decides instead.", overridden))
                }
            }
            Section(L("Signature Verification")) {
                Picker(L("Verify with"), selection: Binding(
                    get: { Settings.checkSignaturesLocally(on: session.host) },
                    set: { Settings.setCheckSignaturesLocally($0, on: session.host) })) {
                    Text(L("This Mac’s keys")).tag(true)
                    Text(L("The host’s git and keys")).tag(false)
                }
                Note(L("Signatures of commits in repositories on this host are checked with these."))
            }
            Section(L("Folders to Scan")) {
                ForEach(roots, id: \.path) { root in
                    HStack {
                        Text(title(root.path)).font(.system(.body, design: .monospaced))
                        Spacer()
                        Picker("", selection: Binding(get: { root.depth }, set: { Bookmarks.shared.setDepth($0, of: root.path); refresh() })) {
                            ForEach(1...6, id: \.self) { Text(L("%ld levels", $0)).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                        Button { Bookmarks.shared.removeScanRoot(root.path); refresh() } label: { Image(systemName: "minus") }
                            .buttonStyle(.borderless)
                    }
                }
                HStack {
                    Button { add() } label: { Image(systemName: "plus") }.buttonStyle(.borderless)
                    Note(L("The same list as under the host in Places."))
                }
            }
        }
        .settingsForm()
        .onAppear(perform: refresh)
        // ほかの SSH 先を選んでも、このページは作り直されない。
        .onChange(of: session.host) { refresh() }
    }

    @ViewBuilder private var stateText: some View {
        switch session.state {
        case .connecting:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(L("Connecting…"))
            }
        case let .connected(model):
            VStack(alignment: .leading, spacing: 2) {
                Text("● " + L("Connected")).foregroundStyle(.green)
                // 読み終わるまでは、git の版がなくても「ない」とは言わない。
                if model.readOnce {
                    Text(model.gitVersion.map { "git \($0)" } ?? L("git wasn’t found on the host"))
                        .font(.caption).foregroundStyle(.secondary)
                    if model.gitVersion == nil { ChosenGitWarning(model: model) }
                }
            }
        case let .failed(reason):
            VStack(alignment: .leading, spacing: 2) {
                Text("● " + L("unreachable")).foregroundStyle(.red)
                Text(reason).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        }
    }

    private func refresh() {
        roots = Bookmarks.shared.data.scanRoots.filter { Settings.sshHost(of: $0.path) == session.host }
    }

    /// `/~/x` は `~/x`、`/C:/x` は `C:/x`（Places と同じ見せ方）。
    private func title(_ location: String) -> String {
        RepositoryBrowser.remoteTitle(RepositoryBrowser.pathPart(location))
    }

    private func add() {
        FilePicker.present(title: L("Add a Folder to Scan on %@", session.host),
                                 message: L("The engine on the host searches up to 3 levels below the folder."), kind: .folder,
                                 host: session.host, repository: session.model?.repository, initial: "~/prj") { chosen in
            guard let chosen, let location = RepositoryLocation.ssh(host: chosen.host, path: chosen.shown) else { return }
            Bookmarks.shared.addScanRoot(location)
            refresh()
        }
    }
}

/// エンジンの選択: 自動（PATH のこのビルドのもの → 前に送ったもの → 送り込む）・SSH 先の PATH のもの・Amon Hen が
/// 送り込むもの・その他…（SSH 先のパス）と、合うものがなければ送り込むか。変えると、次につなぐときから効く。
private struct EngineChoice: View {
    let host: String
    /// SSH 先のエンジンにつないだリポジトリ（「その他…」で SSH 先の中を見る。なければつなぎに行く）。
    let repository: Repository?
    @State private var options = HostOptions()
    private static let other = "\u{1}other"

    /// 環境変数で決めてあれば、その名前（そちらが優先される）。
    static var overriddenBy: String? {
        let env = ProcessInfo.processInfo.environment
        return ["AMONHEN_REMOTE_ENGINE", "AMONHEN_PUSH"].filter { !(env[$0] ?? "").isEmpty }.first
    }

    var body: some View {
        Group {
            Picker(L("Engine to use"), selection: Binding(get: { options.engine ?? "" }, set: { choose($0) })) {
                Text(L("Automatic")).tag("")
                Divider()
                Text(L("The amonhen on the host’s PATH")).tag("installed")
                Text(L("The one Amon Hen sends")).tag("sent")
                if let path = options.engine, HostPath.isAbsolute(path) { Text(path).tag(path) }
                Divider()
                Text(L("Other…")).tag(Self.other)
            }
            Note(help)
            Picker(L("When none fits"), selection: Binding(get: { options.push }, set: { setPush($0) })) {
                Text(L("Ask before sending one")).tag(Bool?.none)
                Text(L("Send one without asking")).tag(Bool?.some(true))
                Text(L("Don’t send one")).tag(Bool?.some(false))
            }
            .disabled(options.engine == "installed" || options.engine.map(HostPath.isAbsolute) == true)
        }
        .onAppear { options = Settings.hostOptions(for: host) }
        .onChange(of: host) { _, now in options = Settings.hostOptions(for: now) }
    }

    private var help: String {
        switch options.engine {
        case "installed": L("Uses the amonhen installed on the host. It must be this build.")
        case "sent": L("Uses the one Amon Hen sent to the host, sending one when there is none (whether to ask first is chosen below).")
        case let path? where HostPath.isAbsolute(path): L("Uses this path on the host.")
        default: L("The amonhen on the host’s PATH if it is this build, else one sent earlier, else the one Amon Hen sends.")
        }
    }

    private func choose(_ value: String) {
        guard value == Self.other else {
            // 選ぶ間に（つなぐときの確認で）変わったかもしれないので、残してあるものから。
            var new = Settings.hostOptions(for: host)
            new.engine = value.isEmpty ? nil : value
            save(new)
            return
        }
        let current = options.engine.map(HostPath.isAbsolute) == true ? options.engine! : "~/.local/share/amonhen"
        FilePicker.present(title: L("Engine on %@", host), message: L("Choose amonhen on the host. It must be this build."),
                                 kind: .executable, host: host, repository: repository, initial: current) { chosen in
            guard let path = chosen?.path, HostPath.isAbsolute(path) else { return }
            var new = Settings.hostOptions(for: host)
            new.engine = path
            save(new)
        }
    }

    private func setPush(_ push: Bool?) {
        var new = Settings.hostOptions(for: host)
        new.push = push
        save(new)
    }

    private func save(_ new: HostOptions) {
        guard new != Settings.hostOptions(for: host) else { options = new; return }
        options = new
        Settings.setHostOptions(new, for: host)
    }
}

/// SSH 先で git が動かないときに、SSH 先の設定で選んだ git が理由ならそれを言い、PATH の git に戻せるようにする。
/// git を選んでいなければ何も出さない。
private struct ChosenGitWarning: View {
    let model: RepositorySettingsModel
    @State private var git: MachineGit?

    var body: some View {
        // 空の Group には .task が走らないので、何も出さないときも VStack を置く。
        VStack(alignment: .leading, spacing: 0) {
            if let git, let chosen = git.chosen {
                HStack(spacing: 8) {
                    Text(L("The git chosen in Programs is %@.", chosen))
                        .font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                    Button(L("Use the git on the PATH")) {
                        let repository = model.repository
                        Task {
                            let failed = await Task.detached(priority: .userInitiated) { () -> String? in
                                do { try repository.run(["op": "setMachineGit"]); return nil } catch { return "\(error)" }
                            }.value
                            if let failed { model.error = failed }
                            model.load()
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
        .task(id: ObjectIdentifier(model)) {
            let repository = model.repository
            git = await Task.detached(priority: .userInitiated) {
                try? repository.info(["op": "machineGit"], as: MachineGit.self)
            }.value
        }
    }
}

/// SSH 先の「環境変数」: エンジンを SSH 先のログインシェル経由で起動するか（SSH 先ごと）と、エンジンが実際に持っている
/// 環境（そのまま git に渡る）。この Mac の「環境変数」と同じ形で、渡すかどうかを選ぶ列はない（SSH 先では、エンジンの
/// 環境がすべて git に渡る）。
private struct HostEnvironmentPage: View {
    let host: String
    let model: RepositorySettingsModel
    @State private var vars: [Variable] = []
    @State private var loaded = false
    @State private var filter = ""
    @State private var selection: String?
    @State private var revealed = false
    @State private var gitDirectory: String?
    /// SSH 先の設定で選んだ git（PATH のものなら nil）。
    @State private var chosenGit: String?

    /// Windows の SSH 先か（エンジンの環境変数の `OS` で見る）。
    private var onWindows: Bool {
        vars.contains { $0.name == "OS" && $0.value == "Windows_NT" }
    }

    nonisolated struct Variable: Decodable, Identifiable, Sendable {
        let name: String
        let value: String
        var id: String { name }
    }

    var body: some View {
        GroupedPage {
            VStack(alignment: .leading, spacing: 10) {
                // Windows の SSH 先には、ログインシェルがない（エンジンは既定のシェルが起動する）。
                if !onWindows {
                    Toggle(L("Use the login shell’s environment variables"), isOn: Binding(
                        get: { Settings.hostOptions(for: host).loginShell == true },
                        set: { on in
                            var options = Settings.hostOptions(for: host)
                            options.loginShell = on ? true : nil
                            Settings.setHostOptions(options, for: host)
                        }))
                    Note(L("Starts the engine on %@ through its login shell, so it and git get the PATH and GIT_* set in ~/.profile and the like, which a command run over ssh lacks. Changing it reconnects.", host))
                    Divider()
                }
                HStack {
                    Text(L("The engine’s environment, which git on %@ gets", host)).font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    TextField("", text: $filter, prompt: Text(L("Search by name or value")))
                        .textFieldStyle(.roundedBorder)
                        .frame(minWidth: 60, maxWidth: 240)
                }
                Table(rows, selection: Binding(get: { selection }, set: { selection = $0; revealed = false })) {
                    TableColumn(L("Name")) { v in Text(v.name).font(.body.monospaced()) }
                        .width(min: 120, ideal: 180)
                    TableColumn(L("Value")) { v in
                        let shown = EnvironmentTable.isSecret(v.name) ? "••••••••" : v.value
                        Text(shown).font(.callout.monospaced()).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(shown)
                    }
                }
                .frame(minHeight: 100, maxHeight: .infinity)
                .overlay { if !loaded { ProgressView() } }
                EnvironmentValueView(
                    name: selection ?? "", value: selection.flatMap { name in vars.first { $0.name == name }?.value },
                    masked: selection.map(EnvironmentTable.isSecret) == true && !revealed,
                    reveal: { revealed = true }, height: 120,
                    onHost: (chosenGit: chosenGit, gitDirectory: gitDirectory), windows: onWindows)
            }
        }
        .task(id: ObjectIdentifier(model)) { await load() }
    }

    private var rows: [Variable] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        guard !f.isEmpty else { return vars }
        return vars.filter { EnvironmentTable.matches(name: $0.name, value: $0.value, filter: f) }
    }

    /// エンジンの環境と、PATH で見つかる git の場所、SSH 先の設定で選んだ git を SSH 先から読む。
    private func load() async {
        loaded = false
        let repository = model.repository
        let (v, g, chosen) = await Task.detached(priority: .userInitiated) {
            struct Vars: Decodable { let vars: [Variable] }
            struct Found: Decodable { struct Program: Decodable { let path: String }; let programs: [Program] }
            let git = try? repository.info(["op": "machineGit"], as: MachineGit.self)
            return ((try? repository.info(["op": "processEnvironment"], as: Vars.self))?.vars ?? [],
                    (try? repository.info(["op": "programs", "name": "git"], as: Found.self))?.programs.first?.path,
                    git.flatMap { $0.source == "path" ? nil : $0.program })
        }.value
        vars = v
        // Windows の SSH 先のパスは `\` で区切る。
        let windows = v.contains { $0.name == "OS" && $0.value == "Windows_NT" }
        gitDirectory = g.map { path in
            guard windows else { return (path as NSString).deletingLastPathComponent }
            return path.range(of: "\\", options: .backwards).map { String(path[..<$0.lowerBound]) } ?? ""
        }
        chosenGit = chosen
        loaded = true
    }
}
