import Foundation

/// A reply split into markdown, inline local images, and widget blocks (design/widgets.md).
public enum ReplySegment: Equatable, Sendable {
    public enum WidgetKind: String, CaseIterable, Sendable {
        case chart, html, document
    }

    case markdown(String)
    case image(alt: String, url: URL)
    case chart(ChartSpec)
    case html(String)
    case document(title: String, body: String)
    /// A widget whose closing fence hasn't streamed in yet.
    case pending(WidgetKind)

    /// File extensions rendered inline when a markdown image points to a local file.
    public static let supportedImageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "tif",
    ]

    /// Splits `text` at ```chart / ```html / ```document fences and local markdown images.
    /// Other fenced code stays in the markdown, and fences or image syntax inside code are
    /// ignored. A widget that fails to parse becomes a plain code block. While `streaming`,
    /// an unfinished last line that starts a fence or an unclosed `![...` image is held back
    /// so half-typed syntax doesn't flash.
    public static func split(_ text: String, streaming: Bool = false) -> [ReplySegment] {
        var segments: [ReplySegment] = []
        var markdown: [Substring] = []
        /// Backtick count of the open fence, and the widget kind if it's a widget.
        var fence: (length: Int, widget: WidgetKind?)?
        var body: [Substring] = []

        func flushMarkdown() {
            let joined = markdown.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { segments.append(.markdown(joined)) }
            markdown = []
        }

        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var trailingFenceHeldBack = false
        if streaming, let last = lines.last, !text.hasSuffix("\n"),
           last.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
            lines.removeLast()
            trailingFenceHeldBack = true
        }

        for (lineIndex, line) in lines.enumerated() {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let ticks = trimmed.prefix(while: { $0 == "`" }).count

            if let open = fence {
                let closes = ticks >= open.length && trimmed.dropFirst(ticks).allSatisfy(\.isWhitespace)
                if let widget = open.widget {
                    if closes {
                        segments.append(make(widget, body: body.joined(separator: "\n")))
                        body = []
                        fence = nil
                    } else {
                        body.append(line)
                    }
                } else {
                    markdown.append(line)
                    if closes { fence = nil }
                }
                continue
            }

            if ticks >= 3 {
                let tag = trimmed.dropFirst(ticks).trimmingCharacters(in: .whitespaces).lowercased()
                if let widget = WidgetKind(rawValue: tag) {
                    flushMarkdown()
                    fence = (ticks, widget)
                } else {
                    markdown.append(line)
                    fence = (ticks, nil)
                }
                continue
            }

            let isTrailingStreamLine = streaming && !trailingFenceHeldBack && !text.hasSuffix("\n") && lineIndex == lines.count - 1
            let scanned = scanImages(in: line, holdBackUnclosed: isTrailingStreamLine)
            if !scanned.changed {
                markdown.append(line)
            } else {
                for part in scanned.parts {
                    switch part {
                    case .text(let slice):
                        markdown.append(slice)
                    case .image(let alt, let url):
                        flushMarkdown()
                        segments.append(.image(alt: alt, url: url))
                    }
                }
            }
        }

        if let open = fence, let widget = open.widget {
            // Still streaming (or the reply was cut off mid-widget).
            let source = body.joined(separator: "\n")
            segments.append(streaming ? .pending(widget) : codeBlock(widget, source))
        } else {
            flushMarkdown()
        }
        return segments
    }

    /// Resolves a markdown image destination to a local file URL when it's an absolute path
    /// or a local `file://` URL with a supported image extension; nil for remote or other targets.
    public static func localImageURL(from rawDestination: String) -> URL? {
        var dest = rawDestination.trimmingCharacters(in: .whitespaces)
        guard !dest.isEmpty else { return nil }
        if dest.hasPrefix("<") {
            guard let close = dest.firstIndex(of: ">") else { return nil }
            dest = String(dest[dest.index(after: dest.startIndex)..<close])
        } else {
            dest = stripOptionalTitle(from: dest)
        }
        dest = dest.trimmingCharacters(in: .whitespaces)
        guard !dest.isEmpty else { return nil }

        let url: URL
        if dest.lowercased().hasPrefix("file://") {
            guard let parsed = URL(string: dest) ?? URL(string: dest.replacingOccurrences(of: " ", with: "%20")),
                  parsed.isFileURL,
                  parsed.host == nil || parsed.host?.isEmpty == true || parsed.host?.lowercased() == "localhost",
                  !parsed.path.isEmpty else { return nil }
            url = URL(filePath: parsed.path)
        } else if dest.hasPrefix("/") {
            url = URL(filePath: dest)
        } else {
            return nil
        }
        guard supportedImageExtensions.contains(url.pathExtension.lowercased()) else { return nil }
        return url
    }

    private enum LinePart {
        case text(Substring)
        case image(alt: String, url: URL)
    }

    private static func scanImages(in line: Substring, holdBackUnclosed: Bool) -> (parts: [LinePart], changed: Bool) {
        var parts: [LinePart] = []
        var changed = false
        var textStart = line.startIndex
        var index = line.startIndex
        var hadImageBefore = false

        func emitText(upTo end: Substring.Index, trimTrailing: Bool, trimLeading: Bool) {
            var slice = line[textStart..<end]
            if trimLeading { slice = slice.drop(while: { $0 == " " || $0 == "\t" }) }
            if trimTrailing {
                while let last = slice.last, last == " " || last == "\t" { slice = slice.dropLast() }
            }
            if !slice.isEmpty { parts.append(.text(slice)) }
        }

        while index < line.endIndex {
            if line[index] == "`" {
                let tickStart = index
                while index < line.endIndex, line[index] == "`" { index = line.index(after: index) }
                let count = line.distance(from: tickStart, to: index)
                index = findClosingBackticks(in: line, from: index, count: count) ?? line.endIndex
                continue
            }
            if line[index] == "\\" {
                let next = line.index(after: index)
                index = next < line.endIndex ? line.index(after: next) : next
                continue
            }

            let isLinkedStart = line[index] == "["
                && line.index(after: index) < line.endIndex
                && line[line.index(after: index)] == "!"
                && line.index(index, offsetBy: 2, limitedBy: line.endIndex).map({ $0 < line.endIndex && line[$0] == "[" }) == true
            let isImageStart = line[index] == "!"
                && line.index(after: index) < line.endIndex
                && line[line.index(after: index)] == "["

            guard isLinkedStart || isImageStart else {
                index = line.index(after: index)
                continue
            }

            let matchStart = index
            let bangIndex = isLinkedStart ? line.index(after: index) : index
            let altStart = line.index(bangIndex, offsetBy: 2)

            guard let altEnd = findClosingBracket(in: line, from: altStart) else {
                if holdBackUnclosed {
                    changed = true
                    emitText(upTo: matchStart, trimTrailing: true, trimLeading: hadImageBefore)
                    return (parts, changed)
                }
                index = line.index(after: index)
                continue
            }

            let afterBracket = line.index(after: altEnd)
            if afterBracket == line.endIndex {
                if holdBackUnclosed {
                    changed = true
                    emitText(upTo: matchStart, trimTrailing: true, trimLeading: hadImageBefore)
                    return (parts, changed)
                }
                index = afterBracket
                continue
            }

            guard line[afterBracket] == "(" else {
                index = line.index(after: index)
                continue
            }

            let destStart = line.index(after: afterBracket)
            guard let destEnd = findClosingParen(in: line, from: destStart) else {
                if holdBackUnclosed {
                    changed = true
                    emitText(upTo: matchStart, trimTrailing: true, trimLeading: hadImageBefore)
                    return (parts, changed)
                }
                index = line.index(after: index)
                continue
            }

            let rawAlt = String(line[altStart..<altEnd])
            let rawDest = String(line[destStart..<destEnd])
            var matchEnd = line.index(after: destEnd)

            if isLinkedStart {
                if matchEnd < line.endIndex, line[matchEnd] == "]" {
                    let afterOuter = line.index(after: matchEnd)
                    if afterOuter < line.endIndex, line[afterOuter] == "(",
                       let outerEnd = findClosingParen(in: line, from: line.index(after: afterOuter)) {
                        matchEnd = line.index(after: outerEnd)
                    } else if holdBackUnclosed, afterOuter == line.endIndex
                                || (afterOuter < line.endIndex && line[afterOuter] == "(") {
                        changed = true
                        emitText(upTo: matchStart, trimTrailing: true, trimLeading: hadImageBefore)
                        return (parts, changed)
                    } else {
                        index = bangIndex
                        continue
                    }
                } else if holdBackUnclosed, matchEnd == line.endIndex {
                    changed = true
                    emitText(upTo: matchStart, trimTrailing: true, trimLeading: hadImageBefore)
                    return (parts, changed)
                } else {
                    index = bangIndex
                    continue
                }
            }

            if let url = localImageURL(from: rawDest) {
                changed = true
                emitText(upTo: matchStart, trimTrailing: true, trimLeading: hadImageBefore)
                parts.append(.image(alt: unescapeAlt(rawAlt), url: url))
                textStart = matchEnd
                hadImageBefore = true
            }
            index = matchEnd
        }

        if changed {
            emitText(upTo: line.endIndex, trimTrailing: false, trimLeading: hadImageBefore)
        }
        return (parts, changed)
    }

    private static func findClosingBackticks(in line: Substring, from start: Substring.Index, count: Int) -> Substring.Index? {
        var index = start
        while index < line.endIndex {
            if line[index] == "`" {
                let runStart = index
                while index < line.endIndex, line[index] == "`" { index = line.index(after: index) }
                if line.distance(from: runStart, to: index) == count { return index }
            } else {
                index = line.index(after: index)
            }
        }
        return nil
    }

    private static func findClosingBracket(in line: Substring, from start: Substring.Index) -> Substring.Index? {
        var index = start
        var depth = 0
        while index < line.endIndex {
            let char = line[index]
            if char == "\\" {
                let next = line.index(after: index)
                index = next < line.endIndex ? line.index(after: next) : next
                continue
            }
            if char == "[" { depth += 1 }
            else if char == "]" {
                if depth == 0 { return index }
                depth -= 1
            }
            index = line.index(after: index)
        }
        return nil
    }

    private static func findClosingParen(in line: Substring, from start: Substring.Index) -> Substring.Index? {
        var index = start
        while index < line.endIndex, line[index] == " " || line[index] == "\t" {
            index = line.index(after: index)
        }
        if index < line.endIndex, line[index] == "<" {
            index = line.index(after: index)
            var foundAngle = false
            while index < line.endIndex {
                if line[index] == "\\" {
                    let next = line.index(after: index)
                    index = next < line.endIndex ? line.index(after: next) : next
                    continue
                }
                if line[index] == ">" {
                    foundAngle = true
                    index = line.index(after: index)
                    break
                }
                index = line.index(after: index)
            }
            guard foundAngle else { return nil }
        }
        var depth = 0
        var quote: Character?
        while index < line.endIndex {
            let char = line[index]
            if char == "\\" {
                let next = line.index(after: index)
                index = next < line.endIndex ? line.index(after: next) : next
                continue
            }
            if let openQuote = quote {
                if char == openQuote { quote = nil }
            } else if char == "\"" || char == "'" {
                if index > start, line[line.index(before: index)].isWhitespace { quote = char }
            } else if char == "(" {
                depth += 1
            } else if char == ")" {
                if depth == 0 { return index }
                depth -= 1
            }
            index = line.index(after: index)
        }
        return nil
    }

    private static func stripOptionalTitle(from dest: String) -> String {
        guard let quote = dest.last, quote == "\"" || quote == "'" else { return dest }
        let withoutClosing = dest.dropLast()
        guard let open = withoutClosing.lastIndex(of: quote),
              open > withoutClosing.startIndex,
              withoutClosing[withoutClosing.index(before: open)].isWhitespace else { return dest }
        return String(withoutClosing[..<open]).trimmingCharacters(in: .whitespaces)
    }

    private static func unescapeAlt(_ alt: String) -> String {
        alt.replacingOccurrences(of: #"\]"#, with: "]").replacingOccurrences(of: #"\["#, with: "[")
    }

    private static func codeBlock(_ kind: WidgetKind, _ body: String) -> ReplySegment {
        .markdown("```\(kind.rawValue)\n\(body)\n```")
    }

    private static func make(_ kind: WidgetKind, body: String) -> ReplySegment {
        let fallback = codeBlock(kind, body)
        switch kind {
        case .chart:
            guard let spec = try? ChartSpec.decode(body) else { return fallback }
            return .chart(spec)
        case .html:
            return body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : .html(body)
        case .document:
            let (title, markdown) = parseDocument(body)
            return .document(title: title, body: markdown)
        }
    }

    /// The first line is `title: <name>`; the rest is markdown.
    static func parseDocument(_ body: String) -> (title: String, body: String) {
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces),
              first.lowercased().hasPrefix("title:") else { return ("Document", body) }
        let title = first.dropFirst("title:".count).trimmingCharacters(in: .whitespaces)
        let rest = lines.dropFirst().drop(while: { $0.trimmingCharacters(in: .whitespaces).isEmpty })
        return (title.isEmpty ? "Document" : title, rest.joined(separator: "\n"))
    }
}

