import AppKit

/// AI との 1 つの会話（最初の問い合わせと、続けての問い）。窓の AI の欄（`AssistantDock`）に出す。
/// 問いは右寄せの吹き出し、答えはその下に流しながら出す。答えごとにコピー、最後の答えは作り直せる（キャッシュを
/// 使わない）。下の欄で続けて聞ける（前の問答をプロンプトに含めて送る）。用途によっては「使う」ボタン（結果を画面に
/// 入れる）、Claude Code があれば問答を持たせて端末の Claude Code に引き継げる。
final class AssistantChat: NSViewController, NSTextFieldDelegate {
    typealias Work = (_ useCache: Bool, _ session: AssistSession, _ onText: @escaping @MainActor (String) -> Void) async throws -> String

    private let work: Work
    private let onUse: ((String) -> Void)?
    /// Claude Code に引き継ぐときの場所（手元のリポジトリ。なければ引き継げない）。
    private let directory: String?
    private let session = AssistSession()
    /// これまでの問答（最後のものは、流している途中なら途中の答え）。
    private var turns: [AssistTurn] = []
    /// 失敗したときの文言（問答の後ろに赤で出す。次に聞いたら消す）。
    private var failure: String?
    private(set) var running = false
    private var task: Task<Void, Never>?
    /// 「使う」を押した（欄から外す）。
    var onFinish: ((AssistantChat) -> Void)?
    /// 始めた時刻（欄の会話の一覧に出す）。
    let started = Date()

    private let document = FlippedView()
    private let scroll = NSScrollView()
    private let transcript = NSStackView()
    /// 最後の答えの欄（流している間はここだけ書き換える）。
    private weak var lastAnswer: ChatLabel?
    private let status = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let useButton = NSButton(title: "", target: nil, action: nil)
    private let handOff = NSButton(title: L("Continue in Claude Code"), target: nil, action: nil)
    private let input = NSTextField()
    private let send = NSButton()

