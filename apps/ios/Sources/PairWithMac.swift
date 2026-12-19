import AmonhenKit
import SwiftUI
import UIKit
import VisionKit

/// ペアリングした Mac（docs/ios.md の「Pairing with a Mac」）。Mac のブックマーク・探すフォルダ・最近開いたものは、
/// その Mac に SSH でつないで読み直す（`amonhen places`）。最後に読んだものを覚えておき、Repositories に Mac ごとの
/// 節で出す。
final class PairedMacs {
    static let shared = PairedMacs()
    static let changed = Notification.Name("PairedMacs.changed")

    struct Mac: Codable, Equatable {
        /// `user@host:port`（`SSHHosts` と同じ形）。
        var host: String
        /// Mac で最後に読んだ候補（`ssh://` の場所）。
        var repositories: [String] = []
        /// Mac の名前（候補に付ける）。場所ごと。
        var names: [String: String] = [:]
        var updated: Double?
        /// 最後に読めなかった理由。
        var failure: String?
        /// Mac の探すフォルダ（この端末から開く場所に直したもの）。古い覚えにはないので省ける。
        var scanRoots: [ScanRoot]?
        /// 探すフォルダごとに見つけたリポジトリ（場所）。
        var found: [String: [String]]?
        /// 探すフォルダごとの、探せなかった理由。
        var scanErrors: [String: String]?
        /// 探すフォルダの、Mac から見た場所（深さを Mac で変えるのに使う）。この端末から開く場所ごと。
        var macPaths: [String: String]?
    }

    private(set) var macs: [Mac] = []
    private var reading: Set<String> = []
    /// 探すフォルダを探している Mac。
    private var scanning: Set<String> = []

    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("paired-macs.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.file), let read = try? JSONDecoder().decode([Mac].self, from: data) {
            macs = read
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(macs) { try? data.write(to: Self.file, options: .atomic) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func isReading(_ host: String) -> Bool { reading.contains(host) }
    func isScanning(_ host: String) -> Bool { scanning.contains(host) }

    /// ペアリングできた Mac を覚え、ホストの鍵を known_hosts に足して、候補を読みに行く。
    func paired(_ reply: Pairing.Reply) {
        let authority = reply.port == 22 ? "\(reply.user)@\(reply.host)" : "\(reply.user)@\(reply.host):\(reply.port)"
        let host = SSHHosts.normalize(authority) ?? authority
        KnownHosts.add(host: reply.host, port: reply.port, keys: reply.hostKeys)
        if !SSHHosts.added.contains(host) { SSHHosts.added.append(host) }
        if !macs.contains(where: { $0.host == host }) { macs.append(Mac(host: host)) }
        save()
        refresh(host)
    }

    /// 外す（この端末の覚えだけ。Mac の authorized_keys は Mac の Settings で消す）。
    func forget(_ host: String) {
        macs.removeAll { $0.host == host }
        save()
    }

    /// すべての Mac の候補を読み直す。
    func refreshAll() {
        for mac in macs { refresh(mac.host) }
    }

    func refresh(_ host: String) {
        guard !reading.contains(host) else { return }
        reading.insert(host)
        NotificationCenter.default.post(name: Self.changed, object: nil)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try Session.shared.places(SSHHosts.location(host)) }
            DispatchQueue.main.async { [self] in
                reading.remove(host)
                guard let i = macs.firstIndex(where: { $0.host == host }) else { return }
                switch result {
                case let .success(data):
                    let (repositories, names) = Self.candidates(from: data, host: host)
                    macs[i].repositories = repositories
                    macs[i].names = names
                    macs[i].updated = Date().timeIntervalSince1970
                    macs[i].failure = nil
                    let read = Self.scanRoots(from: data, host: host)
                    let roots = read.map(\.root)
                    macs[i].scanRoots = roots
                    macs[i].macPaths = Dictionary(read.map { ($0.root.path, $0.macPath) }, uniquingKeysWith: { a, _ in a })
                    // 外したフォルダの結果は捨てる。
                    let kept = Set(roots.map(\.path))
                    macs[i].found = macs[i].found?.filter { kept.contains($0.key) }
                    macs[i].scanErrors = macs[i].scanErrors?.filter { kept.contains($0.key) }
                    save()
                    scan(host)
                case let .failure(error):
                    macs[i].failure = "\(error)"
                    save()
                }
            }
        }
    }

