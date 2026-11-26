import Foundation
import Testing
@testable import ChatCore

/// Waits (briefly) for work started on other tasks, such as a steer reaching the client.
@MainActor private func eventually(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() {
        try? await Task.sleep(for: .milliseconds(5))
    }
}

/// A client whose first turn the test drives; later turns answer at once.
private func client(acceptsSteering: Bool) -> (ScriptedClient, AsyncThrowingStream<ChatEvent, Error>.Continuation) {
    let (first, continuation) = AsyncThrowingStream<ChatEvent, Error>.makeStream()
    let calls = Counter()
    let client = ScriptedClient(acceptsSteering: acceptsSteering) { request in
        calls.next() == 0 ? first : ScriptedClient.stream(ScriptedClient.reply("Answer to \(request.text)", session: "s2"))
    }
    return (client, continuation)
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { defer { value += 1 }; return value } }
}

@MainActor @Test func aMessageSentWhileReplyingSteersTheTurnAndStartsANewReply() async throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    let (client, turn) = client(acceptsSteering: true)
    let controller = ChatController(store: store, client: client)
    let id = controller.send("Count to ten", model: .opus, effort: .high, to: nil)
    turn.yield(.session(id: "s1"))
    turn.yield(.text("1 2 3"))
    await eventually { controller.chat(id)?.messages.last?.text == "1 2 3" }
    let firstReply = try #require(controller.streamingReply(in: id))

    controller.send("Stop and say done", model: .haiku, effort: .low, to: id)
    // Shown at once, below the reply that is still streaming.
    #expect(controller.chat(id)?.messages.map(\.role) == [.user, .assistant, .user])
    #expect(controller.streamingReply(in: id) == firstReply)
    await eventually { client.steers == ["Stop and say done"] }
    #expect(client.steers == ["Stop and say done"])
    #expect(client.requests.count == 1)

    turn.yield(.text(" 4"))
    turn.yield(.steered)
    turn.yield(.text("Done"))
    turn.yield(.finished(sessionID: "s1"))
    turn.finish()
    await controller.waitForReply(id)

    let chat = try #require(controller.chat(id))
    #expect(chat.messages.map(\.text) == ["Count to ten", "1 2 3 4", "Stop and say done", "Done"])
    #expect(chat.messages.allSatisfy { $0.error == nil })
    // A steer keeps the turn's model, and the reply before it can't be returned to.
    #expect(chat.model == .opus && chat.effort == .high)
    #expect(chat.messages[1].sessionID == nil)
    #expect(chat.messages[3].sessionID == "s1")
    #expect(!controller.isStreaming(id))
    #expect(!controller.canRegenerate(id))
}

@MainActor @Test func aSteerTheTurnNeverTookIsSentAsTheNextTurn() async throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    let (client, turn) = client(acceptsSteering: false)
    let controller = ChatController(store: store, client: client)
    let id = controller.send("First", model: .sonnet, to: nil)
    turn.yield(.session(id: "s1"))
    controller.send("Second", model: .sonnet, to: id)
    controller.send("Third", model: .sonnet, to: id)
    turn.yield(.text("One"))
    turn.yield(.finished(sessionID: "s1"))
    turn.finish()

    await eventually { controller.chat(id)?.messages.count == 5 && !controller.isStreaming(id) }
    let chat = try #require(controller.chat(id))
    #expect(chat.messages.map(\.text) == ["First", "One", "Second", "Third", "Answer to Second\nThird"])
    #expect(client.requests.count == 2)
    #expect(client.requests.last?.resume == "s1")
    #expect(client.steers.isEmpty)
}

@MainActor @Test func stoppingAReplySendsItsWaitingSteerRightAway() async throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    let (client, turn) = client(acceptsSteering: true)
    let controller = ChatController(store: store, client: client)
    let id = controller.send("Write a long essay", model: .sonnet, to: nil)
    turn.yield(.session(id: "s1"))
    controller.send("Make it short", model: .sonnet, to: id)
    await eventually { client.steers.count == 1 }

    controller.cancel(id)
    await eventually { controller.chat(id)?.messages.last?.text == "Answer to Make it short" && !controller.isStreaming(id) }
    let chat = try #require(controller.chat(id))
    #expect(chat.messages.map(\.text) == ["Write a long essay", "", "Make it short", "Answer to Make it short"])
    #expect(chat.messages[1].error == "Stopped")
    turn.finish()
}

