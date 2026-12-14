import AmonhenKit
import Foundation
import Testing

/// ペアリングの招待（QR の URL）: 書いて読み戻せる・形の違うものは読まない・期限。
struct PairingTests {
    @Test func invitationRoundTrips() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let invitation = Pairing.Invitation.make(host: "mac.local", user: "me", port: 2222, now: now)
        #expect(invitation.secret.count == 32)
        #expect(invitation.url.hasPrefix("amonhen-pair:1?"))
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
        #expect(Pairing.Invitation(url: good.replacingOccurrences(of: "amonhen-pair:1", with: "amonhen-pair:2")) == nil)
        #expect(Pairing.Invitation(url: good.replacingOccurrences(of: "amonhen-pair:", with: "https:")) == nil)
        #expect(Pairing.Invitation(url: "amonhen-pair:1?n=x&h=mac.local&u=me&p=22&k=AAAA&e=1") == nil)
        #expect(Pairing.Invitation(url: "amonhen-pair:1?n=x&h=mac.local&u=me&p=0&k=\(String(repeating: "A", count: 43))&e=1") == nil)
        #expect(Pairing.Invitation(url: "not a url") == nil)
    }
}
