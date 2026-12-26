import AppKit
import SwiftUI

/// Renders a reply's Markdown: paragraphs, headings, bullet and numbered lists, tables,
/// and fenced code blocks, with inline styling (bold, italics, code, links) inside each block.
/// Deliberately small; unknown syntax falls through as plain paragraph text.
///
/// The whole text is one attributed string in one read-only `NSTextView`, so a selection runs
/// across paragraphs, lists, code and tables. (SwiftUI selects within a single `Text` only.)
struct MarkdownText: NSViewRepresentable {
    let text: String
    var textSize: CGFloat
    var lineSpacing: CGFloat

    init(_ text: String, textSize: CGFloat, lineSpacing: CGFloat) {
        self.text = text
        self.textSize = textSize
        self.lineSpacing = lineSpacing
    }

    func makeNSView(context: Context) -> MarkdownTextView {
        let view = MarkdownTextView()
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: MarkdownTextView, context: Context) {
        view.show(MarkdownStyle(textSize: textSize, lineSpacing: lineSpacing), text)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MarkdownTextView, context: Context) -> CGSize? {
        let width = max(1, proposal.width ?? 10_000)
        let used = nsView.measure(width: width)
        return CGSize(width: proposal.width ?? ceil(used.width), height: ceil(used.height))
    }

    /// Inline Markdown (bold, italics, code, links) as SwiftUI shows it. Web, mail and
    /// local file links stay clickable; remote http(s) images become clickable links rather
    /// than loading over the network; other schemes are dropped, keeping their text.
    static func inline(_ text: String) -> AttributedString {
        let prepared = linkifyUntitledRemoteImages(in: text)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var result = (try? AttributedString(markdown: prepared, options: options)) ?? AttributedString(text)
        for run in result.runs {
            if let link = run.link {
                if !isAllowedLink(link) { result[run.range].link = nil }
            } else if let imageURL = run.imageURL, isWebURL(imageURL) {
                result[run.range].link = imageURL
            }
            if run.imageURL != nil { result[run.range].imageURL = nil }
        }
        return result
    }

    static func isAllowedLink(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto":
            true
        case "file":
            (url.host == nil || url.host?.isEmpty == true || url.host?.lowercased() == "localhost")
                && !url.path.isEmpty
        default:
            false
        }
    }

    private static func isWebURL(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    /// `AttributedString(markdown:)` drops `![](url)` completely when alt text is empty.
    /// Convert empty-alt remote images outside inline code spans into `[url](url)` so they stay links.
    private static func linkifyUntitledRemoteImages(in text: String) -> String {
        guard text.contains("![](") else { return text }
        var output = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "`" {
                let start = index
                while index < text.endIndex, text[index] == "`" { index = text.index(after: index) }
                let count = text.distance(from: start, to: index)
                var scan = index
                var closed = false
                while scan < text.endIndex {
                    if text[scan] == "`" {
                        let runStart = scan
                        while scan < text.endIndex, text[scan] == "`" { scan = text.index(after: scan) }
                        if text.distance(from: runStart, to: scan) == count {
                            output.append(contentsOf: text[start..<scan])
                            index = scan
                            closed = true
                            break
                        }
                    } else {
                        scan = text.index(after: scan)
                    }
                }
                if !closed {
                    output.append(contentsOf: text[start...])
                    break
                }
                continue
            }
            if text[index...].hasPrefix("![]("),
               let match = text[index...].prefixMatch(of: /!\[\]\((https?:\/\/[^\s)]+)\)/) {
                output.append("[\(match.1)](\(match.1))")
                index = match.range.upperBound
                continue
            }
            output.append(text[index])
            index = text.index(after: index)
        }
        return output
    }
}

/// Sizes for one rendering: the conversation's text size and leading, or a document card's.
struct MarkdownStyle: Equatable {
    var textSize: CGFloat
    var lineSpacing: CGFloat

    /// Space between blocks: paragraphs, lists, tables and code.
    var blockSpacing: CGFloat { textSize * 0.75 }
    var itemSpacing: CGFloat { textSize * 0.35 }
    var font: NSFont { .systemFont(ofSize: textSize) }

