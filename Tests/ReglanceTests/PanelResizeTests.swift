import AppKit
import ChatCore
import Testing
@testable import Reglance

/// The floating bar's size: dragged from the open panel's top edge, sides and top corners,
/// kept within its limits, and saved until the next resize.
@MainActor
@Suite(.headlessWindows)
struct PanelResizeTests {
    @Test func aResizeIsKeptOnceTheDragEnds() {
        let defaults = testDefaults()
        let size = FloatingPanelSize(defaults: defaults)
        #expect(size.width == 560 && size.messagesHeight == 470, "The design's size until resized")

        size.beginResize()
        size.resize(from: .right, by: CGSize(width: 50, height: 0))
        #expect(size.width == 660, "Both sides move, so the dragged edge follows the pointer")
        size.resize(from: .topLeft, by: CGSize(width: -20, height: 30))
        #expect(size.width == 600 && size.messagesHeight == 500, "Every step counts from where the drag began")
        #expect(FloatingPanelSize(defaults: defaults).width == 560, "Saved only when the drag ends")

        size.endResize()
        let reopened = FloatingPanelSize(defaults: defaults)
        #expect(reopened.width == 600 && reopened.messagesHeight == 500)
    }

    @Test func aResizeStaysWithinItsLimits() {
        let size = FloatingPanelSize(defaults: testDefaults())
        size.beginResize()
        size.resize(from: .left, by: CGSize(width: 1000, height: 0))
        size.resize(from: .top, by: CGSize(width: 0, height: -1000))
        #expect(size.width == FloatingPanelSize.widths.lowerBound)
        #expect(size.messagesHeight == FloatingPanelSize.messageHeights.lowerBound)
        size.resize(from: .topRight, by: CGSize(width: 5000, height: 5000))
        #expect(size.width == FloatingPanelSize.widths.upperBound)
        #expect(size.messagesHeight == FloatingPanelSize.messageHeights.upperBound)
        size.endResize()

        size.messagesHeightLimit = 400
        #expect(size.shownMessagesHeight == 400, "A smaller screen shows less")
        #expect(size.messagesHeight == FloatingPanelSize.messageHeights.upperBound, "and keeps the saved size")
        size.beginResize()
        size.resize(from: .top, by: CGSize(width: 0, height: 50))
        #expect(size.messagesHeight == 400, "A drag never goes past what fits")
    }

    @Test func aSavedSizeOutsideTheLimitsIsClamped() {
        let defaults = testDefaults()
        defaults.set(5000.0, forKey: FloatingPanelSize.widthKey)
        defaults.set(10.0, forKey: FloatingPanelSize.messagesHeightKey)
        let size = FloatingPanelSize(defaults: defaults)
        #expect(size.width == FloatingPanelSize.widths.upperBound)
        #expect(size.messagesHeight == FloatingPanelSize.messageHeights.lowerBound)
    }

    @Test func theOpenPanelShowsAndResizesTheSavedSize() async throws {
        let defaults = testDefaults()
        defaults.set(700.0, forKey: FloatingPanelSize.widthKey)
        defaults.set(300.0, forKey: FloatingPanelSize.messagesHeightKey)
        let chats = makeChats(client: DemoClient(wordDelay: .zero))
        let id = chats.send("Hi", model: .sonnet, to: nil)
        await chats.waitForReply(id)
        let size = FloatingPanelSize(defaults: defaults)
        let controller = FloatingPanelController(chats: chats, composer: makeComposer(chats: chats), size: size,
                                                 openInWindow: { _ in })
        defer { controller.hide() }
        controller.composer.open(id)
        #expect(await showSettled(controller))
        let hosting = try #require(controller.panel.contentView)
        // The drag region backs the whole glass.
        let glass = try #require(findView(WindowDragView.self, in: hosting))
        #expect(abs(glass.bounds.width - 700) < 1)

        let handles = views(PanelResizeView.self, in: hosting)
        let edges: [NSCursor.FrameResizePosition] = [.top, .left, .right, .topLeft, .topRight]
        #expect(Set(handles.map(\.edge.rawValue)) == Set(edges.map(\.rawValue)))
        let top = try #require(handles.first { $0.edge == .top })
        let glassTop = glass.convert(glass.bounds, to: nil).maxY
        let topStrip = top.convert(top.bounds, to: nil)
        #expect(topStrip.minY < glassTop && glassTop < topStrip.maxY, "The top strip straddles the glass edge")

        let height = glass.bounds.height
        let shown = size.shownMessagesHeight
        size.beginResize()
        size.resize(from: .topRight, by: CGSize(width: 20, height: 100))
        // Up to 100pt taller, as far as the screen leaves room above the bar (CI's is small).
        let growth = min(shown + 100, size.messagesHeightLimit) - shown
        #expect(size.shownMessagesHeight == shown + growth)
        #expect(await waitUntil {
            hosting.layoutSubtreeIfNeeded()
            return abs(glass.bounds.width - 740) < 1 && abs(glass.bounds.height - (height + growth)) < 1
        }, "The glass follows the drag: \(glass.bounds.size), \(growth)pt taller")
        #expect(!controller.panel.ignoresMouseEvents, "The panel keeps the mouse while the pointer runs ahead")

        controller.hide()
        #expect(!size.isResizing, "Hiding mid-drag ends the resize")
        #expect(FloatingPanelSize(defaults: defaults).width == 740)
    }

    @Test func theEmptyBarSharesTheWidthAndHasNoHandles() async throws {
        let defaults = testDefaults()
        defaults.set(700.0, forKey: FloatingPanelSize.widthKey)
        let controller = FloatingPanelController(chats: makeChats(), size: FloatingPanelSize(defaults: defaults),
                                                 openInWindow: { _ in })
        defer { controller.hide() }
        #expect(await showSettled(controller))
        let hosting = try #require(controller.panel.contentView)
        let glass = try #require(findView(WindowDragView.self, in: hosting))
        #expect(abs(glass.bounds.width - 700) < 1, "The composer keeps its width when a reply opens")
        #expect(views(PanelResizeView.self, in: hosting).isEmpty)
    }
}

private func views<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
    let own: [T] = (view as? T).map { [$0] } ?? []
    return own + view.subviews.flatMap { views(type, in: $0) }
}
