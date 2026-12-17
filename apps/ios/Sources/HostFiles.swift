import AmonhenKit
import SwiftUI

/// SSH 先のフォルダの中身（エンジンの `listDirectory`。macOS の FilePicker と同じ形）。
struct HostFolder: Decodable, Sendable {
    struct Entry: Decodable, Sendable, Hashable {
        let name: String
        /// `folder`・`file`・`other`（シンボリックリンクなら、その先の種類）。
        let kind: String
        let link: Bool
        var isFolder: Bool { kind == "folder" }
    }

    let path: String
    let home: String?
    let entries: [Entry]
}

/// SSH 先のファイルを選ぶシート（macOS のパスを選ぶシートの代わり）。フォルダを押すと中へ進み、ファイルを押すと
/// それに決める。パスを打つこともできる（`~` で始めればそのまま書く）。最初は今の値のあるフォルダ、なければホーム。
struct HostFilePicker: View {
    let repository: Repository
    let title: String
    let host: String?
    /// 今の値（そのフォルダから始め、そのファイルに印を付ける）。
    let current: String
    let prompt: String
    /// フォルダを選ぶ（ファイルは押せない。「Choose」で今のフォルダに決める。最初は今の値のフォルダそのもの）。
    var choosesFolder = false
    /// 絶対パスで返す（`~/…` と書かない。SSH 先のエンジンの場所など、シェルを通らずに使う値）。
    var absolute = false
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path: [String] = []
    @State private var start: String?
    @State private var typing = false
    @State private var text = ""
    /// 隠しファイルを出すか（進んだ先のフォルダでも同じ）。
    @State private var showHidden = false

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let start {
                    // 最初のフォルダだけ「..」で上へ（そのフォルダに替える。進んだ先は戻るボタンで戻る）。
                    HostFolderList(repository: repository, path: start, current: current, showHidden: $showHidden,
                                   choosesFolder: choosesFolder, absolute: absolute, orHome: true, up: { self.start = $0 }, pick: pick)
                        .id(start)
                } else {
                    ProgressView()
                }
            }
            .navigationDestination(for: String.self) { folder in
                HostFolderList(repository: repository, path: folder, current: current, showHidden: $showHidden,
                               choosesFolder: choosesFolder, absolute: absolute, pick: pick)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("Type a Path…") {
                        text = current
                        typing = true
                    }
                }
            }
        }
        .task {
            guard start == nil else { return }
            // 今の値のあるフォルダ（`~/x` は `~`）。読めなければホーム。
            let parent = current.isEmpty ? "~" : choosesFolder ? current : (current as NSString).deletingLastPathComponent
            start = parent.isEmpty ? "~" : parent
        }
        .alert(title, isPresented: $typing) {
            TextField(prompt, text: $text)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button(L("Cancel"), role: .cancel) {}
            Button(L("Set")) {
                let value = text.trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { pick(value) }
            }
        } message: {
            Text(host.map { L("A path on %@.", $0) } ?? L("A path."))
        }
    }

    private func pick(_ value: String) {
        onPick(value)
        dismiss()
    }
}

/// 1 つのフォルダの中身。フォルダが先、名前の順。
private struct HostFolderList: View {
    let repository: Repository
    let path: String
    let current: String
    @Binding var showHidden: Bool
    var choosesFolder = false
    var absolute = false
    /// 読めなければホームを出す（最初のフォルダ。今の値のフォルダがもうないとき）。
    var orHome = false
    /// 上のフォルダへ（最初のフォルダのときだけ）。
    var up: ((String) -> Void)?
    let pick: (String) -> Void
    @State private var folder: HostFolder?
    @State private var problem: String?

    private var entries: [HostFolder.Entry] {
        (folder?.entries ?? [])
            .filter { showHidden || !$0.name.hasPrefix(".") }
            .sorted { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) }
    }

    private func full(_ name: String) -> String {
        let base = folder?.path ?? path
        return base.hasSuffix("/") ? base + name : base + "/" + name
    }

    /// `~` の下なら `~/…` と書く（git の設定にそのまま書くと、別の利用者・機械でも同じところを指す）。
    private func written(_ name: String) -> String { tilde(full(name)) }

    private func tilde(_ p: String) -> String {
        if absolute { return p }
        if let home = folder?.home, p == home { return "~" }
        if let home = folder?.home, p.hasPrefix(home + "/") { return "~" + p.dropFirst(home.count) }
        return p
    }

    private var isCurrent: (String) -> Bool {
        { name in !current.isEmpty && (current == full(name) || current == written(name)) }
    }

    var body: some View {
        List {
            if let problem {
                Text(problem).foregroundStyle(.secondary)
            }
            if let up, let folder, folder.path != "/" {
                Button {
                    up((folder.path as NSString).deletingLastPathComponent)
                } label: {
                    Label("..", systemImage: "arrow.turn.left.up")
                }
            }
            ForEach(entries, id: \.self) { entry in
                if entry.isFolder {
                    NavigationLink(value: full(entry.name)) {
                        Label(entry.name, systemImage: entry.link ? "folder.badge.questionmark" : "folder")
                    }
                } else if choosesFolder {
                    Label(entry.name, systemImage: "doc").foregroundStyle(.secondary)
                } else {
                    Button {
                        pick(written(entry.name))
                    } label: {
                        HStack {
                            Label(entry.name, systemImage: "doc")
                                .foregroundStyle(entry.kind == "file" ? Color.primary : Color.secondary)
                            Spacer()
                            if isCurrent(entry.name) { Image(systemName: "checkmark").foregroundStyle(.tint) }
                        }
                    }
                }
            }
        }
        .overlay { if folder == nil, problem == nil { ProgressView() } }
        .navigationTitle(folder.map { ($0.path as NSString).lastPathComponent }.flatMap { $0.isEmpty ? "/" : $0 } ?? path)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .bottomBar) {
                Toggle("Hidden Files", isOn: $showHidden).toggleStyle(.button)
            }
            if choosesFolder, let folder {
                ToolbarItem(placement: .confirmationAction) { Button(L("Choose")) { pick(tilde(folder.path)) } }
            }
        }
        .task(id: path) { await load() }
    }

    private func load() async {
        let repository = repository
        let path = path
        let orHome = orHome
        let result = await Task.detached(priority: .userInitiated) {
            let list = { (p: String) in Result { try repository.info(["op": "listDirectory", "path": p], as: HostFolder.self) } }
            let first = list(path)
            if case .failure = first, orHome, path != "~" { return list("~") }
            return first
        }.value
        switch result {
        case let .success(f): folder = f
        case let .failure(error): problem = "\(error)"
        }
    }
}