    /// The blocks as one string. Each block's last line carries the space below it, so the
    /// newline between blocks never adds an empty line. TextKit ignores a table's margins and
    /// its cells', so the block after a table carries that space above it instead.
    func attributedString(_ blocks: [MarkdownBlock]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        var afterTable = false
        for (index, block) in blocks.enumerated() {
            let part = render(block)
            guard part.length > 0 else { continue }
            if result.length > 0 {
                breakLine(result)
            }
            if afterTable { spaceAbove(part) }
            if index < blocks.count - 1, !block.isTable { spaceBelow(part, isBoxed: block.isBoxed) }
            result.append(part)
            afterTable = block.isTable
        }
        return result
    }

    private func render(_ block: MarkdownBlock) -> NSMutableAttributedString {
        switch block {
        case .paragraph(let text):
            return inline(text, font: font, paragraph: paragraphStyle())
        case .heading(let level, let text):
            return inline(text, font: .systemFont(ofSize: textSize + (level == 1 ? 2.5 : 1), weight: .semibold),
                          paragraph: paragraphStyle())
        case .list(let items):
            return list(items)
        case .table(let table):
            return self.table(table)
        case .code(let code):
            return self.code(code)
        }
    }

    private func paragraphStyle() -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        return style
    }

    /// Adds the space between this block and the next to its last paragraph. A boxed block
    /// (code, table) gets it outside its background.
    private func spaceBelow(_ part: NSMutableAttributedString, isBoxed: Bool) {
        let string = part.string as NSString
        let last = string.paragraphRange(for: NSRange(location: max(0, string.length - 1), length: 0))
        guard let style = (part.attribute(.paragraphStyle, at: last.location, effectiveRange: nil) as? NSParagraphStyle)?
            .mutableCopy() as? NSMutableParagraphStyle else { return }
        if isBoxed, let outer = style.textBlocks.first {
            outer.setWidth(blockSpacing, type: .absoluteValueType, for: .margin, edge: .maxY)
        } else {
            style.paragraphSpacing = blockSpacing
        }
        part.addAttribute(.paragraphStyle, value: style, range: last)
    }

    /// Adds the space below a table above the block after it. TextKit honors a top margin on a
    /// table or a code block (outside its background, `fillRounded`), and paragraph spacing
    /// before anything else.
    private func spaceAbove(_ part: NSMutableAttributedString) {
        let first = (part.string as NSString).paragraphRange(for: NSRange(location: 0, length: 0))
        guard let style = (part.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?
            .mutableCopy() as? NSMutableParagraphStyle else { return }
        if let cell = style.textBlocks.first as? NSTextTableBlock {
            cell.table.setWidth(blockSpacing, type: .absoluteValueType, for: .margin, edge: .minY)
        } else if let box = style.textBlocks.first {
            box.setWidth(blockSpacing, type: .absoluteValueType, for: .margin, edge: .minY)
        } else {
            style.paragraphSpacingBefore = blockSpacing
            part.addAttribute(.paragraphStyle, value: style, range: first)
        }
    }

    /// Ends the last paragraph. The line break keeps its font and paragraph style only: TextKit
    /// fills a line break's background to the edge, so inline code there would run on past its text.
    private func breakLine(_ text: NSMutableAttributedString) {
        let last = text.attributes(at: text.length - 1, effectiveRange: nil)
        text.append(NSAttributedString(string: "\n", attributes: last.filter { [.font, .paragraphStyle].contains($0.key) }))
    }

    // MARK: Blocks

    private func list(_ items: [MarkdownBlock.ListItem]) -> NSMutableAttributedString {
        let markerFont = NSFont.monospacedDigitSystemFont(ofSize: textSize, weight: .regular)
        let markerWidth = items.map { ($0.marker as NSString).size(withAttributes: [.font: markerFont]).width }.max() ?? 0
        let result = NSMutableAttributedString()
        for (index, item) in items.enumerated() {
            let indent = CGFloat(item.depth) * 16 + 4
            let style = paragraphStyle()
            style.firstLineHeadIndent = indent
            style.headIndent = indent + markerWidth + 6
            style.tabStops = [NSTextTab(textAlignment: .left, location: style.headIndent)]
            if index < items.count - 1 { style.paragraphSpacing = itemSpacing }

            let line = NSMutableAttributedString(string: item.marker + "\t", attributes: [
                .font: markerFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style,
            ])
            line.append(inline(item.text, font: font, paragraph: style))
            if index > 0 { result.append(NSAttributedString(string: "\n", attributes: [.font: font, .paragraphStyle: style])) }
            result.append(line)
        }
        return result
    }

    private func code(_ code: String) -> NSMutableAttributedString {
        let box = MarkdownBox.code()
        let style = paragraphStyle()
        style.textBlocks = [box]
        return NSMutableAttributedString(string: code.isEmpty ? " " : code, attributes: [
            .font: NSFont.monospacedSystemFont(ofSize: textSize - 2, weight: .regular),
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: style,
        ])
    }

    /// A text table on a rounded background, with hairlines between rows inset from its edges
    /// and a stronger one under the header. Each cell is a paragraph, so long cells wrap within
    /// their column, and each column's width follows its content. The table ignores its own
    /// padding, so the cells along its edges pad it.
    private func table(_ table: MarkdownBlock.Table) -> NSMutableAttributedString {
        let grid = TableGrid()
        let lastColumn = table.header.count - 1
        grid.numberOfColumns = table.header.count
        grid.collapsesBorders = true
        grid.hidesEmptyCells = false
        let cellFont = NSFont.systemFont(ofSize: textSize - 1)
        let headerFont = NSFont.systemFont(ofSize: textSize - 1, weight: .semibold)
        let rows = [table.header] + table.rows
        let text = rows.map { cells in
            // An empty cell still needs a character, or the next cell's text takes its place.
            table.header.indices.map { column in column < cells.count && !cells[column].isEmpty ? cells[column] : " " }
        }
        let shares = Self.columnShares(text.enumerated().map { row, cells in
            cells.map { (MarkdownText.inline($0).characters.count, row == 0) }
        })
        let result = NSMutableAttributedString()
        for (row, cells) in text.enumerated() {
            for column in table.header.indices {
                let cell = TableCell(table: grid, startingRow: row, rowSpan: 1, startingColumn: column, columnSpan: 1)
                cell.setValue(shares[column], type: .percentageValueType, for: .width)
                cell.setWidth(column == 0 ? TableCell.inset : 8, type: .absoluteValueType, for: .padding, edge: .minX)
                cell.setWidth(column == lastColumn ? TableCell.inset : 8, type: .absoluteValueType, for: .padding, edge: .maxX)
                cell.setWidth(row == 0 ? 9 : 7, type: .absoluteValueType, for: .padding, edge: .minY)
                cell.setWidth(row == rows.count - 1 ? 9 : 7, type: .absoluteValueType, for: .padding, edge: .maxY)
                if row < rows.count - 1 {
                    // Room for the hairline `TableCell` draws; TextKit's own border stays clear.
                    cell.setWidth(1, type: .absoluteValueType, for: .border, edge: .maxY)
                    cell.setBorderColor(.clear, for: .maxY)
                }
                let style = NSMutableParagraphStyle()
                style.lineSpacing = 2
                style.alignment = table.alignments[column]
                // Only the cell: `NSTextTable` takes a cell paragraph's first block for its cell, and
                // asking a block nested around the table for its `table` ends the app.
                style.textBlocks = [cell]
                if result.length > 0 {
                    breakLine(result)
                }
                result.append(inline(cells[column], font: row == 0 ? headerFont : cellFont, paragraph: style))
            }
        }
        return result
    }

    /// Each column's percentage of the table's width, from its longest cell in characters
    /// (header cells count a little wider, being bold). Short columns keep room for a word or
    /// two and long ones are capped, so a single long cell wraps instead of squeezing the rest.
    static func columnShares(_ rows: [[(length: Int, isHeader: Bool)]]) -> [CGFloat] {
        guard let columns = rows.first?.count, columns > 0 else { return [] }
        let weights = (0..<columns).map { column in
            let longest = rows.map { row in
                column < row.count ? CGFloat(row[column].length) * (row[column].isHeader ? 1.1 : 1) : 0
            }.max() ?? 0
            return min(max(longest, 6), 40)
        }
        let total = weights.reduce(0, +)
        return weights.map { $0 / total * 100 }
    }

    // MARK: Inline

    /// `MarkdownText.inline` in AppKit attributes: bold and italic fonts, monospaced code on
    /// a faint fill, struck-through text and web links.
    private func inline(_ text: String, font: NSFont, paragraph: NSParagraphStyle) -> NSMutableAttributedString {
        let parsed = MarkdownText.inline(text)
        let result = NSMutableAttributedString()
        for run in parsed.runs {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: font, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
            ]
            let intent = run.inlinePresentationIntent ?? []
            var traits: NSFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
            if intent.contains(.emphasized) { traits.insert(.italic) }
            if intent.contains(.code) {
                attributes[.font] = NSFont.monospacedSystemFont(ofSize: font.pointSize * 0.92, weight: traits.contains(.bold) ? .semibold : .regular)
                attributes[.backgroundColor] = NSColor.labelColor.withAlphaComponent(0.07)
            } else if !traits.isEmpty {
                let descriptor = font.fontDescriptor.withSymbolicTraits(font.fontDescriptor.symbolicTraits.union(traits))
                attributes[.font] = NSFont(descriptor: descriptor, size: font.pointSize) ?? font
            }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link { attributes[.link] = link }
            result.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        return result
    }
}

