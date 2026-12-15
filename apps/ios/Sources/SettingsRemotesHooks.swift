import AmonhenKit
import Observation
import SwiftUI

/// Repository Settings の Remotes と Hooks · LFS のページ（macOS の RemotesTab・RemoteSheet・HooksLFSPage と同じ
/// 質問と文言）。

struct RemoteEntry: Decodable, Hashable, Identifiable {
    let name: String
    let fetchUrl: String
    let pushUrl: String
    var id: String { name }

    /// URL の先が何か: GitHub・GitLab などのサービス、パス、SSH 先、それ以外はホスト名。
    static func kind(of url: String) -> String {
        let lower = url.lowercased()
        for (host, name) in [("github.com", "GitHub"), ("gitlab", "GitLab"), ("bitbucket", "Bitbucket"), ("codeberg", "Codeberg")]
        where lower.contains(host) {
            return name
        }
        if lower.hasPrefix("/") || lower.hasPrefix("./") || lower.hasPrefix("../") || lower.hasPrefix("~") || lower.hasPrefix("file://") {
            return L("A path")
        }
        // Windows のドライブ（C:/x・C:\x）は git でもパス。
        let chars = Array(url.prefix(2))
        if chars.count == 2, chars[0].isASCII, chars[0].isLetter, chars[1] == ":" { return L("A path") }
        if lower.hasPrefix("ssh://") || lower.hasPrefix("git+ssh://"), let host = URL(string: url)?.host {
            return L("SSH host %@", "\(host)")
        }
        // scp の形（user@host:path）。
        if !lower.contains("://"), let colon = url.firstIndex(of: ":") {
            let left = url[..<colon]
            return "SSH host \(left.split(separator: "@").last.map(String.init) ?? String(left))"
        }
        if let host = URL(string: url)?.host { return host }
        return url.isEmpty ? "" : L("Other")
    }
}

struct HookEntry: Decodable, Hashable, Identifiable {
    let name: String
    let enabled: Bool
    var id: String { name }

    /// git が呼ぶフックの名前（`git help hooks` の順。コアの一覧と同じ）。
    static let allNames = [
        "applypatch-msg", "pre-applypatch", "post-applypatch", "pre-commit", "pre-merge-commit",
        "prepare-commit-msg", "commit-msg", "post-commit", "pre-rebase", "post-checkout", "post-merge",
        "pre-push", "pre-receive", "update", "proc-receive", "post-receive", "post-update",
        "reference-transaction", "push-to-checkout", "pre-auto-gc", "post-rewrite", "sendemail-validate",
        "fsmonitor-watchman", "p4-changelist", "p4-prepare-changelist", "p4-post-changelist",
        "p4-pre-submit", "post-index-change",
    ]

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
}

extension RepositorySettingsModel {
    func changeRemote(_ changes: [[String: Any]], failure: String) {
        run(changes.map { ["op": "changeRemote", "change": $0] }, failure: failure)
    }

    func setHookEnabled(_ name: String, _ enabled: Bool) {
        run([["op": "setHookEnabled", "name": name, "enabled": enabled]], failure: "Couldn’t Change the Hook")
    }

    /// フックの雛形（`#!/bin/sh`）を置き、実行できるようにする。
    func createHook(_ name: String, then: @escaping () -> Void) {
        run([["op": "createHook", "name": name]], failure: "Couldn’t Create the Hook") { if case .success = $0 { then() } }
    }

    /// フックの中身を書き換える（実行の許可はそのまま）。
    func saveHook(_ name: String, _ text: String, then: @escaping (_ saved: Bool) -> Void) {
        run([["op": "saveHook", "name": name, "text": text]], failure: "Couldn’t Save the Hook") {
            if case .success = $0 { then(true) } else { then(false) }
        }
    }

    /// `git lfs track`（`track` が false なら `untrack`）。
    func lfsTrack(_ pattern: String, _ track: Bool) {
        run([["op": "lfsTrack", "pattern": pattern, "track": track]], failure: track ? "Couldn’t Track the Pattern" : "Couldn’t Remove the Pattern")
    }

    /// フックの中身（なければ nil）。裏で読んで `then` に。
    func hookText(_ name: String, then: @escaping (String?) -> Void) {
        struct Hook: Decodable { let text: String? }
        let repository = repository
        DispatchQueue.global(qos: .userInitiated).async {
            let text = (try? repository.info(["op": "hook", "name": name], as: Hook.self))?.text
            DispatchQueue.main.async { then(text) }
        }
    }

