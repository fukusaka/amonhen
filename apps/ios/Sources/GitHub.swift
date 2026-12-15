import AmonhenKit
import SwiftUI
import UIKit

/// GitHub のリポジトリ（リモートの URL から判定する。macOS と同じ）。
struct GitHubRepository: Equatable, Sendable {
    let host: String
    let owner: String
    let name: String

    /// `gh` の `-R` に渡す形。
    var slug: String { host == "github.com" ? "\(owner)/\(name)" : "\(host)/\(owner)/\(name)" }
    var webURL: URL { URL(string: "https://\(host)/\(owner)/\(name)")! }

    init(host: String, owner: String, name: String) {
        self.host = host
        self.owner = owner
        self.name = name
    }

    /// `https://github.com/o/r.git`・`git@github.com:o/r.git`・`ssh://git@github.com/o/r` を読む。ホストの名前に
    /// "github" を含むものだけ（GitHub Enterprise を含む）。
    init?(remoteURL url: String) {
        var rest = url.trimmingCharacters(in: .whitespaces)
        var host: String
        if let r = rest.range(of: "://") {
            rest = String(rest[r.upperBound...])
            if let at = rest.firstIndex(of: "@"), rest[..<at].firstIndex(of: "/") == nil { rest = String(rest[rest.index(after: at)...]) }
            guard let slash = rest.firstIndex(of: "/") else { return nil }
            host = String(rest[..<slash])
            rest = String(rest[rest.index(after: slash)...])
        } else if let colon = rest.firstIndex(of: ":") {
            host = String(rest[..<colon])
            if let at = host.firstIndex(of: "@") { host = String(host[host.index(after: at)...]) }
            rest = String(rest[rest.index(after: colon)...])
        } else {
            return nil
        }
        if let colon = host.firstIndex(of: ":") { host = String(host[..<colon]) }
        guard host.lowercased().contains("github") else { return nil }
        if rest.hasSuffix(".git") { rest.removeLast(4) }
        let parts = rest.split(separator: "/").map(String.init)
        guard parts.count >= 2 else { return nil }
        self.host = host
        owner = parts[parts.count - 2]
        name = parts[parts.count - 1]
    }
}

/// プルリクエストを出す先。origin が GitHub の fork なら、その元のリポジトリ（`forkOwner` は fork の持ち主。一覧は
/// その fork から出したものだけにする）。fork でなければ origin。
struct PullRequestTarget: Equatable, Sendable {
    let repo: GitHubRepository
    let forkOwner: String?
    /// fork の持ち主が組織（プルリクエストの作者は人なので、作者では絞れない）。
    var forkInOrganization = false

    /// fork から元のリポジトリへ出す。既定のブランチ（fork の main など）からも出せる。
    var isFork: Bool { forkOwner != nil }

    /// `gh pr create --head` に渡す形（fork なら `持ち主:ブランチ`）。
    func head(_ branch: String) -> String { forkOwner.map { "\($0):\(branch)" } ?? branch }

    /// 一覧のうち、この先に出したもの（fork なら、その fork から出したものだけ）。
    func mine<T>(_ list: [T], owner: (T) -> String?) -> [T] {
        guard let forkOwner else { return list }
        return list.filter { owner($0)?.lowercased() == forkOwner.lowercased() }
    }
}

/// 開いたリポジトリの GitHub（`RepositoryActions.gitHub`）: origin（なければ最初のリモート）のリポジトリと
/// リモートの名前、プルリクエストを出す先（SSH 先の gh で読めたとき）。
struct GitHubLink {
    let repo: GitHubRepository
    let remote: String
    var target: PullRequestTarget?
}

/// head のリポジトリの持ち主（`gh pr list --json headRepositoryOwner`）。
struct RepositoryOwner: Decodable, Sendable, Hashable { let login: String }

/// マージされたプルリクエスト（`gh pr list --state merged --json`）。`headRefOid` はマージしたときの head。
struct MergedPullRequest: Decodable, Sendable, Equatable {
    let number: Int
    let headRefName: String
    let headRefOid: String
    let headRepositoryOwner: RepositoryOwner?
}