@MainActor @Test func aSteeredFirstTurnStillGetsATitle() async throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    let (first, turn) = AsyncThrowingStream<ChatEvent, Error>.makeStream()
    let client = ScriptedClient(title: { question, _, _ in "Title for \(question)" }, acceptsSteering: true) { _ in first }
    let controller = ChatController(store: store, client: client)
    let id = controller.send("Which dogs can't bark?", model: .sonnet, to: nil)
    controller.send("Only African ones", model: .sonnet, to: id)
    await eventually { client.steers.count == 1 }
    turn.yield(.text("Basenji"))
    turn.yield(.steered)
    turn.yield(.text("Still the Basenji"))
    turn.yield(.finished(sessionID: "s"))
    turn.finish()
    await controller.waitForReply(id)
    await controller.waitForTitle(id)
    #expect(controller.chat(id)?.title == "Title for Which dogs can't bark?")
}

@Test func steeringWaitsForTheTurnToOpenAndRefusesOnceItEnds() async {
    let steering = Steering()
    let early = steering.steer([.text("early")])
    try? await Task.sleep(for: .milliseconds(30))
    steering.open { _ in true }
    #expect(await early.value)

    // Taken messages let the turn close; a queued one keeps it open.
    #expect(await steering.close() == false)
    steering.noteTaken([.steered])
    #expect(await steering.close() == true)
    #expect(await steering.steer([.text("late")]).value == false)

    let ended = Steering()
    ended.end()
    #expect(await ended.steer([.text("too late")]).value == false)
}

@Test func claudeTreatsLaterReplayedMessagesAsSteers() {
    var parser = StreamParser()
    let lines = [
        #"{"type":"system","subtype":"init","session_id":"abc"}"#,
        #"{"type":"user","isReplay":true,"message":{"role":"user","content":[{"type":"text","text":"Weather?"}]}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Sunny"}}}"#,
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"…"}]}}"#,
        #"{"type":"user","isReplay":true,"message":{"role":"user","content":[{"type":"text","text":"And Lyon?"}]}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Rain"}}}"#,
        #"{"type":"result","subtype":"success","is_error":false,"result":"Rain","session_id":"abc"}"#,
    ]
    let events = lines.flatMap { parser.consume($0) }
    #expect(events == [.session(id: "abc"), .text("Sunny"), .steered, .text("Rain"), .finished(sessionID: "abc")])
    #expect(ClaudeClient.arguments(model: "m", resume: nil).contains("--replay-user-messages"))
}

@Test func codexSteersOnItsOwnClientMessageID() {
    var parser = CodexStreamParser()
    let started = { (clientID: Any) -> [String: Any] in
        ["method": "item/started", "params": ["item": ["type": "userMessage", "id": "u", "clientId": clientID]]]
    }
    #expect(parser.consume(started(NSNull())).isEmpty)
    _ = parser.consume(["method": "item/agentMessage/delta", "params": ["delta": "One"]])
    #expect(parser.consume(started(CodexStreamParser.steerIDPrefix + "1")) == [.steered])
    #expect(parser.text.isEmpty)
}

@Test func openCodeSteersWhenItTakesALaterPromptFromTheInbox() {
    var parser = OpenCodeStreamParser(sessionID: "ses")
    let delivered: [String: Any] = ["type": "session.inbox.delivered", "data": ["sessionID": "ses", "inboxID": "m"]]
    #expect(parser.consume(delivered).isEmpty)
    _ = parser.consume(["type": "session.text.delta", "data": ["sessionID": "ses", "delta": "One"]])
    _ = parser.consume(["type": "session.execution.succeeded", "data": ["sessionID": "ses"]])
    #expect(parser.isFinished)
    #expect(parser.consume(delivered) == [.steered])
    #expect(!parser.isFinished && parser.text.isEmpty)
}

@MainActor @Test func regeneratingAReplyToWaitingSteersResendsEveryOneOfThem() async throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    let (client, turn) = client(acceptsSteering: false)
    let controller = ChatController(store: store, client: client)
    let id = controller.send("First", model: .sonnet, to: nil)
    turn.yield(.session(id: "s1"))
    controller.send("Second", model: .sonnet, to: id)
    controller.send("Third", model: .sonnet, to: id)
    turn.yield(.text("One"))
    turn.yield(.finished(sessionID: "s1"))
    turn.finish()
    await eventually { controller.chat(id)?.messages.count == 5 && !controller.isStreaming(id) }

    #expect(controller.canRegenerate(id))
    controller.regenerate(id)
    await eventually { client.requests.count == 3 && !controller.isStreaming(id) }
    // The reply answered both waiting messages, so its regenerate asks both again.
    #expect(client.requests.last?.text == "Second\nThird")
    #expect(client.requests.last?.resume == "s1")
    #expect(controller.chat(id)?.messages.map(\.text) == ["First", "One", "Second", "Third", "Answer to Second\nThird"])
}

