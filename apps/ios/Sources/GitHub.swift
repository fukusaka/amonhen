import AmonhenKit
import UIKit

/// GitHub のリポジトリ（リモートの URL から判定する。macOS と同じ）。
struct GitHubRepository: Equatable, Sendable {
    let host: String
    let owner: String
    let name: String

    /// `gh` の `-R` に渡す形。
    var slug: String { host == "github.com" ? "\(owner)/\(name)" : "\(host)/\(owner)/\(name)" }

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

    /// 一覧のうち、この先に出したもの（fork なら、その fork から出したものだけ）。
    func mine<T>(_ list: [T], owner: (T) -> String?) -> [T] {
        guard let forkOwner else { return list }
        return list.filter { owner($0)?.lowercased() == forkOwner.lowercased() }
    }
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
        case "APPROVED": "Approved"
        case "CHANGES_REQUESTED": "Changes requested"
        case "REVIEW_REQUIRED": "Review required"
        default: ""
        }
        return (["\(author.login) · \(headRefName) → \(baseRefName)", ci, review]).filter { !$0.isEmpty }
            .joined(separator: " · ")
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
    static func repository(of repository: Repository) -> GitHubRepository? {
        let remotes = try? repository.info(["op": "remotes"], as: Remotes.self)
        let remote = remotes?.remotes.first { $0.name == "origin" } ?? remotes?.remotes.first
        return remote.flatMap { GitHubRepository(remoteURL: $0.fetchUrl) }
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
            "--json", "number,title,url,headRefName,baseRefName,isDraft,author,reviewDecision,statusCheckRollup" + fork.field,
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

    /// プルリクエストのブランチをチェックアウトする（`gh pr checkout`。SSH 先のリポジトリのフォルダで）。
    static func checkout(_ number: Int, target: PullRequestTarget, in repository: Repository) throws {
        _ = try run(repository, ["pr", "checkout", "\(number)", "-R", target.repo.slug])
    }
}

extension RepositoryActions {
    /// プルリクエストのブランチを SSH 先でチェックアウトする（`gh pr checkout`。macOS の Checkout #n…）。
    func checkoutPullRequest(_ pr: PullRequest, target: PullRequestTarget) {
        let alert = UIAlertController(title: "Checkout #\(pr.number)?", message: "“\(pr.title)” is checked out as a local branch.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Checkout", style: .default) { [self] _ in
            read("Couldn’t Check Out #\(pr.number)", { [repository] in
                try GitHub.checkout(pr.number, target: target, in: repository)
            }) { [self] in
                onChanged?()
                refresh()
            }
        })
        host?.present(alert, animated: true)
    }
}
