import AmonhenKit
import SwiftUI
import UIKit

/// コミットとタグの署名の見せ方。macOS の SignatureStatus と同じ判定・アイコン・文言（iOS は UIKit の色）。
/// git の検証結果（`%G?`）に、信用度と「署名者がコミッター（タグはタガー）と一致するか」を加えて決める。
enum SignatureStatus: Hashable {
    case verified(trust: Int)
    case untrusted
    case signerMismatch
    case expired
    case revoked
    case bad
    case noKey
    case unsupported
    case pending

    init(status: String?, trust: String = "", emails: [SignerEmail] = [], committerEmail: String = "", kind: String? = nil) {
        guard let status else {
            self = .pending
            return
        }
        switch status {
        case "G", "U":
            let level = Self.trustLevel(trust, ssh: kind == "ssh")
            if status == "U" || level < 2 {
                self = .untrusted
            } else if CommitterMatch(emails: emails, committerEmail: committerEmail) == .mismatched {
                self = .signerMismatch
            } else {
                self = .verified(trust: level)
            }
        case "X", "Y": self = .expired
        case "R": self = .revoked
        case "B": self = .bad
        case "V": self = .unsupported
        default: self = .noKey
        }
    }

    /// 信用度の段階（3 は ultimate・full、2 は marginal、1 は undefined、0 は never）。SSH の署名は allowed signers に
    /// 載っていれば正しい（G）になるので、信用しているものとして 3 にする。
    static func trustLevel(_ trust: String, ssh: Bool) -> Int {
        if ssh { return 3 }
        switch trust.lowercased() {
        case "ultimate", "full", "fully": return 3
        case "marginal": return 2
        case "never": return 0
        default: return 1
        }
    }

    var symbol: String {
        switch self {
        case let .verified(trust): trust >= 3 ? "checkmark.seal.fill" : "checkmark.seal"
        case .untrusted: "checkmark.shield"
        case .signerMismatch: "person.crop.circle.badge.questionmark"
        case .expired: "clock.badge.exclamationmark"
        case .revoked: "exclamationmark.shield.fill"
        case .bad: "xmark.seal.fill"
        case .noKey: "questionmark.circle"
        case .unsupported: "exclamationmark.circle"
        case .pending: "seal"
        }
    }

    var color: UIColor {
        switch self {
        case .verified: .systemGreen
        case .untrusted, .signerMismatch: .systemYellow
        case .expired: .systemOrange
        case .revoked, .bad: .systemRed
        case .noKey, .unsupported: .secondaryLabel
        case .pending: .tertiaryLabel
        }
    }

    var label: String {
        switch self {
        case .verified: "Verified"
        case .untrusted: "Untrusted key"
        case .signerMismatch: "Unverified signer"
        case .expired: "Expired"
        case .revoked: "Revoked key"
        case .bad: "Bad signature"
        case .noKey: "No key"
        case .unsupported: "Can’t verify"
        case .pending: L("Checking…")
        }
    }

    func explanation(tag: Bool = false) -> String {
        switch self {
        case let .verified(trust):
            trust >= 3 ? (tag ? L("This tag has a valid signature from a trusted key.") : L("This commit has a valid signature from a trusted key."))
                : tag ? L("This tag has a valid signature. The key’s trust is marginal (partly trusted).")
                : L("This commit has a valid signature. The key’s trust is marginal (partly trusted).")
        case .untrusted: L("The signature is valid, but the key’s trust isn’t set. Check who owns the key and set its trust to make it Verified.")
        case .signerMismatch:
            tag ? L("The signature is valid, but the tagger’s email address isn’t listed on the signing key. Someone other than the tagger may have signed it.")
                : L("The signature is valid, but the committer’s email address isn’t listed on the signing key. Someone other than the committer may have signed it.")
        case .expired: L("The signature or the key has expired. It may have been valid when it was signed.")
        case .revoked: L("The signing key has been revoked. This signature can’t be trusted.")
        case .bad:
            tag ? L("The signature is invalid. The tag was changed after it was signed, or the signature is corrupt.")
                : L("The signature is invalid. The commit was changed after it was signed, or the signature is corrupt.")
        case .noKey: L("There’s no public key to verify the signature (it isn’t in the GPG keyring or the SSH allowed signers).")
        case .unsupported: L("This git can’t verify SSH signatures. It needs git 2.34 or later.")
        case .pending: L("Verifying the signature.")
        }
    }
}

/// 署名した鍵のメールアドレスと、コミッター（タグはタガー）のメールアドレスの関係（macOS と同じ）。
enum CommitterMatch: Equatable {
    case matched(String)
    case unconfirmed(String)
    case mismatched
    case unknown

    init(emails: [SignerEmail], committerEmail: String) {
        let email = committerEmail.lowercased()
        guard !emails.isEmpty, !email.isEmpty else {
            self = .unknown
            return
        }
        let same = emails.filter { $0.email.lowercased() == email }
        if same.contains(where: { ["u", "f", "m"].contains($0.validity) }) {
            self = .matched(committerEmail)
        } else if same.contains(where: { !["r", "e", "n"].contains($0.validity) }) {
            self = .unconfirmed(committerEmail)
        } else {
            self = .mismatched
        }
    }
}

