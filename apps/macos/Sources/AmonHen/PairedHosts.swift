import AmonhenKit
import SwiftUI

/// ペアリングした端末に、この Mac の SSH 先のリポジトリも直接開かせる（docs/ios.md の「Pairing with a Mac」）。
///
/// この Mac が利用者の SSH で、門番のエンジンと許可の一覧を SSH 先に置く（`amonhen devices --host`）。端末は、この Mac を
/// 通さずに SSH 先へつなぎ、そこで許したリポジトリだけを開く。SSH 先の `authorized_keys` も読むだけで、行は利用者が
/// 足す・消す。
enum HostAccess {
    /// SSH 先の、門番と `authorized_keys` の様子（`amonhen devices --host … status`）。
    struct Status: Decodable, Equatable, Sendable {
        /// 門番の絶対パス。
        var engine: String
        var installed: Bool
        /// 置いてある門番が、このアプリと同じ版。
        var current: Bool
        var keyTypes: [String]
        var lines: [String]
        /// 端末から直接つなげない理由。
        var problem: String?
    }

    static func location(_ host: String) -> String { "ssh://\(host)" }

    /// `user@host:port` を、ssh に渡す接続先とポートに。
    static func target(_ host: String) -> (destination: String, port: String?) {
        guard let colon = host.lastIndex(of: ":"), host[host.index(after: colon)...].allSatisfy(\.isNumber),
              host.index(after: colon) != host.endIndex else { return (host, nil) }
        return (String(host[..<colon]), String(host[host.index(after: colon)...]))
    }

    /// ssh の接続先に書ける名前か（ターミナルにペーストするコマンドにも入る）。
    static func isUsable(_ host: String) -> Bool {
        !host.isEmpty && !host.hasPrefix("-")
            && host.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "@.-_:[]%".unicodeScalars.contains($0) }
    }

    static func status(_ host: String) async throws -> Status {
        try JSONDecoder().decode(Status.self, from: await PairedAccess.run(["status"], on: host))
    }

    /// 門番をこのアプリと同じ版にする。エンジンを送るなら、つなぐときと同じく先に聞く。
    static func install(_ host: String) async throws {
        let engine = try PairedAccess.engine()
        let location = location(host)
        try await Task.detached {
            _ = try EngineConsent.connecting(location) { options in
                try PairedAccess.start(engine, ["--host", location] + (options.map { ["--options", $0] } ?? []) + ["install"])
            }
        }.value
    }

    /// `id` の端末の門番を起動する行。
    static func lines(of id: String, in lines: [String]) -> [String] {
        lines.filter { PairedDevices.entry($0).flatMap { PairedDevices.Gate(options: $0.options) }?.id == id }
    }
}

/// 端末に許可した SSH 先の門番を、アプリの版に合わせて新しくする（起動したときと、その SSH 先につないだとき）。
/// 同じエンジンが SSH 先にあれば聞かずに複製し、送るなら `EngineConsent` で先に聞く。できなければ何も出さない
/// （設定のページが、版が違うことと「更新」を出す）。
enum PairedGates {
    static let updated = Notification.Name("PairedGates.updated")

    /// ふつうに起動したとき（`--snapshot` などでないとき）だけ動かす。
    private static var enabled = false
    /// この版になっていると確かめた SSH 先（アプリの版は起動している間は変わらない）。
    private static var settled: Set<String> = []
    private static var working: Set<String> = []

    static func start() {
        enabled = true
        refresh()
    }

    /// `location` の SSH 先につながった（ほかの SSH 先は見ない）。
    static func connected(_ location: String) {
        guard let host = Settings.sshHost(of: location) else { return }
        refresh(host)
    }

    /// `engine` を起動する行のある端末の SSH 先。ほかの Amon Hen（正式版と Snapshot など）とペアリングした端末の門番は、
    /// 互いに上書きしないよう、そのアプリに任せる。
    static func hosts(of devices: [PairedAccess.Device], lines: [String], engine: String) -> [String] {
        let ids = Set(PairedDevices.devices(in: lines).compactMap(\.gate).filter { $0.engine == engine }.map(\.id))
        var hosts: [String] = []
        for host in devices.filter({ ids.contains($0.id) }).flatMap(\.hosts) where !hosts.contains(host.name) {
            hosts.append(host.name)
        }
        return hosts
    }

