import AmonhenKit
import UIKit

extension RepositoryActions {
    /// ignore されたファイル（ビルドの出力など）を消す（git clean -X）。macOS と同じく、消すものを先に一覧で見せる。
    /// git の記録にないので戻せない（赤いボタン）。
    func deleteIgnoredFiles() {
        struct Ignored: Decodable { let paths: [String] }
        read("Couldn’t List the Ignored Files", { [repository] in
            try repository.info(["op": "ignoredFiles"], as: Ignored.self).paths
        }) { [self] paths in
            guard !paths.isEmpty else { return inform(L("No Ignored Files"), L("Nothing in the working tree matches .gitignore.")) }
            let sheet = IgnoredFilesSheet(paths: paths) { [self] in
                perform([["op": "deleteIgnored", "paths": paths]], failure: "Couldn’t Delete the Ignored Files")
            }
            let navigation = UINavigationController(rootViewController: sheet)
            navigation.modalPresentationStyle = .formSheet
            navigation.sheetPresentationController?.detents = [.medium(), .large()]
            navigation.sheetPresentationController?.prefersGrabberVisible = true
            host?.present(navigation, animated: true)
        }
    }
}

/// 消す ignore されたファイルの一覧と、赤い Delete のボタン。
final class IgnoredFilesSheet: UITableViewController {
    private let paths: [String]
    private let onDelete: () -> Void

    init(paths: [String], onDelete: @escaping () -> Void) {
        self.paths = paths
        self.onDelete = onDelete
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = paths.count == 1 ? "Delete 1 Ignored Item?" : L("Delete %ld Ignored Items?", Int(paths.count))
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "path")
        tableView.allowsSelection = false
        navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let delete = UIBarButtonItem(title: L("Delete"), primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            dismiss(animated: true) { self.onDelete() }
        })
        if #available(iOS 26.0, *) { delete.style = .prominent }
        delete.tintColor = .systemRed
        navigationItem.rightBarButtonItem = delete
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { paths.count }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        "These are removed from the working tree (git clean -X); folders go with everything in them. This can’t be undone."
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "path", for: indexPath)
        var content = cell.defaultContentConfiguration()
        content.text = paths[indexPath.row]
        content.textProperties.font = .monospacedSystemFont(ofSize: UIFont.smallSystemFontSize + 1, weight: .regular)
        content.textProperties.lineBreakMode = .byTruncatingMiddle
        content.textProperties.numberOfLines = 1
        cell.contentConfiguration = content
        return cell
    }
}
