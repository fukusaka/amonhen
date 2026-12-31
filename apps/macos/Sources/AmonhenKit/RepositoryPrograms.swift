import CAmonhen
import Foundation

/// リポジトリ自身の設定（`.git/config`）かフックが、git に動かさせるプログラム
/// （`crates/model/src/repo_programs.rs`）。
public struct RepositoryProgram: Decodable, Sendable, Hashable {
    /// 設定のキー（`filter.x.clean`）か、フックの名前（`pre-commit`）。
    public let name: String
    public let hook: Bool
    /// 設定の値か、フックのファイルの場所。
    public let command: String
    /// 書いてあるファイル。
    public let file: String
    /// submodule のものなら、その場所。
    public let submodule: String?
    /// いつ動くか（`view`・`commit`・`checkout`・`merge`・`network`・`other`）。
    public let when: String
}

/// リポジトリのプログラムと、今の扱い。
public struct RepositoryPrograms: Decodable, Sendable {
    public let programs: [RepositoryProgram]
    /// 利用者が許可した。
    public let allowed: Bool
    /// 今は止めている。
    public let held: Bool

    /// この FE には確認の画面があり、許可されるまでプログラムを止める（リポジトリを開く前に 1 回）。
    public static func askBeforeRunning() {
        amonhen_set_asks_programs(true)
    }

    /// 手元の作業ツリーで FE が自分で起動する、中で git を使うプログラム（gh・AI の CLI）に足す環境変数。止められない
    /// （古い git）なら投げるので、起動しないこと。
    public static func heldEnvironment(workdir: String) throws -> [String: String] {
        guard let out = amonhen_held_environment(workdir) else { throw AmonhenError.last() }
        defer { amonhen_string_free(out) }
        return try JSONDecoder().decode([String: String].self, from: Data(String(cString: out).utf8))
    }
}

extension AmonhenError {
    /// リポジトリのプログラムをまだ許可していないので断られた。確認を出し、許可されたらやり直す。
    public static func isProgramsHeld(_ error: Error) -> Bool {
        guard let error = error as? AmonhenError else { return false }
        return error.kind == "programsHeld" || amonhen_is_programs_held(error.description)
    }
}

extension Repository {
    /// リポジトリのプログラムと、止めているか。裏のスレッドで呼ぶ。
    public func programs() throws -> RepositoryPrograms {
        try info(["op": "repositoryPrograms"])
    }

    /// それらを動かしてよいかを、git を動かす機械で覚える（リポジトリには書かない）。裏のスレッドで呼ぶ。
    public func allowPrograms(_ allow: Bool) throws {
        try run(["op": "allowRepositoryPrograms", "allow": allow])
    }

    /// フックの中身（なければ nil）。裏のスレッドで呼ぶ。
    public func hookText(_ name: String) -> String? {
        struct Hook: Decodable { let text: String? }
        return try? info(["op": "hook", "name": name], as: Hook.self).text
    }
}
