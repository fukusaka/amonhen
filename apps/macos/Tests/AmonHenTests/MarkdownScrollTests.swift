import AmonhenKit
import AppKit
import Testing

@testable import AmonHen

/// Markdown の整形表示は、長い文書なら中身の高さまで伸ばし、下までスクロールできる（窓を広げた後も）。
@MainActor @Test func markdownScrollsToTheEndOfALongDocument() throws {
    let long = (1...200).map { "Line \($0)" }.joined(separator: "\n\n")
    let view = MarkdownView(blocks: MarkdownBlock.parse(long), path: "README.md") { _ in nil }
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled, .resizable], backing: .buffered,
        defer: false)
    window.contentView = view
    window.setContentSize(NSSize(width: 1200, height: 900))
    view.layoutSubtreeIfNeeded()
    let manager = try #require(view.text.layoutManager), container = try #require(view.text.textContainer)
    manager.ensureLayout(for: container)
    let used = manager.usedRect(for: container).height
    #expect(used > 2000)
    #expect(view.text.frame.height >= used)
}