    /// `git ls-remote` でつないでみる（SSH 先のリポジトリなら SSH 先から）。
    func checkRemote(_ url: String, then: @escaping (Result<String, Error>) -> Void) {
        struct Check: Decodable { let branches: Int; let tags: Int; let head: String? }
        let repository = repository
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                let c = try repository.info(["op": "checkRemote", "url": url], as: Check.self)
                return L("Reachable: %ld branches, %ld tags", Int(c.branches), Int(c.tags)) + (c.head.map { L(", HEAD at %@", "\($0)") } ?? "")
            }
            DispatchQueue.main.async { then(result) }
        }
    }
}

// MARK: - Remotes

struct RemotesPage: View {
    let model: RepositorySettingsModel
    /// 開いているシート（編集ならそのリモート、追加なら nil のリモート）。
    @State private var sheet: SheetTarget?
    @State private var pruning: String?
    @State private var removing: String?

    struct SheetTarget: Identifiable {
        let remote: RemoteEntry?
        var id: String { remote?.name ?? "" }
    }

    var body: some View {
        List {
            Section {
                ForEach(model.remotes) { remote in
                    Button { sheet = SheetTarget(remote: remote) } label: { cell(remote) }
                        .foregroundStyle(Color.primary)
                        .swipeActions {
                            Button(L("Remove"), role: .destructive) { removing = remote.name }
                            Button("Prune") { pruning = remote.name }.tint(.orange)
                        }
                        .contextMenu {
                            Button(L("Edit…"), systemImage: "pencil") { sheet = SheetTarget(remote: remote) }
                            Button("Prune…", systemImage: "scissors") { pruning = remote.name }
                            Divider()
                            Button(L("Remove…"), systemImage: "trash", role: .destructive) { removing = remote.name }
                        }
                }
                if model.remotes.isEmpty, model.loaded {
                    Text("No remotes.").foregroundStyle(.secondary)
                }
            } footer: {
                Text("Prune removes remote-tracking branches that no longer exist on the remote.")
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { sheet = SheetTarget(remote: nil) } label: { Image(systemName: "plus") }
                    .accessibilityLabel(L("Add Remote"))
            }
        }
        .sheet(item: $sheet) { target in
            RemoteSheetView(model: model, remote: target.remote, apply: { model.changeRemote($0, failure: $1) }) { removing = $0 }
        }
        .alert(pruning.map { L("Prune %@?", "\($0)") } ?? "", isPresented: Binding(get: { pruning != nil }, set: { if !$0 { pruning = nil } })) {
            Button(L("Cancel"), role: .cancel) {}
            Button("Prune", role: .destructive) {
                if let pruning { model.changeRemote([["kind": "prune", "name": pruning]], failure: "Couldn’t Prune") }
            }
        } message: {
            Text("Removes the remote-tracking branches whose branches are gone from \(pruning ?? "") (git remote prune). This can’t be undone.")
        }
        .alert(removing.map { L("Remove %@?", "\($0)") } ?? "", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })) {
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Remove Remote"), role: .destructive) {
                if let removing { model.changeRemote([["kind": "remove", "name": removing]], failure: "Couldn’t Remove the Remote") }
            }
        } message: {
            Text("This removes the remote’s settings and its remote-tracking branches (\(removing ?? "")/…). The remote repository isn’t touched. This can’t be undone.")
        }
    }

    private func cell(_ remote: RemoteEntry) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(remote.name).font(.headline)
                Spacer()
                Text(RemoteEntry.kind(of: remote.fetchUrl)).font(.caption).foregroundStyle(.secondary)
            }
            Text(remote.fetchUrl).font(.system(.footnote, design: .monospaced)).lineLimit(2)
            if remote.pushUrl != remote.fetchUrl {
                Text("Push: \(remote.pushUrl)").font(.system(.footnote, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2)
            }
        }
    }
}

/// リモートの追加・編集のシート: 名前、fetch の URL、push の URL（空なら fetch と同じ）、URL の先が何か、保存する前の
/// 接続の確認。編集なら、ここから消すこともできる。設定のページとサイドバーの長押しから出す。
struct RemoteSheetView: View {
    let model: RepositorySettingsModel
    let remote: RemoteEntry?
    /// 書く変更（`changeRemote` の中身）と、失敗したときの題。
    let apply: ([[String: Any]], String) -> Void
    /// 消すのを確かめてもらう（シートを閉じてから、ページで聞く）。
    let remove: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var fetchUrl: String
    @State private var pushUrl: String
    @State private var checking = false
    @State private var checkResult: (text: String, ok: Bool)?

