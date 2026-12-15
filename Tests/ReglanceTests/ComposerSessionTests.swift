import AppKit
import ChatCore
import Testing
@testable import Reglance

@MainActor
@Suite(.headlessWindows)
struct ComposerSessionTests {
    /// An agent chat, finished, so the composer can leave it.
    private func agentChat(in chats: ChatController) async -> UUID {
        let id = chats.send("List the files", model: .sonnet, agentDirectory: testDirectory("agent"), to: nil)
        await chats.waitForReply(id)
        return id
    }

    @Test func turningAgentModeOffInTheChatsWindowKeepsTheDraft() async throws {
        let chats = makeChats(client: DemoClient(wordDelay: .zero))
        let window = MainWindowModel(chats: chats)
        let agent = await agentChat(in: chats)
        window.selection = agent
        let composer = window.composer
        composer.text = "half-written"
        let tray = composer.attachments

        composer.toggleAgentMode()

        #expect(window.selection == nil, "Leaving an agent chat starts a new chat")
        #expect(composer.agentDirectory == nil)
        #expect(composer.text == "half-written")
        #expect(composer.attachments === tray)
    }

    @Test func openingAnotherChatDropsTheDraftAndFollowsItsModel() async throws {
        let chats = makeChats(client: DemoClient(wordDelay: .zero))
        let composer = makeComposer(chats: chats)
        let first = chats.send("Hi", model: .opus, effort: .high, to: nil)
        await chats.waitForReply(first)
        composer.model = .haiku
        composer.text = "draft"
        let tray = composer.attachments

        composer.open(first)

        #expect(composer.text.isEmpty)
        #expect(composer.attachments !== tray, "A late attachment must land in the old tray")
        #expect(composer.model == .opus && composer.effort == .high)
        // Opening a chat isn't a choice: new chats still start on the last chosen model.
        composer.open(nil)
        #expect(composer.model == .haiku)
    }

    @Test func aNewChatClearsEverythingAndRefocuses() {
        let composer = makeComposer()
        composer.chatID = UUID()
        composer.agentDirectory = testDirectory()
        composer.text = "draft"
        composer.pickerIsPresented = true
        let focus = composer.focusToken

        composer.startNewChat()

        #expect(composer.chatID == nil && composer.agentDirectory == nil && composer.text.isEmpty)
        #expect(!composer.pickerIsPresented)
        #expect(composer.focusToken == focus + 1)
    }

    @Test func sendingStartsAChatAndClearsTheText() async {
        let chats = makeChats(client: DemoClient(wordDelay: .zero))
        let composer = makeComposer(chats: chats)
        composer.text = "Hello"
        composer.send()
        #expect(composer.text.isEmpty)
        guard let id = composer.chatID else { Issue.record("Sending should start a chat"); return }
        await chats.waitForReply(id)
        #expect(chats.chat(id)?.messages.first?.text == "Hello")
    }

    @Test func sendingWhileTheChatRepliesSteersTheReply() async {
        let (stream, turn) = AsyncThrowingStream<ChatEvent, Error>.makeStream()
        let client = ScriptedClient(stream: stream, acceptsSteering: true)
        let chats = makeChats(client: client)
        let composer = makeComposer(chats: chats)
        composer.text = "Plan a trip"
        composer.send()
        #expect(composer.isStreaming)

        composer.text = "Make it a weekend"
        composer.send()
        #expect(composer.text.isEmpty)
        for _ in 0..<200 where client.steers.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
        #expect(client.steers == ["Make it a weekend"])
        #expect(client.requests.count == 1)
        turn.finish()
    }

    /// Agent mode runs on every backend, so turning it on keeps the model the person chose.
    @Test func aNewAgentChatKeepsTheChosenModel() async throws {
        let chats = makeChats(client: DemoClient(wordDelay: .zero))
        let composer = makeComposer(chats: chats)
        let codex = ChatModel(backend: .codex, id: "gpt-5.5")
        composer.model = codex
        composer.agentDirectory = testDirectory("agent")
        composer.applyModelLock()
        #expect(composer.model == codex)
        #expect(composer.lockedBackend == nil)

        composer.text = "List the files"
        composer.send()
        let chat = try #require(composer.chat)
        #expect(chat.model == codex && chat.isAgent)
        await chats.waitForReply(chat.id)
    }

    /// An open chat never moves to another provider, and putting its model back isn't
    /// recorded as the person's choice for the next new chat.
    @Test func anOpenChatKeepsItsBackendWithoutChangingTheLastChoice() async throws {
        let defaults = testDefaults()
        let chats = makeChats(client: DemoClient(wordDelay: .zero))
        let codex = ChatModel(backend: .codex, id: "gpt-5.5")
        let id = chats.send("Hi", model: codex, to: nil)
        await chats.waitForReply(id)
        let composer = ComposerSession(chats: chats, lastChoice: LastModelChoice(defaults: defaults))
        composer.model = .opus
        composer.open(id)
        #expect(composer.lockedBackend == .codex)
        composer.model = .sonnet // as if picked before the picker narrowed to Codex
        composer.applyModelLock()
        #expect(composer.model == codex)
        #expect(LastModelChoice(defaults: defaults).model == .sonnet)
    }

    @Test func aNewChatAfterAnAgentChatStartsOnTheLatestChoice() async {
        let defaults = testDefaults()
        let chats = makeChats(client: DemoClient(wordDelay: .zero))
        let composer = ComposerSession(chats: chats, lastChoice: LastModelChoice(defaults: defaults))
        composer.model = ChatModel(backend: .codex, id: "gpt-5.5")
        composer.agentDirectory = testDirectory("agent")
        composer.text = "List the files"
        composer.send()
        if let id = composer.chatID { await chats.waitForReply(id) }
        // Chosen in the chats window afterwards.
        LastModelChoice(defaults: defaults).model = .opus
        LastModelChoice(defaults: defaults).effort = .high

        composer.open(nil)
        composer.applyModelLock() // what the bar does when the locked backend changes
        #expect(composer.model == .opus && composer.effort == .high)
    }
}
