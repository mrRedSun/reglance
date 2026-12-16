import ChatCore
import Testing
@testable import Reglance

@MainActor
struct ReplyActionsTests {
    @Test func aReplyThatFailedBeforeAnyTextCanStillBeRegenerated() {
        let failed = Message(role: .assistant, text: "", error: "Claude Code isn't signed in.")
        let actions = MessageView.actions(for: failed, isStreaming: false, isLast: true, canRegenerate: true)
        #expect(actions.regenerate)
        #expect(!actions.copy, "Nothing to copy")
    }

    @Test func actionsWaitForTheReplyAndRegenerateIsForTheLastOne() {
        let reply = Message(role: .assistant, text: "Paris")
        #expect(MessageView.actions(for: reply, isStreaming: true, isLast: true, canRegenerate: true) == .init(copy: false, regenerate: false))
        #expect(MessageView.actions(for: reply, isStreaming: false, isLast: false, canRegenerate: true) == .init(copy: true, regenerate: false))
        #expect(MessageView.actions(for: reply, isStreaming: false, isLast: true, canRegenerate: true) == .init(copy: true, regenerate: true))
    }

    @Test func streamingActivityStaysVisibleAfterTextStartsUntilTurnEnds() {
        var reply = Message(role: .assistant, text: "")
        #expect(MessageView.activity(for: reply, isStreaming: true) == .header("Thinking…"))
        #expect(MessageView.activity(for: reply, isStreaming: false) == .none)

        reply.toolSteps = [ToolStep(name: "Image", detail: "Editing image", textOffset: 0)]
        #expect(MessageView.activity(for: reply, isStreaming: true) == .header("Editing image"))

        // Text arrives while background image generation continues: footer stays active.
        reply.text = "I've started editing the image…"
        #expect(MessageView.activity(for: reply, isStreaming: true) == .footer(nil))

        // A later tool step after streamed text shows in the footer.
        reply.toolSteps?.append(ToolStep(name: "Read", detail: "/tmp/dog.jpg", textOffset: reply.text.utf8.count))
        #expect(MessageView.activity(for: reply, isStreaming: true) == .footer("Read dog.jpg"))

        // Once the turn finishes, activity clears.
        #expect(MessageView.activity(for: reply, isStreaming: false) == .none)
    }
}
