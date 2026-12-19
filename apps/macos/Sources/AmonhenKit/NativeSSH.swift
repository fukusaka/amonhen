#if AMONHEN_NATIVE_SSH
import CAmonhen
import Foundation

/// プロセスの中の SSH（コアの `amonhen-ssh`）。`ssh` コマンドを起動できない iOS で SSH 先を開くのに使う。
/// これで開いたリポジトリが手放すまで持っておく（`Repository` が持つ）。
public final class NativeSSH: @unchecked Sendable {
    let raw: OpaquePointer

    /// `key` は OpenSSH の形の秘密鍵（nil なら ssh-agent。シミュレータで試す用）、`knownHosts` は SSH 先の鍵を
    /// 確かめるファイル、`user` は場所に利用者名がないときの利用者名。
    public init(key: String?, passphrase: String? = nil, knownHosts: URL, user: String) throws {
        guard let raw = amonhen_native_ssh_new(key, passphrase, knownHosts.path, user) else {
            throw AmonhenError.last()
        }
        self.raw = raw
    }

    deinit {
        amonhen_native_ssh_free(raw)
    }

    /// 作った鍵。
    public struct GeneratedKey: Decodable, Sendable {
        /// 秘密鍵（OpenSSH の形、暗号化なし）。
        public let `private`: String
        /// 公開鍵の 1 行（`authorized_keys` の形）。
        public let `public`: String
        /// 公開鍵の指紋（`SHA256:…`）。
        public let fingerprint: String
    }

    /// 端末の鍵を作る。`kind` は `ssh-mldsa44-ed25519` か `ssh-ed25519`。
    public static func generateKey(kind: String, comment: String) throws -> GeneratedKey {
        guard let s = amonhen_ssh_generate_key(kind, comment) else { throw AmonhenError.last() }
        defer { amonhen_string_free(s) }
        return try JSONDecoder().decode(GeneratedKey.self, from: Data(String(cString: s).utf8))
    }

    /// `location` の SSH 先の今の鍵を覚え、その指紋を返す（利用者が指紋を確かめた後に呼ぶ）。
    public func trustHost(location: String) throws -> String {
        guard let s = amonhen_native_ssh_trust_host(raw, location) else { throw AmonhenError.last() }
        defer { amonhen_string_free(s) }
        return String(cString: s)
    }

    /// `location`（`ssh://user@host`）の SSH 先の、アプリ・TUI のブックマーク・探すフォルダ・最近開いたもの
    /// （`amonhen places` の JSON）。裏のスレッドで呼ぶ。
    public func places(location: String, daemons: String, hostOptions: String? = nil) throws -> Data {
        guard let out = amonhen_host_places_native_ssh(raw, location, daemons, hostOptions) else { throw AmonhenError.last() }
        defer { amonhen_string_free(out) }
        return Data(String(cString: out).utf8)
    }

    /// `location`（`ssh://host`）の機械の探すフォルダ `folder`（その機械から見た場所）の深さを変える（`amonhen places
    /// set-depth`）。SSH 先のエンジンを用意するので時間がかかる。裏のスレッドで呼ぶ。
    public func setScanDepth(location: String, folder: String, depth: Int, daemons: String, hostOptions: String? = nil) throws {
        guard amonhen_host_set_scan_depth_native_ssh(raw, location, folder, UInt32(max(1, depth)), daemons, hostOptions) == 0
        else { throw AmonhenError.last() }
    }

    /// `location`（`ssh://host/path`）の下を `depth` 段まで探し、見つけたリポジトリの場所を返す
    /// （`RemoteScan.findRepositories` の、この SSH を使う形）。SSH 先のエンジンを用意するので時間がかかる。裏のスレッドで呼ぶ。
    public func findRepositories(location: String, depth: Int, excludes: [String], daemons: String, hostOptions: String? = nil) throws -> [String] {
        guard let out = amonhen_find_remote_repositories_native_ssh(
            raw, location, UInt32(max(0, depth)), excludes.joined(separator: "\n"), daemons, hostOptions)
        else { throw AmonhenError.last() }
        defer { amonhen_string_free(out) }
        return String(cString: out).split(separator: "\n").map(String.init)
    }
}
#endif
