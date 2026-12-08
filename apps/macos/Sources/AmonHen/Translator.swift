import AppKit
import NaturalLanguage
import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// コミットメッセージの翻訳に使うもの。Apple の翻訳（macOS 15 から、Mac の中だけで訳す）か、Settings > AI で
/// 選んだ AI。
enum TranslationEngine: String, CaseIterable, Identifiable {
    case apple, ai
    var id: String { rawValue }

    var title: String {
        switch self {
        case .apple: L("Apple Translation")
        case .ai: L("The AI Above")
        }
    }
}

extension Settings {
    /// 翻訳に使うもの（既定は Apple の翻訳）。変えたら `assistantChanged` を知らせる。
    static var translationEngine: TranslationEngine {
        get { UserDefaults.standard.string(forKey: "translationEngine").flatMap(TranslationEngine.init) ?? .apple }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "translationEngine")
            NotificationCenter.default.post(name: .assistantChanged, object: nil)
        }
    }
}

/// コミットメッセージの翻訳。結果はコミットの詳細の、原文の箇所に出す（原文と翻訳はセグメントで切り替える）。
enum Translator {
    /// Apple の翻訳が使える macOS か。
    static var appleSupported: Bool {
        if #available(macOS 15.0, *) { true } else { false }
    }

    /// 実際に使うもの。選んだものが使えなければもう一方、どちらも使えなければ nil（切り替えを出さない）。
    static var engine: TranslationEngine? {
        let ai = Assistant.isConfigured
        switch Settings.translationEngine {
        case .apple: return appleSupported ? .apple : ai ? .ai : nil
        case .ai: return ai ? .ai : appleSupported ? .apple : nil
        }
    }

    /// 訳す先の言語。Settings の「翻訳と解説の言語」（「日本語」「English」「ja」など、自由に書ける欄）を
    /// 言語に読み替える。読み替えられなければアプリの表示の言語。
    static var targetLanguage: Locale.Language {
        resolveLanguage(Settings.assistantLanguage) ?? Locale.Language(identifier: L10n.language ?? "en")
    }

