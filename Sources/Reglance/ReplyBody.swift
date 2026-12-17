import AppKit
import ChatCore
import Charts
import SwiftUI
import UniformTypeIdentifiers

/// An assistant reply: markdown with widget cards (design/widgets.md) in between.
/// Split again on every streamed chunk; finished segments are `Equatable` views, so
/// SwiftUI only re-renders the one still growing.
extension EnvironmentValues {
    @Entry var conversationTextSize: CGFloat = 14.5
}

/// Extra leading for conversation text, about a 1.65 line height (ChatGPT and t3code read at 1.6–1.75).
func conversationLineSpacing(_ textSize: CGFloat) -> CGFloat { textSize * 0.45 }

struct ReplyBody: View {
    let text: String
    let isStreaming: Bool
    @Environment(\.conversationTextSize) private var textSize

    var body: some View {
        let segments = ReplySegment.split(text, streaming: isStreaming)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(segments.indices, id: \.self) { index in
                SegmentView(segment: segments[index], textSize: textSize).equatable()
            }
        }
    }
}

private struct SegmentView: View, Equatable {
    let segment: ReplySegment
    let textSize: CGFloat

    var body: some View {
        switch segment {
        case .markdown(let text):
            MarkdownText(text, textSize: textSize, lineSpacing: conversationLineSpacing(textSize))
        case .image(let alt, let url):
            ReplyImageView(alt: alt, url: url, textSize: textSize)
        case .chart(let spec):
            ChartCard(spec: spec)
        case .html(let source):
            HTMLCard(source: source)
        case .document(let title, let body):
            DocumentCard(title: title, text: body)
        case .pending(let kind):
            PlaceholderCard(kind: kind)
        }
    }
}

// MARK: - Inline local images

/// Loads and caches local reply images decoded with `NSImage`, keyed by path, size and
/// modification time so overwritten files refresh automatically.
enum ReplyImageStore {
    private static let cache = NSCache<NSString, NSImage>()

    static func cacheKey(for url: URL) -> String? {
        guard url.isFileURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        return "\(url.path)-\(size)-\(modified)"
    }

    static func cachedImage(for key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    static func decode(url: URL) -> NSImage? {
        guard url.isFileURL, let data = try? Data(contentsOf: url) else { return nil }
        return decode(data: data)
    }

    static func decode(data: Data) -> NSImage? {
        guard let image = NSImage(data: data),
              image.isValid,
              !image.representations.isEmpty,
              image.size.width > 0,
              image.size.height > 0 else { return nil }
        return image
    }

    /// The image's size in pixels, read from the file's header without decoding it, with
    /// EXIF rotation applied. Pixels rather than `NSImage.size`, which divides by the file's
    /// DPI: a 300 DPI photo would otherwise show at a quarter of its width.
    static func pixelSize(of url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        // Orientations 5–8 rotate the image a quarter turn.
        return orientation >= 5 ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
    }

    /// Pixel size of a decoded image (`pixelSize(of:)`), falling back to its point size.
    static func pixelSize(of image: NSImage) -> CGSize {
        guard let rep = image.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return image.size }
        return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
    }

    static func load(url: URL, key: String) async -> NSImage? {
        if let cached = cache.object(forKey: key as NSString) { return cached }
        let data = await Task.detached(priority: .userInitiated) {
            try? Data(contentsOf: url)
        }.value
        guard let data, let image = decode(data: data) else { return nil }
        cache.setObject(image, forKey: key as NSString)
        return image
    }
}

/// Renders a local markdown image inline: aspect-fitted to the reply width up to `maxHeight`,
/// rounded concentrically with the composer, clickable to open in the default app, and
/// falling back to the alt text when the file is missing or unreadable.
struct ReplyImageView: View {
    let alt: String
    let url: URL
    let textSize: CGFloat

    @State private var loadedImage: NSImage?
    @State private var failed = false

    /// Caps tall images so they don't dominate the reply panel (matches `HTMLCard.maxHeight`).
    nonisolated static let maxHeight: CGFloat = 320
    /// Concentric with `ComposerShape.cornerRadius` (28pt) and card chrome.
    static let cornerRadius: CGFloat = ComposerShape.cornerRadius / 2

