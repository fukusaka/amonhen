import Foundation
import Testing

@testable import AmonHen

/// ペアリングした端末（`authorized_keys` の `amonhen:` の行）の読み方と名前の整え方。
@MainActor
struct PairedDevicesTests {
    @Test func parsesOnlyMarkedLines() {
        let parsed = PairedDevices.parse("ssh-ed25519 AAAAC3Nz amonhen:My-iPhone")
        #expect(parsed?.key == "ssh-ed25519 AAAAC3Nz")
        #expect(parsed?.name == "My-iPhone")
        #expect(PairedDevices.parse("  ssh-ed25519 AAAAC3Nz amonhen:pad  ")?.name == "pad")
        #expect(PairedDevices.parse("ssh-ed25519 AAAAC3Nz me@laptop") == nil)
        #expect(PairedDevices.parse("ssh-ed25519 AAAAC3Nz") == nil)
        #expect(PairedDevices.parse("# ssh-ed25519 AAAAC3Nz amonhen:old") == nil)
        #expect(PairedDevices.parse("ssh-ed25519 AAAAC3Nz amonhen:") == nil)
    }

    @Test func cleansNames() {
        #expect(PairedDevices.clean("iPhone 18 Pro") == "iPhone-18-Pro")
        #expect(PairedDevices.clean(" a\nb ") == "a-b")
        #expect(PairedDevices.clean("   ") == "device")
        #expect(PairedDevices.clean(String(repeating: "x", count: 100)).count == 64)
    }
}
