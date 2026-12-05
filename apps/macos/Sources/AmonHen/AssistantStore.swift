import CryptoKit
import Foundation

/// 残した AI の会話（1 つ）。開き直したら、最初に作ったプロンプトに問答を足して続けて聞ける。
struct SavedConversation: Codable {
    var id: UUID
    var title: String
    /// 最初の吹き出しに出す頼み（✨ の会話は用途の名前、自由な会話は最初の問い）。
    var request: String?
    /// ✨ から始めた会話か。
    var fromAction: Bool
    /// 用途（`AssistPurpose` の名前。返させる形の指定を足すのに使う）。
    var purpose: String
    /// 最初に作ったプロンプト（テンプレートを埋めたもの）。
    var basePrompt: String?
    /// 添えたファイル。
    var files: [AssistFile]
    var turns: [AssistTurn]
    var started: Date
    var updated: Date
}

/// 会話をリポジトリごとに手元に残す（`~/Library/Application Support/Amon Hen/conversations/<リポジトリの場所の
/// ハッシュ>.json`）。新しいものから `keep` 個。どこにも送らない。手元のリポジトリだけ（SSH 先は残さない）。
enum AssistantStore {
    static let keep = 20

    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Amon Hen/conversations", isDirectory: true)
    }

    private static func file(for repository: String) -> URL {
        let name = SHA256.hash(data: Data(repository.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".json")
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    /// リポジトリの会話（古いものから）。
    static func load(_ repository: String) -> [SavedConversation] {
        guard let data = try? Data(contentsOf: file(for: repository)),
              let list = try? decoder.decode([SavedConversation].self, from: data) else { return [] }
        return list
    }

    /// 会話を書く（同じ ID は置き換え、多すぎれば古いものから外す）。
    static func save(_ conversation: SavedConversation, in repository: String) {
        var list = load(repository).filter { $0.id != conversation.id }
        list.append(conversation)
        list.sort { $0.updated < $1.updated }
        if list.count > keep { list.removeFirst(list.count - keep) }
        write(list, in: repository)
    }

    static func remove(_ id: UUID, in repository: String) {
        let list = load(repository)
        guard list.contains(where: { $0.id == id }) else { return }
        write(list.filter { $0.id != id }, in: repository)
    }

    /// 残したすべての会話を消す（Settings > AI）。
    static func removeAll() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func write(_ list: [SavedConversation], in repository: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = try encoder.encode(list)
            try data.write(to: file(for: repository), options: .atomic)
        } catch {
            NSLog("AI の会話を残せない: %@", "\(error)")
        }
    }
}