private extension MarkdownBlock {
    /// Drawn on a rounded background (`MarkdownBox`).
    var isBoxed: Bool {
        switch self {
        case .code, .table: true
        default: false
        }
    }

    var isTable: Bool {
        if case .table = self { true } else { false }
    }
}

/// The rounded fill behind a code block. TextKit draws one per run of paragraphs that share
/// the block, so a whole code block gets one background.
nonisolated final class MarkdownBox: NSTextBlock {
    static func code() -> MarkdownBox {
        let box = MarkdownBox()
        box.pad(horizontal: 10, vertical: 10)
        return box
    }

    override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?,
                                 characterRange charRange: NSRange, layoutManager: NSLayoutManager) {
        fillRounded(frameRect, opacity: 0.07, outline: TableCell.hairline(in: controlView))
    }
}

/// A table that draws its own rounded fill, like `MarkdownBox` but fainter. The box can't be a
/// block around the table: `NSTextTable` throws while drawing if a cell isn't the first block.
/// TextKit ignores the table's padding and margins, so its edge cells pad it (`MarkdownStyle.table`)
/// and the block after it carries the space between them (`MarkdownStyle.spaceAbove`).
nonisolated final class TableGrid: NSTextTable {
    override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?,
                                 characterRange charRange: NSRange, layoutManager: NSLayoutManager) {
        fillRounded(frameRect, opacity: 0.045, outline: TableCell.hairline(in: controlView))
    }
}