    init(model: RepositorySettingsModel, remote: RemoteEntry?, apply: @escaping ([[String: Any]], String) -> Void,
         remove: @escaping (String) -> Void) {
        self.model = model
        self.remote = remote
        self.apply = apply
        self.remove = remove
        _name = State(initialValue: remote?.name ?? "origin")
        _fetchUrl = State(initialValue: remote?.fetchUrl ?? "")
        _pushUrl = State(initialValue: remote.map { $0.pushUrl == $0.fetchUrl ? "" : $0.pushUrl } ?? "")
    }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }
    private var canSave: Bool { !trimmed(name).isEmpty && !trimmed(fetchUrl).isEmpty && !checking }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    field(L("Name"), $name, prompt: "origin")
                    field(L("Fetch URL"), $fetchUrl, prompt: "git@host:owner/repo.git")
                    field(L("Push URL"), $pushUrl, prompt: L("Same as the fetch URL"))
                    LabeledContent("Points to", value: RemoteEntry.kind(of: fetchUrl))
                }
                Section {
                    Button(L("Check Connection")) { check() }.disabled(trimmed(fetchUrl).isEmpty || checking)
                    if checking {
                        HStack { ProgressView(); Text("Connecting…").foregroundStyle(.secondary) }
                    } else if let r = checkResult {
                        Text(r.text).foregroundStyle(r.ok ? Color.green : Color.red)
                    }
                }
                if let remote {
                    Section {
                        Button(L("Remove…"), role: .destructive) {
                            dismiss()
                            remove(remote.name)
                        }
                    }
                }
            }
            .navigationTitle(remote == nil ? L("Add Remote") : L("Edit Remote"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(remote == nil ? L("Add") : L("Save")) { save() }.disabled(!canSave)
                }
            }
        }
    }

    private func field(_ label: String, _ text: Binding<String>, prompt: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label, text: text, prompt: Text(prompt))
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
        }
    }

    private func check() {
        checking = true
        checkResult = nil
        model.checkRemote(trimmed(fetchUrl)) { result in
            checking = false
            switch result {
            case let .success(text): checkResult = (text, true)
            case let .failure(error): checkResult = ("\(error)", false)
            }
        }
    }

    /// 書く命令を組んで実行し、閉じる。
    private func save() {
        let name = trimmed(name), fetch = trimmed(fetchUrl), push = trimmed(pushUrl)
        var changes: [[String: Any]] = []
        if let remote {
            if remote.name != name { changes.append(["kind": "rename", "from": remote.name, "to": name]) }
            if remote.fetchUrl != fetch { changes.append(["kind": "setUrl", "name": name, "url": fetch]) }
            let hadPush = remote.pushUrl != remote.fetchUrl ? remote.pushUrl : ""
            if hadPush != push { changes.append(["kind": "setPushUrl", "name": name, "url": push.isEmpty ? NSNull() : push]) }
        } else {
            changes.append(["kind": "add", "name": name, "url": fetch])
            if !push.isEmpty { changes.append(["kind": "setPushUrl", "name": name, "url": push]) }
        }
        apply(changes, remote == nil ? "Couldn’t Add the Remote" : "Couldn’t Change the Remote")
        dismiss()
    }
}

// MARK: - Hooks · LFS

/// フックは名前・いつ動くか・有効（実行の許可）の一覧で、押すと中身を見る。LFS は git-lfs の有無、`.gitattributes` の
/// 追跡パターン（Track Pattern… とスワイプで外す）、LFS にあるファイルの数。
struct HooksLFSPage: View {
    let model: RepositorySettingsModel
    @State private var creating = false
    @State private var tracking = false
    @State private var pattern = ""
    @State private var showing: HookName?

    struct HookName: Identifiable { let name: String; var id: String { name } }

