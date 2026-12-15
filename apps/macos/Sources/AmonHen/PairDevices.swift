import AmonhenKit
import AppKit
import CoreImage.CIFilterBuiltins
import CryptoKit
import SwiftUI
import SystemConfiguration

/// この Mac を SSH 先として iPhone・iPad とペアリングする（docs/ios.md の「Pairing with a Mac」）。
///
/// ペアリングした端末は `~/.ssh/authorized_keys` の、コメントが `amonhen:<端末の名前>` の行。別の一覧は持たない
/// （`authorized_keys` が正。手で消せばペアリングも消える）。
enum PairedDevices {
    static let marker = "amonhen:"

    struct Device: Identifiable, Equatable {
        var name: String
        /// その端末の行（鍵の種類と本体）。
        var keys: [String]
        var id: String { name }
    }

    static var authorizedKeys: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/authorized_keys")
    }

    /// ペアリングした端末（`authorized_keys` に出てくる順）。
    static func devices() -> [Device] {
        guard let text = try? String(contentsOf: authorizedKeys, encoding: .utf8) else { return [] }
        var devices: [Device] = []
        for line in text.split(separator: "\n") {
            guard let (key, name) = parse(String(line)) else { continue }
            if let i = devices.firstIndex(where: { $0.name == name }) {
                devices[i].keys.append(key)
            } else {
                devices.append(Device(name: name, keys: [key]))
            }
        }
        return devices
    }

    /// `<種類> <本体> amonhen:<名前>` の行なら、`<種類> <本体>` と名前。
    static func parse(_ line: String) -> (key: String, name: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.hasPrefix("#") else { return nil }
        let parts = trimmed.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
        guard parts.count == 3, parts[2].hasPrefix(marker) else { return nil }
        let name = String(parts[2].dropFirst(marker.count))
        guard !name.isEmpty else { return nil }
        return ("\(parts[0]) \(parts[1])", name)
    }

    /// 端末の名前を、行に書ける形に（空白・改行をつなぐ）。
    static func clean(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0.isWhitespace || $0.isNewline })
        let joined = words.joined(separator: "-")
        return joined.isEmpty ? "device" : String(joined.prefix(64))
    }

    /// 端末の鍵を足す。同じ名前の端末の前の鍵は置き換える。この Mac の sshd が知らない種類の鍵は足さない。
    /// 足した鍵の行を返す。
    @discardableResult
    static func add(device: String, keys: [String]) throws -> [String] {
        let name = clean(device)
        let known = supportedKeyTypes()
        let lines = keys.compactMap { key -> String? in
            let parts = key.split(separator: " ")
            guard parts.count >= 2, Data(base64Encoded: String(parts[1])) != nil else { return nil }
            guard known.isEmpty || known.contains(String(parts[0])) else { return nil }
            return "\(parts[0]) \(parts[1]) \(marker)\(name)"
        }
        guard !lines.isEmpty else {
            throw Pairing.Failure(L("None of the device’s keys can be used with this Mac’s SSH."))
        }
        try edit { existing in
            existing.filter { parse($0)?.name != name } + lines
        }
        return lines
    }

    /// 端末を外す（その行を消す）。
    static func remove(_ name: String) throws {
        try edit { existing in existing.filter { parse($0)?.name != name } }
    }

    /// `authorized_keys` を行ごとに書き換える（`~/.ssh` は 700、ファイルは 600。置き換えて書く）。
    private static func edit(_ change: ([String]) -> [String]) throws {
        let fm = FileManager.default
        let dir = authorizedKeys.deletingLastPathComponent()
        if !fm.fileExists(atPath: dir.path) {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let text = (try? String(contentsOf: authorizedKeys, encoding: .utf8)) ?? ""
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" { lines.removeLast() }
        let changed = change(lines)
        let out = changed.isEmpty ? "" : changed.joined(separator: "\n") + "\n"
        let temporary = dir.appendingPathComponent(".authorized_keys.amonhen-\(UUID().uuidString)")
        try Data(out.utf8).write(to: temporary)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        _ = try fm.replaceItemAt(authorizedKeys, withItemAt: temporary)
    }

    /// この Mac の ssh が知っている鍵の種類（`ssh -Q key`）。分からなければ空（そのときは選ばない）。
    static func supportedKeyTypes() -> Set<String> {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-Q", "key"]
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return [] }
        return Set(String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init))
    }

    /// この Mac の SSH のホストの鍵（端末が known_hosts に足す）。
    static func hostKeys() -> [String] {
        ["ed25519", "ecdsa", "rsa"].compactMap { kind in
            guard let text = try? String(contentsOfFile: "/etc/ssh/ssh_host_\(kind)_key.pub", encoding: .utf8) else { return nil }
            let parts = text.split(separator: " ")
            return parts.count >= 2 ? "\(parts[0]) \(parts[1])" : nil
        }
    }

    /// 端末がつなぐ名前（`<ローカルホスト名>.local`）。
    static func hostName() -> String {
        if let name = SCDynamicStoreCopyLocalHostName(nil) as String?, !name.isEmpty { return "\(name).local" }
        return ProcessInfo.processInfo.hostName
    }

    /// 「リモートログイン」が入っているか（この Mac の 22 番につながるか）。
    static func remoteLoginEnabled() -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(22).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return result == 0
    }

    /// System Settings の「共有」（リモートログインのスイッチがある）。
    static func openSharingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Sharing-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 公開鍵の行の指紋（`SHA256:…`）。
    static func fingerprint(_ key: String) -> String {
        let parts = key.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return "" }
        return "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