/// A table cell that draws a hairline below it when it has a bottom border, inset from the
/// table's rounded edges like a list's separators. The header's line is stronger.
nonisolated final class TableCell: NSTextTableBlock {
    /// The padding at the table's sides, which the lines stop short of.
    static let inset: CGFloat = 12

    override func drawBackground(withFrame frameRect: NSRect, in controlView: NSView?,
                                 characterRange charRange: NSRange, layoutManager: NSLayoutManager) {
        let thickness = width(for: .border, edge: .maxY)
        guard thickness > 0 else { return }
        let hairline = Self.hairline(in: controlView)
        var line = frameRect
        if startingColumn == 0 { line.origin.x += Self.inset; line.size.width -= Self.inset }
        if startingColumn == table.numberOfColumns - 1 { line.size.width -= Self.inset }
        line.origin.y = frameRect.maxY - thickness
        line.size.height = hairline
        (startingRow == 0 ? NSColor.tertiaryLabelColor : NSColor.separatorColor).setFill()
        line.fill(using: .sourceOver)
    }

    /// One device pixel. TextKit draws on the main thread.
    static func hairline(in view: NSView?) -> CGFloat {
        MainActor.assumeIsolated { 1 / (view?.window?.backingScaleFactor ?? 2) }
    }
}

nonisolated private extension NSTextBlock {
    /// No stored properties in the subclasses: TextKit copies blocks, and a copy keeps only
    /// the class and these values.
    func pad(horizontal: CGFloat, vertical: CGFloat) {
        // Without a width, TextKit drops the padding from every paragraph after the first,
        // and from all of them when the paragraph style has line spacing.
        setValue(100, type: .percentageValueType, for: .width)
        setWidth(horizontal, type: .absoluteValueType, for: .padding, edge: .minX)
        setWidth(horizontal, type: .absoluteValueType, for: .padding, edge: .maxX)
        setWidth(vertical, type: .absoluteValueType, for: .padding, edge: .minY)
        setWidth(vertical, type: .absoluteValueType, for: .padding, edge: .maxY)
    }

    /// The frame includes the margins above and below the block, which stay clear. Text views
    /// are flipped, so the top margin is the frame's first points.
    /// A faint fill with a hairline outline, like a System Settings group.
    func fillRounded(_ frameRect: NSRect, opacity: CGFloat, outline: CGFloat) {
        var rect = frameRect
        rect.origin.y += width(for: .margin, edge: .minY)
        rect.size.height -= width(for: .margin, edge: .minY) + width(for: .margin, edge: .maxY)
        rect = rect.insetBy(dx: outline / 2, dy: outline / 2)
        let shape = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        NSColor.labelColor.withAlphaComponent(opacity).setFill()
        shape.fill()
        shape.lineWidth = outline
        NSColor.separatorColor.setStroke()
        shape.stroke()
    }
}

