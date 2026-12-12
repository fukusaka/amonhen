import AmonhenKit
import UIKit

/// AI の答えの窓（macOS の AI の会話）。最初の答えを流しながら出し、下の欄で続けて聞ける。
final class AssistantViewController: UIViewController, UITextFieldDelegate {
    /// 問い合わせ。続けて聞くときは、それまでの問答と新しい問いを渡す。
    typealias Query = (AssistConversation?, @escaping @MainActor (String) -> Void) async throws -> String

    private let text = UITextView()
    private let field = UITextField()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var turns: [AssistTurn] = []
    /// 今流れている答え（終わったら turns に入る）。
    private var pending: (question: String?, answer: String)?
    private var failure: String?
    private var query: Query?
    private var task: Task<Void, Never>?
    /// 最後の答えを使う操作（コミットメッセージを欄に入れる、コンフリクトを置き換える など）。
    private var use: (title: String, action: (String) -> Void)?

    init(title: String, use: (title: String, action: (String) -> Void)? = nil) {
        self.use = use
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        text.isEditable = false
        text.font = .preferredFont(forTextStyle: .body)
        text.textContainerInset = UIEdgeInsets(top: 16, left: 12, bottom: 16, right: 12)
        text.alwaysBounceVertical = true
        field.placeholder = L("Ask a follow-up question")
        field.borderStyle = .roundedRect
        field.returnKeyType = .send
        field.delegate = self
        let stack = UIStackView(arrangedSubviews: [text, field])
        stack.axis = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
        ])
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .close, primaryAction: UIAction { [weak self] _ in
            self?.task?.cancel()
            self?.dismiss(animated: true)
        })
        var items = [UIBarButtonItem(customView: spinner)]
        items.insert(UIBarButtonItem(image: UIImage(systemName: "doc.on.doc"), primaryAction: UIAction { [weak self] _ in
            UIPasteboard.general.string = self?.turns.last?.answer
        }), at: 0)
        if let use {
            items.insert(UIBarButtonItem(title: use.title, primaryAction: UIAction { [weak self] _ in
                guard let self, let answer = turns.last?.answer else { return }
                use.action(answer)
                dismiss(animated: true)
            }), at: 0)
        }
        navigationItem.rightBarButtonItems = items
        render()
    }

    /// 最初の問い合わせを送る。
    func start(_ query: @escaping Query) {
        self.query = query
        send(question: nil)
    }

    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        let question = (textField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, task == nil else { return false }
        textField.text = ""
        send(question: question)
        return false
    }

    private func send(question: String?) {
        guard let query else { return }
        let conversation = question.map { AssistConversation(turns: turns, question: $0) }
        pending = (question, "")
        failure = nil
        spinner.startAnimating()
        field.isEnabled = false
        render()
        task = Task { [weak self] in
            do {
                let answer = try await query(conversation) { partial in
                    self?.pending?.answer = partial
                    self?.render()
                }
                self?.turns.append(AssistTurn(question: question, answer: answer))
            } catch is CancellationError {
            } catch {
                self?.failure = "\(error)"
            }
            self?.pending = nil
            self?.task = nil
            self?.spinner.stopAnimating()
            self?.field.isEnabled = true
            self?.render()
        }
    }

    private func render() {
        guard isViewLoaded else { return }
        let out = NSMutableAttributedString()
        let body = UIFont.preferredFont(forTextStyle: .body)
        let bold = UIFont.preferredFont(forTextStyle: .headline)
        func add(question: String?, answer: String) {
            if let question {
                out.append(NSAttributedString(string: (out.length > 0 ? "\n\n" : "") + question + "\n\n",
                                              attributes: [.font: bold, .foregroundColor: UIColor.secondaryLabel]))
            } else if out.length > 0 {
                out.append(NSAttributedString(string: "\n\n"))
            }
            out.append(Self.markdown(answer, font: body))
        }
        for turn in turns { add(question: turn.question, answer: turn.answer) }
        if let pending { add(question: pending.question, answer: pending.answer.isEmpty ? L("Thinking…") : pending.answer) }
        if let failure {
            out.append(NSAttributedString(string: (out.length > 0 ? "\n\n" : "") + failure,
                                          attributes: [.font: body, .foregroundColor: UIColor.systemRed]))
        }
        text.attributedText = out
        if pending != nil { text.scrollRangeToVisible(NSRange(location: max(0, out.length - 1), length: 1)) }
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
    /// 答えの窓を開いて問い合わせる（大きな画面では大きめのシート）。
    @discardableResult
    static func present(
        title: String, from presenter: UIViewController, use: (title: String, action: (String) -> Void)? = nil,
        _ query: @escaping Query
    ) -> AssistantViewController {
        let panel = AssistantViewController(title: title, use: use)
        let nav = UINavigationController(rootViewController: panel)
        nav.modalPresentationStyle = .formSheet
        presenter.present(nav, animated: true)
        panel.start(query)
        return panel
    }

    /// コミットの解説（macOS の AI: Explain This Commit）。メッセージと差分（大きければ切る）を送る。
    static func explainCommit(_ oid: Data, in repository: Repository, from presenter: UIViewController) {
        present(title: L("Explanation"), from: presenter) { conversation, onText in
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
                conversation: conversation, repository: repository, onText: onText)
        }
    }

    /// hunk の解説（macOS の差分の AI: Explain This Hunk）。続けての問いでも前後のコードが分かるよう、そのファイルの
    /// 全体（`file`、裏のスレッドで読む）を添える。`message` はコミットのメッセージ（Working Copy では空）。
    static func explainHunk(
        path: String, hunk: String, message: String, file: (@Sendable () -> Data?)?, in repository: Repository,
        from presenter: UIViewController
    ) {
        present(title: L("Hunk Explanation"), from: presenter) { conversation, onText in
            let text = await Task.detached(priority: .userInitiated) { file?().flatMap { String(data: $0, encoding: .utf8) } }.value
            return try await Assistant.run(
                .explainHunk, variables: ["path": path, "hunk": hunk, "message": message], conversation: conversation,
                files: text.map { [AssistFile(path: path, text: $0)] } ?? [], repository: repository, onText: onText)
        }
    }
}