// MARK: - ペアリングの窓

/// File > Pair iPhone or iPad…: QR を出し、来た端末を受け入れるか聞く。
@MainActor
final class PairDevicesWindowController: NSWindowController, NSWindowDelegate {
    static var shared: PairDevicesWindowController?

    private let model = PairDevicesModel()

    static func show() {
        let controller = shared ?? PairDevicesWindowController()
        shared = controller
        controller.model.start()
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
    }

    private init() {
        let host = NSHostingController(rootView: PairDevicesView(model: model))
        host.sizingOptions = [.preferredContentSize]
        let window = NSWindow(contentViewController: host)
        window.title = L("Pair iPhone or iPad")
        window.styleMask = [.titled, .closable]
        super.init(window: window)
        window.delegate = self
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        model.stop()
        Self.shared = nil
    }
}

@MainActor
final class PairDevicesModel: ObservableObject {
    enum State: Equatable {
        /// リモートログインが切れている。
        case remoteLoginOff
        case waiting(Pairing.Invitation)
        /// 端末が来た。利用者の答えを待つ。
        case asking(Pairing.Hello)
        case paired(String)
        case expired
        case failed(String)
    }

    @Published var state: State = .expired
    private var listener: Pairing.Listener?
    private var answer: CheckedContinuation<Bool, Never>?
    private var timer: Timer?

    func start() {
        stop()
        guard PairedDevices.remoteLoginEnabled() else {
            state = .remoteLoginOff
            return
        }
        let invitation = Pairing.Invitation.make(host: PairedDevices.hostName(), user: NSUserName())
        do {
            listener = try Pairing.Listener(
                invitation: invitation,
                answer: { [weak self] hello in await self?.ask(hello, invitation: invitation) ?? Self.declined(invitation) },
                done: { [weak self] hello, reply in
                    Task { @MainActor in
                        guard let self else { return }
                        if reply.accepted {
                            self.stopListening()
                            self.state = .paired(PairedDevices.clean(hello.device))
                            NotificationCenter.default.post(name: PairDevicesModel.changed, object: nil)
                        } else if case .asking = self.state {
                            self.state = .waiting(invitation)
                        }
                    }
                },
                failed: { [weak self] message in
                    Task { @MainActor in self?.state = .failed(message) }
                })
            state = .waiting(invitation)
            timer = Timer.scheduledTimer(withTimeInterval: Pairing.lifetime, repeats: false) { [weak self] _ in
                Task { @MainActor in
                    guard let self, case .waiting = self.state else { return }
                    self.stopListening()
                    self.state = .expired
                }
            }
        } catch {
            state = .failed("\(error)")
        }
    }

    static let changed = Notification.Name("PairDevicesModel.changed")

    func stop() {
        stopListening()
        answer?.resume(returning: false)
        answer = nil
    }

    private func stopListening() {
        listener?.cancel()
        listener = nil
        timer?.invalidate()
        timer = nil
    }

    nonisolated static func declined(_ invitation: Pairing.Invitation, message: String? = nil) -> Pairing.Reply {
        Pairing.Reply(accepted: false, message: message ?? "The pairing was declined on the Mac.",
                      host: invitation.host, user: invitation.user, port: invitation.port, hostKeys: [])
    }

