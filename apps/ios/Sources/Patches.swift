import AmonhenKit
import UIKit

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
        title = count == 1 ? "Save as Patch" : "Save \(count) Commits as Patches"
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            systemItem: .cancel, primaryAction: UIAction { [weak self] _ in self?.finish(nil) })
        let button = UIBarButtonItem(title: "Save…", primaryAction: UIAction { [weak self] _ in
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
        section == 0 ? "Format" : nil
    }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        section == 1 ? "Numbering, recipients and sign-offs follow git’s format.* settings." : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .value1, reuseIdentifier: nil)
        var content = UIListContentConfiguration.valueCell()
        if indexPath.section == 0 {
            content.text = indexPath.row == 0 ? "One file per commit" : "One mbox file"
            cell.accessoryType = (indexPath.row == 1) == single ? .checkmark : .none
        } else if indexPath.row == 0 {
            cell.selectionStyle = .none
            content.text = "Cover letter"
            let toggle = UISwitch()
            toggle.isOn = coverLetter
            toggle.addAction(UIAction { [weak self, weak toggle] _ in self?.coverLetter = toggle?.isOn ?? false }, for: .valueChanged)
            cell.accessoryView = toggle
        } else {
            cell.selectionStyle = .none
            content.text = "Version (-v)"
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
