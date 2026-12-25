import CryptoKit
import Foundation
import Network
import os
import Security

/// iPhone・iPad と Mac のペアリング（docs/ios.md の「Pairing with a Mac」）。
///
/// Mac のアプリが QR（`Invitation`）を出し、その間だけ Bonjour（`_amonhen-pair._tcp`）で待つ。iPhone・iPad は QR を
/// 読み、QR の使い捨ての秘密を鍵にした TLS（PSK）でつなぐ。QR を見た端末しかつなげない（秘密は 32 バイトの乱数）
/// ので、番号の照合も SSH 先の鍵の指紋の確認も要らない。
///
/// やりとりは 1 往復: 端末が名前と公開鍵（`Hello`）を送り、Mac は利用者が `authorized_keys` に
/// 鍵の行を足すのを待ち（アプリは書かない）、SSH でつなぐための情報（ユーザー名・ホスト名・ホストの鍵）を返す
/// （`Reply`）。候補のリポジトリは、その後 SSH で Mac のブックマークを読む（ペアリングの経路では送らない）。
public enum Pairing {
    public static let serviceType = "_amonhen-pair._tcp"
    /// QR の版。鍵の行の形（2 から、Mac ごとの鍵と `command=`）が違う版どうしは、ペアリングさせない。
    static let version = "2"
    /// QR の期限。
    public static let lifetime: TimeInterval = 5 * 60
    /// 端末が Mac を見つけてつなぐまでの時間。
    static let findTimeout: TimeInterval = 20
    /// 1 回のやりとりの上限（Mac で利用者が鍵の行を足すのを待つ分を含む）。
    public static let replyTimeout: TimeInterval = 10 * 60

    /// QR の中身（`amonhen-pair:` の URL）。
    public struct Invitation: Equatable, Sendable {
        /// Bonjour の名前（ペアリングごとに作る）。
        public var service: String
        /// SSH の接続先のホスト名（`name.local`）。
        public var host: String
        public var user: String
        public var port: Int
        /// TLS の PSK（32 バイト）。
        public var secret: Data
        public var expires: Date

        public init(service: String, host: String, user: String, port: Int, secret: Data, expires: Date) {
            self.service = service
            self.host = host
            self.user = user
            self.port = port
            self.secret = secret
            self.expires = expires
        }

        /// 新しい招待（秘密と Bonjour の名前を作る）。
        public static func make(host: String, user: String, port: Int = 22, now: Date = Date()) -> Invitation {
            var bytes = [UInt8](repeating: 0, count: 32)
            _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
            let id = UUID().uuidString.prefix(8).lowercased()
            return Invitation(service: "Amon Hen \(id)", host: host, user: user, port: port,
                              secret: Data(bytes), expires: now.addingTimeInterval(lifetime))
        }

        public var url: String {
            var c = URLComponents()
            c.scheme = "amonhen-pair"
            c.path = version
            c.queryItems = [
                URLQueryItem(name: "n", value: service),
                URLQueryItem(name: "h", value: host),
                URLQueryItem(name: "u", value: user),
                URLQueryItem(name: "p", value: String(port)),
                URLQueryItem(name: "k", value: Self.base64url(secret)),
                URLQueryItem(name: "e", value: String(Int(expires.timeIntervalSince1970))),
            ]
            return c.string ?? ""
        }

        /// QR から読んだ URL。形が違えば nil。
        public init?(url: String) {
            guard let c = URLComponents(string: url), c.scheme == "amonhen-pair", c.path == version else { return nil }
            func value(_ name: String) -> String? { c.queryItems?.first { $0.name == name }?.value }
            guard let service = value("n"), !service.isEmpty,
                  let host = value("h"), !host.isEmpty,
                  let user = value("u"), !user.isEmpty,
                  let port = value("p").flatMap(Int.init), (1...65535).contains(port),
                  let secret = value("k").flatMap(Self.data(base64url:)), secret.count == 32,
                  let expires = value("e").flatMap(TimeInterval.init)
            else { return nil }
            self.init(service: service, host: host, user: user, port: port, secret: secret,
                      expires: Date(timeIntervalSince1970: expires))
        }

        public func isExpired(now: Date = Date()) -> Bool { now >= expires }

