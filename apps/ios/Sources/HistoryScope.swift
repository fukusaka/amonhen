import AmonhenKit
import UIKit

/// History に出す範囲（macOS の History の上の範囲の選択と、サイドバーで複数選んだ ref）。
enum HistoryScope: Equatable {
    struct RefKey: Equatable {
        let kind: RefKind
        let name: String
    }

    case all
    case current
    /// 選んだ ref（それぞれから辿れるコミットをまとめて出す）。名前で覚え、読み直すたびに今の位置へ付け替える。
    case refs([RefKey])

    /// 辿る起点。nil なら全ブランチ。
    func tips(in refs: Refs?) -> [Data]? {
        guard let refs else { return nil }
        switch self {
        case .all: return nil
        case .current: return refs.head.map { [$0] }
        case let .refs(keys):
            var tips = keys.compactMap { key in refs.items.first { $0.kind == key.kind && $0.name == key.name }?.target }
            // ブランチを 1 つ選んだら、その上流も一緒に辿る（先にある・遅れているコミットを両方見せる。今の ref から
            // 引くので、選んだあとの fetch で動いたものも出る。macOS と同じ）。
            if keys.count == 1, let key = keys.first, key.kind == .local,
               let item = refs.items.first(where: { $0.kind == .local && $0.name == key.name }),
               !item.gone, let upstream = item.detail,
               let target = (refs.items.first { $0.kind == .remote && $0.name == upstream }
                   ?? refs.items.first { $0.kind == .local && $0.name == upstream })?.target {
                tips.append(target)
            }
            return tips
        }
    }

    var refKeys: [RefKey] {
        if case let .refs(keys) = self { keys } else { [] }
    }

    /// 帯に出す説明。
    var summary: String? {
        switch self {
        case .all: nil
        case .current: "History of the current branch"
        case let .refs(keys): "History of " + keys.map(\.name).joined(separator: ", ")
        }
    }
}

extension HistoryViewController {
    /// 範囲を変えて読み直す。`select` があれば、読み直した後にそのコミットを選ぶ。
    func set(scope: HistoryScope, select commit: Data? = nil) {
        guard scope != self.scope || commit != nil else { return }
        self.scope = scope
        pendingSelection = commit
        reload()
    }

    /// その ref だけ・その ref を足す・外す（サイドバーの ref の長押し）。
    func scopeItems(for key: HistoryScope.RefKey, target: Data?) -> [UIMenuElement] {
        let keys = scope.refKeys
        var items: [UIMenuElement] = [
            UIAction(title: "Show Only This in History", image: UIImage(systemName: "line.3.horizontal.decrease.circle"),
                     state: keys == [key] ? .on : .off) { [weak self] _ in
                self?.set(scope: .refs([key]), select: target)
            },
        ]
        if keys.contains(key) {
            if keys.count > 1 {
                items.append(UIAction(title: "Remove from History", image: UIImage(systemName: "minus.circle")) { [weak self] _ in
                    self?.set(scope: .refs(keys.filter { $0 != key }))
                })
            }
        } else if !keys.isEmpty {
            items.append(UIAction(title: "Add to History", image: UIImage(systemName: "plus.circle")) { [weak self] _ in
                self?.set(scope: .refs(keys + [key]), select: target)
            })
        }
        return items
    }

    /// 今のブランチのボタンの長押しに足す、全ブランチ・今のブランチだけ。
    func scopeMenu() -> [UIMenuElement] {
        [
            UIAction(title: L("All Branches"), image: UIImage(systemName: "arrow.triangle.branch"), state: scope == .all ? .on : .off) {
                [weak self] _ in self?.set(scope: .all)
            },
            UIAction(title: "Current Branch Only", image: UIImage(systemName: "point.topleft.down.to.point.bottomright.curvepath"),
                     state: scope == .current ? .on : .off) { [weak self] _ in self?.set(scope: .current) },
        ]
    }

    /// 絞り込んでいる間、History の上に置く帯（何を出しているかと Show All）。
    func showScopeBand() {
        guard let summary = scope.summary else {
            tableView.tableHeaderView = nil
            return
        }
        let label = UILabel()
        label.text = summary
        label.font = .preferredFont(forTextStyle: .footnote)
        label.textColor = .secondaryLabel
        label.lineBreakMode = .byTruncatingMiddle
        let button = UIButton(configuration: .plain(), primaryAction: UIAction(title: L("Show All")) { [weak self] _ in
            self?.set(scope: .all)
        })
        button.configuration?.contentInsets = .zero
        let stack = UIStackView(arrangedSubviews: [UIImageView(image: UIImage(systemName: "line.3.horizontal.decrease")), label, button])
        stack.spacing = 8
        stack.alignment = .center
        stack.isLayoutMarginsRelativeArrangement = true
        stack.directionalLayoutMargins = .init(top: 6, leading: 16, bottom: 6, trailing: 16)
        stack.arrangedSubviews[0].tintColor = .secondaryLabel
        stack.arrangedSubviews[0].setContentHuggingPriority(.required, for: .horizontal)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        stack.backgroundColor = .secondarySystemBackground
        stack.frame = CGRect(x: 0, y: 0, width: tableView.bounds.width, height: 36)
        tableView.tableHeaderView = stack
    }
}
