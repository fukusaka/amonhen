import AmonhenKit
import UIKit
import UniformTypeIdentifiers

/// パッチ: コミットを git format-patch の形で書き出す（macOS の Save as Patch）。コアがこの端末に書いたファイルを、
/// ファイル App の保存のシートで置き場所を選んでもらう。番号・宛先・sign-off は git の format.* の設定に従う。
final class PatchSheet: UITableViewController, UIAdaptivePresentationControllerDelegate {
    struct Options {
        var single: Bool
        var coverLetter: Bool
        var version: Int?
    }

    var completion: ((Options?) -> Void)?
    private var single: Bool
    private var coverLetter: Bool
    private let version = UITextField()
    private var answered = false

    init(count: Int) {
        // 形と送り状は前の選び方を覚えておく（macOS と同じ）。
        single = UserDefaults.standard.bool(forKey: "patchSingleFile")
        coverLetter = UserDefaults.standard.bool(forKey: "patchCoverLetter")
        super.init(style: .insetGrouped)
        title = count == 1 ? L("Save as Patch") : L("Save %ld Commits as Patches", Int(count))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.finish(nil) })
        let button = UIBarButtonItem(title: L("Save…"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            UserDefaults.standard.set(single, forKey: "patchSingleFile")
            UserDefaults.standard.set(coverLetter, forKey: "patchCoverLetter")
            let number = Int((version.text ?? "").trimmingCharacters(in: .whitespaces))
            finish(Options(single: single, coverLetter: coverLetter, version: number.flatMap { $0 > 1 ? $0 : nil }))
        })
        button.style = .done
        navigationItem.rightBarButtonItem = button
        version.placeholder = "1"
        version.keyboardType = .numberPad
        version.textAlignment = .right
        version.frame = CGRect(x: 0, y: 0, width: 80, height: 34)
    }

    private func finish(_ options: Options?) {
        guard !answered else { return }
        answered = true
        view.endEditing(true)
        dismiss(animated: true) { [self] in completion?(options) }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard !answered else { return }
        answered = true
        completion?(nil)
    }

    func present(on host: UIViewController) {
        let navigation = UINavigationController(rootViewController: self)
        navigation.modalPresentationStyle = .formSheet
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        navigation.sheetPresentationController?.prefersGrabberVisible = true
        navigation.presentationController?.delegate = self
        host.present(navigation, animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int { 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { 2 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? L("Format") : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 1 ? L("Numbering, recipients and sign-offs follow git’s format.* settings.") : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        var content = UIListContentConfiguration.valueCell()
        if indexPath.section == 0 {
            content.text = indexPath.row == 0 ? L("One file per commit") : L("One mbox file")
            cell.accessoryType = (indexPath.row == 1) == single ? .checkmark : .none
        } else if indexPath.row == 0 {
            cell.selectionStyle = .none
            content.text = L("Cover letter")
            let toggle = UISwitch()
            toggle.isOn = coverLetter
            toggle.addAction(UIAction { [weak self, weak toggle] _ in self?.coverLetter = toggle?.isOn ?? false }, for: .valueChanged)
            cell.accessoryView = toggle
        } else {
            cell.selectionStyle = .none
            content.text = L("Version (-v)")
            cell.accessoryView = version
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.section == 0 else { return }
        single = indexPath.row == 1
        tableView.reloadSections([0], with: .none)
    }
}

extension RepositoryActions {
    /// `oids`（古い順、40 桁、merge でない）をパッチに書き出す。
    func savePatches(_ oids: [String]) {
        guard let host, let first = oids.first else { return }
        let sheet = PatchSheet(count: oids.count)
        sheet.completion = { [weak self] options in
            guard let self, let options else { return }
            let repository = self.repository
            self.read("Couldn’t Save the Patch", {
                (try? repository.commitInfo(oid: first))?.message.split(separator: "\n").first.map(String.init)
            }) { [self] subject in
                let folder = self.temporaryExportFolder()
                var command: [String: Any] = ["op": "formatPatch", "oids": oids, "coverLetter": options.coverLetter]
                if let version = options.version { command["reroll"] = version }
                if options.single {
                    command["file"] = folder.appendingPathComponent(Self.patchFileName(subject ?? "patches") + ".mbox").path
                } else {
                    command["dir"] = folder.path
                }
                struct Written: Decodable { let files: [String] }
                self.read("Couldn’t Save the Patch", {
                    try repository.info(command, as: Written.self).files
                }) { [self] files in
                    self.saveToFiles(files.map { URL(fileURLWithPath: $0) }, temporary: folder)
                }
            }
        }
        sheet.present(on: host)
    }

    /// git format-patch と同じ考えのファイル名（英数字と . _ のほかは - にまとめる。macOS と同じ）。
    static func patchFileName(_ subject: String) -> String {
        var out = ""
        for c in subject.unicodeScalars {
            if CharacterSet.alphanumerics.contains(c) && c.isASCII || c == "." || c == "_" {
                out.unicodeScalars.append(c)
            } else if !out.hasSuffix("-") {
                out.append("-")
            }
        }
        let trimmed = String(out.trimmingCharacters(in: CharacterSet(charactersIn: "-.")).prefix(52))
        return trimmed.isEmpty ? "patches" : trimmed
    }
}

/// パッチを当てる前の確認（macOS の Apply Patch の確認と同じ中身）: パッチごとの件名・作者・ファイル、当たるか、
/// 当て方（3-way、作業ツリーへ当てるときは --index も）。git am ならコミットが並ぶ前と後の絵も。
final class ApplyPatchSheet: UITableViewController, UIAdaptivePresentationControllerDelegate {
    /// 当てるなら当て方、やめたら nil。
    var completion: (((threeWay: Bool, index: Bool)?) -> Void)?
    private let summary: PatchSummary
    private let note: String
    private let drawing: GraphDrawingView?
    private let patches: [PatchSummary.Patch]
    private var threeWay: Bool
    private var index = false
    private var answered = false

    init(title: String, summary: PatchSummary, note: String, drawing: GraphDrawingView?) {
        self.summary = summary
        self.note = note
        self.drawing = drawing
        patches = summary.patches.filter { !($0.subject.isEmpty && $0.files.isEmpty) }
        // 初期値は git の am.threeWay（git の既定はオフ）。
        threeWay = summary.isMailbox && summary.threeWay
        super.init(style: .insetGrouped)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.finish(false) })
        let button = UIBarButtonItem(title: L("Apply"), primaryAction: UIAction { [weak self] _ in self?.finish(true) })
        button.style = .done
        navigationItem.rightBarButtonItem = button
        let heading = UILabel()
        heading.text = title
        heading.font = .preferredFont(forTextStyle: .headline)
        heading.numberOfLines = 2
        heading.textAlignment = .center
        heading.adjustsFontSizeToFitWidth = true
        heading.minimumScaleFactor = 0.8
        navigationItem.titleView = heading
    }

    private func finish(_ apply: Bool) {
        guard !answered else { return }
        answered = true
        dismiss(animated: true) { [self] in completion?(apply ? (threeWay, index) : nil) }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard !answered else { return }
        answered = true
        completion?(nil)
    }

    func present(on host: UIViewController) {
        let navigation = UINavigationController(rootViewController: self)
        navigation.modalPresentationStyle = .formSheet
        navigation.sheetPresentationController?.detents = [.medium(), .large()]
        navigation.sheetPresentationController?.prefersGrabberVisible = true
        navigation.presentationController?.delegate = self
        host.present(navigation, animated: true)
    }

    /// 節: 0 説明と絵、1…n パッチ、最後に当て方。
    private var optionsSection: Int { patches.count + 1 }

    override func numberOfSections(in tableView: UITableView) -> Int { patches.count + 2 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if section == 0 { return drawing == nil ? 0 : 1 }
        if section == optionsSection { return summary.isMailbox ? 1 : 2 }
        return patches[section - 1].files.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard section > 0, section < optionsSection else { return nil }
        let patch = patches[section - 1]
        guard !patch.subject.isEmpty else { return nil }
        return [patch.subject, patch.author ?? patch.authorEmail].compactMap { $0 }.joined(separator: " — ")
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 { return note }
        if section == optionsSection {
            return summary.applies ? L("Applies cleanly.") : "Doesn’t apply cleanly: \(Self.firstLine(summary.error ?? ""))"
        }
        return nil
    }

    override func tableView(_ tableView: UITableView, willDisplayFooterView view: UIView, forSection section: Int) {
        guard section == optionsSection, !summary.applies, let footer = view as? UITableViewHeaderFooterView else { return }
        var content = footer.defaultContentConfiguration()
        content.text = self.tableView(tableView, titleForFooterInSection: section)
        content.textProperties.color = .systemOrange
        content.textProperties.font = .preferredFont(forTextStyle: .footnote)
        footer.contentConfiguration = content
    }

    private var drawingWidth: CGFloat {
        tableView.bounds.width - tableView.layoutMargins.left - tableView.layoutMargins.right - 24
    }

    override func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        guard indexPath.section == 0, let drawing else { return UITableView.automaticDimension }
        return drawing.height(for: drawingWidth) + 20
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        cell.selectionStyle = .none
        if indexPath.section == 0, let drawing {
            drawing.removeFromSuperview()
            drawing.frame = cell.contentView.bounds.insetBy(dx: 12, dy: 10)
            drawing.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            cell.contentView.addSubview(drawing)
            return cell
        }
        var content = UIListContentConfiguration.valueCell()
        if indexPath.section == optionsSection {
            let toggle = UISwitch()
            if indexPath.row == 0 {
                content.text = L("3-way merge where it doesn’t apply")
                content.secondaryText = nil
                toggle.isOn = threeWay
                toggle.addAction(UIAction { [weak self, weak toggle] _ in self?.threeWay = toggle?.isOn ?? false }, for: .valueChanged)
            } else {
                content.text = L("Stage the changes too (--index)")
                toggle.isOn = index
                toggle.addAction(UIAction { [weak self, weak toggle] _ in self?.index = toggle?.isOn ?? false }, for: .valueChanged)
            }
            content.textProperties.numberOfLines = 0
            cell.accessoryView = toggle
            cell.contentConfiguration = content
            return cell
        }
        let file = patches[indexPath.section - 1].files[indexPath.row]
        let mark = switch file.status {
        case "added": "A"
        case "deleted": "D"
        case "renamed": "R"
        case "copied": "C"
        default: "M"
        }
        content.text = "\(mark)  " + (file.oldPath.map { "\($0) → \(file.path)" } ?? file.path)
        content.textProperties.font = .monospacedSystemFont(ofSize: 14, weight: .regular)
        content.textProperties.numberOfLines = 1
        content.textProperties.lineBreakMode = .byTruncatingMiddle
        content.secondaryText = file.binary ? "bin" : "+\(file.added) −\(file.removed)"
        content.secondaryTextProperties.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        cell.contentConfiguration = content
        return cell
    }

    /// git の答えの最初の `error:` の行（なければ最初の行）。
    static func firstLine(_ text: String) -> String {
        let lines = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.first { $0.hasPrefix("error:") }.map { String($0.dropFirst("error:".count)).trimmingCharacters(in: .whitespaces) }
            ?? lines.first ?? ""
    }
}

