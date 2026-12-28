import AmonhenKit
import AppKit
import CoreImage.CIFilterBuiltins
import CryptoKit
import SwiftUI
import SystemConfiguration

/// この Mac を SSH 先として iPhone・iPad とペアリングする（docs/ios.md の「Pairing with a Mac」）。
///
/// ペアリングした端末は `~/.ssh/authorized_keys` の、コメントが `amonhen:<端末の名前>` の行。別の一覧は持たない
/// （`authorized_keys` が正。手で消せばペアリングも消える）。アプリはこのファイルを読むだけで、書かない。足す行・消す行と
/// コマンドを見せて、利用者に頼む。
///
/// 行には `restrict,command="'<エンジン>' paired <端末の鍵の指紋>"` を付ける。sshd は端末が何を頼んでもこのエンジンの
/// 門番だけを起動し、門番は `PairedAccess`（`paired.json`）で許したリポジトリだけを開く。
enum PairedDevices {
    static let marker = "amonhen:"

    struct Device: Identifiable, Equatable {
        var name: String
        /// その端末の鍵（種類と本体）。
        var keys: [String]
        /// `authorized_keys` にある行そのまま。
        var lines: [String]
        /// 行の `command=`（門番）。どの行にも同じ門番が付いているときだけ。なければ、端末はどのコマンドも実行できる。
        var gate: Gate?
        var id: String { name }
    }

    /// 行の `command=` が起動する門番。
    struct Gate: Equatable {
        /// エンジンの絶対パス。
        var engine: String
        /// 許可の一覧での端末の ID（端末の鍵の指紋）。
        var id: String

        /// 行のオプション。
        var options: String { "restrict,command=\"'\(engine)' paired \(id)\"" }

        init(engine: String, id: String) {
            self.engine = engine
            self.id = id
        }

        /// `options` と同じ形のときだけ（ほかのオプションが付いた行は、門番の行とみなさない）。
        init?(options: String) {
            let head = "restrict,command=\"'", middle = "' paired ", tail = "\""
            guard options.hasPrefix(head), options.hasSuffix(tail), let at = options.range(of: middle) else { return nil }
            self.init(engine: String(options[..<at.lowerBound].dropFirst(head.count)),
                      id: String(options[at.upperBound...].dropLast(tail.count)))
            guard Self.isUsable(engine: engine), (engine as NSString).lastPathComponent.hasPrefix("amonhen"),
                  PairedDevices.isFingerprint(id) else { return nil }
        }

        /// 引用符・`\\`・制御文字のあるパスは、sshd とシェルの 2 重の引用にそのまま書けないので使わない。
        static func isUsable(engine: String) -> Bool {
            engine.hasPrefix("/") && !engine.unicodeScalars.contains { "'\"\\".unicodeScalars.contains($0) || $0.value < 0x20 || $0.value == 0x7F }
        }
    }

    /// 鍵の指紋（`SHA256:` と base64 の 43 文字）の形か。
    static func isFingerprint(_ id: String) -> Bool {
        id.hasPrefix("SHA256:") && id.count == 50
            && id.dropFirst(7).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/") }
    }

