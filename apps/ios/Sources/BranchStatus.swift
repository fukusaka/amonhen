import AmonhenKit
import SwiftUI
import UIKit

/// サイドバーのブランチの状態の吹き出し（macOS の BranchStatusPopover と同じ判定と文言）。行の右端の印（取り込み済み・
/// gone）を押したときと、長押しの Show Status から。何を意味するか、どこから分かったか、そのブランチの状態（上流・
/// 土台・最後のコミット・プルリクエスト）と、次にできること（消す・アーカイブ・プルリクエストを開く・作る）。
struct BranchStatusView: View {
    struct Facts {
        let item: RefItem
        let branch: BranchGroups.Branch?
        /// 既定のブランチ（`main`・`origin/main`）。
        let base: String?
        /// 今のブランチか（消せない）。
        let isHead: Bool
        /// ほかの worktree が checkout している。
        var otherWorktree: WorktreeInfo?
        /// このブランチから開いているプルリクエスト。
        var pullRequest: PullRequest?
        /// プルリクエストを作れる（GitHub のリポジトリで gh が使え、既定のブランチでない）。
        var canCreatePullRequest = false
    }

    let facts: Facts
    /// 既定のブランチにマージしたらコンフリクトするか（開いたときに 1 回だけ読む。調べないなら nil）。
    let predictMergeIntoBase: (@Sendable () -> MergeForecast?)?
    let onDelete: () -> Void
    let onArchive: () -> Void
    let onOpenWorktree: (String) -> Void
    let onCreatePullRequest: () -> Void

    @State private var forecast: String?
    @State private var forecastConflicts = false

    private static let dates: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    private var merged: Bool { (facts.branch?.merged == true && facts.branch?.atBase != true) || facts.branch?.pullRequest != nil }
    private var base: String { facts.base ?? "main" }
    /// 既定のブランチではなく、ほかのブランチに取り込み済み。
    private var mergedInto: String? { merged ? nil : facts.branch?.mergedInto }

    /// 見出し: いちばん大事な状態（記号・色・題・説明）。
    private var heading: (symbol: String, color: Color, title: String, explanation: String) {
        let item = facts.item
        let upstream = item.detail ?? ""
        if merged, let pr = facts.branch?.pullRequest {
            return ("arrow.triangle.merge", .green, L("Merged by pull request #%ld", Int(pr)),
                    L("Pull request #%1$ld was merged into %2$@ by squash or rebase with this branch’s tip as its head (read from GitHub). Its commits were rewritten on the way, so they aren’t in the local history, but their changes are. It is safe to delete.", Int(pr), base))
        }
        if merged, item.gone {
            return ("arrow.triangle.merge", .green, L("Merged and cleaned up on the remote"),
                    L("All of this branch’s commits are in %@, and its upstream %@ has been deleted on the remote (typically after the pull request was merged). It is safe to delete.", "\(base)", "\(upstream)"))
        }
        if merged {
            return ("arrow.triangle.merge", .green, L("Merged into %@", "\(base)"),
                    L("All of this branch’s commits are reachable from %@ (found in the local history, not from GitHub). A branch merged by squash or rebase on GitHub does not count, because its commits were rewritten.", "\(base)"))
        }
        if let into = mergedInto {
            return ("arrow.triangle.merge", .green, L("Merged into %@", "\(into)"),
                    L("All of this branch’s commits are reachable from %1$@ (found in the local history), but not yet from %2$@. It is listed under %1$@.", "\(into)", "\(base)"))
        }
        if item.gone {
            return ("icloud.slash", .orange, L("Upstream is gone"),
                    L("This branch tracks %@, which no longer exists on the remote. Its commits are not in %@ in the local history: the pull request was merged by squash or rebase, or it was closed without merging. Check before deleting.", "\(upstream)", "\(base)"))
        }
        if let other = facts.otherWorktree {
            return (other.main ? "house" : "arrow.triangle.branch", other.main ? .secondary : .green,
                    L("Checked out in the worktree “%@”", "\(other.name)"),
                    L("Git lets a branch be checked out in only one worktree, so it can’t be checked out here. Open that worktree to work on it (its folder: %@).", "\(other.path)"))
        }
        if item.ahead > 0 || item.behind > 0 {
            let title = item.ahead > 0 && item.behind > 0 ? L("Diverged from %@", "\(upstream)")
                : item.ahead > 0 ? L("Ahead of %@", "\(upstream)") : L("Behind %@", "\(upstream)")
            let text = item.ahead > 0 && item.behind > 0
                ? L("%1$ld commits here are not on the upstream, and %2$ld commits there are not here. Pull brings theirs in (merge or rebase), then Push sends yours.", Int(item.ahead), Int(item.behind))
                : item.ahead > 0 ? L("%ld commits here are not on the upstream yet. Push sends them.", Int(item.ahead))
                : L("%ld commits on the upstream are not here yet. Pull brings them in.", Int(item.behind))
            return ("arrow.up.arrow.down", .secondary, title, text)
        }
        return ("arrow.triangle.branch", .secondary, item.name, "")
    }

