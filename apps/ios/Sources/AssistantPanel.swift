import AmonhenKit
import SwiftUI
import UIKit

/// 問いに添えられるもの（入力の箱の「＋」のメニューの 1 項目）。選んだら中身を読む。
struct AssistantAttachmentSource {
    let title: String
    /// SF Symbols の名前。
    let symbol: String
    let load: @MainActor () async -> AssistFile?
}

/// AI との 1 つの会話（macOS の AssistantChat）。リポジトリの画面の AI の欄（`AssistantDock`）に出す。
///
/// 上に問答（問いは太字、答えは Markdown）、下に答えの操作（コピー・作り直す・使う）と入力の箱（「＋」で選んでいる
/// コミット・変更・ファイルを添える、送る・止める）。✨（hunk・コミット・コンフリクト）から始めた会話は、その頼みが
/// 最初の問いになる。「新しい会話」は空で始まり、最初の問いをリポジトリについての自由な問い（`AssistPurpose.ask`）
/// として送る。答えが出そろうたびに、欄が会話を残す（`onSave`）。
final class AssistantViewController: UIViewController, UITextFieldDelegate {
    /// 問い合わせ。`useCache` なら同じ問い合わせの前の結果をすぐ返す。続けて聞くときは、それまでの問答と新しい問いを渡す。
    typealias Work = (_ useCache: Bool, _ session: AssistSession, _ conversation: AssistConversation?,
                      _ onText: @escaping @MainActor (String) -> Void) async throws -> String

    let id: UUID
    /// 始めた時刻。
    let started: Date
    private(set) var purpose: AssistPurpose
    private let repository: Repository?
    private let session = AssistSession()
    private var work: Work?
    /// 最初の頼み（✨ の会話は用途の名前、自由な会話は最初の問い）。
    private var request: String?
    private var fromAction: Bool
    private(set) var turns: [AssistTurn] = []
    private var failure: String?
    private var task: Task<Void, Never>?
    private(set) var running = false
    /// Claude Code が今していること（答えの文字が来るまで「Thinking…」の代わりに出す）。
    private var activity: String?
    /// 最後の答えを使う操作（コミットメッセージを欄に入れる、コンフリクトを置き換える など）。
    private var use: (title: String, action: (String) -> Void)?
    /// 入力の箱に添えたもの（送るまで）。
    private var attached: [AssistFile] = []

    /// 答えが出そろった（欄が会話を残す）。
    var onSave: ((AssistantViewController) -> Void)?
    /// 名前が変わった（自由な会話で最初の問いを送った）。
    var onTitleChange: ((AssistantViewController) -> Void)?
    /// 「使う」を押した。
    var onUsed: ((AssistantViewController) -> Void)?
    /// 「＋」で添えられるもの（画面が今選んでいるコミットなど）。
    var attachmentSources: (() -> [AssistantAttachmentSource])?

    private let text = UITextView()
    private let placeholder = UILabel()
    private let field = UITextField()
    private let sendButton = UIButton(configuration: .borderedProminent())
    private let attachButton = UIButton(configuration: .plain())
    private let chips = UIStackView()
    private let chipsScroll = UIScrollView()
    private let answerBar = UIStackView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var copyButton: UIButton!
    private var regenerateButton: UIButton!
    private var useButton: UIButton?

