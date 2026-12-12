import CAmonhen
import UIKit

// macOS の SyntaxColors.swift と同じテーマ（内蔵の配色・VSCode のテーマの読み込み）。色だけ UIColor にした。

extension Notification.Name {
    /// 構文の色のテーマ（明るい・暗い外観それぞれ）を変えた、テーマを読み込んだ・消した。
    static let syntaxThemeChanged = Notification.Name("syntaxThemeChanged")
}

/// 構文と差分の色の設定（macOS の Settings > Theme の Color Theme と同じ鍵）。
enum ThemeSettings {
    static var syntaxThemeLight: String {
        get { UserDefaults.standard.string(forKey: "syntaxThemeLight") ?? SyntaxTheme.system.name }
        set { UserDefaults.standard.set(newValue, forKey: "syntaxThemeLight"); changed() }
    }
    static var syntaxThemeDark: String {
        get { UserDefaults.standard.string(forKey: "syntaxThemeDark") ?? SyntaxTheme.system.name }
        set { UserDefaults.standard.set(newValue, forKey: "syntaxThemeDark"); changed() }
    }
    /// 差分はテーマの色でなく標準の色で。
    static var diffStandardColors: Bool {
        get { UserDefaults.standard.bool(forKey: "diffStandardColors") }
        set { UserDefaults.standard.set(newValue, forKey: "diffStandardColors"); changed() }
    }

    private static func changed() {
        reset()
        NotificationCenter.default.post(name: .syntaxThemeChanged, object: nil)
    }

    /// 描くたびにテーマを探さないよう、色を覚えておく（設定・読み込んだテーマが変わったら忘れる）。
    private static var syntaxCache: [UInt8: UIColor] = [:]
    private static var diffCache: [DiffColor: UIColor] = [:]

    static func reset() {
        syntaxCache = [:]
        diffCache = [:]
    }

    static func syntax(_ kind: UInt8) -> UIColor {
        if let color = syntaxCache[kind] { return color }
        let color = dynamic { $0.color(Int32(kind)) }
        syntaxCache[kind] = color
        return color
    }

    static func diff(_ kind: DiffColor) -> UIColor {
        if let color = diffCache[kind] { return color }
        let color = diffStandardColors ? kind.standard : dynamic { $0.diffColor(kind) }
        diffCache[kind] = color
        return color
    }

    /// 明るい・暗い外観で、それぞれのテーマの色になる色。
    static func dynamic(_ pick: (SyntaxTheme) -> UIColor) -> UIColor {
        let l = pick(SyntaxTheme.named(syntaxThemeLight) ?? .system)
        let d = pick(SyntaxTheme.named(syntaxThemeDark) ?? .system)
        if l == d { return l }
        return UIColor { $0.userInterfaceStyle == .dark ? d : l }
    }
}

/// 構文の種類ごとの色（選んだテーマの色）。
enum SyntaxPalette {
    static func color(_ kind: UInt8) -> UIColor { ThemeSettings.syntax(kind) }
}

/// 差分の地の色（選んだテーマの色。テーマが持たない色と、標準の色にしたときは macOS の標準の色）。
enum DiffPalette {
    static func color(_ kind: DiffColor) -> UIColor {
        ThemeSettings.diff(kind)
    }
    static var added: UIColor { color(.added) }
    static var removed: UIColor { color(.removed) }
    static var addedWord: UIColor { color(.addedWord) }
    static var removedWord: UIColor { color(.removedWord) }
    static var hunk: UIColor { color(.hunk) }
}

/// 差分の色の種類。テーマの `colors` の鍵（`#rrggbbaa`）と、テーマが持たないときの標準の色。
enum DiffColor: String, CaseIterable {
    /// 追加・削除の行の地。
    case added = "diffAdded", removed = "diffRemoved"
    /// 変わった単語の地。
    case addedWord = "diffAddedWord", removedWord = "diffRemovedWord"
    /// hunk の見出しの行の地。
    case hunk = "diffHunk"
    /// コンフリクトの Current・Incoming・共通の祖先の行と、マーカーの行の地。マージエディタも同じ色合い。
    case current = "conflictCurrent", incoming = "conflictIncoming", base = "conflictBase", marker = "conflictMarker"

