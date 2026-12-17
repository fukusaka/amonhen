import AmonhenKit
import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif
import CAmonhen
import CryptoKit
import UIKit

// AI（macOS の Assistant.swift と同じ用途・プロンプト）。iOS では、端末の中のモデル（Apple Intelligence）か、
// SSH 先の CLI（Claude Code・Codex）を Settings > AI で選ぶ。

/// AI に頼むこと。用途ごとにプロンプトを持ち、利用者が書き換えられる。
enum AssistPurpose: String, CaseIterable, Identifiable {
    case translate, explainCommit, explainHunk, suggestMessage, resolveConflict, explainConflict, ask
    var id: String { rawValue }

    var title: String {
        switch self {
        case .translate: L("Translate Commit Message")
        case .explainCommit: L("Explain Commit")
        case .explainHunk: L("Explain Hunk")
        case .suggestMessage: L("Suggest Commit Message")
        case .resolveConflict: L("Resolve Conflict")
        case .explainConflict: L("Explain Conflict")
        case .ask: L("Question")
        }
    }

    /// Settings > AI の用途のタブに出す短い名前。
    var shortTitle: String {
        switch self {
        case .translate: L("Translate Message")
        case .explainCommit: L("Explain Commit")
        case .explainHunk: L("Explain Hunk")
        case .suggestMessage: L("Suggest Message")
        case .resolveConflict: L("Resolve Conflict")
        case .explainConflict: L("Explain Conflict")
        case .ask: L("Question")
        }
    }

    /// プロンプトで使える変数。
    var variables: [String] {
        switch self {
        case .translate: ["message", "language"]
        case .explainCommit: ["message", "diff", "files", "language"]
        case .explainHunk: ["path", "hunk", "message", "language"]
        case .suggestMessage: ["diff", "files", "recent_messages", "language"]
        case .resolveConflict, .explainConflict: ["path", "ours", "theirs", "base", "language"]
        case .ask: ["question", "language"]
        }
    }

    /// Settings の「試す」で差し込む見本の値（プロンプトの書き換えを、実際のリポジトリなしで確かめる）。
    var sampleVariables: [String: String] {
        let diff = """
            --- src/cache.rs
            @@ -10,7 +10,9 @@ impl Cache {
                 pub fn get(&self, key: &str) -> Option<&Value> {
            -        self.map.get(key)
            +        let value = self.map.get(key)?;
            +        self.hits.fetch_add(1, Ordering::Relaxed);
            +        Some(value)
                 }
            """
        let message = "Count cache hits\n\nThe hit rate shows whether the cache size is right."
        return switch self {
        case .translate: ["message": message]
        case .explainCommit: ["message": message, "diff": diff, "files": "src/cache.rs"]
        case .explainHunk: ["path": "src/cache.rs", "hunk": diff, "message": message]
        case .suggestMessage: ["diff": diff, "files": "src/cache.rs", "recent_messages": "Add a size limit to the cache\n---\nFix eviction order"]
        case .resolveConflict, .explainConflict:
            ["path": "src/cache.rs", "ours": "let limit = 100;", "theirs": "let limit = config.limit;", "base": "let limit = 64;"]
        case .ask: ["question": "What does Cache::get count, and where is the count read?"]
        }
    }