    /// 言語の名前（その言語自身・表示の言語・英語での名前）か言語のコードを、言語にする。分からなければ nil。
    nonisolated static func resolveLanguage(_ text: String) -> Locale.Language? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        // 書き方の違い（大文字・小文字、「中国語（簡体字）」の全角の括弧）は見ない。
        func key(_ s: String) -> String {
            s.lowercased().replacingOccurrences(of: "（", with: "(").replacingOccurrences(of: "）", with: ")")
                .replacingOccurrences(of: " ", with: "")
        }
        let wanted = key(name)
        let ids = Locale.LanguageCode.isoLanguageCodes.map(\.identifier) + ["zh-Hans", "zh-Hant", "pt-BR", "pt-PT"]
        // コードそのもの（`ja`・`zh-Hans`）。
        if let id = ids.first(where: { key($0) == wanted || key($0.replacingOccurrences(of: "-", with: "_")) == wanted }) {
            return Locale.Language(identifier: id)
        }
        let namers = [Locale.current, Locale(identifier: "en"), Locale(identifier: L10n.language ?? "en")]
        for id in ids.reversed() {  // 文字の種類のある書き方（zh-Hans）を、ただの zh より先に見る
            let own = Locale(identifier: id)
            let names = (namers + [own]).compactMap { $0.localizedString(forIdentifier: id) }
            if names.contains(where: { key($0) == wanted }) { return Locale.Language(identifier: id) }
        }
        return nil
    }

    /// 選んだもので訳す。AI なら流れてくる途中の訳を `onText` に渡す。
    static func translate(
        _ message: String, workdir: String?, host: AnyObject?, onText: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        switch engine {
        case .apple:
            guard #available(macOS 15.0, *), let host = host as? AppleTranslationHost else { throw Assistant.Failure(description: L("Needs macOS 15 or later.")) }
            let text = try await AppleTranslationHost.translate(message, host: host)
            onText(text)
            return text
        case .ai:
            return try await Assistant.run(.translate, variables: ["message": message], workdir: workdir, onText: onText)
        case nil:
            throw Assistant.Failure(description: L("Nothing to translate with. Choose one in Settings > AI."))
        }
    }

    // MARK: - メッセージを訳す単位に分ける

    /// 訳す単位。`lead`（箇条書きの印・字下げ）はそのまま残し、`text` だけを訳す。`translates` が偽のもの
    /// （空行・コードの行）は訳さずに戻す。
    struct Piece: Equatable {
        var lead: String
        var text: String
        var translates: Bool
    }

    /// 件名・段落・箇条書きの項目ごとに分ける。段落と項目の中の折り返し（git の慣習の 72 桁）は 1 行につなぐ
    /// （行ごとに訳すと文が途中で切れる）。字下げしたコードと ``` で囲んだ部分は訳さない。
    nonisolated static func pieces(of message: String) -> [Piece] {
        var pieces: [Piece] = []
        var fenced = false
        /// 今つないでいる段落か項目（nil なら次の行から新しく始める）。
        var open: Int?
        var openIndent = 0
        let bullet = try! NSRegularExpression(pattern: #"^(\s*)([-*+•]|\d+[.)])\s+"#)
        for (number, line) in message.components(separatedBy: "\n").enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                fenced.toggle()
                pieces.append(Piece(lead: line, text: "", translates: false))
                open = nil
                continue
            }
            if fenced || trimmed.isEmpty {
                pieces.append(Piece(lead: line, text: "", translates: false))
                open = nil
                continue
            }
            let indent = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
            let ns = line as NSString
            if number > 0, let match = bullet.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                let lead = ns.substring(with: match.range)
                pieces.append(Piece(lead: lead, text: ns.substring(from: match.range.upperBound), translates: true))
                open = pieces.count - 1
                openIndent = lead.count
                continue
            }
            // 項目の続きの行（項目の印より深く字下げしたもの）。
            if let index = open, !pieces[index].lead.isEmpty, indent >= openIndent - 1, indent > 0 {
                pieces[index].text += " " + trimmed
                continue
            }
            // 字下げしたコード（段落の続きでも、項目の続きでもないもの）。
            if indent >= 4 {
                pieces.append(Piece(lead: line, text: "", translates: false))
                open = nil
                continue
            }
            // 件名は 1 行で 1 つ（すぐ下に空行のない本文が続いても、つながない）。
            if number > 0, let index = open, pieces[index].lead.isEmpty {
                pieces[index].text += " " + trimmed
                continue
            }
            pieces.append(Piece(lead: "", text: trimmed, translates: true))
            open = number == 0 ? nil : pieces.count - 1
            openIndent = 0
        }
        return pieces
    }

    /// 訳したものを戻す。`translated` は `translates` の単位の順の訳。
    nonisolated static func join(_ pieces: [Piece], translated: [String]) -> String {
        var next = translated.makeIterator()
        return pieces.map { piece in
            piece.translates ? piece.lead + (next.next() ?? piece.text) : piece.lead
        }.joined(separator: "\n")
    }

    /// 訳の段落と項目を `width` 桁で折り返す（全角は 2 桁）。訳すときに 72 桁の改行をつないで 1 行にするので、
    /// 広い欄では 1 行がとても長くなる。原文と同じ git の慣習の幅に戻す。件名とコードの行は折り返さない。
    nonisolated static func fold(_ translated: String, width: Int = 72) -> String {
        let pieces = pieces(of: translated)
        var lines: [String] = []
        for (index, piece) in pieces.enumerated() {
            guard piece.translates, index > 0 else {
                lines.append(piece.lead + piece.text)
                continue
            }
            let indent = String(repeating: " ", count: displayWidth(piece.lead))
            let folded = foldLine(joiningWideLines(piece.text), width: max(width - displayWidth(piece.lead), 20))
            lines.append(contentsOf: folded.enumerated().map { ($0 == 0 ? piece.lead : indent) + $1 })
        }
        return lines.joined(separator: "\n")
    }

    /// 段落の行をつないだときに全角の文字の間に入った空白を除く（AI が折り返して返した日本語の段落）。
    private nonisolated static func joiningWideLines(_ text: String) -> String {
        let chars = Array(text)
        var out = ""
        for (i, c) in chars.enumerated() {
            if c == " ", i > 0, i + 1 < chars.count, isWide(chars[i - 1]), isWide(chars[i + 1]) { continue }
            out.append(c)
        }
        return out
    }

    /// 全角（日本語・中国語・韓国語の文字と全角の記号）か。
    nonisolated static func isWide(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x1100...0x115F).contains(v) || (0x2E80...0x303E).contains(v) || (0x3041...0x33FF).contains(v)
            || (0x3400...0x4DBF).contains(v) || (0x4E00...0x9FFF).contains(v) || (0xA000...0xA4CF).contains(v)
            || (0xAC00...0xD7A3).contains(v) || (0xF900...0xFAFF).contains(v) || (0xFE30...0xFE4F).contains(v)
            || (0xFF00...0xFF60).contains(v) || (0xFFE0...0xFFE6).contains(v) || (0x20000...0x3FFFD).contains(v)
    }

    nonisolated static func displayWidth(_ s: String) -> Int { s.reduce(0) { $0 + (isWide($1) ? 2 : 1) } }

    /// 行頭に来てはいけない文字・行末に来てはいけない文字（禁則）。
    private nonisolated static let noLineStart = Set("、。，．,.：；:;！？!?）」』】〕〉》］｝)]}・ーぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ々〜…")
    private nonisolated static let noLineEnd = Set("（「『【〔〈《［｛([{")

    /// 1 行を `width` 桁までの行に分ける。英語などは空白で、全角の文字はその前後で切る（禁則は守る）。
    /// 切れる所がなければ桁で切る。
    nonisolated static func foldLine(_ text: String, width: Int) -> [String] {
        let chars = Array(text)
        var lines: [String] = []
        var start = 0
        while start < chars.count {
            var used = 0, end = start, lastBreak: Int?
            while end < chars.count {
                let w = isWide(chars[end]) ? 2 : 1
                if used + w > width, end > start { break }
                used += w
                end += 1
                if end < chars.count, canBreak(before: end, in: chars) { lastBreak = end }
            }
            if end < chars.count, let lastBreak, lastBreak > start { end = lastBreak }
            lines.append(String(chars[start..<end]).trimmingCharacters(in: .whitespaces))
            start = end
            while start < chars.count, chars[start] == " " { start += 1 }
        }
        return lines.isEmpty ? [""] : lines
    }

    private nonisolated static func canBreak(before i: Int, in chars: [Character]) -> Bool {
        let prev = chars[i - 1], next = chars[i]
        if next == " " { return false }
        if prev == " " { return true }
        guard isWide(prev) || isWide(next) else { return false }
        return !noLineStart.contains(next) && !noLineEnd.contains(prev)
    }

    /// 訳さない部分を原文の書き方に戻す。訳さない印を付けても、文頭に動いたパスや URL の頭が大文字になる
    /// （`Src/cache.rs`）ので、大文字・小文字だけが違うものを原文の綴りにする。
    nonisolated static func restoreUntranslated(_ translated: String, source: String) -> String {
        var out = translated
        for range in untranslatedRanges(in: source) {
            let kept = String(source[range])
            var search = out.startIndex..<out.endIndex
            while let found = out.range(of: kept, options: .caseInsensitive, range: search) {
                if out[found] != kept { out.replaceSubrange(found, with: kept) }
                guard let next = out.range(of: kept, range: found.lowerBound..<out.endIndex) else { break }
                search = next.upperBound..<out.endIndex
            }
        }
        return out
    }

    /// 訳さない部分（`` `コード` ``・URL・コミット ID・パス）の範囲。macOS 26.4 から、この印を付けて渡す。
    nonisolated static func untranslatedRanges(in text: String) -> [Range<String.Index>] {
        let pattern = #"`[^`\n]+`|https?://\S+|\b[0-9a-f]{7,40}\b|(?:[\w.-]+/)+[\w.-]+"#
        let regex = try! NSRegularExpression(pattern: pattern)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text) }
    }
}

