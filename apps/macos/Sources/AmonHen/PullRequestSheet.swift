import AmonhenKit
import AppKit

/// Create Pull Request… のシートを開く前に読んでおくもの。
struct PullRequestForm {
    let repository: Repository
    /// 下書きの鍵（作業ツリーの場所。SSH 先はリポジトリの場所）。
    let repositoryKey: String
    let workdir: String?
    let branch: String
    /// ブランチの先のコミット（40 桁）。
    let tip: String
    /// 出す先のリポジトリ（`owner/name`）。
    let target: String
    /// 選べる base（出す先のリポジトリのブランチ。既定のブランチが先頭）。
    let bases: [String]
    let defaultBase: String
    /// 開いたときの base（このブランチを積んだ先。なければ既定のブランチ）。
    let base: String
    /// 出す先のリポジトリを指すリモートの名前（base と比べるのは `<remote>/<base>`）。なければ、入るコミットは
    /// 調べられない。
    let baseRemote: String?
    /// リポジトリの雛形と、その中身。
    let templates: [(template: PullRequestTemplate, text: String)]
    /// 開いたときの base から入るコミットと、読んであるメッセージ（コミット ID → 全文）。
    let commits: CommitRange
    let messages: [String: String]
    /// 最近マージしたプルリクエスト（AI に書き方の手本として渡す。✨ を押したときに読む）。
    let recentPullRequests: @Sendable () async -> String
}

extension PullRequestForm {
    /// base の候補・積んだ先・雛形・入るコミット。
    struct Prepared: Sendable {
        var bases: [String] = []
        var base = ""
        var templates: [(template: PullRequestTemplate, text: String)] = []
        var commits = CommitRange.empty
        var messages: [String: String] = [:]
    }

    /// シートを開く前に読む。`baseRemote` は出す先のリポジトリを指すリモート（なければ nil。そのときの base の候補は
    /// `otherBases`）、`headRemote` はブランチを送るリモート。裏のスレッドで呼ぶ。
    ///
    /// 開いたときの base は、このブランチを積んだ先: 出す先のリポジトリのブランチのうち、このブランチの祖先で
    /// いちばん近いもの。既定のブランチにないコミットを新しい順にたどり、ほかのブランチの先に最初に当たった所。
    /// なければ既定のブランチ。
    nonisolated static func prepare(
        repository: Repository, refs: Refs?, baseRemote: String?, headRemote: String, isFork: Bool, branch: String,
        tip: String, defaultBase: String, otherBases: [String]
    ) -> Prepared {
        var out = Prepared()
        /// `remote` のブランチ（名前 → 指すコミット）。
        func branches(of remote: String) -> [(name: String, target: Data?)] {
            let prefix = remote + "/"
            return (refs?.items ?? []).filter { $0.kind == .remote && $0.name.hasPrefix(prefix) && !$0.name.hasSuffix("/HEAD") }
                .map { (String($0.name.dropFirst(prefix.count)), $0.target) }
        }
        func hex(_ id: Data) -> String { id.map { String(format: "%02x", $0) }.joined() }
        let there = baseRemote.map(branches(of:)) ?? []
        // 自分自身へは出せない（fork からなら、同じ名前の元のブランチへ出せる）。
        let names = (baseRemote == nil ? otherBases : there.map(\.name)).filter { isFork || $0 != branch }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        out.bases = [defaultBase] + names.filter { $0 != defaultBase }
        out.base = defaultBase
        // 既定のブランチからの範囲。積んだ先がなければ、そのままシートのコミットの一覧になる（読み直さない）。
        var fromDefault: CommitRange?
        if let baseRemote,
           let ahead = try? repository.info(
               ["op": "between", "base": "\(baseRemote)/\(defaultBase)", "tip": tip, "limit": 500], as: CommitRange.self) {
            var tips: [String: [String]] = [:]
            for (name, target) in there where name != defaultBase && (isFork || name != branch) {
                if let target { tips[hex(target), default: []].append(name) }
            }
            // ブランチの先そのものを指すものは積んだ先ではない（入るコミットがなくなる）。
            let own = tip.count == 40 ? tip : ahead.commits.first?.oid
            fromDefault = ahead
            if let found = ahead.commits.lazy.filter({ $0.oid != own }).compactMap({ tips[$0.oid]?.sorted().first }).first {
                out.base = found
            }
        }
        // 雛形は、出す先のリポジトリの既定のブランチにあるもの（GitHub と同じ）。
        let sources = [baseRemote, headRemote].compactMap { $0 }.map { "\($0)/\(defaultBase)" }
        let source = sources.lazy.compactMap { name in refs?.items.first { $0.kind == .remote && $0.name == name }?.target }.first
            ?? refs?.items.first { $0.kind == .local && $0.name == defaultBase }?.target
        if let commit = source.map(hex) {
            var blobs: [String: String] = [:]
            let found = PullRequestTemplates.find { dir in
                let entries = ((try? repository.treeEntries(commit: commit, path: dir)) ?? [])
                    .filter { ["folder", "file", "executable"].contains($0.kind) }
                for entry in entries where !entry.isFolder { blobs[dir.isEmpty ? entry.name : "\(dir)/\(entry.name)"] = entry.oid }
                return entries.map { ($0.name, $0.isFolder) }
            }
            for template in found {
                // 手元にない中身（partial clone）は取りに行かない。大きすぎるもの・文字でないものは雛形にしない。
                guard let oid = blobs[template.path], let data = repository.blob(oid: oid), data.count <= 200_000,
                      let text = String(data: data, encoding: .utf8) else { continue }
                out.templates.append((template, text))
            }
        }
        let read = PullRequestSheet.commits(
            in: repository, base: baseRemote.map { "\($0)/\(out.base)" }, tip: tip,
            known: out.base == defaultBase ? fromDefault : nil)
        out.commits = read.range
        out.messages = read.messages
        return out
    }
}