/// 開いているプルリクエスト（`gh pr list --json`）。
struct PullRequest: Decodable, Sendable, Hashable {
    struct Author: Decodable, Sendable, Hashable { let login: String }
    struct Check: Decodable, Sendable, Hashable {
        /// CheckRun なら status・conclusion、StatusContext なら state。
        let status: String?
        let conclusion: String?
        let state: String?
    }

    let number: Int
    let title: String
    let url: String
    let headRefName: String
    let baseRefName: String
    let isDraft: Bool
    let author: Author
    let reviewDecision: String?
    let statusCheckRollup: [Check]?
    /// head のコミット ID（Show Checks で、そのコミットのチェックを読む）。
    let headRefOid: String?
    let headRepositoryOwner: RepositoryOwner?

    enum CI { case passing, failing, pending, none }

    /// CI の状態: 1 つでも失敗なら失敗、走っているものがあれば途中、すべて成功なら成功（macOS と同じ）。
    var ci: CI {
        guard let checks = statusCheckRollup, !checks.isEmpty else { return .none }
        let results = checks.map { ($0.conclusion ?? $0.state ?? "").uppercased() }
        if results.contains(where: { ["FAILURE", "ERROR", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED"].contains($0) }) {
            return .failing
        }
        if checks.contains(where: { ($0.status ?? "").uppercased() != "COMPLETED" && $0.state == nil })
            || results.contains(where: { ["PENDING", "EXPECTED", ""].contains($0) }) {
            return .pending
        }
        return .passing
    }

    var ciMark: String {
        switch ci {
        case .passing: "✓"
        case .failing: "✗"
        case .pending: "●"
        case .none: ""
        }
    }

    /// 行の下の 1 行: 作者・ブランチ、CI とレビュー（macOS のツールチップの中身。draft は右端の印に出す）。
    var summary: String {
        let ci = switch ci {
        case .passing: "CI passed"
        case .failing: "CI failed"
        case .pending: "CI running"
        case .none: ""
        }
        let review = switch reviewDecision {
        case "APPROVED": L("Approved")
        case "CHANGES_REQUESTED": L("Changes requested")
        case "REVIEW_REQUIRED": L("Review required")
        default: ""
        }
        return (["\(author.login) · \(headRefName) → \(baseRefName)", ci, review]).filter { !$0.isEmpty }
            .joined(separator: " · ")
    }
}

/// 1 つのコミットのチェック 1 つ（GitHub Actions のジョブ、または外部の status）。macOS と同じ。
struct CommitCheck: Sendable, Hashable {
    let name: String
    /// CheckRun なら conclusion（走っている途中は status）、status context なら state。小文字。
    let result: String
    let url: String?
    /// かかった時間（秒。終わっていなければ nil）。
    let seconds: Int?

    /// 行の見た目に使う状態。取り消しは失敗ではない（やり直す前の run や、上書きされた run）。
    var ci: PullRequest.CI {
        switch result {
        case "success": .passing
        case "failure", "error", "timed_out", "action_required", "startup_failure", "stale": .failing
        case "queued", "in_progress", "pending", "waiting", "requested", "expected": .pending
        default: .none
        }
    }

    var isCancelled: Bool { result == "cancelled" }

    /// 同じ名前のチェック（やり直しや上書きで run が増えたもの）を 1 つにまとめる。成功があれば成功 1 つ、なければ
    /// 失敗、走っている途中、取り消し、その他の順で代表を選ぶ。順は読んだ順（新しい run が先）。
    static func collapsed(_ checks: [CommitCheck]) -> [CommitCheck] {
        var names: [String] = []
        var runs: [String: [CommitCheck]] = [:]
        for check in checks {
            if runs[check.name] == nil { names.append(check.name) }
            runs[check.name, default: []].append(check)
        }
        let rank: (CommitCheck) -> Int = { check in
            switch check.ci {
            case .passing: 0
            case .failing: 1
            case .pending: 2
            case .none: check.isCancelled ? 3 : 4
            }
        }
        return names.compactMap { runs[$0]?.min { rank($0) < rank($1) } }
    }

    var resultLabel: String {
        switch result {
        case "success": "passed"
        case "failure", "error", "startup_failure": "failed"
        case "cancelled": "cancelled"
        case "timed_out": L("timed out")
        case "skipped": "skipped"
        case "neutral": "neutral"
        case "action_required": L("action required")
        case "stale": "stale"
        case "queued", "waiting", "requested", "expected": "queued"
        case "in_progress", "pending": "running"
        default: result
        }
    }
}

/// GitHub との連携。SSH 先の `gh`（GitHub CLI）をエンジンに動かしてもらう（`gh` の命令）。ログインとトークンは
/// SSH 先の gh に任せ、アプリはトークンに触れない（macOS は手元の gh、VSCode の Remote-SSH は SSH 先の gh）。
/// gh がなければ連携の機能を出さない。どれも裏のスレッドで呼ぶ。
enum GitHub {
    enum Failure: LocalizedError {
        /// SSH 先に gh がない。
        case missing
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .missing: "gh (GitHub CLI) isn’t installed on the SSH host."
            case let .failed(message): message
            }
        }
    }