/// A read-only text view sized by SwiftUI (`MarkdownText.sizeThatFits`). TextKit 1, which lays
/// out tables and block backgrounds.
final class MarkdownTextView: NSTextView {
    private var shown: (style: MarkdownStyle, text: String)?
    /// Heights by width for the shown text. SwiftUI asks several times per layout.
    private var measured: [CGFloat: NSSize] = [:]

    init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        isRichText = true
        drawsBackground = false
        isVerticallyResizable = false
        isHorizontallyResizable = false
        textContainerInset = .zero
        linkTextAttributes = [.foregroundColor: NSColor.controlAccentColor, .cursor: NSCursor.pointingHand]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(_ style: MarkdownStyle, _ text: String) {
        if let shown, shown.style == style, shown.text == text { return }
        shown = (style, text)
        measured = [:]
        // A reply still streaming keeps what's selected in the part already shown.
        let selection = selectedRanges
        textStorage?.setAttributedString(style.attributedString(MarkdownBlock.parse(text)))
        let length = textStorage?.length ?? 0
        let kept = selection.map(\.rangeValue).filter { NSMaxRange($0) <= length }
        if !kept.isEmpty { selectedRanges = kept as [NSValue] }
        invalidateIntrinsicContentSize()
    }

    /// The text's size at `width`, laid out on its own. SwiftUI probes narrow widths before it
    /// settles; laying out the live container at those would wrap the shown text there.
    func measure(width: CGFloat) -> NSSize {
        if let size = measured[width] { return size }
        guard let storage = textStorage, storage.length > 0 else { return .zero }
        let copy = NSTextStorage(attributedString: storage)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        copy.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let size = layout.usedRect(for: container).size
        measured[width] = size
        return size
    }

    /// AppKit redraws in strips while scrolling and streaming. TextKit draws a table's or code
    /// block's background only along with text in the strip, so one that falls in the padding
    /// between rows would stay clear. Drawing whole tables and code blocks fills it; the
    /// clip still limits what's painted to the strip.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(wholeBlocks(around: dirtyRect))
    }

    /// `rect` grown to cover every table and code block it touches.
    private func wholeBlocks(around rect: NSRect) -> NSRect {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return rect }
        // Reaches the text next to any padding or space between blocks.
        let nearby = rect.insetBy(dx: 0, dy: -40)
        let glyphs = layoutManager.glyphRange(forBoundingRect: nearby, in: textContainer)
        guard glyphs.length > 0 else { return rect }
        let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var whole = characters
        for index in [characters.location, NSMaxRange(characters) - 1] {
            let style = textStorage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
            guard let block = style?.textBlocks.first else { continue }
            let range = if let cell = block as? NSTextTableBlock {
                textStorage.range(of: cell.table, at: index)
            } else {
                textStorage.range(of: block, at: index)
            }
            if range.location != NSNotFound { whole = NSUnionRange(whole, range) }
        }
        let wholeGlyphs = layoutManager.glyphRange(forCharacterRange: whole, actualCharacterRange: nil)
        return nearby.union(layoutManager.boundingRect(forGlyphRange: wholeGlyphs, in: textContainer)).intersection(bounds)
    }

    /// Clicks select text instead of moving the floating panel.
    override var mouseDownCanMoveWindow: Bool { false }
}

