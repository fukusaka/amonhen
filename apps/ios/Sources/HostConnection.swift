import AmonhenKit
import SwiftUI

/// SSH 先の「接続」のページ（macOS の SSH Hosts > Connection）: SSH 先と状態、Check Connection、使っているエンジン、
/// 合うエンジンがないときに送るか。
struct HostConnectionView: View {
    let location: String
    /// 開いているリポジトリ（そのエンジンが SSH 先で動いている）。
    let repository: Repository
    @State private var state: CheckState = .connected
    @State private var engine: String?
    @State private var push: Bool?
    /// 使うエンジン（nil は自動、`installed`・`sent`・SSH 先の絶対パス）。
    @State private var engineChoice: String?
    @State private var choosingEngine = false
    /// この SSH 先の探すフォルダ（Repositories の画面と 1 つの設定）。
    @State private var roots: [ScanRoot] = []
    @State private var adding = false
    @State private var newFolder = ""
    /// この SSH 先の AI の CLI の場所と版（macOS の Settings > AI の場所と版）。読む前は nil。
    @State private var clis: [AssistantCLI: String] = [:]

    enum CheckState: Equatable {
        case connected
        case checking
        case checked(milliseconds: Int)
        case failed(String)
    }

    private var authority: String { Session.authority(of: location) ?? location }