    private var rows: [(String, String, Color)] {
        let item = facts.item
        var rows: [(String, String, Color)] = [(L("Branch"), item.name, .primary)]
        if let target = item.target {
            rows.append((L("Tip"), String(target.map { String(format: "%02x", $0) }.joined().prefix(12)), .primary))
        }
        if let time = facts.branch?.time {
            rows.append((L("Last commit"), Self.dates.string(from: Date(timeIntervalSince1970: TimeInterval(time))), .primary))
        }
        if let upstream = item.detail {
            let state = item.gone ? L("%@ (deleted on the remote)", "\(upstream)")
                : [item.ahead > 0 ? L("%ld ahead", Int(item.ahead)) : nil, item.behind > 0 ? L("%ld behind", Int(item.behind)) : nil]
                    .compactMap { $0 }.joined(separator: ", ")
            rows.append((L("Upstream"), state.isEmpty ? upstream : item.gone ? state : "\(upstream) (\(state))",
                         item.gone ? .orange : .primary))
        }
        // 見出しが取り込み済み・gone・上流との差でも、ほかの worktree にあることは残す（macOS と同じ）。
        if let other = facts.otherWorktree { rows.append((L("Worktree"), other.name, .primary)) }
        if let parent = facts.branch?.parent, parent != mergedInto { rows.append((L("Built on"), parent, .primary)) }
        if merged || mergedInto != nil { rows.append((L("Merged into"), mergedInto ?? base, .green)) }
        if let pr = facts.pullRequest {
            rows.append((L("Pull Request"), "#\(pr.number) \(pr.title)" + (pr.isDraft ? " (draft)" : ""), .primary))
        }
        return rows
    }

    /// 既定のブランチへのマージの見込みを出すか（取り込み済み・既定のブランチそのものなら調べない）。
    private var checksForecast: Bool {
        predictMergeIntoBase != nil && !merged && facts.branch?.atBase != true && facts.item.name != base
            && !base.hasSuffix("/" + facts.item.name)
    }

    var body: some View {
        let heading = heading
        VStack(alignment: .leading, spacing: 10) {
            Label(heading.title, systemImage: heading.symbol)
                .font(.headline)
                .foregroundStyle(heading.color == .secondary ? .primary : heading.color)
            if !heading.explanation.isEmpty {
                Text(heading.explanation)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
                ForEach(rows.indices, id: \.self) { i in
                    GridRow {
                        Text(rows[i].0)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(rows[i].1)
                            .font(rows[i].0 == L("Tip") ? .caption.monospaced() : .footnote)
                            .foregroundStyle(rows[i].2)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if checksForecast {
                    GridRow {
                        Text(L("Merging into %@", "\(base)"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(forecast ?? L("Checking for conflicts…"))
                            .font(.footnote)
                            .foregroundStyle(forecast == nil ? Color.secondary : forecastConflicts ? Color.orange : Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            buttons
        }
        .padding(16)
        .frame(width: 340, alignment: .leading)
        .task {
            guard checksForecast, let predict = predictMergeIntoBase else { return }
            let answer = await Task.detached { predict() }.value
            forecast = answer?.text ?? L("Couldn’t check for conflicts.")
            forecastConflicts = answer?.conflicts?.isEmpty == false
        }
    }

    /// 次にできること。消すのは取り込み済みのときだけ（git の -d と同じく、取り込んでいないものは消さない）。
    @ViewBuilder private var buttons: some View {
        let item = facts.item
        HStack(spacing: 8) {
            if let other = facts.otherWorktree {
                Button(L("Open Worktree")) { onOpenWorktree(other.path) }.buttonStyle(.borderedProminent)
            }
            if !facts.isHead, facts.otherWorktree == nil {
                if merged { Button(L("Delete Branch"), action: onDelete).buttonStyle(.borderedProminent) }
                if facts.branch?.archived != true { Button(L("Archive"), action: onArchive).buttonStyle(.bordered) }
            }
            // プルリクエスト: 開いていればそれを開く。なければ、push 済み（上流があり先行コミットがない）で未マージの
            // ときに作る（macOS と同じ）。
            if let pr = facts.pullRequest {
                Button(L("Open Pull Request #%ld", Int(pr.number))) {
                    if let url = URL(string: pr.url) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.borderedProminent)
            } else if facts.canCreatePullRequest, !merged, item.detail != nil, !item.gone, item.ahead == 0 {
                Button(L("Create Pull Request…"), action: onCreatePullRequest).buttonStyle(.bordered)
            }
        }
        .controlSize(.small)
    }
}
