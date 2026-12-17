import AmonhenKit
import SwiftUI

/// Repository Settings の署名（Author and Signing の中）と Commits（メッセージのテンプレート）。macOS と同じ
/// 質問と書き方。ファイルは SSH 先の git が読むので、SSH 先のパスを入れる（iOS には SSH 先のファイルを選ぶ窓がない）。

/// 署名に使える鍵（コアの `signingKeys`）。
struct SigningKey: Decodable, Hashable, Identifiable {
    let id: String
    let label: String
    let emails: [String]
}

extension RepositorySettingsModel {
    /// 署名に使える鍵（形式ごと）。`user.email` の合う鍵を先に。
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

    /// `format`（`openpgp`・`ssh`・`x509`）の鍵を集める（SSH 先で）。集められなければ空。
    func loadSigningKeys(_ format: String) {
        let repository = repository
        DispatchQueue.global(qos: .userInitiated).async {
            struct Keys: Decodable { let keys: [SigningKey] }
            let keys = (try? repository.info(["op": "signingKeys", "format": format], as: Keys.self))?.keys ?? []
            DispatchQueue.main.async { [self] in gatheredKeys[format] = keys }
        }
    }

    /// 専用のテンプレートを書く（`commit.template` もそれに向く）。
    func saveCommitTemplate(_ text: String) {
        run([["op": "saveCommitTemplate", "text": text]], failure: "Couldn’t Save the Template")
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

    static func format(_ model: RepositorySettingsModel) -> String {
        let f = model.effective("gpg.format")?.value.lowercased() ?? "openpgp"
        return formats.contains(f) ? f : "openpgp"
    }

    private var signing: Bool { model.effective("commit.gpgsign").map { normalizedBool($0.value) == "true" } ?? false }
    private var current: String { signing ? Self.format(model) : "" }

    private func label(_ value: String) -> String { value.isEmpty ? L("No signing") : Self.name(value) }

    private func choose(_ value: String) {
        if value.isEmpty {
            model.set("commit.gpgsign", "false")
        } else {
            var writes: [(key: String, value: String?)] = [("commit.gpgsign", "true")]
            if Self.format(model) != value || model.local("gpg.format") != nil { writes.append(("gpg.format", value)) }
            model.set(writes)
        }
    }

    var body: some View {
        SettingRow(model: model, help: "", keys: ["commit.gpgsign", "gpg.format"],
                   describe: { normalizedBool($0) == "true" ? L("On") : normalizedBool($0) == "false" ? L("Off") : label($0.lowercased()) }) {
            Picker("Signing", selection: Binding(get: { current }, set: { choose($0) })) {
                ForEach([""] + Self.formats, id: \.self) { Text(label($0)).tag($0) }
            }
            .pickerStyle(.menu)
        }
    }
}

/// 鍵: コアが集めた鍵（形式ごと。`user.email` の鍵が先）から選ぶ。鍵を選ぶとその形式を `gpg.format` にも書く。
/// 一覧にないものは「Other…」で入れる。
struct SigningKeyRow: View {
    let model: RepositorySettingsModel
    private let key = "user.signingkey"
    private static let other = "\u{1}other"
    @State private var typing = false
    @State private var text = ""

    private var format: String { SigningRow.format(model) }
    private var current: String { model.effective(key)?.value ?? "" }

    private func kind(of id: String) -> String? {
        SigningRow.formats.first { f in (model.signingKeys[f] ?? []).contains { $0.id == id } }
    }

    private func label(_ value: String) -> String {
        if value.isEmpty { return format == "openpgp" ? L("Key for your email") : L("None") }
        return kind(of: value).flatMap { f in model.signingKeys[f]?.first { $0.id == value }?.label } ?? value
    }