/// Create Pull Request… のシート（ウィンドウに付く。大きさは変えられる）。左にプルリクエストに入るコミット（選ぶと
/// メッセージの全文）、右にタイトル・base・テンプレート・本文（Write と Preview）。タイトルと本文は、開いたときに
/// コミットとテンプレートから作る。✨ を押すと、AI がコミットと差分から書いて欄に直接入れる（Working Copy と同じ）。
/// 打ったものはブランチごとの下書きに残る（キャンセルしても、作るのに失敗しても消えない）。⌘↩ で作る、Esc でキャンセル。
final class PullRequestSheet: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSWindowDelegate {
    struct Answer {
        let title: String
        let body: String
        let base: String
        let draft: Bool
    }

    private let form: PullRequestForm
    private let drafts: PullRequestDrafts
    private let window: NSWindow

    // 今の状態
    private var base: String
    private var range: CommitRange
    private var messages: [String: String]
    private var template: PullRequestTemplate?
    /// 今の base とテンプレートから作った初期値（欄がこのままなら、まだ手を入れていない）。
    private var initial: (title: String, body: String) = ("", "")
    /// base を替えたときの読み直しの番号（古い答えを捨てる）。
    private var generation = 0
    private var restoredDraft = false

    // 右: 入力
    private let titleField = NSTextField()
    private let titleCount = NSTextField(labelWithString: "")
    private let suggestButton = NSButton(title: "", target: nil, action: nil)
    private let baseButton = NSButton(title: "", target: nil, action: nil)
    private let templateLabel = NSTextField(labelWithString: L("Template"))
    private let templatePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let modeControl = NSSegmentedControl(labels: [L("Write"), L("Preview")], trackingMode: .selectOne, target: nil, action: nil)
    private let draftNote = NSTextField(labelWithString: L("Your draft was restored."))
    private let startOverButton = NSButton(title: L("Start Over"), target: nil, action: nil)
    private let editor = PlaceholderTextView()
    private let editorScroll = NSScrollView()
    private let bodyBox = NSBox()
    private var preview: NSView?

    // 左: コミット
    private let commitsLabel = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let messageView = NSTextView()

    // 下: ボタン
    private let draftCheck = NSButton(checkboxWithTitle: L("Create as Draft"), target: nil, action: nil)
    private let createButton = NSButton(title: L("Create"), target: nil, action: nil)

    private let picker = BranchPickerPopover()
    private let split = NSSplitView()
    private let commitsSplit = NSSplitView()
    /// 最初に出すときに、大きさと分割の位置を決めた。
    private var sized = false
    private var suggestTask: Task<Void, Never>?
    /// 提案を入れる前の文（止めた・失敗した・シートを閉じたら、ここへ戻す）。
    private var beforeSuggestion: (title: String, body: String)?
    /// 提案の番号（閉じて止めた提案の後始末が、次の提案の欄を触らないように）。
    private var suggestID = 0
    /// 入れた提案（そのままもう一度押したら、別の提案を頼む）。
    private var lastSuggestion: String?