    /// 組み込みのプロンプト。
    var defaultPrompt: String {
        switch self {
        case .translate:
            """
            次の git のコミットメッセージを{{language}}に翻訳してください。件名が短くても、件名を含めて文章はすべて訳してください。\
            コード・識別子・パス・コミット ID・URL は訳さずそのまま残し、構成（空行、箇条書き、トレーラー）も保ってください。\
            訳文だけを出力してください。

            {{message}}
            """
        case .explainCommit:
            """
            次の git のコミットを{{language}}で解説してください。
            1. 何を変えたか（要点を箇条書きで）
            2. なぜ変えたと考えられるか
            3. 影響しそうな箇所・注意点
            推測は推測と書いてください。

            # メッセージ
            {{message}}

            # 変更ファイル
            {{files}}

            # 差分
            {{diff}}
            """
        case .explainHunk:
            """
            次の差分の一部（hunk）が何をしているかを{{language}}で短く解説してください。変更の意図として考えられること、\
            気をつけるべき点があれば添えてください。推測は推測と書いてください。

            # ファイル
            {{path}}

            # コミットのメッセージ（あれば）
            {{message}}

            # hunk
            {{hunk}}
            """
        case .suggestMessage:
            """
            次の stage 済みの変更に合う git のコミットメッセージを書いてください。1 行目は 50 文字前後の件名（命令形）、\
            空行のあと必要なら本文（何をなぜ変えたか、72 桁で改行）。このリポジトリの最近のメッセージの書き方（言語・形式）に\
            合わせてください。メッセージだけを出力し、説明や囲みは付けないでください。

            # 最近のメッセージ
            {{recent_messages}}

            # 変更ファイル
            {{files}}

            # 差分
            {{diff}}
            """
        case .resolveConflict:
            """
            {{path}} のマージのコンフリクトを解消してください。Current（今のブランチ）と Incoming（取り込む側）の両方の\
            意図を活かした内容にしてください。どちらかを捨てるべきならそうしてください。

            # 共通の祖先（なければ空）
            {{base}}

            # Current
            {{ours}}

            # Incoming
            {{theirs}}
            """
        case .explainConflict:
            """
            {{path}} のマージのコンフリクトについて、Current と Incoming がそれぞれ何をしようとしているか、\
            どう解消するのがよさそうかを{{language}}で簡潔に説明してください。

            # 共通の祖先（なければ空）
            {{base}}

            # Current
            {{ours}}

            # Incoming
            {{theirs}}
            """
        case .ask:
            """
            このリポジトリについての次の問いに{{language}}で答えてください。必要ならリポジトリのファイルを読んで確かめ、\
            根拠にしたファイルと行を示してください。推測は推測と書いてください。

            # 問い
            {{question}}
            """
        }
    }

    /// 返させる形（アプリが読むので、プロンプトの編集では変えられない。末尾に自動で足す）。
    var outputContract: String? {
        switch self {
        case .resolveConflict:
            """


            出力は次の形の JSON だけにしてください（前後に文章やコードの囲みを付けない）:
            {"text": "解消した後の内容（コンフリクトの範囲を置き換える行。マーカーは含めない）", "reason": "そうした理由（短く、{{language}}で）"}
            """
        default:
            nil
        }
    }
}


/// AI の使い方。Claude Code・Codex は SSH 先で動かす。
enum AssistantCLI: String, CaseIterable, Identifiable {
    case none, apple, claude, codex
    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: L("Don’t Use")
        case .apple: L("Apple Intelligence (On-Device)")
        case .claude: "Claude Code"
        case .codex: "Codex"
        }
    }

    /// 端末の外（SSH 先の CLI から、その先のサービス）に送るか。
    var sendsOut: Bool { self == .claude || self == .codex }

    var defaultModel: String { self == .claude ? "claude-haiku-5-5" : "" }

    /// 選べるモデル（Claude Code だけ。Codex は CLI の既定）。
    var models: [(id: String, title: String)] {
        self == .claude
            ? [("claude-haiku-5-5", "Haiku 5.5"), ("claude-sonnet-5-5", "Sonnet 5.5"), ("claude-opus-5-5", "Opus 5.5"),
               ("claude-fable-5-1", "Fable 5.1")]
            : []
    }
}

/// AI の設定。
enum AssistSettings {
    /// 選んだもの（選んでいなければ、端末内のモデルが使えればそれ、使えなければ使わない）。
    static var assistant: AssistantCLI {
        get {
            UserDefaults.standard.string(forKey: "assistant").flatMap(AssistantCLI.init)
                ?? (AppleModel.unavailableReason == nil ? .apple : .none)
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "assistant") }
    }

    static func model(_ cli: AssistantCLI) -> String {
        UserDefaults.standard.string(forKey: "assistantModel.\(cli.rawValue)") ?? cli.defaultModel
    }

    static func setModel(_ model: String, for cli: AssistantCLI) {
        UserDefaults.standard.set(model, forKey: "assistantModel.\(cli.rawValue)")
    }

    /// 解説の言語。
    static var language: String {
        get { UserDefaults.standard.string(forKey: "assistantLanguage") ?? (L10n.language == "ja" ? "日本語" : "English") }
        set { UserDefaults.standard.set(newValue, forKey: "assistantLanguage") }
    }
}

