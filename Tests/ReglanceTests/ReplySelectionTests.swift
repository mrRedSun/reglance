import AppKit
import ChatCore
import SwiftUI
import Testing
@testable import Reglance

/// A reply's text is one native text view, so a selection can run across paragraphs, lists,
/// code and tables. It used to be a stack of SwiftUI `Text`s, each selectable on its own.
@MainActor
@Suite(.serialized, .headlessWindows)
struct ReplySelectionTests {
    private let reply = """
    First paragraph with **bold** and a [link](https://example.com).

    ## A heading

    - one
    - two
      1. nested

    ```swift
    let x = 1
    ```

    | Name | Value |
    |:-----|------:|
    | a    | 1     |

    Last paragraph.
    """

    /// A reply shown the way both windows show it, in a window 480pt wide.
    private func showReply(_ text: String) -> (NSWindow, NSHostingView<some View>) {
        _ = NSApplication.shared
        let message = Message(role: .assistant, text: text)
        let view = MessageView(message: message, isStreaming: false, isLast: true, canRegenerate: false, onRegenerate: {})
            .frame(width: 480)
        let hosting = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 800),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = hosting
        WindowPresentation.prepare(window)
        window.orderFront(nil)
        hosting.layoutSubtreeIfNeeded()
        return (window, hosting)
    }

    private func textViews(in view: NSView) -> [MarkdownTextView] {
        (view as? MarkdownTextView).map { [$0] } ?? view.subviews.flatMap(textViews(in:))
    }

    @Test func aWholeReplyIsOneSelectableText() throws {
        let (window, hosting) = showReply(reply)
        defer { window.orderOut(nil) }
        let views = textViews(in: hosting)
        #expect(views.count == 1)
        let text = try #require(views.first)

        text.selectAll(nil)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        // What ⌘C writes.
        #expect(text.writeSelection(to: board, types: text.writablePasteboardTypes))
        let copied = try #require(board.string(forType: .string))
        for part in ["First paragraph with bold and a link.", "A heading", "one", "nested", "let x = 1", "Value", "Last paragraph."] {
            #expect(copied.contains(part), "Copying everything includes \(part)")
        }
        #expect(!copied.contains("**"), "Copies the text as shown, not its Markdown")
    }

    @Test func theTextViewIsAsTallAsItsText() throws {
        let (window, hosting) = showReply(reply)
        defer { window.orderOut(nil) }
        let text = try #require(textViews(in: hosting).first)
        let layout = try #require(text.layoutManager)
        let container = try #require(text.textContainer)
        layout.ensureLayout(for: container)
        let used = layout.usedRect(for: container)
        #expect(text.frame.width == 480)
        #expect(used.height > 150)
        #expect(abs(text.frame.height - ceil(used.height)) <= 1, "Nothing cut off or padded below")
    }

    /// SwiftUI probes narrow widths before it settles; measuring at one must leave the shown
    /// text wrapped at its real width.
    @Test func measuringDoesNotRewrapTheShownText() throws {
        let (window, hosting) = showReply(reply)
        defer { window.orderOut(nil) }
        let text = try #require(textViews(in: hosting).first)
        let wide = text.measure(width: 480).height
        let narrow = text.measure(width: 40).height
        #expect(narrow > wide)
        #expect(text.textContainer?.size.width == 480)
    }

    @Test func codeAndTablesSitInsideTheirBackgrounds() throws {
        let style = MarkdownStyle(textSize: 14, lineSpacing: 6)
        let string = style.attributedString(MarkdownBlock.parse(reply))
        let code = (string.string as NSString).range(of: "let x = 1")
        let codeStyle = try #require(string.attribute(.paragraphStyle, at: code.location, effectiveRange: nil) as? NSParagraphStyle)
        #expect(codeStyle.textBlocks.first is MarkdownBox)

        let cell = (string.string as NSString).range(of: "Value")
        let cellStyle = try #require(string.attribute(.paragraphStyle, at: cell.location, effectiveRange: nil) as? NSParagraphStyle)
        #expect(cellStyle.textBlocks.first is TableBox)
        #expect(cellStyle.textBlocks.last is NSTextTableBlock)
        #expect(cellStyle.alignment == .right)

        // Laid out, the code starts inside its padding.
        let storage = NSTextStorage(attributedString: string)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 480, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let glyphs = layout.glyphRange(forCharacterRange: code, actualCharacterRange: nil)
        #expect(layout.boundingRect(forGlyphRange: glyphs, in: container).minX >= 10)
    }

    @Test func onlyWebAndMailLinksStayLinks() {
        let style = MarkdownStyle(textSize: 14, lineSpacing: 6)
        let string = style.attributedString(MarkdownBlock.parse("[web](https://example.com) [file](file:///tmp/x)"))
        var links: [URL] = []
        string.enumerateAttribute(.link, in: NSRange(location: 0, length: string.length)) { value, _, _ in
            if let url = value as? URL { links.append(url) }
        }
        #expect(links == [URL(string: "https://example.com")!])
        #expect(string.string == "web file")
    }

    /// A streamed chunk replaces the text; what's selected in the part already shown stays.
    @Test func streamingKeepsTheSelection() {
        let text = MarkdownTextView()
        let style = MarkdownStyle(textSize: 14, lineSpacing: 6)
        text.show(style, "Hello there")
        text.setSelectedRange(NSRange(location: 0, length: 5))
        text.show(style, "Hello there, and more")
        #expect(text.selectedRange() == NSRange(location: 0, length: 5))
    }
}
