import AppKit
import Testing
@testable import Reglance

/// Tables are drawn by TextKit 1 (`NSTextTable`). It used to throw `-[TableBox table]:
/// unrecognized selector` while drawing any table, because each cell sat inside a rounded box
/// block, and an exception thrown in `drawRect` ends the app.
@MainActor
@Suite(.serialized, .headlessWindows)
struct MarkdownTableDrawingTests {
    nonisolated static let replies: [String] = [
        "| a | b |\n|---|---|\n| 1 | 2 |",
        "| a |\n|---|\n| 1 |",
        "Intro.\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\nAfter.",
        "| a | b |\n|---|---|\n| 1 | 2 |\n\n| c | d |\n|---|---|\n| 3 | 4 |",
        "| a | b |\n|---|---|\n| 1 | 2 |\n\n```\ncode\n```",
        "```\ncode\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |",
        "| a | b | c |\n|---|---|---|\n| 1 |\n| | | |",
        "| **a** | `b` |\n|:--|--:|\n| [x](https://example.com) | ~~y~~ |",
        "- item\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n- item",
    ]

    /// Draws the reply, plain and selected. A thrown exception lands in the log, and one that
    /// escapes ends the test run, so either way a regression shows.
    @Test(arguments: Array(replies.indices))
    func drawsTableWithoutThrowing(_ index: Int) throws {
        let log = FileManager.default.temporaryDirectory.appending(path: "Exceptions-\(UUID()).log")
        defer { try? FileManager.default.removeItem(at: log) }
        ExceptionLog.install(file: log)
        defer { ExceptionLog.install() }

        let view = MarkdownTextView()
        view.frame = NSRect(x: 0, y: 0, width: 360, height: 600)
        view.show(MarkdownStyle(textSize: 14, lineSpacing: 3), Self.replies[index])
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        view.selectAll(nil)
        view.cacheDisplay(in: view.bounds, to: bitmap)

        #expect(!FileManager.default.fileExists(atPath: log.path))
    }