/// AI の呼び出し。結果は使ったもの・モデル・プロンプトのハッシュでキャッシュする（2 回目は即表示）。
@MainActor enum Assistant {
    struct Failure: Error, CustomStringConvertible { let description: String }

    // MARK: - プロンプト

    private static var promptsDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("prompts")
    }

    static func promptFile(_ purpose: AssistPurpose) -> URL {
        promptsDirectory.appendingPathComponent("\(purpose.rawValue).md")
    }

    /// 利用者のプロンプト（書き換えていなければ組み込みのもの）。
    static func userPrompt(_ purpose: AssistPurpose) -> String {
        (try? String(contentsOf: promptFile(purpose), encoding: .utf8)) ?? purpose.defaultPrompt
    }

    static func isCustomized(_ purpose: AssistPurpose) -> Bool {
        FileManager.default.fileExists(atPath: promptFile(purpose).path)
    }

    /// 書き換えたプロンプトを書く。組み込みのものと同じならファイルを消す。
    static func savePrompt(_ purpose: AssistPurpose, _ text: String) {
        if text == purpose.defaultPrompt {
            resetPrompt(purpose)
            return
        }
        try? FileManager.default.createDirectory(at: promptsDirectory, withIntermediateDirectories: true)
        try? text.write(to: promptFile(purpose), atomically: true, encoding: .utf8)
    }

    static func resetPrompt(_ purpose: AssistPurpose) {
        try? FileManager.default.removeItem(at: promptFile(purpose))
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// `{{name}}` を差し込む。知らない変数があれば失敗にする。中身はそのまま 1 度だけ差し込む（差分の `\` や `$1`、
    /// 中身の中の `{{…}}` を置き換えの書式として読まない。エンジンの `assist::fill` と同じ）。
    static func fill(_ template: String, _ variables: [String: String], purpose: AssistPurpose) throws -> String {
        let regex = try NSRegularExpression(pattern: #"\{\{\s*([a-z_]+)\s*\}\}"#)
        let found = regex.matches(in: template, range: NSRange(template.startIndex..., in: template)).compactMap {
            match -> (range: Range<String.Index>, name: String)? in
            guard let whole = Range(match.range, in: template), let name = Range(match.range(at: 1), in: template) else {
                return nil
            }
            return (whole, String(template[name]))
        }
        if let unknown = found.first(where: { !purpose.variables.contains($0.name) }) {
            throw Failure(description: L("The prompt variable {{%@}} can’t be used for “%@” (available: %@)", unknown.name, purpose.title, purpose.variables.joined(separator: ", ")))
        }
        var out = ""
        var last = template.startIndex
        for (range, name) in found {
            out += template[last..<range.lowerBound]
            out += variables[name] ?? ""
            last = range.upperBound
        }
        out += template[last...]
        return out
    }

    // MARK: - リポジトリのプロンプトと送る前の確認

    /// 開いているリポジトリの場所（確かめた答えを場所ごとに覚える）。リポジトリの画面が開いたときに入れる。
    private static let locations = NSMapTable<Repository, NSString>.weakToStrongObjects()

    static func register(_ repository: Repository, location: String) {
        locations.setObject(location as NSString, forKey: repository)
    }

    /// 使うプロンプト。リポジトリの `.amonhen/prompts/<用途>.md`（SSH 先）があれば、初めて使うとき・中身が変わった
    /// ときに見せて確かめる（macOS と同じく、許可は場所と中身のハッシュで覚える）。断られたら利用者のものを使う。
    private static func prompt(_ purpose: AssistPurpose, repository: Repository?) async -> String {
        guard let repository else { return userPrompt(purpose) }
        let relative = ".amonhen/prompts/\(purpose.rawValue).md"
        let data = await Task.detached(priority: .userInitiated) { repository.worktreeFile(relative) }.value
        guard let data, let text = String(data: data, encoding: .utf8) else { return userPrompt(purpose) }
        let key = "\((locations.object(forKey: repository) as String?) ?? repository.workdir ?? "")/\(relative)"
        var approved = UserDefaults.standard.dictionary(forKey: "approvedPromptHashes") as? [String: String] ?? [:]
        let hash = sha256(text)
        if approved[key] == hash { return text }
        let answer = await Ask.alert(
            L("Use the repository’s prompt?"), "\(relative)\n\n" + String(text.prefix(1500)),
            buttons: [(L("Use"), .default), (L("Don’t Use (Use My Prompt)"), .cancel)])
        guard answer == 0 else { return userPrompt(purpose) }
        approved[key] = hash
        UserDefaults.standard.set(approved, forKey: "approvedPromptHashes")
        return text
    }

    /// リポジトリごとの許可の置き場所（macOS と同じ名前）。
    private static let decisionsKey = "assistantRepositories.v2"

    /// このリポジトリで AI を使ってよいか。外に送るものなら、初めて使うときに確かめる（端末内のモデルは聞かない）。
    static func confirm(_ repository: Repository, summary: String) async -> Bool {
        let cli = AssistSettings.assistant
        guard cli.sendsOut else { return true }
        let key = (locations.object(forKey: repository) as String?) ?? repository.workdir ?? "remote"
        var allowed = UserDefaults.standard.dictionary(forKey: decisionsKey) as? [String: Bool] ?? [:]
        if let decided = allowed[key] { return decided }
        let answer = await Ask.alert(
            L("Use AI in this repository?"),
            L("Sends to %@: %@\nThis repository’s content (messages, diffs and files) goes to an external service through the CLI, and the AI can read the repository’s files to answer.\nYou can change this later with “Forget Per-Repository Permissions” in Settings > AI.",
              cli.title, summary),
            buttons: [(L("Use"), .default), (L("Don’t Use in This Repository"), .destructive), (L("Cancel"), .cancel)])
        switch answer {
        case 0: allowed[key] = true
        case 1: allowed[key] = false
        default: return false
        }
        UserDefaults.standard.set(allowed, forKey: decisionsKey)
        return allowed[key] ?? false
    }

    static func forgetRepositoryDecisions() {
        UserDefaults.standard.removeObject(forKey: decisionsKey)
        UserDefaults.standard.removeObject(forKey: "approvedPromptHashes")
    }

    // MARK: - キャッシュ

    private static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("assist")
    }

    static func cacheSize() -> Int64 {
        let files = (try? FileManager.default.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    static func clearCache() { try? FileManager.default.removeItem(at: cacheDirectory) }

    // MARK: - 実行

    /// `purpose` のプロンプトに `variables` を差し込んで送り、返事を流しながら `onText` に渡す（それまでの全文）。
    /// `conversation` を渡すと、その問答の続きとして聞く。Claude Code・Codex は `repository` の SSH 先で動かす。
    /// `usesRepositoryPrompt` が偽なら、リポジトリのプロンプトは使わない（設定の「試す」は書いているプロンプトを試す）。
    /// `session` を渡すと、最初に作ったプロンプトを覚え（`basePrompt`）、会話に添えたファイル（`files`）も入れる。
    /// 残した会話を開き直したときは、覚えたプロンプトをそのまま使う。
    static func run(
        _ purpose: AssistPurpose, variables: [String: String], conversation: AssistConversation? = nil,
        files: [AssistFile] = [], useCache: Bool = true, session: AssistSession? = nil, repository: Repository?,
        usesRepositoryPrompt: Bool = true, onText: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        let cli = AssistSettings.assistant
        switch cli {
        case .none: throw Failure(description: L("AI isn’t turned on (Settings > AI)."))
        case .apple: if let reason = AppleModel.unavailableReason { throw Failure(description: reason) }
        case .claude, .codex: if repository == nil { throw Failure(description: L("Open a repository to use the CLI on its SSH host.")) }
        }
        // 外に送るなら、このリポジトリで初めて使うときに確かめる。
        if let repository, !(await confirm(repository, summary: purpose.title)) { throw CancellationError() }
        var vars = variables
        vars["language"] = vars["language"] ?? AssistSettings.language
        let base = session?.basePrompt
        let template = base != nil ? "" : usesRepositoryPrompt ? await prompt(purpose, repository: repository) : userPrompt(purpose)
        var files = (session?.files ?? []) + files
        func build(_ vars: [String: String]) throws -> String {
            var prompt = try base ?? fill(template, vars, purpose: purpose)
            if base == nil { session?.basePrompt = prompt }
            if !files.isEmpty { prompt += AssistFile.section(files) }
            if let conversation {
                prompt += conversation.section(language: vars["language"] ?? "", keepsFormat: purpose.outputContract != nil)
            }
            if let contract = purpose.outputContract { prompt += try fill(contract, vars, purpose: purpose) }
            return prompt
        }
        var prompt = try build(vars)
        // 端末内のモデルは一度に読める量が小さい。長ければ添えたファイルを外し、いちばん長い変数を詰める。
        if cli == .apple, prompt.count > AppleModel.promptCharacters, !files.isEmpty {
            files = []
            prompt = try build(vars)
        }
        if cli == .apple, prompt.count > AppleModel.promptCharacters,
           let (name, value) = vars.max(by: { $0.value.count < $1.value.count }) {
            let keep = max(0, value.count - (prompt.count - AppleModel.promptCharacters))
            vars[name] = String(value.prefix(keep)) + "\n" + L("…(the rest is left out: too long for the on-device model)") + "\n"
            prompt = try build(vars)
        }
        let model = AssistSettings.model(cli)
        let key = sha256([cli.rawValue, model, purpose.rawValue, prompt].joined(separator: "\u{0}"))
        let cacheFile = cacheDirectory.appendingPathComponent(key + ".txt")
        if useCache, let cached = try? String(contentsOf: cacheFile, encoding: .utf8) {
            await onText(cached)
            return cached
        }
        let result: String
        if cli == .apple {
            result = try await AppleModel.stream(prompt: prompt, purpose: purpose, onText: onText)
        } else {
            result = try await runCLI(cli, model: model, prompt: prompt, in: repository!, onPartial: onText,
                                      onActivity: session?.onActivity)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            await onText(result)
        }
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? result.write(to: cacheFile, atomically: true, encoding: .utf8)
        return result
    }
}

extension Assistant {
    private struct CLIOutput: Decodable {
        let found: Bool
        let status: Int?
        let stdout: String?
        let stderr: String?
    }

    /// 動いている CLI の標準出力の、前に読んだ所からの行（エンジンの `assistantOutput`）。
    private struct CLIPartial: Decodable {
        let text: String
        let next: UInt64
    }

    /// SSH 先の Claude Code・Codex に `prompt` を渡して、答えの全文を返す（エンジンの `assistant`。リポジトリの場所で
    /// 動かす。macOS と同じ引数で、ファイルを読むツールだけを許す・プロジェクトの設定は読まない・Codex は読み取りだけ）。
    /// `onPartial` を渡すと、Claude Code の答えを流しながら渡す（それまでの全文。Codex は途中の文字を出さないので
    /// macOS と同じくまとめて届く）。
    nonisolated static func runCLI(
        _ cli: AssistantCLI, model: String, prompt: String, in repository: Repository,
        onPartial: (@MainActor (String) -> Void)? = nil, onActivity: (@MainActor (String) -> Void)? = nil
    ) async throws -> String {
        var args: [String]
        switch cli {
        case .claude:
            // リポジトリのファイルを読むことだけを許す（書く・コマンドを実行するのは許さない。macOS と同じ）。
            let tools = "Read,Grep,Glob"
            args = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                    "--tools", tools, "--allowedTools", tools, "--no-session-persistence", "--setting-sources", "user"]
            if !model.isEmpty { args += ["--model", model] }
        case .codex:
            args = ["exec", "--json", "--sandbox", "read-only", "--skip-git-repo-check"]
            if !model.isEmpty { args += ["-m", model] }
            args.append("-")
        case .none, .apple:
            throw Failure(description: L("No AI CLI is selected."))
        }
        var command: [String: Any] = ["op": "assistant", "program": cli.rawValue, "args": args, "input": prompt]
        // 流すとき: CLI が動いている間、そこまでの出力を別の問い合わせで読み、途中の文字をつないで渡す。
        let stream = cli == .claude && onPartial != nil ? UUID().uuidString : nil
        if let stream { command["stream"] = stream }
        let json = try Repository.json(command)
        let poller = stream.map { name in
            Task.detached(priority: .userInitiated) {
                var from: UInt64 = 0
                var text = ""
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let part = try? repository.info(
                        ["op": "assistantOutput", "stream": name, "from": from], as: CLIPartial.self) else { continue }
                    from = part.next
                    var grew = false
                    for line in part.text.split(separator: "\n") {
                        guard let data = line.data(using: .utf8),
                              let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
                        if let activity = claudeActivity(event), !Task.isCancelled, let onActivity {
                            await onActivity(activity)
                        }
                        guard let delta = claudeDelta(event) else { continue }
                        text += delta
                        grew = true
                    }
                    if grew, !Task.isCancelled, let onPartial {
                        let shown = text
                        await onPartial(shown)
                    }
                }
            }
        }
        let output: CLIOutput
        do {
            output = try await Task.detached(priority: .userInitiated) {
                try repository.info(json: json, as: CLIOutput.self)
            }.value
        } catch {
            poller?.cancel()
            await poller?.value
            throw error
        }
        // 最後の全文を渡す前に止める（後から途中の文字で上書きしないよう）。
        poller?.cancel()
        await poller?.value
        guard output.found else {
            throw Failure(description: L("%@ isn’t installed on the SSH host. Install it there and sign in.", cli.title))
        }
        var final: String?
        var failure: String?
        for line in (output.stdout ?? "").split(separator: "\n") {
            guard let data = line.data(using: .utf8),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            if let text = finalText(json, cli: cli) { final = text }
            if let text = errorText(json, cli: cli) { failure = text }
        }
        if let final, output.status == 0 { return final }
        let stderr = (output.stderr ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        throw Failure(description: failure ?? (stderr.isEmpty ? L("%@ ended without an answer.", cli.title) : stderr))
    }

    /// Claude Code が使っているツールの一言（読んでいるファイル・探している語。macOS と同じ）。
    nonisolated private static func claudeActivity(_ json: [String: Any]) -> String? {
        guard json["type"] as? String == "assistant", let message = json["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]] else { return nil }
        for item in content where item["type"] as? String == "tool_use" {
            let input = item["input"] as? [String: Any] ?? [:]
            switch item["name"] as? String {
            case "Read":
                if let path = input["file_path"] as? String { return L("Reading %@…", (path as NSString).lastPathComponent) }
            case "Grep":
                if let pattern = input["pattern"] as? String { return L("Searching for %@…", pattern) }
            case "Glob":
                if let pattern = input["pattern"] as? String { return L("Looking for %@…", pattern) }
            default:
                break
            }
        }
        return nil
    }

    /// Claude Code の途中の文字（`--include-partial-messages` の `content_block_delta` の `text_delta`。macOS と同じ）。
    nonisolated private static func claudeDelta(_ json: [String: Any]) -> String? {
        guard json["type"] as? String == "stream_event", let event = json["event"] as? [String: Any],
              event["type"] as? String == "content_block_delta", let delta = event["delta"] as? [String: Any],
              delta["type"] as? String == "text_delta" else { return nil }
        return delta["text"] as? String
    }

    /// 最後の全文。Claude Code は `result`、Codex は `item.completed` の `agent_message`（macOS と同じ）。
    nonisolated private static func finalText(_ json: [String: Any], cli: AssistantCLI) -> String? {
        switch cli {
        case .claude:
            guard json["type"] as? String == "result", json["is_error"] as? Bool != true else { return nil }
            return json["result"] as? String
        case .codex:
            if let item = json["item"] as? [String: Any], (item["type"] as? String)?.contains("message") == true {
                return item["text"] as? String
            }
            if let msg = json["msg"] as? [String: Any], msg["type"] as? String == "agent_message" {
                return msg["message"] as? String
            }
            return nil
        case .none, .apple:
            return nil
        }
    }

    /// CLI が出した失敗の文言（macOS と同じ）。
    nonisolated private static func errorText(_ json: [String: Any], cli: AssistantCLI) -> String? {
        switch cli {
        case .claude:
            guard json["type"] as? String == "result", json["is_error"] as? Bool == true else { return nil }
            if let result = json["result"] as? String, !result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return result
            }
            if let errors = json["errors"] as? [String], !errors.isEmpty { return errors.joined(separator: "\n") }
            return json["subtype"] as? String
        case .codex:
            switch json["type"] as? String {
            case "error": return json["message"] as? String
            case "turn.failed": return (json["error"] as? [String: Any])?["message"] as? String
            default:
                guard let msg = json["msg"] as? [String: Any], msg["type"] as? String == "error" else { return nil }
                return msg["message"] as? String
            }
        case .none, .apple:
            return nil
        }
    }
}

/// iOS 26 の端末内のモデル（Foundation Models）。Apple Intelligence を入れた端末で使える。
@MainActor enum AppleModel {
    /// プロンプトの文字数の上限（約 4,000 トークンのうち、返事の分を残す）。
    nonisolated static let promptCharacters = 6_000

    /// 使えない理由（使えれば nil）。
    nonisolated static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.deviceNotEligible): return L("This device can’t run Apple Intelligence.")
            case .unavailable(.appleIntelligenceNotEnabled): return L("Turn on Apple Intelligence in Settings.")
            case .unavailable(.modelNotReady): return L("The on-device model is still downloading. Try again later.")
            case .unavailable: return L("The on-device model isn’t available.")
            }
        }
        #endif
        return L("Needs iOS 26 or later.")
    }

    /// 送って、返事を流しながら `onText` に渡す（それまでの全文）。コンフリクトの解消は、返事の形（JSON の
    /// text・reason）をモデルに守らせる（ガイド付き生成）。小さなモデルは決まった形の JSON を崩しやすいため。
    static func stream(
        prompt: String, purpose: AssistPurpose, onText: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            let session = LanguageModelSession()
            var text = ""
            do {
                if purpose == .resolveConflict {
                    let answer = try await session.respond(to: prompt, generating: AppleResolution.self).content
                    let data = try JSONSerialization.data(withJSONObject: ["text": answer.text, "reason": answer.reason])
                    text = String(decoding: data, as: UTF8.self)
                    onText(text)
                    return text
                }
                for try await snapshot in session.streamResponse(to: prompt) {
                    text = snapshot.content
                    onText(text)
                }
            } catch let error as LanguageModelSession.GenerationError {
                if case .exceededContextWindowSize = error {
                    throw Assistant.Failure(description: L("Too long for the on-device model. Try a smaller selection."))
                }
                throw Assistant.Failure(description: error.localizedDescription)
            }
            let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
            onText(result)
            return result
        }
        #endif
        throw Assistant.Failure(description: unavailableReason ?? "")
    }
}

