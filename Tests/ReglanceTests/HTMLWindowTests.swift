import AppKit
import Testing
@testable import Reglance

@MainActor
@Suite(.headlessWindows)
struct HTMLWindowTests {
    @Test func openLargeSitsAboveItsFloatingBar() {
        let window = HTMLWindow.makeWindow(title: "Widget", sourceLevel: .floating)
        defer { window.close() }
        #expect(window.level.rawValue > NSWindow.Level.floating.rawValue)
        #expect(window.alphaValue == 0)
    }

    @Test func openLargeFromTheChatsWindowStaysAtNormalLevel() {
        let window = HTMLWindow.makeWindow(title: "Widget", sourceLevel: .normal)
        defer { window.close() }
        #expect(window.level == .normal)
    }
}
