import AmonhenKit
import SwiftUI

/// リポジトリの形（コアの `repositoryForm`）: shallow clone・partial clone・sparse checkout・maintenance の登録。
struct RepositoryShape: Decodable, Equatable, Sendable {
    struct Partial: Decodable, Equatable, Sendable {
        let remote: String
        let filter: String?
    }

    struct Sparse: Decodable, Equatable, Sendable {
        /// cone mode（フォルダで選ぶ）。
        let cone: Bool
        /// cone mode なら取り出しているフォルダ、そうでなければパターン。
        let folders: [String]
    }

    let shallow: Bool
    let partial: Partial?
    let sparse: Sparse?
    let maintenance: Bool
    let workingTree: Bool
    /// `git fetch --refetch`（2.36）・`git sparse-checkout`（2.25）・`git maintenance start`（2.31）が使える。
    let canFetchAllContents: Bool
    let canSparseCheckout: Bool
    let canMaintain: Bool
}

extension RepositorySettingsModel {
    /// git が古くて使えないときの理由。
    func tooOld(_ needed: String) -> String {
        "Needs git \(needed) or later. This repository’s git is \(gitVersion ?? "?")\(host.map { " (\($0))" } ?? "")."
    }

    /// 取り足す・取り直す・取り出すフォルダを変える命令。走っている間、ページは止まる。
    func runOperation(_ command: [String: Any], failure: String) {
        run([command], failure: failure)
    }
}

/// 操作の行: 今の様子と、その下に 1 文の説明、その下にボタン。使えなければボタンを止め、⚠ と理由を出す。
private struct ActionRow<Controls: View>: View {
    let title: String
    let help: String
    var disabledReason: String?
    @ViewBuilder let controls: () -> Controls

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
            if !help.isEmpty {
                Text(help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 16) { controls() }
                .buttonStyle(.borderless)
                .disabled(disabledReason != nil)
                .padding(.top, 2)
            if let disabledReason {
                Text("⚠ " + disabledReason).font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.vertical, 2)
    }
}

/// shallow clone の履歴を取り足すボタン（Fetch More のメニューと Fetch All）。Fetching and Folders と、History の
/// 末尾の帯が使う。`run` に `deepen`・`unshallow` の命令を渡す。
struct DeepenControls: View {
    let run: ([String: Any]) -> Void
    @State private var askingCount = false
    @State private var count = "100"
    @State private var askingDate = false
    @State private var since = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()

    static let moreChoices = [(L("100 Commits"), 100), (L("1,000 Commits"), 1_000), (L("10,000 Commits"), 10_000)]

    var body: some View {
        HStack(spacing: 20) {
            Menu(L("Fetch More")) {
                ForEach(Self.moreChoices, id: \.1) { choice in
                    Button(choice.0) { run(["op": "deepen", "commits": choice.1]) }
                }
                Button(L("Other…")) { count = "100"; askingCount = true }
                Divider()
                Button(L("Up to a Date…")) { askingDate = true }
            }
            Button(L("Fetch All")) { run(["op": "unshallow"]) }
        }
        .alert(L("Fetch More History"), isPresented: $askingCount) {
            TextField("Commits", text: $count).keyboardType(.numberPad)
            Button(L("Cancel"), role: .cancel) {}
            Button("Fetch") {
                if let n = Int(count), n >= 1 { run(["op": "deepen", "commits": n]) }
            }
        } message: {
            Text("How many older commits to fetch (git fetch --deepen).")
        }
        .sheet(isPresented: $askingDate) { dateSheet }
    }

