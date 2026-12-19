import AmonhenKit
import SwiftUI
import UIKit

/// Clone…（macOS の File > Clone… と同じ項目）: URL（SSH 先に gh があれば自分の GitHub のリポジトリからも選べる）・
/// 置き場所・フォルダの名前・取得する範囲・一部のフォルダだけ取り出すか・submodule。iOS では今開いている SSH 先に
/// clone する（エンジンの `cloneRepository`）。終わったら開く（iPad は新しい窓、iPhone はこの画面と替える）。
struct CloneView: View {
    /// 取得する範囲（macOS の `CloneSheet.Download`）。
    enum Download: Int, CaseIterable, Identifiable {
        case everything
        case contentsWhenNeeded
        case recentHistory

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .everything: L("Everything")
            case .contentsWhenNeeded: L("File contents when needed")
            case .recentHistory: L("Recent history only")
            }
        }

        var help: String {
            switch self {
            case .everything: L("The whole history and the contents of every file, as git does by default.")
            case .contentsWhenNeeded: L("Good for large repositories: file contents are fetched when a diff or file needs them.")
            case .recentHistory: L("Older history can be fetched later from the end of History.")
            }
        }
    }

    struct Answer {
        let url: String
        let path: String
        let download: Download
        let depth: Int
        let sparse: Bool
        let submodules: Bool
        /// bundle に HEAD がないとき取り出すブランチ（短い名前）。
        var branch: String?
    }

    /// SSH 先の bundle のファイルの見出し（エンジンの `bundleFile`）。
    struct BundleFile: Decodable, Equatable {
        let refs: [String]
        let head: Bool
        let prerequisites: Int

        /// 取り出すブランチを選ぶか（HEAD がなく、clone できるとき）。
        var choosesBranch: Bool { !head && !refs.isEmpty && prerequisites == 0 }

        static func short(_ ref: String) -> String {
            ref.hasPrefix("refs/heads/") ? String(ref.dropFirst(11))
                : ref.hasPrefix("refs/tags/") ? String(ref.dropFirst(10)) : ref
        }

        /// 選ばなければ取り出すもの（エンジンの `bundle_default_branch` と同じ: main、master、最初のブランチ、最初の ref）。
        var defaultBranch: String? {
            let pick = ["refs/heads/main", "refs/heads/master"].first(where: refs.contains)
                ?? refs.first { $0.hasPrefix("refs/heads/") } ?? refs.first
            return pick.map(Self.short)
        }
    }

    private struct Repo: Decodable, Hashable {
        let nameWithOwner: String
        let url: String
    }

    let repository: Repository
    let host: String?
    let done: (Answer?) -> Void
    @State private var url = ""
    @State private var folder: String
    @State private var name = ""
    @State private var download = Download.everything
    @State private var depth = 100
    @State private var depthChoices = [1] + DeepenControls.moreChoices.map(\.1)
    @State private var askingDepth = false
    @State private var typedDepth = "100"
    @State private var sparse = false
    @State private var submodules = false
    /// 自分の GitHub のリポジトリ（読む前は nil。SSH 先に gh がなければ出さない）。
    @State private var repos: [Repo]?
    @State private var reposProblem: String?
    @State private var noGh = false
    /// 一部のフォルダだけ取り出せない理由（SSH 先の git が古い）。
    @State private var sparseUnavailable: String?
    @State private var choosingFolder = false
    @State private var choosingBundle = false
    /// URL の欄が SSH 先の bundle のファイルを指していれば、その見出し。
    @State private var bundle: BundleFile?
    @State private var branch = ""

    /// `again` は、失敗して戻ってきたときに入れてあったもの（macOS と同じく、入れたものを残してシートに戻る）。
    init(repository: Repository, host: String?, folder: String, again: Answer? = nil, done: @escaping (Answer?) -> Void) {
        self.repository = repository
        self.host = host
        self.done = done
        _folder = State(initialValue: again.map { ($0.path as NSString).deletingLastPathComponent } ?? folder)
        if let again {
            _url = State(initialValue: again.url)
            let last = (again.path as NSString).lastPathComponent
            _name = State(initialValue: last == Self.name(fromURL: again.url) ? "" : last)
            _download = State(initialValue: again.download)
            _depth = State(initialValue: again.depth)
            _sparse = State(initialValue: again.sparse)
            _submodules = State(initialValue: again.submodules)
            _branch = State(initialValue: again.branch ?? "")
            if !([1] + DeepenControls.moreChoices.map(\.1)).contains(again.depth) {
                _depthChoices = State(initialValue: ([1] + DeepenControls.moreChoices.map(\.1) + [again.depth]).sorted())
            }
        }
    }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    /// URL の最後の部分（`.git`・`.bundle` を除く。macOS の `CloneSheet.name(fromURL:)`）。
    static func name(fromURL url: String) -> String {
        var last = url.trimmingCharacters(in: .whitespaces)
        while last.hasSuffix("/") { last.removeLast() }
        last = String(last.split(whereSeparator: { $0 == "/" || $0 == ":" }).last ?? "")
        if last.hasSuffix(".git") { last.removeLast(4) }
        if last.hasSuffix(".bundle") { last.removeLast(7) }
        return last
    }

    private var folderName: String { trimmed(name).isEmpty ? Self.name(fromURL: url) : trimmed(name) }

    private var destination: String {
        let parent = trimmed(folder)
        return parent.hasSuffix("/") ? parent + folderName : parent + "/" + folderName
    }

    private var canClone: Bool {
        !trimmed(url).isEmpty && !folderName.isEmpty && !trimmed(folder).isEmpty && (bundle?.prerequisites ?? 0) == 0
    }

    /// 取得する範囲（bundle からは、git は中身をすべて写す）。
    private var chosenDownload: Download { bundle == nil ? download : .everything }

    private static func depthTitle(_ n: Int) -> String {
        n == 1 ? L("1 Commit") : L("%@ Commits", "\(NumberFormatter.localizedString(from: NSNumber(value: n), number: .decimal))")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("https://github.com/owner/repo.git, git@host:owner/repo.git or a bundle file", text: $url)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !noGh { mine }
                    Button {
                        choosingBundle = true
                    } label: {
                        Label("Choose Bundle…", systemImage: "shippingbox")
                    }
                } header: {
                    Text("URL")
                }
                Section {
                    Button {
                        choosingFolder = true
                    } label: {
                        LabeledContent("Location") {
                            Text(folder).lineLimit(1).truncationMode(.head)
                        }
                    }
                    .tint(.primary)
                    LabeledContent("Folder Name") {
                        TextField(Self.name(fromURL: url).isEmpty ? L("Taken from the URL") : Self.name(fromURL: url), text: $name)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.asciiCapable)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                } footer: {
                    if !folderName.isEmpty {
                        Text(host.map { L("Cloned into %@ on %@.", destination, $0) } ?? L("Cloned into %@.", destination))
                    }
                }
                Section {
                    if let bundle, bundle.choosesBranch {
                        Picker("Branch", selection: $branch) {
                            ForEach(bundle.refs, id: \.self) { Text(BundleFile.short($0)).tag(BundleFile.short($0)) }
                        }
                    }
                    Picker("Download", selection: Binding(get: { chosenDownload }, set: { download = $0 })) {
                        ForEach(Download.allCases) { Text($0.title).tag($0) }
                    }
                    .disabled(bundle != nil)
                    if chosenDownload == .recentHistory {
                        Picker("Commits", selection: Binding(get: { depth }, set: { value in
                            if value == -1 {
                                typedDepth = "\(depth)"
                                askingDepth = true
                            } else {
                                depth = value
                            }
                        })) {
                            ForEach(depthChoices, id: \.self) { Text(Self.depthTitle($0)).tag($0) }
                            Text("Other…").tag(-1)
                        }
                    }
                } footer: {
                    if let bundle, bundle.prerequisites > 0 {
                        Text("⚠ This bundle has only the commits after ones it doesn’t include, so it can’t be cloned.")
                            .foregroundStyle(.orange)
                    } else if bundle != nil {
                        Text("From a bundle file, everything in it is copied.")
                    } else {
                        Text(download.help)
                    }
                }
                Section {
                    Toggle(L("Check out only some folders"), isOn: $sparse)
                        .disabled(sparseUnavailable != nil)
                    Toggle(L("Check out submodules too"), isOn: $submodules)
                } footer: {
                    if let sparseUnavailable {
                        Text("⚠ " + sparseUnavailable).foregroundStyle(.orange)
                    } else {
                        Text("Only the files at the top are checked out; right after the clone, choose a folder to check out.")
                    }
                }
            }
            .navigationTitle("Clone Repository")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { done(nil) } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Clone") {
                        done(Answer(url: trimmed(url), path: destination, download: chosenDownload, depth: depth,
                                    sparse: sparse && sparseUnavailable == nil, submodules: submodules,
                                    branch: bundle?.choosesBranch == true && !branch.isEmpty ? branch : nil))
                    }
                    .disabled(!canClone)
                }
            }
            .alert(L("Recent History"), isPresented: $askingDepth) {
                TextField("Commits", text: $typedDepth).keyboardType(.numberPad)
                Button(L("Cancel"), role: .cancel) {}
                Button(L("Choose")) {
                    guard let n = Int(typedDepth), n >= 1 else { return }
                    if !depthChoices.contains(n) { depthChoices = (depthChoices + [n]).sorted() }
                    depth = n
                }
            } message: {
                Text("How many recent commits to fetch (git clone --depth).")
            }
            .sheet(isPresented: $choosingFolder) {
                HostFilePicker(repository: repository, title: L("Clone Location"), host: host, current: folder,
                               prompt: L("Folder"), choosesFolder: true) { folder = $0 }
            }
            .sheet(isPresented: $choosingBundle) {
                HostFilePicker(repository: repository, title: "Choose Bundle", host: host,
                               current: bundle == nil ? folder : trimmed(url), prompt: "Bundle File") { url = $0 }
            }
        }
        .task(id: trimmed(url)) { await readBundle() }
        .task { await loadRepos() }
        .task { await checkGit() }
    }

    /// 自分の GitHub のリポジトリから選ぶ（読み終えるまでは「Loading…」）。
    private var mine: some View {
        Menu {
            if let repos {
                if repos.isEmpty { Text(reposProblem ?? L("None found")) }
                ForEach(repos, id: \.self) { repo in
                    Button(repo.nameWithOwner) {
                        url = repo.url + ".git"
                        name = ""
                    }
                }
            } else {
                Text("Loading…")
            }
        } label: {
            Label("Choose from My GitHub Repositories", systemImage: "list.bullet")
        }
    }

    private func loadRepos() async {
        let repository = repository
        let result = await Task.detached(priority: .userInitiated) {
            Result { try GitHub.run(repository, ["repo", "list", "--json", "nameWithOwner,url", "--limit", "200"]) }
        }.value
        switch result {
        case let .success(data):
            let list = (try? JSONDecoder().decode([Repo].self, from: data)) ?? []
            repos = list.sorted { $0.nameWithOwner.lowercased() < $1.nameWithOwner.lowercased() }
        case let .failure(error):
            if case GitHub.Failure.missing = error {
                noGh = true
            } else {
                reposProblem = "\(error)"
                repos = []
            }
        }
    }

    /// URL の欄が SSH 先のファイルのパス（`/`・`~` で始まる）なら、bundle かどうかを読む（打つたびに読み直す）。
    private func readBundle() async {
        let path = trimmed(url)
        guard path.hasPrefix("/") || path.hasPrefix("~") else {
            bundle = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(250))
        guard !Task.isCancelled else { return }
        let repository = repository
        let read = await Task.detached(priority: .userInitiated) {
            try? repository.info(["op": "bundleFile", "path": path], as: BundleFile?.self)
        }.value
        guard !Task.isCancelled, read != bundle else { return }
        bundle = read ?? nil
        if let bundle, !bundle.refs.map(BundleFile.short).contains(branch) {
            branch = bundle.defaultBranch ?? ""
        }
    }

    /// SSH 先の git の版を読み、`git clone --sparse` が使えなければ止める（読めなければ使えるとみなす）。
    private func checkGit() async {
        struct Version: Decodable { let version: String }
        let repository = repository
        let version = await Task.detached(priority: .utility) {
            (try? repository.info(["op": "gitVersion"], as: Version.self))?.version
        }.value
        let numbers = version?.split(separator: ".").prefix(2).compactMap { Int($0) } ?? []
        if numbers.count == 2, (numbers[0], numbers[1]) < (2, 27), let version {
            sparse = false
            sparseUnavailable = host.map { L("Needs git 2.27 or later. The git on %@ is %@.", $0, version) }
                ?? L("Needs git 2.27 or later. This git is %@.", version)
        }
    }
}

