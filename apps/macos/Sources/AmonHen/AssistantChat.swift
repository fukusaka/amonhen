import AmonhenKit
import AppKit

/// 問いに添えられるもの（入力の箱の「＋」のメニューの 1 項目）。選んだら中身を読む。
struct AssistantAttachmentSource {
    var title: String
    /// SF Symbols の名前。
    var symbol: String
    var load: @MainActor () async -> AssistFile?
}

/// AI との 1 つの会話。窓の AI の欄（`AssistantDock`）に出す。
///
/// よくある AI のチャットの形: 問いは右寄せの吹き出し、答えはその下に Markdown で描く（流している間も少しずつ組み
/// 直す）。下は角の丸い入力の箱で、中に「＋」（選んだコミット・変更・ファイルを添える）、モデルの選択、送る・止める
/// ボタン。答えの下のボタン（コピー、最後の答えは作り直し・Claude Code で続ける・使う）は、マウスが乗った答えと
/// 最後の答えにだけ出す。
///
/// ✨（hunk・コミット・コンフリクト）から始めた会話は、その頼みが最初の問いになる。「新しい会話」は空で始まり、
/// 最初の問いをリポジトリについての自由な問い（`AssistPurpose.ask`）として送る。答えが出そろうたびに、欄が会話を
/// 残す（`onSave`）。残した会話は `init(saved:directory:)` で開き直し、続けて聞ける。
final class AssistantChat: NSViewController {
    typealias Work = (_ useCache: Bool, _ session: AssistSession, _ onText: @escaping @MainActor (String) -> Void) async throws -> String

    let id: UUID
    /// 始めた時刻（会話の一覧に出す）。
    let started: Date
    /// 用途（残した会話を開き直したとき、返させる形の指定に使う）。
    let purpose: AssistPurpose
    /// 最初の問い合わせ（nil なら、最初の問いを自由な問いとして送る）。
    private var work: Work?
    private let onUse: ((String) -> Void)?
    private let useTitle: String?
    /// 手元のリポジトリ（Claude Code に引き継ぐ場所。AI にファイルを読ませる場所）。
    private let directory: String?
    private let session = AssistSession()
    /// 最初の吹き出しに出す頼み（✨ の会話は用途の名前、自由な会話は最初の問い）。
    private var request: String?
    /// ✨ から始めた会話か（最初の吹き出しを用途の名前として出す）。
    private let fromAction: Bool
    /// これまでの問答（最後のものは、流している途中なら途中の答え）。
    private var turns: [AssistTurn] = []
    /// 下まで送り続けるか（読み返そうと上へスクロールしたら止める）。
    private var followsEnd = true
    /// 失敗したときの文言（問答の後ろに赤で出す。次に聞いたら消す）。
    private var failure: String?
    /// 読んでいるファイルなどの一言（流している間だけ）。
    private var activity: String?
    private(set) var running = false
    private var task: Task<Void, Never>?
    /// 「使う」を押した（欄から外す）。
    var onFinish: ((AssistantChat) -> Void)?
    /// 名前が変わった（自由な会話で最初の問いを送った）。
    var onTitleChange: ((AssistantChat) -> Void)?
    /// 答えが出そろった（欄が会話を残す）。
    var onSave: ((AssistantChat) -> Void)?
    /// 「＋」で添えられるもの（窓が今選んでいるコミットなど）。
    var attachmentSources: (() -> [AssistantAttachmentSource])?
    /// まだ何も聞いていない（新しい会話）。
    var isBlank: Bool { turns.isEmpty && request == nil }

    private let document = FlippedView()
    private let scroll = NSScrollView()
    private let transcript = NSStackView()
    /// 流している答え（流している間はここだけ書き換える）。
    private weak var streaming: ChatMarkdown?
    private weak var activityLabel: NSTextField?
    private let empty = NSStackView()
    private let composer = ChatComposer()

    /// ✨ から始める会話。`useTitle` と `onUse` を渡すと「使う」ボタンを出す。`directory`（手元のリポジトリ）を渡すと、
    /// AI がそこのファイルを読め、Claude Code に引き継げる。
    init(
        title: String, directory: String?, useTitle: String?, onUse: ((String) -> Void)?, work: Work?,
        purpose: AssistPurpose = .ask
    ) {
        id = UUID()
        started = Date()
        self.purpose = purpose
        self.work = work
        self.onUse = onUse
        self.useTitle = useTitle
        self.directory = directory
        fromAction = work != nil
        super.init(nibName: nil, bundle: nil)
        self.title = title
        request = work == nil ? nil : title
        session.repository = directory
        session.onActivity = { [weak self] text in self?.setActivity(text) }
    }