    private var dateSheet: some View {
        NavigationStack {
            Form {
                Section {
                    DatePicker("Since", selection: $since, in: ...Date(), displayedComponents: .date)
                        .datePickerStyle(.graphical)
                } footer: {
                    Text("Fetches the commits made after this date (git fetch --shallow-since).")
                }
            }
            .navigationTitle("Up to a Date")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { askingDate = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fetch") {
                        askingDate = false
                        let f = DateFormatter()
                        f.calendar = Calendar(identifier: .gregorian)
                        f.locale = Locale(identifier: "en_US_POSIX")
                        f.dateFormat = "yyyy-MM-dd"
                        run(["op": "deepen", "since": f.string(from: since)])
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 取得とフォルダ（macOS の FetchingPage と同じ）: shallow clone の履歴、partial clone の中身、sparse checkout の
/// フォルダ。そのリポジトリにあるものだけを出す（フォルダは作業ツリーがあればいつも）。最後に git maintenance。
struct FetchingPage: View {
    let model: RepositorySettingsModel
    @State private var confirmingContents = false
    @State private var confirmingAll = false
    @State private var pickingFolder: [String]?

    var body: some View {
        Form {
            if let form = model.shape {
                if form.shallow { historySection }
                if let partial = form.partial { contentsSection(form, partial) }
                if form.workingTree { foldersSection(form) }
                if !form.shallow, form.partial == nil, !form.workingTree {
                    Text("This repository has all of its history and contents.").foregroundStyle(.secondary)
                }
                maintenanceSection(form)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .disabled(model.writing > 0)
        .overlay(alignment: .bottomTrailing) {
            if model.writing > 0 { ProgressView().padding() }
        }
        .sheet(isPresented: Binding(get: { pickingFolder != nil }, set: { if !$0 { pickingFolder = nil } })) {
            if let folders = pickingFolder {
                TreeFolderPicker(repository: model.repository, first: folders.isEmpty) { folder in
                    pickingFolder = nil
                    guard let folder, !folders.contains(folder) else { return }
                    setFolders(folders + [folder])
                }
            }
        }
    }

    // MARK: History（shallow clone）

    private var historySection: some View {
        Section(L("History")) {
            ActionRow(title: L("Older history isn’t fetched (shallow clone)"),
                      help: "Fetch more of it from the remote.") {
                DeepenControls { command in
                    model.runOperation(command, failure: command["op"] as? String == "unshallow"
                        ? "Couldn’t Fetch the History" : "Couldn’t Fetch More History")
                }
            }
        }
    }

    // MARK: Contents（partial clone）

    private func contentsSection(_ form: RepositoryShape, _ partial: RepositoryShape.Partial) -> some View {
        Section(L("Contents")) {
            ActionRow(title: partial.filter.map { L("Contents fetched when asked (%@)", "\($0)") } ?? L("Contents fetched when asked"),
                      help: L("Diffs, blame and contents: searches fetch what they need from %@.", "\(partial.remote)"),
                      disabledReason: form.canFetchAllContents ? nil : model.tooOld("2.36")) {
                Button(L("Fetch All Contents…")) { confirmingContents = true }
                    .confirmationDialog(L("Fetch All Contents?"), isPresented: $confirmingContents, titleVisibility: .visible) {
                        Button(L("Fetch All Contents")) {
                            model.runOperation(["op": "fetchAllContents"], failure: "Couldn’t Fetch All Contents")
                        }
                    } message: {
                        Text(L("Fetches the contents of every file in the history from %@ (git fetch --refetch). In a large repository this can take long and use a lot of disk. Afterwards it’s no longer a partial clone.", "\(partial.remote)"))
                    }
            }
        }
    }

    // MARK: Folders（sparse checkout）

    @ViewBuilder
    private func foldersSection(_ form: RepositoryShape) -> some View {
        let tooOld = form.canSparseCheckout ? nil : model.tooOld("2.25")
        Section(L("Folders")) {
            if let sparse = form.sparse, sparse.cone {
                ActionRow(title: sparse.folders.isEmpty ? L("Only the files at the top are checked out") : L("Only these folders are checked out"),
                          help: sparse.folders.isEmpty ? "Add the folders to check out here."
                              : L("Files at the top, and directly in the folders above these, are checked out too."),
                          disabledReason: tooOld) {
                    Button("Add Folder…") { pickingFolder = sparse.folders }
                    Spacer()
                    checkOutAllButton
                }
                ForEach(sparse.folders, id: \.self) { folder in
                    Label(folder, systemImage: "folder")
                        .font(.system(.body, design: .monospaced))
                        .swipeActions {
                            if tooOld == nil {
                                Button("Stop Checking Out", role: .destructive) {
                                    setFolders(sparse.folders.filter { $0 != folder })
                                }
                            }
                        }
                        .contextMenu {
                            Button("Stop Checking Out This Folder", systemImage: "minus.circle") {
                                setFolders(sparse.folders.filter { $0 != folder })
                            }
                            .disabled(tooOld != nil)
                        }
                }
            } else if let sparse = form.sparse {
                // cone mode でないパターンは、ここでは変えない（git 2.37 から非推奨）。やめることだけできる。
                ActionRow(title: L("Only the files matching these patterns are checked out"),
                          help: L("The patterns aren’t in cone mode, so Amon Hen doesn’t change them."),
                          disabledReason: tooOld) {
                    checkOutAllButton
                }
                ForEach(sparse.folders, id: \.self) { pattern in
                    Text(pattern).font(.system(.body, design: .monospaced))
                }
            } else {
                ActionRow(title: L("All folders are checked out"),
                          help: L("In a large repository, you can check out only the folders you work in (sparse checkout)."),
                          disabledReason: tooOld) {
                    Button(L("Check Out Only Some Folders…")) { pickingFolder = [] }
                }
            }
        }
    }

    private var checkOutAllButton: some View {
        Button(L("Check Out All Folders…")) { confirmingAll = true }
            .confirmationDialog(L("Check Out All Folders?"), isPresented: $confirmingAll, titleVisibility: .visible) {
                Button(L("Check Out All")) {
                    model.runOperation(["op": "disableSparseCheckout"], failure: "Couldn’t Check Out All Folders")
                }
            } message: {
                Text("Every folder is checked out again (git sparse-checkout disable). In a large repository this can take long and use a lot of disk.")
            }
    }

    private func setFolders(_ folders: [String]) {
        model.runOperation(["op": "sparseCheckout", "folders": folders], failure: L("Couldn’t Change the Folders"))
    }

    // MARK: Maintenance

    private func maintenanceSection(_ form: RepositoryShape) -> some View {
        Section(L("Maintenance")) {
            let reason = form.canMaintain ? nil : model.tooOld("2.31")
            VStack(alignment: .leading, spacing: 6) {
                Toggle(L("Keep this repository maintained in the background"),
                       isOn: Binding(get: { form.maintenance },
                                     set: { model.runOperation(["op": "maintenance", "on": $0], failure: L("Couldn’t Change git maintenance")) }))
                    .disabled(reason != nil)
                Text(model.host.map { L("Every hour git prefetches and writes the commit-graph; it’s set in the global git config and the scheduler on %@ (git maintenance).", "\($0)") }
                    ?? "Every hour git prefetches and writes the commit-graph; it’s set in your global git config and the scheduler (git maintenance).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let reason { Text("⚠ " + reason).font(.caption).foregroundStyle(.orange) }
            }
            .padding(.vertical, 2)
        }
    }
}

/// HEAD の木からフォルダを 1 つ選ぶ（取り出していないフォルダも出る）。フォルダを押すと中へ、「Choose」で今のフォルダを選ぶ。
struct TreeFolderPicker: View {
    let repository: Repository
    let first: Bool
    /// 上の説明を替える（clone の直後など）。
    var note: String?
    let done: (String?) -> Void
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            TreeFolderList(repository: repository, folder: "")
                .navigationDestination(for: String.self) { TreeFolderList(repository: repository, folder: $0) }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { done(nil) } }
                }
                .safeAreaInset(edge: .top) {
                    Text(note ?? (first ? L("Only this folder is checked out, with the files at the top. Others are removed from disk until you check them out again; add more folders here later.")
                        : L("Folders in the latest commit, including ones not checked out.")))
                        .font(.footnote).foregroundStyle(.secondary)
                        .padding(.horizontal).padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.bar)
                }
        }
        .environment(\.chooseFolder, done)
    }
}

private struct ChooseFolderKey: EnvironmentKey {
    static let defaultValue: (String?) -> Void = { _ in }
}

private extension EnvironmentValues {
    var chooseFolder: (String?) -> Void {
        get { self[ChooseFolderKey.self] }
        set { self[ChooseFolderKey.self] = newValue }
    }
}

/// 1 つのフォルダの直下のフォルダ（コアの `treeFolders`）。
private struct TreeFolderList: View {
    let repository: Repository
    /// `/` を含まない根からのパス（根は空）。
    let folder: String
    @Environment(\.chooseFolder) private var choose
    @State private var names: [String]?
    @State private var failure: String?

    private struct Directory: Decodable { struct Entry: Decodable { let name: String }; let entries: [Entry] }

    var body: some View {
        List {
            if let failure {
                Text(failure).foregroundStyle(.red)
            } else if let names {
                if names.isEmpty { Text("No folders").foregroundStyle(.secondary) }
                ForEach(names, id: \.self) { name in
                    NavigationLink(value: folder.isEmpty ? name : folder + "/" + name) {
                        Label(name, systemImage: "folder")
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .navigationTitle(folder.isEmpty ? "Check Out a Folder" : (folder as NSString).lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !folder.isEmpty {
                ToolbarItem(placement: .confirmationAction) { Button(L("Choose")) { choose(folder) } }
            }
        }
        .task {
            let repository = repository
            let path = "/" + folder
            let result = await Task.detached(priority: .userInitiated) {
                Result { try repository.info(["op": "treeFolders", "path": path], as: Directory.self) }
            }.value
            switch result {
            case let .success(directory): names = directory.entries.map(\.name)
            case let .failure(error): failure = "\(error)"
            }
        }
    }
}