#if canImport(FoundationModels)
/// 端末内のモデルに返させるコンフリクトの解消（`resolveConflict` の JSON と同じ中身）。
@available(iOS 26.0, *)
@Generable
nonisolated struct AppleResolution {
    @Guide(description: "The lines that replace the conflict region, without conflict markers")
    var text: String
    @Guide(description: "Why it was resolved this way, briefly, in the requested language")
    var reason: String
}
#endif

/// 差分を、AI に渡す unified diff 風の文字にする（大きければ切る）。
nonisolated enum DiffText {
    static let limit = 60_000

    /// 全ファイルを並べた差分（見出しの行がある）か、1 ファイルの差分。
    static func make(_ diff: FileDiff, path: String? = nil) -> String {
        var out = path.map { "--- \($0)\n" } ?? ""
        diff.withRows { rows in
            for (i, row) in rows.enumerated() {
                let text = diff.text(row: i)
                switch row.kind {
                case UInt8(AmonhenDiffRow_FILE): out += "\n--- \(text)\n"
                case UInt8(AmonhenDiffRow_HUNK): out += text + "\n"
                case UInt8(AmonhenDiffRow_ADDED): out += "+" + text + "\n"
                case UInt8(AmonhenDiffRow_REMOVED): out += "-" + text + "\n"
                default: out += " " + text + "\n"
                }
                if out.utf8.count > limit {
                    out += "\n…（長いので以下は省略）\n"
                    return
                }
            }
        }
        return out
    }
}

