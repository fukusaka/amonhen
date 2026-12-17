import AmonhenKit
import UIKit

/// コンフリクトのあるファイル 1 つを解決するエディタ（macOS の `MergeEditorViewController` に当たる）。Current（git の
/// ours）・編集できる Result・Incoming（theirs）と、diff3 なら Base。左右は、すべてのコンフリクトをその側にした内容。
/// 広い画面（iPad）では列を並べ、狭い画面（iPhone）では上の切り替えで 1 列ずつ見る。
///
/// Result はファイルの中身そのもの（マーカーつき）で、手でも直せる。下の帯で前後のコンフリクトへ移り、そのコンフリクトを
/// 片側・両方・Base で解く。✨ は決まった規則で解けるものをまとめて解く（規則の計算はコアの `magicMerge`）。解くたびに
/// 1 つの Undo になる。開いたときに、間違えようのない規則だけを当てる（Settings の This App で切れる。macOS と同じ）。
final class MergeEditorViewController: UIViewController, UITextViewDelegate {
    let path: String
    private let repository: Repository
    /// 保存して解決済みにした・ファイルを片側にした（Working Copy を読み直す）。
    var onResolved: (() -> Void)?

    private var sides: MergeSides?
    private let current = MergeEditorViewController.textView(editable: false)
    private let incoming = MergeEditorViewController.textView(editable: false)
    private let base = MergeEditorViewController.textView(editable: false)
    private let result = MergeEditorViewController.textView(editable: true)
    private var panes: [(title: String, column: UITextView)] = []
    private let columns = UIStackView()
    private let picker = UISegmentedControl()
    private let pickerRow = UIView()
    private let position = UILabel()
    private let note = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private var showsBase = false
    /// ファイルに書いてある中身（変えたかどうかを比べる）。
    private var saved = ""
    /// 最初にあったコンフリクトの両側の中身（添字が左右の欄の `regions` の添字）。
    private var originals: [(current: String, incoming: String)] = []
    /// 選んでいるコンフリクト（Result に残っているものの番号）。
    private var selected = 0
    private var busy = false {
        didSet {
            busy ? spinner.startAnimating() : spinner.stopAnimating()
            updateBar()
        }
    }

