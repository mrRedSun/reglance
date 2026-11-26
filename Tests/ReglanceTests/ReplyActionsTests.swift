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
}