extension RepositoryActions {
    /// Apply Patch…（macOS の Repository › Apply Patch…）: ファイル App でパッチのファイル（.patch・.diff・.mbox・.eml）を
    /// 選び、何を変えるかと当たるかを見せてから当てる。名前の順につなぐ（0001-… から）。選んだファイルはこのアプリの
    /// 一時の場所に写してから読み（SSH 先のリポジトリにも、コアが中身を送る）、終わったら消す。
    func chooseAndApplyPatches() {
        guard let host else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
        // .mbox・.eml・.patch は型が決まらないことがある（.data にならず選べない）ので、Mac と同じくどのファイルでも。
        picker.allowsMultipleSelection = true
        let delegate = FilesPick { [weak self] urls in self?.applyPatches(copied: urls) }
        picker.delegate = delegate
        objc_setAssociatedObject(picker, &FilesPick.key, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        host.present(picker, animated: true)
    }

    func applyPatches(copied urls: [URL]) {
        let paths = urls.map(\.path).sorted { ($0 as NSString).lastPathComponent.localizedStandardCompare(($1 as NSString).lastPathComponent) == .orderedAscending }
        let discard = { for url in urls { _ = try? FileManager.default.removeItem(at: url) } }
        let repository = self.repository
        read(L("Couldn’t Apply the Patch"), {
            let summary = try repository.info(["op": "readPatch", "paths": paths], as: PatchSummary.self)
            let preview = summary.isMailbox
                ? try? repository.info(["op": "pickPreview", "oids": [String](), "revert": false,
                                        "subjects": summary.patches.map(\.subject)], as: PickPreview.self)
                : nil
            return (summary, preview, try? repository.loadStatus().branch)
        }) { [self] summary, preview, branch in
            if summary.patches.allSatisfy(\.files.isEmpty) {
                discard()
                return inform(L("Couldn’t Apply the Patch"), L("There are no changes in the patch."))
            }
            let names = urls.map(\.lastPathComponent)
            let onto = branch ?? "HEAD"
            let title: String
            let note: String
            if summary.isMailbox {
                title = summary.patches.count == 1 ? L("Apply “%@”?", "\(summary.patches[0].subject)") : L("Apply %ld Patches?", Int(summary.patches.count))
                note = L("Each patch becomes a commit on %@ (git am).", onto) + sentenceGap + L("You can Undo this.")
            } else {
                title = names.count == 1 ? L("Apply %@?", "\(names[0])") : L("Apply %ld Patches?", Int(names.count))
                note = "The changes go into the working tree (git apply). You can Undo this."
            }
            let drawing = preview?.drawing.map { PickDrawingView(patches: $0, current: onto) }
            let sheet = ApplyPatchSheet(title: title, summary: summary, note: note, drawing: drawing)
            sheet.completion = { [weak self] choice in
                // 当てずに閉じたら、写したファイルを消す。
                guard let (threeWay, index) = choice else { return discard() }
                let command: [String: Any] = summary.isMailbox
                    ? ["op": "am", "paths": paths, "threeWay": threeWay]
                    : ["op": "applyPatch", "paths": paths, "index": index, "threeWay": threeWay]
                guard let self else { return discard() }
                self.perform([command], failure: L("Couldn’t Apply the Patch"), done: { discard() })
            }
            if let host { sheet.present(on: host) } else { discard() }
        }
    }
}

/// 窓にパッチのファイルを落とすと Apply Patch…（macOS で窓にドロップしたときと同じ）。落としたファイルはこのアプリの
/// 一時の場所に写してから渡す（当て終えたら Apply Patch… の側で消す）。
final class PatchDrop: NSObject, UIDropInteractionDelegate {
    private let actions: () -> RepositoryActions?