    var body: some View {
        List {
            Section {
                ForEach(model.hooks) { hook in
                    HStack {
                        Button { showing = HookName(name: hook.name) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(hook.name).font(.system(.body, design: .monospaced)).foregroundStyle(Color.primary)
                                let when = HookEntry.when(hook.name)
                                if !when.isEmpty { Text(when).font(.caption).foregroundStyle(Color(uiColor: .secondaryLabel)) }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        Toggle(L("Enabled"), isOn: Binding(get: { hook.enabled }, set: { model.setHookEnabled(hook.name, $0) }))
                            .labelsHidden()
                            .disabled(model.writing > 0)
                    }
                }
                if model.hooks.isEmpty, model.loaded {
                    Text(model.hooksPath.map { $0.hasPrefix("/") || $0.hasPrefix("~")
                        ? L("core.hooksPath (%@) is outside the working tree, so its contents can’t be shown.", "\($0)")
                        : L("No hooks. .sample files aren’t counted.") } ?? L("No hooks. .sample files aren’t counted."))
                        .foregroundStyle(.secondary)
                }
                Button(L("Create Hook…")) { creating = true }
                    .disabled(model.hooks.count == HookEntry.allNames.count || model.writing > 0)
            } header: {
                Text("Hooks")
            } footer: {
                Text("Location: \(model.hooksPath.map { "core.hooksPath = \($0)" } ?? ".git/hooks"). The switch is the executable bit: git runs only executable hooks.")
            }
            Section {
                if model.lfs {
                    Text(model.lfsFiles.map { L("Installed. %ld files are in LFS.", Int($0)) } ?? L("Installed (filter.lfs is set)"))
                } else {
                    Text("Not installed. Install git-lfs on the host and run git lfs install.")
                        .foregroundStyle(model.lfsPatterns.isEmpty ? Color.secondary : Color.orange)
                }
                ForEach(model.lfsPatterns, id: \.self) { pattern in
                    Text(pattern).font(.system(.body, design: .monospaced))
                        .swipeActions {
                            if model.lfs {
                                Button(L("Remove"), role: .destructive) { model.lfsTrack(pattern, false) }
                            }
                        }
                }
                if model.lfsPatterns.isEmpty, model.loaded {
                    Text("No LFS patterns in .gitattributes.").foregroundStyle(.secondary)
                }
                Button(L("Track Pattern…")) { pattern = ""; tracking = true }.disabled(!model.lfs || model.writing > 0)
            } header: {
                Text("LFS")
            }
        }
        .sheet(item: $showing) { hook in
            NavigationStack {
                HookScriptView(model: model, name: hook.name) { showing = nil }
            }
        }
        .confirmationDialog(L("Create Hook"), isPresented: $creating, titleVisibility: .visible) {
            let present = Set(model.hooks.map(\.name))
            ForEach(HookEntry.allNames.filter { !present.contains($0) }, id: \.self) { name in
                let when = HookEntry.when(name)
                Button(when.isEmpty ? name : "\(name) — \(when)") {
                    model.createHook(name) { showing = HookName(name: name) }
                }
            }
        } message: {
            Text("Puts a #!/bin/sh skeleton in place and makes it executable.")
        }
        .alert(L("Track Pattern"), isPresented: $tracking) {
            TextField("*.psd", text: $pattern)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Track")) {
                let p = pattern.trimmingCharacters(in: .whitespaces)
                if !p.isEmpty { model.lfsTrack(p, true) }
            }
        } message: {
            Text("Files matching the pattern are stored in LFS from now on (git lfs track).")
        }
    }
}

/// フックの中身を見て書き換える（macOS は外のエディタで開く。iOS では SSH 先のファイルをここで直す）。
/// Save で書き、実行の許可（Enabled）はそのまま。書き換えた後は、閉じる前に捨てるか確かめる。
private struct HookScriptView: View {
    let model: RepositorySettingsModel
    let name: String
    let close: () -> Void
    @State private var original: String?
    @State private var text = ""
    @State private var loaded = false
    @State private var saving = false
    @State private var confirmingDiscard = false

    private var changed: Bool { original != nil && text != original }

    var body: some View {
        Group {
            if original != nil {
                TextEditor(text: $text)
                    .font(.system(.footnote, design: .monospaced))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .padding(.horizontal, 8)
            } else {
                Text(loaded ? "Can’t read the hook." : "")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(changed)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(changed ? L("Cancel") : L("Done")) { changed ? (confirmingDiscard = true) : close() }
            }
            if original != nil {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Save")) {
                        saving = true
                        model.saveHook(name, text) { saved in
                            saving = false
                            if saved { close() }
                        }
                    }
                    .disabled(!changed || saving)
                }
            }
        }
        .confirmationDialog(L("Discard your changes to %@?", name), isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button(L("Discard Changes"), role: .destructive) { close() }
        }
        .onAppear {
            model.hookText(name) {
                original = $0
                text = $0 ?? ""
                loaded = true
            }
        }
    }
}
