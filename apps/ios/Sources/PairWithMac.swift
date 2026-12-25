import AmonhenKit
import SwiftUI
import UIKit
import VisionKit
import os

/// ペアリングした Mac（docs/ios.md の「Pairing with a Mac」）。この端末に許されたリポジトリの一覧を、その Mac に SSH で
/// つないで読み直す（`amonhen-paired places`）。最後に読んだものを覚えておき、Repositories に Mac ごとの節で出す。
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
        /// Mac ごとの鍵と、Mac の門番（`command=`）でつなぐ。前の版でペアリングしたもの（この端末の共通の鍵で、
        /// 制限なしでつないでいた）は nil で、ペアリングし直すまで開かない。
        var gate: Bool?
        /// Mac がこの端末に伝えた SSH 先なら、その Mac（`host`）。Mac を通さず、Mac の鍵で SSH 先の門番に直接つなぐ。
        var parent: String?
        /// `parent` が伝えたホストの鍵（known_hosts に足したもの）。
        var hostKeys: [String]?
    }

    private(set) var macs: [Mac] = []
    private var reading: Set<String> = []
    private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("paired-macs.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.file), let read = try? JSONDecoder().decode([Mac].self, from: data) {
            macs = read
        }
        Self.publish(macs)
    }

    /// 裏のスレッド（SSH でつなぐ所）から見る、ペアリングした Mac と、門番でつなぐか。
    private static let gates = OSAllocatedUnfairLock(initialState: [String: (host: String, on: Bool)]())

    private static func publish(_ macs: [Mac]) {
        let read = Dictionary(macs.map { ($0.host, (host: $0.parent ?? $0.host, on: $0.gate == true)) }, uniquingKeysWith: { a, _ in a })
        gates.withLock { $0 = read }
    }

    /// `location` がペアリングした Mac（か、Mac が伝えた SSH 先）なら、鍵を持つ Mac の名前と、門番でつなぐか。
    static func gate(for location: String) -> (host: String, on: Bool)? {
        _ = shared
        guard let host = Session.authority(of: SSHHosts.splitVia(location).location) else { return nil }
        return gates.withLock { $0[host] }
    }

    private func save() {
        Self.publish(macs)
        if let data = try? JSONEncoder().encode(macs) { try? data.write(to: Self.file, options: .atomic) }
        NotificationCenter.default.post(name: Self.changed, object: nil)
    }

    func isReading(_ host: String) -> Bool { reading.contains(host) }

    /// ペアリングできた Mac を覚え、ホストの鍵を known_hosts に足して、候補を読みに行く。
    func paired(_ reply: Pairing.Reply) {
        let host = Self.host(user: reply.user, host: reply.host, port: reply.port)
        KnownHosts.add(host: reply.host, port: reply.port, keys: reply.hostKeys)
        if !SSHHosts.added.contains(host) { SSHHosts.added.append(host) }
        if let i = macs.firstIndex(where: { $0.host == host }) { macs[i].gate = true; macs[i].parent = nil } else { macs.append(Mac(host: host, gate: true)) }
        Session.shared.forgetConnection(pairedWith: host)
        save()
        refresh(host)
    }

    /// Mac の名前（`user@host:port`。22 番なら番号なし）。鍵もこの名前ごとに持つ。
    static func host(user: String, host: String, port: Int) -> String {
        let authority = port == 22 ? "\(user)@\(host)" : "\(user)@\(host):\(port)"
        return SSHHosts.normalize(authority) ?? authority
    }

    /// 外す（この端末の覚えと鍵。Mac の authorized_keys の行と許可は Mac の Settings で消す）。
    func forget(_ host: String) {
        guard let mac = macs.first(where: { $0.host == host }) else { return }
        macs.removeAll { $0.host == host || $0.parent == host }
        save()
        // Mac が伝えた SSH 先は、Mac の鍵を使う。
        guard mac.parent == nil else { return }
        Session.shared.forgetConnection(pairedWith: host)
        DeviceKeys.forget(pairedWith: host)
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
                    let added = macs[i].parent == nil ? setHosts(Self.hosts(from: data), of: host) : []
                    save()
                    for host in added { refresh(host) }
                case let .failure(error):
                    macs[i].failure = "\(error)"
                    save()
                }
            }
        }
    }

    /// Mac が伝えた、この端末が直接つなぐ SSH 先。
    struct Host: Decodable, Equatable {
        var user: String
        var host: String
        var port: Int
        var hostKeys: [String]
    }

    static func hosts(from data: Data) -> [Host] {
        struct Places: Decodable { var hosts: [Host]? }
        return (try? JSONDecoder().decode(Places.self, from: data))?.hosts ?? []
    }

    /// `mac` が伝えた SSH 先を、今の一覧にそろえる。新しく足したものを返す。この端末でもうペアリングしている・別の Mac が
    /// 伝えたものは、そのまま（鍵は 1 つの組だけを使う）。
    private func setHosts(_ hosts: [Host], of mac: String) -> [String] {
        let named = hosts.map { (name: Self.host(user: $0.user, host: $0.host, port: $0.port), host: $0) }
        macs.removeAll { child in child.parent == mac && !named.contains { $0.name == child.host } }
        var added: [String] = []
        for (name, host) in named {
            if let known = macs.first(where: { $0.host == name }) {
                guard known.parent == mac else { continue }
            } else {
                // Mac の節のすぐ後に並べる。
                let at = (macs.lastIndex { $0.host == mac || $0.parent == mac } ?? macs.count - 1) + 1
                macs.insert(Mac(host: name, gate: true, parent: mac), at: at)
                added.append(name)
            }
            // Mac が前と違う鍵を伝えたら、前に Mac から足した鍵だけを入れ替える（自分で確かめた鍵は残す）。
            guard let i = macs.firstIndex(where: { $0.host == name }), macs[i].hostKeys != host.hostKeys else { continue }
            KnownHosts.remove(host: host.host, port: host.port, keys: macs[i].hostKeys ?? [])
            KnownHosts.add(host: host.host, port: host.port, keys: host.hostKeys)
            macs[i].hostKeys = host.hostKeys
        }
        return added
    }

    /// `amonhen-paired places` の JSON から、この Mac を SSH 先にした場所（お気に入り、そのほかの順。重ならない）。
    static func candidates(from data: Data, host: String) -> ([String], [String: String]) {
        struct Places: Decodable {
            struct Bookmark: Decodable { var path: String; var name: String?; var favorite: Bool? }
            var bookmarks: [Bookmark]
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
        return (out, names)
    }

    /// Mac の中のパス `path` を、この端末から開く場所に。Mac から見た別の SSH 先は、Mac を中継しないので nil。
    static func location(of path: String, on host: String) -> String? {
        path.hasPrefix("/") ? SSHHosts.location(host) + path : nil
    }
}