    init(path: String, repository: Repository) {
        self.path = path
        self.repository = repository
        super.init(nibName: nil, bundle: nil)
        title = (path as NSString).lastPathComponent
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// 開いたときに Magic Merge の安全な規則を当てるか（Settings の This App。macOS の Settings > Diff & Merge と同じ）。
    static let autoMagicKey = "autoMagicMerge"
    static var autoMagicMerge: Bool { UserDefaults.standard.object(forKey: autoMagicKey) as? Bool ?? true }

    private static func textView(editable: Bool) -> UITextView {
        let view = UITextView()
        view.isEditable = editable
        view.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
        view.adjustsFontForContentSizeCategory = true
        view.autocorrectionType = .no
        view.autocapitalizationType = .none
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.spellCheckingType = .no
        view.alwaysBounceVertical = true
        view.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        return view
    }

    /// 欄ごとの横にスクロールする入れ物（Wrap Long Lines を切ったとき）。
    private lazy var hosts: [UITextView: SideScroll] = Dictionary(uniqueKeysWithValues: [current, incoming, base, result].map { ($0, SideScroll($0)) })

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyWraps()
        wrapObserver = wrapObserver ?? NotificationCenter.default.addObserver(forName: DiffWrap.changed, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                self?.applyWraps()
                self?.updateBar()
            }
        }
    }

    private var wrapObserver: NSObjectProtocol?

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        // 別の窓に移ったら、メニューから Open in New Window を外す。
        updateBar()
    }

    private func applyWraps() {
        for host in hosts.values where host.wraps != DiffWrap.on { host.wraps = DiffWrap.on }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: L("Close"), style: .plain, target: self, action: #selector(closeTapped))
        result.delegate = self
        columns.axis = .horizontal
        columns.distribution = .fillEqually
        columns.spacing = 1
        columns.backgroundColor = .separator
        picker.addTarget(self, action: #selector(pickerChanged), for: .valueChanged)
        position.font = .preferredFont(forTextStyle: .footnote)
        position.adjustsFontForContentSizeCategory = true
        note.font = .preferredFont(forTextStyle: .caption1)
        note.textColor = .secondaryLabel
        note.numberOfLines = 2
        note.adjustsFontForContentSizeCategory = true
        let line = UIStackView(arrangedSubviews: [position, spinner, note])
        line.spacing = 8
        line.alignment = .firstBaseline
        position.setContentHuggingPriority(.required, for: .horizontal)
        position.setContentCompressionResistancePriority(.required, for: .horizontal)
        line.isLayoutMarginsRelativeArrangement = true
        line.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12)
        pickerRow.addSubview(picker)
        picker.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: pickerRow.topAnchor),
            picker.bottomAnchor.constraint(equalTo: pickerRow.bottomAnchor),
            picker.leadingAnchor.constraint(equalTo: pickerRow.leadingAnchor, constant: 12),
            picker.trailingAnchor.constraint(equalTo: pickerRow.trailingAnchor, constant: -12),
        ])
        let stack = UIStackView(arrangedSubviews: [pickerRow, line, columns])
        stack.axis = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 6),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
        ])
        stack.alignment = .fill
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .zero
        navigationController?.isToolbarHidden = false
        registerForTraitChanges([UITraitHorizontalSizeClass.self]) { (self: Self, _) in self.layoutPanes() }
        load()
    }

    // MARK: - 読み込み

    private func load() {
        busy = true
        let path = path
        DispatchQueue.global(qos: .userInitiated).async { [repository] in
            let read = Result { try repository.info(["op": "mergeSides", "path": path], as: MergeSides.self) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                busy = false
                switch read {
                case let .success(sides): show(sides)
                case let .failure(error): showUnreadable("\(error)")
                }
            }
        }
    }

    private func show(_ sides: MergeSides) {
        self.sides = sides
        saved = sides.result
        result.text = sides.result
        result.undoManager?.removeAllActions()
        let fill = { (view: UITextView, side: MergeSides.Side?) in view.text = side?.text ?? "" }
        fill(current, sides.current)
        fill(incoming, sides.incoming)
        fill(base, sides.base)
        originals = Self.regionTexts(sides.current).enumerated().map { i, text in
            (text, Self.regionTexts(sides.incoming)[safe: i] ?? "")
        }
        layoutPanes()
        selected = 0
        refresh(scroll: true)
        if sides.rerere {
            note.text = "git rerere put in an earlier resolution of this conflict. Check it, then Mark Resolved."
        } else if sides.markers == 0 {
            note.text = "No conflict markers are left in the file."
        }
        if sides.markers > 0, Self.autoMagicMerge { magicMerge(safe: true) }
    }

    /// UTF-8 でないなど、編集できないファイル: 理由と、片側のファイルにする道。
    private func showUnreadable(_ reason: String) {
        let label = UILabel()
        label.text = reason
        label.numberOfLines = 0
        label.textAlignment = .center
        label.textColor = .secondaryLabel
        var config = UIButton.Configuration.bordered()
        config.title = L("Take Current File")
        let ours = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.takeSide(ours: true) })
        config.title = L("Take Incoming File")
        let theirs = UIButton(configuration: config, primaryAction: UIAction { [weak self] _ in self?.takeSide(ours: false) })
        let stack = UIStackView(arrangedSubviews: [label, ours, theirs])
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.subviews.forEach { $0.isHidden = true }
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
        ])
        navigationController?.isToolbarHidden = true
    }

    /// 片側の、各コンフリクトの行の中身。
    private static func regionTexts(_ side: MergeSides.Side?) -> [String] {
        guard let side else { return [] }
        let lines = side.text.split(separator: "\n", omittingEmptySubsequences: false)
        return side.regions.map { r in
            guard r.count == 2, r[0] <= r[1], r[1] <= lines.count else { return "" }
            return lines[r[0] ..< r[1]].map { $0 + "\n" }.joined()
        }
    }

    // MARK: - 列

    /// 広ければ列を並べ、狭ければ選んだ 1 列だけ（上の切り替え）。
    private func layoutPanes() {
        guard let sides else { return }
        let name = { (label: MergeSides.Label?, fallback: String) in
            label.map { $0.name.isEmpty ? fallback : "\(fallback) · \($0.name)" } ?? fallback
        }
        panes = [(name(sides.labels?.current, L("Current")), current), (L("Result"), result), (name(sides.labels?.incoming, L("Incoming")), incoming)]
        if showsBase, sides.base != nil { panes.insert((L("Base"), base), at: 0) }
        let wide = traitCollection.horizontalSizeClass == .regular
        let chosen = picker.selectedSegmentIndex
        let resultIndex = panes.firstIndex { $0.column === result } ?? 0
        picker.removeAllSegments()
        for (i, pane) in panes.enumerated() {
            picker.insertSegment(withTitle: pane.title, at: i, animated: false)
        }
        columns.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if wide {
            pickerRow.isHidden = true
            panes.forEach { columns.addArrangedSubview(column($0.title, hosts[$0.column]!, role: role(of: $0.column))) }
        } else {
            pickerRow.isHidden = false
            picker.selectedSegmentIndex = chosen >= 0 && chosen < panes.count ? chosen : resultIndex
            columns.addArrangedSubview(hosts[panes[picker.selectedSegmentIndex].column]!)
        }
    }

    private func role(of view: UITextView) -> String? {
        switch view {
        case current: Self.role(sides?.labels?.current)
        case incoming: Self.role(sides?.labels?.incoming)
        case base: L("common ancestor")
        default: L("saved to the file")
        }
    }

    private static func role(_ label: MergeSides.Label?) -> String? {
        switch label?.role {
        case "currentBranch": L("current branch")
        case "onto": L("rebasing onto")
        case "mergedBranch": L("being merged in")
        case "replayedCommit": L("your commit being rebased")
        case "pickedCommit": L("commit being cherry-picked")
        case "revertedCommit": L("commit being reverted")
        case "patch": L("patch being applied")
        default: nil
        }
    }

    /// 見出しつきの列（広い画面）。
    private func column(_ title: String, _ text: UIView, role: String?) -> UIView {
        let heading = UILabel()
        heading.font = .preferredFont(forTextStyle: .caption1)
        heading.adjustsFontForContentSizeCategory = true
        let attributed = NSMutableAttributedString(string: title, attributes: [.font: UIFont.preferredFont(forTextStyle: .caption1).withTraits(.traitBold)])
        if let role { attributed.append(NSAttributedString(string: "  " + role, attributes: [.foregroundColor: UIColor.secondaryLabel])) }
        heading.attributedText = attributed
        heading.lineBreakMode = .byTruncatingTail
        let stack = UIStackView(arrangedSubviews: [heading, text])
        stack.axis = .vertical
        stack.spacing = 4
        stack.backgroundColor = .systemBackground
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = NSDirectionalEdgeInsets(top: 4, leading: 0, bottom: 0, trailing: 0)
        heading.setContentHuggingPriority(.required, for: .vertical)
        return stack
    }

    @objc private func pickerChanged() {
        columns.arrangedSubviews.forEach { $0.removeFromSuperview() }
        columns.addArrangedSubview(hosts[panes[picker.selectedSegmentIndex].column]!)
        scrollToSelected()
    }

    // MARK: - コンフリクト

    /// Result に残っているコンフリクトのマーカーの塊。
    private struct Block {
        var range: NSRange
        var ours: String
        var theirs: String
        var markers: [NSRange]
    }

    private static func blocks(in text: String) -> [Block] {
        let string = text as NSString
        var out: [Block] = []
        var open: (start: Int, markers: [NSRange], ours: String, theirs: String, part: Int)?
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byLines, .substringNotRequired]) { _, line, enclosing, _ in
            let s = string.substring(with: line)
            let full = string.substring(with: enclosing)
            if s.hasPrefix("<<<<<<<") {
                open = (enclosing.location, [enclosing], "", "", 0)
            } else if var o = open {
                if s.hasPrefix("|||||||") {
                    o.part = 1
                    o.markers.append(enclosing)
                } else if s.hasPrefix("=======") {
                    o.part = 2
                    o.markers.append(enclosing)
                } else if s.hasPrefix(">>>>>>>"), o.part == 2 {
                    o.markers.append(enclosing)
                    out.append(Block(range: NSRange(location: o.start, length: NSMaxRange(enclosing) - o.start),
                                     ours: o.ours, theirs: o.theirs, markers: o.markers))
                    open = nil
                    return
                } else if o.part == 0 {
                    o.ours += full
                } else if o.part == 2 {
                    o.theirs += full
                }
                open = o
            }
        }
        return out
    }

    /// Result の色と、下の帯を合わせる。
    private func refresh(scroll: Bool = false) {
        let blocks = Self.blocks(in: result.text)
        if selected >= blocks.count { selected = max(0, blocks.count - 1) }
        highlightResult(blocks)
        let matched = blocks.indices.contains(selected) ? originalIndex(of: blocks[selected]) : nil
        let resolved = Set(originals.indices).subtracting(blocks.compactMap(originalIndex))
        highlight(current, regions: sides?.current?.regions ?? [], color: .systemBlue, selected: matched, resolved: resolved)
        highlight(incoming, regions: sides?.incoming?.regions ?? [], color: .systemGreen, selected: matched, resolved: resolved)
        highlight(base, regions: sides?.base?.regions ?? [], color: .systemGray, selected: matched, resolved: resolved)
        updateBar()
        if scroll { scrollToSelected() }
    }

    private func originalIndex(of block: Block) -> Int? {
        originals.firstIndex { $0.current == block.ours && $0.incoming == block.theirs }
    }

    private func highlightResult(_ blocks: [Block]) {
        let storage = result.textStorage
        let all = NSRange(location: 0, length: storage.length)
        storage.beginEditing()
        storage.removeAttribute(.backgroundColor, range: all)
        storage.addAttribute(.foregroundColor, value: UIColor.label, range: all)
        for (i, block) in blocks.enumerated() {
            storage.addAttribute(.backgroundColor, value: UIColor.systemOrange.withAlphaComponent(i == selected ? 0.25 : 0.1), range: block.range)
            block.markers.forEach { storage.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: $0) }
        }
        storage.endEditing()
        result.typingAttributes = [.font: result.font as Any, .foregroundColor: UIColor.label]
    }

    private func highlight(_ view: UITextView, regions: [[Int]], color: UIColor, selected: Int?, resolved: Set<Int>) {
        let storage = view.textStorage
        let string = storage.string as NSString
        storage.beginEditing()
        storage.setAttributes([.font: view.font as Any, .foregroundColor: UIColor.label], range: NSRange(location: 0, length: storage.length))
        let lines = Self.lineRanges(string)
        for (i, r) in regions.enumerated() where r.count == 2 && r[0] < r[1] && r[1] <= lines.count {
            let range = NSRange(location: lines[r[0]].location, length: NSMaxRange(lines[r[1] - 1]) - lines[r[0]].location)
            let alpha: CGFloat = resolved.contains(i) ? 0.06 : i == selected ? 0.3 : 0.14
            storage.addAttribute(.backgroundColor, value: color.withAlphaComponent(alpha), range: range)
            if resolved.contains(i) { storage.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: range) }
        }
        storage.endEditing()
    }

    private static func lineRanges(_ string: NSString) -> [NSRange] {
        var out: [NSRange] = []
        string.enumerateSubstrings(in: NSRange(location: 0, length: string.length), options: [.byLines, .substringNotRequired]) { _, _, enclosing, _ in
            out.append(enclosing)
        }
        return out
    }

    private func scrollToSelected() {
        let blocks = Self.blocks(in: result.text)
        guard blocks.indices.contains(selected) else { return }
        scroll(result, to: blocks[selected].range)
        guard let i = originalIndex(of: blocks[selected]) else { return }
        for (view, side) in [(current, sides?.current), (incoming, sides?.incoming), (base, sides?.base)] {
            guard let r = side?.regions[safe: i], r.count == 2 else { continue }
            let lines = Self.lineRanges(view.text as NSString)
            guard let first = lines[safe: min(r[0], max(0, lines.count - 1))] else { continue }
            scroll(view, to: first)
        }
    }

    private func scroll(_ view: UITextView, to range: NSRange) {
        view.layoutManager.ensureLayout(for: view.textContainer)
        let glyphs = view.layoutManager.glyphRange(forCharacterRange: NSRange(location: range.location, length: 0), actualCharacterRange: nil)
        var rect = view.layoutManager.boundingRect(forGlyphRange: glyphs, in: view.textContainer)
        rect.origin.y += view.textContainerInset.top
        let top = max(0, min(rect.minY - 40, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom))
        view.setContentOffset(CGPoint(x: 0, y: max(-view.adjustedContentInset.top, top)), animated: false)
    }

    // MARK: - 下の帯

    private func updateBar() {
        let blocks = Self.blocks(in: result.text)
        let count = blocks.count
        position.text = count == 0 ? (originals.isEmpty ? L("No conflicts") : L("✓ All resolved")) : "\(selected + 1) of \(count)"
        let enabled = !busy && sides != nil
        let previous = UIBarButtonItem(image: UIImage(systemName: "chevron.up"), primaryAction: UIAction { [weak self] _ in self?.step(-1) })
        previous.accessibilityLabel = L("Previous Conflict")
        previous.isEnabled = enabled && count > 1
        let next = UIBarButtonItem(image: UIImage(systemName: "chevron.down"), primaryAction: UIAction { [weak self] _ in self?.step(1) })
        next.accessibilityLabel = L("Next Conflict")
        next.isEnabled = enabled && count > 1
        let side = { (label: MergeSides.Label?, fallback: String) in label.map { $0.name.isEmpty ? fallback : "\(fallback) (\($0.name))" } ?? fallback }
        var choices: [UIMenuElement] = [
            UIAction(title: "Take " + side(sides?.labels?.current, L("Current"))) { [weak self] _ in self?.resolve("ours") },
            UIAction(title: "Take " + side(sides?.labels?.incoming, L("Incoming"))) { [weak self] _ in self?.resolve("theirs") },
            UIAction(title: "Take Both (Current, Then Incoming)") { [weak self] _ in self?.resolve("both") },
        ]
        if sides?.base != nil { choices.append(UIAction(title: L("Use Base")) { [weak self] _ in self?.resolve("base") }) }
        choices.append(UIMenu(options: .displayInline, children: [
            UIAction(title: "Magic Merge This Conflict", image: UIImage(systemName: "sparkles")) { [weak self] _ in self?.magicMerge(safe: false, one: true) },
        ]))
        // AI で解消・解説（macOS の … の Resolve with AI・Explain with AI。選んだコンフリクトについて）。
        if AssistSettings.assistant != .none {
            choices.append(UIMenu(options: .displayInline, children: [
                UIAction(title: L("Resolve with AI"), image: UIImage(systemName: "wand.and.sparkles")) { [weak self] _ in self?.aiResolve() },
                UIAction(title: L("Explain with AI"), image: UIImage(systemName: "text.bubble")) { [weak self] _ in self?.aiExplain() },
            ]))
        }
        let take = UIBarButtonItem(title: "Resolve", menu: UIMenu(title: "This Conflict", children: choices))
        take.isEnabled = enabled && count > 0
        let magic = UIBarButtonItem(image: UIImage(systemName: "sparkles"), primaryAction: UIAction { [weak self] _ in self?.magicMerge(safe: false) })
        magic.accessibilityLabel = "Magic Merge"
        magic.isEnabled = enabled && count > 0
        // Redo は Undo の長押し（帯に収まるように。3 本指のジェスチャーでもできる）。
        let canRedo = enabled && result.undoManager?.canRedo == true
        let undo = UIBarButtonItem(title: nil, image: UIImage(systemName: "arrow.uturn.backward"), primaryAction: UIAction { [weak self] _ in
            self?.result.undoManager?.undo()
            self?.refresh(scroll: true)
        }, menu: UIMenu(children: [UIAction(title: L("Redo"), image: UIImage(systemName: "arrow.uturn.forward"),
                                             attributes: canRedo ? [] : .disabled) { [weak self] _ in
            self?.result.undoManager?.redo()
            self?.refresh(scroll: true)
        }]))
        undo.accessibilityLabel = L("Undo")
        undo.isEnabled = enabled && (result.undoManager?.canUndo == true || canRedo)
        toolbarItems = [previous, next, .flexibleSpace(), magic, take, .flexibleSpace(), undo]

        let resolveButton = UIBarButtonItem(title: L("Mark Resolved"), primaryAction: UIAction { [weak self] _ in self?.markResolved() })
        resolveButton.style = .done
        resolveButton.isEnabled = enabled
        var more: [UIMenuElement] = [
            UIAction(title: L("Save"), image: UIImage(systemName: "square.and.arrow.down"),
                     attributes: changed ? [] : .disabled) { [weak self] _ in self?.save(stage: false) },
        ]
        if sides?.base != nil {
            more.append(UIAction(title: L("Show Base Column"), state: showsBase ? .on : .off) { [weak self] _ in
                guard let self else { return }
                showsBase.toggle()
                picker.selectedSegmentIndex = UISegmentedControl.noSegment
                layoutPanes()
                refresh(scroll: true)
            })
        }
        more.append(UIAction(title: L("Wrap Long Lines"), image: UIImage(systemName: "arrow.turn.down.left"),
                             state: DiffWrap.on ? .on : .off) { [weak self] _ in
            DiffWrap.on.toggle()
            self?.applyWraps()
            self?.updateBar()
        })
        more.append(UIMenu(options: .displayInline, children: [
            UIAction(title: L("Take Current File")) { [weak self] _ in self?.confirmTakeSide(ours: true) },
            UIAction(title: L("Take Incoming File")) { [weak self] _ in self?.confirmTakeSide(ours: false) },
        ]))
        if sides?.rerere == true {
            more.append(UIAction(title: L("Forget This Resolution"), subtitle: "Brings the conflict back (git rerere forget)",
                                 image: UIImage(systemName: "clock.arrow.circlepath")) { [weak self] _ in self?.forgetResolution() })
        }
        more.append(UIAction(title: L("Copy Path"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            UIPasteboard.general.string = self?.path
        })
        // iPad では、エディタを別の窓に出せる（macOS の Open in New Window）。
        if SceneDelegate.canOpenWindows, !inOwnWindow {
            more.append(UIAction(title: L("Open in New Window"), image: UIImage(systemName: "macwindow.badge.plus")) { [weak self] _ in
                self?.popOut()
            })
        }
        let moreButton = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu(children: more))
        moreButton.isEnabled = enabled
        navigationItem.rightBarButtonItems = [resolveButton, moreButton]
        isModalInPresentation = changed
    }

    private var changed: Bool { sides != nil && result.text != saved }

    private func step(_ by: Int) {
        let count = Self.blocks(in: result.text).count
        guard count > 0 else { return }
        selected = (selected + by + count) % count
        refresh(scroll: true)
    }

    func textViewDidChange(_ textView: UITextView) {
        hosts[textView]?.setNeedsLayout()
        // 書いている途中に色を塗り直すと入力の位置が揺れるので、印（マーカーの色・枠）は区切りで塗る。
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(refreshAfterTyping), object: nil)
        perform(#selector(refreshAfterTyping), with: nil, afterDelay: 0.3)
        updateBar()
    }

    @objc private func refreshAfterTyping() {
        guard result.markedTextRange == nil else { return }
        refresh()
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        // 書いている場所のコンフリクトを選ぶ。
        let caret = textView.selectedRange.location
        if let i = Self.blocks(in: textView.text).firstIndex(where: { NSLocationInRange(caret, $0.range) || NSMaxRange($0.range) == caret }), i != selected {
            selected = i
            refresh()
        }
    }

    // MARK: - 解く

    /// Result を `text` に替える。変わったところだけを置き換えるので、1 つの Undo になり、書いている場所も保てる。
    private func replaceResult(with text: String) {
        let old = result.text as NSString
        let new = text as NSString
        var prefix = 0
        let limit = min(old.length, new.length)
        while prefix < limit, old.character(at: prefix) == new.character(at: prefix) { prefix += 1 }
        var suffix = 0
        while suffix < limit - prefix, old.character(at: old.length - 1 - suffix) == new.character(at: new.length - 1 - suffix) { suffix += 1 }
        let range = NSRange(location: prefix, length: old.length - prefix - suffix)
        let replacement = new.substring(with: NSRange(location: prefix, length: new.length - prefix - suffix))
        guard range.length > 0 || !replacement.isEmpty,
              let start = result.position(from: result.beginningOfDocument, offset: range.location),
              let end = result.position(from: start, offset: range.length),
              let textRange = result.textRange(from: start, to: end) else { return }
        result.replace(textRange, withText: replacement)
        refresh(scroll: true)
    }

    private func resolve(_ choice: String) {
        let text = result.text ?? ""
        run(["op": "resolveText", "text": text, "index": selected, "choice": choice], failure: "Couldn’t Resolve the Conflict") { [weak self] answer in
            guard let self, let resolved = answer.text, result.text == text else { return }
            replaceResult(with: resolved)
            note.text = nil
        }
    }

    // MARK: - AI

    /// 選んだコンフリクトの両側と共通の祖先の中身。
    private func selectedConflictTexts() -> (ours: String, theirs: String, base: String)? {
        let blocks = Self.blocks(in: result.text)
        guard blocks.indices.contains(selected) else { return nil }
        let block = blocks[selected]
        let base = originalIndex(of: block).flatMap { Self.regionTexts(sides?.base)[safe: $0] } ?? ""
        return (block.ours, block.theirs, base)
    }

    private func aiExplain() {
        guard let texts = selectedConflictTexts() else { return }
        let path = path, repository = repository
        AssistantViewController.present(title: L("Conflict Explanation"), purpose: .explainConflict, repository: repository,
                                         from: self) { useCache, session, conversation, onText in
            try await Assistant.run(
                .explainConflict, variables: ["path": path, "ours": texts.ours, "theirs": texts.theirs, "base": texts.base],
                conversation: conversation, useCache: useCache, session: session, repository: repository, onText: onText)
        }
    }

    /// AI の解消の提案（`resolveConflict` の JSON）。
    private struct Proposal: Decodable { let text: String; let reason: String? }

    /// 返事から JSON を取り出して読む（コードの囲みや前後の文は除く）。
    private static func parseProposal(_ raw: String) -> Proposal? {
        guard let start = raw.firstIndex(of: "{"), let end = raw.lastIndex(of: "}") else { return nil }
        return try? JSONDecoder().decode(Proposal.self, from: Data(raw[start...end].utf8))
    }

    private func aiResolve() {
        guard let texts = selectedConflictTexts() else { return }
        let path = path, repository = repository
        /// 返事を読めたら、ここに入れる（「Result に入れる」で使う）。
        final class Box: @unchecked Sendable { var proposal: Proposal? }
        let box = Box()
        AssistantViewController.present(
            title: L("Conflict Resolution"), purpose: .resolveConflict, repository: repository, from: self,
            use: (L("Put in Result"), { [weak self] _ in
                guard let self, let proposal = box.proposal else { return }
                applyProposal(proposal.text, ours: texts.ours, theirs: texts.theirs)
            })
        ) { useCache, session, conversation, onText in
            let raw = try await Assistant.run(
                .resolveConflict, variables: ["path": path, "ours": texts.ours, "theirs": texts.theirs, "base": texts.base],
                conversation: conversation, useCache: useCache, session: session, repository: repository, onText: { _ in })
            guard let proposal = Self.parseProposal(raw) else {
                throw Assistant.Failure(description: L("Couldn’t read the reply (not JSON in the expected shape):") + "\n\n\(raw)")
            }
            let markers = ["<<<<<<<", "=======", ">>>>>>>", "|||||||"]
            if proposal.text.components(separatedBy: "\n").contains(where: { line in markers.contains { line.hasPrefix($0) } }) {
                throw Assistant.Failure(description: L("The suggestion still has conflict markers. Try again.") + "\n\n\(proposal.text)")
            }
            box.proposal = proposal
            let shown = L("Reason: %@", proposal.reason ?? L("(none)")) + "\n\n" + L("── Suggestion ──") + "\n\(proposal.text)"
            await onText(shown)
            return shown
        }
    }

    /// 提案で、そのコンフリクト（同じ両側の塊）を置き換える。Undo で戻せる。
    private func applyProposal(_ text: String, ours: String, theirs: String) {
        let blocks = Self.blocks(in: result.text)
        guard let block = blocks.first(where: { $0.ours == ours && $0.theirs == theirs }) else { return }
        let lines = text.isEmpty || text.hasSuffix("\n") ? text : text + "\n"
        replaceResult(with: (result.text as NSString).replacingCharacters(in: block.range, with: lines))
        note.text = L("Put in the AI’s suggestion.")
    }

    private struct Magic: Decodable { let text: String; let resolved: Int; let remaining: Int }

    private func magicMerge(safe: Bool, one: Bool = false) {
        let text = result.text ?? ""
        var command: [String: Any] = ["op": "magicMerge", "text": text, "safe": safe]
        if one { command["index"] = selected }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [repository] in
            let answer = Result { try repository.info(command, as: Magic.self) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                busy = false
                switch answer {
                case let .success(magic):
                    guard result.text == text else { return }
                    if magic.resolved > 0 { replaceResult(with: magic.text) }
                    note.text = switch (magic.resolved, safe, one) {
                    case (0, true, _): nil
                    case (0, _, true): "Magic Merge can’t resolve this conflict."
                    case (0, _, _): "Magic Merge found nothing it can resolve."
                    case (let n, true, _): L("Magic Merge resolved %ld of the conflicts when the file opened (Undo brings them back).", Int(n))
                    case (let n, _, _): L("Magic Merge resolved %ld; %ld left.", Int(n), Int(magic.remaining))
                    }
                case let .failure(error):
                    if !safe { alert("Couldn’t Magic Merge", "\(error)") }
                }
            }
        }
    }

    // MARK: - 保存

    private func markResolved() {
        let left = Self.blocks(in: result.text).count
        guard left > 0 else { return save(stage: true) }
        let ask = UIAlertController(title: "Mark as resolved with \(left) \(left == 1 ? "conflict" : "conflicts") left?",
                                    message: L("The conflict markers stay in the file."), preferredStyle: .alert)
        ask.addAction(UIAlertAction(title: L("Mark Resolved"), style: .destructive) { [weak self] _ in self?.save(stage: true) })
        ask.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        present(ask, animated: true)
    }

    private func save(stage: Bool) {
        let text = result.text ?? ""
        run(["op": "saveMerge", "path": path, "text": text, "stage": stage], failure: "Couldn’t Save") { [weak self] _ in
            guard let self else { return }
            saved = text
            if stage {
                onResolved?()
                close()
            } else {
                note.text = "Saved. The file still has to be marked resolved."
                updateBar()
            }
        }
    }

    private func confirmTakeSide(ours: Bool) {
        let name = ours ? L("Current") : L("Incoming")
        let ask = UIAlertController(title: L("Take the whole %@ file?", name),
                                    message: L("%@ becomes the %@ side and is marked resolved.", path, name) + (changed ? sentenceGap + L("Your changes to Result are lost.") : ""),
                                    preferredStyle: .alert)
        ask.addAction(UIAlertAction(title: L("Take %@", name), style: .destructive) { [weak self] _ in self?.takeSide(ours: ours) })
        ask.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        present(ask, animated: true)
    }

    private func takeSide(ours: Bool) {
        run(["op": "takeSide", "path": path, "ours": ours], failure: "Couldn’t Take the Side") { [weak self] _ in
            self?.onResolved?()
            self?.close()
        }
    }

    private func forgetResolution() {
        run(["op": "forgetResolution", "path": path], failure: "Couldn’t Forget the Resolution") { [weak self] _ in
            self?.onResolved?()
            self?.note.text = nil
            self?.load()
        }
    }

    /// 別の窓に出したエディタか（窓の根にいる）。
    private var inOwnWindow: Bool {
        navigationController?.presentingViewController == nil && view.window?.rootViewController === navigationController
    }

    /// エディタを閉じる。別の窓に出したものは、その窓ごと閉じる。
    private func close() {
        if inOwnWindow, let session = view.window?.windowScene?.session {
            UIApplication.shared.requestSceneSessionDestruction(session, options: nil)
        } else {
            dismiss(animated: true)
        }
    }

    /// 重ねていたエディタを、編集の途中のまま新しい窓に移す。
    private func popOut() {
        guard let navigation = navigationController else { return }
        let toolbarHidden = navigation.isToolbarHidden
        navigation.dismiss(animated: true) {
            navigation.setViewControllers([], animated: false)
            SceneDelegate.openInNewWindow(editor: self, toolbarHidden: toolbarHidden)
        }
    }

    @objc private func closeTapped() {
        guard changed else { return close() }
        let ask = UIAlertController(title: L("Close without saving?"), message: L("Your changes to Result are lost."), preferredStyle: .alert)
        ask.addAction(UIAlertAction(title: L("Close"), style: .destructive) { [weak self] _ in self?.close() })
        ask.addAction(UIAlertAction(title: L("Cancel"), style: .cancel))
        present(ask, animated: true)
    }

    // MARK: - 実行

    private func run(_ command: [String: Any], failure: String, then: @escaping (CommandResult) -> Void) {
        guard let json = try? Repository.json(command) else { return }
        busy = true
        DispatchQueue.global(qos: .userInitiated).async { [repository] in
            let answer = Result { try repository.run(json: json) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                busy = false
                switch answer {
                case let .success(value): then(value)
                case let .failure(error): alert(failure, "\(error)")
                }
            }
        }
    }

    private func alert(_ title: String, _ message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        present(alert, animated: true)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

private extension UIFont {
    func withTraits(_ traits: UIFontDescriptor.SymbolicTraits) -> UIFont {
        fontDescriptor.withSymbolicTraits(traits).map { UIFont(descriptor: $0, size: 0) } ?? self
    }
}


/// 欄（UITextView）を横にスクロールさせる入れ物。UITextView は自分の幅で折り返すので、折り返さないときは
/// 欄の幅をいちばん長い行に合わせ、この入れ物で横に動かす（縦は欄がスクロールする）。
private final class SideScroll: UIScrollView {
    let text: UITextView
    var wraps = DiffWrap.on {
        didSet {
            contentOffset.x = 0
            setNeedsLayout()
        }
    }
    /// 測った行の幅（中身の長さが変わったら測り直す）。
    private var measured: (length: Int, width: CGFloat)?

    init(_ text: UITextView) {
        self.text = text
        super.init(frame: .zero)
        isDirectionalLockEnabled = true
        showsVerticalScrollIndicator = false
        alwaysBounceVertical = false
        addSubview(text)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = wraps ? bounds.width : max(bounds.width, lineWidth())
        let frame = CGRect(x: 0, y: 0, width: width, height: bounds.height)
        if text.frame != frame { text.frame = frame }
        if contentSize != frame.size { contentSize = frame.size }
    }

    /// いちばん長い行の幅（文字の数の多い行から 20 行を測る）。
    private func lineWidth() -> CGFloat {
        let string = text.text ?? ""
        let length = (string as NSString).length
        if let measured, measured.length == length { return measured.width }
        let font = text.font ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
        let longest = string.split(separator: "\n", omittingEmptySubsequences: false)
            .sorted { $0.utf16.count > $1.utf16.count }.prefix(20)
        let widest = longest.map { (String($0) as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        let width = ceil(widest) + text.textContainerInset.left + text.textContainerInset.right
            + text.textContainer.lineFragmentPadding * 2 + 8
        measured = (length, width)
        return width
    }
}