    /// これまでの色（システムの色。明るい・暗いで OS が変える）。
    var standard: UIColor {
        switch self {
        case .added: UIColor.systemGreen.withAlphaComponent(0.16)
        case .removed: UIColor.systemRed.withAlphaComponent(0.16)
        case .addedWord: UIColor.systemGreen.withAlphaComponent(0.38)
        case .removedWord: UIColor.systemRed.withAlphaComponent(0.38)
        case .hunk: UIColor.systemBlue.withAlphaComponent(0.10)
        case .current: UIColor.systemBlue.withAlphaComponent(0.18)
        case .incoming: UIColor.systemGreen.withAlphaComponent(0.18)
        case .base: UIColor.systemGray.withAlphaComponent(0.18)
        case .marker: UIColor.systemOrange.withAlphaComponent(0.14)
        }
    }
}

/// 構文の色のテーマ。種類ごとの色（なければ文字の色）と、差分の色（なければ標準の色）。
struct SyntaxTheme: Codable, Hashable {
    var name: String
    /// 暗い外観向けか（一覧で明るい・暗いに分けて出す）。
    var dark: Bool
    /// 種類（`keyword` など）→ `#rrggbb`。
    var colors: [String: String]

    /// 種類の名前と `AmonhenSyntaxSpan` の定数。
    static let kinds: [(String, Int32)] = [
        ("keyword", AmonhenSyntaxSpan_KEYWORD), ("string", AmonhenSyntaxSpan_STRING), ("comment", AmonhenSyntaxSpan_COMMENT),
        ("number", AmonhenSyntaxSpan_NUMBER), ("function", AmonhenSyntaxSpan_FUNCTION), ("type", AmonhenSyntaxSpan_TYPE),
        ("constant", AmonhenSyntaxSpan_CONSTANT), ("property", AmonhenSyntaxSpan_PROPERTY),
        ("attribute", AmonhenSyntaxSpan_ATTRIBUTE), ("tag", AmonhenSyntaxSpan_TAG), ("operator", AmonhenSyntaxSpan_OPERATOR),
        ("variable", AmonhenSyntaxSpan_VARIABLE), ("escape", AmonhenSyntaxSpan_ESCAPE), ("module", AmonhenSyntaxSpan_MODULE),
    ]

    /// これまでの色（システムの色。明るい・暗いで OS が変える）。
    static let system = SyntaxTheme(name: "System", dark: false, colors: [:])

    func color(_ kind: Int32) -> UIColor {
        if self == .system { return Self.systemColors[kind] ?? .label }
        guard let name = Self.kinds.first(where: { $0.1 == kind })?.0 else { return .label }
        return colors[name].flatMap(UIColor.init(hex:)) ?? .label
    }

    /// 差分の色（テーマが持たなければ標準の色）。
    func diffColor(_ kind: DiffColor) -> UIColor {
        colors[kind.rawValue].flatMap(UIColor.init(hex:)) ?? kind.standard
    }

    private static let systemColors: [Int32: UIColor] = [
        AmonhenSyntaxSpan_KEYWORD: .systemPink, AmonhenSyntaxSpan_STRING: .systemRed, AmonhenSyntaxSpan_COMMENT: .systemGray,
        AmonhenSyntaxSpan_NUMBER: .systemPurple, AmonhenSyntaxSpan_FUNCTION: .systemBlue, AmonhenSyntaxSpan_TYPE: .systemTeal,
        AmonhenSyntaxSpan_CONSTANT: .systemPurple, AmonhenSyntaxSpan_PROPERTY: .systemCyan,
        AmonhenSyntaxSpan_ATTRIBUTE: .systemOrange, AmonhenSyntaxSpan_TAG: .systemPink, AmonhenSyntaxSpan_OPERATOR: .label,
        AmonhenSyntaxSpan_VARIABLE: .systemPink, AmonhenSyntaxSpan_ESCAPE: .systemOrange, AmonhenSyntaxSpan_MODULE: .systemBrown,
    ]

