import AmonhenKit
import SwiftUI

/// SSH 先のフォルダの中身（エンジンの `listDirectory`。macOS の FilePicker と同じ形）。
struct HostFolder: Decodable, Sendable {
    struct Entry: Decodable, Sendable, Hashable {
        let name: String
        /// `folder`・`file`・`other`（シンボリックリンクなら、その先の種類）。
        let kind: String
        let link: Bool
        /// `.git` のあるフォルダか（古いエンジンは送らない）。
        var repository = false
        /// 実行できるファイルか（古いエンジンは送らない）。
        var executable = false
        var isFolder: Bool { kind == "folder" }

        private enum CodingKeys: String, CodingKey { case name, kind, link, repository, executable }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            name = try c.decode(String.self, forKey: .name)
            kind = try c.decode(String.self, forKey: .kind)
            link = try c.decode(Bool.self, forKey: .link)
            repository = try c.decodeIfPresent(Bool.self, forKey: .repository) ?? false
            executable = try c.decodeIfPresent(Bool.self, forKey: .executable) ?? false
        }
    }

    let path: String
    let home: String?
    let entries: [Entry]
}

/// SSH 先のファイルを選ぶシート（macOS のパスを選ぶシートの代わり）。幅のあるとき（iPad）は macOS と同じカラム表示
/// （`HostColumnPicker`）。狭いとき（iPhone）は 1 つずつのフォルダで、フォルダを押すと中へ進み、ファイルを押すと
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
    /// 実行できるファイルだけを選べる（ほかのファイルは薄く出す。macOS の `.executable`）。
    var executables = false
    /// すぐ行けるフォルダ（`/usr/local/bin` など、ふだん見えない所。macOS の places）。
    var places: [String] = []
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var path: [String] = []
    @State private var start: String?
    @State private var typing = false
    @State private var text = ""
    /// 隠しファイルを出すか（進んだ先のフォルダでも同じ）。
    @State private var showHidden = false

    var body: some View {
        // シートの中は iPad でも幅が compact なので、窓の幅で決め、シートを大きく出す。
        GeometryReader { geometry in
            if geometry.size.width >= 600 {
                HostColumnPicker(repository: repository, title: title, host: host, current: current, prompt: prompt,
                                 choosesFolder: choosesFolder, absolute: absolute, executables: executables,
                                 places: places, onPick: onPick)
            } else {
                stack
            }
        }
        .modifier(PageSizing(enabled: UIDevice.current.userInterfaceIdiom == .pad))
    }

    /// プログラムを選ぶときにすぐ行けるフォルダ（macOS の SSH 先のプログラムと同じ）。
    static let programPlaces = ["/usr/local/bin", "/usr/bin", "~/.local/bin", "~/bin"]

    private var stack: some View {
        NavigationStack(path: $path) {
            Group {
                if let start {
                    // 最初のフォルダだけ「..」で上へ（そのフォルダに替える。進んだ先は戻るボタンで戻る）。
                    HostFolderList(repository: repository, path: start, current: current, showHidden: $showHidden,
                                   choosesFolder: choosesFolder, absolute: absolute, executables: executables, orHome: true,
                                   up: { self.start = $0 }, pick: pick)
                        .id(start)
                } else {
                    ProgressView()
                }
            }
            .navigationDestination(for: String.self) { folder in
                HostFolderList(repository: repository, path: folder, current: current, showHidden: $showHidden,
                               choosesFolder: choosesFolder, absolute: absolute, executables: executables, pick: pick)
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
    var executables = false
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
                } else if choosesFolder || (executables && !entry.executable) {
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

/// iPad では、シートを大きく（カラム表示が入るように）。
private struct PageSizing: ViewModifier {
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled, #available(iOS 18.0, *) {
            content.presentationSizing(.page)
        } else {
            content
        }
    }
}

/// パスの祖先（根から順に、そのパスまで）。`/a/b` は `/`・`/a`・`/a/b`、`C:\a` は `C:\`・`C:\a`。
func hostAncestors(_ path: String) -> [String] {
    let windows = path.range(of: #"^[A-Za-z]:[/\\]"#, options: .regularExpression) != nil
    let separator: Character = windows && path.contains("\\") ? "\\" : "/"
    let root = windows ? String(path.prefix(3)) : "/"
    var result = [root]
    var current = root
    for part in path.dropFirst(root.count).split(separator: separator) where !part.isEmpty {
        current = current.hasSuffix(String(separator)) ? current + part : current + String(separator) + part
        result.append(current)
    }
    return result
}

/// カラム表示で選ぶときのモデル（macOS の `FilePickerModel` の SSH 先の分）。`/` から選んだところまでの列。
@Observable @MainActor
final class HostColumnsModel {
    struct Column: Identifiable {
        let path: String
        var folder: HostFolder?
        var error: String?
        var selected: String?
        var id: String { path }
    }

    let repository: Repository
    let choosesFolder: Bool
    let absolute: Bool
    var columns: [Column] = []
    var home: String?
    var field = ""
    /// 列で選んだものとして欄に出したパス（欄がこれのままなら、打っていない）。
    private var shown = ""
    /// 欄に打ったか（打っていなければ、欄の中でも ←→ で列を動かす）。
    var edited: Bool { field != shown }

    private func show(_ path: String) {
        field = path
        shown = path
    }
    var showHidden = false
    var problem: String?
    /// 打ち込んだパスへ行ったたびに増える（列を、選んだものが見えるところまで送る）。
    var reveal = 0
    private var generation = 0

    let executables: Bool

    init(repository: Repository, choosesFolder: Bool, absolute: Bool, executables: Bool) {
        self.repository = repository
        self.choosesFolder = choosesFolder
        self.absolute = absolute
        self.executables = executables
    }

    /// 選べるもの（macOS の `selectable`）。
    func selectable(_ entry: HostFolder.Entry) -> Bool {
        if choosesFolder { return entry.isFolder }
        return entry.kind == "file" && (!executables || entry.executable)
    }

    /// 押せるもの（フォルダは中を出す）。
    func enabled(_ entry: HostFolder.Entry) -> Bool { entry.isFolder || selectable(entry) }

    // キーボード（Finder のカラム表示と同じ）: ↑↓ で列の中、→ でフォルダの中、← で上の列。

    func move(_ delta: Int) {
        let index = max(activeIndex, 0)
        guard index < columns.count else { return }
        let entries = visible(columns[index]).filter(enabled)
        guard !entries.isEmpty else { return }
        let at = columns[index].selected.flatMap { name in entries.firstIndex { $0.name == name } }
        let next = at.map { min(max($0 + delta, 0), entries.count - 1) } ?? (delta > 0 ? 0 : entries.count - 1)
        select(entries[next], in: index)
    }

    func enter() {
        guard let last = columns.last, last.selected == nil, columns.count >= 2,
              columns[columns.count - 2].selected != nil,
              let first = visible(last).first(where: enabled) else { return }
        select(first, in: columns.count - 1)
    }

    func back() {
        let index = activeIndex
        guard index > 0, index < columns.count else { return }
        generation += 1
        columns.removeSubrange((index + 1)...)
        columns[index].selected = nil
        show(written(columns[index].path))
    }

    private func list(_ path: String) async -> Result<HostFolder, Error> {
        let repository = repository
        return await Task.detached(priority: .userInitiated) {
            Result { try repository.info(["op": "listDirectory", "path": path], as: HostFolder.self) }
        }.value
    }

    func join(_ folder: String, _ name: String) -> String {
        let separator = folder.range(of: #"^[A-Za-z]:\\"#, options: .regularExpression) != nil ? "\\" : "/"
        return folder.hasSuffix(separator) ? folder + name : folder + separator + name
    }

    /// `~/…` と書く（`absolute` でなければ）。
    func written(_ p: String) -> String {
        if absolute { return p }
        if let home, p == home { return "~" }
        if let home, p.hasPrefix(home + "/") { return "~" + p.dropFirst(home.count) }
        return p
    }

    func visible(_ column: Column) -> [HostFolder.Entry] {
        (column.folder?.entries ?? [])
            .filter { showHidden || !$0.name.hasPrefix(".") }
            .sorted { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) }
    }

    /// 最後に選んだ列（そこだけ強い色で。Finder と同じ）。
    var activeIndex: Int {
        columns.last?.selected != nil ? columns.count - 1 : columns.count - 2
    }

    /// 選んだもの（ファイルを選ぶなら選んだファイル、フォルダを選ぶなら最後の列のフォルダ）。
    var chosen: String? {
        guard let last = columns.last, last.folder != nil else { return nil }
        if choosesFolder { return last.path }
        guard let file = last.selected,
              let entry = last.folder?.entries.first(where: { $0.name == file }), selectable(entry) else { return nil }
        return join(last.path, file)
    }

    /// `path`（`~` 可）へ行く。ファイルならそのフォルダへ行って選ぶ。読めなければ `fallback` へ。
    func go(_ target: String, fallback: String? = nil) {
        generation += 1
        let generation = generation
        problem = nil
        Task {
            var file: String?
            var result = await list(target)
            if case .failure = result, !choosesFolder {
                // ファイルかもしれない: そのフォルダを読んで、そのファイルを選ぶ。
                let parent = (target as NSString).deletingLastPathComponent
                let parentResult = await list(parent.isEmpty ? "~" : parent)
                if case let .success(f) = parentResult,
                   f.entries.contains(where: { $0.name == (target as NSString).lastPathComponent }) {
                    file = (target as NSString).lastPathComponent
                    result = parentResult
                }
            }
            guard generation == self.generation else { return }
            guard case let .success(folder) = result else {
                if case let .failure(error) = result { problem = "\(error)" }
                if let fallback { go(fallback) }
                return
            }
            if let h = folder.home { home = h }
            // 根からそのフォルダまでの列を読む。
            let paths = hostAncestors(folder.path)
            var built: [Column] = []
            for (i, p) in paths.enumerated() {
                let f: HostFolder? = i == paths.count - 1 ? folder : (try? await list(p).get())
                guard generation == self.generation else { return }
                let next = i + 1 < paths.count ? (paths[i + 1] as NSString).lastPathComponent : file
                built.append(Column(path: f?.path ?? p, folder: f, error: f == nil ? L("Couldn’t read this folder.") : nil,
                                    selected: next))
            }
            columns = built
            show(written(chosen ?? folder.path))
            reveal += 1
        }
    }

    /// 列 `index` の `entry` を選ぶ（フォルダなら右に中身の列を出す）。
    func select(_ entry: HostFolder.Entry, in index: Int) {
        guard index < columns.count else { return }
        generation += 1
        columns.removeSubrange((index + 1)...)
        columns[index].selected = entry.name
        problem = nil
        let path = join(columns[index].path, entry.name)
        guard entry.isFolder else {
            show(written(path))
            return
        }
        show(written(path))
        columns.append(Column(path: path))
        let generation = generation
        Task {
            let result = await list(path)
            guard generation == self.generation, let i = columns.firstIndex(where: { $0.path == path }) else { return }
            switch result {
            case let .success(f): columns[i].folder = f
            case let .failure(error): columns[i].error = "\(error)"
            }
        }
    }
}

/// カラム表示で SSH 先のファイル・フォルダを選ぶ（幅のあるとき。macOS の FilePicker と同じ形）。上にパスの欄
/// （打ち込んで ⏎ でそこへ行く）とホーム、下に `/` から選んだところまでの列。リポジトリは緑の印。
struct HostColumnPicker: View {
    let repository: Repository
    let title: String
    let host: String?
    let current: String
    let prompt: String
    let choosesFolder: Bool
    let absolute: Bool
    let executables: Bool
    let places: [String]
    let onPick: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var model: HostColumnsModel?
    /// パスの欄で打っているか（打っている間は欄が矢印を受ける。列を押すと列に戻す）。
    @FocusState private var typing: Bool
    private let columnWidth: CGFloat = 230

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                if let model {
                    content(model)
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .padding(.horizontal)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Choose")) {
                        if let chosen = model?.chosen { pick(model?.written(chosen) ?? chosen) }
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model?.chosen == nil)
                }
            }
        }
        .task {
            guard model == nil else { return }
            let m = HostColumnsModel(repository: repository, choosesFolder: choosesFolder, absolute: absolute,
                                     executables: executables)
            m.field = current
            model = m
            m.go(current.isEmpty ? "~" : current, fallback: "~")
        }
    }

    @ViewBuilder private func content(_ model: HostColumnsModel) -> some View {
        @Bindable var model = model
        if let host {
            Text(L("A path on %@.", host)).font(.footnote).foregroundStyle(.secondary)
        }
        HStack(spacing: 8) {
            TextField(prompt, text: $model.field)
                .focused($typing)
                // 1 行の欄では上下の矢印は要らないので、列の中を動かす（iPad はキーを押すと欄に focus が移る）。
                .onKeyPress(.upArrow) { model.move(-1); return .handled }
                .onKeyPress(.downArrow) { model.move(1); return .handled }
                .onKeyPress(.rightArrow) {
                    guard !model.edited else { return .ignored }
                    model.enter()
                    return .handled
                }
                .onKeyPress(.leftArrow) {
                    guard !model.edited else { return .ignored }
                    model.back()
                    return .handled
                }
                .font(.system(.body, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onSubmit {
                    let value = model.field.trimmingCharacters(in: .whitespaces)
                    if !value.isEmpty { model.go(value) }
                }
            Button { model.go("~") } label: { Image(systemName: "house") }
                .accessibilityLabel(L("Home folder"))
            if !places.isEmpty {
                Menu {
                    ForEach(places, id: \.self) { place in
                        Button(place) { model.go(place) }
                    }
                } label: {
                    Image(systemName: "folder")
                }
                .accessibilityLabel(L("Go to a folder"))
            }
            Button {
                let value = model.field.trimmingCharacters(in: .whitespaces)
                if !value.isEmpty { pick(value) }
            } label: {
                Text(L("Set"))
            }
            .disabled(model.field.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        columns(model)
        if let problem = model.problem {
            Text(problem).font(.caption).foregroundStyle(.red).lineLimit(2)
        }
        Toggle(L("Show hidden files"), isOn: $model.showHidden)
            .toggleStyle(.button)
            .padding(.bottom, 8)
    }

    private func columns(_ model: HostColumnsModel) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(Array(model.columns.enumerated()), id: \.element.id) { index, column in
                        columnView(model, column, index: index)
                            .frame(width: columnWidth)
                            .id(column.id)
                        Divider()
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(.separator)))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // キーボード（Finder のカラム表示と同じキー）。iPad の列は focus を取れないので、ショートカットで受ける
            // （パスの欄で打っているときは、欄が先に矢印を受ける）。
            .background { keys(model) }
            .onChange(of: model.columns.map(\.id)) { _, ids in
                if let last = ids.last { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last, anchor: .trailing) } }
            }
        }
    }

    @ViewBuilder private func columnView(_ model: HostColumnsModel, _ column: HostColumnsModel.Column, index: Int) -> some View {
        if let error = column.error {
            Text(error).font(.caption).foregroundStyle(.secondary).padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else if column.folder == nil {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(spacing: 0) {
                        ForEach(model.visible(column), id: \.name) { entry in
                            row(model, entry, selected: column.selected == entry.name,
                                active: index == model.activeIndex)
                                .id(entry.name)
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    typing = false
                                    if model.enabled(entry) { model.select(entry, in: index) }
                                }
                                .simultaneousGesture(TapGesture(count: 2).onEnded {
                                    if model.selectable(entry), !choosesFolder {
                                        model.select(entry, in: index)
                                        pick(model.written(model.join(column.path, entry.name)))
                                    }
                                })
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel(entry.repository ? "\(entry.name), \(L("Git repository"))" : entry.name)
                                .accessibilityAddTraits(column.selected == entry.name ? [.isButton, .isSelected] : .isButton)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .onAppear { if let selected = column.selected { proxy.scrollTo(selected, anchor: .center) } }
                .onChange(of: model.reveal) { if let selected = column.selected { proxy.scrollTo(selected, anchor: .center) } }
                // キーで選びを動かしたときも、選んだ行を見えるところに。
                .onChange(of: column.selected) { _, selected in
                    if let selected { withAnimation(.easeOut(duration: 0.1)) { proxy.scrollTo(selected) } }
                }
            }
        }
    }

    private func row(_ model: HostColumnsModel, _ entry: HostFolder.Entry, selected: Bool, active: Bool) -> some View {
        let tint: Color = entry.repository ? .green : entry.isFolder ? .accentColor : .secondary
        return HStack(spacing: 6) {
            Image(systemName: entry.isFolder ? (entry.link ? "folder.badge.questionmark" : "folder") : "doc")
                .foregroundStyle(selected ? Color.white : tint)
                .frame(width: 20)
            Text(entry.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(selected ? Color.white : model.enabled(entry) ? Color.primary : Color.secondary)
            Spacer(minLength: 0)
            if entry.isFolder {
                Image(systemName: "chevron.right").font(.caption)
                    .foregroundStyle(selected ? Color.white : Color.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 6).fill(active ? Color.accentColor : Color.gray.opacity(0.5))
                    .padding(.horizontal, 4)
            }
        }
    }

    /// 矢印（見えないボタンのショートカット）。
    private func keys(_ model: HostColumnsModel) -> some View {
        Group {
            Button("") { model.move(-1) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("") { model.move(1) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { model.enter() }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { model.back() }.keyboardShortcut(.leftArrow, modifiers: [])
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    private func pick(_ value: String) {
        onPick(value)
        dismiss()
    }
}