    /// 端末が来た: 利用者に聞き、受け入れたら鍵を足す。
    private func ask(_ hello: Pairing.Hello, invitation: Pairing.Invitation) async -> Pairing.Reply {
        state = .asking(hello)
        NSApp.activate()
        let allowed = await withCheckedContinuation { answer = $0 }
        answer = nil
        guard allowed else {
            state = .waiting(invitation)
            return Self.declined(invitation)
        }
        do {
            try PairedDevices.add(device: hello.device, keys: hello.keys)
        } catch {
            state = .failed("\(error)")
            return Self.declined(invitation, message: "\(error)")
        }
        return Pairing.Reply(accepted: true, host: invitation.host, user: invitation.user, port: invitation.port,
                             hostKeys: PairedDevices.hostKeys())
    }

    func respond(_ allowed: Bool) {
        answer?.resume(returning: allowed)
        answer = nil
    }
}

struct PairDevicesView: View {
    @ObservedObject var model: PairDevicesModel

    var body: some View {
        VStack(spacing: 16) {
            switch model.state {
            case .remoteLoginOff:
                Image(systemName: "network.slash").font(.system(size: 40)).foregroundStyle(.secondary)
                Text(L("Turn on Remote Login")).font(.headline)
                Text(L("An iPhone or iPad opens this Mac’s repositories over SSH. Turn on Remote Login in System Settings > General > Sharing, then try again."))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L("Open Sharing Settings")) { PairedDevices.openSharingSettings() }
                    Button(L("Try Again")) { model.start() }.keyboardShortcut(.defaultAction)
                }
            case let .waiting(invitation):
                Text(L("Scan this code in Amon Hen on your iPhone or iPad")).font(.headline)
                QRCodeImage(text: invitation.url).frame(width: 240, height: 240)
                Text(L("Signs in to this Mac as %@ over SSH (%@). Both must be on the same network. The code works once, for five minutes.",
                       invitation.user, invitation.host))
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            case let .asking(hello):
                Image(systemName: "iphone").font(.system(size: 40)).foregroundStyle(.secondary)
                Text(L("Allow “%@” to open this Mac’s repositories?", PairedDevices.clean(hello.device))).font(.headline)
                    .multilineTextAlignment(.center)
                Text(L("Its keys are added to ~/.ssh/authorized_keys, so it can sign in as %@ over SSH. You can remove it in Settings > Git > Local > iPhone & iPad.", NSUserName()))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(hello.keys, id: \.self) { key in
                        Text("\(key.split(separator: " ").first.map(String.init) ?? "")  \(PairedDevices.fingerprint(key))")
                            .font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button(L("Don’t Allow")) { model.respond(false) }.keyboardShortcut(.cancelAction)
                    Button(L("Allow")) { model.respond(true) }.keyboardShortcut(.defaultAction)
                }
            case let .paired(name):
                Image(systemName: "checkmark.circle").font(.system(size: 40)).foregroundStyle(.green)
                Text(L("Paired with “%@”", name)).font(.headline)
                Button(L("Pair Another Device")) { model.start() }
            case .expired:
                Text(L("The code has expired.")).font(.headline)
                Button(L("Show a New Code")) { model.start() }.keyboardShortcut(.defaultAction)
            case let .failed(message):
                Text(message).foregroundStyle(.red).multilineTextAlignment(.center)
                Button(L("Try Again")) { model.start() }
            }
        }
        .padding(24)
        .frame(width: 400)
    }
}

/// 文字列の QR（くっきり見えるよう、拡大は補間しない）。
struct QRCodeImage: View {
    let text: String

    var body: some View {
        if let image = Self.make(text) {
            Image(nsImage: image).interpolation(.none).resizable().scaledToFit()
        }
    }

    static func make(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

// MARK: - Settings > Git > Local > iPhone & iPad

struct PairedDevicesPage: View {
    @State private var devices: [PairedDevices.Device] = []
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                if devices.isEmpty {
                    Text(L("No iPhone or iPad is paired with this Mac.")).foregroundStyle(.secondary)
                }
                ForEach(devices) { device in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name)
                            Text(device.keys.compactMap { $0.split(separator: " ").first.map(String.init) }.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L("Remove")) { remove(device) }
                    }
                }
            } footer: {
                Text(L("Paired devices sign in to this Mac over SSH with their own keys (lines marked amonhen: in ~/.ssh/authorized_keys)."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red) }
            Button(L("Pair iPhone or iPad…")) { PairDevicesWindowController.show() }
        }
        .formStyle(.grouped)
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: PairDevicesModel.changed)) { _ in reload() }
    }

    private func reload() { devices = PairedDevices.devices() }

    private func remove(_ device: PairedDevices.Device) {
        do {
            try PairedDevices.remove(device.name)
            error = nil
        } catch {
            self.error = "\(error)"
        }
        reload()
    }
}