    static var authorizedKeys: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh/authorized_keys")
    }

    /// `authorized_keys` の行。ファイルがなければ空、読めなければ失敗（空とは分ける）。
    static func read() throws -> [String] {
        guard FileManager.default.fileExists(atPath: authorizedKeys.path) else { return [] }
        // UTF-8 でない文字（ほかの行のコメントなど）があっても読む。
        return String(decoding: try Data(contentsOf: authorizedKeys), as: UTF8.self)
            .split(whereSeparator: \.isNewline).map(String.init)
    }

    /// ペアリングした端末（`lines` に出てくる順）。
    static func devices(in lines: [String]) -> [Device] {
        var devices: [Device] = []
        for line in lines {
            guard let (key, name) = parse(line) else { continue }
            let gate = entry(line).flatMap { Gate(options: $0.options) }
            if let i = devices.firstIndex(where: { $0.name == name }) {
                devices[i].keys.append(key)
                devices[i].lines.append(line)
                if devices[i].gate != gate { devices[i].gate = nil }
            } else {
                devices.append(Device(name: name, keys: [key], lines: [line], gate: gate))
            }
        }
        return devices
    }

    /// `[<オプション>] <種類> <本体> amonhen:<名前>` の行なら、`<種類> <本体>` と名前。
    static func parse(_ line: String) -> (key: String, name: String)? {
        guard let (_, key, comment) = entry(line), comment.hasPrefix(marker) else { return nil }
        let name = String(comment.dropFirst(marker.count))
        return name.isEmpty ? nil : (key, name)
    }

    /// `authorized_keys` の 1 行のオプション・鍵（`<種類> <本体>`）・コメント。先頭のオプション（`restrict`、`command="…"`）は
    /// 引用符の中の空白を数えずに読み飛ばす。鍵の行でなければ nil。
    static func entry(_ line: String) -> (options: String, key: String, comment: String)? {
        var rest = Substring(line.trimmingCharacters(in: .whitespaces))
        guard !rest.hasPrefix("#") else { return nil }
        func word() -> String {
            var quoted = false, escaped = false
            var end = rest.startIndex
            while end < rest.endIndex {
                let c = rest[end]
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { quoted.toggle() }
                else if !quoted, c == " " || c == "\t" { break }
                end = rest.index(after: end)
            }
            let out = String(rest[..<end])
            rest = rest[end...].drop { $0 == " " || $0 == "\t" }
            return out
        }
        var kind = word()
        var options = ""
        if !isKeyType(kind) { options = kind; kind = word() }
        guard isKeyType(kind) else { return nil }
        let body = word()
        guard !body.isEmpty else { return nil }
        return (options, "\(kind) \(body)", String(rest))
    }

    /// 鍵の種類の名前か（`ssh-ed25519`・`ecdsa-sha2-nistp256`・`sk-ssh-ed25519@openssh.com` など）。
    static func isKeyType(_ word: String) -> Bool {
        ["ssh-", "ecdsa-", "sk-"].contains { word.hasPrefix($0) }
            && word.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-.@".contains($0)) }
    }

    /// 端末の名前を、行とコマンドに書ける形に。名前は端末が送ってくるもので、利用者がターミナルにペーストする
    /// コマンドに入るので、文字・数字・`-_.` のほか（引用符・空白・制御文字など）は `-` にする。
    static func clean(_ name: String) -> String {
        let words = name.unicodeScalars.split { !(CharacterSet.alphanumerics.contains($0) || "-_.".unicodeScalars.contains($0)) }
        let joined = words.map { String($0) }.joined(separator: "-")
        return joined.isEmpty ? "device" : String(joined.prefix(64))
    }

    /// 足してもらう行。
    struct Addition: Equatable {
        /// 行のコメントに付ける名前。
        var name: String
        /// 足す行（端末の鍵のうち、この Mac の sshd が使えるもの）。
        var lines: [String]
        /// 行の鍵（種類と本体）。
        var keys: [String]
        var gate: Gate
    }

    /// 端末の鍵を `authorized_keys` の行にする。`restrict` で端末（TTY）・転送を止め、`command=` で `engine` の門番だけを
    /// 動かす。別の鍵の端末が同じ名前なら、名前に番号を付ける。
    /// `id` は、もうペアリングしてある端末の ID（SSH 先にも同じ ID で足す）。
    static func addition(device: String, keys: [String], existing: [String], supported: Set<String>,
                         engine: String, id: String? = nil) throws -> Addition {
        guard Gate.isUsable(engine: engine) else {
            throw Pairing.Failure(L("The path of Amon Hen’s engine can’t be written in ~/.ssh/authorized_keys: %@. Move Amon Hen to the Applications folder and try again.", engine))
        }
        let usable = keys.compactMap { key -> String? in
            let parts = key.split(separator: " ")
            guard parts.count >= 2, isKeyType(String(parts[0])), let body = Data(base64Encoded: String(parts[1])),
                  supported.isEmpty || supported.contains(String(parts[0])) else { return nil }
            return "\(parts[0]) \(body.base64EncodedString())"
        }
        guard !usable.isEmpty else {
            throw Pairing.Failure(id == nil ? L("None of the device’s keys can be used with this Mac’s SSH.")
                : L("None of the device’s keys can be used with the host’s SSH."))
        }
        let devices = devices(in: existing)
        let base = clean(device)
        var name = base
        var number = 2
        while let other = devices.first(where: { $0.name == name }), !other.keys.contains(where: usable.contains) {
            name = "\(base)-\(number)"
            number += 1
        }
        // 端末の鍵のどれでも同じ ID にする。最後の鍵（ed25519）は、どの版の sshd でも使える。
        let gate = Gate(engine: engine, id: id ?? fingerprint(usable[usable.count - 1]))
        return Addition(name: name, lines: usable.map { "\(gate.options) \($0) \(marker)\(name)" }, keys: usable, gate: gate)
    }

    /// 足してもらう鍵の、`authorized_keys` での様子。
    struct Progress: Equatable {
        /// 門番の付いた行がある鍵。
        var present: Set<String> = []
        /// 同じ鍵の、門番の付いていない（か、別のエンジンの）行。sshd は先に合った行を使うので、消してもらう。
        var stale: [String] = []
        var ready: Bool { !present.isEmpty && stale.isEmpty }
    }

    static func progress(_ addition: Addition, in lines: [String]) -> Progress {
        var progress = Progress()
        for line in lines {
            guard let entry = entry(line), addition.keys.contains(entry.key) else { continue }
            if entry.options == addition.gate.options { progress.present.insert(entry.key) } else { progress.stale.append(line) }
        }
        return progress
    }

    /// 行を足すコマンド。前の行が改行で終わっていなくてもつながらないよう、空行を挟む。
    static func addCommand(_ lines: [String]) -> String {
        let quoted = ([""] + lines).map { "'\($0.replacingOccurrences(of: "'", with: "'\\''"))'" }.joined(separator: " ")
        return "mkdir -p -m 700 ~/.ssh && printf '%s\\n' \(quoted) >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"
    }

    /// 鍵の行を消すコマンド。控え（`authorized_keys.bak`）を取り、ファイルはその場で書く（権限とリンクが残る）。
    static func removeCommand(_ keys: [String]) -> String {
        let patterns = keys.map { "-e '\($0)'" }.joined(separator: " ")
        return "cp -p ~/.ssh/authorized_keys ~/.ssh/authorized_keys.bak && grep -vF \(patterns) ~/.ssh/authorized_keys.bak > ~/.ssh/authorized_keys"
    }

    /// `lines` と同じ行だけを消すコマンド（同じ鍵の、ほかの行は残す）。
    static func removeLinesCommand(_ lines: [String]) -> String {
        let patterns = lines.map { "-e '\($0.replacingOccurrences(of: "'", with: "'\\''"))'" }.joined(separator: " ")
        return "cp -p ~/.ssh/authorized_keys ~/.ssh/authorized_keys.bak && grep -vxF \(patterns) ~/.ssh/authorized_keys.bak > ~/.ssh/authorized_keys"
    }

    /// `command` を SSH 先 `host`（`user@host:port`）で動かす、この Mac のコマンド。
    static func onHost(_ host: String, _ command: String) -> String {
        let target = HostAccess.target(host)
        let quoted = "'" + command.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return "ssh " + (target.port.map { "-p \($0) " } ?? "") + "'\(target.destination)' \(quoted)"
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
        /// 端末が来た。利用者が `authorized_keys` に行を足すのを待つ。
        case adding(PairedDevices.Addition)
        case paired(PairedDevices.Addition)
        case expired
        case failed(String)
    }

    @Published var state: State = .expired
    /// 足してもらう鍵の、`authorized_keys` での様子。
    @Published var progress = PairedDevices.Progress()
    /// `authorized_keys` を読めない理由。
    @Published var unreadable: String?
    private var listener: Pairing.Listener?
    private enum Answer { case added, cancelled, gone }
    private var answer: CheckedContinuation<Answer, Never>?
    private var watch: Timer?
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
                            if case let .adding(addition) = self.state { self.state = .paired(addition) }
                            NotificationCenter.default.post(name: PairDevicesModel.changed, object: nil)
                        }
                    }
                },
                gone: { [weak self] in Task { @MainActor in self?.deviceGone() } },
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
        respond(.cancelled)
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

    /// 端末が来た: 足す行を見せ、利用者が `authorized_keys` に足すのを待つ（アプリは書かない）。
    private func ask(_ hello: Pairing.Hello, invitation: Pairing.Invitation) async -> Pairing.Reply {
        let addition: PairedDevices.Addition
        // もうペアリングしてある端末（同じ鍵）なら、許したリポジトリを残す。
        let known: Bool
        do {
            let existing = try PairedDevices.read()
            addition = try PairedDevices.addition(device: hello.device, keys: hello.keys, existing: existing,
                                                  supported: PairedDevices.supportedKeyTypes(), engine: PairedAccess.engine())
            known = PairedDevices.devices(in: existing).contains { $0.gate?.id == addition.gate.id }
        } catch {
            state = .failed("\(error)")
            return Self.declined(invitation, message: "\(error)")
        }
        state = .adding(addition)
        check(addition)
        watch = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check(addition) }
        }
        NSApp.activate()
        let result = await withCheckedContinuation { answer = $0 }
        watch?.invalidate()
        watch = nil
        switch result {
        case .added:
            do {
                // 行だけを手で消した端末の、前の許可を引き継がない。
                if !known { try await PairedAccess.revoke(addition.gate.id) }
                try await PairedAccess.setName(addition.name, of: addition.gate.id)
            } catch {
                stopListening()
                state = .failed("\(error)")
                return Self.declined(invitation, message: "\(error)")
            }
            return Pairing.Reply(accepted: true, host: invitation.host, user: invitation.user, port: invitation.port,
                                 hostKeys: PairedDevices.hostKeys())
        case .cancelled:
            if invitation.isExpired() { stopListening(); state = .expired } else { state = .waiting(invitation) }
        case .gone:
            stopListening()
            state = .failed(L("The device stopped waiting. Pair it again; a line you already added is used as it is."))
        }
        return Self.declined(invitation)
    }

    /// `authorized_keys` を読み直し、足してもらう鍵があるかを見る。
    private func check(_ addition: PairedDevices.Addition) {
        guard case .adding(addition) = state else { return }
        do {
            let found = PairedDevices.progress(addition, in: try PairedDevices.read())
            if found != progress { progress = found }
            if unreadable != nil { unreadable = nil }
        } catch {
            progress = .init()
            unreadable = error.localizedDescription
        }
    }

    /// Done: 押した時点でもう一度確かめる。
    func done(_ addition: PairedDevices.Addition) {
        check(addition)
        if progress.ready { respond(.added) }
    }

    func cancel() { respond(.cancelled) }

    /// 答える前に端末が切った。答えた後なら、答えが届かなかった。
    private func deviceGone() {
        if answer != nil { respond(.gone) } else if case .adding = state {
            stopListening()
            state = .failed(L("The device stopped waiting. Pair it again; a line you already added is used as it is."))
        }
    }

    private func respond(_ value: Answer) {
        answer?.resume(returning: value)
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
            case let .adding(addition):
                Image(systemName: "iphone").font(.system(size: 40)).foregroundStyle(.secondary)
                Text(L("Add the keys of “%@” to this Mac", addition.name)).font(.headline)
                    .multilineTextAlignment(.center)
                Text(L("Amon Hen doesn’t change ~/.ssh/authorized_keys. To allow this device, add these lines yourself: run the command in Terminal, or paste the lines into the file."))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                AuthorizedKeysLines(lines: addition.lines, command: PairedDevices.addCommand(addition.lines))
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("Check that the device shows the same fingerprints:")).font(.callout)
                    ForEach(addition.keys, id: \.self) { key in
                        Label("\(key.split(separator: " ").first.map(String.init) ?? "")\n\(PairedDevices.fingerprint(key))",
                              systemImage: model.progress.present.contains(key) ? "checkmark.circle.fill" : "circle")
                            .font(.caption.monospaced())
                            .foregroundStyle(model.progress.present.contains(key) ? .green : .secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(L("With these lines, the device’s keys can only start Amon Hen’s engine, which opens only the repositories you choose next. They can’t run other commands or sign in to other hosts."))
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                if let unreadable = model.unreadable {
                    Text(L("Can’t read ~/.ssh/authorized_keys: %@", unreadable)).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                } else if !model.progress.stale.isEmpty {
                    Text(L("The file also has lines with the same keys that don’t have this limit, or that start another copy of Amon Hen. Delete them:"))
                        .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    AuthorizedKeysLines(lines: model.progress.stale, command: PairedDevices.removeLinesCommand(model.progress.stale))
                } else if model.progress.present.isEmpty {
                    Text(L("Waiting for the lines in ~/.ssh/authorized_keys…")).font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button(L("Cancel")) { model.cancel() }.keyboardShortcut(.cancelAction)
                    Button(L("Done")) { model.done(addition) }.disabled(!model.progress.ready)
                }
            case let .paired(addition):
                Image(systemName: "checkmark.circle").font(.system(size: 40)).foregroundStyle(.green)
                Text(L("Paired with “%@”", addition.name)).font(.headline)
                Text(L("Choose the repositories it can open. You can change them later in Settings > Git > iPhone & iPad."))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Form { PairedRepositories(id: addition.gate.id) }.formStyle(.grouped).frame(height: 260)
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
        .frame(width: 460)
    }
}