    var body: some View {
        SettingRow(model: model, help: "", keys: [key], describe: label) {
            VStack(alignment: .leading, spacing: 6) {
                Picker("Key", selection: Binding(get: { current }, set: { choose($0) })) {
                    Text(label("")).tag("")
                    ForEach(SigningRow.formats, id: \.self) { f in
                        if let keys = model.signingKeys[f], !keys.isEmpty {
                            Section(SigningRow.name(f)) { ForEach(keys) { Text($0.label).tag($0.id) } }
                        }
                    }
                    if !current.isEmpty, kind(of: current) == nil { Text(current).tag(current) }
                    Divider()
                    Text("Other…").tag(Self.other)
                }
                .pickerStyle(.menu)
                if let k = kind(of: current), k != format {
                    Text("⚠ " + L("This is an %1$@ key, but the format is %2$@.", SigningRow.name(k), SigningRow.name(format)))
                        .font(.caption).foregroundStyle(.orange)
                }
            }
        }
        .alert(L("Key"), isPresented: $typing) {
            TextField(format == "ssh" ? "~/.ssh/id_ed25519.pub" : L("Fingerprint or key ID"), text: $text)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Set")) {
                let value = text.trimmingCharacters(in: .whitespaces)
                if value != current { model.set(key, value.isEmpty ? nil : value) }
            }
        } message: {
            Text(format == "ssh" ? L("A public key file on the host, or the key itself.") : L("A key the host’s %@ tool knows.", SigningRow.name(format)))
        }
    }

    private func choose(_ value: String) {
        if value == Self.other {
            text = current
            typing = true
            return
        }
        var writes: [(key: String, value: String?)] = [(key, value.isEmpty ? nil : value)]
        // 選んだ鍵の形式が今の形式と違えば、形式も合わせる。
        if let f = kind(of: value), f != format { writes.append(("gpg.format", f)) }
        model.set(writes)
    }
}

/// SSH 先のファイルのパスの設定（なし／今のファイル／A file…）。git が読むので SSH 先のパスを入れる。
struct PathRow: View {
    let model: RepositorySettingsModel
    let question: String
    var help = ""
    let key: String
    let prompt: String
    private static let pick = "\u{1}file"
    @State private var browsing = false

    private var current: String { model.effective(key)?.value ?? "" }
    /// 欄にはファイルの名前だけ（パスは ⓘ に出る。長いパスで欄が折り返さないように）。
    private func label(_ path: String) -> String { path.isEmpty ? L("None") : L("File: %@", "\((path as NSString).lastPathComponent)") }

    var body: some View {
        SettingRow(model: model, help: help, keys: [key], describe: label) {
            Picker(question, selection: Binding(get: { current }, set: { choose($0) })) {
                Text("None").tag("")
                if !current.isEmpty { Text(label(current)).tag(current) }
                Divider()
                Text("A file…").tag(Self.pick)
            }
            .pickerStyle(.menu)
        }
        .sheet(isPresented: $browsing) {
            HostFilePicker(repository: model.repository, title: question, host: model.host, current: current, prompt: prompt) { value in
                if value != current { model.set(key, value) }
            }
        }
    }

    private func choose(_ value: String) {
        if value == current { return }
        if value == Self.pick {
            browsing = true
        } else if value.isEmpty {
            // 上の段で決めたものは消せないので、ここでは上書きを消す（上の段にあればそれが効く）。
            model.set(key, nil)
        }
    }
}

// MARK: - Commits

/// コミットのメッセージの共有のテンプレート（このアプリの一覧の 1 つ。macOS の Settings > Git と同じ形）。
struct CommitTemplate: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var text: String
}

/// 共有のテンプレートの一覧（この端末。UserDefaults の `commitTemplates`、macOS と同じキー）。Commits のページの
/// Shared Templates で編集し、リポジトリは `amonhen.commitTemplate` に名前を書いて 1 つを選ぶ。
@Observable
final class TemplateLibrary {
    static let shared = TemplateLibrary()
    static let key = "commitTemplates"
    var templates: [CommitTemplate] = UserDefaults.standard.data(forKey: key)
        .flatMap { try? JSONDecoder().decode([CommitTemplate].self, from: $0) } ?? [] {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(templates), forKey: Self.key) }
    }
    func text(named name: String) -> String? { templates.first { $0.name == name }?.text }
}

/// メッセージのテンプレート: なし／共有のテンプレート（`amonhen.commitTemplate` に名前。中身はこのアプリの一覧。
/// Mac で選んだ名前がここになければ、出して外せるだけ）／このリポジトリ専用（`<git dir>/amonhen/commit-template`。
/// git の `commit.template` を向ける）／ファイル（`commit.template`。SSH 先のパス）。
struct CommitsPage: View {
    let model: RepositorySettingsModel
    @State private var draft: String?

