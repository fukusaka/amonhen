import AmonhenKit
import UIKit
import UniformTypeIdentifiers

/// アーカイブ: ある時点のファイルを zip・tar.gz・tar に書き出す（git archive。macOS の Export Archive）。コアは
/// SSH 先のリポジトリでも中身を受け取ってこの iPhone・iPad に書くので、いったん一時ファイルに書き、ファイル App の
/// 保存先を選んでもらう。何を外すかは git の `.gitattributes`（`export-ignore`）に任せる。
final class ArchiveSheet: UITableViewController, UIAdaptivePresentationControllerDelegate {
    struct Options {
        var format: String
        /// 中身の先頭に置くフォルダ（空なら置かない）。
        var prefix: String
        /// 書き出すフォルダ（nil なら全体）。
        var folder: String?
    }

    /// 書き出せる形（コアの `archive` の `format`）と拡張子。
    static let formats: [(format: String, ext: String)] = [("zip", "zip"), ("tar.gz", "tar.gz"), ("tar", "tar")]

    var completion: ((Options?) -> Void)?
    private let repository: Repository
    private let commit: String
    private var format: String
    private var folder: String?
    private let top = UITextField()
    private var answered = false

    init(repository: Repository, commit: String, name: String) {
        self.repository = repository
        self.commit = commit
        // 形は前の選び方を覚えておく（macOS と同じ）。
        let remembered = UserDefaults.standard.string(forKey: "archiveFormat") ?? "zip"
        format = Self.formats.contains { $0.format == remembered } ? remembered : "zip"
        super.init(style: .insetGrouped)
        title = L("Export Archive")
        top.text = name
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.finish(nil) })
        let button = UIBarButtonItem(title: L("Export…"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            UserDefaults.standard.set(format, forKey: "archiveFormat")
            let prefix = (top.text ?? "").trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "/")))
            finish(Options(format: format, prefix: prefix, folder: folder))
        })
        button.style = .done
        navigationItem.rightBarButtonItem = button
        top.placeholder = L("None")
        top.clearButtonMode = .whileEditing
        top.autocapitalizationType = .none
        top.autocorrectionType = .no
        top.returnKeyType = .done
        top.textAlignment = .right
        top.addAction(UIAction { [weak self] _ in self?.top.resignFirstResponder() }, for: .editingDidEndOnExit)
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

    override func numberOfSections(in tableView: UITableView) -> Int { 1 }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { folder == nil ? 3 : 4 }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        L("The files of this commit, as git archive writes them; .gitattributes decides what is left out (export-ignore).")
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        var content = UIListContentConfiguration.valueCell()
        switch indexPath.row {
        case 0:
            cell.selectionStyle = .none
            content.text = L("Format")
            let control = UISegmentedControl(items: Self.formats.map(\.format))
            control.selectedSegmentIndex = Self.formats.firstIndex { $0.format == format } ?? 0
            control.addAction(UIAction { [weak self, weak control] _ in
                guard let self, let control else { return }
                format = Self.formats[control.selectedSegmentIndex].format
            }, for: .valueChanged)
            cell.accessoryView = control
            control.sizeToFit()
        case 1:
            cell.selectionStyle = .none
            content.text = L("Top folder")
            top.frame = CGRect(x: 0, y: 0, width: 200, height: 34)
            cell.accessoryView = top
        case 2:
            content.text = L("Folder")
            content.secondaryText = folder ?? L("All files")
            cell.accessoryType = .disclosureIndicator
        default:
            content.text = L("All Files")
            content.textProperties.color = .tintColor
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        switch indexPath.row {
        case 2:
            let picker = CommitFolderPicker(repository: repository, commit: commit, path: "") { [weak self] picked in
                guard let self else { return }
                folder = picked
                navigationController?.popToViewController(self, animated: true)
                tableView.reloadData()
            }
            navigationController?.pushViewController(picker, animated: true)
        case 3:
            folder = nil
            tableView.reloadData()
        default: break
        }
    }
}

/// コミットの木のフォルダを選ぶ（macOS の Export One Folder の木）。下へ進み、Choose で今のフォルダに決める。
final class CommitFolderPicker: UITableViewController {
    private let repository: Repository
    private let commit: String
    private let path: String
    private let chosen: (String) -> Void
    private var folders: [String] = []
    private var message: String?

