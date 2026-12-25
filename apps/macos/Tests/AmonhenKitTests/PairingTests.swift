import Foundation
import Testing

@testable import AmonhenKit

/// ペアリングの招待（QR の URL）: 書いて読み戻せる・形の違うものは読まない・期限。
struct PairingTests {
    @Test func invitationRoundTrips() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let invitation = Pairing.Invitation.make(host: "mac.local", user: "me", port: 2222, now: now)
        #expect(invitation.secret.count == 32)
        #expect(invitation.url.hasPrefix("amonhen-pair:2?"))
        let read = try #require(Pairing.Invitation(url: invitation.url))
        #expect(read == invitation)
        #expect(!read.isExpired(now: now))
        #expect(read.isExpired(now: now.addingTimeInterval(Pairing.lifetime)))
    }

    @Test func secretsWithEverySymbolSurvive() throws {
        // base64 の + / = が URL を通ること（base64url で書く）。
        let secret = Data((0..<32).map { UInt8(truncatingIfNeeded: $0 * 37 + 251) })
        let invitation = Pairing.Invitation(service: "Amon Hen ab12", host: "mac.local", user: "a b",
                                            port: 22, secret: secret,
                                            expires: Date(timeIntervalSince1970: 1_800_000_300))
        #expect(Pairing.Invitation(url: invitation.url) == invitation)
    }

    @Test func malformedInvitationsAreRejected() {
        let good = Pairing.Invitation.make(host: "mac.local", user: "me").url
        #expect(Pairing.Invitation(url: good) != nil)
        #expect(Pairing.Invitation(url: good.replacingOccurrences(of: "amonhen-pair:2", with: "amonhen-pair:1")) == nil)
        #expect(Pairing.Invitation(url: good.replacingOccurrences(of: "amonhen-pair:", with: "https:")) == nil)
        #expect(Pairing.Invitation(url: "amonhen-pair:2?n=x&h=mac.local&u=me&p=22&k=AAAA&e=1") == nil)
        #expect(Pairing.Invitation(url: "amonhen-pair:2?n=x&h=mac.local&u=me&p=0&k=\(String(repeating: "A", count: 43))&e=1") == nil)
        #expect(Pairing.Invitation(url: "not a url") == nil)
    }

    /// 時間切れは、待ちが自分では終わらなくても返る（`onTimeout` で待ちを終わらせる）。
    @Test func timeoutReturnsWhenTheWorkIsStuck() async {
        let gate = Gate()
        let start = Date()
        do {
            _ = try await Pairing.withTimeout(0.2, onTimeout: { gate.open() }, message: "gone") {
                await gate.wait()
                return 1
            }
            Issue.record("expected a timeout")
        } catch {
            #expect("\(error)" == "gone")
        }
        #expect(Date().timeIntervalSince(start) < 5)
    }
}

/// 開けるまで待たせる（キャンセルでは返らない。NWConnection の待ちのまね）。
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if opened { lock.unlock(); c.resume() } else { waiters.append(c); lock.unlock() }
        }
    }

    func open() {
        lock.lock()
        opened = true
        let all = waiters
        waiters = []
        lock.unlock()
        all.forEach { $0.resume() }
    }
}