enum MarkdownBlock: Equatable {
    struct ListItem: Equatable {
        var marker: String
        var text: String
        var depth: Int
    }

    struct Table: Equatable {
        var header: [String]
        var alignments: [NSTextAlignment]
        var rows: [[String]]
    }

    case paragraph(String)
    case heading(level: Int, String)
    case list([ListItem])
    case table(Table)
    case code(String)

    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var items: [ListItem] = []
        var code: [String]?   // non-nil while inside a backtick fence
        var fenceLength = 0
        var table: Table?     // non-nil after a header row and its |---| separator

        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))); paragraph = [] }
            if !items.isEmpty { blocks.append(.list(items)); items = [] }
            if let done = table { blocks.append(.table(done)); table = nil }
        }

        for line in text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let backticks = trimmed.prefix(while: { $0 == "`" }).count
            if let lines = code {
                if backticks >= fenceLength, trimmed.dropFirst(backticks).isEmpty {
                    blocks.append(.code(lines.joined(separator: "\n")))
                    code = nil
                } else {
                    code!.append(line)
                }
                continue
            }
            if backticks >= 3 {
                flush()
                fenceLength = backticks
                code = []
                continue
            }

            if table != nil, trimmed.contains("|") {
                table!.rows.append(cells(trimmed))
                continue
            }
            if let alignments = separatorAlignments(trimmed), let header = paragraph.last, header.contains("|"),
               cells(header).count == alignments.count {
                paragraph.removeLast()
                flush()
                table = Table(header: cells(header), alignments: alignments, rows: [])
                continue
            }
            if table != nil { flush() }

            if trimmed.isEmpty {
                flush()
            } else if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
            } else if let item = listItem(line) {
                if !paragraph.isEmpty { flush() }
                items.append(item)
            } else if !items.isEmpty, line.first == " " {
                items[items.count - 1].text += " " + trimmed   // wrapped list item
            } else {
                if !items.isEmpty { flush() }
                paragraph.append(line)
            }
        }
        if let code { blocks.append(.code(code.joined(separator: "\n"))) } // unterminated while streaming
        flush()
        return blocks
    }

    /// `| a | b |` → ["a", "b"]. Escaped pipes (`\|`) stay in the cell.
    private static func cells(_ line: String) -> [String] {
        var row = line.trimmingCharacters(in: .whitespaces)
        if row.hasPrefix("|") { row.removeFirst() }
        if row.hasSuffix("|") && !row.hasSuffix("\\|") { row.removeLast() }
        return row.replacingOccurrences(of: "\\|", with: "\u{0}")
            .split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.replacingOccurrences(of: "\u{0}", with: "|").trimmingCharacters(in: .whitespaces) }
    }

    /// For a `|:---|:-:|--:|` row, the column alignments; nil for any other line.
    private static func separatorAlignments(_ line: String) -> [NSTextAlignment]? {
        guard line.contains("-"), line.allSatisfy({ "|:- ".contains($0) }) else { return nil }
        let columns = cells(line)
        guard !columns.isEmpty, columns.allSatisfy({ $0.contains("-") }) else { return nil }
        return columns.map { cell in
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): .center
            case (false, true): .right
            default: .left
            }
        }
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return .heading(level: hashes, String(line.dropFirst(hashes + 1)))
    }

    private static func listItem(_ line: String) -> ListItem? {
        let indent = line.prefix(while: { $0 == " " || $0 == "\t" }).count
        let rest = line.dropFirst(indent)
        let depth = min(indent / 2, 3)
        if let first = rest.first, "-*+•".contains(first), rest.dropFirst().first == " " {
            return ListItem(marker: "•", text: String(rest.dropFirst(2)), depth: depth)
        }
        let digits = rest.prefix(while: \.isNumber)
        let after = rest.dropFirst(digits.count)
        if !digits.isEmpty, digits.count <= 3, let dot = after.first, ".)".contains(dot), after.dropFirst().first == " " {
            return ListItem(marker: "\(digits).", text: String(after.dropFirst(2)), depth: depth)
        }
        return nil
    }
}