    /// 新しい（空の）会話。最初の問いを、リポジトリについての自由な問いとして送る。
    convenience init(blankIn directory: String?) {
        self.init(title: L("New Conversation"), directory: directory, useTitle: nil, onUse: nil, work: nil)
    }

    /// 残した会話を開き直す。続けての問いは、最初に作ったプロンプトに問答を足して送る。
    init(saved: SavedConversation, directory: String?) {
        id = saved.id
        started = saved.started
        purpose = AssistPurpose(rawValue: saved.purpose) ?? .ask
        onUse = nil
        useTitle = nil
        self.directory = directory
        fromAction = saved.fromAction
        super.init(nibName: nil, bundle: nil)
        title = saved.title
        request = saved.request
        turns = saved.turns
        session.basePrompt = saved.basePrompt
        session.files = saved.files
        session.repository = directory
        session.onActivity = { [weak self] text in self?.setActivity(text) }
        let purpose = self.purpose
        work = { useCache, session, onText in
            try await Assistant.run(purpose, variables: [:], workdir: directory, useCache: useCache, session: session, onText: onText)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 残す形（まだ答えのない会話は残さない）。
    func snapshot() -> SavedConversation? {
        guard !turns.isEmpty, !running, session.basePrompt != nil else { return nil }
        return SavedConversation(
            id: id, title: title ?? "", request: request, fromAction: fromAction, purpose: purpose.rawValue,
            basePrompt: session.basePrompt, files: session.files, turns: turns, started: started, updated: Date())
    }

    override func loadView() {
        let view = NSView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        transcript.orientation = .vertical
        transcript.alignment = .width
        transcript.spacing = 16
        transcript.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(transcript)
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
            transcript.topAnchor.constraint(equalTo: document.topAnchor, constant: 14),
            transcript.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 16),
            transcript.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -16),
            document.bottomAnchor.constraint(equalTo: transcript.bottomAnchor, constant: 14),
        ])

        // 新しい会話の一言（真ん中）。
        let icon = NSImageView(image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 22, weight: .regular)
        icon.contentTintColor = .controlAccentColor
        let heading = NSTextField(labelWithString: L("Ask about this repository"))
        heading.font = .systemFont(ofSize: 15, weight: .semibold)
        let hint = NSTextField(wrappingLabelWithString: directory == nil
            ? L("Ask anything. ✨ on a hunk or a commit starts a conversation about it.")
            : L("The AI can read this repository’s files to answer. ✨ on a hunk or a commit starts a conversation about it."))
        hint.alignment = .center
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 12)
        empty.orientation = .vertical
        empty.alignment = .centerX
        empty.spacing = 8
        for v in [icon, heading, hint] as [NSView] { empty.addArrangedSubview(v) }

        composer.onSend = { [weak self] text in self?.send(text) }
        composer.onStop = { [weak self] in self?.cancel() }
        composer.onAttach = { [weak self] button in self?.showAttachMenu(from: button) }
        for v in [scroll, empty, composer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            composer.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            composer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            composer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            composer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -10),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            empty.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 28),
            empty.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -28),
            hint.widthAnchor.constraint(lessThanOrEqualTo: empty.widthAnchor),
        ])
        self.view = view
        // 上へスクロールして読み返している間は、下まで送らない。下まで戻したら、また送る。
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(clipScrolled), name: NSView.boundsDidChangeNotification, object: clip)
        rebuild()
        setRunning(running)
    }

    @objc private func clipScrolled() {
        let clip = scroll.contentView
        followsEnd = clip.bounds.maxY >= document.frame.height - 40
    }

    /// 最後の答え（流している途中なら途中まで）。
    private var latestAnswer: String { turns.last?.answer ?? "" }

    /// 問答を並べ直す（問いが増えた・減った・答えが出そろったとき）。
    private func rebuild() {
        guard isViewLoaded else { return }
        empty.isHidden = !isBlank
        composer.placeholder = isBlank ? L("Ask about this repository…") : L("Ask a follow-up…")
        for v in transcript.arrangedSubviews { v.removeFromSuperview() }
        for (i, turn) in turns.enumerated() {
            if let shown = i == 0 ? (turn.question ?? request) : turn.question {
                let isRequest = i == 0 && turn.question == nil && fromAction
                var attached = turn.attachments ?? []
                if isRequest { attached = session.files.map { ($0.path as NSString).lastPathComponent } }
                transcript.addArrangedSubview(questionBubble(shown, attachments: attached, isRequest: isRequest))
            }
            let isLast = i == turns.count - 1
            if running && isLast {
                let pending = pendingAnswer(turn.answer)
                transcript.addArrangedSubview(pending)
                pending.widthAnchor.constraint(equalTo: transcript.widthAnchor).isActive = true
            } else {
                let answer = ChatMarkdown(text: turn.answer)
                // Markdown を組んで高さが決まったら、下まで送り直す（読み返している途中なら送らない）。
                answer.onResize = { [weak self] in self?.scrollToEnd() }
                transcript.addArrangedSubview(ChatAnswerRow(
                    answer: answer, footer: footer(for: i, isLast: isLast), alwaysShowsFooter: isLast))
            }
        }
        if let failure { transcript.addArrangedSubview(ChatLabel(text: failure, color: .systemRed)) }
        scrollToEnd()
    }

    /// 流している途中の答えと、読んでいるファイルなどの一言。
    private func pendingAnswer(_ text: String) -> NSView {
        let answer = ChatMarkdown(text: text)
        answer.isHidden = text.isEmpty
        answer.onResize = { [weak self] in self?.scrollToEnd() }
        streaming = answer
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.startAnimation(nil)
        let note = NSTextField(labelWithString: activity ?? L("Thinking…"))
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingMiddle
        note.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        activityLabel = note
        let row = NSStackView(views: [spinner, note, NSView()])
        row.spacing = 6
        let stack = NSStackView(views: [answer, row])
        stack.orientation = .vertical
        stack.alignment = .width
        stack.spacing = 8
        stack.detachesHiddenViews = true
        return stack
    }

    /// 問いの吹き出し（右寄せ、幅は欄の 85% まで）。添えたものは、その下に小さく並べる。✨ の頼みは、アクセントの色で
    /// 用途の名前を出す。
    private func questionBubble(_ text: String, attachments: [String], isRequest: Bool) -> NSView {
        let row = NSView()
        let bubble = BubbleView()
        bubble.wantsLayer = true
        let label = ChatLabel(text: text, color: .labelColor)
        if isRequest {
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = .controlAccentColor
        }
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        var views: [NSView] = [label]
        if !attachments.isEmpty {
            let attached = NSTextField(labelWithString: "📎 " + attachments.joined(separator: ", "))
            attached.font = .systemFont(ofSize: 11)
            attached.textColor = .secondaryLabelColor
            attached.lineBreakMode = .byTruncatingMiddle
            attached.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            views.append(attached)
        }
        let content = NSStackView(views: views)
        content.orientation = .vertical
        content.alignment = .trailing
        content.spacing = 3
        for v in [bubble, content] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        row.addSubview(bubble)
        bubble.addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 8),
            content.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -8),
            content.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 13),
            content.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -13),
            bubble.topAnchor.constraint(equalTo: row.topAnchor),
            bubble.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            bubble.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            bubble.leadingAnchor.constraint(greaterThanOrEqualTo: row.leadingAnchor),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor, multiplier: 0.85),
        ])
        return row
    }

    /// 答えの下の小さなボタン（コピー、最後の答えは作り直し・Claude Code で続ける・使う）。
    private func footer(for index: Int, isLast: Bool) -> NSView {
        let copy = iconButton("doc.on.doc", tip: L("Copy"), action: #selector(copyAnswer(_:)))
        copy.tag = index
        var views: [NSView] = [copy]
        if isLast {
            views.append(iconButton("arrow.clockwise", tip: L("Ask again without using the previous result"), action: #selector(regenerateResult)))
            if directory != nil, AssistantCLI.claude.path != nil {
                views.append(iconButton("terminal", tip: L("Continue in Claude Code") + " — "
                    + L("Open Claude Code in Terminal at the repository with this conversation"), action: #selector(handOffToClaudeCode)))
            }
        }
        views.append(NSView())
        if isLast, onUse != nil, let useTitle, !latestAnswer.isEmpty {
            let use = NSButton(title: useTitle, target: self, action: #selector(useResult))
            use.controlSize = .small
            use.bezelStyle = .push
            // Return は問いを送るので、「使う」は ⌘Return。
            use.keyEquivalent = "\r"
            use.keyEquivalentModifierMask = [.command]
            use.toolTip = useTitle + " (⌘↩)"
            views.append(use)
        }
        let row = NSStackView(views: views)
        row.spacing = 12
        return row
    }

    private func iconButton(_ symbol: String, tip: String, action: Selector) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(), target: self, action: action)
        b.isBordered = false
        b.contentTintColor = .secondaryLabelColor
        b.symbolConfiguration = .init(pointSize: 11, weight: .regular)
        b.toolTip = tip
        return b
    }

    /// 下まで送る（読み返している途中なら送らない）。
    private func scrollToEnd(force: Bool = false) {
        let clip = scroll.contentView
        view.layoutSubtreeIfNeeded()
        if force { followsEnd = true }
        guard followsEnd else { return }
        let y = max(0, document.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    private func setActivity(_ text: String) {
        activity = text
        activityLabel?.stringValue = text
    }

    // MARK: 添えるもの

    /// 「＋」のメニュー: 窓が出すもの（選んでいるコミット、Working Copy の変更）と、ファイルを選ぶ。
    private func showAttachMenu(from button: NSButton) {
        let menu = NSMenu()
        for source in attachmentSources?() ?? [] {
            let item = ClosureMenuItem(title: source.title) { [weak self] in
                Task { [weak self] in
                    guard let file = await source.load() else { return NSSound.beep() }
                    self?.composer.attach(ChatAttachment(symbol: source.symbol, file: file))
                }
            }
            item.image = NSImage(systemSymbolName: source.symbol, accessibilityDescription: nil)
            menu.addItem(item)
        }
        if directory != nil {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let files = ClosureMenuItem(title: L("Files…")) { [weak self] in self?.chooseFiles() }
            files.image = NSImage(systemSymbolName: "doc", accessibilityDescription: nil)
            menu.addItem(files)
        }
        if menu.items.isEmpty {
            menu.addItem(NSMenuItem(title: L("Nothing to attach"), action: nil, keyEquivalent: ""))
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY + 4), in: button)
    }

    /// リポジトリの中のファイルを選んで添える（文字でないものは添えない）。
    private func chooseFiles() {
        guard let directory, let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: directory)
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = L("Attach")
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self else { return }
            let root = (directory as NSString).standardizingPath + "/"
            for url in panel.urls {
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { NSSound.beep(); continue }
                let path = url.path.hasPrefix(root) ? String(url.path.dropFirst(root.count)) : url.lastPathComponent
                composer.attach(ChatAttachment(symbol: "doc", file: AssistFile(path: path, text: text)))
            }
        }
    }

    // MARK: 問い合わせ

    /// ✨ の会話の最初の問い合わせ（欄に出した後で呼ぶ）。
    func start() {
        guard work != nil, turns.isEmpty else { return }
        ask(question: nil, attachments: [], useCache: true)
    }

    /// 欄の問いを送る。空の会話なら、最初の問いを自由な問いとして送る。添えたものは会話に足し、それ以降のどの問いにも
    /// 入れる。
    private func send(_ text: String) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !running else { return }
        let attached = composer.attachments
        if turns.isEmpty, work == nil {
            guard Assistant.confirm(repository: directory ?? "remote", summary: L("Your question")) else { return }
            let directory = self.directory
            request = question
            title = question.count > 40 ? String(question.prefix(40)) + "…" : question
            onTitleChange?(self)
            work = { useCache, session, onText in
                try await Assistant.run(
                    .ask, variables: ["question": question], workdir: directory, useCache: useCache, session: session, onText: onText)
            }
            session.files += attached.map(\.file)
            composer.clear()
            ask(question: nil, attachments: attached.map(\.label), useCache: true)
            return
        }
        guard !turns.isEmpty else { return }
        session.files += attached.map(\.file)
        composer.clear()
        ask(question: question, attachments: attached.map(\.label), useCache: true)
    }

    /// 問い合わせる。`question` があれば続けての問い（それまでの問答を含めて送る）、なければ最初の問い合わせ。
    private func ask(question: String?, attachments: [String], useCache: Bool) {
        guard let work else { return }
        task?.cancel()
        failure = nil
        activity = nil
        session.conversation = question.map { AssistConversation(turns: turns, question: $0) }
        turns.append(AssistTurn(question: question, answer: "", attachments: attachments.isEmpty ? nil : attachments))
        setRunning(true)
        rebuild()
        scrollToEnd(force: true)
        RunningOperations.begin()
        task = Task { [weak self] in
            defer { RunningOperations.end() }
            guard let self else { return }
            do {
                let final = try await work(useCache, session) { [weak self] partial in
                    guard let self, running, !turns.isEmpty else { return }
                    turns[turns.count - 1].answer = partial
                    streaming?.isHidden = partial.isEmpty
                    streaming?.update(partial)
                    scrollToEnd()
                }
                guard !Task.isCancelled else { return }
                turns[turns.count - 1].answer = final
                setRunning(false)
                rebuild()
                onSave?(self)
                return
            } catch {
                guard !Task.isCancelled else { return }
                // 失敗した問いは問答から外す（続けて聞くときに送らない）。続けての問いなら欄に戻す。
                let failed = turns.removeLast()
                failure = "\(error)"
                if let question = failed.question, composer.isEmpty { composer.text = question }
            }
            setRunning(false)
            rebuild()
        }
    }

    /// 流している途中なら止める（止めるボタン・欄を閉じた・会話を外した）。途中までの答えは残す。
    func cancel() {
        task?.cancel()
        task = nil
        if running {
            if let last = turns.last, last.answer.isEmpty { turns.removeLast() }
            setRunning(false)
            rebuild()
            if !turns.isEmpty { onSave?(self) }
        }
    }

    private func setRunning(_ on: Bool) {
        running = on
        guard isViewLoaded else { return }
        composer.running = on
    }

    /// 問いの欄に入る（欄を開いたとき）。
    func focusInput() {
        composer.focus()
    }

    @objc private func copyAnswer(_ sender: NSButton) {
        guard turns.indices.contains(sender.tag) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(turns[sender.tag].answer, forType: .string)
    }

    /// 最後の問いを、前の結果を使わずに聞き直す。
    @objc private func regenerateResult() {
        guard !running, let last = turns.popLast() else { return }
        ask(question: last.question, attachments: last.attachments ?? [], useCache: false)
    }

    @objc private func useResult() {
        onUse?(latestAnswer)
        onFinish?(self)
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
            failure = L("Couldn’t open Terminal: %@", "\(error)")
            rebuild()
        }
    }
}

