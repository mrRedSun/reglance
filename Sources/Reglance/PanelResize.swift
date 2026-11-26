import AppKit
import Observation
import SwiftUI

/// The floating bar's size: the glass width, shared by the bar and the reply panel so the
/// composer never changes width when a reply opens, and the height of the reply panel's
/// message area. Dragging the open panel's top edge, sides or top corners changes it, and
/// it's kept until the person resizes again.
@Observable
final class FloatingPanelSize {
    static let widths: ClosedRange<CGFloat> = 440...1000
    static let messageHeights: ClosedRange<CGFloat> = 240...1000
    /// The design's 560pt bar over a 470pt message area, so even short chats have room to read.
    static let defaultWidth: CGFloat = 560
    static let defaultMessagesHeight: CGFloat = 470
    static let widthKey = "floatingPanelWidth"
    static let messagesHeightKey = "floatingPanelMessagesHeight"

    private(set) var width: CGFloat
    private(set) var messagesHeight: CGFloat
    /// What fits in the panel on its screen. A smaller screen shows less without changing the
    /// saved size.
    var widthLimit: CGFloat = .infinity
    var messagesHeightLimit: CGFloat = .infinity

    var shownWidth: CGFloat { min(width, widthLimit) }
    var shownMessagesHeight: CGFloat { min(messagesHeight, messagesHeightLimit) }

    @ObservationIgnored private let defaults: UserDefaults
    /// The shown size when the drag began; nil while nothing is being resized.
    @ObservationIgnored private var start: CGSize?

    init(defaults: UserDefaults = Preferences.store) {
        self.defaults = defaults
        func saved(_ key: String, _ range: ClosedRange<CGFloat>, _ fallback: CGFloat) -> CGFloat {
            guard let value = defaults.object(forKey: key) as? Double else { return fallback }
            return min(max(CGFloat(value), range.lowerBound), range.upperBound)
        }
        width = saved(Self.widthKey, Self.widths, Self.defaultWidth)
        messagesHeight = saved(Self.messagesHeightKey, Self.messageHeights, Self.defaultMessagesHeight)
    }

    var isResizing: Bool { start != nil }

    func beginResize() {
        start = CGSize(width: shownWidth, height: shownMessagesHeight)
    }

    /// `translation` is how far the pointer moved since `beginResize`, in screen points with y
    /// up. The bottom stays on the bar and the sides move together, so the bar stays centred
    /// and the dragged edge follows the pointer.
    func resize(from edge: NSCursor.FrameResizePosition, by translation: CGSize) {
        guard let start else { return }
        switch edge {
        case .left, .topLeft, .bottomLeft:
            width = Self.clamp(start.width - 2 * translation.width, Self.widths, widthLimit)
        case .right, .topRight, .bottomRight:
            width = Self.clamp(start.width + 2 * translation.width, Self.widths, widthLimit)
        default: break
        }
        if [.top, .topLeft, .topRight].contains(edge) {
            messagesHeight = Self.clamp(start.height + translation.height, Self.messageHeights, messagesHeightLimit)
        }
    }

    /// Saves the size once the drag ends.
    func endResize() {
        guard start != nil else { return }
        start = nil
        defaults.set(Double(width), forKey: Self.widthKey)
        defaults.set(Double(messagesHeight), forKey: Self.messagesHeightKey)
    }

    /// Within `range`, and never past what fits.
    private static func clamp(_ value: CGFloat, _ range: ClosedRange<CGFloat>, _ limit: CGFloat) -> CGFloat {
        min(max(value, range.lowerBound), range.upperBound, limit)
    }
}

/// The open panel's top edge, sides and top corners, as thin AppKit strips over the glass
/// edge: like `WindowDragRegion`, so a drag there resizes instead of moving the panel.
struct PanelResizeHandles: View {
    let size: FloatingPanelSize
    /// Each strip reaches this far outside the glass, inside the 4pt the panel keeps
    /// clickable around it, and the same again inside.
    private let outside: CGFloat = 3
    private let thickness: CGFloat = 8
    /// Stops short of the header's 14pt top inset, so the close button stays clickable.
    private let corner: CGFloat = 16

    var body: some View {
        ZStack {
            handle(.top).frame(height: thickness)
                .padding(.horizontal, corner)
                .frame(maxHeight: .infinity, alignment: .top)
            handle(.left).frame(width: thickness)
                .padding(.top, corner)
                .frame(maxWidth: .infinity, alignment: .leading)
            handle(.right).frame(width: thickness)
                .padding(.top, corner)
                .frame(maxWidth: .infinity, alignment: .trailing)
            handle(.topLeft).frame(width: corner, height: corner)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            handle(.topRight).frame(width: corner, height: corner)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .padding(-outside)
    }

    private func handle(_ edge: NSCursor.FrameResizePosition) -> some View {
        PanelResizeHandle(edge: edge, size: size)
    }
}

private struct PanelResizeHandle: NSViewRepresentable {
    let edge: NSCursor.FrameResizePosition
    let size: FloatingPanelSize

    func makeNSView(context: Context) -> PanelResizeView { PanelResizeView(edge: edge, size: size) }
    func updateNSView(_ view: PanelResizeView, context: Context) {}
}

final class PanelResizeView: NSView {
    let edge: NSCursor.FrameResizePosition
    private let size: FloatingPanelSize
    /// Where the drag began, in screen points: the strip moves with the edge it resizes.
    private var start: NSPoint?

    init(edge: NSCursor.FrameResizePosition, size: FloatingPanelSize) {
        self.edge = edge
        self.size = size
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private var cursor: NSCursor { .frameResize(position: edge, directions: .all) }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: cursor)
    }

    override func mouseDown(with event: NSEvent) {
        start = NSEvent.mouseLocation
        size.beginResize()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let now = NSEvent.mouseLocation
        // The pointer can outrun the strip, so the cursor is kept for the whole drag.
        cursor.set()
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            size.resize(from: edge, by: CGSize(width: now.x - start.x, height: now.y - start.y))
        }
    }

    override func mouseUp(with event: NSEvent) {
        start = nil
        size.endResize()
    }
}
