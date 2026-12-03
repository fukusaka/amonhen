import AmonhenKit
import AppKit
#if canImport(FoundationModels)
import FoundationModels
#endif
import CAmonhen
import CryptoKit

/// AI に頼むこと。用途ごとにプロンプトを持ち、利用者が書き換えられる。
enum AssistPurpose: String, CaseIterable, Identifiable {
    case translate, explainCommit, explainHunk, suggestMessage, resolveConflict, explainConflict
    var id: String { rawValue }

    var title: String {
        switch self {
        case .translate: L("Translate Commit Message")
        case .explainCommit: L("Explain Commit")
        case .explainHunk: L("Explain Hunk")
        case .suggestMessage: L("Suggest Commit Message")
        case .resolveConflict: L("Resolve Conflict")
        case .explainConflict: L("Explain Conflict")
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

/// AI の使い方: 手元の CLI（Claude Code・Codex）か、macOS 26 の端末内のモデル（Apple Intelligence、Foundation
/// Models）。設定で選ぶ。選んでいなければ、端末内のモデルが使える Mac ではそれ、使えなければ使わない。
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

    /// 使える（CLI なら見つかる、端末内のモデルなら用意できている）。
    var isAvailable: Bool {
        switch self {
        case .none: false
        case .apple: AppleModel.unavailableReason == nil
        case .claude, .codex: path != nil
        }
    }

    /// 選べるモデル（ID と名前）。Claude Code は決まった一覧、Codex は CLI が持っている一覧
    /// （`~/.codex/models_cache.json` のうち、一覧に出すもの）。
    var models: [(id: String, title: String)] {
        switch self {
        case .claude:
            return [("claude-haiku-5-5", "Haiku 5.5"), ("claude-sonnet-5-5", "Sonnet 5.5"), ("claude-opus-5-5", "Opus 5.5"),
                    ("claude-fable-5-1", "Fable 5.1")]
        case .codex:
            let file = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".codex/models_cache.json")
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let models = json["models"] as? [[String: Any]] else { return [] }
            return models.compactMap { m in
                guard m["visibility"] as? String == "list", let slug = m["slug"] as? String else { return nil }
                return (slug, m["display_name"] as? String ?? slug)
            }
        case .none, .apple:
            return []
        }
    }

    /// 端末の外に送るか（送るものは、リポジトリごとに初めて使うときに確かめる）。
    var sendsOut: Bool { self == .claude || self == .codex }

    /// 実行ファイルの場所（Finder から起動したアプリには端末の PATH がないので、よくある場所を探す）。
    var path: String? {
        let home = NSHomeDirectory()
        let names: [String] = switch self {
        case .none, .apple: []
        case .claude: ["\(home)/.local/bin/claude", "\(home)/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        case .codex: ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", "\(home)/.local/bin/codex", "\(home)/.npm-global/bin/codex"]
        }
        return names.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var defaultModel: String {
        switch self {
        case .none, .apple: ""
        case .claude: "claude-haiku-5-5"
        case .codex: ""
        }
    }
}

extension Settings {
    /// AI に使う CLI（既定は使わない）。
    static var assistant: AssistantCLI {
        get {
            UserDefaults.standard.string(forKey: "assistant").flatMap(AssistantCLI.init)
                ?? (AssistantCLI.apple.isAvailable ? .apple : .none)
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "assistant") }
    }

    /// CLI ごとのモデル（空なら CLI の既定）。
    static func assistantModel(_ cli: AssistantCLI) -> String {
        UserDefaults.standard.string(forKey: "assistantModel.\(cli.rawValue)") ?? cli.defaultModel
    }

    static func setAssistantModel(_ model: String, for cli: AssistantCLI) {
        UserDefaults.standard.set(model, forKey: "assistantModel.\(cli.rawValue)")
    }

    /// 翻訳と解説の言語。
    static var assistantLanguage: String {
        get { UserDefaults.standard.string(forKey: "assistantLanguage") ?? "日本語" }
        set { UserDefaults.standard.set(newValue, forKey: "assistantLanguage") }
    }
}

/// AI の呼び出し。選んだ CLI を、ツールを使わせない設定で起動し、プロンプトを標準入力で渡して、流れてくる文字を
/// 受け取る。結果は CLI・モデル・プロンプト・入力のハッシュでキャッシュする（2 回目は即表示）。
enum Assistant {
    struct Failure: Error, CustomStringConvertible { let description: String }