/// 答えと、その下のボタンの行。ボタンは、マウスが乗っている間（最後の答えはいつも）だけ出す。
final class ChatAnswerRow: NSView {
    private let footer: NSView
    private let alwaysShowsFooter: Bool

    init(answer: NSView, footer: NSView, alwaysShowsFooter: Bool) {
        self.footer = footer
        self.alwaysShowsFooter = alwaysShowsFooter
        super.init(frame: .zero)
        for v in [answer, footer] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            answer.topAnchor.constraint(equalTo: topAnchor),
            answer.leadingAnchor.constraint(equalTo: leadingAnchor),
            answer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.topAnchor.constraint(equalTo: answer.bottomAnchor, constant: 6),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        footer.alphaValue = alwaysShowsFooter ? 1 : 0
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { footer.animator().alphaValue = 1 }

    override func mouseExited(with event: NSEvent) {
        if !alwaysShowsFooter { footer.animator().alphaValue = 0 }
    }
}

/// 入力の箱に添えたもの（札に出す）。
struct ChatAttachment {
    var symbol: String
    var file: AssistFile
    var label: String { (file.path as NSString).lastPathComponent }
}

/// 角の丸い入力の箱。上に添えたものの札、問いの欄（打つと高さが伸びる）、下の行に「＋」・モデルの選択・送る
/// （流している間は止める）ボタン。
final class ChatComposer: NSView, NSTextViewDelegate {
    var onSend: ((String) -> Void)?
    var onStop: (() -> Void)?
    var onAttach: ((NSButton) -> Void)?
    private(set) var attachments: [ChatAttachment] = []
    private let chips = NSStackView()
    private let field = ChatInputView()
    private let fieldScroll = NSScrollView()
    private let attach = NSButton()
    private let model = NSPopUpButton(frame: .zero, pullsDown: false)
    private let send = NSButton()
    private var fieldHeight: NSLayoutConstraint!