    /// ✨ から始める会話。`use` を渡すと、最後の答えを使うボタンを出す。
    init(title: String, purpose: AssistPurpose, repository: Repository?, use: (title: String, action: (String) -> Void)? = nil,
         work: @escaping Work) {
        id = UUID()
        started = Date()
        self.purpose = purpose
        self.repository = repository
        self.use = use
        self.work = work
        request = purpose.title
        fromAction = true
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    /// 新しい（空の）会話。最初の問いを、リポジトリについての自由な問いとして送る。
    init(blankIn repository: Repository?) {
        id = UUID()
        started = Date()
        purpose = .ask
        self.repository = repository
        fromAction = false
        super.init(nibName: nil, bundle: nil)
        title = L("New Conversation")
    }

    /// 残した会話を開き直す。続けての問いは、最初に作ったプロンプトに問答を足して送る。
    init(saved: SavedConversation, repository: Repository?) {
        id = saved.id
        started = saved.started
        purpose = AssistPurpose(rawValue: saved.purpose) ?? .ask
        self.repository = repository
        fromAction = saved.fromAction
        super.init(nibName: nil, bundle: nil)
        title = saved.title
        request = saved.request
        turns = saved.turns
        session.basePrompt = saved.basePrompt
        session.files = saved.files
        let purpose = self.purpose
        work = { useCache, session, conversation, onText in
            try await Assistant.run(purpose, variables: [:], conversation: conversation, useCache: useCache, session: session,
                                    repository: repository, onText: onText)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    /// まだ何も聞いていない（新しい会話）。
    var isBlank: Bool { turns.isEmpty && work == nil }

    /// 残す形（まだ答えのない会話は残さない）。
    func snapshot() -> SavedConversation? {
        guard !turns.isEmpty, !running, session.basePrompt != nil else { return nil }
        return SavedConversation(
            id: id, title: title ?? "", request: request, fromAction: fromAction, purpose: purpose.rawValue,
            basePrompt: session.basePrompt, files: session.files, turns: turns, started: started, updated: Date())
    }

    // MARK: - 画面

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        text.isEditable = false
        text.font = .preferredFont(forTextStyle: .body)
        text.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        text.alwaysBounceVertical = true
        text.backgroundColor = .clear
        session.onActivity = { [weak self] line in
            guard let self, self.running else { return }
            self.activity = line
            self.render()
        }

        placeholder.text = L("Ask anything. ✨ on a hunk or a commit starts a conversation about it.")
        placeholder.font = .preferredFont(forTextStyle: .subheadline)
        placeholder.textColor = .secondaryLabel
        placeholder.numberOfLines = 0
        placeholder.textAlignment = .center
        placeholder.translatesAutoresizingMaskIntoConstraints = false

        // 答えの操作（最後の答えに効く）。
        func small(_ symbol: String, _ label: String, _ action: @escaping () -> Void) -> UIButton {
            var config = UIButton.Configuration.plain()
            config.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(textStyle: .footnote))
            config.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 6, bottom: 4, trailing: 6)
            let button = UIButton(configuration: config, primaryAction: UIAction { _ in action() })
            button.accessibilityLabel = label
            button.toolTip = label
            return button
        }
        copyButton = small("doc.on.doc", L("Copy")) { [weak self] in UIPasteboard.general.string = self?.turns.last?.answer }
        regenerateButton = small("arrow.clockwise", L("Regenerate")) { [weak self] in self?.regenerate() }
        answerBar.axis = .horizontal
        answerBar.spacing = 2
        answerBar.alignment = .center
        answerBar.addArrangedSubview(copyButton)
        answerBar.addArrangedSubview(regenerateButton)
        if let use {
            var config = UIButton.Configuration.tinted()
            config.title = use.title
            config.buttonSize = .small
            let button = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.useResult() })
            answerBar.addArrangedSubview(button)
            useButton = button
        }
        answerBar.addArrangedSubview(UIView())
        answerBar.addArrangedSubview(spinner)

        // 入力の箱: 「＋」・添えたもの・問いの欄・送る（流している間は止める）。
        attachButton.configuration?.image = UIImage(systemName: "plus")
        attachButton.accessibilityLabel = L("Attach")
        attachButton.toolTip = L("Attach the selected commit, changes or files")
        attachButton.showsMenuAsPrimaryAction = true
        attachButton.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] provide in
            provide(self?.attachMenu() ?? [])
        }])
        field.borderStyle = .none
        field.returnKeyType = .send
        field.delegate = self
        field.addAction(UIAction { [weak self] _ in self?.updateSend() }, for: .editingChanged)
        sendButton.configuration?.cornerStyle = .capsule
        sendButton.configuration?.buttonSize = .small
        sendButton.addAction(UIAction { [weak self] _ in self?.sendOrStop() }, for: .primaryActionTriggered)
        let row = UIStackView(arrangedSubviews: [attachButton, field, sendButton])
        row.axis = .horizontal
        row.spacing = 6
        row.alignment = .center
        attachButton.setContentHuggingPriority(.required, for: .horizontal)
        sendButton.setContentHuggingPriority(.required, for: .horizontal)
        // 欄の幅は案内の文の長さで決まるので、狭いときは欄を縮め、ボタンを押し出さない。
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        attachButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        sendButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        chips.axis = .horizontal
        chips.spacing = 6
        chips.translatesAutoresizingMaskIntoConstraints = false
        chipsScroll.showsHorizontalScrollIndicator = false
        chipsScroll.addSubview(chips)
        NSLayoutConstraint.activate([
            chips.topAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.topAnchor),
            chips.bottomAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.bottomAnchor),
            chips.leadingAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.leadingAnchor, constant: 8),
            chips.trailingAnchor.constraint(equalTo: chipsScroll.contentLayoutGuide.trailingAnchor),
            chips.heightAnchor.constraint(equalTo: chipsScroll.frameLayoutGuide.heightAnchor),
            chipsScroll.heightAnchor.constraint(equalToConstant: 30),
        ])
        let composer = UIStackView(arrangedSubviews: [chipsScroll, row])
        composer.axis = .vertical
        composer.spacing = 4
        let box = UIView()
        box.backgroundColor = .secondarySystemBackground
        box.layer.cornerRadius = 20
        box.layer.cornerCurve = .continuous
        composer.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(composer)
        NSLayoutConstraint.activate([
            composer.topAnchor.constraint(equalTo: box.topAnchor, constant: 6),
            composer.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -6),
            composer.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            composer.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -6),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
        ])

        let stack = UIStackView(arrangedSubviews: [text, answerBar, box])
        stack.axis = .vertical
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        view.addSubview(placeholder)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            placeholder.centerYAnchor.constraint(equalTo: text.centerYAnchor),
            placeholder.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor, constant: 24),
            placeholder.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor, constant: -24),
        ])
        updateChips()
        render()
    }

    /// 1 つの会話として窓に出すとき（リポジトリの画面の外: マージエディタ・設定の試し）の閉じるボタン。
    func showsCloseButton(_ close: @escaping () -> Void) {
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { _ in close() })
    }

    func focusInput() {
        if isViewLoaded, isBlank { field.becomeFirstResponder() }
    }

    // MARK: - 問い合わせ

    /// ✨ の会話の最初の問い合わせ。
    func start() {
        guard work != nil, turns.isEmpty else { return }
        ask(question: nil, attachments: [], useCache: true)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        send()
        return false
    }

    private func sendOrStop() {
        if running { cancel() } else { send() }
    }

    /// 欄の問いを送る。空の会話なら、最初の問いを自由な問いとして送る。添えたものは会話に足し、それ以降のどの問いにも
    /// 入れる。
    private func send() {
        let question = (field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !running else { return }
        let names = attached.map(\.path)
        if isBlank {
            let repository = self.repository
            request = question
            title = question.count > 40 ? String(question.prefix(40)) + "…" : question
            onTitleChange?(self)
            work = { useCache, session, conversation, onText in
                try await Assistant.run(.ask, variables: ["question": question], conversation: conversation, useCache: useCache,
                                        session: session, repository: repository, onText: onText)
            }
            session.files += attached
            clearComposer()
            ask(question: nil, attachments: names, useCache: true)
            return
        }
        guard !turns.isEmpty else { return }
        session.files += attached
        clearComposer()
        ask(question: question, attachments: names, useCache: true)
    }

    /// 問い合わせる。`question` があれば続けての問い（それまでの問答を含めて送る）、なければ最初の問い合わせ。
    private func ask(question: String?, attachments: [String], useCache: Bool) {
        guard let work else { return }
        task?.cancel()
        failure = nil
        let conversation = question.map { AssistConversation(turns: turns, question: $0) }
        turns.append(AssistTurn(question: question, answer: "", attachments: attachments.isEmpty ? nil : attachments))
        setRunning(true)
        render(scroll: true)
        let session = self.session
        task = Task { [weak self] in
            do {
                let final = try await work(useCache, session, conversation) { [weak self] partial in
                    guard let self, running, !turns.isEmpty else { return }
                    turns[turns.count - 1].answer = partial
                    render(scroll: true)
                }
                guard let self, !Task.isCancelled else { return }
                turns[turns.count - 1].answer = final
                setRunning(false)
                render(scroll: true)
                onSave?(self)
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                // 失敗した問いは問答から外す（続けて聞くときに送らない）。続けての問いなら欄に戻す。
                let failed = turns.removeLast()
                if failed.question == nil, turns.isEmpty, fromAction, error is CancellationError {
                    // ✨ の最初の問い合わせを確認でやめた（キャンセル・このリポジトリでは使わない）: 空の会話を残さない。
                    setRunning(false)
                    onUsed?(self)
                    return
                }
                if !(error is CancellationError) { failure = (error as? Assistant.Failure)?.description ?? "\(error)" }
                if let question = failed.question, (field.text ?? "").isEmpty { field.text = question }
                if failed.question == nil, turns.isEmpty, !fromAction {
                    // 自由な会話の最初の問いが通らなかった: 空の会話に戻し、問いを欄に戻す。
                    self.work = nil
                    if (field.text ?? "").isEmpty { field.text = request }
                }
            }
            self?.setRunning(false)
            self?.render()
        }
    }

    /// 流している途中なら止める（止めるボタン・会話を閉じた）。途中までの答えは残す。
    func cancel() {
        task?.cancel()
        task = nil
        guard running else { return }
        if let last = turns.last, last.answer.isEmpty { turns.removeLast() }
        setRunning(false)
        render()
        if !turns.isEmpty { onSave?(self) }
    }

    /// 最後の問いを、前の結果を使わずに聞き直す。
    private func regenerate() {
        guard !running, let last = turns.popLast() else { return }
        ask(question: last.question, attachments: last.attachments ?? [], useCache: false)
    }

    private func useResult() {
        guard !running, let answer = turns.last?.answer, let use else { return }
        use.action(answer)
        onUsed?(self)
    }

    private func setRunning(_ on: Bool) {
        running = on
        activity = nil
        guard isViewLoaded else { return }
        if on { spinner.startAnimating() } else { spinner.stopAnimating() }
        updateSend()
    }

    // MARK: - 添えるもの

    /// 「＋」のメニュー: 画面が出すもの（選んでいるコミット、Working Copy の変更）と、SSH 先のファイルを選ぶ。
    private func attachMenu() -> [UIMenuElement] {
        var items: [UIMenuElement] = (attachmentSources?() ?? []).map { source in
            UIAction(title: source.title, image: UIImage(systemName: source.symbol)) { [weak self] _ in
                Task { [weak self] in
                    guard let file = await source.load() else { return }
                    self?.attach(file)
                }
            }
        }
        if let repository, repository.workdir != nil {
            items.append(UIAction(title: L("Files…"), image: UIImage(systemName: "doc")) { [weak self] _ in self?.chooseFile(repository) })
        }
        if items.isEmpty { items.append(UIAction(title: L("Nothing to attach"), attributes: .disabled) { _ in }) }
        return items
    }

    /// リポジトリの中のファイルを選んで添える（SSH 先の作業ツリーから。文字でないものは添えない）。
    private func chooseFile(_ repository: Repository) {
        guard let workdir = repository.workdir else { return }
        let picker = HostFilePicker(repository: repository, title: L("Attach"), host: nil, current: workdir + "/",
                                    prompt: workdir) { [weak self] path in
            guard let relative = Self.relative(path, in: workdir) else { return }
            Task { [weak self] in
                let data = await Task.detached(priority: .userInitiated) { repository.worktreeFile(relative) }.value
                guard let data, let text = String(data: data, encoding: .utf8) else { return }
                self?.attach(AssistFile(path: relative, text: text))
            }
        }
        present(UIHostingController(rootView: picker), animated: true)
    }

    /// 選んだパス（`~/…` のこともある）の、作業ツリーの中での場所。外なら nil。
    nonisolated static func relative(_ path: String, in workdir: String) -> String? {
        let root = workdir.hasSuffix("/") ? String(workdir.dropLast()) : workdir
        if path.hasPrefix(root + "/") { return String(path.dropFirst(root.count + 1)) }
        // `~/x/y`: 作業ツリーのパスの後ろの部分（ホームからの場所）と合うものを探す。
        guard path.hasPrefix("~/") else { return nil }
        let tail = path.dropFirst(2)
        var index = root.startIndex
        while let slash = root[index...].firstIndex(of: "/") {
            let suffix = root[root.index(after: slash)...]
            if !suffix.isEmpty, tail.hasPrefix(suffix + "/") { return String(tail.dropFirst(suffix.count + 1)) }
            index = root.index(after: slash)
        }
        return nil
    }

    private func attach(_ file: AssistFile) {
        attached.removeAll { $0.path == file.path }
        attached.append(file)
        updateChips()
    }

    private func clearComposer() {
        field.text = ""
        attached = []
        updateChips()
        updateSend()
    }

    private func updateChips() {
        guard isViewLoaded else { return }
        chips.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for file in attached {
            var config = UIButton.Configuration.gray()
            config.title = (file.path as NSString).lastPathComponent
            config.image = UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(textStyle: .caption2))
            config.imagePlacement = .trailing
            config.imagePadding = 4
            config.buttonSize = .mini
            config.cornerStyle = .capsule
            let path = file.path
            let chip = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in
                self?.attached.removeAll { $0.path == path }
                self?.updateChips()
            })
            chip.accessibilityLabel = path
            chips.addArrangedSubview(chip)
        }
        chipsScroll.isHidden = attached.isEmpty
    }

    private func updateSend() {
        guard isViewLoaded else { return }
        sendButton.configuration?.image = UIImage(systemName: running ? "stop.fill" : "arrow.up")
        sendButton.accessibilityLabel = running ? L("Stop") : L("Send")
        sendButton.isEnabled = running || !(field.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        field.placeholder = isBlank ? L("Ask about this repository…") : L("Ask a follow-up…")
    }

    // MARK: - 描く

    private func render(scroll: Bool = false) {
        guard isViewLoaded else { return }
        let out = NSMutableAttributedString()
        let body = UIFont.preferredFont(forTextStyle: .body)
        let bold = UIFont.preferredFont(forTextStyle: .headline)
        let small = UIFont.preferredFont(forTextStyle: .footnote)
        func gap() { if out.length > 0 { out.append(NSAttributedString(string: "\n\n")) } }
        func question(_ text: String, accent: Bool, attachments: [String]?) {
            gap()
            out.append(NSAttributedString(string: (accent ? "✨ " : "") + text,
                                          attributes: [.font: bold, .foregroundColor: accent ? view.tintColor ?? .tintColor : UIColor.secondaryLabel]))
            if let attachments, !attachments.isEmpty {
                out.append(NSAttributedString(string: "\n" + attachments.map { "📎 " + $0 }.joined(separator: "  "),
                                              attributes: [.font: small, .foregroundColor: UIColor.secondaryLabel]))
            }
        }
        for (i, turn) in turns.enumerated() {
            if let q = turn.question {
                question(q, accent: false, attachments: turn.attachments)
            } else if i == 0, let request {
                question(request, accent: fromAction, attachments: turn.attachments)
            }
            gap()
            if turn.answer.isEmpty, running, i == turns.count - 1 {
                out.append(NSAttributedString(string: activity ?? L("Thinking…"), attributes: [.font: body, .foregroundColor: UIColor.secondaryLabel]))
            } else {
                out.append(Self.markdown(turn.answer, font: body))
            }
        }
        if let failure {
            gap()
            out.append(NSAttributedString(string: failure, attributes: [.font: body, .foregroundColor: UIColor.systemRed]))
        }
        text.attributedText = out
        placeholder.isHidden = !turns.isEmpty || failure != nil
        let answered = !turns.isEmpty && !running
        copyButton.isEnabled = answered
        regenerateButton.isEnabled = answered
        useButton?.isEnabled = answered
        answerBar.isHidden = turns.isEmpty && !running
        updateSend()
        if scroll { text.scrollRangeToVisible(NSRange(location: max(0, out.length - 1), length: 1)) }
    }

    /// 答えの Markdown（太字・コード・見出し・箇条書き）を、そのまま読める形にする。
    static func markdown(_ source: String, font: UIFont) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let attributed = (try? AttributedString(markdown: source, options: options)) ?? AttributedString(source)
        let result = NSMutableAttributedString(attributed)
        result.enumerateAttributes(in: NSRange(location: 0, length: result.length)) { attrs, range, _ in
            var f = font
            if let intent = attrs[.inlinePresentationIntent] as? UInt {
                let i = InlinePresentationIntent(rawValue: intent)
                if i.contains(.code) { f = .monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: .regular) }
                if i.contains(.stronglyEmphasized), let d = f.fontDescriptor.withSymbolicTraits(.traitBold) { f = UIFont(descriptor: d, size: 0) }
            }
            result.addAttributes([.font: f, .foregroundColor: UIColor.label], range: range)
        }
        return result
    }
}