    static var isConfigured: Bool { Settings.assistant.isAvailable }

    // MARK: - プロンプト

    private static var promptsDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Amon Hen/prompts")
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

    /// Settings > AI のテキストエリアで書き換えたプロンプトを書く。組み込みのものと同じならファイルを消す（書き換えて
    /// いないことにする）。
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

    /// リポジトリの `.amonhen/prompts/<用途>.md`（あれば利用者のものより優先する）。
    private static func repositoryPrompt(_ purpose: AssistPurpose, workdir: String?) -> (path: String, text: String)? {
        guard let workdir else { return nil }
        let path = (workdir as NSString).appendingPathComponent(".amonhen/prompts/\(purpose.rawValue).md")
        return (try? String(contentsOfFile: path, encoding: .utf8)).map { (path, $0) }
    }

    private static func sha256(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// 使うプロンプト。リポジトリのものは clone したものにも入っているので、初めて使うとき・中身が変わったときに
    /// 見せて確かめる（許可はパスと中身のハッシュで覚える）。断られたら利用者のものを使う。
    private static func prompt(_ purpose: AssistPurpose, workdir: String?) -> String {
        guard let (path, text) = repositoryPrompt(purpose, workdir: workdir) else { return userPrompt(purpose) }
        // 使ってよいと答えたプロンプト: パス → そのときの中身のハッシュ。
        var approvedHashes = UserDefaults.standard.dictionary(forKey: "approvedPromptHashes") as? [String: String] ?? [:]
        let hash = sha256(text)
        if approvedHashes[path] == hash { return text }
        let alert = NSAlert()
        alert.messageText = L("Use the repository’s prompt?")
        alert.informativeText = "\(path)\n\n" + String(text.prefix(1500))
        alert.addButton(withTitle: L("Use"))
        alert.addButton(withTitle: L("Don’t Use (Use My Prompt)"))
        guard alert.runModal() == .alertFirstButtonReturn else { return userPrompt(purpose) }
        approvedHashes[path] = hash
        UserDefaults.standard.set(approvedHashes, forKey: "approvedPromptHashes")
        return text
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

    // MARK: - 送る前の確認

    /// このリポジトリで AI を使ってよいか。初めて使うときに、送る内容の大きさを見せて確かめる。
    @discardableResult
    static func confirm(repository key: String, summary: String) -> Bool {
        // 端末内のモデルなら、どこにも送らないので聞かない。
        guard Settings.assistant.sendsOut else { return true }
        var allowed = UserDefaults.standard.dictionary(forKey: "assistantRepositories") as? [String: Bool] ?? [:]
        if let decided = allowed[key] { return decided }
        let alert = NSAlert()
        alert.messageText = L("Use AI in this repository?")
        alert.informativeText = L(
            "Sends to %@: %@\nThis repository’s content (messages and diffs) goes to an external service through the CLI.\nYou can change this later with “Forget Per-Repository Permissions” in Settings > AI.",
            Settings.assistant.title, summary)
        alert.addButton(withTitle: L("Use"))
        alert.addButton(withTitle: L("Don’t Use in This Repository"))
        alert.addButton(withTitle: L("Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: allowed[key] = true
        case .alertSecondButtonReturn: allowed[key] = false
        default: return false
        }
        UserDefaults.standard.set(allowed, forKey: "assistantRepositories")
        return allowed[key] ?? false
    }

    static func forgetRepositoryDecisions() {
        UserDefaults.standard.removeObject(forKey: "assistantRepositories")
    }

    // MARK: - キャッシュ

    private static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(Bundle.main.bundleIdentifier ?? "io.github.fukusaka.amonhen")
            .appendingPathComponent("assist")
    }

    /// 覚えている返事の大きさの合計（Settings > Performance）。
    static func cacheSize() -> Int64 { CacheFiles.size(of: [cacheDirectory]) }

    /// 覚えている返事をすべて忘れる（Settings > Performance）。
    static func clearCache() throws { try CacheFiles.remove([cacheDirectory]) }

    // MARK: - 実行

    /// `purpose` のプロンプトに `variables` を差し込んで送り、返事を流しながら `onText` に渡す（それまでの全文）。
    /// `useCache` なら、同じ問い合わせの前の結果をすぐ返す。
    /// `session` を渡すと、その問答の続き（`session.conversation`）として聞き、送ったプロンプトを `session.prompt` に
    /// 残す（Claude Code に引き継ぐときに使う）。
    static func run(
        _ purpose: AssistPurpose, variables: [String: String], workdir: String?, useCache: Bool = true,
        session: AssistSession? = nil, onText: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        let cli = Settings.assistant
        guard cli.isAvailable else {
            throw Failure(description: cli == .apple
                ? (AppleModel.unavailableReason ?? "")
                : L("No AI CLI is selected, or it can’t be found (Settings > AI)."))
        }
        var vars = variables
        vars["language"] = vars["language"] ?? Settings.assistantLanguage
        let template = prompt(purpose, workdir: workdir)
        let conversation = session?.conversation
        func build(_ vars: [String: String]) throws -> String {
            var prompt = try fill(template, vars, purpose: purpose)
            // 続けて聞くときは、それまでの問答と新しい問いを足す（返させる形の指定は最後に置いたまま）。
            if let conversation {
                prompt += conversation.section(language: vars["language"] ?? "", keepsFormat: purpose.outputContract != nil)
            }
            if let contract = purpose.outputContract { prompt += try fill(contract, vars, purpose: purpose) }
            return prompt
        }
        var prompt = try build(vars)
        // 端末内のモデルは一度に読める量が小さい（入力と出力で約 4,000 トークン）。長ければ、いちばん長い変数
        // （差分など）を詰める。
        if cli == .apple, prompt.count > AppleModel.promptCharacters,
           let (name, value) = vars.max(by: { $0.value.count < $1.value.count }) {
            let keep = max(0, value.count - (prompt.count - AppleModel.promptCharacters))
            vars[name] = String(value.prefix(keep)) + "\n" + L("…(the rest is left out: too long for the on-device model)") + "\n"
            prompt = try build(vars)
        }
        session?.prompt = prompt
        let model = Settings.assistantModel(cli)
        let key = sha256([cli.rawValue, model, purpose.rawValue, prompt].joined(separator: "\u{0}"))
        let cacheFile = cacheDirectory.appendingPathComponent(key + ".txt")
        if useCache, let cached = try? String(contentsOf: cacheFile, encoding: .utf8) {
            onText(cached)
            return cached
        }
        let started = CACurrentMediaTime()
        let result = cli == .apple
            ? try await AppleModel.stream(prompt: prompt, purpose: purpose, onText: onText)
            : try await stream(cli: cli, executable: cli.path ?? "", model: model, prompt: prompt, onText: onText)
        PerformanceLog.record("AI: \(purpose.title)", ms: (CACurrentMediaTime() - started) * 1000)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        try? result.write(to: cacheFile, atomically: true, encoding: .utf8)
        return result
    }

    /// CLI を起動して、標準出力の JSON の行から文字を拾う。
    private static func stream(
        cli: AssistantCLI, executable: String, model: String, prompt: String,
        onText: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        var args: [String]
        switch cli {
        case .claude:
            // ツールは使わせない（解説・翻訳でファイルを書いたりコマンドを実行したりする必要はない）。
            args = ["-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
                    "--tools", "", "--no-session-persistence"]
            if !model.isEmpty { args += ["--model", model] }
        case .codex:
            // sandbox は読み取りだけ。プロンプトは標準入力（-）。
            args = ["exec", "--json", "--sandbox", "read-only", "--skip-git-repo-check"]
            if !model.isEmpty { args += ["-m", model] }
            args.append("-")
        case .none, .apple:
            throw Failure(description: L("No AI CLI is selected."))
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        // リポジトリの CLAUDE.md などを読ませないよう、空の場所で動かす（共有の一時フォルダではなく、毎回作って消す）。
        let emptyDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("amonhen-assist-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: emptyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: emptyDir) }
        process.currentDirectoryURL = emptyDir
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        process.environment = env
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        // エラーは別のスレッドで読む（終わってから読むと、たくさん書く CLI が詰まって止まる）。
        let errorData = Task.detached(priority: .userInitiated) {
            errors.fileHandleForReading.readDataToEndOfFile()
        }
        // プロンプトも別のスレッドで書く（大きい差分だと、CLI が読むまで窓が止まる）。読まずに終わった CLI で
        // SIGPIPE を受けて落ちないよう、書けなければエラーにする。
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let data = Data(prompt.utf8)
        DispatchQueue.global(qos: .userInitiated).async {
            try? writer.write(contentsOf: data)
            try? writer.close()
        }

        let reader = output.fileHandleForReading
        // 取り消したら（パネルを閉じたら）CLI を止める。読み終えるのを待たずに終わり、結果を覚えない。
        nonisolated(unsafe) let running = process
        let collected = try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) { () -> (String, String?, String?) in
                var text = "", final: String?, failure: String?, buffer = Data()
                func handle(_ line: Data) {
                    guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
                    if let delta = Self.delta(json, cli: cli) {
                        text += delta
                        let snapshot = text
                        Task { @MainActor in onText(snapshot) }
                    }
                    if let done = Self.finalText(json, cli: cli) { final = done }
                    if let error = Self.errorText(json, cli: cli) { failure = error }
                }
                while true {
                    let chunk = reader.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    while let newline = buffer.firstIndex(of: 0x0A) {
                        handle(buffer[buffer.startIndex..<newline])
                        buffer.removeSubrange(buffer.startIndex...newline)
                    }
                }
                if !buffer.isEmpty { handle(buffer) }
                return (text, final, failure)
            }.value
        } onCancel: {
            running.terminate()
        }
        process.waitUntilExit()
        let errorText = String(decoding: await errorData.value, as: UTF8.self)
        try Task.checkCancellation()
        let result = (collected.1 ?? collected.0).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0, !result.isEmpty else {
            // CLI が出力の JSON に書いた失敗の文言（ログインしていない、など）を、stderr・終了コードより先に出す。
            if let failure = collected.2?.trimmingCharacters(in: .whitespacesAndNewlines), !failure.isEmpty {
                throw Failure(description: failure)
            }
            throw Failure(description: errorText.isEmpty ? L("%@ failed (exit code %ld).", cli.title, Int(process.terminationStatus)) : errorText)
        }
        onText(result)
        return result
    }

    /// 流れてくる途中の文字。
    nonisolated private static func delta(_ json: [String: Any], cli: AssistantCLI) -> String? {
        switch cli {
        case .claude:
            guard json["type"] as? String == "stream_event", let event = json["event"] as? [String: Any],
                  event["type"] as? String == "content_block_delta", let delta = event["delta"] as? [String: Any],
                  delta["type"] as? String == "text_delta" else { return nil }
            return delta["text"] as? String
        default:
            return nil
        }
    }

    /// 最後の全文。Claude Code は `result`、Codex は `item.completed` の `agent_message`（確かめていない形）。
    nonisolated private static func finalText(_ json: [String: Any], cli: AssistantCLI) -> String? {
        switch cli {
        case .claude:
            // 失敗の result は答えにしない（終了コードが 0 でも、覚えて見せないよう）。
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

    /// CLI が出した失敗の文言。Claude Code は `is_error` の `result`（なければ `errors`、`subtype`）、
    /// Codex は `error`・`turn.failed`（古い版は `msg` の `error`）。`amonhen-assist` の `Assistant::error` と同じ。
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

    /// CLI の版（Settings に出す）。見つからなければ nil。
    static func version(_ cli: AssistantCLI) async -> String? {
        guard let path = cli.path else { return nil }
        return await Task.detached {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: path)
            p.arguments = ["--version"]
            let out = Pipe()
            p.standardOutput = out
            p.standardError = Pipe()
            guard (try? p.run()) != nil else { return nil }
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }
}

/// macOS 26 の端末内のモデル（Foundation Models）。Apple Intelligence を入れた Apple シリコンの Mac で使える。
enum AppleModel {
    /// プロンプトの文字数の上限（約 4,000 トークンのうち、返事の分を残す）。
    static let promptCharacters = 6_000

    /// 使えない理由（使えれば nil）。
    static var unavailableReason: String? {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available: return nil
            case .unavailable(.deviceNotEligible): return L("This Mac can’t run Apple Intelligence.")
            case .unavailable(.appleIntelligenceNotEnabled): return L("Turn on Apple Intelligence in System Settings.")
            case .unavailable(.modelNotReady): return L("The on-device model is still downloading. Try again later.")
            case .unavailable: return L("The on-device model isn’t available.")
            }
        }
        #endif
        return L("Needs macOS 26 or later.")
    }

    /// 送って、返事を流しながら `onText` に渡す（それまでの全文）。コンフリクトの解消は、返事の形（JSON の
    /// text・reason）をモデルに守らせる（ガイド付き生成）。小さなモデルは決まった形の JSON を崩しやすいため。
    static func stream(
        prompt: String, purpose: AssistPurpose, onText: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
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
                    throw Assistant.Failure(description: L("Too long for the on-device model. Try a smaller selection, or use Claude Code or Codex."))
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
@available(macOS 26.0, *)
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
struct AssistTurn: Sendable {
    /// 続けて聞いた問い（最初の答えは nil）。
    var question: String?
    var answer: String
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

/// パネルの 1 つの問答の続き。`Assistant.run` に渡すと、続きとして聞き、送ったプロンプトを残す。
@MainActor final class AssistSession {
    /// 続けて聞くときの問答（最初の問い合わせでは nil）。
    var conversation: AssistConversation?
    /// 最後に送ったプロンプト（Claude Code に引き継ぐときに使う）。
    var prompt = ""
}

/// AI の返事を流しながら見せるパネル。コピー・作り直し（キャッシュを使わない）と、用途ごとの「使う」ボタン。
/// 下の欄で続けて聞ける（前の問答をプロンプトに含めて送る）。Claude Code があれば、問答を持たせて端末の
/// Claude Code に引き継げる。
final class AssistantPanel: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    typealias Work = (_ useCache: Bool, _ session: AssistSession, _ onText: @escaping @MainActor (String) -> Void) async throws -> String

    private static var open: [AssistantPanel] = []

    private let panel: NSPanel
    private let text = NSTextView()
    private let status = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let regenerate = NSButton(title: L("Regenerate"), target: nil, action: nil)
    private let useButton = NSButton(title: L("Use"), target: nil, action: nil)
    private let handOff = NSButton(title: L("Continue in Claude Code"), target: nil, action: nil)
    private let input = NSTextField()
    private let send = NSButton()
    private let work: Work
    private let onUse: ((String) -> Void)?
    /// Claude Code に引き継ぐときの場所（手元のリポジトリ。なければ引き継げない）。
    private let directory: String?
    private let session = AssistSession()
    /// これまでの問答（最後のものは、流している途中なら途中の答え）。
    private var turns: [AssistTurn] = []
    private var running = false
    private var task: Task<Void, Never>?

    /// `work` を実行して返事を出す。`useTitle` と `onUse` を渡すと「使う」ボタンを出す（結果を画面に入れる）。
    /// `directory`（手元のリポジトリ）を渡すと、Claude Code に引き継げる。
    @discardableResult
    static func show(
        title: String, over window: NSWindow?, directory: String?, useTitle: String? = nil, onUse: ((String) -> Void)? = nil,
        work: @escaping Work
    ) -> AssistantPanel {
        let p = AssistantPanel(title: title, directory: directory, useTitle: useTitle, onUse: onUse, work: work)
        open.append(p)
        if let window {
            let frame = window.frame
            p.panel.setFrameOrigin(NSPoint(x: frame.midX - p.panel.frame.width / 2, y: frame.midY - p.panel.frame.height / 2))
        } else {
            p.panel.center()
        }
        p.panel.makeKeyAndOrderFront(nil)
        p.start(question: nil, useCache: true)
        return p
    }

    private init(title: String, directory: String?, useTitle: String?, onUse: ((String) -> Void)?, work: @escaping Work) {
        self.work = work
        self.onUse = onUse
        self.directory = directory
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 500),
            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        super.init()
        panel.title = "\(title) — \(Settings.assistant.title)"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        text.isEditable = false
        text.isSelectable = true
        text.isRichText = false
        text.font = .systemFont(ofSize: 13)
        text.textContainerInset = NSSize(width: 8, height: 8)
        text.autoresizingMask = [.width]
        scroll.documentView = text
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let copy = NSButton(title: L("Copy"), target: self, action: #selector(copyResult))
        regenerate.target = self
        regenerate.action = #selector(regenerateResult)
        regenerate.toolTip = L("Ask again without using the previous result")
        handOff.target = self
        handOff.action = #selector(handOffToClaudeCode)
        handOff.toolTip = L("Open Claude Code in Terminal at the repository with this conversation")
        handOff.isHidden = directory == nil || AssistantCLI.claude.path == nil
        useButton.title = useTitle ?? ""
        useButton.isHidden = onUse == nil
        useButton.target = self
        useButton.action = #selector(useResult)
        // Return は続けての問いを送るので、「使う」は ⌘Return。
        useButton.keyEquivalent = "\r"
        useButton.keyEquivalentModifierMask = [.command]
        let bar = NSStackView(views: [spinner, status, NSView(), handOff, copy, regenerate, useButton])
        bar.spacing = 8
        input.placeholderString = L("Ask a follow-up…")
        input.delegate = self
        input.target = self
        input.action = #selector(sendFollowUp)
        input.lineBreakMode = .byWordWrapping
        input.usesSingleLineMode = false
        input.cell?.wraps = true
        input.cell?.isScrollable = false
        send.image = NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: L("Send"))
        send.isBordered = false
        send.imageScaling = .scaleProportionallyUpOrDown
        send.target = self
        send.action = #selector(sendFollowUp)
        send.toolTip = L("Send")
        let ask = NSStackView(views: [input, send])
        ask.spacing = 6
        for v in [scroll, ask, bar] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            panel.contentView?.addSubview(v)
        }
        guard let content = panel.contentView else { return }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            ask.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            ask.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            ask.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            send.widthAnchor.constraint(equalToConstant: 22),
            send.heightAnchor.constraint(equalToConstant: 22),
            bar.topAnchor.constraint(equalTo: ask.bottomAnchor, constant: 8),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -10),
        ])
    }

