import AmonhenKit
import UIKit
import UniformTypeIdentifiers

/// bundle: コミットを、git が clone や fetch できる 1 つのファイルにまとめる（git bundle create。macOS の Save as
/// Bundle）。コアがこの端末に書いたファイルを、ファイル App の保存のシートで置き場所を選んでもらう。
final class BundleSheet: UITableViewController, UIAdaptivePresentationControllerDelegate {
    /// 全体なら nil、ある基点より後だけならその基点。キャンセルなら呼ばない。
    var completion: ((String?) -> Void)?
    private let what: String
    private var newer = false
    private let base = UITextField()
    private var answered = false

    init(names: [String]) {
        what = names.isEmpty ? L("HEAD and all branches and tags") : names.joined(separator: ", ")
        super.init(style: .insetGrouped)
        title = L("Save as Bundle")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.finish(nil) })
        let button = UIBarButtonItem(title: L("Save…"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            finish(.some(newer ? baseText : nil))
        })
        button.style = .done
        navigationItem.rightBarButtonItem = button
        base.placeholder = L("Tag, branch or commit")
        base.autocapitalizationType = .none
        base.autocorrectionType = .no
        base.clearButtonMode = .whileEditing
        base.addAction(UIAction { [weak self] _ in self?.updateSave() }, for: .editingChanged)
    }

    private var baseText: String { (base.text ?? "").trimmingCharacters(in: .whitespaces) }

    /// 「後だけ」を選んで基点が空なら、Save… は押せない（黙って全体を保存しない。macOS と同じ）。
    private func updateSave() {
        navigationItem.rightBarButtonItem?.isEnabled = !newer || !baseText.isEmpty
    }

    private func finish(_ answer: String??) {
        guard !answered else { return }
        answered = true
        view.endEditing(true)
        dismiss(animated: true) { [self] in if let answer { completion?(answer) } }
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        answered = true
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

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { newer ? 3 : 2 }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        L("%@, in one file that git can clone or fetch from (git bundle).", "\(what)")
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        newer ? L("Whoever receives the bundle needs that commit already.") : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = cell.defaultContentConfiguration()
        switch indexPath.row {
        case 0:
            content.text = L("All history")
            cell.accessoryType = newer ? .none : .checkmark
        case 1:
            content.text = "Only commits after"
            cell.accessoryType = newer ? .checkmark : .none
        default:
            cell.selectionStyle = .none
            base.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(base)
            NSLayoutConstraint.activate([
                base.leadingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.leadingAnchor),
                base.trailingAnchor.constraint(equalTo: cell.contentView.layoutMarginsGuide.trailingAnchor),
                base.topAnchor.constraint(equalTo: cell.contentView.topAnchor),
                base.bottomAnchor.constraint(equalTo: cell.contentView.bottomAnchor),
                base.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
            ])
            return cell
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard indexPath.row < 2, newer != (indexPath.row == 1) else { return }
        newer = indexPath.row == 1
        tableView.reloadSections([0], with: .automatic)
        updateSave()
        if newer { DispatchQueue.main.async { self.base.becomeFirstResponder() } }
    }
}

extension RepositoryActions {
    /// `refs`（`refs/heads/main` など。空なら HEAD とすべてのブランチ・タグ）を bundle に書く。`names` は見せる名前、
    /// `label` は既定のファイル名に使う。入るコミットの数と partial clone で取ってくる中身を確かめてから書く（macOS と同じ）。
    func saveBundle(refs: [String], names: [String], label: String) {
        guard let host else { return }
        let base = (repositoryPath as NSString).lastPathComponent
        let name = Self.archiveName(base.isEmpty ? label : "\(base)-\(label)")
        let sheet = BundleSheet(names: names)
        sheet.completion = { [weak self] after in
            guard let self else { return }
            let bases = after.map { [$0] } ?? []
            struct Preview: Decodable { let commits: Int; let contents: Int; let more: Bool; let beyondShallow: Bool }
            let repository = self.repository
            self.read("Couldn’t Save the Bundle", {
                try repository.info(["op": "bundlePreview", "refs": refs, "bases": bases], as: Preview.self)
            }) { [self] preview in
                if preview.commits == 0 {
                    return self.inform(L("Nothing to Save"), L("There are no commits to put in the bundle."))
                }
                if preview.beyondShallow {
                    return self.inform(L("Can’t Save the Bundle"),
                        L("This shallow clone doesn’t have all the history the bundle needs. Fetch more history, or choose a newer base."))
                }
                let write = { self.writeBundle(refs: refs, bases: bases, name: name) }
                guard preview.contents > 0 else { return write() }
                self.ask(L("Fetch File Contents First?"),
                    "This is a partial clone: the contents of \(preview.more ? "\(preview.contents)+" : "\(preview.contents)") files in the bundle aren’t here yet. They are fetched from the remote in one go before the bundle is written.",
                    actions: [(L("Fetch and Save"), .default, write)])
            }
        }
        sheet.present(on: host)
    }