extension AssistantViewController {
    /// ✨ の会話を始める。`presenter` がリポジトリの画面の中なら、その AI の欄に出す（会話は残る）。リポジトリの画面の
    /// 外（マージエディタ・設定の試し）なら、その上に窓で出す（リポジトリの画面から開いたものは欄にも入れて残す）。
    @discardableResult
    static func present(
        title: String, purpose: AssistPurpose, repository: Repository?, from presenter: UIViewController,
        use: (title: String, action: (String) -> Void)? = nil, _ work: @escaping Work
    ) -> AssistantViewController {
        let chat = AssistantViewController(title: title, purpose: purpose, repository: repository, use: use, work: work)
        if let dock = AssistantDock.find(from: presenter) {
            dock.add(chat, from: presenter)
        } else {
            AssistantDock.presentAlone(chat, from: presenter)
        }
        chat.start()
        return chat
    }

    /// コミットの解説（macOS の AI: Explain This Commit）。メッセージと差分（大きければ切る）を送る。
    static func explainCommit(_ oid: Data, in repository: Repository, from presenter: UIViewController) {
        present(title: L("Explanation"), purpose: .explainCommit, repository: repository, from: presenter) { useCache, session, conversation, onText in
            let (message, files, diff) = try await Task.detached(priority: .userInitiated) { () -> (String, [String], String) in
                let info = try repository.commitInfo(oid: oid.map { String(format: "%02x", $0) }.joined())
                let changes = try repository.changes(of: oid)
                var out = ""
                for i in changes.items.indices where out.utf8.count < DiffText.limit {
                    if let d = try? changes.diff(at: i) { out += DiffText.make(d, path: changes.items[i].path) }
                }
                return (info.message, changes.items.map(\.path), out)
            }.value
            return try await Assistant.run(
                .explainCommit, variables: ["message": message, "diff": diff, "files": files.joined(separator: "\n")],
                conversation: conversation, useCache: useCache, session: session, repository: repository, onText: onText)
        }
    }