    var body: some View {
        Form {
            Section(L("Connection")) {
                LabeledContent("Host") { Text(authority).textSelection(.enabled) }
                LabeledContent("State") { stateText }
                Button("Check Connection") { check() }.disabled(state == .checking)
            }
            Section {
                Picker(L("Engine to use"), selection: Binding(get: { engineChoice ?? "" }, set: { chooseEngine($0) })) {
                    Text(L("Automatic")).tag("")
                    Divider()
                    Text(L("The amonhen on the host’s PATH")).tag("installed")
                    Text(L("The one Amon Hen sends")).tag("sent")
                    if let path = engineChoice, Session.isAbsoluteHostPath(path) { Text(path).tag(path) }
                    Divider()
                    Text(L("Other…")).tag(Self.otherEngine)
                }
                LabeledContent("In use") {
                    Text(engine ?? "Unknown").foregroundStyle(.secondary).textSelection(.enabled)
                }
                Picker("When none fits", selection: Binding(get: { push }, set: { push = $0; Session.setPush($0, for: authority) })) {
                    Text("Ask before sending one").tag(Bool?.none)
                    Text("Send one without asking").tag(Bool?.some(true))
                    Text("Don’t send one").tag(Bool?.some(false))
                }
                .disabled(engineChoice == "installed" || engineChoice.map(Session.isAbsoluteHostPath) == true)
            } header: {
                Text("Engine")
            } footer: {
                Text(engineHelp + sentenceGap + L("It takes effect the next time a repository on the host is opened."))
            }
            Section {
                ForEach([AssistantCLI.claude, .codex], id: \.self) { cli in
                    LabeledContent(cli.title) {
                        Text(clis[cli] ?? "…").foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
            } header: {
                Text("AI")
            } footer: {
                Text(L("Runs the CLI on the repository’s SSH host, signed in there. The repository’s content goes to the service the CLI uses."))
            }
            Section {
                ForEach(roots, id: \.path) { root in
                    HStack {
                        Text(URL(string: root.path)?.path ?? root.path).font(.body.monospaced())
                        Spacer()
                        Picker("", selection: Binding(get: { root.depth }, set: { Bookmarks.shared.setDepth($0, of: root.path) })) {
                            ForEach(1...6, id: \.self) { Text($0 == 1 ? "1 level" : L("%ld levels", Int($0))).tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
                .onDelete { offsets in offsets.map { roots[$0].path }.forEach(Bookmarks.shared.removeScanRoot) }
                Button {
                    // 開いているリポジトリの親を初めの値に（Repositories の画面の追加と同じ）。
                    let path = URL(string: location)?.path ?? ""
                    newFolder = path.isEmpty ? "" : (path as NSString).deletingLastPathComponent
                    adding = true
                } label: { Label("Add a Folder to Scan…", systemImage: "plus") }
            } header: {
                Text("Folders to Scan")
            } footer: {
                Text("The engine on the host searches these for repositories, which the Repositories screen lists under each folder.")
            }
        }
        .alert(L("Add a Folder to Scan"), isPresented: $adding) {
            TextField("/path/to/folder", text: $newFolder)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Add")) {
                var path = newFolder.trimmingCharacters(in: .whitespaces)
                while path.count > 1, path.hasSuffix("/") { path.removeLast() }
                guard path.hasPrefix("/") || path.hasPrefix("~") else { return }
                Bookmarks.shared.addScanRoot("ssh://\(authority)" + (path.hasPrefix("~") ? "/" + path : path))
            }
        } message: {
            Text(L("A folder on %@. The engine searches up to 3 levels below it.", authority))
        }
        .sheet(isPresented: $choosingEngine) {
            HostFilePicker(repository: repository, title: L("Engine on %@", authority), host: nil,
                           current: engineChoice.flatMap { Session.isAbsoluteHostPath($0) ? $0 : nil } ?? "~/.local/share/amonhen",
                           prompt: L("Choose amonhen on the host. It must be this build."), absolute: true,
                           executables: true) { path in
                guard Session.isAbsoluteHostPath(path) else { return }
                engineChoice = path
                Session.setEngine(path, for: authority)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookmarksChanged)) { _ in roots = hostRoots }
        .onAppear {
            roots = hostRoots
            push = Session.push(for: authority)
            engineChoice = Session.engine(for: authority)
            let repository = repository
            Task.detached { let found = repository.remoteEngine; await MainActor.run { engine = found } }
            for cli in [AssistantCLI.claude, .codex] {
                Task.detached {
                    let text = Self.describe(cli, on: repository)
                    await MainActor.run { clis[cli] = text }
                }
            }
        }
    }

    /// SSH 先の AI の CLI の場所と版（`path (version)`）。見つからなければ、入れてログインするよう言う。
    nonisolated static func describe(_ cli: AssistantCLI, on repository: Repository) -> String {
        struct Found: Decodable { let found: Bool; let path: String?; let version: String? }
        guard let found = try? repository.info(["op": "assistantCli", "program": cli.rawValue], as: Found.self) else {
            return "Unknown"
        }
        if found.found, let path = found.path {
            return found.version.map { L("%@ (%@)", path, $0) } ?? path
        }
        return cli == .claude
            ? L("Not found. Install %@ (%@) and sign in with the CLI.", "Claude Code", "claude")
            : L("Not found. Install %@ (%@) and sign in with the CLI.", "Codex", "codex")
    }

    private static let otherEngine = "\u{1}other"

    /// 選んだエンジンの説明（macOS の Engine to use の下の文と同じ）。
    private var engineHelp: String {
        switch engineChoice {
        case "installed": L("Uses the amonhen installed on the host. It must be this build.")
        case "sent": L("Uses the one Amon Hen sent to the host, sending one when there is none (whether to ask first is chosen below).")
        case let path? where Session.isAbsoluteHostPath(path): L("Uses this path on the host.")
        default: L("The amonhen on the host’s PATH if it is this build, else one sent earlier, else the one Amon Hen sends.")
        }
    }

    private func chooseEngine(_ value: String) {
        guard value != Self.otherEngine else { choosingEngine = true; return }
        engineChoice = value.isEmpty ? nil : value
        Session.setEngine(engineChoice, for: authority)
    }

    /// 探すフォルダのうち、この SSH 先のもの（利用者名・ポートまで同じ）。
    private var hostRoots: [ScanRoot] {
        Bookmarks.shared.scanRoots.filter { Session.authority(of: $0.path) == authority }
    }

    @ViewBuilder private var stateText: some View {
        switch state {
        case .connected: Text("Connected").foregroundStyle(.secondary)
        case .checking: HStack(spacing: 6) { ProgressView(); Text("Checking…").foregroundStyle(.secondary) }
        case .checked(let ms): Text(L("Connected (%ld ms)", Int(ms))).foregroundStyle(.secondary)
        case .failed(let reason): Text(reason).foregroundStyle(.red).textSelection(.enabled)
        }
    }

    /// 新しくつないで、エンジンが SSH 先で動くかを確かめる（開いているリポジトリはそのまま）。
    private func check() {
        state = .checking
        guard let url = URL(string: location), let host = url.host else { return }
        let target = "ssh://" + (url.user.map { "\($0)@" } ?? "") + host + (url.port.map { ":\($0)" } ?? "")
            + SSHHosts.splitVia(location).via
        Task.detached {
            let start = Date()
            let result: Result<String?, Error> = Result { try Session.shared.check(target).remoteEngine }
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            await MainActor.run {
                switch result {
                case .success(let found):
                    if let found { engine = found }
                    state = .checked(milliseconds: ms)
                case .failure(let error):
                    state = .failed("\(error)")
                }
            }
        }
    }
}

/// SSH 先の「環境変数」のページ（macOS の SSH Hosts > Environment Variables）: ログインシェルの環境で動かすかと、
/// SSH 先のエンジンの環境（git が受け取るもの）。トークンなどの値は伏せ、触れると見せる。
struct HostEnvironmentView: View {
    let location: String
    let repository: Repository
    /// ログインシェルの切り替えを戻す（macOS の Environment Variables の Undo と同じ）。
    let undo: UndoManager
    @State private var vars: [Variable] = []
    @State private var loaded = false
    @State private var error: String?
    @State private var filter = ""
    @State private var revealed: Set<String> = []
    @State private var loginShell = false

    struct Variable: Decodable, Identifiable, Sendable {
        let name: String
        let value: String
        var id: String { name }
    }

    private var authority: String { Session.authority(of: location) ?? location }
    /// Windows の SSH 先か（ログインシェルがない）。
    private var onWindows: Bool { vars.contains { $0.name == "OS" && $0.value == "Windows_NT" } }

    private var rows: [Variable] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        guard !f.isEmpty else { return vars }
        // 伏せた値は探さない（一部を入れて当たるかで、値を当てられてしまう）。
        return vars.filter {
            $0.name.localizedCaseInsensitiveContains(f) || (!SecretNames.isSecret($0.name) && $0.value.localizedCaseInsensitiveContains(f))
        }
    }

    var body: some View {
        List {
            if !onWindows {
                Section {
                    Toggle(L("Use the login shell’s environment variables"), isOn: Binding(get: { loginShell }, set: setLoginShell))
                } footer: {
                    Text(L("Starts the engine on %@ through its login shell, so it and git get the PATH and GIT_* set in ~/.profile and the like, which a command run over ssh lacks. A repository already open keeps its engine until it’s opened again.", authority))
                }
            }
            Section {
                if !loaded {
                    ProgressView()
                } else if let error {
                    Text(error).foregroundStyle(.red)
                }
                ForEach(rows) { v in
                    let masked = SecretNames.isSecret(v.name) && !revealed.contains(v.name)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(v.name).font(.body.monospaced())
                        Text(masked ? "••••••••" : v.value).font(.callout.monospaced()).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { if masked { revealed.insert(v.name) } }
                }
            } header: {
                Text(L("The engine’s environment, which git on %@ gets", "\(authority)")).textCase(nil)
            } footer: {
                if vars.contains(where: { SecretNames.isSecret($0.name) }) { Text("Tap a hidden value to show it.") }
            }
        }
        .searchable(text: $filter, prompt: L("Search by name or value"))
        .onAppear {
            loginShell = Session.loginShell(for: authority)
            load(from: repository)
        }
    }

    /// Undo のボタンの付いたページ。
    static func controller(location: String, repository: Repository) -> UIViewController {
        let undo = UndoManager()
        let page = UndoPageController(undo: undo, rootView: HostEnvironmentView(location: location, repository: repository, undo: undo))
        page.title = L("Environment Variables")
        return page
    }

    private func setLoginShell(_ on: Bool) {
        let old = loginShell
        guard on != old else { return }
        undo.registerUndo(withTarget: undo) { _ in setLoginShell(old) }
        undo.setActionName(L("Change %@", L("Environment Variables")))
        loginShell = on
        Session.setLoginShell(on, for: authority)
        reload()
    }

    private func load(from repository: Repository) {
        loaded = false
        Task.detached {
            struct Vars: Decodable { let vars: [Variable] }
            let result = Result { try repository.info(["op": "processEnvironment"], as: Vars.self).vars }
            await MainActor.run { show(result) }
        }
    }

    /// 選択を変えたら、新しくつないだエンジンの環境を読む（開いているリポジトリのエンジンはそのまま）。
    private func reload() {
        guard let url = URL(string: location), let host = url.host else { return }
        let target = "ssh://" + (url.user.map { "\($0)@" } ?? "") + host + (url.port.map { ":\($0)" } ?? "")
            + SSHHosts.splitVia(location).via
        loaded = false
        Task.detached {
            struct Vars: Decodable { let vars: [Variable] }
            let result = Result { try Session.shared.check(target).info(["op": "processEnvironment"], as: Vars.self).vars }
            await MainActor.run { show(result) }
        }
    }

    private func show(_ result: Result<[Variable], Error>) {
        switch result {
        case .success(let found): vars = found.sorted { $0.name < $1.name }; error = nil
        case .failure(let failure): error = "\(failure)"
        }
        revealed = []
        loaded = true
    }
}