/// `authorized_keys` に足す・から消す行と、そのコマンドのコピー。
struct AuthorizedKeysLines: View {
    let lines: [String]
    let command: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(lines, id: \.self) { line in
                // 耐量子の鍵は長いので、中ほどを省いて見せる（コピーは全体）。
                Text(line).font(.caption.monospaced()).lineLimit(3).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true).help(line)
            }
            HStack {
                Button(L("Copy Command")) { copy(command) }
                Button(L("Copy Lines")) { copy(lines.joined(separator: "\n") + "\n") }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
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
    /// 今のエンジンのパス（行のエンジンと違えば、足し直してもらう）。
    @State private var engine: String?
    @State private var removing: PairedDevices.Device?
    /// 許可の一覧にある端末（SSH 先も）。
    @State private var access: [PairedAccess.Device] = []
    @State private var addingHost: AddPairedHostSheet.Request?

    var body: some View {
        Form {
            Section {
                if devices.isEmpty {
                    Text(L("No iPhone or iPad is paired with this Mac.")).foregroundStyle(.secondary)
                }
            } header: {
                Text(L("Paired Devices"))
            } footer: {
                Text(L("Paired devices sign in to this Mac over SSH with their own keys (lines marked amonhen: in ~/.ssh/authorized_keys). They can open only the repositories listed here."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(devices) { device in
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name)
                            Text(device.keys.compactMap { $0.split(separator: " ").first.map(String.init) }.joined(separator: ", "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L("Remove…")) { removing = device }
                    }
                    if let warning = warning(device) {
                        Label(warning, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let gate = device.gate {
                    PairedRepositories(id: gate.id)
                    ForEach(hosts(gate.id)) { host in
                        PairedHostSection(id: gate.id, host: host.name, changed: reloadAccess) {
                            addingHost = .init(device: device.name, keys: device.keys, id: gate.id, host: host.name)
                        }
                    }
                    Section {
                        Button(L("Allow an SSH Host…")) {
                            addingHost = .init(device: device.name, keys: device.keys, id: gate.id, host: nil)
                        }
                    }
                }
            }
            // この Mac の行はもうないが、SSH 先の許可が残っている端末。
            ForEach(leftOver, id: \.id) { device in
                Section {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name)
                        Text(L("No longer paired with this Mac, but still on these SSH hosts.")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                ForEach(device.hosts) { host in
                    PairedHostSection(id: device.id, host: host.name, changed: {
                        // 最後の SSH 先が済んだら、覚えていた端末も消える。
                        Task { try? await PairedAccess.revoke(device.id); reloadAccess() }
                    }, add: nil)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            Button(L("Pair iPhone or iPad…")) { PairDevicesWindowController.show() }
        }
        .formStyle(.grouped)
        .onAppear { reload(); reloadAccess() }
        .onReceive(NotificationCenter.default.publisher(for: PairDevicesModel.changed)) { _ in reload(); reloadAccess() }
        // 行は利用者がほかのアプリで足し・消しするので、出ている間は読み直す。
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                reload()
            }
        }
        .sheet(item: $removing) { device in
            RemoveDeviceSheet(device: device, remaining: devices.first { $0.name == device.name }?.keys ?? [],
                              hosts: device.gate.map { hosts($0.id).map(\.name) } ?? [],
                              unreadable: error != nil) { removing = nil; reloadAccess() }
        }
        .sheet(item: $addingHost) { request in
            AddPairedHostSheet(request: request) { addingHost = nil; reloadAccess() }
        }
    }

    private func hosts(_ id: String) -> [PairedAccess.Host] { access.first { $0.id == id }?.hosts ?? [] }

    private var leftOver: [PairedAccess.Device] {
        // 読めないうちは、行がないとは言えない。
        guard error == nil else { return [] }
        let ids = Set(devices.compactMap { $0.gate?.id })
        return access.filter { !$0.hosts.isEmpty && !ids.contains($0.id) }
    }

    private func reloadAccess() {
        Task {
            do { access = try await PairedAccess.devices() } catch { self.error = "\(error)" }
        }
    }

    private func warning(_ device: PairedDevices.Device) -> String? {
        guard let gate = device.gate else {
            return L("This device can run any command on this Mac: its lines don’t limit it to Amon Hen. Remove it, then pair it again.")
        }
        guard let engine, gate.engine != engine else { return nil }
        return L("This device’s lines start %@, not this copy of Amon Hen. Remove it, then pair it again.", gate.engine)
    }

    private func reload() {
        if engine == nil { engine = try? PairedAccess.engine() }
        do {
            let read = PairedDevices.devices(in: try PairedDevices.read())
            if read != devices { devices = read }
            if error != nil { error = nil }
        } catch {
            self.error = L("Can’t read ~/.ssh/authorized_keys: %@", error.localizedDescription)
        }
    }
}

/// 端末に許したリポジトリ（1 つの節）。
struct PairedRepositories: View {
    let id: String
    /// SSH 先（`user@host:port`）。nil ならこの Mac。
    var host: String?
    @State private var repositories: [PairedAccess.Repository] = []
    @State private var error: String?
    /// スクリプトの実行を許す前に確かめるリポジトリ。
    @State private var asking: PairedAccess.Repository?
    @State private var working = false

    var body: some View {
        Section {
            if repositories.isEmpty {
                Text(L("This device can’t open any repository yet.")).foregroundStyle(.secondary)
            }
            ForEach(repositories, id: \.path) { repository in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name(repository.path))
                            Text(host == nil ? (repository.path as NSString).abbreviatingWithTildeInPath : repository.path)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                .help(repository.path)
                        }
                        Spacer()
                        Button { change { try await PairedAccess.revoke(id, path: repository.path, on: host) } } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless).help(L("Stop Allowing"))
                        .accessibilityLabel(L("Stop Allowing"))
                    }
                    Toggle(L("Allow hooks and other scripts to run"), isOn: Binding(
                        get: { repository.scripts },
                        set: { on in
                            if on { asking = repository } else {
                                change { try await PairedAccess.allow(repository.path, for: id, scripts: false, on: host) }
                            }
                        }))
                        .toggleStyle(.checkbox).font(.callout)
                }
            }
            HStack {
                Menu(L("Allow a Repository")) {
                    ForEach(candidates, id: \.self) { path in
                        Button(name(path)) { allow(path) }
                    }
                    if !candidates.isEmpty { Divider() }
                    Button(L("Choose a Folder…")) { choose() }
                }
                .fixedSize()
                if working { ProgressView().controlSize(.small) }
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        } header: {
            Text(host.map { L("Repositories It Can Open on %@", $0) } ?? L("Repositories It Can Open"))
        } footer: {
            Text(L("Submodules and worktrees in other folders are allowed one by one. Without scripts, an operation that would run a hook or a filter stops and says why."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .disabled(working)
        .task(id: id) {
            while !Task.isCancelled {
                await reload()
                // SSH 先へは、変えたときだけつなぐ。
                if host != nil { return }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .alert(L("Allow scripts in “%@”?", asking.map { name($0.path) } ?? ""),
               isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { repository in
            Button(L("Allow")) { change { try await PairedAccess.allow(repository.path, for: id, scripts: true, on: host) } }
            Button(L("Cancel"), role: .cancel) {}
        } message: { _ in
            Text(host != nil
                ? L("Hooks and filters run on the host as you. The device can edit files in the repository, so scripts it changed can run too, with access to everything you can access there.")
                : L("Hooks and filters run on this Mac as you. The device can edit files in the repository, so scripts it changed can run too, with access to everything you can access."))
        }
    }

    private func name(_ path: String) -> String {
        Bookmarks.shared.displayName(host.map { "ssh://\($0)" + (path.hasPrefix("~") ? "/" : "") + path } ?? path)
    }

    /// ブックマークと最近開いたもののうち、この Mac（か、その SSH 先）の中にあって、まだ許していないもの。
    private var candidates: [String] {
        let allowed = Set(repositories.map(\.path))
        var seen = Set<String>()
        if let host {
            return (Bookmarks.shared.data.items.map(\.path) + RecentFile.shared.paths).compactMap { location in
                guard Settings.sshHost(of: location) == host, let start = location.range(of: "ssh://\(host)")?.upperBound else { return nil }
                let path = location[start...]
                let shown = path.hasPrefix("/~") ? String(path.dropFirst()) : String(path)
                return shown.count > 1 && !allowed.contains(shown) && seen.insert(shown).inserted ? shown : nil
            }
        }
        return (Bookmarks.shared.data.items.map(\.path) + RecentFile.shared.paths).compactMap { path in
            let path = path.hasPrefix("daemon:/") ? String(path.dropFirst("daemon:".count)) : path
            guard path.hasPrefix("/") || path.hasPrefix("~") else { return nil }
            let real = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath().path
            return !allowed.contains(real) && seen.insert(real).inserted ? real : nil
        }
    }

    private func choose() {
        if let host {
            FilePicker.present(title: L("Choose a Repository on %@", host), message: L("Choose a repository this device can open."),
                               kind: .repository, host: host, initial: "~") { chosen in
                if let chosen { allow(chosen.path) }
            }
            return
        }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.message = L("Choose a repository this device can open.")
        panel.prompt = L("Allow")
        if panel.runModal() == .OK, let path = panel.url?.path { allow(path) }
    }

    private func allow(_ path: String) { change { try await PairedAccess.allow(path, for: id, scripts: false, on: host) } }

    private func change(_ body: @escaping () async throws -> Void) {
        working = true
        Task {
            do { try await body(); error = nil } catch { self.error = "\(error)" }
            await reload(keepError: true)
            working = false
        }
    }

    private func reload(keepError: Bool = false) async {
        do {
            let read = try await PairedAccess.devices(on: host).first { $0.id == id }?.repositories ?? []
            if read != repositories { repositories = read }
        } catch {
            if !keepError || self.error == nil { self.error = "\(error)" }
        }
    }
}

/// ペアリングした端末に許したリポジトリ（`paired.json`）。読み書きはエンジンの `amonhen devices` で行う（門番と同じ
/// 決まりで確かめる）。
enum PairedAccess {
    struct Repository: Decodable, Equatable, Sendable {
        var path: String
        var scripts: Bool
    }

    struct Device: Decodable, Equatable, Sendable {
        var id: String
        var name: String
        var repositories: [Repository]
        /// 端末が直接つなぐ SSH 先。
        var hosts: [Host]
    }

    struct Host: Decodable, Equatable, Sendable, Identifiable {
        /// この Mac から見た名前（`user@host:port`、ssh の設定の別名）。
        var name: String
        var id: String { name }
    }

    /// 鍵の行に書くエンジン（アプリの中のもの。アプリと一緒に新しくなる）。
    static func engine() throws -> String {
        let engine = Daemon.bundled
        guard let engine, FileManager.default.isExecutableFile(atPath: engine) else {
            throw Pairing.Failure(L("Can’t find Amon Hen’s engine."))
        }
        // ダウンロードした場所から開いた .app は、macOS が起動ごとに違う場所で動かす。
        guard !engine.contains("/AppTranslocation/") else {
            throw Pairing.Failure(L("Move Amon Hen to the Applications folder, open it from there, and pair again."))
        }
        return engine
    }

    /// `host`（SSH 先）があれば、そこに置いた門番の一覧（以下同じ）。
    static func devices(on host: String? = nil) async throws -> [Device] {
        try JSONDecoder().decode([Device].self, from: await run(["list", "--json"], on: host))
    }

    static func setName(_ name: String, of id: String, on host: String? = nil) async throws {
        _ = try await run(["name", id, name], on: host)
    }

    static func allow(_ path: String, for id: String, scripts: Bool, on host: String? = nil) async throws {
        _ = try await run(["allow"] + (scripts ? ["--scripts"] : []) + [id, path], on: host)
    }

    /// 許すのをやめる（つながっている接続も切れる）。`path` がなければ端末ごと。
    static func revoke(_ id: String, path: String? = nil, on host: String? = nil) async throws {
        _ = try await run(["revoke", id] + (path.map { [$0] } ?? []), on: host)
    }

    static func run(_ arguments: [String], on host: String? = nil) async throws -> Data {
        let engine = try engine()
        let arguments = (host.map { ["--host", HostAccess.location($0)] } ?? []) + arguments
        return try await Task.detached { try start(engine, arguments) }.value
    }

    nonisolated static func start(_ engine: String, _ arguments: [String]) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: engine)
        process.arguments = ["devices"] + arguments
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let message = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            var text = String(decoding: message, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if text.hasPrefix("amonhen: ") { text.removeFirst("amonhen: ".count) }
            throw Pairing.Failure(text)
        }
        return data
    }
}

/// 端末を外す: 許可を取り消してから（つながっている接続も切れる）、消す行とコマンドを見せ、利用者が消したら済みにする
/// （アプリは `authorized_keys` を書かない）。
private struct RemoveDeviceSheet: View {
    let device: PairedDevices.Device
    /// まだ `authorized_keys` にある鍵。
    let remaining: [String]
    /// この端末が直接つなぐ SSH 先。
    let hosts: [String]
    /// 今は `authorized_keys` を読めない（消えたかは分からない）。
    let unreadable: Bool
    let close: () -> Void
    @State private var revoked = false
    @State private var error: String?

    private var removed: Bool { !unreadable && !remaining.contains(where: device.keys.contains) }

    var body: some View {
        VStack(spacing: 16) {
            if let gate = device.gate, !revoked {
                Text(L("Remove “%@”?", device.name)).font(.headline).multilineTextAlignment(.center)
                Text(L("It can no longer open any repository on this Mac, its open connections are closed, and then you delete its lines from ~/.ssh/authorized_keys.") + sentenceGap + Actions.cantUndo)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                if !hosts.isEmpty {
                    Text(L("The same goes for these SSH hosts: %@", hosts.joined(separator: ", ")))
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                HStack {
                    Button(L("Cancel"), action: close).keyboardShortcut(.cancelAction)
                    Button(L("Remove Device")) {
                        Task {
                            do { try await PairedAccess.revoke(gate.id); revoked = true } catch { self.error = "\(error)" }
                        }
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                }
            } else {
                if removed {
                    Image(systemName: "checkmark.circle").font(.system(size: 40)).foregroundStyle(.green)
                    Text(L("“%@” can no longer sign in with these keys", device.name)).font(.headline).multilineTextAlignment(.center)
                } else {
                    Text(L("Remove the keys of “%@” from this Mac", device.name)).font(.headline).multilineTextAlignment(.center)
                    Text(L("Amon Hen doesn’t change ~/.ssh/authorized_keys. Delete these lines yourself: run the command in Terminal (it keeps a copy in authorized_keys.bak), or edit the file."))
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    AuthorizedKeysLines(lines: device.lines, command: PairedDevices.removeCommand(device.keys))
                }
                if let gate = device.gate, !hosts.isEmpty {
                    Divider()
                    // ScrollView は、行を読む前の低い高さのまま広がらない。多いときだけ、高さを決めて使う。
                    if hosts.count > 2 {
                        ScrollView { removals(gate.id) }.frame(height: 320)
                    } else {
                        removals(gate.id)
                    }
                }
                if device.gate == nil {
                    Text(L("A connection that is already open stays open until the device disconnects."))
                        .font(.callout).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
                Button(removed ? L("Done") : L("Close"), action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private func removals(_ id: String) -> some View {
        VStack(spacing: 16) {
            ForEach(hosts, id: \.self) { host in
                VStack(spacing: 8) {
                    Text(host).font(.headline)
                    // SSH 先がすべて済むと、覚えていた端末も消える。
                    PairedHostRemoval(id: id, host: host) { Task { try? await PairedAccess.revoke(id) } }
                }
            }
        }
    }
}