    private func writeBundle(refs: [String], bases: [String], name: String) {
        let folder = temporaryExportFolder()
        let url = folder.appendingPathComponent(name + ".bundle")
        perform([["op": "bundle", "refs": refs, "bases": bases, "file": url.path]], failure: "Couldn’t Save the Bundle") {
            if !FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: folder) }
        } succeeded: { [weak self] in
            self?.saveToFiles([url], temporary: folder)
        }
    }
}

extension RepositoryActions {
    /// Fetch from Bundle…（macOS の Repository > Fetch from Bundle…）: ファイル App で bundle のファイルを選び、その
    /// ブランチを `refs/remotes/<名前>/*` に取り込む（タグは取らない）。要るコミットがなければ、そう言って止める。
    /// 選んだファイルはこのアプリの一時の場所に写してから読み（SSH 先のリポジトリにも、コアが中身を送る）、終わったら消す。
    func fetchFromBundle() {
        guard let host else { return }
        let types = [UTType(filenameExtension: "bundle"), .data].compactMap { $0 }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
        let delegate = BundlePick { [weak self] url in self?.fetchBundle(copied: url) }
        picker.delegate = delegate
        objc_setAssociatedObject(picker, &BundlePick.key, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        host.present(picker, animated: true)
    }

    private func fetchBundle(copied url: URL) {
        let file = url.path
        let discard = { _ = try? FileManager.default.removeItem(at: url) }
        struct Check: Decodable { let refs: [String]; let missing: Int; let name: String }
        let repository = self.repository
        read("Couldn’t Fetch the Bundle", {
            try repository.info(["op": "bundleCheck", "file": file], as: Check.self)
        }) { [self] check in
            if check.missing > 0 {
                discard()
                return inform(L("Can’t Fetch the Bundle"),
                              L("This repository lacks %ld commits the bundle needs (it has only the commits after them).", Int(check.missing)))
            }
            let branches = check.refs.filter { $0.hasPrefix("refs/heads/") }.map { String($0.dropFirst(11)) }
            guard !branches.isEmpty else {
                discard()
                return inform(L("Nothing to Fetch"), L("The bundle has no branches."))
            }
            let shown = branches.prefix(5).joined(separator: ", ") + (branches.count > 5 ? ", …" : "")
            let alert = UIAlertController(
                title: L("Fetch from Bundle"),
                message: L("%@ has %ld branches (%@). They are fetched under the name below, like a remote’s branches; tags aren’t fetched.", "\(url.lastPathComponent)", Int(branches.count), "\(shown)"),
                preferredStyle: .alert)
            alert.addTextField { field in
                field.text = check.name
                field.placeholder = L("Name")
                field.autocapitalizationType = .none
                field.autocorrectionType = .no
            }
            alert.addAction(UIAlertAction(title: L("Cancel"), style: .cancel) { _ in discard() })
            alert.addAction(UIAlertAction(title: "Fetch", style: .default) { [weak self, weak alert] _ in
                let name = alert?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
                guard let self, !name.isEmpty else { return discard() }
                self.perform([["op": "fetchBundle", "file": file, "name": name]], failure: "Couldn’t Fetch the Bundle",
                             done: { discard() })
            })
            host?.present(alert, animated: true)
        }
    }
}

/// 開くための選択（写したファイルを受け取る）。選ばずに閉じたら何もしない。
private final class BundlePick: NSObject, UIDocumentPickerDelegate {
    nonisolated(unsafe) static var key = 0
    let picked: (URL) -> Void
    init(picked: @escaping (URL) -> Void) { self.picked = picked }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let url = urls.first { picked(url) }
    }
}