    private struct Output: Decodable {
        let found: Bool
        let status: Int?
        let stdout: String?
        let stderr: String?
    }

    /// SSH 先の gh を、リポジトリのフォルダで動かして標準出力を返す。
    static func run(_ repository: Repository, _ args: [String]) throws -> Data {
        let out = try repository.info(["op": "gh", "args": args], as: Output.self)
        guard out.found else { throw Failure.missing }
        guard out.status == 0 else {
            let message = (out.stderr ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure.failed(message.isEmpty ? "gh exited with \(out.status.map(String.init) ?? "a signal")." : message)
        }
        return Data((out.stdout ?? "").utf8)
    }

    private struct Remotes: Decodable {
        struct Remote: Decodable { let name: String; let fetchUrl: String }
        let remotes: [Remote]
    }

    /// origin（なければ最初のリモート）が GitHub なら、そのリポジトリ。
    static func repository(of repository: Repository) -> GitHubRepository? { link(of: repository)?.repo }

    /// origin（なければ最初のリモート）が GitHub なら、そのリポジトリとリモートの名前（出す先はまだ読まない）。
    static func link(of repository: Repository) -> GitHubLink? {
        let remotes = try? repository.info(["op": "remotes"], as: Remotes.self)
        guard let remote = remotes?.remotes.first(where: { $0.name == "origin" }) ?? remotes?.remotes.first,
              let repo = GitHubRepository(remoteURL: remote.fetchUrl) else { return nil }
        return GitHubLink(repo: repo, remote: remote.name)
    }

    /// 読めた fork の元（slug → 元と、持ち主が組織か。fork でなければ nil）。
    nonisolated(unsafe) private static var parents: [String: (repo: GitHubRepository, organization: Bool)?] = [:]
    private static let lock = NSLock()

    /// `origin` のリポジトリからプルリクエストを出す先（fork なら元のリポジトリ）。gh がなければ投げる。
    static func target(_ origin: GitHubRepository, in repository: Repository) throws -> PullRequestTarget {
        let known = lock.withLock { parents[origin.slug] }
        let parent: (repo: GitHubRepository, organization: Bool)?
        if let known {
            parent = known
        } else {
            struct View: Decodable {
                struct Parent: Decodable { let name: String; let owner: RepositoryOwner }
                let parent: Parent?
                let isInOrganization: Bool?
            }
            let data = try run(repository, ["repo", "view", origin.slug, "--json", "parent,isInOrganization"])
            let view = try JSONDecoder().decode(View.self, from: data)
            parent = view.parent.map { (GitHubRepository(host: origin.host, owner: $0.owner.login, name: $0.name), view.isInOrganization == true) }
            lock.withLock { parents[origin.slug] = .some(parent) }
        }
        guard let parent else { return PullRequestTarget(repo: origin, forkOwner: nil) }
        return PullRequestTarget(repo: parent.repo, forkOwner: origin.owner, forkInOrganization: parent.organization)
    }

    /// `pr list` の、fork のときの引数（その fork の持ち主が出したものに絞り、head の持ち主も読む）。
    private static func forkArguments(_ target: PullRequestTarget) -> (args: [String], field: String) {
        guard let owner = target.forkOwner else { return ([], "") }
        return (target.forkInOrganization ? [] : ["--author", owner], ",headRepositoryOwner")
    }

    private static func limit(_ count: Int, _ target: PullRequestTarget) -> String {
        String(target.forkInOrganization ? 300 : count)
    }

    /// 開いているプルリクエスト（新しい順、最大 50 件）。
    static func pullRequests(_ target: PullRequestTarget, in repository: Repository) throws -> [PullRequest] {
        let fork = forkArguments(target)
        let data = try run(repository, [
            "pr", "list", "-R", target.repo.slug, "--state", "open", "--limit", limit(50, target),
            "--json", "number,title,url,headRefName,baseRefName,isDraft,author,reviewDecision,statusCheckRollup,headRefOid" + fork.field,
        ] + fork.args)
        return target.mine(try JSONDecoder().decode([PullRequest].self, from: data)) { $0.headRepositoryOwner?.login }
    }

    /// マージされたプルリクエスト（新しい順、最大 200 件）。squash・rebase で取り込んだブランチを見分ける。
    static func mergedPullRequests(_ target: PullRequestTarget, in repository: Repository) throws -> [MergedPullRequest] {
        let fork = forkArguments(target)
        let data = try run(repository, [
            "pr", "list", "-R", target.repo.slug, "--state", "merged", "--limit", limit(200, target),
            "--json", "number,headRefName,headRefOid" + fork.field,
        ] + fork.args)
        return target.mine(try JSONDecoder().decode([MergedPullRequest].self, from: data)) { $0.headRepositoryOwner?.login }
    }

    /// 開いている Issue（新しい順、最大 30 件）。コミットのメッセージの #123 の候補。
    static func issues(_ repo: GitHubRepository, in repository: Repository) throws -> [(number: Int, title: String)] {
        struct Issue: Decodable { let number: Int; let title: String }
        let data = try run(repository, ["issue", "list", "-R", repo.slug, "--state", "open", "--limit", "30", "--json", "number,title"])
        return try JSONDecoder().decode([Issue].self, from: data).map { ($0.number, $0.title) }
    }

    /// 既定のブランチ（プルリクエストの base の初期値）。
    static func defaultBranch(_ repo: GitHubRepository, in repository: Repository) -> String? {
        struct View: Decodable {
            struct Ref: Decodable { let name: String }
            let defaultBranchRef: Ref?
        }
        let data = try? run(repository, ["repo", "view", repo.slug, "--json", "defaultBranchRef"])
        return data.flatMap { try? JSONDecoder().decode(View.self, from: $0) }?.defaultBranchRef?.name
    }

    /// `head` のブランチからプルリクエストを作り、その URL を返す。そのブランチを push してあること。
    static func createPullRequest(
        _ target: PullRequestTarget, branch: String, title: String, body: String, base: String, draft: Bool, in repository: Repository
    ) throws -> String {
        var args = ["pr", "create", "-R", target.repo.slug, "--head", target.head(branch), "--title", title, "--body", body, "--base", base]
        if draft { args.append("--draft") }
        return String(decoding: try run(repository, args), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// ブランチ `branches`（GitHub の先）とコミット `tips`（16 進。手元の先）から数えた直近のコミット（それぞれ `count`
    /// 個まで）の CI の状態と、作者の GitHub のアバターの URL（メールアドレス → URL）。GraphQL で 1 回に読む（macOS と
    /// 同じ）。GitHub にないブランチ・コミット（push していない）は飛ばす。
    static func commitStatuses(
        _ repo: GitHubRepository, branches: [String], tips: [String], count: Int = 100,
        ci readsCI: Bool = true, avatars readsAvatars: Bool = true, in repository: Repository
    ) throws -> (ci: [String: PullRequest.CI], avatars: [String: URL]) {
        guard !branches.isEmpty || !tips.isEmpty, readsCI || readsAvatars else { return ([:], [:]) }
        // 読まないものは問い合わせに入れない（macOS の Accounts の設定と同じ）。
        let wanted = (readsAvatars ? " author { email avatarUrl(size: 96) }" : "") + (readsCI ? " statusCheckRollup { state }" : "")
        let history = "... on Commit { history(first: \(count)) { nodes { oid\(wanted) } } }"
        // ブランチ・コミットごとに別名を付けて並べる（b0・b1 …、c0・c1 …）。
        let fields = branches.indices.map { "b\($0): ref(qualifiedName: $r\($0)) { target { \(history) } }" }
            + tips.indices.map { "c\($0): object(oid: $o\($0)) { \(history) }" }
        let variables = branches.indices.map { "$r\($0): String!" } + tips.indices.map { "$o\($0): GitObjectID!" }
        let query = """
            query($owner: String!, $name: String!, \(variables.joined(separator: ", "))) {
              repository(owner: $owner, name: $name) { \(fields.joined(separator: "\n")) } }
            """
        var args = ["api", "graphql", "-f", "query=\(query)", "-f", "owner=\(repo.owner)", "-f", "name=\(repo.name)"]
        if repo.host != "github.com" { args += ["--hostname", repo.host] }
        for (i, branch) in branches.enumerated() { args += ["-f", "r\(i)=refs/heads/\(branch)"] }
        for (i, tip) in tips.enumerated() { args += ["-f", "o\(i)=\(tip)"] }
        let data = try run(repository, args)
        struct Node: Decodable {
            struct Author: Decodable { let email: String?; let avatarUrl: String? }
            struct Rollup: Decodable { let state: String }
            let oid: String
            let author: Author?
            let statusCheckRollup: Rollup?
        }
        struct Commit: Decodable {
            struct History: Decodable { let nodes: [Node] }
            let history: History?
        }
        /// ブランチ（b…）は `target` の下に、コミット（c…）はそのまま `history` がある。
        struct Field: Decodable {
            let target: Commit?
            let history: Commit.History?
            var nodes: [Node] { (target?.history ?? history)?.nodes ?? [] }
        }
        struct Response: Decodable {
            struct Body: Decodable { let repository: [String: Field?]? }
            let data: Body?
        }
        let response = try JSONDecoder().decode(Response.self, from: data)
        var ci: [String: PullRequest.CI] = [:]
        var avatars: [String: URL] = [:]
        for field in (response.data?.repository ?? [:]).values {
            for node in field?.nodes ?? [] {
                if let state = node.statusCheckRollup?.state {
                    ci[node.oid] = switch state {
                    case "SUCCESS": .passing
                    case "FAILURE", "ERROR": .failing
                    default: .pending
                    }
                }
                if let email = node.author?.email?.lowercased(), !email.isEmpty,
                   let url = node.author?.avatarUrl.flatMap(URL.init(string:)) {
                    avatars[email] = url
                }
            }
        }
        return (ci, avatars)
    }

    /// `sha` のコミットのチェック（Actions の check run と、外部の status）。印を押したときに読む。
    static func commitChecks(_ repo: GitHubRepository, sha: String, in repository: Repository) throws -> [CommitCheck] {
        var host: [String] = []
        if repo.host != "github.com" { host = ["--hostname", repo.host] }
        let base = "repos/\(repo.owner)/\(repo.name)/commits/\(sha)"
        struct Runs: Decodable {
            struct Run: Decodable {
                let name: String
                let status: String?
                let conclusion: String?
                let html_url: String?
                let started_at: String?
                let completed_at: String?
            }
            let check_runs: [Run]
        }
        struct Status: Decodable {
            struct Context: Decodable {
                let context: String
                let state: String
                let target_url: String?
            }
            let statuses: [Context]
        }
        let runs = try JSONDecoder().decode(Runs.self, from: try run(repository, ["api", "\(base)/check-runs?per_page=100"] + host))
        let status = try JSONDecoder().decode(Status.self, from: try run(repository, ["api", "\(base)/status"] + host))
        let iso = ISO8601DateFormatter()
        var out: [CommitCheck] = []
        for run in runs.check_runs {
            let result = (run.conclusion ?? run.status ?? "").lowercased()
            var seconds: Int?
            if let s = run.started_at.flatMap(iso.date(from:)), let e = run.completed_at.flatMap(iso.date(from:)) {
                seconds = Int(e.timeIntervalSince(s))
            }
            out.append(CommitCheck(name: run.name, result: result, url: run.html_url, seconds: seconds))
        }
        for context in status.statuses {
            out.append(CommitCheck(name: context.context, result: context.state.lowercased(), url: context.target_url, seconds: nil))
        }
        return out
    }

    /// プルリクエストのブランチをチェックアウトする（`gh pr checkout`。SSH 先のリポジトリのフォルダで）。
    static func checkout(_ number: Int, target: PullRequestTarget, in repository: Repository) throws {
        _ = try run(repository, ["pr", "checkout", "\(number)", "-R", target.repo.slug])
    }
}

extension RepositoryActions {
    /// プルリクエストのブランチを SSH 先でチェックアウトする（`gh pr checkout`。macOS の Checkout #n…）。
    func checkoutPullRequest(_ pr: PullRequest, target: PullRequestTarget) {
        let alert = UIAlertController(title: L("Checkout #%ld?", Int(pr.number)), message: L("“%@” is checked out as a local branch.", "\(pr.title)"),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        alert.addAction(UIAlertAction(title: "Checkout", style: .default) { [self] _ in
            read(L("Couldn’t Check Out #%ld", Int(pr.number)), { [repository] in
                try GitHub.checkout(pr.number, target: target, in: repository)
            }) { [self] in
                onChanged?()
                refresh()
            }
        })
        host?.present(alert, animated: true)
    }
}

extension RepositoryActions {
    /// Open on GitHub: リポジトリのページ（`branch` があればそのブランチのページ）をブラウザで開く。
    func openOnGitHub(branch: String? = nil) {
        guard let gitHub else { return }
        var url = gitHub.repo.webURL
        if let branch { url = url.appendingPathComponent("tree").appendingPathComponent(branch) }
        UIApplication.shared.open(url)
    }

    /// `branch` からプルリクエストを作れるか（GitHub のリポジトリで gh が使え、fork でなければ既定のブランチでない）。
    func canCreatePullRequest(from branch: String, defaultBranch: String?) -> Bool {
        guard let target = gitHub?.target else { return false }
        return target.isFork || branch != defaultBranch
    }

    struct PullRequestFacts {
        let item: RefItem?
        let there: RefItem?
        let message: String?
        let base: String?
    }

    /// プルリクエストを作る前に読むもの: 手元のブランチ、送り先のリモートの同じ名前のブランチ、先頭のコミットの
    /// メッセージ、既定のブランチ。
    nonisolated private static func pullRequestFacts(
        _ repository: Repository, branch: String, link: GitHubLink, target: PullRequestTarget
    ) throws -> PullRequestFacts {
        let refs = try repository.loadRefs()
        let local = refs.items.filter { $0.kind == .local && $0.name == branch }.first
        let remoteName = "\(link.remote)/\(branch)"
        let there = refs.items.filter { $0.kind == .remote && $0.name == remoteName }.first
        var tip = "HEAD"
        if let oid = local?.target { tip = oid.map { String(format: "%02x", $0) }.joined() }
        let message = (try? repository.run(["op": "commitMessage", "oid": tip]))?.text
        return PullRequestFacts(item: local, there: there, message: message, base: GitHub.defaultBranch(target.repo, in: repository))
    }

    /// Create Pull Request…（macOS と同じ）: まだ push していない（上流がない・先行コミットがある）なら、まず Push・
    /// Publish のシートを出し、送り終えたらそのまま作る。origin が fork なら元のリポジトリへ出し、送る先は上流でなく
    /// fork の同じ名前のブランチ（手元と同じコミットでなければ、まずそこへ送る）。題と本文はブランチの先頭のコミットの
    /// メッセージから、base は既定のブランチから。
    func createPullRequest(from branch: String, pushed: Bool = false) {
        guard let link = gitHub, let target = link.target else { return }
        read(L("Couldn’t Create the Pull Request"), { [repository] in
            try Self.pullRequestFacts(repository, branch: branch, link: link, target: target)
                }) { [self] (facts: PullRequestFacts) in
            let (item, there, message, base) = (facts.item, facts.there, facts.message, facts.base)
            if !target.isFork, branch == base {
                return inform("Can’t Create a Pull Request", "\(branch) is the default branch. Create one from another branch.")
            }
            let again: () -> Void = { [weak self] in self?.createPullRequest(from: branch, pushed: true) }
            if !pushed {
                if target.isFork {
                    if let item, there?.target != item.target {
                        return ask(L("Push %@ to %@?", "\(branch)", "\(link.remote)"),
                                   L("The pull request is made from %@, so it is sent there first.", "\(link.remote)/\(branch)"),
                                   actions: [("Push", .default, { [self] in
                                       perform([["op": "push", "remote": link.remote, "branch": branch, "remoteBranch": branch,
                                                 "force": false, "setUpstream": item.detail == nil]],
                                               failure: L("Couldn’t Push"), succeeded: again)
                                   })])
                    }
                } else if item?.detail == nil || item?.gone == true {
                    return publish(branch: branch, then: again)
                } else if (item?.ahead ?? 0) > 0 {
                    return push(branch: branch, then: again)
                }
            }
            let parts = (message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
            let title = parts.first.map(String.init).flatMap { $0.isEmpty ? nil : $0 } ?? branch
            let body = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let form = UIHostingController(rootView: CreatePullRequestView(
                branch: branch, title: title, body: body, base: base ?? "main"
            ) { [weak self] answer in
                self?.host?.dismiss(animated: true)
                guard let self, let answer else { return }
                read(L("Couldn’t Create the Pull Request"), { [repository] in
                    try GitHub.createPullRequest(target, branch: branch, title: answer.title, body: answer.body, base: answer.base,
                                                 draft: answer.draft, in: repository)
                }) { url in
                    self.onReloadGitHub?()
                    let done = UIAlertController(title: L("Pull Request Created"), message: url, preferredStyle: .alert)
                    done.addAction(UIAlertAction(title: L("Close"), style: .cancel))
                    done.addAction(UIAlertAction(title: L("Open in Browser"), style: .default) { _ in
                        if let link = URL(string: url) { UIApplication.shared.open(link) }
                    })
                    self.host?.present(done, animated: true)
                }
            })
            form.modalPresentationStyle = .formSheet
            host?.present(form, animated: true)
        }
    }
}

/// Create Pull Request… のシート（macOS と同じ項目: 題・base・本文・draft）。
struct CreatePullRequestView: View {
    struct Answer {
        let title: String
        let body: String
        let base: String
        let draft: Bool
    }

    let branch: String
    @State private var title: String
    @State private var message: String
    @State private var base: String
    @State private var draft = false
    let done: (Answer?) -> Void

    init(branch: String, title: String, body: String, base: String, done: @escaping (Answer?) -> Void) {
        self.branch = branch
        _title = State(initialValue: title)
        _message = State(initialValue: body)
        _base = State(initialValue: base)
        self.done = done
    }

    private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title)
                    LabeledContent("base") {
                        TextField("main", text: $base)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                    }
                } footer: {
                    Text(L("From %@", "\(branch)"))
                }
                Section(L("Body")) {
                    TextEditor(text: $message)
                        .frame(minHeight: 160)
                }
                Section {
                    Toggle(L("Create as Draft"), isOn: $draft)
                }
            }
            .navigationTitle("Create Pull Request")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { done(nil) } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Create")) { done(Answer(title: trimmed(title), body: message, base: trimmed(base), draft: draft)) }
                        // 題と base が空の間は押せない（macOS と同じ）。
                        .disabled(trimmed(title).isEmpty || trimmed(base).isEmpty)
                }
            }
        }
    }
}

