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
        let cellBlock = try #require(cellStyle.textBlocks.first as? NSTextTableBlock)
        #expect(cellStyle.textBlocks.count == 1)
        #expect(cellBlock.table is TableGrid)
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

    @Test func onlySafeLinksStayLinks() {
        let style = MarkdownStyle(textSize: 14, lineSpacing: 6)
        let string = style.attributedString(MarkdownBlock.parse(
            "[web](https://example.com) [file](file:///tmp/x) [remote](file://evil.example/x) [bad](javascript:alert)"
        ))
        var links: [URL] = []
        string.enumerateAttribute(.link, in: NSRange(location: 0, length: string.length)) { value, _, _ in
            if let url = value as? URL { links.append(url) }
        }
        #expect(links == [URL(string: "https://example.com")!, URL(string: "file:///tmp/x")!])
        #expect(string.string == "web file remote bad")
    }

    @Test func localReplyImagesDecodeFitAndFallBackGracefully() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "reglance-reply-img-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 400, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        let pngURL = dir.appending(path: "sample.png")
        try #require(rep.representation(using: .png, properties: [:])).write(to: pngURL)
        let jpgURL = dir.appending(path: "sample.jpg")
        try #require(rep.representation(using: .jpeg, properties: [:])).write(to: jpgURL)
        let corruptURL = dir.appending(path: "corrupt.png")
        try Data("not an image".utf8).write(to: corruptURL)
        let missingURL = dir.appending(path: "missing.png")

        let decodedPNG = try #require(ReplyImageStore.decode(url: pngURL))
        #expect(decodedPNG.size.width > 0 && decodedPNG.size.height > 0)
        #expect(ReplyImageStore.decode(url: jpgURL) != nil)
        #expect(ReplyImageStore.decode(url: corruptURL) == nil)
        #expect(ReplyImageStore.decode(url: missingURL) == nil)

        // Fitting keeps aspect ratio, fits width, caps at maxHeight, and avoids upscaling small images.
        #expect(ReplyImageView.fittedSize(for: CGSize(width: 1600, height: 900), maxWidth: 440, maxHeight: 320)
            == CGSize(width: 440, height: 247.5))
        #expect(ReplyImageView.fittedSize(for: CGSize(width: 1000, height: 1000), maxWidth: 600, maxHeight: 320)
            == CGSize(width: 320, height: 320))
        #expect(ReplyImageView.fittedSize(for: CGSize(width: 120, height: 80), maxWidth: 440, maxHeight: 320)
            == CGSize(width: 120, height: 80))

        // Rendering in a real headless window keeps text around a local image selectable.
        let replyWithImage = "Before image.\n\n![Sample](\(pngURL.path))\n\nAfter image."
        let (window, hosting) = showReply(replyWithImage)
        defer { window.orderOut(nil) }
        #expect(textViews(in: hosting).count == 2)
    }

    /// A reply image that isn't cached yet loads and takes its fitted size: the view must not
    /// be empty while loading, or SwiftUI never starts the load (a blank gap in 0.11.1).
    @Test func anUncachedReplyImageLoadsAndShows() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "reglance-reply-img-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 200, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0
        ))
        // 288 DPI, like the 300 DPI photos image models save: 100×50 points but 400×200 pixels.
        rep.size = CGSize(width: 100, height: 50)
        let url = dir.appending(path: "fresh.png")
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)
        #expect(ReplyImageStore.pixelSize(of: url) == CGSize(width: 400, height: 200))
        #expect(ReplyImageStore.decode(url: url).map(ReplyImageStore.pixelSize(of:)) == CGSize(width: 400, height: 200))

        let (plainWindow, plain) = showReply("Before image.\n\nAfter image.")
        defer { plainWindow.orderOut(nil) }
        let (window, hosting) = showReply("Before image.\n\n![Fresh](\(url.path))\n\nAfter image.")
        defer { window.orderOut(nil) }
        let deadline = Date.now.addingTimeInterval(3)
        while hosting.fittingSize.height < plain.fittingSize.height + 150, Date.now < deadline {
            RunLoop.main.run(until: .now.addingTimeInterval(0.05))
            hosting.layoutSubtreeIfNeeded()
        }
        #expect(hosting.fittingSize.height >= plain.fittingSize.height + 150)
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