    init(repository: Repository, commit: String, path: String, chosen: @escaping (String) -> Void) {
        self.repository = repository
        self.commit = commit
        self.path = path
        self.chosen = chosen
        super.init(style: .insetGrouped)
        title = path.isEmpty ? L("Export One Folder") : (path as NSString).lastPathComponent
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        if !path.isEmpty {
            navigationItem.rightBarButtonItem = UIBarButtonItem(title: L("Choose"), primaryAction: UIAction { [weak self] _ in
                guard let self else { return }
                chosen(path)
            })
        }
        message = L("Loading…")
        DispatchQueue.global(qos: .userInitiated).async { [repository, commit, path] in
            let result = Result { try repository.treeEntries(commit: commit, path: path) }
            DispatchQueue.main.async { [self] in
                switch result {
                case let .success(entries):
                    folders = entries.filter(\.isFolder).map(\.name)
                    message = folders.isEmpty ? "No folders" : nil
                case let .failure(error):
                    message = "\(error)"
                }
                tableView.reloadData()
            }
        }
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        path.isEmpty ? "Folders in this commit" : path
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { message == nil ? folders.count : 1 }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        if let message {
            content.text = message
            content.textProperties.color = .secondaryLabel
            cell.selectionStyle = .none
        } else {
            content.text = folders[indexPath.row]
            content.image = UIImage(systemName: "folder")
            cell.accessoryType = .disclosureIndicator
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard message == nil else { return }
        let next = path.isEmpty ? folders[indexPath.row] : "\(path)/\(folders[indexPath.row])"
        navigationController?.pushViewController(
            CommitFolderPicker(repository: repository, commit: commit, path: next, chosen: chosen), animated: true)
    }
}

extension RepositoryActions {
    /// コミット `commit`（40 桁）の時点を書き出す。`label` は既定の名前に使う（タグ・ブランチの名前、なければ短い ID）。
    /// 形・先頭のフォルダ・書き出すフォルダを選んでもらい、partial clone で取ってくる中身があれば確かめてから書き、
    /// ファイル App の保存先を選んでもらう。
    func exportArchive(commit: String, label: String) {
        guard let host else { return }
        let base = (repositoryPath as NSString).lastPathComponent
        let name = Self.archiveName(base.isEmpty ? label : "\(base)-\(label)")
        let sheet = ArchiveSheet(repository: repository, commit: commit, name: name)
        sheet.completion = { [weak self] options in
            guard let self, let options else { return }
            let paths = options.folder.map { [$0] } ?? []
            struct Need: Decodable { let count: Int; let more: Bool }
            read("Couldn’t Export the Archive", { [repository] in
                try repository.info(["op": "archiveContents", "rev": commit, "paths": paths], as: Need.self)
            }) { [self] need in
                let write = { self.writeArchive(commit: commit, name: name, options: options, paths: paths) }
                guard need.count > 0 else { return write() }
                self.ask(L("Fetch File Contents First?"),
                    "This is a partial clone: the contents of \(need.more ? "\(need.count)+" : "\(need.count)") files in the archive aren’t here yet. They are fetched from the remote in one go before the archive is written.",
                    actions: [(L("Fetch and Export"), .default, write)])
            }
        }
        sheet.present(on: host)
    }

    private func writeArchive(commit: String, name: String, options: ArchiveSheet.Options, paths: [String]) {
        let ext = ArchiveSheet.formats.first { $0.format == options.format }?.ext ?? options.format
        let folder = temporaryExportFolder()
        let url = folder.appendingPathComponent((options.prefix.isEmpty ? name : options.prefix) + ".\(ext)")
        let command: [String: Any] = [
            "op": "archive", "rev": commit, "format": options.format,
            "prefix": options.prefix.isEmpty ? "" : options.prefix + "/", "paths": paths, "file": url.path,
        ]
        perform([command], failure: "Couldn’t Export the Archive") {
            // 書けなかったときも、作りかけの一時ファイルを残さない（書けたら保存先を選んだ後に消す）。
            if !FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: folder) }
        } succeeded: { [weak self] in
            self?.saveToFiles([url], temporary: folder)
        }
    }

    /// 書き出す一時フォルダ（書いたら `saveToFiles` で消す）。
    func temporaryExportFolder() -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("exports", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// この端末に書いたファイルを、ファイル App の保存のシートで置き場所を選んで保存してもらう。保存した（か、やめた）
    /// 後に一時フォルダ `temporary` を消す。
    func saveToFiles(_ urls: [URL], temporary: URL) {
        guard let host, !urls.isEmpty else { return }
        let picker = UIDocumentPickerViewController(forExporting: urls, asCopy: true)
        let cleanup = ExportCleanup(folder: temporary)
        picker.delegate = cleanup
        objc_setAssociatedObject(picker, &ExportCleanup.key, cleanup, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        host.present(picker, animated: true)
    }

    /// ファイル名と先頭のフォルダに使える名前（`/` と空白などは `-` に。macOS と同じ）。
    static func archiveName(_ text: String) -> String {
        var out = ""
        for c in text.unicodeScalars {
            if CharacterSet.alphanumerics.contains(c) || c == "." || c == "_" || c == "-" {
                out.unicodeScalars.append(c)
            } else if !out.hasSuffix("-") {
                out.append("-")
            }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-."))
        return trimmed.isEmpty ? "archive" : trimmed
    }
}

/// 保存先を選んだ（か、やめた）後に一時ファイルを消す。
private final class ExportCleanup: NSObject, UIDocumentPickerDelegate {
    nonisolated(unsafe) static var key = 0
    let folder: URL
    init(folder: URL) { self.folder = folder }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        try? FileManager.default.removeItem(at: folder)
    }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        try? FileManager.default.removeItem(at: folder)
    }
}
