import AmonhenKit
import AppKit

/// Working Copy の下の worktree の行の右端（ⓘ）を押したときの吹き出し（署名の吹き出しと同じ作り）。行はフォルダの名前
/// だけなので、checkout しているブランチ・上流との差・変更の数・パス・ロックをここで見せる。値は選んでコピーできる。
final class WorktreePopover: NSViewController {
    struct Facts {
        let worktree: WorktreeInfo
        /// Working Copy がこの worktree を編集している（書き込む先）。
        let editing: Bool
        /// checkout しているブランチ（上流との差を出す）。
        var branch: RefItem?
        /// 変更のあるファイルの数（読めていなければ nil）。
        var changes: Int?
        /// フォルダがこの Mac にある（Finder・新しい窓で開ける）。
        var isLocal = true
    }

    private let facts: Facts
    private let onSwitch: () -> Void
    private let onAction: (SidebarViewController.WorktreeAction) -> Void
    /// ブランチの名前を押した: サイドバーのその行を見せる（選びはしない）。
    private let onRevealBranch: (String) -> Void

    init(facts: Facts, onSwitch: @escaping () -> Void, onAction: @escaping (SidebarViewController.WorktreeAction) -> Void,
         onRevealBranch: @escaping (String) -> Void) {
        self.facts = facts
        self.onSwitch = onSwitch
        self.onAction = onAction
        self.onRevealBranch = onRevealBranch
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let w = facts.worktree
        let gone = w.prunable != nil
        let (symbol, color): (String, NSColor) = gone ? ("exclamationmark.triangle", .systemOrange)
            : facts.editing ? ("pencil.circle", .controlAccentColor)
            : w.main ? ("house", .secondaryLabelColor) : ("arrow.triangle.branch", .systemGreen)
        let icon = NSImageView()
        icon.image = CommitHeaderRenderer.symbolImage(symbol, color: color, size: 18)
        let title = NSTextField(labelWithString: w.name)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        title.lineBreakMode = .byTruncatingMiddle
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var titles: [NSView] = [icon, title]
        // 札: 編集中・メインの作業ツリー・フォルダがない（署名の吹き出しの「検証した場所」の札と同じ形）。
        let tag = gone ? L("Folder is gone") : facts.editing ? L("Editing") : w.main ? L("Main worktree") : nil
        if let tag {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            let badge = NSTextField(labelWithString: " " + tag + " ")
            badge.font = .systemFont(ofSize: 10, weight: .medium)
            badge.textColor = color
            badge.wantsLayer = true
            badge.layer?.backgroundColor = color.withAlphaComponent(0.15).cgColor
            badge.layer?.cornerRadius = 4
            titles += [spacer, badge]
        }
        let header = NSStackView(views: titles)
        header.spacing = 6

        let explanation = gone
            ? L("Git still lists this worktree, but its folder is gone. If you moved the folder, locate it; otherwise Prune removes the entry.")
            : facts.editing ? L("Working Copy shows and commits to this worktree.")
            : L("Click the row to edit this worktree in Working Copy.")
        let explanationField = NSTextField(wrappingLabelWithString: explanation)
        explanationField.font = .systemFont(ofSize: 12)
        explanationField.textColor = .secondaryLabelColor
        explanationField.preferredMaxLayoutWidth = 380

        func value(_ s: String, mono: Bool = false, color: NSColor = .labelColor) -> NSTextField {
            let f = NSTextField(wrappingLabelWithString: s)
            f.isSelectable = true
            f.font = mono ? .monospacedSystemFont(ofSize: 11, weight: .regular) : .systemFont(ofSize: 12)
            f.textColor = color
            f.preferredMaxLayoutWidth = 290
            f.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
            return f
        }
        let shortHead = w.head.map { String($0.prefix(Titles.shortIDLength)) }
        var rows: [(String, NSView)] = []
        if let branch = w.branch {
            // 押すと、サイドバーの Branches のその行を見せる（ブランチが手元の一覧にあるときだけ押せる）。
            if facts.branch != nil {
                let link = NSButton(title: branch, target: self, action: #selector(revealBranch))
                link.isBordered = false
                link.attributedTitle = NSAttributedString(string: branch, attributes: [
                    .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.linkColor,
                ])
                link.toolTip = L("Show in the sidebar")
                link.lineBreakMode = .byTruncatingMiddle
                link.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                link.setContentHuggingPriority(.required, for: .horizontal)
                rows.append((L("Branch"), link))
            } else {
                rows.append((L("Branch"), value(branch)))
            }
        } else if w.bare {
            rows.append((L("Branch"), value(L("None (bare repository)"), color: .secondaryLabelColor)))
        } else {
            rows.append((L("Branch"), value(shortHead.map { L("Detached HEAD at %@", $0) } ?? L("detached HEAD"),
                                            color: .systemOrange)))
        }
        if let item = facts.branch, let upstream = item.detail {
            let state = item.gone ? L("%@ (deleted on the remote)", upstream)
                : [item.ahead > 0 ? L("%ld ahead", item.ahead) : nil, item.behind > 0 ? L("%ld behind", item.behind) : nil]
                    .compactMap { $0 }.joined(separator: L(", "))
            rows.append((L("Upstream"), value(state.isEmpty ? upstream : item.gone ? state : "\(upstream) (\(state))",
                                              color: item.gone ? .systemOrange : .labelColor)))
        }
        if w.branch != nil, let shortHead {
            rows.append((L("Tip"), value(shortHead, mono: true)))
        }
        if !gone, let changes = facts.changes {
            rows.append((L("Changes"), value(changes > 0 ? L("%ld files", changes) : L("No changes"),
                                             color: changes > 0 ? .labelColor : .secondaryLabelColor)))
        }
        rows.append((L("Folder"), value(w.path, mono: true)))
        if let locked = w.locked {
            rows.append((L("Locked"), value(locked.isEmpty ? L("Yes (no reason given)") : locked)))
        }

        let grid = NSGridView(views: rows.map { label, view in
            let l = NSTextField(labelWithString: label)
            l.font = .systemFont(ofSize: 11, weight: .medium)
            l.textColor = .secondaryLabelColor
            return [l, view]
        })
        grid.column(at: 0).xPlacement = .trailing
        // ブランチの名前（押せるボタン）を、ほかの値と同じ左の端にそろえる。
        grid.column(at: 1).xPlacement = .leading
        // 署名の吹き出しと同じく、表を中身の幅にし、折り返す値を縮めない。
        grid.setContentHuggingPriority(.init(749), for: .horizontal)
        grid.rowSpacing = 5
        grid.columnSpacing = 10
        for i in 0..<grid.numberOfRows { grid.row(at: i).rowAlignment = .firstBaseline }

        // 次にできること（右クリックのメニューのうち、よく使うもの）。
        let buttons = NSStackView()
        buttons.spacing = 8
        if gone {
            if !w.main {
                let locate = NSButton(title: L("Locate Moved Folder…"), target: self, action: #selector(locate))
                locate.bezelColor = .controlAccentColor
                buttons.addArrangedSubview(locate)
                buttons.addArrangedSubview(NSButton(title: L("Prune Worktrees"), target: self, action: #selector(prune)))
            }
        } else {
            if !facts.editing {
                let switchButton = NSButton(title: L("Switch to This Worktree"), target: self, action: #selector(switchTo))
                switchButton.bezelColor = .controlAccentColor
                buttons.addArrangedSubview(switchButton)
            }
            if facts.isLocal {
                buttons.addArrangedSubview(NSButton(title: L("Open in New Window"), target: self, action: #selector(newWindow)))
                buttons.addArrangedSubview(NSButton(title: L("Show in Finder"), target: self, action: #selector(reveal)))
            }
        }
        for b in buttons.arrangedSubviews { (b as? NSButton)?.controlSize = .small }

        let stack = NSStackView(views: [header, explanationField, grid] + (buttons.arrangedSubviews.isEmpty ? [] : [buttons]))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
        header.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
        stack.widthAnchor.constraint(equalToConstant: 420).isActive = true
        view = stack
    }

    @objc private func revealBranch() {
        if let branch = facts.worktree.branch { onRevealBranch(branch) }
    }

    @objc private func switchTo() {
        onSwitch()
    }

    @objc private func newWindow() {
        onAction(.newWindow)
    }

    @objc private func reveal() {
        onAction(.reveal)
    }

    @objc private func locate() {
        onAction(.locate)
    }

    @objc private func prune() {
        onAction(.prune)
    }
}