    init(form: PullRequestForm, drafts: PullRequestDrafts = PullRequestDrafts()) {
        self.form = form
        self.drafts = drafts
        base = form.base
        range = form.commits
        messages = form.messages
        template = PullRequestTemplates.initial(form.templates.map(\.template))
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 980, height: 640), styleMask: [.titled, .closable, .resizable],
            backing: .buffered, defer: false)
        window.minSize = NSSize(width: 760, height: 460)
        window.title = L("Create Pull Request")
        window.isReleasedWhenClosed = false
        super.init()
        window.delegate = self
        build()
        initial = computeInitial()
        if let draft = drafts.load(repository: form.repositoryKey, branch: form.branch), draft != initial {
            restoredDraft = true
            titleField.stringValue = draft.title
            editor.string = draft.body
            // 下書きはテンプレートを替えた後のものかもしれない。本文の終わりにある雛形を選んだことにする
            // （一覧の表示が本文と合い、次に替えるときもそこだけが入れ替わる）。
            if let index = PullRequestText.template(endingBody: draft.body, among: form.templates.map(\.text)),
               form.templates[index].template != template {
                template = form.templates[index].template
                initial = computeInitial()
                selectTemplateItem()
            }
        } else {
            titleField.stringValue = initial.title
            editor.string = initial.body
        }
        reloadCommits()
        updateButtons()
    }

    // MARK: - 組み立て

    private func build() {
        let heading = NSTextField(labelWithString: L("Create Pull Request"))
        heading.font = .boldSystemFont(ofSize: 15)
        let into = NSTextField(labelWithString: L("From %@ into %@", form.branch, form.target))
        into.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        into.textColor = .secondaryLabelColor
        into.lineBreakMode = .byTruncatingMiddle
        let top = NSStackView(views: [heading, into])
        top.orientation = .vertical
        top.alignment = .leading
        top.spacing = 4

        split.isVertical = true
        split.dividerStyle = .thin
        let left = buildCommits()
        let right = buildFields()
        split.addArrangedSubview(left)
        split.addArrangedSubview(right)
        split.setHoldingPriority(.defaultLow + 1, forSubviewAt: 0)
        left.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true
        right.widthAnchor.constraint(greaterThanOrEqualToConstant: 420).isActive = true

        let cancel = NSButton(title: L("Cancel"), target: self, action: #selector(cancelClicked))
        cancel.keyEquivalent = "\u{1b}"
        createButton.target = self
        createButton.action = #selector(createClicked)
        // 本文の欄の ↩ は改行なので、作るのは ⌘↩（Commit と同じ）。
        createButton.keyEquivalent = "\r"
        createButton.keyEquivalentModifierMask = .command
        createButton.bezelColor = .controlAccentColor
        let buttons = NSStackView(views: [draftCheck, NSView(), cancel, createButton])
        buttons.orientation = .horizontal
        buttons.distribution = .fill
        buttons.spacing = 12

        let content = NSView()
        for v in [top, split, buttons] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 16),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            top.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            split.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            split.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            split.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            split.bottomAnchor.constraint(equalTo: buttons.topAnchor, constant: -12),
            buttons.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            buttons.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            buttons.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
        top.setHuggingPriority(.required, for: .vertical)
        buttons.setHuggingPriority(.required, for: .vertical)
        window.contentView = content
        window.initialFirstResponder = titleField
    }

    /// 左: 入るコミットの一覧と、選んだコミットのメッセージ。
    private func buildCommits() -> NSView {
        commitsLabel.font = .boldSystemFont(ofSize: NSFont.smallSystemFontSize)
        commitsLabel.textColor = .secondaryLabelColor
        // 長い見出し（コミットが分からないわけ）は 2 行まで折り返す。列の幅は見出しに合わせて広げない。
        commitsLabel.lineBreakMode = .byWordWrapping
        commitsLabel.maximumNumberOfLines = 2
        commitsLabel.cell?.truncatesLastVisibleLine = true
        commitsLabel.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        table.addTableColumn(NSTableColumn(identifier: .init("commit")))
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 36
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel(L("Commits in this pull request"))
        let list = NSScrollView()
        list.documentView = table
        list.hasVerticalScroller = true
        list.borderType = .noBorder
        list.drawsBackground = false

        messageView.isEditable = false
        messageView.isRichText = false
        messageView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        messageView.textColor = .secondaryLabelColor
        messageView.drawsBackground = false
        messageView.textContainerInset = NSSize(width: 4, height: 6)
        messageView.autoresizingMask = [.width]
        messageView.setAccessibilityLabel(L("Message of the selected commit"))
        let messageScroll = NSScrollView()
        messageScroll.documentView = messageView
        messageScroll.hasVerticalScroller = true
        messageScroll.borderType = .noBorder
        messageScroll.drawsBackground = false

        let inner = commitsSplit
        inner.isVertical = false
        inner.dividerStyle = .thin
        inner.addArrangedSubview(list)
        inner.addArrangedSubview(messageScroll)
        inner.setHoldingPriority(.defaultLow + 1, forSubviewAt: 1)
        list.heightAnchor.constraint(greaterThanOrEqualToConstant: 80).isActive = true
        messageScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 60).isActive = true

        let view = NSView()
        for v in [commitsLabel, inner] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            commitsLabel.topAnchor.constraint(equalTo: view.topAnchor, constant: 2),
            commitsLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 4),
            commitsLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            inner.topAnchor.constraint(equalTo: commitsLabel.bottomAnchor, constant: 6),
            inner.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            inner.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        return view
    }

    /// 右: タイトル、base とテンプレート、本文。
    private func buildFields() -> NSView {
        titleField.placeholderString = L("Title")
        titleField.font = .systemFont(ofSize: 13)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.setAccessibilityLabel(L("Title"))
        // ↩ は本文へ（作るのは ⌘↩）。
        titleField.target = self
        titleField.action = #selector(titleEntered)
        NotificationCenter.default.addObserver(
            self, selector: #selector(fieldsChanged), name: NSControl.textDidChangeNotification, object: titleField)
        titleCount.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        titleCount.textColor = .tertiaryLabelColor
        titleCount.alignment = .right
        titleCount.toolTip = L("Length of the title (yellow over 50, orange over 72)")
        titleCount.setContentHuggingPriority(.required, for: .horizontal)
        titleCount.setContentCompressionResistancePriority(.required, for: .horizontal)
        suggestButton.bezelStyle = .accessoryBarAction
        suggestButton.isBordered = false
        suggestButton.imagePosition = .imageOnly
        suggestButton.target = self
        suggestButton.action = #selector(suggest)
        suggestButton.isHidden = !Assistant.isConfigured
        suggestButton.setContentHuggingPriority(.required, for: .horizontal)
        // タイトルの欄が残りの幅をすべて取る（提案のあいだ読み取り専用にしても、字の幅に縮まない）。
        titleField.setContentHuggingPriority(.init(1), for: .horizontal)
        titleField.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        let titleRow = NSStackView(views: [titleField, titleCount, suggestButton])
        titleRow.orientation = .horizontal
        titleRow.distribution = .fill
        titleRow.spacing = 6

        let baseLabel = NSTextField(labelWithString: "base")
        baseLabel.textColor = .secondaryLabelColor
        baseButton.bezelStyle = .rounded
        baseButton.imagePosition = .imageTrailing
        baseButton.image = AppIcons.image(symbol: "chevron.up.chevron.down", size: 11)
        baseButton.target = self
        baseButton.action = #selector(chooseBase)
        baseButton.toolTip = L("The branch this pull request merges into")
        baseButton.setAccessibilityLabel(L("Base branch"))
        baseButton.lineBreakMode = .byTruncatingMiddle
        baseButton.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        templateLabel.textColor = .secondaryLabelColor
        templatePopup.target = self
        templatePopup.action = #selector(templateChosen)
        templatePopup.setAccessibilityLabel(L("Template"))
        templatePopup.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        buildTemplateMenu()
        let hasTemplates = !form.templates.isEmpty
        templateLabel.isHidden = !hasTemplates
        templatePopup.isHidden = !hasTemplates
        let gap = NSView()
        gap.setContentHuggingPriority(.init(1), for: .horizontal)
        let baseRow = NSStackView(views: [baseLabel, baseButton, templateLabel, templatePopup, gap])
        baseRow.orientation = .horizontal
        baseRow.spacing = 6
        baseRow.setCustomSpacing(16, after: baseButton)

        modeControl.selectedSegment = 0
        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        modeControl.controlSize = .small
        draftNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        draftNote.textColor = .secondaryLabelColor
        startOverButton.controlSize = .small
        startOverButton.bezelStyle = .accessoryBarAction
        startOverButton.target = self
        startOverButton.action = #selector(startOver)
        startOverButton.toolTip = L("Replace the draft with the title and body made from the commits and the template")
        let modeGap = NSView()
        modeGap.setContentHuggingPriority(.init(1), for: .horizontal)
        let modeRow = NSStackView(views: [modeControl, modeGap, draftNote, startOverButton])
        modeRow.orientation = .horizontal
        modeRow.spacing = 6

        editor.isRichText = false
        editor.allowsUndo = true
        editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.delegate = self
        editor.textContainerInset = NSSize(width: 4, height: 4)
        editor.placeholder = L("Description (Markdown)")
        editor.guideColumn = 72
        editor.autoresizingMask = [.width]
        editor.isVerticallyResizable = true
        editor.setAccessibilityLabel(L("Body"))
        editorScroll.documentView = editor
        editorScroll.hasVerticalScroller = true
        editorScroll.borderType = .noBorder
        bodyBox.boxType = .custom
        bodyBox.titlePosition = .noTitle
        bodyBox.borderWidth = 1
        bodyBox.borderColor = .separatorColor
        bodyBox.cornerRadius = 5
        bodyBox.fillColor = .textBackgroundColor
        bodyBox.contentViewMargins = .zero
        bodyBox.contentView = editorScroll

        let view = NSView()
        for v in [titleRow, baseRow, modeRow, bodyBox] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(v)
        }
        NSLayoutConstraint.activate([
            titleRow.topAnchor.constraint(equalTo: view.topAnchor),
            titleRow.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 10),
            titleRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            baseRow.topAnchor.constraint(equalTo: titleRow.bottomAnchor, constant: 8),
            baseRow.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
            baseRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            modeRow.topAnchor.constraint(equalTo: baseRow.bottomAnchor, constant: 10),
            modeRow.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
            modeRow.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bodyBox.topAnchor.constraint(equalTo: modeRow.bottomAnchor, constant: 6),
            bodyBox.leadingAnchor.constraint(equalTo: titleRow.leadingAnchor),
            bodyBox.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bodyBox.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bodyBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 160),
        ])
        return view
    }

    /// テンプレートのメニュー: 「なし」と、持ち主（GitHub・GitLab …）ごとの雛形。
    private func buildTemplateMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(NSMenuItem(title: L("None"), action: nil, keyEquivalent: ""))
        for system in PullRequestTemplate.System.allCases {
            let items = form.templates.indices.filter { form.templates[$0].template.system == system }
            guard !items.isEmpty else { continue }
            menu.addItem(.separator())
            let header = NSMenuItem(title: system.title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for index in items {
                let item = NSMenuItem(title: form.templates[index].template.path, action: nil, keyEquivalent: "")
                item.representedObject = index
                item.indentationLevel = 1
                menu.addItem(item)
            }
        }
        templatePopup.menu = menu
        selectTemplateItem()
    }

    private func selectTemplateItem() {
        let index = template.flatMap { chosen in form.templates.firstIndex { $0.template == chosen } }
        let item = templatePopup.menu?.items.first { $0.representedObject as? Int == index && (index != nil || $0.title == L("None")) }
        templatePopup.select(item ?? templatePopup.menu?.items.first)
    }

    // MARK: - 出す・閉じる

    /// `parent` にシートで付け、作るなら答えを、キャンセルなら nil を返す。失敗した後にもう一度出せる（打ったものは
    /// そのまま）。
    @MainActor
    func present(in parent: NSWindow) async -> Answer? {
        if !sized {
            sized = true
            let size = NSSize(
                width: min(1100, max(820, parent.frame.width * 0.8)), height: min(820, max(520, parent.frame.height * 0.85)))
            window.setContentSize(size)
            window.layoutIfNeeded()
            split.setPosition(300, ofDividerAt: 0)
            commitsSplit.setPosition(max(120, commitsSplit.bounds.height - 150), ofDividerAt: 0)
        }
        let response = await parent.beginSheet(window)
        picker.close()
        // 提案の途中で閉じた: 止めて、前の文に戻す（下書きには前の文を残す）。
        if let task = suggestTask {
            task.cancel()
            if let before = beforeSuggestion { put(before) }
            endSuggesting()
        }
        guard response == .OK else { return nil }
        return Answer(title: trimmedTitle, body: editor.string, base: base, draft: draftCheck.state == .on)
    }

    private var trimmedTitle: String { titleField.stringValue.trimmingCharacters(in: .whitespaces) }

    @objc private func createClicked() {
        guard createButton.isEnabled else { return NSSound.beep() }
        // 打ちかけの欄を確定する（日本語の変換の途中など）。
        window.makeFirstResponder(nil)
        saveDraft()
        window.sheetParent?.endSheet(window, returnCode: .OK)
    }

    @objc private func cancelClicked() {
        window.makeFirstResponder(nil)
        saveDraft()
        window.sheetParent?.endSheet(window, returnCode: .cancel)
    }

    /// 作り終えた: 下書きを消す。
    func discardDraft() {
        drafts.remove(repository: form.repositoryKey, branch: form.branch)
    }

    /// シートの Undo は 1 本にする（本文の欄のもの）。タイトルの欄・base・テンプレートのどこに
    /// フォーカスがあっても、⌘Z が直前の操作（打った字・テンプレートの入れ替え・作り直し・提案）を戻す。
    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { editor.undoManager }

    // MARK: - 初期値

    /// 今の base のコミットと、選んだテンプレートから作るタイトルと本文。
    private func computeInitial() -> (title: String, body: String) {
        let subjects = range.commits.map(\.subject)
        let only = range.commits.count == 1 ? messages[range.commits[0].oid].map { PullRequestText.split($0).body } ?? "" : ""
        return (
            PullRequestText.title(branch: form.branch, subjects: subjects),
            PullRequestText.body(subjects: subjects, onlyBody: only, template: templateText(template))
        )
    }

    private func templateText(_ template: PullRequestTemplate?) -> String? {
        template.flatMap { chosen in form.templates.first { $0.template == chosen }?.text }
    }

    /// 欄が、アプリが入れた初期値のまま。
    private var isPristine: Bool { (titleField.stringValue, editor.string) == initial }

    /// 本文を入れ替える（⌘Z で戻せる）。
    private func replaceBody(_ text: String) {
        let whole = NSRange(location: 0, length: (editor.string as NSString).length)
        if editor.shouldChangeText(in: whole, replacementString: text) {
            editor.replaceCharacters(in: whole, with: text)
            editor.didChangeText()
        }
    }

    @objc private func fieldsChanged() {
        updateButtons()
        saveDraft()
        if modeControl.selectedSegment == 1 { showPreview() }
    }

    @objc private func titleEntered() {
        guard modeControl.selectedSegment == 0, window.currentEvent?.type == .keyDown else { return }
        window.makeFirstResponder(editor)
    }

    func textDidChange(_ notification: Notification) { fieldsChanged() }

    private func saveDraft() {
        // 提案を流し込んでいる途中の文は覚えない（止めたら前の文に戻る）。
        guard suggestTask == nil else { return }
        drafts.save((titleField.stringValue, editor.string), initial: initial, repository: form.repositoryKey, branch: form.branch)
    }

    /// 下書きを捨て、コミットとテンプレートから作り直す。
    @objc private func startOver() {
        restoredDraft = false
        lastSuggestion = nil
        let manager = editor.undoManager
        manager?.beginUndoGrouping()
        replaceBody(initial.body)
        setTitle(initial.title)
        manager?.endUndoGrouping()
        manager?.setActionName(L("Start Over"))
        fieldsChanged()
    }

    /// タイトルを入れ替える（⌘Z で、本文と一緒に戻る）。
    private func setTitle(_ text: String) {
        let previous = titleField.stringValue
        titleField.stringValue = text
        editor.undoManager?.registerUndo(withTarget: self) { target in
            target.setTitle(previous)
            target.fieldsChanged()
        }
    }

    private func updateButtons() {
        let length = titleField.stringValue.count
        titleCount.stringValue = suggestTask != nil ? L("Suggesting…") : length == 0 ? "" : "\(length)"
        titleCount.textColor = suggestTask != nil ? .secondaryLabelColor
            : length > 72 ? .systemOrange : length > 50 ? .systemYellow : .tertiaryLabelColor
        // 押せないときは、ツールチップでわけを言う（docs/ux.md の決まり）。
        let reason: String? = suggestTask != nil ? L("Wait for the suggestion to finish, or stop it")
            : trimmedTitle.isEmpty ? L("Enter a title") : base.isEmpty ? L("Choose a base branch") : nil
        createButton.isEnabled = reason == nil
        createButton.toolTip = reason ?? L("Create the pull request (⌘↩)")
        baseButton.title = base.isEmpty ? L("Choose…") : base
        baseButton.isEnabled = suggestTask == nil
        templatePopup.isEnabled = suggestTask == nil
        // 「作り直す」は、コミットとテンプレートから作った文と違うあいだ出す（戻した下書きでも、打った文・提案でも）。
        draftNote.isHidden = !(restoredDraft && !isPristine)
        startOverButton.isHidden = isPristine
        startOverButton.isEnabled = suggestTask == nil
        suggestButton.image = suggestTask != nil
            ? AppIcons.image(symbol: "stop.circle", label: L("Stop Suggesting"))
            : AppIcons.image(symbol: "sparkles", label: L("Suggest a title and body with AI"))
        // もとにするコミットがなければ押せない（base より先にない、出す先を指すリモートがなくて分からない）。
        suggestButton.isEnabled = suggestTask != nil || range.count > 0
        suggestButton.toolTip = suggestTask != nil ? L("Stop and go back to the text before")
            : range.count == 0 ? L("There are no commits to write the title and body from")
            : L("AI: write the title and body from the commits, the diff and the template")
    }

    // MARK: - base

    @objc private func chooseBase() {
        var notes = [form.defaultBase: L("default")]
        if form.base != form.defaultBase { notes[form.base] = L("this branch is stacked on it") }
        picker.show(form.bases, current: base, notes: notes, from: baseButton) { [weak self] name in
            self?.setBase(name)
        }
    }

    /// base を替える: 入るコミットを読み直す。欄に手を入れていなければ、タイトルと本文も作り直す。
    private func setBase(_ name: String) {
        guard name != base else { return }
        base = name
        updateButtons()
        generation += 1
        let mine = generation
        let (repository, tip, ref) = (form.repository, form.tip, form.baseRemote.map { "\($0)/\(name)" })
        Task { [weak self] in
            let read = await Task.detached(priority: .userInitiated) {
                PullRequestSheet.commits(in: repository, base: ref, tip: tip)
            }.value
            guard let self, mine == generation else { return }
            let pristine = isPristine
            range = read.range
            messages.merge(read.messages) { _, new in new }
            initial = computeInitial()
            if pristine {
                titleField.stringValue = initial.title
                editor.string = initial.body
            }
            reloadCommits()
            fieldsChanged()
        }
    }

    /// `base`（`origin/main` の形）にはなくて `tip` にあるコミット（新しい順、500 個まで）。1 つだけなら、その
    /// メッセージも読む（本文の初期値に使う）。裏のスレッドで呼ぶ。
    nonisolated static func commits(
        in repository: Repository, base: String?, tip: String, known: CommitRange? = nil
    ) -> (range: CommitRange, messages: [String: String]) {
        guard let base,
              let range = known ?? (try? repository.info(
                  ["op": "between", "base": base, "tip": tip, "limit": 500], as: CommitRange.self))
        else { return (.empty, [:]) }
        var messages: [String: String] = [:]
        if range.commits.count == 1, let only = range.commits.first,
           let text = try? repository.run(["op": "commitMessage", "oid": only.oid]).text {
            messages[only.oid] = text
        }
        return (range, messages)
    }

    // MARK: - テンプレート

    @objc private func templateChosen() {
        let chosen = (templatePopup.selectedItem?.representedObject as? Int).map { form.templates[$0].template }
        guard chosen != template else { return }
        let old = templateText(template)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let new = templateText(chosen)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let current = editor.string
        let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
        // 前の雛形が本文の終わりにそのまま残っていれば、そこだけを入れ替える（上に書いたものは残る）。
        if old.isEmpty || trimmed.hasSuffix(old) {
            let above = old.isEmpty ? trimmed : String(trimmed.dropLast(old.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            apply(template: chosen, body: [above, new].filter { !$0.isEmpty }.joined(separator: "\n\n"))
            return
        }
        // 雛形の中に手を入れている: 作り直すと消えるので、先に聞く。
        let alert = NSAlert()
        alert.messageText = L("Replace the body with this template?")
        alert.informativeText = L("The body is made again from the commits and the template, and what you wrote is replaced. You can undo this with ⌘Z.")
        alert.addButton(withTitle: L("Replace"))
        // Esc は題が英語の Cancel のときしか付かないので、自分で付ける。
        alert.addButton(withTitle: L("Cancel")).keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            guard response == .alertFirstButtonReturn else { return selectTemplateItem() }
            let previous = template
            template = chosen
            let body = computeInitial().body
            template = previous
            apply(template: chosen, body: body)
        }
    }

    /// テンプレートを替えて本文を入れ替える。⌘Z で、本文と選んだテンプレートの両方が戻る。
    private func apply(template chosen: PullRequestTemplate?, body: String) {
        let previous = template
        let manager = editor.undoManager
        manager?.beginUndoGrouping()
        replaceBody(body)
        setTemplate(chosen, undoingTo: previous)
        manager?.endUndoGrouping()
        manager?.setActionName(L("Change Template"))
        fieldsChanged()
    }

    private func setTemplate(_ chosen: PullRequestTemplate?, undoingTo previous: PullRequestTemplate?) {
        template = chosen
        initial = computeInitial()
        selectTemplateItem()
        editor.undoManager?.registerUndo(withTarget: self) { target in
            target.setTemplate(previous, undoingTo: chosen)
            target.fieldsChanged()
        }
    }

    // MARK: - Write・Preview

    @objc private func modeChanged() {
        if modeControl.selectedSegment == 0 {
            preview = nil
            bodyBox.contentView = editorScroll
            window.makeFirstResponder(editor)
            return
        }
        showPreview()
    }

    /// 今の本文を Markdown として組み立てて出す（外の画像は読みに行かない）。
    private func showPreview() {
        let text = editor.string
        Task { [weak self] in
            let blocks = await Task.detached(priority: .userInitiated) { MarkdownBlock.parse(text) }.value
            guard let self, modeControl.selectedSegment == 1, text == editor.string else { return }
            let view = MarkdownView(blocks: blocks, path: "") { _ in nil }
            view.text.textContainerInset = NSSize(width: 12, height: 10)
            preview = view
            bodyBox.contentView = view
        }
    }

    // MARK: - ✨

    @objc private func suggest() {
        if suggestTask != nil {
            suggestTask?.cancel()
            return
        }
        guard range.count > 0 else { return NSSound.beep() }
        guard Assistant.confirm(
            repository: form.workdir ?? "remote", summary: L("The messages and the diff of %ld commits", range.count))
        else { return }
        // Preview のままだと流れてくる文が見えないので、Write に戻す。
        if modeControl.selectedSegment == 1 {
            modeControl.selectedSegment = 0
            modeChanged()
        }
        let (repository, workdir, tip) = (form.repository, form.workdir, form.tip)
        let (range, known, base, branch) = (self.range, messages, self.base, form.branch)
        let template = templateText(self.template) ?? ""
        let recent = form.recentPullRequests
        let current = (titleField.stringValue, editor.string)
        let useCache = lastSuggestion == nil || lastSuggestion != current.0 + "\n" + current.1
        let before = current
        beforeSuggestion = before
        suggestID += 1
        let mine = suggestID
        if let responder = window.firstResponder as? NSView, responder === editor || responder.isDescendant(of: titleField) {
            window.makeFirstResponder(nil)
        }
        // 打った分の Undo は、入れ替えた後の文に当たらないので捨てる（`string` で入れ替えると捨てる）。
        editor.string = editor.string
        titleField.isEditable = false
        editor.isEditable = false
        suggestTask = Task { [weak self] in
            RunningOperations.begin()
            defer { RunningOperations.end() }
            do {
                async let examples = recent()
                let input = await Task.detached(priority: .userInitiated) {
                    PullRequestSheet.assistInput(in: repository, range: range, known: known, tip: tip)
                }.value
                let final = try await Assistant.run(
                    .suggestPullRequest,
                    variables: [
                        "branch": branch, "base": base, "template": template, "recent_pull_requests": await examples,
                        "commits": input.commits, "files": input.files.joined(separator: "\n"), "diff": input.diff,
                    ],
                    workdir: workdir, useCache: useCache
                ) { [weak self] partial in
                    guard let self, mine == suggestID, suggestTask != nil, !Task.isCancelled else { return }
                    put(PullRequestText.suggestion(partial))
                }
                guard let self, mine == suggestID, suggestTask != nil else { return }
                try Task.checkCancellation()
                put(PullRequestText.suggestion(final))
                lastSuggestion = titleField.stringValue + "\n" + editor.string
                registerSuggestionUndo(before: before, after: (titleField.stringValue, editor.string))
                endSuggesting()
            } catch {
                // シートを閉じて止めたものは、閉じたときに戻してある。
                guard let self, mine == suggestID, suggestTask != nil else { return }
                // 止めた・失敗した: 前の文に戻す。
                put(before)
                endSuggesting()
                if !(error is CancellationError), window.sheetParent != nil {
                    let alert = NSAlert()
                    alert.messageText = L("Couldn’t suggest a title and body")
                    alert.informativeText = (error as? Assistant.Failure)?.description ?? error.localizedDescription
                    alert.beginSheetModal(for: window, completionHandler: nil)
                }
            }
        }
        updateButtons()
    }

    private func endSuggesting() {
        suggestTask = nil
        beforeSuggestion = nil
        titleField.isEditable = true
        editor.isEditable = true
        fieldsChanged()
    }

    /// 欄の中身を入れ替える（本文は打った分の Undo を残したまま。Undo の範囲は呼ぶ側で扱う）。
    private func put(_ fields: (title: String, body: String)) {
        titleField.stringValue = fields.title
        editor.replaceCharacters(in: NSRange(location: 0, length: (editor.string as NSString).length), with: fields.body)
        editor.needsDisplay = true
        updateButtons()
    }

    /// 提案を入れる前の文に、⌘Z 1 回で戻す（シートの Undo は 1 本なので、どの欄で押しても戻る）。
    private func registerSuggestionUndo(before: (String, String), after: (String, String)) {
        guard let manager = editor.undoManager else { return }
        manager.registerUndo(withTarget: self) { target in
            target.applySuggestionUndo(to: before, redo: after, in: manager)
        }
        manager.setActionName(L("Suggest Title and Body"))
    }

    private func applySuggestionUndo(to state: (String, String), redo other: (String, String), in manager: UndoManager) {
        put(state)
        lastSuggestion = nil
        fieldsChanged()
        manager.registerUndo(withTarget: self) { target in
            target.applySuggestionUndo(to: other, redo: state, in: manager)
        }
        manager.setActionName(L("Suggest Title and Body"))
    }

    /// AI に渡すもの: コミットのメッセージ（古い順、50 個まで）と、分かれたところからブランチの先までの差分。
    /// 裏のスレッドで呼ぶ。
    nonisolated static func assistInput(
        in repository: Repository, range: CommitRange, known: [String: String], tip: String
    ) -> (commits: String, files: [String], diff: String) {
        let listed = range.commits.prefix(50).reversed()
        var commits = listed.map { commit -> String in
            let message = known[commit.oid] ?? (try? repository.run(["op": "commitMessage", "oid": commit.oid]).text) ?? commit.subject
            return message.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .joined(separator: "\n---\n")
        if range.count > listed.count { commits = "…\n---\n" + commits }
        // 差分の起点は分かれたところ（いちばん古いコミットの親）。base の先から比べると、base にしかない変更まで
        // 入ってしまう。一覧が全部でなければ（500 個より多い）差分は付けない。
        guard range.count == range.commits.count, let oldest = range.commits.last, let tipID = Data(hex: tip),
              let parent = (try? repository.run(["op": "resolveCommit", "rev": "\(oldest.oid)^"]))?.text,
              let baseID = Data(hex: parent), let changes = try? repository.changes(from: baseID, to: tipID)
        else { return (commits, [], "") }
        var diff = ""
        for index in changes.items.indices where diff.utf8.count < DiffText.limit {
            if let file = try? changes.diff(at: index) { diff += DiffText.make(file, path: changes.items[index].path) }
        }
        return (commits, changes.items.map(\.path), diff)
    }

    // MARK: - コミットの一覧

    private func reloadCommits() {
        commitsLabel.stringValue = form.baseRemote == nil
            ? L("Commits (unknown: no remote for %@)", form.target)
            : range.count == 0 ? L("No commits ahead of %@", base) : L("Commits (%ld)", range.count)
        table.reloadData()
        if range.commits.isEmpty {
            messageView.string = ""
        } else {
            table.selectRowIndexes([0], byExtendingSelection: false)
            showMessage()
        }
    }

    /// 一覧に載せきれなかった分（500 個より多い）を言う行があるか。
    private var hasMoreRow: Bool { range.count > range.commits.count }

    func numberOfRows(in tableView: NSTableView) -> Int { range.commits.count + (hasMoreRow ? 1 : 0) }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { row < range.commits.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("commit")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let cell = NSTableCellView()
            cell.identifier = id
            let title = NSTextField(labelWithString: "")
            title.lineBreakMode = .byTruncatingTail
            let detail = NSTextField(labelWithString: "")
            detail.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            detail.textColor = .secondaryLabelColor
            detail.lineBreakMode = .byTruncatingTail
            detail.identifier = .init("detail")
            for v in [title, detail] {
                v.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(v)
            }
            cell.textField = title
            NSLayoutConstraint.activate([
                title.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
                title.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                title.topAnchor.constraint(equalTo: cell.topAnchor, constant: 3),
                detail.leadingAnchor.constraint(equalTo: title.leadingAnchor),
                detail.trailingAnchor.constraint(equalTo: title.trailingAnchor),
                detail.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 1),
            ])
            return cell
        }()
        let detail = cell.subviews.first { $0.identifier == .init("detail") } as? NSTextField
        if row < range.commits.count {
            let commit = range.commits[row]
            let when = Self.relativeFormatter.localizedString(
                for: Date(timeIntervalSince1970: TimeInterval(commit.time)), relativeTo: Date())
            cell.textField?.stringValue = commit.subject
            cell.textField?.textColor = .labelColor
            detail?.stringValue = "\(commit.oid.prefix(8)) · \(commit.author) · \(when)"
        } else {
            cell.textField?.stringValue = L("…and %ld older commits", range.count - range.commits.count)
            cell.textField?.textColor = .secondaryLabelColor
            detail?.stringValue = ""
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { showMessage() }

    /// 選んだコミットのメッセージの全文を下に出す（まだ読んでいなければ読む）。
    private func showMessage() {
        let row = table.selectedRow
        guard row >= 0, row < range.commits.count else {
            messageView.string = ""
            return
        }
        let commit = range.commits[row]
        if let message = messages[commit.oid] {
            messageView.string = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return
        }
        messageView.string = commit.subject
        let repository = form.repository
        Task { [weak self] in
            let text = await Task.detached(priority: .userInitiated) {
                try? repository.run(["op": "commitMessage", "oid": commit.oid]).text
            }.value
            guard let self, let text else { return }
            messages[commit.oid] = text
            if table.selectedRow >= 0, table.selectedRow < range.commits.count, range.commits[table.selectedRow].oid == commit.oid {
                messageView.string = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()
}

/// ブランチを一覧から選ぶ吹き出し（上の欄で、あいまい検索で絞る）。↑↓ で選び、↩ で決める。
final class BranchPickerPopover: NSObject, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let popover = NSPopover()
    private let field = NSSearchField()
    private let table = NSTableView()
    private let empty = NSTextField(labelWithString: L("No matching branches"))
    private var all: [String] = []
    private var shown: [String] = []
    private var notes: [String: String] = [:]
    private var current = ""
    private var onChoose: ((String) -> Void)?

    override init() {
        super.init()
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 300))
        field.placeholderString = L("Find a branch")
        field.delegate = self
        field.focusRingType = .none
        table.addTableColumn(NSTableColumn(identifier: .init("branch")))
        table.headerView = nil
        table.rowHeight = 24
        table.style = .inset
        table.backgroundColor = .clear
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(chooseSelected)
        table.setAccessibilityLabel(L("Branches"))
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        empty.textColor = .secondaryLabelColor
        empty.isHidden = true
        for v in [field, scroll, empty] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 6),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -6),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 24),
        ])
        let controller = NSViewController()
        controller.view = content
        popover.contentViewController = controller
        popover.contentSize = content.frame.size
        popover.behavior = .transient
    }

    /// `names` から選んでもらう（並びはそのまま。`current` に印、`notes` は名前の横に添える一言）。
    func show(_ names: [String], current: String, notes: [String: String] = [:], from view: NSView, onChoose: @escaping (String) -> Void) {
        all = names
        self.current = current
        self.notes = notes
        self.onChoose = onChoose
        field.stringValue = ""
        update()
        popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
        popover.contentViewController?.view.window?.makeFirstResponder(field)
    }

    func close() { popover.close() }

    private func update() {
        let query = field.stringValue.trimmingCharacters(in: .whitespaces).lowercased()
        shown = query.isEmpty ? all : all.compactMap { name in
            QuickOpenPanel.score(query, in: name.lowercased()).map { (name, $0) }
        }
        .sorted { $0.1 > $1.1 }.map(\.0)
        table.reloadData()
        empty.isHidden = !shown.isEmpty
        let row = query.isEmpty ? (shown.firstIndex(of: current) ?? 0) : 0
        if !shown.isEmpty {
            table.selectRowIndexes([row], byExtendingSelection: false)
            table.scrollRowToVisible(row)
        }
    }

    func controlTextDidChange(_ obj: Notification) { update() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): move(by: 1)
        case #selector(NSResponder.moveUp(_:)): move(by: -1)
        case #selector(NSResponder.insertNewline(_:)): chooseSelected()
        case #selector(NSResponder.cancelOperation(_:)): popover.close()
        default: return false
        }
        return true
    }

    private func move(by step: Int) {
        guard !shown.isEmpty else { return }
        let row = max(0, min(shown.count - 1, table.selectedRow + step))
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    @objc private func chooseSelected() {
        let row = table.clickedRow >= 0 ? table.clickedRow : table.selectedRow
        guard row >= 0, row < shown.count else { return }
        let name = shown[row]
        popover.close()
        onChoose?(name)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("branch")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView ?? {
            let cell = NSTableCellView()
            cell.identifier = id
            let image = NSImageView()
            let text = NSTextField(labelWithString: "")
            text.lineBreakMode = .byTruncatingMiddle
            for v in [image, text] as [NSView] {
                v.translatesAutoresizingMaskIntoConstraints = false
                cell.addSubview(v)
            }
            NSLayoutConstraint.activate([
                image.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                image.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                image.widthAnchor.constraint(equalToConstant: 14),
                text.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 4),
                text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
                text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            cell.imageView = image
            cell.textField = text
            return cell
        }()
        let name = shown[row]
        cell.imageView?.image = name == current ? AppIcons.image(symbol: "checkmark", size: 12, label: L("Selected")) : nil
        let title = NSMutableAttributedString(string: name, attributes: [.foregroundColor: NSColor.labelColor])
        if let note = notes[name] {
            title.append(NSAttributedString(string: "  · \(note)", attributes: [.foregroundColor: NSColor.secondaryLabelColor]))
        }
        cell.textField?.attributedStringValue = title
        return cell
    }
}
