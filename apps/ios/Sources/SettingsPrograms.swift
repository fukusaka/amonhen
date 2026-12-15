import AmonhenKit
import SwiftUI

/// SSH 先の「プログラム」のページ（macOS の SSH Hosts のプログラムのページ）: git・gpg・ssh-keygen・gpgsm を同じ形で
/// 選ぶ（自動＝PATH の先頭／見つかったもの／その他…）。git は SSH 先の Amon Hen の設定（`settings.json`。そこの
/// エンジン・CLI・VSCode 拡張も従う）、ほかは SSH 先のすべてのリポジトリの git の設定（`gpg.program` など）。
/// 候補も設定もコアが SSH 先で読み書きする（`programs`・`machineGit`・`setMachineGit`）。
struct ProgramsPage: View {
    let model: RepositorySettingsModel
    @State private var found: [String: [Candidate]] = [:]
    /// 使う git と、それをどこで決めたか（読めるまで nil）。
    @State private var git: MachineGit?
    @State private var showingGit = false
    @State private var browsingGit = false

    struct Candidate: Hashable, Sendable {
        let path: String
        let version: String?
        /// 出どころ（SSH 先ではフォルダ）と版（`/usr/bin 2.43.0`）。
        var label: String {
            let folder = (path as NSString).deletingLastPathComponent
            return [folder, version.flatMap { $0.split(separator: " ").first.map(String.init) }]
                .compactMap { $0 }.joined(separator: " ")
        }
    }

    var body: some View {
        Form {
            Section {
                gitRow
                configRow("gpg", keys: ["gpg.openpgp.program", "gpg.program"])
                configRow("ssh-keygen", keys: ["gpg.ssh.program"])
                configRow("gpgsm", keys: ["gpg.x509.program"])
            }
        }
        .task {
            await readGit()
            let repository = model.repository
            found = await Task.detached(priority: .userInitiated) {
                struct Found: Decodable { struct Program: Decodable { let path: String; let version: String? }; let programs: [Program] }
                return Dictionary(uniqueKeysWithValues: ["git", "gpg", "ssh-keygen", "gpgsm"].map { name in
                    let programs = (try? repository.info(["op": "programs", "name": name], as: Found.self))?.programs ?? []
                    return (name, programs.map { Candidate(path: $0.path, version: $0.version) })
                })
            }.value
        }
        .sheet(isPresented: $browsingGit) {
            HostFilePicker(repository: model.repository, title: L("Program on %@", model.host ?? ""), host: model.host,
                           current: git?.chosen ?? found["git"]?.first?.path ?? "", prompt: L("Choose the program on the host."),
                           executables: true, places: HostFilePicker.programPlaces) { value in
                setGit(value)
            }
        }
    }

    /// git の行: 値は SSH 先の Amon Hen の設定。下に設定元・↩︎・ⓘ（ほかの行と同じ形）。選んだ git がなければ理由。
    private var gitRow: some View {
        let chosen = git?.chosen ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            ProgramChoice(title: "git", candidates: found["git"] ?? [], value: chosen, choose: setGit) { browsingGit = true }
            HStack(spacing: 12) {
                Text(source)
                Spacer()
                if !chosen.isEmpty {
                    Button { setGit("") } label: { Image(systemName: "arrow.uturn.backward") }
                        .accessibilityLabel("Stop overriding here")
                }
                Button { showingGit = true } label: { Image(systemName: "info.circle") }
                    .accessibilityLabel(L("Where the value comes from"))
                    .popover(isPresented: $showingGit) { gitDetail.presentationCompactAdaptation(.popover) }
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
            if let problem = git?.problem {
                Text("⚠ " + problem).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            }
        }
        .padding(.vertical, 2)
    }

    /// 設定元: 決めたところ。
    private var source: String {
        switch git?.source {
        case "settings": "Amon Hen"
        case "environment": "AMONHEN_GIT"
        case "fallback": "AMONHEN_FALLBACK_GIT"
        default: "PATH"
        }
    }