    private static func refresh(_ only: String? = nil) {
        guard enabled, only.map({ !settled.contains($0) }) ?? true,
              let engine = try? PairedAccess.engine(), let lines = try? PairedDevices.read(),
              PairedDevices.devices(in: lines).contains(where: { $0.gate?.engine == engine }) else { return }
        Task {
            guard let devices = try? await PairedAccess.devices() else { return }
            for host in hosts(of: devices, lines: lines, engine: engine)
            where only == nil || host == only {
                Task { await refresh(host: host) }
            }
        }
    }

    private static func refresh(host: String) async {
        guard !settled.contains(host), working.insert(host).inserted else { return }
        defer { working.remove(host) }
        guard let status = try? await HostAccess.status(host) else { return }
        // 門番がないのは、利用者が消したとき。置き直さない。
        if status.installed, !status.current {
            guard (try? await HostAccess.install(host)) != nil else { return }
            NotificationCenter.default.post(name: updated, object: nil)
        }
        settled.insert(host)
    }
}

/// 端末が直接つなぐ SSH 先 1 つ: 様子と、開いてよいリポジトリ。
struct PairedHostSection: View {
    let id: String
    let host: String
    let changed: () -> Void
    /// 行を足し直すシートを出す（端末の鍵が分からなければ nil）。
    let add: (() -> Void)?
    @State private var status: HostAccess.Status?
    @State private var error: String?
    @State private var working = false
    @State private var removing = false

    var body: some View {
        Section {
            HStack {
                Text(host)
                if status == nil, error == nil || working { ProgressView().controlSize(.small) }
                Spacer()
                Button(L("Remove…")) { removing = true }
            }
            if let error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                Button(L("Try Again")) { load() }.disabled(working)
            }
            if let status {
                if !status.current {
                    HStack {
                        Label(L("The engine on the host is from another version of Amon Hen, so the device can’t open its repositories."),
                              systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button(L("Update")) { update() }.disabled(working)
                    }
                }
                if HostAccess.lines(of: id, in: status.lines).isEmpty {
                    HStack {
                        Label(L("The device’s lines aren’t in ~/.ssh/authorized_keys on the host."),
                              systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if let add { Button(L("Add Lines…"), action: add) }
                    }
                }
            }
        } header: {
            Text(L("SSH Host"))
        }
        .task(id: host) { load() }
        .onReceive(NotificationCenter.default.publisher(for: PairedGates.updated)) { _ in if !working { load() } }
        .sheet(isPresented: $removing) {
            RemovePairedHostSheet(id: id, host: host) { removing = false; changed() }
        }
        if status?.installed == true { PairedRepositories(id: id, host: host) }
    }

    private func load() {
        run { status = try await HostAccess.status(host) }
    }

    private func update() {
        run {
            try await HostAccess.install(host)
            // アドレスとホストの鍵も、今のものにする。
            _ = try await PairedAccess.run(["host", "add", id, HostAccess.location(host)])
            status = try await HostAccess.status(host)
        }
    }

    private func run(_ body: @escaping () async throws -> Void) {
        working = true
        Task {
            do { try await body(); error = nil } catch { self.error = "\(error)" }
            working = false
        }
    }
}

/// 端末に SSH 先を足す: 選ぶ → 門番を置く → 利用者が SSH 先に行を足す → リポジトリを選ぶ。
struct AddPairedHostSheet: View {
    struct Request: Identifiable {
        var device: String
        /// 端末の鍵（この Mac の `authorized_keys` にあるもの）。
        var keys: [String]
        var id: String
        /// 決まっている SSH 先（行を足し直すとき）。
        var host: String?
    }

    private enum Step: Equatable {
        case choosing
        case preparing
        case adding(PairedDevices.Addition)
        case added
    }

    let request: Request
    let close: () -> Void
    @State private var step = Step.choosing
    @State private var host = ""
    @State private var progress = PairedDevices.Progress()
    @State private var error: String?
    @State private var finishing = false