/// この端末が信頼する SSH 先の鍵（Application Support の `known_hosts`。`Session` が確かめるのに使う）。
enum KnownHosts {
    static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("known_hosts")
    }

    /// `add` で足した鍵の行を除く。
    static func remove(host: String, port: Int, keys: [String]) {
        let name = port == 22 ? host : "[\(host)]:\(port)"
        let old = Set(keys.map { "\(name) \($0)" })
        guard !old.isEmpty, let existing = try? String(contentsOf: file, encoding: .utf8) else { return }
        let lines = existing.split(separator: "\n").map(String.init).filter { !old.contains($0) }
        try? lines.map { $0 + "\n" }.joined().write(to: file, atomically: true, encoding: .utf8)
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

/// Repositories の「Pair with a Mac…」: Mac のアプリの QR を読み、名前を決めて、Mac の利用者がこの端末の鍵を足すのを待つ。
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
    /// この端末の公開鍵（指紋を Mac の画面と見比べる）。
    @State private var publicKeys: [String] = []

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
                Text("Amon Hen on the Mac shows the lines to add to ~/.ssh/authorized_keys. Check that it shows these fingerprints, add the lines, then choose Done.")
                    .multilineTextAlignment(.center).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(publicKeys, id: \.self) { key in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(key.split(separator: " ").first.map(String.init) ?? "")
                            Text(DeviceKeys.fingerprint(key))
                        }
                    }
                }
                .font(.caption.monospaced())
            }
            .padding()
        case let .paired(host):
            VStack(spacing: 16) {
                Image(systemName: "checkmark.circle").font(.system(size: 56)).foregroundStyle(.green)
                Text(L("Paired with %@", "\(host)")).font(.headline)
                Text("Its repositories are listed under its name in Repositories. Choose which ones this device can open in Amon Hen on the Mac: Settings > Git > iPhone & iPad.")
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
            // 前の版と新しい版は、鍵の行の形が違うのでペアリングできない。
            if text.hasPrefix("amonhen-pair:") { step = .failed(L("This code is from another version of Amon Hen. Update Amon Hen on the Mac and on this device.")) }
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
                // この Mac だけの鍵。
                let host = PairedMacs.host(user: invitation.user, host: invitation.host, port: invitation.port)
                let keys = try DeviceKeys.keys(pairedWith: host).map(\.publicKey)
                await MainActor.run { publicKeys = keys }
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