/// A client that keeps the turn open and lets the test decide when steering opens.
private final class LateSteeringClient: ChatStreamingClient, @unchecked Sendable {
    private let lock = NSLock()
    private var steering: Steering?
    private var delivered: [String] = []
    let stream: AsyncThrowingStream<ChatEvent, Error>
    let turn: AsyncThrowingStream<ChatEvent, Error>.Continuation

    init() { (stream, turn) = AsyncThrowingStream<ChatEvent, Error>.makeStream() }

    var steers: [String] { lock.withLock { delivered } }

    func send(_ content: [ContentBlock], model: ChatModel, effort: Effort, resume sessionID: String?,
              agentDirectory: URL?, permissions: AgentPermissions, steering: Steering) -> AsyncThrowingStream<ChatEvent, Error> {
        lock.withLock { self.steering = steering }
        return stream
    }

    /// Opens the turn's steering, as a CLI does once it can take messages.
    func open() {
        lock.withLock { steering }?.open { [self] content in
            let text = content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined()
            lock.withLock { delivered.append(text) }
            return true
        }
    }
}

@MainActor @Test func steeredMessagesReachTheCLIInTheOrderTheyWereSent() async throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    let client = LateSteeringClient()
    let controller = ChatController(store: store, client: client)
    let id = controller.send("Plan a trip", model: .sonnet, to: nil)
    // Both wait for the turn to open, a few milliseconds apart.
    for message in ["To Lyon", "By train", "In May", "For two"] {
        controller.send(message, model: .sonnet, to: id)
        try await Task.sleep(for: .milliseconds(3))
    }
    try await Task.sleep(for: .milliseconds(7))
    client.open()
    await eventually { client.steers.count == 4 }
    #expect(client.steers == ["To Lyon", "By train", "In May", "For two"])
    client.turn.finish()
    await controller.waitForReply(id)
}

@MainActor @Test func aSteerThatCantBeSentHoldsBackTheOnesAfterIt() async throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    let (client, turn) = client(acceptsSteering: true)
    let controller = ChatController(store: store, client: client)
    let id = controller.send("First", model: .sonnet, to: nil)
    // A file where the chat's attachment folder goes, so the next attachment can't be copied.
    try Data().write(to: store.directory.appending(path: id.uuidString))
    let draft = AttachmentDraft(kind: .text, name: "notes.txt", mediaType: "text/plain", data: Data("notes".utf8))
    controller.send("See my notes", attachments: [draft], model: .sonnet, to: id)
    controller.send("Second", model: .sonnet, to: id)
    try await Task.sleep(for: .milliseconds(50))
    // The CLI takes steered messages oldest first, so it must not get "Second" before them.
    #expect(client.steers.isEmpty)
    turn.yield(.finished(sessionID: "s1"))
    turn.finish()
    await eventually { client.requests.count == 1 && !controller.isStreaming(id) && controller.chat(id)?.messages.count == 5 }
    let chat = try #require(controller.chat(id))
    #expect(chat.messages.map(\.text) == ["First", "", "See my notes", "Second", ""])
    #expect(chat.messages.last?.error != nil)
}

@Test func aRefusedSteerRefusesTheOnesAfterItToo() async {
    let steering = Steering()
    steering.open { content in content != [.text("refused")] }
    let refused = steering.steer([.text("refused")])
    let later = steering.steer([.text("later")])
    #expect(await refused.value == false)
    #expect(await later.value == false)
}

@Test func claudeDoesNotTakeABackgroundTaskNotificationForASteer() {
    var parser = StreamParser()
    let lines = [
        #"{"type":"user","isReplay":true,"message":{"role":"user","content":[{"type":"text","text":"Start the server"}]}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"The server is up."}}}"#,
        #"{"type":"user","isReplay":true,"isSynthetic":true,"origin":{"kind":"task-notification"},"message":{"role":"user","content":"<task-notification>done</task-notification>"}}"#,
        #"{"type":"user","isReplay":true,"origin":{"kind":"task-notification"},"message":{"role":"user","content":"<task-notification>done</task-notification>"}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"text"}}}"#,
        #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"The tests pass."}}}"#,
        #"{"type":"user","isReplay":true,"isSynthetic":false,"message":{"role":"user","content":[{"type":"text","text":"And lint?"}]}}"#,
    ]
    let events = lines.flatMap { parser.consume($0) }
    #expect(events == [.text("The server is up."), .text("\n\n"), .text("The tests pass."), .steered])
}