extension RepositoryActions {
    private static func folderKey(_ location: String) -> String {
        let rest = location.dropFirst("ssh://".count)
        return "cloneFolder." + (rest.firstIndex(of: "/").map { String(rest[..<$0]) } ?? String(rest))
    }

    /// Clone…: 今の SSH 先に clone し、終わったら開く（`sparse` なら、先に取り出すフォルダを選んでもらう）。
    /// 置き場所の初期値は、この SSH 先で前に clone した場所、なければこのリポジトリのあるフォルダ。
    func cloneRepository(again: CloneView.Answer? = nil) {
        let parent = (repositoryPath as NSString).deletingLastPathComponent
        let folder = UserDefaults.standard.string(forKey: Self.folderKey(location)) ?? (parent.isEmpty ? "~" : parent)
        let form = UIHostingController(rootView: CloneView(
            repository: repository, host: URL(string: location)?.host, folder: folder, again: again
        ) { [weak self] answer in
            guard let self else { return }
            host?.dismiss(animated: true) { [self] in
                guard let answer else { return }
                UserDefaults.standard.set((answer.path as NSString).deletingLastPathComponent, forKey: Self.folderKey(self.location))
                self.clone(answer)
            }
        })
        form.modalPresentationStyle = .formSheet
        host?.present(form, animated: true)
    }

