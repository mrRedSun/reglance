import AppKit
import SwiftUI

/// The floating panel's empty glass, which moves the panel when dragged. SwiftUI's hosting
/// view consumes background mouse events, and macOS's own window drag would stop the panel's
/// tall transparent frame at the menu bar, so the panel moves itself.
struct WindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragView { WindowDragView() }
    func updateNSView(_ nsView: WindowDragView, context: Context) {}
}

final class WindowDragView: NSView {
    private var controller: FloatingPanelController? { (window as? FloatingPanel)?.controller }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        controller?.beginDrag(at: NSEvent.mouseLocation)
    }

    override func mouseDragged(with event: NSEvent) {
        controller?.drag(to: NSEvent.mouseLocation)
    }

    override func mouseUp(with event: NSEvent) {
        controller?.endDrag()
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
}