/// 吹き出しに出す署名の項目（コミットの詳しい情報とタグの署名、History の検証の結果のどれからでも）。
protocol SignatureFields {
    var signer: String { get }
    var key: String { get }
    var fingerprint: String { get }
    var trust: String { get }
    var emails: [SignerEmail] { get }
}

extension CommitExtras.Signature: SignatureFields {}
extension SignatureCheck: SignatureFields {}

/// 署名の詳細の吹き出し（macOS の SignaturePopover と同じ項目）。iOS では検証はいつも SSH 先で行う。
struct SignatureDetailView: View {
    struct Tag {
        var name: String
        var message: String
    }

    let status: SignatureStatus
    let signature: (any SignatureFields)?
    let kind: String
    let committerEmail: String
    /// 検証した SSH 先。
    let host: String
    var tag: Tag?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: status.symbol).foregroundStyle(Color(status.color))
                Text(status.label).font(.headline)
                if let tag {
                    Text(L("Tag %@", "\(tag.name)")).font(.footnote).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            // 吹き出しが狭いので、検証した場所の札は見出しの下に（macOS は見出しの右端）。
            Text(L("Checked on %@", L("%@ (SSH host)", host)))
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color(status.color))
                .padding(.horizontal, 4)
                .background(Color(status.color).opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
            Text(status.explanation(tag: tag != nil))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        Text(row.label).font(.caption.weight(.medium)).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                        Text(row.value)
                            .font(row.mono ? .caption.monospaced() : .footnote)
                            .foregroundStyle(row.color)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            // 値の列の幅を決める（決めないと、測るときに折り返さない 1 行として数え、吹き出しが低くなって切れる）。
                            .frame(width: 180, alignment: .leading)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
    }

    private struct Row {
        let label: String
        let value: String
        var mono = false
        var color: Color = .primary
    }

    private var rows: [Row] {
        var rows: [Row] = []
        if let s = signature {
            if !s.signer.isEmpty { rows.append(Row(label: L("Signer"), value: s.signer)) }
            let label = tag == nil ? L("Committer email") : L("Tagger email")
            switch CommitterMatch(emails: s.emails, committerEmail: committerEmail) {
            case let .matched(email):
                rows.append(Row(label: label, value: L("Listed on the key (%@)", "\(email)"), color: .green))
            case let .unconfirmed(email):
                rows.append(Row(label: label, value: L("Listed on the key (%@), but that user ID isn’t confirmed", "\(email)"), color: .yellow))
            case .mismatched:
                rows.append(Row(label: label, value: L("Not listed on the key (%@)", "\(committerEmail)"), color: .orange))
            case .unknown:
                if !committerEmail.isEmpty {
                    rows.append(Row(label: label, value: L("Can’t check: the key’s email addresses can’t be read"), color: .secondary))
                }
            }
            let others = s.emails.filter { $0.email.lowercased() != committerEmail.lowercased() }
            if kind != "ssh", !others.isEmpty {
                let lines = others.map { e in
                    e.validity == "r" ? L("%@ (revoked)", "\(e.email)") : e.validity == "e" ? L("%@ (expired)", "\(e.email)") : e.email
                }
                rows.append(Row(label: L("Other IDs on the key"), value: lines.joined(separator: "\n")))
            }
        }
        rows.append(Row(label: L("Format"), value: kind == "ssh" ? "SSH" : kind == "x509" ? "X.509 (S/MIME)" : L("GPG (OpenPGP)")))
        if let s = signature {
            if !s.key.isEmpty { rows.append(Row(label: kind == "ssh" ? L("Public Key") : L("Key ID"), value: s.key, mono: true)) }
            if !s.fingerprint.isEmpty, s.fingerprint != s.key {
                rows.append(Row(label: L("Fingerprint"), value: Self.grouped(s.fingerprint), mono: true))
            }
            if kind != "ssh", !s.trust.isEmpty { rows.append(Row(label: L("Trust"), value: Self.trustText(s.trust))) }
        }
        let keys = kind == "ssh" ? "allowed signers" : "~/.gnupg"
        rows.append(Row(label: L("Checked on"), value: L("%@ on %@", keys, L("%@ (SSH host)", host))))
        if let tag, !tag.message.isEmpty { rows.append(Row(label: L("Message"), value: tag.message)) }
        return rows
    }

    /// 指紋を 4 文字ずつに区切る（読み上げて照らし合わせやすくする）。
    static func grouped(_ fingerprint: String) -> String {
        stride(from: 0, to: fingerprint.count, by: 4).map { i -> String in
            let start = fingerprint.index(fingerprint.startIndex, offsetBy: i)
            let end = fingerprint.index(start, offsetBy: 4, limitedBy: fingerprint.endIndex) ?? fingerprint.endIndex
            return String(fingerprint[start..<end])
        }.joined(separator: " ")
    }

    static func trustText(_ trust: String) -> String {
        switch trust.lowercased() {
        case "ultimate": L("ultimate (your own key)")
        case "full", "fully": L("full (fully trusted)")
        case "marginal": L("marginal (partly trusted)")
        case "never": L("never (not trusted)")
        default: L("%@ (trust not set)", "\(trust)")
        }
    }
}
