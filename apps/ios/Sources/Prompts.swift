import AmonhenKit
import UIKit

/// Settings > AI > Prompts（macOS の Settings > AI の用途のタブ）。用途を上で選び、その場でプロンプトを書き換える。
/// Restore Default で組み込みのものに戻し、Try で見本の値を差し込んで送ってみる。
final class PromptsViewController: UIViewController, UITextViewDelegate {
    /// Try で CLI を動かすリポジトリ（開いているもの。なければ Claude Code・Codex は試せない）。
    var repository: Repository?
    private let purposes = AssistPurpose.allCases
    private var purpose = AssistPurpose.allCases[0]
    private let picker = UISegmentedControl()
    private let text = UITextView()
    private let variables = UILabel()
    private var restore: UIBarButtonItem!
    private var trial: Task<Void, Never>?

    override func viewDidLoad() {
        super.viewDidLoad()
        title = L("Prompts")
        view.backgroundColor = .systemGroupedBackground
        for (i, p) in purposes.enumerated() { picker.insertSegment(withTitle: p.shortTitle, at: i, animated: false) }
        picker.selectedSegmentIndex = 0
        picker.addAction(UIAction { [weak self] _ in self?.choose() }, for: .valueChanged)
        let scroller = UIScrollView()
        scroller.showsHorizontalScrollIndicator = false
        scroller.addSubview(picker)
        picker.translatesAutoresizingMaskIntoConstraints = false
        text.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        text.backgroundColor = .secondarySystemGroupedBackground
        text.layer.cornerRadius = 10
        text.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        text.autocorrectionType = .no
        text.autocapitalizationType = .none
        text.delegate = self
        variables.font = .preferredFont(forTextStyle: .footnote)
        variables.textColor = .secondaryLabel
        variables.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [scroller, text, variables])
        stack.axis = .vertical
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let guide = view.layoutMarginsGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 8),
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            scroller.heightAnchor.constraint(equalTo: picker.heightAnchor),
            picker.topAnchor.constraint(equalTo: scroller.contentLayoutGuide.topAnchor),
            picker.bottomAnchor.constraint(equalTo: scroller.contentLayoutGuide.bottomAnchor),
            picker.leadingAnchor.constraint(equalTo: scroller.contentLayoutGuide.leadingAnchor),
            picker.trailingAnchor.constraint(equalTo: scroller.contentLayoutGuide.trailingAnchor),
            picker.widthAnchor.constraint(greaterThanOrEqualTo: scroller.frameLayoutGuide.widthAnchor),
        ])
        restore = UIBarButtonItem(title: L("Restore Default"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            Assistant.resetPrompt(purpose)
            choose()
        })
        let tryIt = UIBarButtonItem(title: L("Try"), primaryAction: UIAction { [weak self] _ in self?.tryPrompt() })
        navigationItem.rightBarButtonItems = [tryIt, restore]
        choose()
    }

    private func choose() {
        purpose = purposes[max(0, picker.selectedSegmentIndex)]
        text.text = Assistant.userPrompt(purpose)
        variables.text = L("Variables: %@", purpose.variables.map { "{{\($0)}}" }.joined(separator: " "))
        restore.isEnabled = Assistant.isCustomized(purpose)
    }

    func textViewDidChange(_ textView: UITextView) {
        Assistant.savePrompt(purpose, textView.text)
        restore.isEnabled = Assistant.isCustomized(purpose)
    }

    /// 見本の値で送ってみる（macOS の Try）。結果は窓に流して見せる。
    private func tryPrompt() {
        let purpose = purpose, repository = repository
        let chat = AssistantViewController(title: purpose.title, purpose: purpose, repository: repository) { _, session, conversation, onText in
            try await Assistant.run(purpose, variables: purpose.sampleVariables, conversation: conversation, useCache: false,
                                    session: session, repository: repository, usesRepositoryPrompt: false, onText: onText)
        }
        AssistantDock.presentAlone(chat, from: self)
        chat.start()
    }
}