/// CI の印（History の行・プルリクエストの Show Checks）を押したときの吹き出し（macOS の CIPopover と同じ）。GitHub の
/// コミットのチェックを 1 つずつ、結果・名前・かかった時間で並べる。名前を押すとそのログを、下のボタンでコミットの
/// チェックのページをブラウザで開く。チェックは開いてから読む。
struct CIChecksView: View {
    let status: PullRequest.CI
    let sha: String
    let repo: GitHubRepository
    let load: @Sendable () throws -> [CommitCheck]

    @State private var checks: [CommitCheck]?
    @State private var failure: String?

    static func look(_ ci: PullRequest.CI) -> (symbol: String, color: Color, label: String) {
        switch ci {
        case .passing: ("checkmark.circle.fill", .green, L("CI: passed"))
        case .failing: ("xmark.circle.fill", .red, L("CI: failed"))
        case .pending: ("circle.fill", .orange, L("CI: running"))
        case .none: ("circle", .secondary, L("No CI"))
        }
    }

    private var sorted: [CommitCheck] {
        let order: (CommitCheck) -> Int = { c in
            switch c.ci {
            case .failing: 0
            case .pending: 1
            case .none: c.isCancelled ? 2 : 4
            case .passing: 3
            }
        }
        return CommitCheck.collapsed(checks ?? []).sorted { (order($0), $0.name) < (order($1), $1.name) }
    }

