import AmonhenKit
import UIKit

/// コミットの All Files（macOS の詳細の Changes ／ All Files）: そのコミットの木をフォルダごとにたどる。このコミットで
/// 変えたファイルには印を付け、押すとファイル全体にこのコミットの変更の行を色付けして見せる。変えていないファイルは
/// そのコミットの中身をそのまま見せる。
final class CommitTreeViewController: UITableViewController {
    private let repository: Repository
    private let commit: Data
    private let changes: CommitChanges
    /// 根からのフォルダのパス（根なら空）。
    private let path: String
    private var entries: [TreeEntry]?
    private var failure: String?
    /// このコミットで変えたファイル（パス → changes の番号）と、変えたものを含むフォルダ。
    private let changed: [String: Int]
    private let changedFolders: Set<String>

    init(repository: Repository, commit: Data, changes: CommitChanges, path: String = "") {
        self.repository = repository
        self.commit = commit
        self.changes = changes
        self.path = path
        var changed: [String: Int] = [:]
        var folders: Set<String> = []
        for (index, item) in changes.items.enumerated() {
            changed[item.path] = index
            var parts = item.path.split(separator: "/").dropLast()
            while !parts.isEmpty {
                folders.insert(parts.joined(separator: "/"))
                parts = parts.dropLast()
            }
        }
        self.changed = changed
        self.changedFolders = folders
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var hex: String { commit.map { String(format: "%02x", $0) }.joined() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = path.isEmpty ? L("All Files") : (path as NSString).lastPathComponent
        navigationItem.prompt = path.isEmpty ? nil : path
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "cell")
        load()
    }

    private func load() {
        let hex = hex
        DispatchQueue.global(qos: .userInitiated).async { [repository, path] in
            let result = Result { try repository.treeEntries(commit: hex, path: path) }
            DispatchQueue.main.async { [self] in
                switch result {
                case let .success(list): entries = list
                case let .failure(error): failure = error.localizedDescription
                }
                tableView.reloadData()
                tableView.backgroundView = failure.map(Self.label) ?? (entries?.isEmpty == true ? Self.label("Empty Folder") : nil)
            }
        }
    }

    private static func label(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textAlignment = .center
        label.numberOfLines = 0
        label.textColor = .secondaryLabel
        return label
    }

    private func fullPath(_ entry: TreeEntry) -> String { path.isEmpty ? entry.name : path + "/" + entry.name }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { entries?.count ?? 0 }

    override func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        path.isEmpty && entries != nil ? "The files at this commit. A dot marks what this commit changed." : nil
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "cell", for: indexPath)
        let entry = entries![indexPath.row]
        let full = fullPath(entry)
        var content = UIListContentConfiguration.cell()
        content.text = entry.name
        let symbol = switch entry.kind {
        case "folder": "folder"
        case "submodule": "shippingbox"
        case "link": "arrow.turn.up.right"
        default: "doc"
        }
        content.image = UIImage(systemName: symbol)
        content.imageProperties.tintColor = .secondaryLabel
        // このコミットで変えたもの（フォルダなら中に変えたものがある）に青い点。
        let marked = entry.isFolder ? changedFolders.contains(full) : changed[full] != nil
        if marked {
            content.secondaryText = "●"
            content.secondaryTextProperties.color = .systemBlue
            content.prefersSideBySideTextAndSecondaryText = true
        }
        cell.contentConfiguration = content
        cell.accessoryType = entry.isFolder ? .disclosureIndicator : .none
        cell.selectionStyle = entry.kind == "submodule" ? .none : .default
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let entry = entries![indexPath.row]
        let full = fullPath(entry)
        if entry.isFolder {
            let page = CommitTreeViewController(repository: repository, commit: commit, changes: changes, path: full)
            return navigationController?.pushViewController(page, animated: true) ?? ()
        }
        guard entry.kind != "submodule" else { return }
        let page: DiffViewController
        if let index = changed[full] {
            // このコミットで変えたファイル: ファイル全体に変更の行を色付けして（macOS と同じ）。
            page = DiffViewController(changes: changes, index: index)
            page.startsWithWholeFile = true
            // 中身は画像の比較とバイナリの Quick Look に使う（読むのは要るときだけ）。
            let changes = changes
            page.imageBlobs = { (changes.blob(at: index, after: false), changes.blob(at: index, after: true)) }
        } else {
            let (repository, commit) = (repository, commit)
            page = DiffViewController(path: full, label: "At This Commit", load: { try repository.treeFile(commit: commit, path: full) })
            let oid = entry.oid
            page.imageBlobs = { (nil, repository.blob(oid: oid)) }
        }
        page.previewImage = Self.fileReader(repository: repository, commit: commit)
        page.drawableSource = Self.drawableSource(repository: repository, commit: commit)
        navigationController?.pushViewController(page, animated: true)
    }

    /// VectorDrawable を絵にする口。色はこのコミットの資源から（前の版は `base`、なければ親の資源から。macOS と同じ）。
    static func drawableSource(repository: Repository, commit at: Data, base: Data? = nil)
        -> (_ path: String, _ data: Data, _ before: Bool, _ fallback: String, _ dark: Bool) -> VectorDrawablePicture? {
        { path, data, before, fallback, dark in
            let commit = before
                ? base ?? (try? repository.resolveCommit(at.map { String(format: "%02x", $0) }.joined() + "^")).flatMap { Data(hex: $0) } ?? at : at
            return try? repository.vectorDrawable(commit: commit, path: path, data: data, fallback: fallback, dark: dark)
        }
    }

    /// 1 つのファイルの画面で見せるファイル（画像の比較・SVG の絵・整形した Markdown・Android の VectorDrawable。
    /// 縦に並べた差分では見せられないので）。VectorDrawable は `res/drawable…` の `.xml` だけ（中身は開いてから見る）。
    static func previewable(_ path: String) -> Bool {
        if ImageCompareView.isImage(path) || SVGPicture.isSVG(path) || MarkdownBlock.isMarkdown(path) { return true }
        return (path as NSString).pathExtension.lowercased() == "xml" && path.split(separator: "/").contains { $0.hasPrefix("drawable") }
    }

    /// このコミットのファイルの中身を、リポジトリの根からのパスで読む（整形した Markdown の画像。macOS と同じ）。
    /// パスと blob の対応は最初に読んだときに一度だけ引く。裏のスレッドで呼ぶ。
    static func fileReader(repository: Repository, commit: Data) -> (String) -> Data? {
        let lock = NSLock()
        var blobs: [String: String]?
        let hex = commit.map { String(format: "%02x", $0) }.joined()
        return { path in
            lock.lock()
            if blobs == nil {
                let entries = (try? repository.treePaths(commit: hex)) ?? []
                blobs = Dictionary(entries.filter { !$0.isFolder }.map { ($0.name, $0.oid) }, uniquingKeysWith: { a, _ in a })
            }
            let oid = blobs?[path]
            lock.unlock()
            return oid.flatMap { repository.blob(oid: $0) }
        }
    }
}