    private var saved: String { model.commitTemplate?.text ?? "" }

    var body: some View {
        Form {
            Section(L("Message")) {
                TemplateRow(model: model)
                switch TemplateRow.choice(model) {
                case .own:
                    TextEditor(text: Binding(get: { draft ?? saved }, set: { draft = $0 }))
                        .font(.system(.footnote, design: .monospaced))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .frame(minHeight: 180)
                    HStack {
                        Button("Revert") { draft = nil }.disabled(draft == nil || draft == saved)
                        Spacer()
                        Button(L("Save")) {
                            if let draft { model.saveCommitTemplate(draft) }
                            draft = nil
                        }
                        .disabled(draft == nil || draft == saved || model.writing > 0)
                    }
                    .buttonStyle(.borderless)
                case .shared(let name) where library.text(named: name) == nil:
                    Text(L("“%@” is a shared template on another device. Add one with the same name below to use it here.", name))
                        .font(.caption).foregroundStyle(.secondary)
                case .shared, .file, .none:
                    EmptyView()
                }
            }
            SharedTemplatesSection(library: TemplateLibrary.shared, editing: $editing, hostWide: model.hostWide)
        }
        // シートは Form に付ける（Section に付けると出ない）。
        .sheet(item: Binding(get: { editing.flatMap { id in library.templates.first { $0.id == id } } }, set: { editing = $0?.id })) { t in
            TemplateSheet(library: TemplateLibrary.shared, id: t.id)
        }
    }

    @State private var editing: UUID?

    private var library: TemplateLibrary { TemplateLibrary.shared }
}

/// 共有のテンプレートの一覧（このアプリ。どのリポジトリからも選べる）。名前を押すと編集のシート、左へ払うと消す。
private struct SharedTemplatesSection: View {
    @Bindable var library: TemplateLibrary
    @Binding var editing: UUID?
    var hostWide = false

    var body: some View {
        Section {
            ForEach(library.templates) { t in
                Button { editing = t.id } label: {
                    HStack {
                        Text(t.name.isEmpty ? L("Untitled") : t.name).foregroundStyle(Color.primary)
                        Spacer()
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Color(uiColor: .tertiaryLabel))
                    }
                }
            }
            .onDelete { library.templates.remove(atOffsets: $0) }
            Button {
                let t = CommitTemplate(name: L("Untitled"), text: "")
                library.templates.append(t)
                editing = t.id
            } label: {
                Label("New Template", systemImage: "plus")
            }
        } header: {
            Text("Shared Templates")
        } footer: {
            Text(hostWide
                ? "Templates in this app, for every repository. Choose one above for the host’s repositories that don’t choose their own."
                : "Templates in this app, for every repository. Choose one above as this repository’s message template.")
        }
    }
}

/// テンプレートの名前と本文を書くシート。
private struct TemplateSheet: View {
    @Bindable var library: TemplateLibrary
    let id: UUID
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if let i = library.templates.firstIndex(where: { $0.id == id }) {
                    Section(L("Name")) {
                        TextField("Name", text: $library.templates[i].name)
                            .textInputAutocapitalization(.never)
                    }
                    Section(L("Message")) {
                        TextEditor(text: $library.templates[i].text)
                            .font(.system(.footnote, design: .monospaced))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .frame(minHeight: 200)
                    }
                }
            }
            .navigationTitle("Shared Template")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(L("Done")) { dismiss() } }
            }
        }
    }
}

struct TemplateRow: View {
    let model: RepositorySettingsModel
    static let libraryKey = "amonhen.commitTemplate", fileKey = "commit.template"
    private static let pick = "\u{1}file", own = "\u{1}own"
    @State private var browsing = false

    enum Choice: Equatable { case none, shared(String), own, file(String) }

    private static func rank(_ scope: String) -> Int { ["system": 0, "global": 1, "local": 2, "worktree": 3][scope] ?? 0 }

