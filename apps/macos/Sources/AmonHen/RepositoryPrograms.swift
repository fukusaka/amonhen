import AmonhenKit
import AppKit
import SwiftUI

extension Notification.Name {
    /// あるリポジトリのプログラムを許可した・取り消した。
    static let repositoryProgramsChanged = Notification.Name("io.github.fukusaka.amonhen.repositoryProgramsChanged")
}

/// リポジトリ自身の設定とフックが動かすプログラムの確認（docs/design.md の「Programs a repository sets」）。開くことは
/// 止めず、見つかったものは止めたまま表示する。書き込みは、許可を求めてからやり直す。
@MainActor
enum ProgramsConsent {
    /// `work` を裏で行う。プログラムを許可していないので断られたら確認を出し、許可されたらやり直す。許可されなければ、
    /// 断られたエラー（`AmonhenError.isProgramsHeld`）をそのまま投げる（利用者が選んだことなので、失敗として出さない）。
    @discardableResult
    static func allowing<T: Sendable>(
        _ repository: Repository, op: String?, in window: NSWindow?, _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        do {
            return try await Task.detached(priority: .userInitiated) { try work() }.value
        } catch where AmonhenError.isProgramsHeld(error) {
            guard await require(repository, op: op, in: window) else { throw error }
            return try await Task.detached(priority: .userInitiated) { try work() }.value
        }
    }

    /// 操作 `op` を始めてよいか。止めているものがあれば確認を出す。
    static func require(_ repository: Repository, op: String?, in window: NSWindow?) async -> Bool {
        guard let state = try? await Task.detached(operation: { try repository.programs() }).value, state.held else { return true }
        return await review(state, repository, op: op ?? "", in: window)
    }

    /// 確認のシートを出し、許可したら覚える。`op` があれば、その操作のための確認（なければ帯の「確認…」から）。
    @discardableResult
    static func review(_ state: RepositoryPrograms, _ repository: Repository, op: String?, in window: NSWindow?) async -> Bool {
        guard let window = window ?? NSApp.mainWindow else { return false }
        guard await ProgramsSheet.ask(state, repository, op: op, in: window) else { return false }
        return await allow(true, repository, in: window)
    }

    /// 許可する・取り消す。覚えられなければ知らせて false。
    @discardableResult
    static func allow(_ allow: Bool, _ repository: Repository, in window: NSWindow?) async -> Bool {
        do {
            try await Task.detached(priority: .userInitiated) { try repository.allowPrograms(allow) }.value
        } catch {
            Actions.showFailure(L("Couldn’t Save the Choice"), error, in: window)
            return false
        }
        NotificationCenter.default.post(name: .repositoryProgramsChanged, object: nil)
        return true
    }
}

/// プログラムを止めて見せている間の帯（ツールバーの下）。
final class ProgramsBand: NSView {
    static let height: CGFloat = 32
    private let onReview: () -> Void

    init(count: Int, onReview: @escaping () -> Void) {
        self.onReview = onReview
        super.init(frame: .zero)
        let icon = NSImageView(image: AppIcons.image(symbol: "exclamationmark.triangle") ?? NSImage())
        icon.contentTintColor = .systemOrange
        let label = NSTextField(labelWithString: count == 1
            ? L("This repository sets a program for git to run. It’s held for now.")
            : L("This repository sets %ld programs for git to run. They’re held for now.", count))
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.lineBreakMode = .byTruncatingTail
        label.toolTip = L("Looking works without them. Files may show as changed when they aren’t, because their conversion is held too.")
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let button = NSButton(title: L("Review…"), target: self, action: #selector(review))
        button.controlSize = .small
        button.bezelStyle = .rounded
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let stack = NSStackView(views: [icon, label, spacer, button])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        addSubview(line)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(label.stringValue)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.12).cgColor
    }

    @objc private func review() { onReview() }
}

/// 確認のシート: いつ動くか・中身・場所を並べ、許可するかを聞く。
enum ProgramsSheet {
    @MainActor
    static func ask(_ state: RepositoryPrograms, _ repository: Repository, op: String?, in window: NSWindow) async -> Bool {
        await withCheckedContinuation { continuation in
            var sheet: NSWindow?
            // 窓の題は、daemon・SSH 先なら「 — 」の後ろに場所が付く。
            let name = window.title.components(separatedBy: " — ").first ?? window.title
            let view = ProgramsView(state: state, repository: repository, name: name, op: op) { allow in
                guard let shown = sheet else { return }
                sheet = nil
                window.endSheet(shown)
                continuation.resume(returning: allow)
            }
            let made = NSWindow(contentViewController: NSHostingController(rootView: view))
            made.styleMask = [.titled]
            sheet = made
            window.beginSheet(made)
        }
    }