    var body: some View {
        VStack(spacing: 16) {
            switch step {
            case .choosing:
                Text(L("Let “%@” open repositories on an SSH host", request.device)).font(.headline).multilineTextAlignment(.center)
                Text(L("The device connects to the host itself, not through this Mac, so it must be able to reach it. Amon Hen puts its engine on the host over your SSH, and it opens only the repositories you choose."))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack {
                    TextField(L("SSH Host"), text: $host, prompt: Text(verbatim: "user@host")).textFieldStyle(.roundedBorder)
                        .onSubmit(prepare)
                    Menu(L("Known Hosts")) {
                        ForEach(SSHHosts.candidates(), id: \.self) { name in Button(name) { host = name } }
                    }
                    .fixedSize()
                }
                errorText
                HStack {
                    Button(L("Cancel"), action: close).keyboardShortcut(.cancelAction)
                    Button(L("Continue"), action: prepare).keyboardShortcut(.defaultAction).disabled(!HostAccess.isUsable(trimmed))
                }
            case .preparing:
                ProgressView()
                Text(L("Preparing %@…", trimmed))
                Button(L("Cancel"), action: close).keyboardShortcut(.cancelAction)
            case let .adding(addition):
                Text(L("Add the keys of “%@” to %@", addition.name, trimmed)).font(.headline).multilineTextAlignment(.center)
                Text(L("Amon Hen doesn’t change ~/.ssh/authorized_keys on the host. Add these lines yourself: run the command in Terminal on this Mac, or paste the lines into the file on the host."))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                AuthorizedKeysLines(lines: addition.lines, command: PairedDevices.onHost(trimmed, PairedDevices.addCommand(addition.lines)))
                Text(L("With these lines, the device’s keys can only start Amon Hen’s engine on the host, which opens only the repositories you choose next."))
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                if !progress.stale.isEmpty {
                    Text(L("The file also has lines with the same keys that don’t have this limit, or that start another copy of Amon Hen. Delete them:"))
                        .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    AuthorizedKeysLines(lines: progress.stale,
                                        command: PairedDevices.onHost(trimmed, PairedDevices.removeLinesCommand(progress.stale)))
                } else if progress.present.isEmpty {
                    Text(L("Waiting for the lines in ~/.ssh/authorized_keys on the host…")).font(.callout).foregroundStyle(.secondary)
                } else {
                    Label(L("The lines are on the host."), systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                errorText
                HStack {
                    Button(L("Cancel"), action: close).keyboardShortcut(.cancelAction)
                    Button(L("Done")) { finish(addition) }.disabled(!progress.ready || finishing)
                }
                .task {
                    while !Task.isCancelled {
                        await check(addition)
                        try? await Task.sleep(for: .seconds(3))
                    }
                }
            case .added:
                Image(systemName: "checkmark.circle").font(.system(size: 40)).foregroundStyle(.green)
                Text(L("“%@” can connect to %@", request.device, trimmed)).font(.headline).multilineTextAlignment(.center)
                Text(L("Choose the repositories it can open. The host appears on the device when it reads this Mac’s list again."))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                Form { PairedRepositories(id: request.id, host: trimmed) }.formStyle(.grouped).frame(height: 260)
                Button(L("Done"), action: close).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 480)
        .onAppear {
            if let fixed = request.host { host = fixed; prepare() }
        }
    }

    @ViewBuilder private var errorText: some View {
        if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
    }

    private var trimmed: String { host.trimmingCharacters(in: .whitespaces) }

    private func prepare() {
        guard HostAccess.isUsable(trimmed) else { return }
        step = .preparing
        error = nil
        Task {
            do {
                let before = try await HostAccess.status(trimmed)
                if let problem = before.problem { throw Pairing.Failure(problem) }
                if !before.current { try await HostAccess.install(trimmed) }
                let addition = try PairedDevices.addition(
                    device: request.device, keys: request.keys, existing: before.lines, supported: Set(before.keyTypes),
                    engine: before.engine, id: request.id)
                progress = PairedDevices.progress(addition, in: before.lines)
                step = .adding(addition)
            } catch {
                self.error = "\(error)"
                step = .choosing
            }
        }
    }

    private func check(_ addition: PairedDevices.Addition) async {
        do {
            progress = PairedDevices.progress(addition, in: try await HostAccess.status(trimmed).lines)
            error = nil
        } catch {
            // シートを閉じたときの取り消しは見せない。
            if !Task.isCancelled { progress = .init(); self.error = "\(error)" }
        }
    }

    /// 押した時点でもう一度確かめてから、SSH 先を端末に伝える一覧に入れる。
    private func finish(_ addition: PairedDevices.Addition) {
        finishing = true
        Task {
            await check(addition)
            if progress.ready {
                do {
                    let known = try await PairedAccess.devices().first { $0.id == request.id }?.hosts.contains { $0.name == trimmed } == true
                    // 行だけを手で消していた SSH 先の、前の許可を引き継がない。
                    if !known { try await PairedAccess.revoke(request.id, on: trimmed) }
                    try await PairedAccess.setName(addition.name, of: request.id, on: trimmed)
                    _ = try await PairedAccess.run(["host", "add", request.id, HostAccess.location(trimmed)])
                    step = .added
                } catch { self.error = "\(error)" }
            }
            finishing = false
        }
    }
}

/// SSH 先での許可を取り消し（つながっている接続も切れる）、消す行を見せて、消えたら一覧から外す。
struct PairedHostRemoval: View {
    let id: String
    let host: String
    var done: () -> Void = {}
    @State private var revoked = false
    /// SSH 先に残っている行。
    @State private var lines: [String]?
    @State private var error: String?
    @State private var forgotten = false
    @State private var attempt = 0

    var body: some View {
        VStack(spacing: 12) {
            if forgotten {
                Label(L("The device can no longer sign in to this host with these keys."), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green).fixedSize(horizontal: false, vertical: true)
            } else if let error {
                Text(revoked ? L("Its access is taken away, but the lines can’t be read: %@", error)
                    : L("Its access on this host is NOT taken away yet: %@", error))
                    .foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                Button(L("Try Again")) { self.error = nil; attempt += 1 }
            } else if let lines, !lines.isEmpty {
                Text(L("Its access is taken away. Delete these lines from ~/.ssh/authorized_keys on the host yourself: run the command in Terminal on this Mac (it keeps a copy in authorized_keys.bak), or edit the file."))
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                AuthorizedKeysLines(lines: lines, command: PairedDevices.onHost(host, PairedDevices.removeLinesCommand(lines)))
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: attempt) {
            while !Task.isCancelled, !forgotten, error == nil {
                await step()
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    private func step() async {
        do {
            if !revoked {
                // 門番がなければ、開けるものもない。
                if try await HostAccess.status(host).installed { try await PairedAccess.revoke(id, on: host) }
                revoked = true
            }
            let left = HostAccess.lines(of: id, in: try await HostAccess.status(host).lines)
            if left != lines { lines = left }
            if left.isEmpty {
                _ = try await PairedAccess.run(["host", "remove", id, HostAccess.location(host)])
                forgotten = true
                done()
            }
        } catch {
            if !Task.isCancelled { self.error = "\(error)" }
        }
    }
}

private struct RemovePairedHostSheet: View {
    let id: String
    let host: String
    let close: () -> Void
    @State private var confirmed = false
    @State private var removed = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 16) {
            Text(L("Remove the SSH host %@ from this device?", host)).font(.headline).multilineTextAlignment(.center)
            if confirmed {
                PairedHostRemoval(id: id, host: host) { removed = true }
                HStack {
                    if !removed { Button(L("Forget Without Checking")) { forget() } }
                    Button(removed ? L("Done") : L("Close"), action: close).keyboardShortcut(.cancelAction)
                }
                if !removed {
                    Text(L("Forget only if the host is gone: Amon Hen then no longer shows whether the device can still sign in there."))
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            } else {
                Text(L("The device can no longer open any repository on the host, its open connections there are closed, and then you delete its lines from ~/.ssh/authorized_keys on the host.") + sentenceGap + Actions.cantUndo)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L("Cancel"), action: close).keyboardShortcut(.cancelAction)
                    Button(L("Remove Host")) { confirmed = true }
                        .buttonStyle(.borderedProminent).tint(.red)
                }
            }
        }
        .padding(24)
        .frame(width: 460)
    }

    private func forget() {
        Task {
            do {
                _ = try await PairedAccess.run(["host", "remove", id, HostAccess.location(host)])
                close()
            } catch { self.error = "\(error)" }
        }
    }
}