    private static func theme(_ name: String, dark: Bool, _ hex: [String], diff: [String: String]) -> SyntaxTheme {
        SyntaxTheme(name: name, dark: dark, colors: Dictionary(uniqueKeysWithValues: zip(kinds.map(\.0), hex)).merging(diff) { $1 })
    }

    /// 内蔵のテーマの差分の色: そのテーマの緑・赤・青・灰・橙に、標準の色と同じ濃さを付ける。
    static func diffColors(added: String, removed: String, blue: String, gray: String, orange: String) -> [String: String] {
        [
            DiffColor.added.rawValue: added + "29", DiffColor.removed.rawValue: removed + "29",
            DiffColor.addedWord.rawValue: added + "61", DiffColor.removedWord.rawValue: removed + "61",
            DiffColor.hunk.rawValue: blue + "1a", DiffColor.current.rawValue: blue + "2e",
            DiffColor.incoming.rawValue: added + "2e", DiffColor.base.rawValue: gray + "2e", DiffColor.marker.rawValue: orange + "24",
        ]
    }

    /// 内蔵のテーマ（どれも MIT などで公開された配色）。並びは kinds の順。
    static let builtIn: [SyntaxTheme] = [
        theme("Solarized Light", dark: false, ["#859900", "#2aa198", "#93a1a1", "#d33682", "#268bd2", "#b58900", "#cb4b16",
                                                "#268bd2", "#b58900", "#268bd2", "#657b83", "#b58900", "#dc322f", "#6c71c4"],
              diff: diffColors(added: "#859900", removed: "#dc322f", blue: "#268bd2", gray: "#93a1a1", orange: "#cb4b16")),
        theme("Solarized Dark", dark: true, ["#859900", "#2aa198", "#586e75", "#d33682", "#268bd2", "#b58900", "#cb4b16",
                                              "#268bd2", "#b58900", "#268bd2", "#839496", "#b58900", "#dc322f", "#6c71c4"],
              diff: diffColors(added: "#859900", removed: "#dc322f", blue: "#268bd2", gray: "#586e75", orange: "#cb4b16")),
        theme("Gruvbox Light", dark: false, ["#9d0006", "#79740e", "#928374", "#8f3f71", "#79740e", "#b57614", "#8f3f71",
                                              "#076678", "#427b58", "#9d0006", "#af3a03", "#076678", "#af3a03", "#427b58"],
              diff: diffColors(added: "#79740e", removed: "#9d0006", blue: "#076678", gray: "#928374", orange: "#af3a03")),
        theme("Gruvbox Dark", dark: true, ["#fb4934", "#b8bb26", "#928374", "#d3869b", "#b8bb26", "#fabd2f", "#d3869b",
                                            "#83a598", "#8ec07c", "#fb4934", "#fe8019", "#83a598", "#fe8019", "#8ec07c"],
              diff: diffColors(added: "#b8bb26", removed: "#fb4934", blue: "#83a598", gray: "#928374", orange: "#fe8019")),
        theme("Tomorrow", dark: false, ["#8959a8", "#718c00", "#8e908c", "#f5871f", "#4271ae", "#c99e00", "#f5871f",
                                         "#c82829", "#f5871f", "#c82829", "#3e999f", "#c82829", "#f5871f", "#3e999f"],
              diff: diffColors(added: "#718c00", removed: "#c82829", blue: "#4271ae", gray: "#8e908c", orange: "#f5871f")),
        theme("Tomorrow Night", dark: true, ["#b294bb", "#b5bd68", "#969896", "#de935f", "#81a2be", "#f0c674", "#de935f",
                                              "#cc6666", "#de935f", "#cc6666", "#8abeb7", "#cc6666", "#de935f", "#8abeb7"],
              diff: diffColors(added: "#b5bd68", removed: "#cc6666", blue: "#81a2be", gray: "#969896", orange: "#de935f")),
        theme("Nord", dark: true, ["#81a1c1", "#a3be8c", "#616e88", "#b48ead", "#88c0d0", "#8fbcbb", "#b48ead",
                                    "#88c0d0", "#d08770", "#81a1c1", "#81a1c1", "#d8dee9", "#ebcb8b", "#8fbcbb"],
              diff: diffColors(added: "#a3be8c", removed: "#bf616a", blue: "#81a1c1", gray: "#616e88", orange: "#d08770")),
    ]