    /// Mac の探すフォルダの下を探す（この端末の探すフォルダと同じ。Mac の中は Mac で、Mac から見た SSH 先は Mac を
    /// 中継して探す）。
    private func scan(_ host: String) {
        guard !scanning.contains(host), let roots = macs.first(where: { $0.host == host })?.scanRoots, !roots.isEmpty else { return }
        scanning.insert(host)
        NotificationCenter.default.post(name: Self.changed, object: nil)
        let engines = Bundle.main.bundleURL.appendingPathComponent("Engines").path
        DispatchQueue.global(qos: .utility).async {
            var results: [(String, Result<[String], Error>)] = []
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: roots.count) { i in
                let root = roots[i]
                let result = Result {
                    try Session.shared.withEngineConsent(
                        root.path,
                        refused: "Amon Hen didn’t send its engine to %@, so the folder can’t be scanned. Scan again to be asked again, or install amonhen on the host’s PATH."
                    ) { options in
                        try Session.shared.ssh().findRepositories(
                            location: root.path, depth: root.depth, excludes: root.excludes, daemons: engines, hostOptions: options)
                    }
                }
                lock.lock(); results.append((root.path, result)); lock.unlock()
            }
            DispatchQueue.main.async { [self] in
                scanning.remove(host)
                guard let i = macs.firstIndex(where: { $0.host == host }) else {
                    NotificationCenter.default.post(name: Self.changed, object: nil)
                    return
                }
                var found = macs[i].found ?? [:]
                var errors = macs[i].scanErrors ?? [:]
                for (path, result) in results {
                    switch result {
                    case .success(let paths): found[path] = paths.sorted(); errors[path] = nil
                    case .failure(let error): errors[path] = "\(error)"
                    }
                }
                macs[i].found = found
                macs[i].scanErrors = errors
                save()
            }
        }
    }

    /// Mac の探すフォルダ `root`（この端末から開く場所）の深さを、Mac の設定で変えて読み直す（Mac の一覧も同じ深さに
    /// なる）。変えられなければ、その理由をフォルダの節に書く。
    func setDepth(_ depth: Int, of root: String, on host: String) {
        guard let i = macs.firstIndex(where: { $0.host == host }), let folder = macs[i].macPaths?[root] else { return }
        scanning.insert(host)
        NotificationCenter.default.post(name: Self.changed, object: nil)
        let engines = Bundle.main.bundleURL.appendingPathComponent("Engines").path
        let mac = SSHHosts.location(host)
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try Session.shared.withEngineConsent(mac) { options in
                    try Session.shared.ssh().setScanDepth(location: mac, folder: folder, depth: depth, daemons: engines, hostOptions: options)
                }
            }
            DispatchQueue.main.async { [self] in
                scanning.remove(host)
                switch result {
                case .success:
                    refresh(host)
                case let .failure(error):
                    if let i = macs.firstIndex(where: { $0.host == host }) {
                        var errors = macs[i].scanErrors ?? [:]
                        errors[root] = "\(error)"
                        macs[i].scanErrors = errors
                    }
                    save()
                }
            }
        }
    }

    /// `amonhen places` の JSON から、Mac の探すフォルダ（この端末から開く場所に直す。開けないものは除く）と、その
    /// Mac から見た場所。
    static func scanRoots(from data: Data, host: String) -> [(root: ScanRoot, macPath: String)] {
        struct Places: Decodable {
            struct Root: Decodable { var path: String; var depth: Int?; var excludes: [String]? }
            var scanRoots: [Root]?
        }
        guard let places = try? JSONDecoder().decode(Places.self, from: data) else { return [] }
        var seen = Set<String>()
        return (places.scanRoots ?? []).compactMap { root in
            guard let location = location(of: root.path, on: host), seen.insert(location).inserted else { return nil }
            var out = ScanRoot(path: location)
            if let depth = root.depth { out.depth = depth }
            if let excludes = root.excludes { out.excludes = excludes }
            return (out, root.path)
        }
    }

    /// `amonhen places` の JSON から、この Mac を SSH 先にした場所（お気に入り、ブックマーク、最近の順。重ならない）。
    /// Mac から見た別の SSH 先（`ssh://`・`daemon:ssh://`）は、この Mac を中継する場所（`?via=`）にする。
    static func candidates(from data: Data, host: String) -> ([String], [String: String]) {
        struct Places: Decodable {
            struct Bookmark: Decodable { var path: String; var name: String?; var favorite: Bool? }
            struct Recent: Decodable { var path: String }
            var bookmarks: [Bookmark]
            var recent: [Recent]
        }
        guard let places = try? JSONDecoder().decode(Places.self, from: data) else { return ([], [:]) }
        var seen = Set<String>()
        var out: [String] = []
        var names: [String: String] = [:]
        func add(_ path: String, name: String?) {
            guard let location = location(of: path, on: host) else { return }
            guard seen.insert(location).inserted else { return }
            out.append(location)
            if let name, !name.isEmpty { names[location] = name }
        }
        for b in places.bookmarks where b.favorite == true { add(b.path, name: b.name) }
        for b in places.bookmarks where b.favorite != true { add(b.path, name: b.name) }
        for r in places.recent { add(r.path, name: nil) }
        return (out, names)
    }

    /// Mac から見た場所 `path` を、この端末から開く場所に。Mac の中のパス（`daemon:` 越しも）は Mac を SSH 先に、
    /// Mac から見た SSH 先は Mac を中継にする（中継は 1 段だけなので、中継を含むものは出さない）。開けないものは nil。
    static func location(of path: String, on host: String) -> String? {
        let path = path.hasPrefix("daemon:") ? String(path.dropFirst("daemon:".count)) : path
        if path.hasPrefix("/") { return SSHHosts.location(host) + path }
        // Mac のホームからのパス（`~/src`）。SSH の場所では `ssh://host/~/src`。
        if path == "~" || path.hasPrefix("~/") { return SSHHosts.location(host) + "/" + path }
        guard path.hasPrefix("ssh://"), !path.contains("?via="), URL(string: path)?.host != nil else { return nil }
        return path + "?via=" + host
    }
}

