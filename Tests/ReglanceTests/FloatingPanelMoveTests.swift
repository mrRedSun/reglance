import AppKit
import ChatCore
import Testing
@testable import Reglance

/// Dragging the floating bar: it goes anywhere on the screen, like a window, and its glass
/// stops at the menu bar and the bottom of the screen. The panel's transparent frame, much
/// taller than the bar, used to stop at the menu bar and kept the bar in the lower part of
/// the screen.
@MainActor
@Suite(.headlessWindows)
struct FloatingPanelMoveTests {
    @Test func theBarMovesIntoTheTopOfTheScreen() async throws {
        let controller = FloatingPanelController(chats: makeChats(), size: FloatingPanelSize(defaults: testDefaults()),
                                                 openInWindow: { _ in })
        defer { controller.hide() }
        #expect(await showSettled(controller))
        let visible = try #require(controller.panel.screen?.visibleFrame)
        let glass = controller.glassOnScreen
        let start = NSPoint(x: glass.midX, y: glass.midY)

        controller.beginDrag(at: start)
        controller.drag(to: NSPoint(x: start.x + 30, y: visible.maxY - 300))
        #expect(controller.isDragging && !controller.panel.ignoresMouseEvents,
                "The panel keeps the mouse while it moves")
        controller.endDrag()
        let moved = controller.glassOnScreen
        #expect(moved.minY > visible.midY, "The bar sits in the top half: \(moved), screen \(visible)")
        #expect(abs(moved.midX - (glass.midX + 30)) < 1, "It follows the pointer sideways too")
    }

    /// Reopening keeps the spot it was dragged to, even with most of the transparent frame
    /// above the top of the screen.
    @Test func reopeningKeepsABarDraggedToTheTop() async throws {
        let controller = FloatingPanelController(chats: makeChats(), size: FloatingPanelSize(defaults: testDefaults()),
                                                 openInWindow: { _ in })
        defer { controller.hide() }
        #expect(await showSettled(controller))
        let glass = controller.glassOnScreen
        controller.beginDrag(at: NSPoint(x: glass.midX, y: glass.midY))
        controller.drag(to: NSPoint(x: glass.midX, y: glass.midY + 5000))
        controller.endDrag()
        let moved = controller.glassOnScreen

        controller.hide()
        #expect(await showSettled(controller))
        #expect(abs(controller.glassOnScreen.minY - moved.minY) < 1, "Still at the top: \(controller.glassOnScreen)")
    }

    @Test func theGlassStopsAtTheMenuBarAndTheBottomOfTheScreen() async throws {
        let controller = FloatingPanelController(chats: makeChats(), size: FloatingPanelSize(defaults: testDefaults()),
                                                 openInWindow: { _ in })
        defer { controller.hide() }
        #expect(await showSettled(controller))
        let visible = try #require(controller.panel.screen?.visibleFrame)
        let glass = controller.glassOnScreen
        let start = NSPoint(x: glass.midX, y: glass.midY)

        controller.beginDrag(at: start)
        controller.drag(to: NSPoint(x: start.x, y: start.y + 5000))
        #expect(abs(controller.glassOnScreen.maxY - visible.maxY) < 1, "Up to the menu bar, no further")
        #expect(controller.panel.frame.maxY > visible.maxY, "The transparent frame passes the top of the screen")
        controller.drag(to: NSPoint(x: start.x, y: start.y - 5000))
        #expect(abs(controller.glassOnScreen.minY - visible.minY) < 1, "Down to the bottom of the screen, no further")
        controller.endDrag()
    }

    @Test func aReplyUnderABarAtTheTopSlidesDownToFit() async throws {
        let chats = makeChats(client: DemoClient(wordDelay: .zero))
        let id = chats.send("Hi", model: .sonnet, to: nil)
        await chats.waitForReply(id)
        let size = FloatingPanelSize(defaults: testDefaults())
        let controller = FloatingPanelController(chats: chats, composer: makeComposer(chats: chats), size: size,
                                                 openInWindow: { _ in })
        defer { controller.hide() }
        #expect(await showSettled(controller))
        let visible = try #require(controller.panel.screen?.visibleFrame)
        let glass = controller.glassOnScreen
        controller.beginDrag(at: NSPoint(x: glass.midX, y: glass.midY))
        controller.drag(to: NSPoint(x: glass.midX, y: glass.midY + 5000))
        controller.endDrag()

        controller.composer.open(id)
        let hosting = try #require(controller.panel.contentView)
        #expect(await waitUntil {
            hosting.layoutSubtreeIfNeeded()
            let shown = controller.glassOnScreen
            return shown.height > glass.height + FloatingPanelSize.messageHeights.lowerBound
                && shown.maxY <= visible.maxY + 1 && shown.minY >= visible.minY - 1
        }, "The reply opens on screen: \(controller.glassOnScreen), screen \(visible)")
        #expect(size.shownMessagesHeight >= FloatingPanelSize.messageHeights.lowerBound)
    }
}