    /// 見えない文字（制御文字・書く向きを変える文字）を、見える形にする。そのまま出すと、中身を隠したり、違うものに
    /// 見せたりできる。
    static func visible(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar.properties.generalCategory {
            case .control where scalar != "\n" && scalar != "\t", .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned:
                out += "\\u{\(String(scalar.value, radix: 16))}"
            default:
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// `file` を、リポジトリの中なら、その根からの場所で書く。
    static func place(_ file: String, workdir: String?) -> String {
        guard let workdir else { return file }
        for root in Set([workdir, WorktreeInfo.canonical(workdir)]) {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if file.hasPrefix(prefix) { return String(file.dropFirst(prefix.count)) }
        }
        return file
    }

    /// 設定のプログラムがいつ動くか。
    static func when(_ program: RepositoryProgram) -> String {
        if program.hook { return HookEntry.when(program.name) }
        if program.name.lowercased().hasPrefix("filter.") { return L("When reading or writing files") }
        return switch program.when {
        case "view": L("When looking at changes")
        case "commit": L("When committing")
        case "checkout": L("When checking out files")
        case "merge": L("When merging or rebasing")
        case "network": L("When fetching or pushing")
        default: L("In other operations")
        }
    }
}

private struct ProgramsView: View {
    let state: RepositoryPrograms
    let repository: Repository
    let name: String
    let op: String?
    let answer: (Bool) -> Void
    @State private var texts: [RepositoryProgram: String] = [:]
    @State private var opened: Set<RepositoryProgram> = []
    @State private var listHeight: CGFloat?

    private var title: String {
        switch op {
        case nil: L("Allow “%@” to run its programs?", name)
        case "commit": L("Committing needs permission to run programs")
        default: L("This needs permission to run programs")
        }
    }

    private var explanation: String {
        op == nil
            ? L("git runs them with your permissions during its operations. If you don’t recognize them, keep them held. You can look at everything while they’re held.")
            : L("git would run these programs, set by the repository, with your permissions. Going on without them would skip the checks of its hooks and the conversion of its files.")
    }

    /// 手元にあるものだけ（SSH 先のファイルは Finder で見せられない）。
    private var files: [URL] {
        repository.workdir == nil ? [] : Array(Set(state.programs.map(\.file)))
            .filter { FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text(explanation).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            // 中身の高さに合わせ、長ければ中でスクロールする。
            ScrollView {
                list.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { listHeight = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: min(listHeight ?? CGFloat(54 * state.programs.count), 340))
            .background(RoundedRectangle(cornerRadius: 8).fill(.quaternary.opacity(0.4)))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
            HStack {
                if !files.isEmpty {
                    Button(Titles.showInFinder) { NSWorkspace.shared.activateFileViewerSelecting(files) }
                }
                Spacer()
                Button(allowTitle) { answer(true) }
                Button(op == nil ? L("Keep Held") : L("Cancel")) { answer(false) }.keyboardShortcut(.defaultAction)
            }
            // Esc も Return と同じく、止めたままにする。
            .background { Button("") { answer(false) }.keyboardShortcut(.cancelAction).opacity(0).accessibilityHidden(true) }
        }
        .padding(20)
        .frame(width: 600)
        .task { await loadHooks() }
    }

    private var allowTitle: String {
        switch op {
        case nil: L("Allow")
        case "commit": L("Allow and Commit")
        default: L("Allow and Continue")
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(state.programs.enumerated()), id: \.offset) { i, program in
                if i > 0 { Divider() }
                row(program).padding(.horizontal, 12).padding(.vertical, 8)
            }
        }
    }

    private func row(_ program: RepositoryProgram) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(ProgramsSheet.when(program)).fontWeight(.medium)
                .frame(width: 150, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                let place = ProgramsSheet.visible(ProgramsSheet.place(program.file, workdir: repository.workdir))
                Text(program.hook ? place : ProgramsSheet.visible("\(program.name) = \(program.command)"))
                    .font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if let submodule = program.submodule { Text(L("Submodule %@", ProgramsSheet.visible(submodule))) }
                    if !program.hook { Text(place).lineLimit(1).truncationMode(.middle) }
                    if let text = texts[program] {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(text.utf8.count), countStyle: .file))
                        Button(opened.contains(program) ? L("Hide Contents") : L("Show Contents")) {
                            opened.formSymmetricDifference([program])
                        }
                        .buttonStyle(.link).foregroundStyle(Color.accentColor)
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                if opened.contains(program), let text = texts[program] {
                    ScrollView {
                        Text(ProgramsSheet.visible(text)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .topLeading).padding(6)
                    }
                    .frame(height: 140)
                    .background(RoundedRectangle(cornerRadius: 5).fill(.background.opacity(0.6)))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// フックの中身を読む（SSH 先のものも、リポジトリ自身のフックならコアから読める）。
    private func loadHooks() async {
        let repository = self.repository
        let local = repository.workdir != nil
        for program in state.programs where program.hook {
            let text = await Task.detached(priority: .userInitiated) { () -> String? in
                if program.submodule == nil, let text = repository.hookText(program.name) { return text }
                guard local, let data = FileManager.default.contents(atPath: program.file) else { return nil }
                return String(decoding: data.prefix(1 << 20), as: UTF8.self)
            }.value
            if let text { texts[program] = text }
        }
    }
}
