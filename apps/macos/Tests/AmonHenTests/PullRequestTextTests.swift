import Foundation
import Testing

@testable import AmonHen

/// Create Pull Request… のシートの初期値・雛形探し・下書き。
struct PullRequestTextTests {
    /// 木の代わり: パスの一覧から、フォルダごとの中身を返す。
    private func tree(_ paths: [String]) -> (String) -> [PullRequestTemplates.Entry] {
        { dir in
            let prefix = dir.isEmpty ? "" : dir + "/"
            var seen = Set<String>()
            var out: [PullRequestTemplates.Entry] = []
            for path in paths where path.hasPrefix(prefix) {
                let rest = path.dropFirst(prefix.count).split(separator: "/", omittingEmptySubsequences: false)
                guard let name = rest.first.map(String.init), seen.insert(name).inserted else { continue }
                out.append((name, rest.count > 1))
            }
            return out
        }
    }

    @Test func titleComesFromTheOnlyCommitOrTheBranchName() {
        #expect(PullRequestText.title(branch: "fix-cache", subjects: ["Count cache hits"]) == "Count cache hits")
        #expect(PullRequestText.title(branch: "create-pr_flow", subjects: ["b", "a"]) == "Create pr flow")
        #expect(PullRequestText.title(branch: "feature/cache", subjects: []) == "Feature/cache")
    }

