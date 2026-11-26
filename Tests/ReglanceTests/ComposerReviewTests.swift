import AppKit
import ChatCore
import Testing
@testable import Reglance

private final class ReviewRecognizer: SpeechRecognizing {
    var failure: Error?
    private var continuation: AsyncThrowingStream<SpeechUpdate, Error>.Continuation?

    func start() async throws -> AsyncThrowingStream<SpeechUpdate, Error> {
        if let failure { throw failure }
        let (stream, continuation) = AsyncThrowingStream<SpeechUpdate, Error>.makeStream()
        self.continuation = continuation
        return stream
    }

    func stop() async { continuation?.finish() }
}

@MainActor
@Suite(.headlessWindows)
struct ComposerReviewTests {
    private func composer(with recognizer: ReviewRecognizer? = nil) -> ComposerSession {
        ComposerSession(chats: makeChats(client: DemoClient(wordDelay: .zero)),
                        lastChoice: LastModelChoice(defaults: testDefaults()),
                        dictation: Dictation(makeRecognizer: { recognizer ?? ReviewRecognizer() }))
    }

    @Test func preparingAnAttachmentNeverTurnsSendIntoStop() async {
        let (stream, turn) = AsyncThrowingStream<ChatEvent, Error>.makeStream()
        let session = makeComposer(chats: makeChats(client: ScriptedClient(stream: stream)))
        session.text = "first message"
        session.send()
        #expect(session.isStreaming)
        session.text = "follow-up"
        session.attachments.add(imageData: Data())
        #expect(session.attachments.isPreparing)
        #expect(PromptBarView(session: session).sendButtonState == .idle)
        session.text = ""
        #expect(PromptBarView(session: session).sendButtonState == .idle)
        turn.finish()
        if let id = session.chatID { await session.chats.waitForReply(id) }
    }

    @Test func aClickInAnotherWindowClosesThePickerWithoutBeingConsumed() throws {
        _ = NSApplication.shared
        let owner = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                             styleMask: [.titled], backing: .buffered, defer: false)
        let other = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300),
                             styleMask: [.titled], backing: .buffered, defer: false)
        WindowPresentation.prepare(owner)
        WindowPresentation.prepare(other)
        let monitor = OutsideClickMonitor()
        monitor.window = owner
        monitor.cardFrame = CGRect(x: 100, y: 100, width: 100, height: 100)
        var closed = false
        func click(in window: NSWindow, at point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                           timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: 1, pressure: 1))
        }
        let outside = try click(in: other, at: CGPoint(x: 20, y: 20))
        #expect(monitor.handle(outside, onOutside: { closed = true }) === outside)
        #expect(closed)
        // Coordinates inside the other window aren't coordinates inside this picker.
        closed = false
        let overlapping = try click(in: other, at: CGPoint(x: 150, y: 150))
        #expect(monitor.handle(overlapping, onOutside: { closed = true }) === overlapping)
        #expect(closed)
        let sameWindow = try click(in: owner, at: CGPoint(x: 20, y: 20))
        #expect(monitor.handle(sameWindow, onOutside: {}) == nil)
    }

    @Test func aFallbackModelDropsAnUnsupportedRememberedEffort() {
        let defaults = testDefaults()
        let choice = LastModelChoice(defaults: defaults)
        choice.model = ChatModel(backend: .codex, id: "gpt-5.5")
        choice.effort = .minimal
        let library = ModelLibrary.shared
        let wasEnabled = library.isEnabled(.codex)
        library.setEnabled(.codex, false)
        defer { library.setEnabled(.codex, wasEnabled) }
        let session = ComposerSession(chats: makeChats(), lastChoice: choice)
        #expect(session.model.backend == .claude)
        #expect(session.effort == .automatic)
        choice.effort = .minimal
        session.adoptLastChoice()
        #expect(session.effort == .automatic)
    }

    @Test func changingTheModelChecksEffortWithoutAnOpenPicker() {
        let session = composer()
        session.effort = .minimal
        session.model = .opus
        #expect(session.effort == .automatic)
    }

    @Test func aNewChatCannotBringBackTextFromAnEarlierReturnHold() {
        let session = composer()
        session.text = "old draft"
        session.beginHoldToTalk()
        session.startNewChat()
        session.abandonHoldToTalk()
        #expect(session.text.isEmpty)
    }

    @Test func sendingCannotBringBackTextFromAnEarlierReturnHold() async {
        let session = composer()
        session.text = "old draft"
        session.beginHoldToTalk()
        session.send()
        session.abandonHoldToTalk()
        #expect(session.text.isEmpty)
        if let id = session.chatID { await session.chats.waitForReply(id) }
    }

    @Test func aLaterShortcutDictationDoesNotInheritAnInterruptedHold() async {
        let session = composer()
        session.text = "old draft"
        session.beginHoldToTalk()
        session.dictation.cancel()
        session.text = "new draft"
        session.toggleDictation()
        #expect(await waitUntil { session.dictation.state == .listening })
        session.beginHoldToTalk()
        session.abandonHoldToTalk()
        #expect(session.dictation.state == .listening)
        #expect(session.text == "new draft")
        session.dictation.cancel()
    }

    @Test func cancellingDismissesAnErrorEvenAfterTheRecognizerIsGone() async {
        let recognizer = ReviewRecognizer()
        recognizer.failure = DictationError.noMicrophoneAccess
        let session = composer(with: recognizer)
        session.toggleDictation()
        await session.dictation.waitUntilDone()
        #expect(session.dictation.error != nil)
        session.dictation.cancel()
        #expect(session.dictation.error == nil)
    }

    @Test func aNewChatMovesOffABackendSwitchedOffSinceTheComposerOpened() {
        let session = composer()
        session.model = ChatModel(backend: .codex, id: "gpt-5.5")
        let library = ModelLibrary.shared
        let wasEnabled = library.isEnabled(.codex)
        library.setEnabled(.codex, false)
        defer { library.setEnabled(.codex, wasEnabled) }
        session.startNewChat()
        #expect(session.model.backend == .claude)
    }
}