@MainActor @Test func aReplyThatEndsBeforeAnyTextStillShowsItsSteps() async throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    let (client, turn) = client(acceptsSteering: true)
    let controller = ChatController(store: store, client: client)
    let id = controller.send("Weather in Lyon?", model: .sonnet, to: nil)
    controller.send("And Paris?", model: .sonnet, to: id)
    await eventually { client.steers.count == 1 }
    turn.yield(.tool(name: "WebSearch", detail: "Lyon weather"))
    turn.yield(.steered)
    turn.yield(.tool(name: "WebSearch", detail: "Paris weather"))
    turn.finish(throwing: ChatError.failed("Overloaded"))
    await controller.waitForReply(id)

    let replies = try #require(controller.chat(id)?.messages.filter { $0.role == .assistant })
    #expect(replies.count == 2)
    // Its duration is what the status row needs to list the searches.
    #expect(replies.allSatisfy { $0.text.isEmpty && $0.thinkingDuration != nil })
}

@Test func aSteerTakenBeforeItsDeliveryReturnsStillLetsTheTurnClose() async {
    let steering = Steering()
    let (taken, takenSignal) = AsyncStream<Void>.makeStream()
    steering.open { _ in
        // The CLI reports taking it before the request that sent it comes back.
        steering.noteTaken([.steered])
        takenSignal.yield()
        return true
    }
    let sent = steering.steer([.text("shorter")])
    for await _ in taken { break }
    #expect(await sent.value)
    #expect(await steering.close() == true)
}

@Test func aFailedReplyKeepsItsErrorWhenASteerRunsNext() {
    var turn = TurnState()
    _ = turn.append("Partial")
    turn.isFinished = true
    turn.errorMessage = "Overloaded"
    #expect(turn.steered() == [.failed("Overloaded"), .steered])
    #expect(turn.errorMessage == nil)
}

@Test func openCodeDoesNotWaitForSteersAfterItInterruptsTheReply() {
    var parser = OpenCodeStreamParser(sessionID: "ses")
    _ = parser.consume(["type": "session.execution.interrupted", "data": ["sessionID": "ses", "reason": "inactivity"]])
    #expect(parser.isFinished && parser.droppedSteers)
    var succeeded = OpenCodeStreamParser(sessionID: "ses")
    _ = succeeded.consume(["type": "session.execution.succeeded", "data": ["sessionID": "ses"]])
    #expect(!succeeded.droppedSteers)
}

@MainActor @Test func twoSteersTakenTogetherLeaveNoEmptyReplyBetweenThem() async throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    let (client, turn) = client(acceptsSteering: true)
    let controller = ChatController(store: store, client: client)
    let id = controller.send("Write a story", model: .sonnet, to: nil)
    turn.yield(.text("Once"))
    controller.send("Shorter", model: .sonnet, to: id)
    controller.send("In French", model: .sonnet, to: id)
    await eventually { client.steers.count == 2 }
    turn.yield(.steered)
    turn.yield(.steered)
    turn.yield(.text("Il était une fois"))
    turn.yield(.failed("Overloaded"))
    turn.yield(.finished(sessionID: "s1"))
    turn.finish()
    await controller.waitForReply(id)

    let chat = try #require(controller.chat(id))
    #expect(chat.messages.map(\.text) == ["Write a story", "Once", "Shorter", "In French", "Il était une fois"])
    #expect(chat.messages.last?.error == "Overloaded")
}

@MainActor @Test func aTurnsOwnPromptTakenWithASteerGetsOneReply() async throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    let (first, turn) = AsyncThrowingStream<ChatEvent, Error>.makeStream()
    let client = ScriptedClient(title: { question, _, _ in "Title for \(question)" }, acceptsSteering: true) { _ in first }
    let controller = ChatController(store: store, client: client)
    let id = controller.send("Name a dog", model: .sonnet, to: nil)
    controller.send("A small one", model: .sonnet, to: id)
    await eventually { client.steers.count == 1 }
    turn.yield(.steered)
    turn.yield(.text("Basenji"))
    turn.yield(.finished(sessionID: "s1"))
    turn.finish()
    await controller.waitForReply(id)
    await controller.waitForTitle(id)

    #expect(controller.chat(id)?.messages.map(\.text) == ["Name a dog", "A small one", "Basenji"])
    #expect(controller.chat(id)?.title == "Title for Name a dog")
}

@Test func claudeReportsEachSteeredTurnsOwnCost() {
    var parser = StreamParser()
    let result = { (cost: Double) in
        #"{"type":"result","subtype":"success","is_error":false,"result":"","session_id":"s","total_cost_usd":\#(cost),"usage":{"input_tokens":10,"output_tokens":5}}"#
    }
    let costs = [result(0.25), #"{"type":"user","isReplay":true,"message":{"role":"user","content":"a"}}"#,
                 #"{"type":"user","isReplay":true,"message":{"role":"user","content":"b"}}"#, result(0.75)]
        .flatMap { parser.consume($0) }
        .compactMap { if case .usage(let usage) = $0 { usage.cost } else { nil } }
    #expect(costs == [0.25, 0.5])
}