    /// 読み込んだテーマ（VSCode のテーマから。`importedSyntaxThemes` に JSON で置く）。
    static var imported: [SyntaxTheme] {
        get {
            UserDefaults.standard.data(forKey: "importedSyntaxThemes")
                .flatMap { try? JSONDecoder().decode([SyntaxTheme].self, from: $0) } ?? []
        }
        set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "importedSyntaxThemes")
            ThemeSettings.reset()
            NotificationCenter.default.post(name: .syntaxThemeChanged, object: nil)
        }
    }

    static var all: [SyntaxTheme] { [.system] + builtIn + imported }

    static func named(_ name: String) -> SyntaxTheme? { all.first { $0.name == name } }
}

extension SyntaxTheme {
    /// VSCode のテーマの JSON（コメント・末尾のカンマあり、`include` で親を読む）から、種類ごとの色を拾う。
    /// TextMate のスコープを種類に当てはめるので近似になる。
    static func importVSCode(_ url: URL) throws -> SyntaxTheme {
        let json = try loadVSCode(url, depth: 0)
        let type = json["type"] as? String
        let background = (json["colors"] as? [String: Any])?["editor.background"] as? String
        let dark = type.map { $0 != "light" && $0 != "hcLight" }
            ?? background.flatMap(UIColor.init(hex:)).map { color in
                var brightness: CGFloat = 0
                color.getHue(nil, saturation: nil, brightness: &brightness, alpha: nil)
                return brightness < 0.5
            }
            ?? true
        // スコープ → 色（後に書いたものが勝つ）。
        var scopes: [String: String] = [:]
        for entry in json["tokenColors"] as? [[String: Any]] ?? [] {
            guard let color = (entry["settings"] as? [String: Any])?["foreground"] as? String else { continue }
            let names: [String] = (entry["scope"] as? [String])
                ?? (entry["scope"] as? String)?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
            // 「a b」（子孫の指定）は最後のスコープだけで見る。
            for name in names { scopes[String(name.split(separator: " ").last ?? "")] = String(color.prefix(7)) }
        }
        // 種類ごとに、当てはめるスコープを優先の順に。
        let targets: [String: [String]] = [
            "keyword": ["keyword.control", "keyword", "storage.modifier", "storage"],
            "string": ["string.quoted", "string"],
            "comment": ["comment.line", "comment"],
            "number": ["constant.numeric"],
            "function": ["entity.name.function", "support.function", "meta.function-call"],
            "type": ["entity.name.type", "support.type", "storage.type", "entity.name.class"],
            "constant": ["constant.language", "variable.other.constant", "constant"],
            "property": ["variable.other.property", "support.type.property-name", "variable.other.object.property"],
            "attribute": ["entity.other.attribute-name", "meta.attribute"],
            "tag": ["entity.name.tag"],
            "operator": ["keyword.operator"],
            "variable": ["variable.other", "variable"],
            "escape": ["constant.character.escape"],
            "module": ["entity.name.namespace", "entity.name.module", "support.module", "entity.name.type.module"],
        ]
        var colors: [String: String] = [:]
        for (kind, wanted) in targets {
            for target in wanted {
                // いちばん詳しく当たるスコープ（target そのものか、その親）。
                let hit = scopes.keys
                    .filter { target == $0 || target.hasPrefix($0 + ".") }
                    .max { $0.count < $1.count }
                if let hit, let color = scopes[hit] {
                    colors[kind] = color
                    break
                }
            }
        }
        // 差分の色（`colors` にあるものだけ。なければ標準の色）。行の地がなければ、変わった文字の地を使う（VSCode と同じ）。
        let ui = json["colors"] as? [String: Any] ?? [:]
        func hex(_ key: String) -> String? { (ui[key] as? String).flatMap(Self.normalizedHex) }
        let diff: [(DiffColor, String?)] = [
            (.added, hex("diffEditor.insertedLineBackground") ?? hex("diffEditor.insertedTextBackground")),
            (.removed, hex("diffEditor.removedLineBackground") ?? hex("diffEditor.removedTextBackground")),
            (.addedWord, hex("diffEditor.insertedTextBackground")),
            (.removedWord, hex("diffEditor.removedTextBackground")),
            (.current, hex("merge.currentContentBackground")),
            (.incoming, hex("merge.incomingContentBackground")),
            (.base, hex("merge.commonContentBackground")),
        ]
        for case let (kind, value?) in diff { colors[kind.rawValue] = value }
        let name = json["name"] as? String ?? url.deletingPathExtension().lastPathComponent
        return SyntaxTheme(name: name, dark: dark, colors: colors)
    }