    var running = false {
        didSet { updateSend() }
    }

    var placeholder: String {
        get { field.placeholder }
        set {
            field.placeholder = newValue
            field.needsDisplay = true
        }
    }

    var text: String {
        get { field.string }
        set {
            field.string = newValue
            fitField()
        }
    }

    var isEmpty: Bool { field.string.isEmpty }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        chips.orientation = .horizontal
        chips.spacing = 6
        chips.detachesHiddenViews = true
        chips.setHuggingPriority(.defaultLow, for: .horizontal)
        field.delegate = self
        field.onReturn = { [weak self] in self?.submit() }
        field.isRichText = false
        field.allowsUndo = true
        field.font = .systemFont(ofSize: 13)
        field.drawsBackground = false
        field.textContainerInset = NSSize(width: 0, height: 2)
        field.textContainer?.lineFragmentPadding = 0
        field.isVerticallyResizable = true
        field.autoresizingMask = .width
        field.textContainer?.widthTracksTextView = true
        fieldScroll.documentView = field
        fieldScroll.drawsBackground = false
        fieldScroll.hasVerticalScroller = true
        fieldScroll.autohidesScrollers = true
        attach.image = NSImage(systemSymbolName: "plus", accessibilityDescription: L("Attach"))?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .medium))
        attach.isBordered = false
        attach.contentTintColor = .secondaryLabelColor
        attach.target = self
        attach.action = #selector(attachClicked(_:))
        attach.toolTip = L("Attach the selected commit, changes or files")
        model.isBordered = false
        model.controlSize = .small
        model.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        model.target = self
        model.action = #selector(chooseModel)
        model.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        send.isBordered = false
        send.imageScaling = .scaleProportionallyUpOrDown
        send.target = self
        send.action = #selector(sendOrStop)
        let row = NSStackView(views: [attach, model, NSView(), send])
        row.spacing = 6
        let column = NSStackView(views: [chips, fieldScroll, row])
        column.orientation = .vertical
        column.alignment = .width
        column.spacing = 6
        column.detachesHiddenViews = true
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        chips.isHidden = true
        fieldHeight = fieldScroll.heightAnchor.constraint(equalToConstant: 20)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: topAnchor, constant: 9),
            column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -7),
            fieldHeight,
            attach.widthAnchor.constraint(equalToConstant: 20),
            send.widthAnchor.constraint(equalToConstant: 24),
            send.heightAnchor.constraint(equalToConstant: 24),
        ])
        updateSend()
        reloadModels()
        NotificationCenter.default.addObserver(self, selector: #selector(reloadModels), name: .assistantChanged, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 14
        layer?.borderWidth = 1
        // 地は文字の色を薄く敷く（明暗どちらでも、透かした窓でも、周りから浮いて箱に見える）。
        layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.18).cgColor
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
    }

    func focus() { window?.makeFirstResponder(field) }

    /// 欄と添えたものを空にする（送った後）。
    func clear() {
        text = ""
        attachments = []
        updateChips()
    }

    /// 添えるものを足す（同じパスは置き換える）。
    func attach(_ attachment: ChatAttachment) {
        attachments.removeAll { $0.file.path == attachment.file.path }
        attachments.append(attachment)
        updateChips()
        focus()
    }

    private func updateChips() {
        for v in chips.arrangedSubviews { v.removeFromSuperview() }
        for (i, a) in attachments.enumerated() {
            let chip = ChatChip(symbol: a.symbol, title: a.label, toolTip: a.file.path) { [weak self] in
                guard let self, attachments.indices.contains(i) else { return }
                attachments.remove(at: i)
                updateChips()
            }
            chips.addArrangedSubview(chip)
        }
        // 札は左に寄せる（残りは空ける）。
        chips.addArrangedSubview(NSView())
        chips.isHidden = attachments.isEmpty
    }

    @objc private func attachClicked(_ sender: NSButton) { onAttach?(sender) }

    func textDidChange(_ notification: Notification) { fitField() }

    /// 6 行までは伸ばし、その先は欄の中でスクロールする。
    private func fitField() {
        field.needsDisplay = true
        updateSend()
        guard let manager = field.layoutManager, let container = field.textContainer else { return }
        manager.ensureLayout(for: container)
        let used = manager.usedRect(for: container).height + field.textContainerInset.height * 2
        let line = ceil(manager.defaultLineHeight(for: field.font ?? .systemFont(ofSize: 13)))
        fieldHeight.constant = min(max(ceil(used), line + 4), line * 6 + 4)
    }

    private func submit() {
        guard !running else { return }
        onSend?(field.string)
    }

    @objc private func sendOrStop() {
        if running { onStop?() } else { submit() }
    }

    private func updateSend() {
        let symbol = running ? "stop.circle.fill" : "arrow.up.circle.fill"
        let tip = running ? L("Stop") : L("Send")
        send.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 20, weight: .regular))
        send.contentTintColor = running || !field.string.isEmpty ? .controlAccentColor : .tertiaryLabelColor
        send.toolTip = running ? tip : tip + " (↩)"
    }

    /// 今の AI のモデル（Claude Code・Codex は一覧から選べる）。
    @objc private func reloadModels() {
        let cli = Settings.assistant
        model.removeAllItems()
        let current = Settings.assistantModel(cli)
        switch cli {
        case .claude, .codex:
            model.addItem(withTitle: cli.title + " · " + L("CLI default"))
            model.lastItem?.representedObject = ""
            for m in cli.models {
                model.addItem(withTitle: cli.title + " · " + m.title)
                model.lastItem?.representedObject = m.id
            }
            if !current.isEmpty, !cli.models.contains(where: { $0.id == current }) {
                model.addItem(withTitle: cli.title + " · " + current)
                model.lastItem?.representedObject = current
            }
            model.selectItem(at: model.itemArray.firstIndex { ($0.representedObject as? String) == current } ?? 0)
            model.isEnabled = true
        case .apple, .none:
            model.addItem(withTitle: cli.title)
            model.isEnabled = false
        }
        model.toolTip = L("Model (Settings > AI)")
    }

    @objc private func chooseModel() {
        guard let id = model.selectedItem?.representedObject as? String else { return }
        Settings.setAssistantModel(id, for: Settings.assistant)
    }
}