/// この端末が信頼する SSH 先の鍵（Application Support の `known_hosts`。`Session` が確かめるのに使う）。
enum KnownHosts {
    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("known_hosts")
    }

    /// ペアリングで受け取った鍵を足す（同じ行はもう足さない）。
    static func add(host: String, port: Int, keys: [String]) {
        let name = port == 22 ? host : "[\(host)]:\(port)"
        let existing = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        var lines = existing.split(separator: "\n").map(String.init)
        for key in keys {
            let parts = key.split(separator: " ")
            guard parts.count >= 2 else { continue }
            let line = "\(name) \(parts[0]) \(parts[1])"
            if !lines.contains(line) { lines.append(line) }
        }
        try? (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
    }
}

// MARK: - 画面

/// Repositories の「Pair with a Mac…」: Mac のアプリの QR を読み、名前を決めて、Mac で許可されるのを待つ。
struct PairWithMacView: View {
    enum Step: Equatable {
        case scanning
        case naming(Pairing.Invitation)
        case waiting(Pairing.Invitation)
        case paired(String)
        case failed(String)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var step: Step = .scanning
    @State private var name = UIDevice.current.name
    @State private var pasteFailed = false

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Pair with a Mac")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(step == .scanning || step.isFailure ? L("Cancel") : L("Close")) { dismiss() }
                    }
                }
        }
        .onAppear {
            // 試験用: QR の代わりに URL を渡す。
            if let url = ProcessInfo.processInfo.environment["AMONHEN_PAIR_URL"] { read(url) }
        }
    }

    @ViewBuilder private var content: some View {
        switch step {
        case .scanning:
            VStack(spacing: 16) {
                if QRScanner.isAvailable {
                    QRScanner { read($0) }
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .frame(maxHeight: 420)
                } else {
                    Image(systemName: "qrcode.viewfinder").font(.system(size: 64)).foregroundStyle(.secondary)
                }
                Text("On the Mac, choose File > Pair iPhone or iPad… in Amon Hen, then scan the code.")
                    .multilineTextAlignment(.center)
                if !QRScanner.isAvailable {
                    Button("Paste the Code") {
                        if let text = UIPasteboard.general.string { read(text) } else { pasteFailed = true }
                    }
                    if pasteFailed { Text("The clipboard has no pairing code.").foregroundStyle(.red) }
                }
            }
            .padding()
        case let .naming(invitation):
            Form {
                Section {
                    TextField("Name", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Name of This Device")
                } footer: {
                    Text("The Mac shows this name when it asks, and in its list of paired devices.")
                }
                Section {
                    LabeledContent("Mac", value: invitation.host)
                    LabeledContent("User", value: invitation.user)
                }
                Section {
                    Button("Pair") { pair(invitation) }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        case let .waiting(invitation):
            VStack(spacing: 16) {
                ProgressView()
                Text(L("Allow this device on %@.", "\(invitation.host)")).font(.headline)
                Text("Amon Hen on the Mac asks whether to add this device’s keys.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
            }
            .padding()
        case let .paired(host):
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle").font(.system(size: 56)).foregroundStyle(.green)
                Text(L("Paired with %@", "\(host)")).font(.headline)
                Text("Its repositories are listed under its name in Repositories. They are read again from the Mac each time the list is refreshed.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
            }
            .padding()
        case let .failed(message):
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle").font(.system(size: 48)).foregroundStyle(.orange)
                Text(message).multilineTextAlignment(.center)
                Button("Scan Again") { step = .scanning }
            }
            .padding()
        }
    }

    private func read(_ text: String) {
        guard case .scanning = step else { return }
        guard let invitation = Pairing.Invitation(url: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            pasteFailed = true
            return
        }
        guard !invitation.isExpired() else {
            step = .failed("This code has expired. Show a new one on the Mac.")
            return
        }
        step = .naming(invitation)
    }

    private func pair(_ invitation: Pairing.Invitation) {
        step = .waiting(invitation)
        let device = name.trimmingCharacters(in: .whitespaces)
        Task {
            do {
                let keys = try DeviceKeys.keys().map(\.publicKey)
                let reply = try await Pairing.request(invitation, hello: Pairing.Hello(device: device, keys: keys))
                await MainActor.run {
                    if reply.accepted {
                        PairedMacs.shared.paired(reply)
                        step = .paired(reply.host)
                    } else {
                        step = .failed(reply.message ?? "The Mac didn’t allow this device.")
                    }
                }
            } catch {
                await MainActor.run { step = .failed(L("Couldn’t reach the Mac: %@", "\(error)")) }
            }
        }
    }
}

private extension PairWithMacView.Step {
    var isFailure: Bool { if case .failed = self { true } else { false } }
}

/// QR を読むカメラ（VisionKit）。読めたら 1 回だけ知らせる。
struct QRScanner: UIViewControllerRepresentable {
    let found: (String) -> Void

    static var isAvailable: Bool { DataScannerViewController.isSupported && DataScannerViewController.isAvailable }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced, recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false, isHighlightingEnabled: true)
        scanner.delegate = context.coordinator
        try? scanner.startScanning()
        return scanner
    }

    func updateUIViewController(_ controller: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: DataScannerViewController, coordinator: Coordinator) {
        controller.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(found: found) }

    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        private var done = false

        init(found: @escaping (String) -> Void) { self.found = found }

        func dataScanner(_ scanner: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case let .barcode(code) in items {
                guard !done, let text = code.payloadStringValue, text.hasPrefix("amonhen-pair:") else { continue }
                done = true
                found(text)
            }
        }
    }
}
