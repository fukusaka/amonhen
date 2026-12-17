import AmonhenKit
import SwiftUI
import UIKit

/// サイドバーのタグの行の右端の印（どのリモートにもない・同じ名前の別のタグがあるリモートがある）。macOS の
/// TagStatusPopover と同じ判定と文言。
struct TagMark: Hashable {
    enum Kind: Hashable { case missing, different }
    let kind: Kind
    let title: String

    var symbol: String { kind == .different ? "exclamationmark.icloud" : "icloud.slash" }
    var color: UIColor { kind == .different ? .systemOrange : .secondaryLabel }

    /// 読んだリモートのどれかに別のタグがある、または、読んだどのリモートにもない。読んだリモートがなければ nil。
    init?(_ name: String, _ tagRemotes: TagRemotes?) {
        guard let tagRemotes else { return nil }
        let checked = tagRemotes.remotes.filter { $0.checked != nil }.map(\.name)
        guard !checked.isEmpty else { return nil }
        let different = checked.filter { tagRemotes.state(of: name, on: $0) == .different }
        if !different.isEmpty {
            kind = .different
            title = "A different tag with this name is on \(different.joined(separator: ", "))"
        } else if checked.allSatisfy({ tagRemotes.state(of: name, on: $0) == .missing }) {
            kind = .missing
            title = L("Not on any remote (as of the last fetch)")
        } else {
            return nil
        }
    }
}

/// 印を押したときの吹き出し: どこから分かったか（fetch のときに読んだ）、リモートごとの様子、次にできること
/// （push・置き換え）。
struct TagStatusView: View {
    struct Row: Identifiable {
        let remote: String
        /// まだ読んでいなければ nil。
        let state: TagRemotes.State?
        let checked: Date?
        var id: String { remote }
    }

    let name: String
    let commit: String?
    let mark: TagMark
    let rows: [Row]
    let onPush: (String) -> Void
    let onReplace: (String) -> Void

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        // 画面の文言と同じ言語で（端末の言語が日本語でも「12 秒前」と混ざらない）。
        f.locale = Locale(identifier: Bundle.main.preferredLocalizations.first ?? "en")
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: mark.symbol).foregroundStyle(Color(mark.color))
                Text(mark.title).fixedSize(horizontal: false, vertical: true)
            }
            .font(.headline)
            Text(mark.kind == .different
                ? L("There, a tag with the same name is a different tag: it points to another commit, or it is another annotated tag on the same commit. Fetch doesn’t overwrite your tag and Push is refused, so the two stay apart until one of them is replaced.")
                : L("Tags have no remote copies here the way branches do, so this was read from each remote at the last Fetch. Push doesn’t send tags; push this one to share it."))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
                field(L("Tag"), Text(name))
                if let commit { field(L("Commit"), Text(commit).font(.caption.monospaced())) }
                ForEach(rows) { row in field(row.remote, state(row)) }
            }
            let pushes = rows.filter { $0.state == .missing }
            let replaces = rows.filter { $0.state == .different }
            if !pushes.isEmpty || !replaces.isEmpty {
                HStack(spacing: 8) {
                    // macOS と同じく、最初のボタンだけ強調する。
                    ForEach(Array((pushes + replaces).enumerated()), id: \.offset) { index, row in
                        let push = row.state == .missing
                        let button = Button(push ? L("Push to %@…", "\(row.remote)") : L("Replace on %@…", "\(row.remote)")) {
                            push ? onPush(row.remote) : onReplace(row.remote)
                        }
                        if index == 0 { button.buttonStyle(.borderedProminent) } else { button.buttonStyle(.bordered) }
                    }
                }
                .controlSize(.small)
            }
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
    }

    private func field(_ label: String, _ value: some View) -> some View {
        GridRow {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            value.font(.footnote).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func state(_ row: Row) -> some View {
        let (text, color): (String, Color) = switch row.state {
        case .same?: (L("Has it"), .primary)
        case .different?: (L("Has a different tag with this name"), .orange)
        case .missing?: (L("Doesn’t have it"), .secondary)
        case nil: (L("Not checked yet (Fetch reads it)"), Color(UIColor.tertiaryLabel))
        }
        let when = row.checked.map { " · read " + Self.relative.localizedString(for: $0, relativeTo: Date()) } ?? ""
        return Text(text + when).foregroundStyle(color)
    }
}
