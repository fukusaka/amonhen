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

    /// `location` の SSH 先の今の鍵を覚え、その指紋を返す（利用者が指紋を確かめた後に呼ぶ）。
    public func trustHost(location: String) throws -> String {
        guard let s = amonhen_native_ssh_trust_host(raw, location) else { throw AmonhenError.last() }
        defer { amonhen_string_free(s) }
        return String(cString: s)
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
