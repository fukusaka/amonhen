import Foundation

/// プルリクエストのテンプレート（リポジトリの中の雛形のファイル）。GitHub のもののほか、同じリポジトリにあるほかの
/// ホスティングのものも選べるように並べる。
nonisolated struct PullRequestTemplate: Equatable, Sendable {
    /// 雛形の持ち主。並べる順。
    enum System: Int, CaseIterable, Sendable {
        case gitHub, gitLab, gitea, forgejo, azureDevOps

        var title: String {
            switch self {
            case .gitHub: "GitHub"
            case .gitLab: "GitLab"
            case .gitea: "Gitea"
            case .forgejo: "Forgejo"
            case .azureDevOps: "Azure DevOps"
            }
        }
    }

    let system: System
    /// リポジトリの根からのパス。
    let path: String
    /// そのホスティングが、選ばなくても使うもの（GitHub の `pull_request_template.md`、GitLab の `Default.md`）。
    let isDefault: Bool
}

/// テンプレートを探す。
nonisolated enum PullRequestTemplates {
    /// 木の 1 段にあるもの（名前と、フォルダか）。
    typealias Entry = (name: String, isFolder: Bool)

    /// 木から雛形を探す。`list` は根からのパス（根は空）のフォルダの中身を返す（なければ空）。あるフォルダだけを
    /// 読む（大きなリポジトリでも、読むのは数個のフォルダ）。名前は大文字と小文字を区別しない。
    ///
    /// 置き場所と拡張子は、それぞれのホスティングの文書のとおり（どれも既定のブランチに置く）。本文にそのまま
    /// 入れる文だけを拾い、Gitea・Forgejo の欄の定義（`.yaml`・`.yml`）は拾わない。
    static func find(list: (String) -> [Entry]) -> [PullRequestTemplate] {
        let root = list("")
        /// `entries` の中の `name` のフォルダ（あれば、その実際の名前）。
        func folder(_ name: String, in entries: [Entry]) -> String? {
            entries.first { $0.isFolder && $0.name.lowercased() == name.lowercased() }?.name
        }
        func join(_ dir: String, _ name: String) -> String { dir.isEmpty ? name : "\(dir)/\(name)" }
        /// 拡張子が `extensions` のどれか（空の文字は、拡張子なし）。
        func has(_ extensions: [String], _ name: String) -> Bool {
            extensions.contains((name as NSString).pathExtension.lowercased())
        }
        /// `entries` の中の `pull_request_template`（`.md` を先に）。
        func single(in entries: [Entry], _ extensions: [String]) -> String? {
            entries.filter {
                !$0.isFolder && has(extensions, $0.name)
                    && (($0.name as NSString).deletingPathExtension).lowercased() == "pull_request_template"
            }
            .min { rank($0.name) < rank($1.name) }?.name
        }
        func rank(_ name: String) -> Int {
            switch (name as NSString).pathExtension.lowercased() {
            case "md": 0
            case "": 1
            default: 2
            }
        }
        /// `dir` の中の雛形のファイル（名前の順）。
        func files(in dir: String, _ extensions: [String]) -> [String] {
            list(dir).filter { !$0.isFolder && has(extensions, $0.name) }
                .map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { join(dir, $0) }
        }
        /// `dir` とその下のフォルダの中の雛形のファイル（`depth` 段まで、合わせて 200 個まで）。
        func tree(in dir: String, _ extensions: [String], depth: Int) -> [String] {
            var out = files(in: dir, extensions)
            guard depth > 1 else { return out }
            let folders = list(dir).filter(\.isFolder).map(\.name)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for name in folders where out.count < 200 {
                out += tree(in: join(dir, name), extensions, depth: depth - 1)
            }
            return Array(out.prefix(200))
        }
        /// 根のフォルダ `name` の中身（なければ空）と、その実際の名前。
        func top(_ name: String) -> (dir: String, entries: [Entry])? {
            folder(name, in: root).map { ($0, list($0)) }
        }

        var found: [PullRequestTemplate] = []
        var seen = Set<String>()
        func add(_ system: PullRequestTemplate.System, _ path: String, isDefault: Bool = false) {
            guard seen.insert(path).inserted else { return }
            found.append(PullRequestTemplate(system: system, path: path, isDefault: isDefault))
        }

        // GitHub: `.github/`・根・`docs/` のどこかの `pull_request_template`（`.md`・`.txt`、gh は拡張子なしも
        // 使う）。文書はどれを先に使うかを書いていないので、この順に探して最初の 1 つを使う。いくつも置くなら、
        // それぞれの `PULL_REQUEST_TEMPLATE/` の下（こちらは選んだときだけ使う）。
        let gitHubText = ["md", "txt", ""]
        let docs = top("docs")
        let gitHubPlaces: [(dir: String, entries: [Entry])] = [top(".github"), ("", root), docs].compactMap { $0 }
        var hasDefault = false
        for place in gitHubPlaces {
            if let name = single(in: place.entries, gitHubText) {
                add(.gitHub, join(place.dir, name), isDefault: !hasDefault)
                hasDefault = true
            }
        }
        for place in gitHubPlaces {
            if let name = folder("PULL_REQUEST_TEMPLATE", in: place.entries) {
                files(in: join(place.dir, name), gitHubText).forEach { add(.gitHub, $0) }
            }
        }

        // GitLab: `.gitlab/merge_request_templates/*.md`。`Default.md` は選ばなくても使う。
        if let gitLab = top(".gitlab"), let name = folder("merge_request_templates", in: gitLab.entries) {
            for path in files(in: join(gitLab.dir, name), ["md"]) {
                add(.gitLab, path, isDefault: (path as NSString).lastPathComponent.lowercased() == "default.md")
            }
        }

        // Gitea・Forgejo: 雛形は 1 つだけで、それぞれのフォルダの `pull_request_template.md`
        // （根・`.github/`・`docs/` に置いたものは、上の GitHub のものと同じファイル）。
        for (system, name) in [(PullRequestTemplate.System.gitea, ".gitea"), (.forgejo, ".forgejo")] {
            if let place = top(name), let file = single(in: place.entries, ["md"]) {
                add(system, join(place.dir, file), isDefault: true)
            }
        }

        // Azure DevOps: `.azuredevops/`・`.vsts/`・`docs/`・根の順に探す（`.md`・`.txt`）。それぞれに、選ばなくても
        // 使う 1 つ、`pull_request_template/` の下の追加のもの、その `branches/` の下のブランチごとのもの
        // （フォルダを重ねられる）がある。`docs/` と根の 1 つと追加のものは、上の GitHub のものと同じファイル。
        let azureText = ["md", "txt"]
        var hasAzureDefault = false
        for name in [".azuredevops", ".vsts"] {
            guard let place = top(name) else { continue }
            if let file = single(in: place.entries, azureText) {
                add(.azureDevOps, join(place.dir, file), isDefault: !hasAzureDefault)
                hasAzureDefault = true
            }
        }
        for place in [top(".azuredevops"), top(".vsts"), docs, ("", root)].compactMap({ $0 }) {
            guard let more = folder("pull_request_template", in: place.entries) else { continue }
            let dir = join(place.dir, more)
            files(in: dir, azureText).forEach { add(.azureDevOps, $0) }
            if let branches = folder("branches", in: list(dir)) {
                tree(in: join(dir, branches), azureText, depth: 10).forEach { add(.azureDevOps, $0) }
            }
        }
        return found
    }

    /// 開いたときに選んでおくもの: GitHub が選ばなくても使うもの。それがなく GitHub のものが 1 つだけなら、それ。
    /// ほかのホスティングのものは、利用者が選んだときだけ使う。
    static func initial(_ templates: [PullRequestTemplate]) -> PullRequestTemplate? {
        let gitHub = templates.filter { $0.system == .gitHub }
        return gitHub.first { $0.isDefault } ?? (gitHub.count == 1 ? gitHub[0] : nil)
    }
}