    /// VSCode の色（`#rgb`・`#rgba`・`#rrggbb`・`#rrggbbaa`）を `#rrggbb` か `#rrggbbaa` にする。読めなければ nil。
    static func normalizedHex(_ value: String) -> String? {
        var s = value.trimmingCharacters(in: .whitespaces)
        guard s.hasPrefix("#") else { return nil }
        s.removeFirst()
        guard s.allSatisfy(\.isHexDigit) else { return nil }
        switch s.count {
        case 3, 4: return "#" + s.map { "\($0)\($0)" }.joined().lowercased()
        case 6, 8: return "#" + s.lowercased()
        default: return nil
        }
    }

    private static func loadVSCode(_ url: URL, depth: Int) throws -> [String: Any] {
        let text = String(decoding: try Data(contentsOf: url), as: UTF8.self)
        guard let object = try JSONSerialization.jsonObject(with: Data(stripJSONC(text).utf8)) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let include = object["include"] as? String, depth < 4 else { return object }
        // 親を先に、子で上書きする（tokenColors はつなげる）。
        var merged = try loadVSCode(url.deletingLastPathComponent().appendingPathComponent(include), depth: depth + 1)
        for (key, value) in object where key != "include" {
            if key == "tokenColors", let mine = value as? [Any], let parent = merged[key] as? [Any] {
                merged[key] = parent + mine
            } else if key == "colors", let mine = value as? [String: Any], let parent = merged[key] as? [String: Any] {
                merged[key] = parent.merging(mine) { $1 }
            } else {
                merged[key] = value
            }
        }
        return merged
    }

    /// JSONC（`//`・`/* */` のコメントと、閉じる前のカンマ）をふつうの JSON にする。文字列の中は触らない。
    static func stripJSONC(_ text: String) -> String {
        var out = ""
        var chars = Array(text)[...]
        var inString = false
        while let c = chars.first {
            chars = chars.dropFirst()
            if inString {
                out.append(c)
                if c == "\\", let next = chars.first {
                    out.append(next)
                    chars = chars.dropFirst()
                } else if c == "\"" {
                    inString = false
                }
                continue
            }
            if c == "\"" {
                inString = true
                out.append(c)
            } else if c == "/", chars.first == "/" {
                while let n = chars.first, n != "\n" { chars = chars.dropFirst() }
            } else if c == "/", chars.first == "*" {
                chars = chars.dropFirst()
                while let n = chars.first, !(n == "*" && chars.dropFirst().first == "/") { chars = chars.dropFirst() }
                chars = chars.dropFirst(2)
            } else if c == "," {
                // 次の空白でない文字が閉じかっこなら落とす。
                let rest = chars.drop { $0.isWhitespace }
                if rest.first != "}", rest.first != "]" { out.append(c) }
            } else {
                out.append(c)
            }
        }
        return out
    }
}


extension UIColor {
    /// `#rrggbb`・`#rrggbbaa` から。
    convenience init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6 || s.count == 8, let v = UInt64(s, radix: 16) else { return nil }
        let rgb = s.count == 8 ? v >> 8 : v
        let a = s.count == 8 ? CGFloat(v & 0xff) / 255 : 1
        self.init(red: CGFloat((rgb >> 16) & 0xff) / 255, green: CGFloat((rgb >> 8) & 0xff) / 255,
                  blue: CGFloat(rgb & 0xff) / 255, alpha: a)
    }
}
