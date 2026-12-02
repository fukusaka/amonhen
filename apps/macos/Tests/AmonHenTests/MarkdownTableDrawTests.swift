import AmonhenKit
import AppKit
import Testing

@testable import AmonHen

private let table = "| a | b |\n|---|:-:|\n| <kbd>Tab</kbd> | x |\n| y | z |\n"

private func quoted(_ text: String) -> String {
    text.split(separator: "\n", omittingEmptySubsequences: false).map { "> " + $0 }.joined(separator: "\n")
}

/// 引用・囲み・差分の帯の中の表を描ける（前は NSTextTable が外の枠に `table` を送って落ちた）。
@MainActor @Test(arguments: ["quote", "alert", "nested", "diffAdded", "diffChanged", "diffRemoved", "diffQuote"])
func tableInsideFrameDraws(_ kind: String) throws {
    let view = switch kind {
    case "quote": MarkdownView(blocks: MarkdownBlock.parse(quoted(table)), path: "README.md") { _ in nil }
    case "alert": MarkdownView(blocks: MarkdownBlock.parse("> [!NOTE]\n" + quoted(table)), path: "README.md") { _ in nil }
    case "nested": MarkdownView(blocks: MarkdownBlock.parse(quoted(quoted(table))), path: "README.md") { _ in nil }
    case "diffAdded": MarkdownView(diff: MarkdownBlock.diff(before: "a\n", after: "a\n\n" + table), path: "README.md") { _ in nil }
    case "diffChanged": MarkdownView(diff: MarkdownBlock.diff(before: table, after: table + "| p | q |\n"), path: "README.md") { _ in nil }
    case "diffRemoved": MarkdownView(diff: MarkdownBlock.diff(before: "a\n\n" + table, after: "a\n"), path: "README.md") { _ in nil }
    default: MarkdownView(diff: MarkdownBlock.diff(before: "a\n", after: "a\n\n" + quoted(table)), path: "README.md") { _ in nil }
    }
    view.frame = NSRect(x: 0, y: 0, width: 600, height: 800)
    view.layoutSubtreeIfNeeded()
    let rep = try #require(view.text.bitmapImageRepForCachingDisplay(in: view.text.bounds))
    view.text.cacheDisplay(in: view.text.bounds, to: rep)
}