    /// 選んだ複数のコミットの解説（macOS の複数選択の AI: Explain This Commit）。まとめた差分と、各コミットの件名を送る。
    static func explainSelection(
        subjects: [String], files: [String], diff: @escaping @Sendable () -> String, in repository: Repository,
        from presenter: UIViewController
    ) {
        let message = subjects.joined(separator: "\n")
        present(title: L("Explanation"), purpose: .explainCommit, repository: repository, from: presenter) { useCache, session, conversation, onText in
            let text = await Task.detached(priority: .userInitiated) { diff() }.value
            return try await Assistant.run(
                .explainCommit, variables: ["message": message, "diff": text, "files": files.joined(separator: "\n")],
                conversation: conversation, useCache: useCache, session: session, repository: repository, onText: onText)
        }
    }

    /// hunk の解説（macOS の差分の AI: Explain This Hunk）。続けての問いでも前後のコードが分かるよう、そのファイルの
    /// 全体（`file`、裏のスレッドで読む）を添える。`message` はコミットのメッセージ（Working Copy では空）。
    static func explainHunk(
        path: String, hunk: String, message: String, file: (@Sendable () -> Data?)?, in repository: Repository,
        from presenter: UIViewController
    ) {
        present(title: L("Hunk Explanation"), purpose: .explainHunk, repository: repository, from: presenter) { useCache, session, conversation, onText in
            if session.basePrompt == nil, session.files.isEmpty,
               let text = await Task.detached(priority: .userInitiated, operation: { file?().flatMap { String(data: $0, encoding: .utf8) } }).value {
                session.files = [AssistFile(path: path, text: text)]
            }
            return try await Assistant.run(
                .explainHunk, variables: ["path": path, "hunk": hunk, "message": message], conversation: conversation,
                useCache: useCache, session: session, repository: repository, onText: onText)
        }
    }
}