/// プルリクエストのタイトルと本文の初期値。
nonisolated enum PullRequestText {
    /// コミットのメッセージを、件名（1 行目）と本文に分ける。
    static func split(_ message: String) -> (subject: String, body: String) {
        let parts = message.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let body = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        return (parts.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "", body)
    }

    /// ブランチの名前を言葉にする（`create-pr-flow` → `Create pr flow`。`gh pr create --fill` と同じ）。
    static func humanize(_ branch: String) -> String {
        let words = branch.map { $0 == "-" || $0 == "_" ? " " : $0 }
        let text = String(words).trimmingCharacters(in: .whitespaces)
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// タイトル: コミットが 1 つならその件名、いくつもあればブランチの名前から。
    static func title(branch: String, subjects: [String]) -> String {
        if subjects.count == 1, !subjects[0].isEmpty { return subjects[0] }
        return humanize(branch)
    }

    /// 本文: 上にコミットから（1 つならその本文、いくつもあれば件名の一覧。古い順）、下にテンプレート。
    /// `subjects` は新しい順（一覧と同じ並び）。
    static func body(subjects: [String], onlyBody: String, template: String?) -> String {
        let top = subjects.count == 1
            ? onlyBody.trimmingCharacters(in: .whitespacesAndNewlines)
            : subjects.reversed().filter { !$0.isEmpty }.map { "- \($0)" }.joined(separator: "\n")
        let bottom = (template ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return [top, bottom].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// AI の返事（それまでの全文）を、タイトル（1 行目）と本文に分ける。
    static func suggestion(_ text: String) -> (title: String, body: String) {
        let parts = split(text)
        // 「# タイトル」と返してきても、見出しの印は外す。
        var title = parts.subject
        while title.hasPrefix("#") { title.removeFirst() }
        return (title.trimmingCharacters(in: .whitespaces), parts.body)
    }

    /// 本文の終わりにそのまま残っている雛形（`texts` の番号）。いくつも当てはまれば長いもの。なければ nil。
    static func template(endingBody body: String, among texts: [String]) -> Int? {
        let body = body.trimmingCharacters(in: .whitespacesAndNewlines)
        return texts.enumerated()
            .map { ($0.offset, $0.element.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.1.isEmpty && body.hasSuffix($0.1) }
            .max { $0.1.count < $1.1.count }?.0
    }

    /// AI に渡す最近のプルリクエスト（書き方の手本）。本文が長ければ切る。
    static func examples(_ list: [(title: String, body: String)]) -> String {
        list.map { pr in
            let body = pr.body.trimmingCharacters(in: .whitespacesAndNewlines)
            let cut = body.count > 1500 ? String(body.prefix(1500)) + "\n…" : body
            return cut.isEmpty ? pr.title : "\(pr.title)\n\n\(cut)"
        }
        .joined(separator: "\n---\n")
    }
}

/// 打ちかけのプルリクエストのタイトルと本文（ブランチごと）。キャンセルしても、作るのに失敗しても残す。
/// コミットの下書きと同じ場所（UserDefaults）に置く。
nonisolated struct PullRequestDrafts {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    private func key(repository: String, branch: String) -> String { "pullRequestDraft.\(repository)\n\(branch)" }

    func load(repository: String, branch: String) -> (title: String, body: String)? {
        guard let draft = defaults.stringArray(forKey: key(repository: repository, branch: branch)), draft.count == 2
        else { return nil }
        return (draft[0], draft[1])
    }

    /// 覚える。開いたときの初期値のまま（`initial`）か、どちらも空なら覚えない（次に開いたとき、そのときの
    /// コミットから作り直す）。
    func save(_ draft: (title: String, body: String), initial: (title: String, body: String), repository: String, branch: String) {
        let empty = [draft.title, draft.body].allSatisfy { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if empty || draft == initial {
            remove(repository: repository, branch: branch)
        } else {
            defaults.set([draft.title, draft.body], forKey: key(repository: repository, branch: branch))
        }
    }

    func remove(repository: String, branch: String) {
        defaults.removeObject(forKey: key(repository: repository, branch: branch))
    }
}