        static func base64url(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }

        static func data(base64url text: String) -> Data? {
            var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while s.count % 4 != 0 { s += "=" }
            return Data(base64Encoded: s)
        }
    }

    /// 端末から Mac へ。
    public struct Hello: Codable, Equatable, Sendable {
        /// 端末の名前（利用者が付けたもの。`authorized_keys` の行の `amonhen:` の後ろになる）。
        public var device: String
        /// 公開鍵（`authorized_keys` の形の行。試す順）。
        public var keys: [String]

        public init(device: String, keys: [String]) {
            self.device = device
            self.keys = keys
        }
    }

    /// Mac から端末へ。
    public struct Reply: Codable, Equatable, Sendable {
        public var accepted: Bool
        /// 断った・足せなかった理由。
        public var message: String?
        /// SSH の接続先（QR と同じ。Mac が知っている今の値）。
        public var host: String
        public var user: String
        public var port: Int
        /// Mac の SSH のホストの鍵（`/etc/ssh/ssh_host_*_key.pub` の行）。端末は known_hosts に足す。
        public var hostKeys: [String]

        public init(accepted: Bool, message: String? = nil, host: String, user: String, port: Int, hostKeys: [String]) {
            self.accepted = accepted
            self.message = message
            self.host = host
            self.user = user
            self.port = port
            self.hostKeys = hostKeys
        }
    }

    public struct Failure: Error, CustomStringConvertible, Sendable {
        public let description: String
        public init(_ description: String) { self.description = description }
    }

    // MARK: - TLS（PSK）