    private func clone(_ answer: CloneView.Answer) {
        var command: [String: Any] = ["op": "cloneRepository", "url": answer.url, "path": answer.path,
                                      "sparse": answer.sparse, "recurseSubmodules": answer.submodules]
        if let branch = answer.branch { command["branch"] = branch }
        switch answer.download {
        case .everything: break
        case .contentsWhenNeeded: command["filter"] = "blob:none"
        case .recentHistory: command["depth"] = answer.depth
        }
        let waiting = UIAlertController(title: L("Cloning %@…", "\(answer.url)"), message: nil, preferredStyle: .alert)
        host?.present(waiting, animated: true)
        struct Cloned: Decodable { let path: String }
        DispatchQueue.global(qos: .userInitiated).async { [repository, location] in
            let result = Result { try repository.info(command, as: Cloned.self).path }
            // 一部のフォルダだけなら、取り出すフォルダを選ぶため clone したものを開いておく。
            let opened = answer.sparse ? (try? result.get()).flatMap { path in
                Self.location(of: path, in: location).flatMap { try? Session.shared.open($0) }
            } : nil
            DispatchQueue.main.async { [self] in
                waiting.dismiss(animated: true) { [self] in
                    switch result {
                    case let .success(path):
                        if let opened {
                            chooseFolder(in: opened) { [weak self] in self?.openClone(path) }
                        } else {
                            openClone(path)
                        }
                    case let .failure(error):
                        // 閉じたら、入れたものを残してシートに戻る（置き場所がもうあるときなど。macOS と同じ）。
                        let alert = UIAlertController(title: "Couldn’t Clone", message: "\(error)", preferredStyle: .alert)
                        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
                            self?.cloneRepository(again: answer)
                        })
                        host?.present(alert, animated: true)
                    }
                }
            }
        }
    }

    /// 同じ SSH 先の `path` の場所（`ssh://user@host/path`）。
    nonisolated static func location(of path: String, in location: String) -> String? {
        let (location, via) = SSHHosts.splitVia(location)
        let rest = location.dropFirst("ssh://".count)
        guard location.hasPrefix("ssh://"), let slash = rest.firstIndex(of: "/") else { return nil }
        return "ssh://" + rest[..<slash] + (path.hasPrefix("/") ? path : "/" + path) + via
    }

    /// clone したものを開く: 窓をいくつも開ける iPad は新しい窓（macOS の新しいタブ）、ほかはこの画面と替える。
    private func openClone(_ path: String) {
        if UIApplication.shared.supportsMultipleScenes {
            onOpenInNewWindow?(path)
        } else {
            onOpenRepository?(path)
        }
    }

    /// 根のファイルだけを取り出した clone で、取り出すフォルダを HEAD の木から選んで取り出す（macOS と同じ）。
    /// 終わったら（取り消しても、失敗しても）`done`。
    private func chooseFolder(in cloned: Repository, done: @escaping () -> Void) {
        let picker = UIHostingController(rootView: TreeFolderPicker(
            repository: cloned, first: true,
            note: L("Only the files at the top are checked out. Choose a folder to check out too; add more later in Settings > Fetching and Folders.")
        ) { [weak self] folder in
            self?.host?.dismiss(animated: true) {
                guard let folder else { return done() }
                let waiting = UIAlertController(title: L("Checking out %@…", "\(folder)"), message: nil, preferredStyle: .alert)
                self?.host?.present(waiting, animated: true)
                DispatchQueue.global(qos: .userInitiated).async {
                    let result = Result { try cloned.run(["op": "sparseCheckout", "folders": [folder]]) }
                    DispatchQueue.main.async {
                        waiting.dismiss(animated: true) {
                            if case let .failure(error) = result {
                                self?.inform(L("Couldn’t Check Out %@", folder), "\(error)")
                            }
                            done()
                        }
                    }
                }
            }
        })
        host?.present(picker, animated: true)
    }
}