/// The ```chart JSON schema from design/widgets.md.
public struct ChartSpec: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case bar, line, area, pie, scatter }

    public enum XValue: Codable, Equatable, Hashable, Sendable {
        case text(String)
        case number(Double)

        public init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Double.self) { self = .number(number) }
            else { self = .text(try container.decode(String.self)) }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .text(let text): try container.encode(text)
            case .number(let number): try container.encode(number)
            }
        }

        /// For category axes and pie labels.
        public var label: String {
            switch self {
            case .text(let text): text
            case .number(let number): number.formatted(.number.grouping(.never))   // years: "2020"
            }
        }
    }

    public struct Point: Codable, Equatable, Sendable {
        public var x: XValue
        public var y: Double
        public var series: String?
        public var highlight: Bool?
    }

    public var type: Kind
    public var title: String
    public var xLabel: String?
    public var yLabel: String?
    public var data: [Point]

    enum CodingKeys: String, CodingKey {
        case type, title, data
        case xLabel = "x_label"
        case yLabel = "y_label"
    }

    /// Limits from the schema: at most 50 points and 5 series.
    public static let maxPoints = 50
    public static let maxSeries = 5

    struct Invalid: Error {}

    public static func decode(_ json: String) throws -> ChartSpec {
        var spec = try JSONDecoder().decode(ChartSpec.self, from: Data(json.utf8))
        guard !spec.data.isEmpty, spec.data.allSatisfy({ $0.y.isFinite }) else { throw Invalid() }
        spec.data = Array(spec.data.prefix(maxPoints))
        let series = spec.seriesNames
        if series.count > maxSeries {
            let kept = Set(series.prefix(maxSeries))
            spec.data.removeAll { !kept.contains($0.series ?? "") }
        }
        return spec
    }

    /// Series names in first-appearance order; empty when the chart has a single series.
    public var seriesNames: [String] {
        var seen: [String] = []
        for name in data.compactMap(\.series) where !seen.contains(name) { seen.append(name) }
        return seen
    }

    /// Line, area and scatter charts use a numeric x axis when every x is a number.
    public var hasNumericX: Bool {
        data.allSatisfy { if case .number = $0.x { true } else { false } }
    }
}