    /// 最後の答え（流している途中なら途中まで）。
    private var latestAnswer: String { turns.last?.answer ?? "" }

    /// 問答をパネルに出す（問いは太字で、答えの前に区切る）。
    private func showTurns() {
        let out = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
        let asked: [NSAttributedString.Key: Any] = [
            .font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor,
        ]
        for (i, turn) in turns.enumerated() {
            if let question = turn.question {
                if i > 0 { out.append(NSAttributedString(string: "\n\n", attributes: body)) }
                out.append(NSAttributedString(string: "› " + question + "\n\n", attributes: asked))
            }
            out.append(NSAttributedString(string: turn.answer, attributes: body))
        }
        text.textStorage?.setAttributedString(out)
        text.scrollToEndOfDocument(nil)
    }

    /// 問い合わせる。`question` があれば続けての問い（それまでの問答を含めて送る）、なければ最初の問い合わせ。
    private func start(question: String?, useCache: Bool) {
        task?.cancel()
        session.conversation = question.map { AssistConversation(turns: turns, question: $0) }
        turns.append(AssistTurn(question: question, answer: ""))
        showTurns()
        status.stringValue = L("Waiting…")
        setRunning(true)
        RunningOperations.begin()
        task = Task { [weak self] in
            defer { RunningOperations.end() }
            guard let self else { return }
            do {
                let final = try await work(useCache, session) { [weak self] partial in
                    guard let self, !self.turns.isEmpty else { return }
                    self.turns[self.turns.count - 1].answer = partial
                    self.showTurns()
                    self.status.stringValue = L("Receiving…")
                }
                guard !Task.isCancelled else { return }
                turns[turns.count - 1].answer = final
                showTurns()
                status.stringValue = L("Done (%@)", Settings.assistantModel(Settings.assistant).isEmpty ? Settings.assistant.title : Settings.assistantModel(Settings.assistant))
                useButton.isEnabled = true
            } catch {
                guard !Task.isCancelled else { return }
                status.stringValue = L("Failed")
                // 失敗した問いは問答から外す（続けて聞くときに送らない）。最初の問い合わせなら文言を出す。
                let failed = turns.removeLast()
                showTurns()
                let message = (turns.isEmpty ? "" : "\n\n") + (failed.question.map { "› \($0)\n\n" } ?? "") + "\(error)"
                text.textStorage?.append(NSAttributedString(
                    string: message, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.systemRed]))
                if let question = failed.question, input.stringValue.isEmpty { input.stringValue = question }
                useButton.isEnabled = !turns.isEmpty
            }
            setRunning(false)
        }
    }

    private func setRunning(_ on: Bool) {
        running = on
        if on { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        regenerate.isEnabled = !on
        useButton.isEnabled = !on && !turns.isEmpty && !latestAnswer.isEmpty
        handOff.isEnabled = !on && !turns.isEmpty
        send.isEnabled = !on
    }

    @objc private func sendFollowUp() {
        let question = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !running, !turns.isEmpty else { return }
        input.stringValue = ""
        start(question: question, useCache: true)
    }

    /// 欄の中の Return は送る、⌥Return・⇧Return は改行。
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        if flags.contains(.option) || flags.contains(.shift) {
            textView.insertNewlineIgnoringFieldEditor(nil)
        } else {
            sendFollowUp()
        }
        return true
    }

    @objc private func copyResult() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(latestAnswer.isEmpty ? text.string : latestAnswer, forType: .string)
    }

    /// 最後の問いを、前の結果を使わずに聞き直す。
    @objc private func regenerateResult() {
        guard !running else { return }
        let question = turns.popLast()?.question
        start(question: question, useCache: false)
    }

    @objc private func useResult() {
        onUse?(latestAnswer)
        panel.close()
    }

    /// 問答を持たせて、端末で Claude Code を開く（リポジトリの場所で、ツールも使える普通の会話として）。
    @objc private func handOffToClaudeCode() {
        guard let directory, let claude = AssistantCLI.claude.path, !turns.isEmpty else { return NSSound.beep() }
        let context = session.prompt + "\n\n# あなたの答え\n" + latestAnswer + "\n\n---\n"
            + "ここまでは Amon Hen の AI のパネルでのやりとりです。ここからは Claude Code で続けます。"
            + "このリポジトリのファイルを読んでかまいません。上で出力の形を指定していても、ここからは普通に答えてください。"
            + "まず、ここまでの要点を 1〜2 文で述べ、私の次の問いを待ってください。"
        do {
            try ClaudeCodeHandOff.open(context: context, directory: directory, claude: claude)
        } catch {
            status.stringValue = L("Couldn’t open Terminal: %@", "\(error)")
        }
    }

    func windowWillClose(_ notification: Notification) {
        task?.cancel()
        Self.open.removeAll { $0 === self }
    }
}

/// AI のパネルの問答を、端末の Claude Code に引き継ぐ。
enum ClaudeCodeHandOff {
    /// 問答をファイルに書き、それを最初の問いにして Claude Code を起動する .command を Terminal で開く（AppleScript の
    /// 許可は要らない）。ファイルと .command は起動したときに消す。
    static func open(context: String, directory: String, claude: String) throws {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
            throw Assistant.Failure(description: L("Terminal isn’t installed."))
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("amonhen-handoff", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let id = UUID().uuidString
        let contextFile = folder.appendingPathComponent(id + ".md")
        let script = folder.appendingPathComponent(id + ".command")
        try context.write(to: contextFile, atomically: true, encoding: .utf8)
        try self.script(context: contextFile.path, directory: directory, claude: claude)
            .write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    /// .command の中身。
    nonisolated static func script(context: String, directory: String, claude: String) -> String {
        """
        #!/bin/zsh
        cd -- \(quote(directory)) || exit 1
        prompt="$(cat -- \(quote(context)))"
        rm -f -- \(quote(context)) "$0"
        clear
        exec \(quote(claude)) "$prompt"

        """
    }

    /// シェルの単一引用符で囲む。
    nonisolated static func quote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
