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
        #expect(PairedDevices.clean("翔一の iPhone") == "翔一の-iPhone")
        // 利用者がターミナルにペーストするコマンドに入るので、引用符などは残さない。
        #expect(PairedDevices.clean("x'; rm -rf ~ #\u{1B}[") == "x-rm--rf")
        #expect(PairedDevices.clean("   ") == "device")
        #expect(PairedDevices.clean(String(repeating: "x", count: 100)).count == 64)
    }

    @Test func skipsOptions() {
        #expect(PairedDevices.parse("restrict ssh-ed25519 AAAA amonhen:pad")?.key == "ssh-ed25519 AAAA")
        let line = #"restrict,command="echo \"ssh-rsa BBBB\" x" ssh-ed25519 AAAA amonhen:pad"#
        #expect(PairedDevices.parse(line)?.key == "ssh-ed25519 AAAA")
        #expect(PairedDevices.entry("ssh-ed25519 AAAA")?.comment == "")
        #expect(PairedDevices.entry("restrict") == nil)
    }

    static let engine = "/Applications/Amon Hen.app/Contents/Helpers/amonhen"

    @Test func makesLinesToAdd() throws {
        let old = ["ssh-ed25519 AAAA amonhen:iPhone", "ssh-ed25519 CCCC me@laptop"]
        let same = try PairedDevices.addition(device: "iPhone", keys: ["ssh-ed25519 AAAA amonhen"], existing: old, supported: [],
                                              engine: Self.engine)
        let id = PairedDevices.fingerprint("ssh-ed25519 AAAA")
        #expect(same.lines == [#"restrict,command="'\#(Self.engine)' paired \#(id)" ssh-ed25519 AAAA amonhen:iPhone"#])
        // 別の鍵の端末は、前の端末を置き換えずに名前を分ける。
        let other = try PairedDevices.addition(
            device: "iPhone", keys: ["ssh-mldsa44-ed25519 BBBB", "ssh-ed25519 DDDD"], existing: old, supported: ["ssh-ed25519"],
            engine: Self.engine)
        #expect(other.name == "iPhone-2")
        #expect(other.keys == ["ssh-ed25519 DDDD"])
        #expect(throws: (any Error).self) {
            try PairedDevices.addition(device: "x", keys: ["ssh-ed25519 a'b", "sh;x AAAA"], existing: [], supported: [], engine: Self.engine)
        }
        for engine in ["/a'b/amonhen", "/a\"b/amonhen", "/a\\b/amonhen", "/a\nb/amonhen", "amonhen"] {
            #expect(throws: (any Error).self) {
                try PairedDevices.addition(device: "x", keys: ["ssh-ed25519 AAAA"], existing: [], supported: [], engine: engine)
            }
        }
    }

    /// 門番の付いた行だけを済みとみなし、同じ鍵のほかの行は消してもらう。
    @Test func onlyGatedLinesCount() throws {
        let key = "ssh-ed25519 AAAA"
        let addition = try PairedDevices.addition(device: "pad", keys: [key], existing: [], supported: [], engine: Self.engine)
        let line = addition.lines[0]
        #expect(PairedDevices.progress(addition, in: [line]) == .init(present: [key], stale: []))
        #expect(PairedDevices.progress(addition, in: [line]).ready)
        let other = line.replacingOccurrences(of: "/Applications", with: "/Volumes/x")
        for stale in ["\(key) amonhen:pad", "restrict \(key) amonhen:pad", "restrict,pty,\(line.dropFirst(9))", other] {
            #expect(PairedDevices.progress(addition, in: [stale]) == .init(present: [], stale: [stale]))
            #expect(!PairedDevices.progress(addition, in: [line, stale]).ready)
        }
        #expect(!PairedDevices.progress(addition, in: ["# \(line)", "ssh-ed25519 BBBB x"]).ready)
        #expect(PairedDevices.devices(in: [line])[0].gate == addition.gate)
        #expect(PairedDevices.devices(in: [line, "\(key) amonhen:pad"])[0].gate == nil)
        #expect(PairedDevices.devices(in: ["restrict \(key) amonhen:pad"])[0].gate == nil)
    }

    /// 見せるコマンドを、仮のホームの sh で実際に動かす。
    @Test func commandsAddAndRemoveOnlyTheLines() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("amonhen-pair-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        func run(_ command: String) throws {
            let sh = Process()
            sh.executableURL = URL(fileURLWithPath: "/bin/sh")
            sh.arguments = ["-c", command]
            sh.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
            try sh.run()
            sh.waitUntilExit()
        }
        let file = home.appendingPathComponent(".ssh/authorized_keys")
        func lines() throws -> [String] {
            try String(contentsOf: file, encoding: .utf8).split(separator: "\n").map(String.init)
        }
        let added = try PairedDevices.addition(device: "pad", keys: ["ssh-ed25519 AAAA", "ssh-rsa BBBB"], existing: [], supported: [],
                                               engine: Self.engine)
        try run(PairedDevices.addCommand(added.lines))
        #expect(try lines() == added.lines)
        // 改行で終わらない前の行につながらない。
        try "ssh-ed25519 CCCC me@laptop".write(to: file, atomically: true, encoding: .utf8)
        try run(PairedDevices.addCommand(added.lines))
        #expect(try lines() == ["ssh-ed25519 CCCC me@laptop"] + added.lines)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
        // 同じ鍵の制限のない行だけを消す。
        try run("echo 'ssh-ed25519 AAAA amonhen:pad' >> ~/.ssh/authorized_keys")
        try run(PairedDevices.removeLinesCommand(["ssh-ed25519 AAAA amonhen:pad"]))
        #expect(try lines() == ["ssh-ed25519 CCCC me@laptop"] + added.lines)
        try run(PairedDevices.removeCommand(added.keys))
        #expect(try lines() == ["ssh-ed25519 CCCC me@laptop"])
    }

    @Test func runsCommandsOnAnSSHHost() throws {
        #expect(HostAccess.target("me@box:2222").destination == "me@box")
        #expect(HostAccess.target("me@box:2222").port == "2222")
        #expect(HostAccess.target("box").port == nil)
        for bad in ["", "-oProxyCommand=id", "a b", "a;id", "a'b", "a$(id)"] { #expect(!HostAccess.isUsable(bad)) }

        // ssh の代わりに、最後の引数をシェルで動かして、行が崩れずに届くかを見る。
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("paired-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let addition = try PairedDevices.addition(
            device: "iPhone", keys: ["ssh-ed25519 AAAA"], existing: [], supported: [], engine: "/home/me/a b/amonhen",
            id: "SHA256:" + String(repeating: "x", count: 43))
        #expect(HostAccess.lines(of: addition.gate.id, in: addition.lines + ["ssh-ed25519 AAAA amonhen:iPhone"]) == addition.lines)
        func onHost(_ command: String) throws -> [String] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-fc", "ssh() { shift 3; HOME='\(home.path)' /bin/sh -c \"$1\"; }; " + PairedDevices.onHost("me@box:22", command)]
            try process.run()
            process.waitUntilExit()
            let text = try String(contentsOf: home.appendingPathComponent(".ssh/authorized_keys"), encoding: .utf8)
            return text.split(separator: "\n").map(String.init)
        }
        #expect(try onHost(PairedDevices.addCommand(addition.lines + ["ssh-ed25519 BBBB it's me"])) == addition.lines + ["ssh-ed25519 BBBB it's me"])
        #expect(try onHost(PairedDevices.removeLinesCommand(addition.lines)) == ["ssh-ed25519 BBBB it's me"])
    }

    /// 自動で新しくする門番は、このアプリとペアリングした端末の SSH 先だけ。
    @Test func updatesOnlyGatesOfThisApp() throws {
        func paired(_ name: String, _ key: String, _ engine: String) throws -> (line: String, device: PairedAccess.Device) {
            let addition = try PairedDevices.addition(device: name, keys: [key], existing: [], supported: [], engine: engine)
            return (addition.lines[0], .init(id: addition.gate.id, name: name, repositories: [],
                                             hosts: [.init(name: "box"), .init(name: name)]))
        }
        let mine = try paired("pad", "ssh-ed25519 AAAA", Self.engine)
        let phone = try paired("phone", "ssh-ed25519 CCCC", Self.engine)
        let other = try paired("other", "ssh-ed25519 BBBB", "/Applications/Other.app/Contents/Helpers/amonhen")
        let devices = [mine.device, phone.device, other.device]
        let all = [mine.line, phone.line, other.line]
        #expect(PairedGates.hosts(of: devices, lines: all, engine: Self.engine) == ["box", "pad", "phone"])
        // 行を消した端末は、もうペアリングしていない。
        #expect(PairedGates.hosts(of: devices, lines: [other.line], engine: Self.engine) == [])
    }
}