    /// Aspect-preserving display size within `maxWidth × maxHeight`, without upscaling small images.
    nonisolated static func fittedSize(for imageSize: CGSize, maxWidth: CGFloat, maxHeight: CGFloat = maxHeight) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, maxWidth > 0, maxHeight > 0 else { return .zero }
        let widthScale = maxWidth / imageSize.width
        let heightScale = maxHeight / imageSize.height
        let scale = min(1, widthScale, heightScale)
        if scale == 1 { return imageSize }
        if widthScale <= heightScale {
            return CGSize(width: maxWidth, height: min(maxHeight, (imageSize.height * maxWidth) / imageSize.width))
        }
        return CGSize(width: min(maxWidth, (imageSize.width * maxHeight) / imageSize.height), height: maxHeight)
    }

    var body: some View {
        let key = ReplyImageStore.cacheKey(for: url)
        let displayImage = loadedImage ?? key.flatMap(ReplyImageStore.cachedImage(for:))
        let pixelSize = key == nil ? nil : ReplyImageStore.pixelSize(of: url)
        Group {
            if let image = displayImage {
                imageButton(image)
            } else if let pixelSize, !failed {
                // Never empty while loading: SwiftUI doesn't run `.task` on an empty view.
                // The placeholder already has the image's size, so nothing moves when it loads.
                FittedImageLayout(imageSize: pixelSize, maxHeight: Self.maxHeight) {
                    RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                        .fill(.primary.opacity(0.05))
                }
                .accessibilityHidden(true)
            } else if key == nil || failed || pixelSize == nil {
                if !alt.isEmpty {
                    Text(alt)
                        .font(.system(size: textSize))
                        .lineSpacing(conversationLineSpacing(textSize))
                        .textSelection(.enabled)
                }
            }
        }
        .task(id: key) {
            guard let key else {
                loadedImage = nil
                failed = true
                return
            }
            if let cached = ReplyImageStore.cachedImage(for: key) {
                loadedImage = cached
                failed = false
                return
            }
            failed = false
            let decoded = await ReplyImageStore.load(url: url, key: key)
            loadedImage = decoded
            failed = decoded == nil
        }
    }

    private func imageButton(_ image: NSImage) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        let label = alt.isEmpty ? url.lastPathComponent : alt
        return Button {
            NSWorkspace.shared.open(url)
        } label: {
            FittedImageLayout(imageSize: ReplyImageStore.pixelSize(of: image), maxHeight: Self.maxHeight) {
                Image(nsImage: image)
                    .resizable()
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(.primary.opacity(0.1), lineWidth: 0.5))
            }
        }
        .buttonStyle(.plain)
        .pointerStyle(.link)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isImage)
        .help(label)
        .contextMenu {
            Button("Open") { NSWorkspace.shared.open(url) }
            Button("Copy Image") { _ = CopyButton.write([image]) }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
    }
}

/// Sizes an image to its exact `ReplyImageView.fittedSize`, so the clip shape and border
/// always hug the image without letterboxing or upscaling.
private struct FittedImageLayout: Layout {
    let imageSize: CGSize
    let maxHeight: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? imageSize.width
        return ReplyImageView.fittedSize(for: imageSize, maxWidth: maxWidth, maxHeight: maxHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let childProposal = ProposedViewSize(bounds.size)
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: childProposal)
        }
    }
}

// MARK: - Card chrome

/// The translucent 16pt card from design/chat-view.html (`.card`).
private struct CardBackground: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        content
            .background(shape.fill(.white.opacity(colorScheme == .dark ? 0.08 : 0.45)))
            .overlay(shape.strokeBorder(colorScheme == .dark ? .white.opacity(0.22) : .black.opacity(0.08), lineWidth: 0.5))
            .clipShape(shape)
    }
}

extension View {
    func cardBackground() -> some View { modifier(CardBackground()) }
}