/// Apple の翻訳を呼ぶ口。翻訳の窓口は SwiftUI の `translationTask` からしか受け取れない（言語のデータが
/// なければ、そこで OS がダウンロードを確かめる）ので、見えない小さな SwiftUI のビューを詳細の欄に置いておく。
@available(macOS 15.0, *)
final class AppleTranslationHost {
    @Observable final class Model {
        var configuration: TranslationSession.Configuration?
        @ObservationIgnored var job: ((Session) async -> Void)?
    }

    /// `translationTask` が渡す窓口（Sendable ではない）を、訳す間だけ持ち回る包み。窓口はその処理の中でしか
    /// 使わない。
    nonisolated struct Session: @unchecked Sendable {
        let session: TranslationSession
    }

    private struct Host: View {
        let model: Model
        var body: some View {
            Color.clear.translationTask(model.configuration) { session in
                let box = Session(session: session)
                await model.job?(box)
            }
        }
    }

    private let model = Model()
    let view: NSView

    init() {
        // 隠すと `translationTask` が動かないことがあるので、透明な 1 点にする。
        let hosting = NSHostingView(rootView: Host(model: model))
        hosting.frame = NSRect(x: 0, y: 0, width: 1, height: 1)
        hosting.alphaValue = 0
        view = hosting
    }