    /// The reply drawn 300pt wide, and the alpha of the pixel at a point.
    private func drawn(_ text: String) throws -> (view: MarkdownTextView, alpha: (CGFloat, CGFloat) -> CGFloat) {
        let view = MarkdownTextView()
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 200)
        view.show(MarkdownStyle(textSize: 14, lineSpacing: 3), text)
        let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / view.bounds.width
        return (view, { x, y in bitmap.colorAt(x: Int(x * scale), y: Int(y * scale))?.alphaComponent ?? 0 })
    }

    private func frame(of word: String, in view: MarkdownTextView) throws -> NSRect {
        let layout = try #require(view.layoutManager)
        let range = (view.string as NSString).range(of: word)
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layout.boundingRect(forGlyphRange: glyphs, in: try #require(view.textContainer))
    }

    /// Where the column of pixels at `x` turns from filled to clear, going down from `y`.
    private func fillEnd(below y: CGFloat, x: CGFloat, alpha: (CGFloat, CGFloat) -> CGFloat) -> CGFloat {
        var y = y
        while y < 400, alpha(x, y) > 0 { y += 0.5 }
        return y
    }

    /// The rounded fill pads the text, ends below the last row's padding, and leaves the block
    /// spacing clear before whatever follows. The last row used to be cut off by the next
    /// paragraph, because TextKit ignores a table's bottom margin.
    @Test(arguments: ["After.", "## After", "- After", "```\nAfter\n```", "| After | b |\n|---|---|\n| c | d |"])
    func tableHasSpaceBelowItBeforeAnyBlock(_ next: String) throws {
        let (view, alpha) = try drawn("Intro.\n\n| Head | B |\n|---|---|\n| cell | y |\n| LAST | y |\n\n" + next)
        let head = try frame(of: "Head", in: view)
        let last = try frame(of: "LAST", in: view)
        let after = try frame(of: "After", in: view)

        #expect(head.minX >= 12)
        #expect(alpha(150, head.minY - 4) > 0)              // the padding above the header is filled
        let end = fillEnd(below: last.midY, x: 150, alpha: alpha)
        #expect(end >= last.maxY + 6)                       // the last row keeps its padding
        #expect(after.minY - end >= 10)                     // then the space between blocks
    }

    /// Hairlines between rows stop short of the table's sides; the header's is stronger.
    @Test func rowLinesAreInsetHairlines() throws {
        let (view, alpha) = try drawn("| Head | B |\n|---|---|\n| cell | y |\n| LAST | y |")
        let head = try frame(of: "Head", in: view)
        let cell = try frame(of: "cell", in: view)
        let last = try frame(of: "LAST", in: view)
        func line(_ from: CGFloat, _ to: CGFloat, x: CGFloat) -> CGFloat {
            stride(from: from, through: to, by: 0.5).map { alpha(x, $0) }.max() ?? 0
        }
        let fill = alpha(150, head.minY - 4)
        let header = line(head.maxY, cell.minY, x: 150)
        let row = line(cell.maxY, last.minY, x: 150)
        #expect(header > row)
        #expect(row > fill)
        #expect(header < 0.5)                                // a system separator, not solid black
        #expect(line(cell.maxY, last.minY, x: 4) <= fill + 0.01) // inset from the side
    }

    @Test func columnsShareTheWidthByContent() {
        let shares = MarkdownStyle.columnShares([
            [(0, true), (8, true), (10, true)],
            [(5, false), (14, false), (60, false)],
        ])
        #expect(abs(shares.reduce(0, +) - 100) < 0.01)
        #expect(shares[0] < shares[1])
        #expect(shares[1] < shares[2])
        #expect(shares[2] < 75)                              // a long cell wraps, it doesn't squeeze
    }

    /// An empty cell keeps its column: the next cell's text doesn't move into it.
    @Test func emptyCellKeepsItsColumn() throws {
        let (view, _) = try drawn("|  | Left | Right |\n|---|---|---|\n| Price | 1 | 2 |")
        let price = try frame(of: "Price", in: view)
        let left = try frame(of: "Left", in: view)
        let one = try frame(of: "1", in: view)
        #expect(left.minX > price.maxX)
        #expect(abs(left.minX - one.minX) < 1)
    }

    /// While scrolling or streaming, AppKit redraws a reply in strips, and a strip can fall in
    /// the padding between two rows, where there is no text. TextKit used to draw nothing there,
    /// leaving a gap across the table with no fill, outline or line between the rows.
    @Test(arguments: [
        "Intro.\n\n| Head | B |\n|---|---|\n| cell | y |\n| LAST | y |\n\nAfter.",
        "| Head | B |\n|---|---|\n| a long cell that wraps onto several lines in its narrow column, several times over | y |\n| LAST | y |",
        "Intro.\n\n```\none\ntwo\n```\n\nAfter.",
    ], [3, 6, 20])
    func drawingInStripsMatchesDrawingAtOnce(_ text: String, _ height: Int) throws {
        let view = MarkdownTextView()
        view.frame = NSRect(x: 0, y: 0, width: 300, height: 240)
        view.show(MarkdownStyle(textSize: 14, lineSpacing: 3), text)
        let whole = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: whole)
        let scale = CGFloat(whole.pixelsWide) / view.bounds.width

        var gaps: [Int] = []
        for top in stride(from: 0, to: 240, by: height) {
            let strip = NSRect(x: 0, y: top, width: 300, height: height)
            let part = try #require(view.bitmapImageRepForCachingDisplay(in: strip))
            view.cacheDisplay(in: strip, to: part)
            for row in 0..<height {
                for x in [6, 100, 200, 280] {
                    let px = Int(CGFloat(x) * scale)
                    let expected = whole.colorAt(x: px, y: Int(CGFloat(top + row) * scale))?.alphaComponent ?? 0
                    let actual = part.colorAt(x: px, y: Int(CGFloat(row) * scale))?.alphaComponent ?? 0
                    if abs(expected - actual) > 0.02 { gaps.append(top + row) }
                }
            }
        }
        #expect(gaps.isEmpty)
    }

    /// The fill behind inline code ends with the code, also when the code ends its cell or
    /// paragraph. It used to run on to the edge, because the line break after it was filled too.
    @Test(arguments: ["| Head | B |\n|---|---|\n| `code` | y |\n| LAST | y |", "Some `code`\n\nAfter."])
    func inlineCodeFillEndsWithTheCode(_ text: String) throws {
        let (view, alpha) = try drawn(text)
        let code = try frame(of: "code", in: view)
        let inside = alpha(code.minX + 1, code.minY + 2)
        let beyond = alpha(code.minX + 60, code.midY)
        #expect(inside > beyond + 0.03)
    }
}