    static func choice(_ model: RepositorySettingsModel) -> Choice {
        let file = model.effective(fileKey).flatMap { $0.value.isEmpty ? nil : $0 }
        // 共有のテンプレートは、ファイルのほうがリポジトリに近い段で決まっていればファイルに譲る（macOS と同じ）。
        if let shared = model.effective(libraryKey), !shared.value.isEmpty,
           !(file.map { rank($0.scope) > rank(shared.scope) } ?? false) {
            return .shared(shared.value)
        }
        guard let file else { return .none }
        return isOwn(file.value, model) ? .own : .file(file.value)
    }

    private static func isOwn(_ path: String, _ model: RepositorySettingsModel) -> Bool {
        // SSH 先のすべてのリポジトリの段には、リポジトリ専用のテンプレートはない。
        guard !model.hostWide else { return false }
        return path == model.commitTemplate?.path || path.hasSuffix("/amonhen/commit-template")
    }

    private var choice: Choice { Self.choice(model) }
    private var current: String {
        switch choice {
        case .none: ""
        case .shared(let n): "lib:" + n
        case .own: Self.own
        case .file(let f): "file:" + f
        }
    }
    private var decidingKey: String {
        switch choice {
        case .shared: Self.libraryKey
        case .none where model.local(Self.libraryKey) == "": Self.libraryKey
        default: Self.fileKey
        }
    }

    private func describe(_ value: String) -> String {
        if value.isEmpty { return L("None") }
        if TemplateLibrary.shared.text(named: value) != nil { return value }
        if Self.isOwn(value, model) { return L("This repository’s own") }
        return value
    }

    private var templates: [CommitTemplate] { TemplateLibrary.shared.templates }

    var body: some View {
        SettingRow(model: model, help: "", keys: [decidingKey, decidingKey == Self.libraryKey ? Self.fileKey : Self.libraryKey],
                   describe: describe) {
            Picker("Message template", selection: Binding(get: { current }, set: { choose($0) })) {
                Text("None").tag("")
                if case .shared(let n) = choice, !templates.contains(where: { $0.name == n }) {
                    Text(L("Shared: %@", n)).tag("lib:" + n)
                }
                if !templates.isEmpty {
                    Section(L("Shared")) { ForEach(templates) { Text($0.name).tag("lib:" + $0.name) } }
                }
                if !model.hostWide { Text("This repository’s own").tag(Self.own) }
                if case .file(let f) = choice { Text(L("File: %@", "\((f as NSString).lastPathComponent)")).tag("file:" + f) }
                Divider()
                Text("A file…").tag(Self.pick)
            }
            .pickerStyle(.menu)
        }
        .sheet(isPresented: $browsing) {
            let file: String = if case .file(let f) = choice { f } else { "" }
            HostFilePicker(repository: model.repository, title: L("Message template"), host: model.host, current: file,
                           prompt: "~/.gitmessage") { value in
                var writes: [(key: String, value: String?)] = [(Self.fileKey, value)]
                if model.local(Self.libraryKey) != nil { writes.append((Self.libraryKey, nil)) }
                model.set(writes)
            }
        }
    }

    private func choose(_ value: String) {
        if value == current { return }
        if value == Self.own {
            // 専用のファイルがまだなければ空で作る（commit.template もそれを向く）。あれば向け直すだけ。
            if let t = model.commitTemplate, t.text != nil {
                model.set(Self.fileKey, t.path)
            } else {
                model.saveCommitTemplate("")
            }
            if model.local(Self.libraryKey) != nil { model.set(Self.libraryKey, nil) }
        } else if value == Self.pick {
            browsing = true
        } else if value.hasPrefix("lib:") {
            var writes: [(key: String, value: String?)] = [(Self.libraryKey, String(value.dropFirst(4)))]
            if model.local(Self.fileKey) != nil { writes.append((Self.fileKey, nil)) }
            model.set(writes)
        } else if value.isEmpty {
            var writes: [(key: String, value: String?)] = []
            if model.local(Self.fileKey) != nil { writes.append((Self.fileKey, nil)) }
            // 広い段で共有のテンプレートを選んでいれば、この段では空にして打ち消す（git は amonhen.* を読まない）。
            if let shared = model.inherited(Self.libraryKey)?.value, !shared.isEmpty {
                if model.local(Self.libraryKey) != "" { writes.append((Self.libraryKey, "")) }
            } else if model.local(Self.libraryKey) != nil {
                writes.append((Self.libraryKey, nil))
            }
            model.set(writes)
        }
    }
}
