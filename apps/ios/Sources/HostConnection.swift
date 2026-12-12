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

    enum CheckState: Equatable {
        case connected
        case checking
        case checked(milliseconds: Int)
        case failed(String)
    }

    private var authority: String { Session.authority(of: location) ?? location }

    var body: some View {
        Form {
            Section("Connection") {
                LabeledContent("Host") { Text(authority).textSelection(.enabled) }
                LabeledContent("State") { stateText }
                Button("Check Connection") { check() }.disabled(state == .checking)
            }
            Section {
                LabeledContent("In use") {
                    Text(engine ?? "Unknown").foregroundStyle(.secondary).textSelection(.enabled)
                }
                Picker("When none fits", selection: Binding(get: { push }, set: { push = $0; Session.setPush($0, for: authority) })) {
                    Text("Ask before sending one").tag(Bool?.none)
                    Text("Send one without asking").tag(Bool?.some(true))
                    Text("Don’t send one").tag(Bool?.some(false))
                }
            } header: {
                Text("Engine")
            } footer: {
                Text("Amon Hen runs its engine on the host: the amonhen on the host’s PATH if it is this build, else one sent earlier, else the one Amon Hen sends.")
            }
        }
        .onAppear {
            push = Session.push(for: authority)
            let repository = repository
            Task.detached { let found = repository.remoteEngine; await MainActor.run { engine = found } }
        }
    }

    @ViewBuilder private var stateText: some View {
        switch state {
        case .connected: Text("Connected").foregroundStyle(.secondary)
        case .checking: HStack(spacing: 6) { ProgressView(); Text("Checking…").foregroundStyle(.secondary) }
        case .checked(let ms): Text("Connected (\(ms) ms)").foregroundStyle(.secondary)
        case .failed(let reason): Text(reason).foregroundStyle(.red).textSelection(.enabled)
        }
    }

    /// 新しくつないで、エンジンが SSH 先で動くかを確かめる（開いているリポジトリはそのまま）。
    private func check() {
        state = .checking
        guard let url = URL(string: location), let host = url.host else { return }
        let target = "ssh://" + (url.user.map { "\($0)@" } ?? "") + host + (url.port.map { ":\($0)" } ?? "")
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
                    Toggle("Use the login shell’s environment variables", isOn: Binding(get: { loginShell }, set: { on in
                        loginShell = on
                        Session.setLoginShell(on, for: authority)
                        reload()
                    }))
                } footer: {
                    Text("Starts the engine on \(authority) through its login shell, so it and git get the PATH and GIT_* set in ~/.profile and the like, which a command run over ssh lacks. A repository already open keeps its engine until it’s opened again.")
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
                Text("The engine’s environment, which git on \(authority) gets").textCase(nil)
            } footer: {
                if vars.contains(where: { SecretNames.isSecret($0.name) }) { Text("Tap a hidden value to show it.") }
            }
        }
        .searchable(text: $filter, prompt: "Search by name or value")
        .onAppear {
            loginShell = Session.loginShell(for: authority)
            load(from: repository)
        }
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
