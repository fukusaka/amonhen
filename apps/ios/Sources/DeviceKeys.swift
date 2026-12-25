import AmonhenKit
import CryptoKit
import Security
import SwiftUI
import UIKit

/// この端末の SSH の鍵。初めて要るときに作り、Keychain に置く（この端末だけ。iCloud キーチェーンに同期しない、
/// バックアップから別の端末に戻らない）。秘密鍵は端末から出さない。
///
/// 2 本持ち、ログインでは先のものから試す: ハイブリッドの `ssh-mldsa44-ed25519`（OpenSSH 10.6 から）と、それを
/// 受け付けない SSH 先向けの `ssh-ed25519`。
///
/// ペアリングした Mac には、Mac ごとに別の組を使う（`host`）。Mac で許した範囲（`command=` の付いた行）を、利用者が
/// 自分で登録した SSH 先の、制限のない行で越えないように。
enum DeviceKeys {
    /// 試す順。
    static let kinds = ["ssh-mldsa44-ed25519", "ssh-ed25519"]

    private static let service = "io.github.fukusaka.amonhen.ssh-key"

    struct Key: Sendable {
        let kind: String
        let privateKey: String
        let publicKey: String
    }

    private static let lock = NSLock()

    /// 鍵（なければ作る）。`host` はペアリングした Mac（`user@host:port`）で、nil なら自分で登録する SSH 先の鍵。
    static func keys(pairedWith host: String? = nil) throws -> [Key] {
        lock.lock()
        defer { lock.unlock() }
        return try kinds.map { kind in
            let account = account(kind, host)
            if let stored = read(account, kind: kind) { return stored }
            let made = try NativeSSH.generateKey(kind: kind, comment: "amonhen")
            let key = Key(kind: kind, privateKey: made.private, publicKey: made.public)
            try write(key, account: account)
            return key
        }
    }

    /// ログインに渡す秘密鍵（試す順に続けたもの）。
    static func privateKeys(pairedWith host: String? = nil) throws -> String {
        try keys(pairedWith: host).map(\.privateKey).joined(separator: "\n")
    }

    /// ペアリングした Mac の鍵を捨てる（外したとき）。
    static func forget(pairedWith host: String) {
        lock.lock()
        defer { lock.unlock() }
        for kind in kinds { remove(account(kind, host)) }
    }

    private static func account(_ kind: String, _ host: String?) -> String {
        host.map { "paired.\($0).\(kind)" } ?? kind
    }

    /// 公開鍵の指紋（`SHA256:…`、OpenSSH と同じ形）。
    static func fingerprint(_ publicKey: String) -> String {
        let parts = publicKey.split(separator: " ")
        guard parts.count >= 2, let blob = Data(base64Encoded: String(parts[1])) else { return "" }
        return "SHA256:" + Data(SHA256.hash(data: blob)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }

    #if targetEnvironment(simulator)
    // シミュレータの ad-hoc の署名には Keychain の権限がない（errSecMissingEntitlement）。試すときだけ、
    // Application Support のファイルに置く。
    private static func simulatorFile(_ account: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("device-key-\(account).json")
    }

    private static func read(_ account: String, kind: String) -> Key? {
        guard let data = try? Data(contentsOf: simulatorFile(account)),
              let pair = try? JSONDecoder().decode([String].self, from: data), pair.count == 2 else { return nil }
        return Key(kind: kind, privateKey: pair[0], publicKey: pair[1])
    }

    private static func write(_ key: Key, account: String) throws {
        let data = try JSONEncoder().encode([key.privateKey, key.publicKey])
        try data.write(to: simulatorFile(account), options: [.atomic, .completeFileProtection])
    }

    private static func remove(_ account: String) {
        try? FileManager.default.removeItem(at: simulatorFile(account))
    }
    #else
    private static func read(_ account: String, kind: String) -> Key? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecReturnAttributes as String: true,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let item = result as? [String: Any],
              let data = item[kSecValueData as String] as? Data,
              let privateKey = String(data: data, encoding: .utf8),
              let publicKey = item[kSecAttrGeneric as String] as? Data
        else { return nil }
        return Key(kind: kind, privateKey: privateKey, publicKey: String(decoding: publicKey, as: UTF8.self))
    }

    private static func write(_ key: Key, account: String) throws {
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrLabel as String: "Amon Hen SSH key (\(key.kind))",
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false,
            kSecAttrGeneric as String: Data(key.publicKey.utf8),
            kSecValueData as String: Data(key.privateKey.utf8),
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw AmonhenError(description: L("Can’t keep the SSH key in the Keychain (%ld)", Int(status)))
        }
    }

    private static func remove(_ account: String) {
        SecItemDelete([
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ] as CFDictionary)
    }
    #endif
}

/// Settings > SSH Hosts > This Device’s Keys: 公開鍵を見せ、コピー・共有できるようにする（ペアリングしない SSH 先の
/// `authorized_keys` に自分で足す人向け）。
struct DeviceKeysView: View {
    @State private var keys: [DeviceKeys.Key] = []
    @State private var failure: String?

    var body: some View {
        Form {
            if let failure {
                Section { Text(failure).foregroundStyle(.red) }
            }
            ForEach(keys, id: \.kind) { key in
                Section {
                    Text(key.publicKey)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(4)
                        .truncationMode(.middle)
                    LabeledContent("Fingerprint") {
                        Text(DeviceKeys.fingerprint(key.publicKey)).font(.caption.monospaced())
                    }
                    Button("Copy Public Key") { UIPasteboard.general.string = key.publicKey }
                    ShareLink("Share Public Key", item: key.publicKey)
                } header: {
                    Text(key.kind)
                } footer: {
                    if key.kind == "ssh-mldsa44-ed25519" {
                        Text("Post-quantum hybrid key. Hosts with OpenSSH 10.6 or later accept it; others use the next key.")
                    }
                }
            }
            Section {
            } footer: {
                Text("The private keys stay in this device’s Keychain and aren’t synced to iCloud. To use them on a host, add a public key to ~/.ssh/authorized_keys there, or pair with Amon Hen on a Mac.")
            }
        }
        .navigationTitle("This Device’s SSH Keys")
        .task {
            do { keys = try DeviceKeys.keys() } catch { failure = "\(error)" }
        }
    }
}