/// 添えたものの札（印・名前・外す ✕）。
final class ChatChip: NSView {
    private let onRemove: () -> Void

    init(symbol: String, title: String, toolTip: String, onRemove: @escaping () -> Void) {
        self.onRemove = onRemove
        super.init(frame: .zero)
        wantsLayer = true
        let icon = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        icon.symbolConfiguration = .init(pointSize: 10, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 11)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: L("Remove")) ?? NSImage(),
                             target: nil, action: nil)
        close.isBordered = false
        close.symbolConfiguration = .init(pointSize: 8, weight: .semibold)
        close.contentTintColor = .secondaryLabelColor
        close.target = self
        close.action = #selector(remove)
        close.toolTip = L("Remove")
        let row = NSStackView(views: [icon, label, close])
        row.spacing = 4
        row.edgeInsets = NSEdgeInsets(top: 2, left: 7, bottom: 2, right: 5)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 180),
        ])
        self.toolTip = toolTip
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 8
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
    }

    @objc private func remove() { onRemove() }
}

/// 入力の箱の中の欄。Return で送り、⌥Return・⇧Return で改行。空のときは薄い一言を出す。
final class ChatInputView: NSTextView {
    var onReturn: (() -> Void)?
    var placeholder = ""

    override func keyDown(with event: NSEvent) {
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        if isReturn, !hasMarkedText() {
            let flags = event.modifierFlags.intersection([.option, .shift, .command, .control])
            if flags.isEmpty {
                onReturn?()
                return
            }
            if flags.contains(.option) || flags.contains(.shift) {
                insertNewlineIgnoringFieldEditor(nil)
                return
            }
        }
        super.keyDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !placeholder.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? .systemFont(ofSize: 13), .foregroundColor: NSColor.placeholderTextColor,
        ]
        let origin = NSPoint(x: textContainerInset.width + (textContainer?.lineFragmentPadding ?? 0), y: textContainerInset.height)
        NSAttributedString(string: placeholder, attributes: attributes).draw(at: origin)
    }
}