    /// QR の秘密を PSK にした TLS 1.2 の接続の設定。
    static func parameters(secret: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        let key = secret.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("amonhen-pair-1".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, identity as __DispatchData)
        sec_protocol_options_append_tls_ciphersuite(
            options, tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 15
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = false
        return parameters
    }

    // MARK: - 1 つの JSON を長さ（4 バイト、ビッグエンディアン）付きで送る・受ける

    static func send<T: Encodable>(_ value: T, on connection: NWConnection) async throws {
        let body = try JSONEncoder().encode(value)
        var length = UInt32(body.count).bigEndian
        let frame = Data(bytes: &length, count: 4) + body
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            })
        }
    }

    static func receive<T: Decodable>(_: T.Type, on connection: NWConnection) async throws -> T {
        let head = try await receive(exactly: 4, on: connection)
        let length = head.reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= 256 * 1024 else { throw Failure("The pairing message is too large") }
        return try JSONDecoder().decode(T.self, from: try await receive(exactly: length, on: connection))
    }

    private static func receive(exactly count: Int, on connection: NWConnection) async throws -> Data {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error { done.resume(throwing: error) }
                else if let data, data.count == count { done.resume(returning: data) }
                else { done.resume(throwing: Failure("The pairing connection closed")) }
            }
        }
    }

    /// 接続ができるのを待つ。
    static func ready(_ connection: NWConnection, queue: DispatchQueue) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { done.resume() }
                case let .failed(error): once.run { done.resume(throwing: error) }
                case let .waiting(error):
                    // TLS の PSK が合わない（別の QR）・つながらない。
                    once.run { done.resume(throwing: error) }
                case .cancelled: once.run { done.resume(throwing: Failure("The pairing was cancelled")) }
                default: break
                }
            }
            connection.start(queue: queue)
        }
    }

    // MARK: - 端末の側

    /// QR の Mac につないで、ペアリングを頼む。Mac で利用者が答えるまで待つ。
    public static func request(_ invitation: Invitation, hello: Hello) async throws -> Reply {
        guard !invitation.isExpired() else { throw Failure("This QR code has expired. Show a new one on the Mac.") }
        let queue = DispatchQueue(label: "amonhen.pairing")
        let endpoint = NWEndpoint.service(name: invitation.service, type: serviceType, domain: "local.", interface: nil)
        let connection = NWConnection(to: endpoint, using: parameters(secret: invitation.secret))
        defer { connection.cancel() }
        // 時間切れでは接続を閉じる（待っている続きが返らないと、タスクのグループが抜けられない）。
        let close: @Sendable () -> Void = { connection.cancel() }
        try await withTimeout(findTimeout, onTimeout: close, message: """
            Couldn’t reach the Mac. Check that this device is on the same network as the Mac, that Amon Hen on the \
            Mac still shows the code, and that Local Network is allowed for Amon Hen in Settings > Privacy & Security.
            """) {
            try await ready(connection, queue: queue)
        }
        return try await withTimeout(replyTimeout, onTimeout: close, message: "The Mac didn’t answer") {
            try await send(hello, on: connection)
            return try await receive(Reply.self, on: connection)
        }
    }

    /// `work` が `seconds` で終わらなければ、`onTimeout` を呼んで（`work` の待ちを終わらせて）`message` で失敗する。
    static func withTimeout<T: Sendable>(_ seconds: TimeInterval, onTimeout: @escaping @Sendable () -> Void = {},
                                         message: String = "The Mac didn’t answer",
                                         _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        // `onTimeout` で終わった `work` の答え（取り消しのエラーなど）が先に届いても、時間切れとして返す。
        let timedOut = OSAllocatedUnfairLock(initialState: false)
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                timedOut.withLock { $0 = true }
                onTimeout()
                throw Failure(message)
            }
            defer { group.cancelAll() }
            do {
                let value = try await group.next()!
                if timedOut.withLock({ $0 }) { throw Failure(message) }
                return value
            } catch {
                if timedOut.withLock({ $0 }) { throw Failure(message) }
                throw error
            }
        }
    }

    // MARK: - Mac の側

    /// QR を出している間だけ待つ。端末が来たら `answer` で答えを決める（利用者が鍵を足すのを待つ）。1 回答えたら終わる。
    public final class Listener: @unchecked Sendable {
        public let invitation: Invitation
        private let listener: NWListener
        private let queue = DispatchQueue(label: "amonhen.pairing.listener")
        private var busy = false
        private var finished = false

        /// `answer` は端末ごとに呼ぶ（その間ほかの端末は断る）。`done` は答えを送り終えたとき（受け入れたら
        /// 待つのをやめる）。`gone` は、端末の名前と鍵を受け取った後、答えが届く前に端末が切ったとき。
        public init(invitation: Invitation,
                    answer: @escaping @Sendable (Hello) async -> Reply,
                    done: @escaping @Sendable (Hello, Reply) -> Void,
                    gone: @escaping @Sendable () -> Void = {},
                    failed: @escaping @Sendable (String) -> Void) throws {
            self.invitation = invitation
            listener = try NWListener(using: Pairing.parameters(secret: invitation.secret))
            listener.service = NWListener.Service(name: invitation.service, type: Pairing.serviceType)
            listener.stateUpdateHandler = { state in
                if case let .failed(error) = state { failed("\(error)") }
            }
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { connection.cancel(); return }
                guard !self.busy, !self.finished, !invitation.isExpired() else { connection.cancel(); return }
                self.busy = true
                Task {
                    defer { self.queue.async { self.busy = false } }
                    // 端末が切ったのを見るのは、答えを送り始めるまで。その後は、送れなかったときだけ知らせる。
                    let settled = Once()
                    var asked = false
                    do {
                        try await Pairing.ready(connection, queue: self.queue)
                        let hello = try await Pairing.receive(Hello.self, on: connection)
                        asked = true
                        // 端末はもう何も送らないので、次に届くのは切れた知らせだけ。
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, complete, error in
                            if complete || error != nil { settled.run(gone) }
                        }
                        let reply = await answer(hello)
                        // 送る前に区切る（端末は答えを読むとすぐ切る。それを、待つのをやめたと取らない）。
                        settled.run {}
                        try await Pairing.send(reply, on: connection)
                        if reply.accepted { self.queue.async { self.finished = true } }
                        // 端末が読み終えるまで少し待ってから閉じる。
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        connection.cancel()
                        done(hello, reply)
                    } catch {
                        connection.cancel()
                        if asked { gone() }
                    }
                }
            }
            listener.start(queue: queue)
        }

        public func cancel() { listener.cancel() }
    }
}

/// 1 回だけ実行する（続きを 2 度呼ばない）。
private final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()

    func run(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first { body() }
    }
}