    private static func duration(_ seconds: Int) -> String {
        seconds < 60 ? "\(seconds)s" : seconds < 3600 ? "\(seconds / 60)m \(seconds % 60)s" : "\(seconds / 3600)h \(seconds % 3600 / 60)m"
    }

    var body: some View {
        let look = Self.look(status)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(look.label, systemImage: look.symbol)
                    .font(.headline)
                    .foregroundStyle(look.color)
                Spacer()
                Text(sha.prefix(8))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
            }
            if let failure {
                Text(L("Couldn’t read the checks: %@", "\(failure)")).font(.footnote).foregroundStyle(.secondary)
            } else if checks == nil {
                Text("Loading the checks…").font(.footnote).foregroundStyle(.secondary)
            } else if sorted.isEmpty {
                Text("No checks on this commit.").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(L("%ld checks", Int(sorted.count))).font(.footnote).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(sorted, id: \.self) { check in
                        // 取り消しで終わったものは、失敗ではなく止まった印（灰色）。
                        let mark = check.isCancelled ? (symbol: "slash.circle", color: Color.secondary, label: "") : Self.look(check.ci)
                        HStack(spacing: 6) {
                            Image(systemName: mark.symbol).foregroundStyle(mark.color).font(.caption)
                            if let url = check.url.flatMap(URL.init(string:)) {
                                Link(check.name, destination: url).font(.footnote).lineLimit(1).truncationMode(.tail)
                            } else {
                                Text(check.name).font(.footnote).lineLimit(1).truncationMode(.tail)
                            }
                            Spacer(minLength: 8)
                            Text(check.resultLabel + (check.seconds.map { "  " + Self.duration($0) } ?? ""))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button(L("Open on GitHub")) {
                    UIApplication.shared.open(repo.webURL.appendingPathComponent("commit/\(sha)/checks"))
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .task {
            let load = load
            do {
                checks = try await Task.detached { try load() }.value
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

/// コミットのメッセージで `#` を打ったときの候補の一覧（macOS の #123 の補完のメニュー）。
struct IssueCandidatesView: View {
    let items: [(number: Int, title: String)]
    let choose: (Int) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(items.prefix(30), id: \.number) { item in
                    Button { choose(item.number) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("#\(item.number)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            Text(item.title).font(.callout).lineLimit(1).foregroundStyle(.primary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 14)
                }
            }
        }
        .frame(width: 320)
    }
}