    @Test func bodyPutsTheCommitsAboveTheTemplate() {
        let template = "## Summary\n\n## Test plan\n"
        // 1 コミット: その本文が上。
        #expect(PullRequestText.body(subjects: ["Count hits"], onlyBody: "The rate shows the size.\n", template: template)
            == "The rate shows the size.\n\n## Summary\n\n## Test plan")
        // 本文のないコミット: 雛形だけ。
        #expect(PullRequestText.body(subjects: ["Count hits"], onlyBody: "", template: template) == "## Summary\n\n## Test plan")
        // いくつも: 件名の一覧（古い順）が上。
        #expect(PullRequestText.body(subjects: ["Second", "First"], onlyBody: "", template: template)
            == "- First\n- Second\n\n## Summary\n\n## Test plan")
        // 雛形なし。
        #expect(PullRequestText.body(subjects: ["Second", "First"], onlyBody: "", template: nil) == "- First\n- Second")
        #expect(PullRequestText.body(subjects: [], onlyBody: "", template: nil) == "")
    }

    @Test func splitsAMessageAndASuggestion() {
        let message = PullRequestText.split("Count hits\n\nThe rate shows the size.\n\nSigned-off-by: A\n")
        #expect(message.subject == "Count hits")
        #expect(message.body == "The rate shows the size.\n\nSigned-off-by: A")
        let suggestion = PullRequestText.suggestion("# Count cache hits\n\n## Summary\nCounts.\n")
        #expect(suggestion.title == "Count cache hits")
        #expect(suggestion.body == "## Summary\nCounts.")
        #expect(PullRequestText.suggestion("Count").body == "")
    }

    @Test func findsGitHubTemplatesInOrder() {
        let found = PullRequestTemplates.find(list: tree([
            "README.md", "src/main.rs", "docs/pull_request_template.md", ".github/PULL_REQUEST_TEMPLATE.md",
            ".github/PULL_REQUEST_TEMPLATE/release.md", ".github/PULL_REQUEST_TEMPLATE/bugfix.md",
            ".github/workflows/ci.yml",
        ]))
        #expect(found.map(\.path) == [
            ".github/PULL_REQUEST_TEMPLATE.md", "docs/pull_request_template.md",
            ".github/PULL_REQUEST_TEMPLATE/bugfix.md", ".github/PULL_REQUEST_TEMPLATE/release.md",
        ])
        #expect(found.allSatisfy { $0.system == .gitHub })
        // 選ばなくても使うのは、最初に見つけた 1 つだけ。
        #expect(found.map(\.isDefault) == [true, false, false, false])
        #expect(PullRequestTemplates.initial(found)?.path == ".github/PULL_REQUEST_TEMPLATE.md")
    }

    @Test func findsOtherHostingsTemplatesButDoesNotPickThem() {
        let found = PullRequestTemplates.find(list: tree([
            ".gitlab/merge_request_templates/Default.md", ".gitlab/merge_request_templates/Release.md",
            ".gitlab/merge_request_templates/notes.txt", ".gitlab/issue_templates/Bug.md",
            ".gitea/pull_request_template.md", ".forgejo/PULL_REQUEST_TEMPLATE.md",
            ".azuredevops/pull_request_template.md", ".azuredevops/pull_request_template/hotfix.md",
            ".azuredevops/pull_request_template/branches/release.md",
        ]))
        #expect(found.map(\.path) == [
            ".gitlab/merge_request_templates/Default.md", ".gitlab/merge_request_templates/Release.md",
            ".gitea/pull_request_template.md", ".forgejo/PULL_REQUEST_TEMPLATE.md",
            ".azuredevops/pull_request_template.md", ".azuredevops/pull_request_template/hotfix.md",
            ".azuredevops/pull_request_template/branches/release.md",
        ])
        #expect(found.map(\.system) == [.gitLab, .gitLab, .gitea, .forgejo, .azureDevOps, .azureDevOps, .azureDevOps])
        // GitHub のものがなければ、開いたときは「なし」。
        #expect(PullRequestTemplates.initial(found) == nil)
    }

    @Test func takesOnlyTheFilesEachHostingReadsAsText() {
        // Gitea・Forgejo の雛形は `.md` だけ（`.yaml` は欄の定義、`.txt` は読まれない）。
        let forms = PullRequestTemplates.find(list: tree([
            ".gitea/pull_request_template.yaml", ".gitea/PULL_REQUEST_TEMPLATE.txt", ".forgejo/pull_request_template.yml",
            ".forgejo/pull_request_template",
        ]))
        #expect(forms.isEmpty)
        // Azure DevOps は `.md` と `.txt`。GitHub は拡張子なしも。
        let found = PullRequestTemplates.find(list: tree([
            ".vsts/pull_request_template.txt", ".vsts/pull_request_template/notes", "PULL_REQUEST_TEMPLATE",
            ".github/PULL_REQUEST_TEMPLATE/form.yml",
        ]))
        #expect(found.map(\.path) == ["PULL_REQUEST_TEMPLATE", ".vsts/pull_request_template.txt"])
        #expect(found.map(\.system) == [.gitHub, .azureDevOps])
    }

    @Test func findsAzureDevOpsBranchTemplatesInEveryPlaceAndInFolders() {
        let found = PullRequestTemplates.find(list: tree([
            "docs/pull_request_template.md", "docs/pull_request_template/extra.md",
            "docs/pull_request_template/branches/feature.md",
            "pull_request_template/branches/release/october.md", "pull_request_template/branches/release/october/week1.txt",
            ".azuredevops/pull_request_template/branches/main.md",
        ]))
        // `docs/` と根の 1 つと追加のものは GitHub と同じファイルなので、GitHub のものとして 1 度だけ並ぶ。
        #expect(found.filter { $0.system == .gitHub }.map(\.path) == [
            "docs/pull_request_template.md", "docs/pull_request_template/extra.md",
        ])
        #expect(found.filter { $0.system == .azureDevOps }.map(\.path) == [
            ".azuredevops/pull_request_template/branches/main.md",
            "docs/pull_request_template/branches/feature.md",
            "pull_request_template/branches/release/october.md",
            "pull_request_template/branches/release/october/week1.txt",
        ])
        #expect(Set(found.map(\.path)).count == found.count)
    }

    @Test func picksTheOnlyGitHubTemplateAndNothingWhenThereAreSeveral() {
        let one = PullRequestTemplates.find(list: tree([".github/PULL_REQUEST_TEMPLATE/feature.md"]))
        #expect(PullRequestTemplates.initial(one)?.path == ".github/PULL_REQUEST_TEMPLATE/feature.md")
        let two = PullRequestTemplates.find(list: tree([
            ".github/PULL_REQUEST_TEMPLATE/feature.md", ".github/PULL_REQUEST_TEMPLATE/bugfix.md",
        ]))
        #expect(two.count == 2)
        #expect(PullRequestTemplates.initial(two) == nil)
        #expect(PullRequestTemplates.find(list: tree(["README.md", "docs/guide.md"])).isEmpty)
    }

    @Test func keepsADraftPerBranchUnlessItIsTheInitialText() {
        let suite = "PullRequestTextTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let drafts = PullRequestDrafts(defaults: defaults)
        let initial = (title: "Fix cache", body: "- First")
        drafts.save(("Fix the cache", "Why."), initial: initial, repository: "/w/a", branch: "fix")
        #expect(drafts.load(repository: "/w/a", branch: "fix")?.title == "Fix the cache")
        #expect(drafts.load(repository: "/w/a", branch: "fix")?.body == "Why.")
        #expect(drafts.load(repository: "/w/a", branch: "other") == nil)
        #expect(drafts.load(repository: "/w/b", branch: "fix") == nil)
        // 初期値に戻したら、覚えない。
        drafts.save(initial, initial: initial, repository: "/w/a", branch: "fix")
        #expect(drafts.load(repository: "/w/a", branch: "fix") == nil)
        drafts.save(("Fix the cache", ""), initial: initial, repository: "/w/a", branch: "fix")
        drafts.remove(repository: "/w/a", branch: "fix")
        #expect(drafts.load(repository: "/w/a", branch: "fix") == nil)
    }

    @Test func cutsLongExamples() {
        let text = PullRequestText.examples([("Add a limit", String(repeating: "x", count: 2000)), ("Fix order", "")])
        #expect(text.hasPrefix("Add a limit\n\n" + String(repeating: "x", count: 1500) + "\n…\n---\n"))
        #expect(text.hasSuffix("---\nFix order"))
    }

    @Test func findsTheTemplateADraftEndsWith() {
        let texts = ["## Summary\n", "## Release\n\n- Version:\n", "- Version:\n", ""]
        #expect(PullRequestText.template(endingBody: "Why.\n\n## Release\n\n- Version:\n\n", among: texts) == 1)
        #expect(PullRequestText.template(endingBody: "Why.\n\n## Summary", among: texts) == 0)
        #expect(PullRequestText.template(endingBody: "## Summary\n\nFilled in.", among: texts) == nil)
        #expect(PullRequestText.template(endingBody: "", among: texts) == nil)
    }
}