/// Header ("CHART  Title  [buttons]") over the widget content.
struct WidgetCard<Actions: View, Content: View>: View {
    let kind: String
    let title: String
    @ViewBuilder var actions: Actions
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(kind.uppercased())
                    .font(.system(size: 11, weight: .medium))
                    .tracking(0.44)
                    .foregroundStyle(.tertiary)
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                actions
            }
            .frame(minHeight: 24)
            .padding(EdgeInsets(top: 9, leading: 12, bottom: 0, trailing: 8))
            content
        }
        .cardBackground()
    }
}

private struct PlaceholderCard: View {
    let kind: ReplySegment.WidgetKind

    var body: some View {
        let label = switch kind {
        case .chart: "Drawing chart…"
        case .html: "Building page…"
        case .document: "Writing document…"
        }
        ShimmerText(text: label)
            .font(.system(size: 13))
            .frame(maxWidth: .infinity)
            .frame(height: kind == .document ? 60 : 120)
            .cardBackground()
    }
}

// MARK: - Chart

private struct ChartCard: View {
    let spec: ChartSpec
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        WidgetCard(kind: "Chart", title: spec.title) {
            CopyButton(help: "Copy as image") { renderImage().map { [$0] } }
        } content: {
            ChartBody(spec: spec)
                .frame(height: spec.type == .pie ? 190 : 170)
                .padding(EdgeInsets(top: 8, leading: 12, bottom: 10, trailing: 12))
        }
    }

    private func renderImage() -> NSImage? {
        let image = VStack(alignment: .leading, spacing: 10) {
            Text(spec.title).font(.system(size: 14, weight: .semibold))
            ChartBody(spec: spec).frame(width: 520, height: spec.type == .pie ? 220 : 200)
        }
        .padding(18)
        .background(colorScheme == .dark ? Color(white: 0.12) : .white)
        .environment(\.colorScheme, colorScheme)
        let renderer = ImageRenderer(content: image)
        renderer.scale = 2
        return renderer.nsImage
    }
}

/// Swift Charts rendering of the ```chart schema.
struct ChartBody: View {
    let spec: ChartSpec

    private static let bar = LinearGradient(colors: [Color(red: 0.49, green: 0.75, blue: 1), Color.accentColor.opacity(0.75)],
                                            startPoint: .top, endPoint: .bottom)
    private static let highlight = LinearGradient(colors: [Color(red: 1, green: 0.7, blue: 0.48), Color(red: 1, green: 0.48, blue: 0.35).opacity(0.8)],
                                                  startPoint: .top, endPoint: .bottom)
    private static let palette: [Color] = [.accentColor, Color(red: 1, green: 0.48, blue: 0.35), .teal, .purple, .pink, .yellow, .green, .indigo]

    var body: some View {
        let hasSeries = !spec.seriesNames.isEmpty
        let numeric = spec.hasNumericX && spec.type != .bar
        let xName = spec.xLabel ?? "x", yName = spec.yLabel ?? "y"
        let labelBars = spec.type == .bar && !hasSeries && spec.data.count <= 12

        Chart(spec.data.indices, id: \.self) { index in
            let point = spec.data[index]
            switch spec.type {
            case .bar:
                let mark = BarMark(x: .value(xName, point.x.label), y: .value(yName, point.y))
                    .cornerRadius(5)
                if let series = point.series {
                    mark.foregroundStyle(by: .value("Series", series))
                        .position(by: .value("Series", series))
                } else {
                    mark.foregroundStyle(point.highlight == true ? Self.highlight : Self.bar)
                        .annotation(position: .top, spacing: 2) {
                            if labelBars {
                                Text(point.y.formatted()).font(.system(size: 10.5, weight: .semibold))
                            }
                        }
                }
            case .pie:
                SectorMark(angle: .value(yName, point.y), innerRadius: .ratio(0.55), angularInset: 1.5)
                    .cornerRadius(4)
                    .foregroundStyle(by: .value(xName, point.x.label))
                    .opacity(spec.data.contains { $0.highlight == true } && point.highlight != true ? 0.55 : 1)
            case .line, .area, .scatter:
                if numeric, case .number(let x) = point.x {
                    xyMark(point, x: .value(xName, x), yName: yName)
                } else {
                    xyMark(point, x: .value(xName, point.x.label), yName: yName)
                }
            }
        }
        .chartXScale(domain: .automatic(includesZero: !numeric))
        .chartXAxis {
            if numeric {
                // Years: "2020", not "2,020", and no "2020.5" between whole-number points.
                AxisMarks(values: wholeNumberTicks.map { .stride(by: $0) } ?? .automatic) { value in
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel { if let x = value.as(Double.self) { Text(x.formatted(.number.grouping(.never))) } }
                }
            } else {
                AxisMarks()
            }
        }
        .chartForegroundStyleScale(range: Self.palette)
        .chartLegend(hasSeries || spec.type == .pie ? .visible : .hidden)
        .chartLegend(position: spec.type == .pie ? .trailing : .bottom)
        .chartXAxisLabel(spec.type == .pie ? "" : spec.xLabel ?? "")
        .chartYAxisLabel(spec.type == .pie ? "" : spec.yLabel ?? "")
        .font(.system(size: 10.5))
    }

