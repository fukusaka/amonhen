import AmonhenKit
import UIKit

/// SSH 先の場所を入れて開く画面。知らない SSH 先なら指紋を見せ、確かめたら覚える。
final class ConnectViewController: UIViewController {
    private let location = UITextField()
    private let open = UIButton(configuration: .filled())
    private let status = UILabel()
    private let spinner = UIActivityIndicatorView(style: .medium)

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "Amon Hen"
        view.backgroundColor = .systemBackground
        location.placeholder = "ssh://user@host/path/to/repo"
        location.borderStyle = .roundedRect
        location.autocapitalizationType = .none
        location.autocorrectionType = .no
        location.keyboardType = .URL
        location.text = ProcessInfo.processInfo.environment["AMONHEN_LOCATION"]
            ?? UserDefaults.standard.string(forKey: "location")
        open.setTitle("Open", for: .normal)
        open.addAction(UIAction { [weak self] _ in self?.connect() }, for: .touchUpInside)
        status.numberOfLines = 0
        status.font = .preferredFont(forTextStyle: .footnote)
        status.textColor = .secondaryLabel
        let stack = UIStackView(arrangedSubviews: [location, open, spinner, status])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 24),
            stack.leadingAnchor.constraint(equalTo: view.readableContentGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.readableContentGuide.trailingAnchor),
        ])
        if ProcessInfo.processInfo.environment["AMONHEN_LOCATION"] != nil {
            connect()
        } else if let open = UserDefaults.standard.string(forKey: "openLocation") {
            // 前に開いたまま終えたリポジトリを開き直す。つなげなければこの画面に残る（Open でやり直せる）。
            location.text = open
            connect()
        }
    }

    private func connect() {
        guard let text = location.text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return }
        UserDefaults.standard.set(text, forKey: "location")
        setBusy(true, "Connecting…")
        let started = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Session.shared.open(text) }
            DispatchQueue.main.async { [self] in
                setBusy(false, "")
                switch result {
                case let .success(repository):
                    let connected = Date().timeIntervalSince(started)
                    // リポジトリの窓に替える。閉じたらこの画面に戻る。
                    guard let window = view.window else { return }
                    let connect = window.rootViewController
                    window.rootViewController = RepositoryViewController(
                        repository: repository, location: text, connected: connected,
                        close: { [weak window] in
                            UserDefaults.standard.removeObject(forKey: "openLocation")
                            window?.rootViewController = connect
                        })
                case let .failure(error):
                    failed(error, location: text)
                }
            }
        }
    }

    private func failed(_ error: Error, location text: String) {
        let message = (error as? AmonhenError)?.description ?? "\(error)"
        print("open failed: \(message)")
        guard message.contains("SHA256:") else {
            status.text = message
            return
        }
        // 知らない SSH 先。指紋を見せ、確かめたら覚えてつなぎ直す。
        let alert = UIAlertController(title: "Unknown SSH Host", message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Trust", style: .default) { [self] _ in
            do {
                _ = try Session.shared.ssh().trustHost(location: text)
                connect()
            } catch {
                status.text = "\(error)"
            }
        })
        if ProcessInfo.processInfo.environment["AMONHEN_TRUST"] == "1" {
            // 試しの自動化: 聞かずに覚える。
            _ = try? Session.shared.ssh().trustHost(location: text)
            connect()
            return
        }
        present(alert, animated: true)
    }

    private func setBusy(_ busy: Bool, _ text: String) {
        open.isEnabled = !busy
        busy ? spinner.startAnimating() : spinner.stopAnimating()
        status.text = text
    }
}

/// アプリに 1 つの SSH と、そのファイルの置き場所。
final class Session: @unchecked Sendable {
    static let shared = Session()
    private var native: NativeSSH?
    private let lock = NSLock()

    private var support: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 鍵は Application Support の `id_ed25519` があればそれ、なければ ssh-agent（シミュレータで試す用）。
    func ssh() throws -> NativeSSH {
        lock.lock()
        defer { lock.unlock() }
        if let native { return native }
        let key = try? String(contentsOf: support.appendingPathComponent("id_ed25519"), encoding: .utf8)
        let user = ProcessInfo.processInfo.environment["AMONHEN_USER"] ?? "git"
        let made = try NativeSSH(key: key, knownHosts: support.appendingPathComponent("known_hosts"), user: user)
        native = made
        return made
    }

    func open(_ location: String) throws -> Repository {
        let engines = Bundle.main.bundleURL.appendingPathComponent("Engines").path
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("history")
        try? FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        // 試作では送る前に聞かない（エンジンの承認の画面はまだない）。
        return try Repository(location: location, ssh: ssh(), daemons: engines, cacheDirectory: cache, hostOptions: #"{"push":true}"#)
    }
}