/// 答え（Markdown を描く）。高さは今の幅で組んだときの中身の高さ。組むまでは素の文字を出す。流している間は
/// `update` で少しずつ組み直す（0.25 秒に 1 回まで）。
final class ChatMarkdown: NSView {
    private var markdown: MarkdownView?
    private let plain: ChatLabel
    private var height: NSLayoutConstraint!
    private var measuredWidth: CGFloat = 0
    /// 組み直しを待っている文字（流している途中）。
    private var latest: String
    private var scheduled = false
    /// 組んで高さが変わった（会話を下まで送り直す）。
    var onResize: (() -> Void)?
    /// 組んだ順の番号（古い組み立ての結果で新しいものを上書きしない）。
    private var generation = 0

    init(text: String) {
        plain = ChatLabel(text: text, color: .labelColor)
        latest = text
        super.init(frame: .zero)
        plain.translatesAutoresizingMaskIntoConstraints = false
        addSubview(plain)
        height = heightAnchor.constraint(equalToConstant: 20)
        NSLayoutConstraint.activate([
            plain.topAnchor.constraint(equalTo: topAnchor),
            plain.leadingAnchor.constraint(equalTo: leadingAnchor),
            plain.trailingAnchor.constraint(equalTo: trailingAnchor),
            plain.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if !text.isEmpty { parse(text) }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// 流れてきた文字。まだ組んでいなければ素の文字で出し、0.25 秒ごとに組み直す。
    func update(_ text: String) {
        latest = text
        if markdown == nil { plain.setText(text) }
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            scheduled = false
            parse(latest)
        }
    }

    private func parse(_ text: String) {
        generation += 1
        let mine = generation
        Task { [weak self] in
            let blocks = await Task.detached(priority: .userInitiated) { MarkdownBlock.parse(text) }.value
            guard let self, mine == generation else { return }
            show(blocks)
        }
    }

    private func show(_ blocks: [MarkdownBlock]) {
        let view = MarkdownView(blocks: blocks, path: "") { _ in nil }
        view.fitsContent = true
        view.text.textContainerInset = NSSize(width: 0, height: 0)
        view.translatesAutoresizingMaskIntoConstraints = false
        markdown?.removeFromSuperview()
        plain.removeFromSuperview()
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor),
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        height.isActive = true
        markdown = view
        measuredWidth = 0
        needsLayout = true
        if bounds.width > 0 { layout() }
    }

    override func layout() {
        super.layout()
        guard let markdown, bounds.width > 0, abs(bounds.width - measuredWidth) > 0.5 else { return }
        measuredWidth = bounds.width
        let new = ceil(markdown.contentHeight(width: bounds.width))
        markdown.frame.size.height = new
        guard new != height.constant else { return }
        height.constant = new
        DispatchQueue.main.async { [weak self] in self?.onResize?() }
    }
}

/// 会話の文（選べる、欄の幅で折り返す）。高さは今の幅で折り返したときの高さ。
final class ChatLabel: NSTextField {
    private var measuredWidth: CGFloat = 0

    convenience init(text: String, color: NSColor) {
        self.init(wrappingLabelWithString: text)
        isSelectable = true
        font = .systemFont(ofSize: 13)
        textColor = color
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    func setText(_ text: String) {
        stringValue = text
        invalidateIntrinsicContentSize()
    }

    /// 幅は 1 行に並べたときの幅（吹き出しが短い問いで縮むように）、高さは今の幅で折り返したときの高さ。
    override var intrinsicContentSize: NSSize {
        guard let cell else { return super.intrinsicContentSize }
        let line = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        let width = bounds.width > 0 ? bounds.width : min(line.width, 280)
        let wrapped = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
        return NSSize(width: ceil(line.width), height: ceil(wrapped.height))
    }

    override func layout() {
        super.layout()
        if abs(bounds.width - measuredWidth) > 0.5 {
            measuredWidth = bounds.width
            invalidateIntrinsicContentSize()
        }
    }
}

/// 問いの吹き出しの地（角の丸い、アクセントの色の薄い面。明暗の切り替えに合わせて塗り直す）。
final class BubbleView: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.cornerRadius = 14
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
    }
}
