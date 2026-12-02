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