    /// 同じ文と言語なら、前の訳をすぐ返す（Mac の中で訳すので、ファイルには残さない）。
    private static var cache: [String: String] = [:]

    static func translate(_ message: String, host: AppleTranslationHost) async throws -> String {
        let target = Translator.targetLanguage
        let key = target.maximalIdentifier + "\u{0}" + message
        if let cached = cache[key] { return cached }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(message)
        let source = recognizer.dominantLanguage.map { Locale.Language(identifier: $0.rawValue) }
        if let source, source.languageCode == target.languageCode,
           source.script == nil || target.script == nil || source.script == target.script {
            throw Assistant.Failure(description: L("The message is already in %@.", languageName(target)))
        }
        if let source, await LanguageAvailability().status(from: source, to: target) == .unsupported {
            throw Assistant.Failure(description: L("Apple Translation can’t translate %@ into %@.", languageName(source), languageName(target)))
        }
        let pieces = Translator.pieces(of: message)
        let texts = pieces.filter(\.translates).map(\.text)
        let started = CACurrentMediaTime()
        let translated: [String]
        do {
            translated = try await host.run(texts, source: source, target: target)
        } catch let error as CocoaError where error.code == .userCancelled {
            // ダウンロードのシートを閉じた。
            throw Assistant.Failure(description: L("The languages weren’t downloaded. Choose Translation again to download them."))
        }
        PerformanceLog.record("Translation (Apple)", ms: (CACurrentMediaTime() - started) * 1000)
        let result = Translator.join(pieces, translated: translated)
        cache[key] = result
        return result
    }

    private static func languageName(_ language: Locale.Language) -> String {
        Locale.current.localizedString(forIdentifier: language.minimalIdentifier) ?? language.minimalIdentifier
    }

    /// 前の頼みがまだ終わっていなければ、それはやめる（`translationTask` が前の処理を取り消す）。
    private var pending: (id: Int, continuation: CheckedContinuation<[String], Error>)?
    private var lastID = 0

    private func run(_ texts: [String], source: Locale.Language?, target: Locale.Language) async throws -> [String] {
        pending?.continuation.resume(throwing: CancellationError())
        pending = nil
        lastID += 1
        let id = lastID
        return try await withCheckedThrowingContinuation { continuation in
            pending = (id, continuation)
            model.job = { [weak self] session in
                do {
                    let out = try await Self.perform(session, texts: texts)
                    self?.finish(id, .success(out))
                } catch {
                    self?.finish(id, .failure(error))
                }
            }
            let configuration = TranslationSession.Configuration(source: source, target: target)
            if model.configuration == configuration {
                // 同じ言語の組でも、もう一度動かす。
                model.configuration?.invalidate()
            } else {
                model.configuration = configuration
            }
        }
    }

    private func finish(_ id: Int, _ result: Result<[String], Error>) {
        // 取り消した後に届いた結果は捨てる（続きはもう済んでいる）。
        guard let pending, pending.id == id else { return }
        self.pending = nil
        pending.continuation.resume(with: result)
    }

    /// 訳して、頼んだ順に並べ直す（返る順は決まっていない）。
    nonisolated private static func perform(_ box: Session, texts: [String]) async throws -> [String] {
        let requests = texts.enumerated().map { request($1, id: $0) }
        let responses = try await box.session.translations(from: requests)
        var out = texts
        for response in responses {
            if let id = response.clientIdentifier.flatMap(Int.init), out.indices.contains(id) {
                out[id] = Translator.restoreUntranslated(response.targetText, source: texts[id])
            }
        }
        return out
    }

    nonisolated private static func request(_ text: String, id: Int) -> TranslationSession.Request {
        if #available(macOS 26.4, *) {
            var attributed = AttributedString()
            var at = text.startIndex
            for range in Translator.untranslatedRanges(in: text) {
                attributed += AttributedString(String(text[at..<range.lowerBound]))
                var kept = AttributedString(String(text[range]))
                kept.skipsTranslation = true
                attributed += kept
                at = range.upperBound
            }
            attributed += AttributedString(String(text[at...]))
            return TranslationSession.Request(sourceText: attributed, clientIdentifier: String(id))
        }
        return TranslationSession.Request(sourceText: text, clientIdentifier: String(id))
    }
}