    /// Tick spacing for numeric x values that are all whole numbers (years, counts):
    /// a whole step giving at most ~8 ticks.
    private var wholeNumberTicks: Double? {
        let xs = spec.data.compactMap { if case .number(let x) = $0.x { x } else { nil } }
        guard xs.allSatisfy({ $0 == $0.rounded() }), let low = xs.min(), let high = xs.max(), high > low else { return nil }
        return max(1, ((high - low) / 8).rounded(.up))
    }

    @ChartContentBuilder
    private func xyMark<X: Plottable>(_ point: ChartSpec.Point, x: PlottableValue<X>, yName: String) -> some ChartContent {
        let y = PlottableValue.value(yName, point.y)
        switch spec.type {
        case .area:
            if let series = point.series {
                AreaMark(x: x, y: y).foregroundStyle(by: .value("Series", series))
            } else {
                AreaMark(x: x, y: y).foregroundStyle(Self.bar.opacity(0.6))
            }
        case .scatter:
            if let series = point.series {
                PointMark(x: x, y: y).foregroundStyle(by: .value("Series", series))
            } else {
                PointMark(x: x, y: y).foregroundStyle(point.highlight == true ? Self.highlight : Self.bar)
                    .symbolSize(point.highlight == true ? 90 : 45)
            }
        default:
            if let series = point.series {
                LineMark(x: x, y: y).foregroundStyle(by: .value("Series", series))
                    .lineStyle(StrokeStyle(lineWidth: 2))
            } else {
                LineMark(x: x, y: y).foregroundStyle(Color.accentColor)
                    .lineStyle(StrokeStyle(lineWidth: 2))
                if point.highlight == true {
                    PointMark(x: x, y: y).foregroundStyle(Self.highlight).symbolSize(60)
                }
            }
        }
    }
}

// MARK: - Document

private struct DocumentCard: View {
    let title: String
    let text: String
    @State private var expanded = false

    var body: some View {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 11) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(LinearGradient(colors: [.white.opacity(0.9), Color(red: 0.92, green: 0.94, blue: 1).opacity(0.8)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 34, height: 40)
                    .overlay(alignment: .bottom) {
                        Text("MD").font(.system(size: 8.5, weight: .bold)).foregroundStyle(Color.accentColor).padding(.bottom, 5)
                    }
                    .shadow(color: .black.opacity(0.2), radius: 1.5, y: 1)

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    Text("Markdown · \(lines) \(lines == 1 ? "line" : "lines")")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                CopyButton(style: .pill) { [text as NSString] }
                PillButton(title: "Save…", action: save)
            }
            .padding(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 8))
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeOut(duration: 0.2)) { expanded.toggle() } }
            .help(expanded ? "Hide contents" : "Show contents")

            if expanded {
                Divider().opacity(0.5)
                MarkdownText(text, textSize: 13.5, lineSpacing: 3)
                    .padding(12)
            }
        }
        .cardBackground()
    }

    private func save() {
        let panel = NSSavePanel()
        let name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        panel.nameFieldStringValue = name + ".md"
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.canCreateDirectories = true
        // Above the floating prompt panel.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        NSApp.activate()
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { NSAlert(error: error).runModal() }
        }
    }
}