    /// `useTitle` と `onUse` を渡すと「使う」ボタンを出す。`directory`（手元のリポジトリ）を渡すと、Claude Code に引き継げる。
    init(title: String, directory: String?, useTitle: String?, onUse: ((String) -> Void)?, work: @escaping Work) {
        self.work = work
        self.onUse = onUse
        self.directory = directory
        super.init(nibName: nil, bundle: nil)
        self.title = title
        useButton.title = useTitle ?? ""
        useButton.isHidden = onUse == nil
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let view = NSView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        transcript.orientation = .vertical
        transcript.alignment = .width
        transcript.spacing = 12
        transcript.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(transcript)
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: clip.topAnchor),
            document.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            document.widthAnchor.constraint(equalTo: clip.widthAnchor),
            transcript.topAnchor.constraint(equalTo: document.topAnchor, constant: 10),
            transcript.leadingAnchor.constraint(equalTo: document.leadingAnchor, constant: 12),
            transcript.trailingAnchor.constraint(equalTo: document.trailingAnchor, constant: -12),
            document.bottomAnchor.constraint(equalTo: transcript.bottomAnchor, constant: 10),
        ])

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        status.textColor = .secondaryLabelColor
        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        handOff.target = self
        handOff.action = #selector(handOffToClaudeCode)
        handOff.toolTip = L("Open Claude Code in Terminal at the repository with this conversation")
        handOff.isHidden = directory == nil || AssistantCLI.claude.path == nil
        handOff.controlSize = .small
        handOff.bezelStyle = .push
        useButton.target = self
        useButton.action = #selector(useResult)
        useButton.controlSize = .small
        useButton.bezelStyle = .push
        // Return は続けての問いを送るので、「使う」は ⌘Return。
        useButton.keyEquivalent = "\r"
        useButton.keyEquivalentModifierMask = [.command]
        let statusRow = NSStackView(views: [spinner, status])
        statusRow.spacing = 6
        let actions = NSStackView(views: [NSView(), handOff, useButton])
        actions.spacing = 6
        actions.detachesHiddenViews = true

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
        ask.alignment = .bottom

        let line = NSBox()
        line.boxType = .separator
        for v in [scroll, line, ask, statusRow, actions] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            line.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            line.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ask.topAnchor.constraint(equalTo: line.bottomAnchor, constant: 8),
            ask.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            ask.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            send.widthAnchor.constraint(equalToConstant: 22),
            send.heightAnchor.constraint(equalToConstant: 22),
            statusRow.topAnchor.constraint(equalTo: ask.bottomAnchor, constant: 6),
            statusRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            statusRow.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -10),
            actions.topAnchor.constraint(equalTo: statusRow.bottomAnchor, constant: 4),
            actions.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            actions.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -10),
            actions.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -8),
        ])
        self.view = view
        rebuild()
        setRunning(running)
    }

    /// 最後の答え（流している途中なら途中まで）。
    private var latestAnswer: String { turns.last?.answer ?? "" }

    /// 問答を並べ直す（問いが増えた・減ったとき）。
    private func rebuild() {
        guard isViewLoaded else { return }
        for v in transcript.arrangedSubviews { v.removeFromSuperview() }
        for (i, turn) in turns.enumerated() {
            // 最初の問い合わせは、何を頼んだか（会話の名前）を問いの吹き出しにする。
            transcript.addArrangedSubview(questionBubble(turn.question ?? title ?? "", isRequest: turn.question == nil))
            let answer = ChatLabel(text: turn.answer, color: .labelColor)
            transcript.addArrangedSubview(answer)
            if i == turns.count - 1 { lastAnswer = answer }
            if !(running && i == turns.count - 1) { transcript.addArrangedSubview(footer(for: i)) }
            transcript.setCustomSpacing(4, after: answer)
        }
        if let failure { transcript.addArrangedSubview(ChatLabel(text: failure, color: .systemRed)) }
        scrollToEnd()
    }

    /// 問いの吹き出し（右寄せ、幅は欄の 85% まで）。
    private func questionBubble(_ text: String, isRequest: Bool) -> NSView {
        let row = NSView()
        let bubble = BubbleView()
        bubble.wantsLayer = true
        let label = ChatLabel(text: text, color: .labelColor)
        if isRequest {
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textColor = .controlAccentColor
        }
        label.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        for v in [bubble, label] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        row.addSubview(bubble)
        bubble.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 6),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -6),
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -10),
            bubble.topAnchor.constraint(equalTo: row.topAnchor),
            bubble.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            bubble.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            bubble.leadingAnchor.constraint(greaterThanOrEqualTo: row.leadingAnchor),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor, multiplier: 0.85),
        ])
        return row
    }

    /// 答えの下の小さなボタン（コピー、最後の答えは作り直し）。
    private func footer(for index: Int) -> NSView {
        let copy = smallButton("doc.on.doc", tip: L("Copy"), action: #selector(copyAnswer(_:)))
        copy.tag = index
        var views: [NSView] = [copy]
        if index == turns.count - 1 {
            views.append(smallButton("arrow.clockwise", tip: L("Ask again without using the previous result"), action: #selector(regenerateResult)))
        }
        views.append(NSView())
        let row = NSStackView(views: views)
        row.spacing = 10
        return row
    }

    private func smallButton(_ symbol: String, tip: String, action: Selector) -> NSButton {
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
        let atEnd = clip.bounds.maxY >= document.frame.height - 24
        view.layoutSubtreeIfNeeded()
        guard force || atEnd else { return }
        let y = max(0, document.frame.height - clip.bounds.height)
        clip.scroll(to: NSPoint(x: 0, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    /// 問い合わせる。`question` があれば続けての問い（それまでの問答を含めて送る）、なければ最初の問い合わせ。
    func start(question: String? = nil, useCache: Bool = true) {
        task?.cancel()
        failure = nil
        session.conversation = question.map { AssistConversation(turns: turns, question: $0) }
        turns.append(AssistTurn(question: question, answer: ""))
        status.stringValue = L("Waiting…")
        setRunning(true)
        rebuild()
        scrollToEnd(force: true)
        RunningOperations.begin()
        task = Task { [weak self] in
            defer { RunningOperations.end() }
            guard let self else { return }
            do {
                let final = try await work(useCache, session) { [weak self] partial in
                    guard let self, !self.turns.isEmpty else { return }
                    self.turns[self.turns.count - 1].answer = partial
                    self.lastAnswer?.setText(partial)
                    self.scrollToEnd()
                    self.status.stringValue = L("Receiving…")
                }
                guard !Task.isCancelled else { return }
                turns[turns.count - 1].answer = final
                status.stringValue = L("Done (%@)", Settings.assistantModel(Settings.assistant).isEmpty ? Settings.assistant.title : Settings.assistantModel(Settings.assistant))
            } catch {
                guard !Task.isCancelled else { return }
                status.stringValue = L("Failed")
                // 失敗した問いは問答から外す（続けて聞くときに送らない）。最初の問い合わせなら問いの欄に戻さない。
                let failed = turns.removeLast()
                failure = (failed.question.map { "› \($0)\n" } ?? "") + "\(error)"
                if let question = failed.question, input.stringValue.isEmpty { input.stringValue = question }
            }
            setRunning(false)
            rebuild()
        }
    }

    /// 流している途中なら止める（欄を閉じた・会話を外した）。
    func cancel() {
        task?.cancel()
        task = nil
        if running {
            setRunning(false)
            status.stringValue = L("Stopped")
        }
    }

    private func setRunning(_ on: Bool) {
        running = on
        guard isViewLoaded else { return }
        if on { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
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

    /// 問いの欄に入る（欄を開いたとき）。
    func focusInput() {
        view.window?.makeFirstResponder(input)
    }

    @objc private func copyAnswer(_ sender: NSButton) {
        guard turns.indices.contains(sender.tag) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(turns[sender.tag].answer, forType: .string)
    }

    /// 最後の問いを、前の結果を使わずに聞き直す。
    @objc private func regenerateResult() {
        guard !running, !turns.isEmpty else { return }
        let question = turns.popLast()?.question
        start(question: question, useCache: false)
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
            status.stringValue = L("Couldn’t open Terminal: %@", "\(error)")
        }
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
        layer?.cornerRadius = 10
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
    }
}