/// 解説のパネルの問答（最初の答えと、続けて聞いた問いとその答え）。
struct AssistTurn: Sendable, Codable {
    /// 続けて聞いた問い（最初の答えは nil）。
    var question: String?
    var answer: String
    /// その問いに添えたもの（名前。中身は会話のファイルに入れる）。
    var attachments: [String]? = nil
}

/// パネルで続けて聞くときの、それまでの問答と新しい問い。
struct AssistConversation: Sendable {
    var turns: [AssistTurn]
    var question: String

    /// プロンプトの後ろに足す節。`keepsFormat` なら、答えも最初と同じ形にさせる。
    func section(language: String, keepsFormat: Bool) -> String {
        var out = "\n\n# ここまでのやりとり\n"
        for turn in turns {
            if let question = turn.question { out += "\n## 利用者の問い\n\(question)\n" }
            out += "\n## あなたの答え\n\(turn.answer)\n"
        }
        out += "\n# 続けての問い\n\(question)\n\n上のやりとりを踏まえて、続けての問いに\(language)で答えてください。"
        if keepsFormat { out += "答えは最初と同じ形にしてください。" }
        return out
    }
}

/// 会話に添えるファイルの中身。
struct AssistFile: Sendable, Codable {
    var path: String
    var text: String

    /// 1 つのファイルで送る大きさの上限（文字）。超えた分は切る。
    static let limit = 60_000