    /// ⓘ: 置き場所と値。環境変数で上書きしていれば、そのこと。
    private var gitDetail: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let file = git?.file {
                Text(file).font(.system(.body, design: .monospaced))
            }
            Text(git?.chosen.map { "\"git\": \"\($0)\"" } ?? L("No git chosen: the first git on the PATH"))
                .font(.system(.body, design: .monospaced))
            if let host = model.host {
                Text(L("The engine, the CLI and the VSCode extension on %@ use it too.", host)).foregroundStyle(.secondary)
            }
            if git?.source == "environment", let program = git?.program {
                Text(L("AMONHEN_GIT in the engine’s environment overrides it: %@", program)).foregroundStyle(.orange)
            }
        }
        .font(.callout)
        .textSelection(.enabled)
        .padding(14)
        .frame(minWidth: 260, maxWidth: 380, alignment: .leading)
    }

    /// 使う git を、SSH 先の Amon Hen の設定から読み直す。
    private func readGit() async {
        let repository = model.repository
        git = await Task.detached(priority: .userInitiated) {
            try? repository.info(["op": "machineGit"], as: MachineGit.self)
        }.value
    }

    /// 使う git を変える（Undo に前の値を積む）。SSH 先の設定に書き、つながりはそのままで次の操作から効く。
    private func setGit(_ value: String) {
        let old = git?.chosen ?? ""
        guard value != old else { return }
        let undo = model.undo
        undo.registerUndo(withTarget: model) { _ in setGit(old) }
        undo.setActionName(L("Change %@", "git"))
        git?.chosen = value.isEmpty ? nil : value
        let repository = model.repository
        Task {
            let failed = await Task.detached(priority: .userInitiated) { () -> String? in
                var command: [String: Any] = ["op": "setMachineGit"]
                if !value.isEmpty { command["git"] = value }
                do { _ = try repository.run(command); return nil } catch { return "\(error)" }
            }.value
            model.error = failed
            await readGit()
        }
    }

    /// git の設定に書くプログラムの行（設定元・↩︎・ⓘ はほかのページの行と同じ）。
    private func configRow(_ name: String, keys: [String]) -> some View {
        // 決めてあるキーを先に（設定元はその値のもの）。どれもなければ最後のキーに書く。
        let key = keys.first { model.effective($0) != nil } ?? keys[keys.count - 1]
        return ConfigProgramRow(model: model, name: name, key: key, candidates: found[name] ?? [])
    }
}

/// git の設定に書くプログラムの行。「その他…」は SSH 先のファイルを選ぶシート。
private struct ConfigProgramRow: View {
    let model: RepositorySettingsModel
    let name: String
    let key: String
    let candidates: [ProgramsPage.Candidate]
    @State private var browsing = false

    private var current: String { model.local(key) ?? "" }

    var body: some View {
        SettingRow(model: model, help: "", keys: [key]) {
            ProgramChoice(title: name, candidates: candidates, value: current, choose: set) { browsing = true }
        }
        .sheet(isPresented: $browsing) {
            HostFilePicker(repository: model.repository, title: L("Program on %@", model.host ?? ""), host: model.host,
                           current: current.isEmpty ? candidates.first?.path ?? "" : current,
                           prompt: L("Choose the program on the host."), executables: true,
                           places: HostFilePicker.programPlaces) { set($0) }
        }
    }

    private func set(_ value: String) {
        if value != current { model.set(key, value.isEmpty ? nil : value) }
    }
}

/// プログラムを選ぶメニュー: 自動（PATH の先頭）、見つかったもの（フォルダと版）、その他…（macOS の ProgramPicker）。
private struct ProgramChoice: View {
    let title: String
    let candidates: [ProgramsPage.Candidate]
    /// 今の値（空なら自動）。
    let value: String
    let choose: (String) -> Void
    let other: () -> Void
    private static let otherTag = "\u{1}other"

    var body: some View {
        Picker(title, selection: Binding(get: { value }, set: { picked($0) })) {
            Text(candidates.first.map { L("Automatic (%@)", $0.label) } ?? L("Automatic")).tag("")
            Divider()
            ForEach(candidates, id: \.path) { Text($0.label).tag($0.path) }
            if !value.isEmpty, !candidates.contains(where: { $0.path == value }) {
                Text(value).tag(value)
            }
            Divider()
            Text(L("Other…")).tag(Self.otherTag)
        }
        .pickerStyle(.menu)
    }

    private func picked(_ new: String) {
        if new == Self.otherTag { other() } else if new != value { choose(new) }
    }
}
