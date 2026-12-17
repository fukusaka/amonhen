import Foundation
import Testing

@testable import AmonHen

/// コミットメッセージを訳す単位に分ける・戻す、言語の名前を読み替える。
@MainActor
struct TranslatorTests {
    private typealias Piece = Translator.Piece

    @Test func joinsWrappedLinesOfAParagraph() {
        let message = "Count cache hits\n\nThe hit rate shows whether\nthe cache size is right."
        #expect(Translator.pieces(of: message) == [
            Piece(lead: "", text: "Count cache hits", translates: true),
            Piece(lead: "", text: "", translates: false),
            Piece(lead: "", text: "The hit rate shows whether the cache size is right.", translates: true),
        ])
    }

    @Test func keepsTheSubjectApartFromABodyWithoutABlankLine() {
        #expect(Translator.pieces(of: "Subject\nBody line") == [
            Piece(lead: "", text: "Subject", translates: true),
            Piece(lead: "", text: "Body line", translates: true),
        ])
    }

    @Test func keepsBulletsAndTheirContinuationLines() {
        let message = "Subject\n\n- First item\n  that wraps\n- Second item\n1. Numbered"
        #expect(Translator.pieces(of: message) == [
            Piece(lead: "", text: "Subject", translates: true),
            Piece(lead: "", text: "", translates: false),
            Piece(lead: "- ", text: "First item that wraps", translates: true),
            Piece(lead: "- ", text: "Second item", translates: true),
            Piece(lead: "1. ", text: "Numbered", translates: true),
        ])
    }

    @Test func leavesCodeUntranslated() {
        let message = "Subject\n\nRun this:\n\n    cargo test\n\n```\nlet x = 1\n```"
        let pieces = Translator.pieces(of: message)
        #expect(pieces.filter(\.translates).map(\.text) == ["Subject", "Run this:"])
        #expect(Translator.join(pieces, translated: ["件名", "これを実行:"])
            == "件名\n\nこれを実行:\n\n    cargo test\n\n```\nlet x = 1\n```")
    }

    @Test func joinPutsTranslationsBackInOrder() {
        let pieces = Translator.pieces(of: "Subject\n\n- One\n- Two")
        #expect(Translator.join(pieces, translated: ["件名", "一", "二"]) == "件名\n\n- 一\n- 二")
    }

    @Test func foldsTranslatedParagraphsAt72Columns() {
        let paragraph = String(repeating: "キャッシュの当たりの割合を数える。", count: 6)
        let folded = Translator.fold("件名はそのまま長くても折り返さない" + String(repeating: "。", count: 40) + "\n\n" + paragraph)
        let lines = folded.components(separatedBy: "\n")
        #expect(lines[0].hasPrefix("件名"))
        #expect(Translator.displayWidth(lines[0]) > 72)
        #expect(lines.count > 3)
        #expect(lines.dropFirst(2).allSatisfy { Translator.displayWidth($0) <= 72 })
        #expect(lines.dropFirst(2).joined() == paragraph)
        // 句点は行頭に来ない。
        #expect(lines.dropFirst(2).allSatisfy { !$0.hasPrefix("。") })
    }

    @Test func foldsBulletsWithAHangingIndentAndKeepsCode() {
        let item = String(repeating: "項目の説明", count: 20)
        let folded = Translator.fold("件名\n\n- " + item + "\n\n    let x = 1 // " + String(repeating: "x", count: 80))
        let lines = folded.components(separatedBy: "\n")
        #expect(lines[2].hasPrefix("- "))
        #expect(lines[3].hasPrefix("  "))
        #expect(lines.contains("    let x = 1 // " + String(repeating: "x", count: 80)))
    }

    @Test func foldsEnglishAtSpaces() {
        let words = Array(repeating: "translation", count: 20).joined(separator: " ")
        let lines = Translator.foldLine(words, width: 72)
        #expect(lines.allSatisfy { $0.count <= 72 && !$0.hasPrefix(" ") && !$0.hasSuffix(" ") })
        #expect(lines.joined(separator: " ") == words)
    }

    @Test func dropsSpacesBetweenRewrappedJapaneseLines() {
        #expect(Translator.fold("件名\n\n一行目の\n続き") == "件名\n\n一行目の続き")
    }

    @Test func findsWhatNotToTranslate() {
        let text = "Fix `parse_args` in src/cli/main.rs (see 1a2b3c4d, https://example.com/x)"
        let found = Translator.untranslatedRanges(in: text).map { String(text[$0]) }
        #expect(found.contains("`parse_args`"))
        #expect(found.contains("src/cli/main.rs"))
        #expect(found.contains("1a2b3c4d"))
        #expect(found.contains { $0.hasPrefix("https://example.com/x") })
    }

    @Test func restoresTheCaseOfWhatIsNotTranslated() {
        let source = "Add a counter in src/cache.rs, see https://example.com/x"
        let translated = "Src/cache.rs にカウンタを追加。Https://example.com/x を参照"
        #expect(Translator.restoreUntranslated(translated, source: source)
            == "src/cache.rs にカウンタを追加。https://example.com/x を参照")
    }

    @Test func readsLanguageNamesAndCodes() {
        #expect(Translator.resolveLanguage("ja")?.languageCode == "ja")
        #expect(Translator.resolveLanguage("日本語")?.languageCode == "ja")
        #expect(Translator.resolveLanguage("English")?.languageCode == "en")
        #expect(Translator.resolveLanguage("german")?.languageCode == "de")
        #expect(Translator.resolveLanguage("zh-Hans")?.script == "Hans")
        #expect(Translator.resolveLanguage("Klingonish") == nil)
        #expect(Translator.resolveLanguage("  ") == nil)
    }
}
