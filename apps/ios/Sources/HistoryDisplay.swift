import AmonhenKit
import UIKit

/// History の行に出す項目（macOS の `HistoryItems` と同じ値。設定の `historyItems` も同じ数）。
struct HistoryItems: OptionSet, Hashable {
    let rawValue: Int
    static let refs = HistoryItems(rawValue: 1)
    static let author = HistoryItems(rawValue: 2)
    static let date = HistoryItems(rawValue: 4)
    static let id = HistoryItems(rawValue: 8)
    static let signature = HistoryItems(rawValue: 16)
    static let ci = HistoryItems(rawValue: 32)
    static let all: HistoryItems = [.refs, .author, .date, .id, .signature, .ci]
}

extension HistoryOrder {
    /// 設定で使う名前（macOS と同じ）。
    var name: String { self == .topo ? "topo" : "date" }
    var title: String { self == .topo ? L("Topological Order") : L("Date Order") }
}

/// History の見せ方（macOS の History の上の表示のボタンのメニュー）。値は macOS と同じ名前で UserDefaults に置く。
enum HistoryDisplay {
    static let changed = Notification.Name("historyDisplayChanged")

    /// 並び順（既定は日付順）。
    static var order: HistoryOrder {
        get { UserDefaults.standard.string(forKey: "historyOrder") == "topo" ? .topo : .date }
        set {
            UserDefaults.standard.set(newValue.name, forKey: "historyOrder")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// 行に出す項目（既定はすべて）。
    static var items: HistoryItems {
        get {
            let defaults = UserDefaults.standard
            return defaults.object(forKey: "historyItems") == nil ? .all : HistoryItems(rawValue: defaults.integer(forKey: "historyItems"))
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "historyItems")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// コミットを 1 行で出す（macOS の One Line per Commit。既定は 2 行）。
    static var oneLine: Bool {
        get { UserDefaults.standard.bool(forKey: "compactHistoryRows") }
        set {
            UserDefaults.standard.set(newValue, forKey: "compactHistoryRows")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// 選んだコミットの祖先を強調する（macOS の Highlight Ancestors。既定はする）。
    static var highlightAncestors: Bool {
        get { UserDefaults.standard.object(forKey: "highlightAncestors") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "highlightAncestors")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// 詳細に作者のアバターを出す（macOS の Show Avatars。既定は出す）。切ると取りにも行かない。
    static var showAvatars: Bool {
        get { UserDefaults.standard.object(forKey: "showAvatars") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "showAvatars")
            NotificationCenter.default.post(name: changed, object: nil)
        }
    }

    /// 1 行で出すか（作者・日時・ID をどれも出さないときも 1 行。macOS と同じ）。
    static var oneLineRows: Bool { oneLine || items.isDisjoint(with: [.author, .date, .id]) }

    /// 行の高さ（表とグラフで共通）。1 行でも指で押せる高さは残す。
    static var rowHeight: CGFloat { oneLineRows ? 40 : 52 }

    /// 行に出す項目と見出し（出す順。macOS と同じ）。
    static let entries: [(HistoryItems, String)] = [
        (.refs, L("Branches and Tags")), (.author, L("Author")), (.date, L("Date")), (.id, L("Commit ID")),
        (.signature, L("Signature")), (.ci, L("CI Status")),
    ]

    /// 並び順と項目のメニュー（ブランチの名前の長押しの Display）。
    static func menu(folds: [UIMenuElement] = []) -> UIMenu {
        let orders = [HistoryOrder.date, .topo].map { order in
            UIAction(title: order.title, state: order == Self.order ? .on : .off) { _ in
                if order != Self.order { Self.order = order }
            }
        }
        let items = entries.map { item, title in
            UIAction(title: title, state: Self.items.contains(item) ? .on : .off) { _ in
                Self.items.formSymmetricDifference(item)
            }
        }
        let oneLine = UIAction(title: L("One Line per Commit"), state: Self.oneLine ? .on : .off) { _ in Self.oneLine.toggle() }
        return UIMenu(title: "Display", image: UIImage(systemName: "slider.horizontal.3"), children: [
            UIMenu(title: L("Order"), options: .displayInline, children: orders),
            UIMenu(options: .displayInline, children: [
                oneLine,
                UIAction(title: L("Highlight Ancestors"), state: Self.highlightAncestors ? .on : .off) { _ in
                    Self.highlightAncestors.toggle()
                },
                UIAction(title: L("Show Avatars"), subtitle: "Sends a hash of the email address to gravatar.com",
                         state: Self.showAvatars ? .on : .off) { _ in Self.showAvatars.toggle() },
            ]),
            UIMenu(options: .displayInline, children: folds),
            UIMenu(title: L("Items"), options: .displayInline, children: items),
        ])
    }
}