    init(path: String, text: String) {
        self.path = path
        self.text = text.count > Self.limit
            ? String(text.prefix(Self.limit)) + "\n" + L("…(the rest is left out: too long)") + "\n"
            : text
    }

    /// プロンプトに足す節。
    static func section(_ files: [AssistFile]) -> String {
        var out = "\n\n# 参照するファイル（全体）\n"
        for file in files {
            out += "\n## \(file.path)\n```\n\(file.text)\n```\n"
        }
        return out
    }
}


/// 1 つの会話で覚えておくもの: 最初に作ったプロンプト（テンプレートを埋めたもの）と、会話に添えたファイル。
@MainActor final class AssistSession {
    var basePrompt: String?
    var files: [AssistFile] = []
    /// Claude Code が今していること（読んでいるファイルなど。macOS と同じ一言）。
    var onActivity: ((String) -> Void)?

    init(basePrompt: String? = nil, files: [AssistFile] = []) {
        self.basePrompt = basePrompt
        self.files = files
    }
}

/// いちばん上の画面から確かめの窓を出して、押されたボタンの番号を待つ。
@MainActor enum Ask {
    static func alert(_ title: String, _ message: String, buttons: [(String, UIAlertAction.Style)]) async -> Int? {
        guard let top = topViewController() else { return nil }
        return await withCheckedContinuation { continuation in
            let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
            for (i, button) in buttons.enumerated() {
                alert.addAction(UIAlertAction(title: button.0, style: button.1) { _ in continuation.resume(returning: i) })
            }
            top.present(alert, animated: true)
        }
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }
}