    init(actions: @escaping () -> RepositoryActions?) {
        self.actions = actions
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        Self.accepts(session)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        // アプリの中のドラッグ（行・文字）は受けない。ファイルだけ。
        UIDropProposal(operation: session.localDragSession == nil ? .copy : .forbidden)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        Self.apply(session.items, actions: actions())
    }
}

extension PatchDrop {
    /// アプリの外から運んだものなら受ける。ファイル App から運ぶと、型は `com.apple.DocumentManager.FINode.File` と
    /// `public.patch-file` のように来て、`public.patch-file` は iOS では文字・データの型と見なされないので、型では
    /// 絞らない。パッチかどうかは Apply Patch…（ファイルを選んだときと同じ）が確かめる。中にドロップを受ける表が
    /// あるところ（History）でも、表がこれで外からのものを受けて `apply` に渡す。
    static func accepts(_ session: UIDropSession) -> Bool {
        session.localDragSession == nil && session.hasItemsConforming(toTypeIdentifiers: [UTType.item.identifier])
    }

    /// 落としたファイルを一時の場所に写して Apply Patch… に渡す。
    static func apply(_ items: [UIDragItem], actions: RepositoryActions?) {
        guard let actions else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dropped-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let group = DispatchGroup()
        let lock = NSLock()
        var copied: [URL] = []
        for item in items {
            group.enter()
            let provider = item.itemProvider
            provider.loadFileRepresentation(forTypeIdentifier: fileType(of: provider)) { url, _ in
                defer { group.leave() }
                guard let url else { return }
                let target = folder.appendingPathComponent(provider.suggestedName.map { name in
                    url.pathExtension.isEmpty || name.hasSuffix(".\(url.pathExtension)") ? name : "\(name).\(url.pathExtension)"
                } ?? url.lastPathComponent)
                if (try? FileManager.default.copyItem(at: url, to: target)) != nil {
                    lock.lock()
                    copied.append(target)
                    lock.unlock()
                }
            }
        }
        group.notify(queue: .main) { [weak actions] in
            guard !copied.isEmpty, let actions else { return }
            actions.applyPatches(copied: copied)
        }
    }

    /// ファイルとして読む型: データか文字の型、なければファイル App が付ける内向きの型（`com.apple.DocumentManager.…`）
    /// でない型、それもなければ最初の型。
    static func fileType(of provider: NSItemProvider) -> String {
        let types = provider.registeredTypeIdentifiers
        return types.first { UTType($0).map { $0.conforms(to: .data) || $0.conforms(to: .text) } ?? false }
            ?? types.first { !$0.hasPrefix("com.apple.DocumentManager.") }
            ?? types.first ?? UTType.data.identifier
    }
}

/// 開くための選択（写したファイルを受け取る）。選ばずに閉じたら何もしない。
final class FilesPick: NSObject, UIDocumentPickerDelegate {
    nonisolated(unsafe) static var key = 0
    let picked: ([URL]) -> Void
    init(picked: @escaping ([URL]) -> Void) { self.picked = picked }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if !urls.isEmpty { picked(urls) }
    }
}
