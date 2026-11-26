import AppKit
import ChatCore
import Testing
@testable import Reglance

/// Japanese, Chinese and Korean input keep text marked until Return or Space confirms it,
/// and Esc cancels it. Those keys belong to the input method while text is marked.
@MainActor
@Suite(.headlessWindows)
struct InputMethodTests {
    private func key(_ characters: String, keyCode: UInt16, _ type: NSEvent.EventType = .keyDown) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                         characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: keyCode)!
    }

    @Test func returnConfirmingMarkedTextNeitherSendsOnReleaseNorTalks() async throws {
        _ = NSApplication.shared
        let editor = PromptTextView(frame: NSRect(x: 0, y: 0, width: 280, height: 40))
        editor.isEditable = true
        editor.holdTiming = HoldToTalk(micDelay: .milliseconds(10), sendAfter: .milliseconds(80))
        editor.isReturnDown = { true }
        var calls: [String] = []
        editor.onHoldToTalk = { calls.append("talk") }
        editor.onReleaseToSend = { calls.append("send speech") }
        editor.onReleaseTooSoon = { calls.append("too soon") }
        editor.setMarkedText("にほんご", selectedRange: NSRange(location: 4, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(editor.hasMarkedText())
        var submitsBeforeRelease = 0
        editor.onSubmit = { submitsBeforeRelease += 1 }

        editor.keyDown(with: key("\r", keyCode: 36))
        try await Task.sleep(for: .milliseconds(40))
        let afterPress = submitsBeforeRelease
        editor.keyUp(with: key("\r", keyCode: 36, .keyUp))

        #expect(calls.isEmpty, "Holding Return to confirm a conversion must not start the mic")
        #expect(submitsBeforeRelease == afterPress, "Letting go of Return must not send the marked text")
    }

    @Test func escapeCancelsMarkedTextBeforeItHidesTheBar() async throws {
        _ = NSApplication.shared
        let controller = FloatingPanelController(chats: makeChats(), openInWindow: { _ in })
        defer { controller.hide() }
        #expect(await showSettled(controller))
        let editor = try #require(await editor(in: controller.panel))
        controller.panel.makeFirstResponder(editor)
        editor.setMarkedText("かんじ", selectedRange: NSRange(location: 3, length: 0),
                             replacementRange: NSRange(location: NSNotFound, length: 0))

        #expect(!controller.handleShortcut(key("\u{1B}", keyCode: 53)), "Esc goes to the input method")
        #expect(controller.isVisible)
        editor.unmarkText()
        #expect(controller.handleShortcut(key("\u{1B}", keyCode: 53)))
        #expect(!controller.isVisible)
    }
}
