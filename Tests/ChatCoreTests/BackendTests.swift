import Foundation
import Testing
@testable import ChatCore

/// One scripted client per backend, so a test sees which backend each request reached.
private func router() -> (BackendRouter, [Backend: ScriptedClient]) {
    let clients = Dictionary(uniqueKeysWithValues: Backend.allCases.map { backend in
        (backend, ScriptedClient(replying: "reply", session: "\(backend.rawValue)-session") { _, _, _ in
            "\(backend.rawValue) title"
        })
    })
    return (BackendRouter(clients: clients), clients)
}

@Test func legacyChatsLoadAsClaude() throws {
    let data = Data("""
        {"id":"\(UUID())","title":"Old","createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-02T00:00:00Z","model":"claude-opus-5-5","messages":[]}
        """.utf8)
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let chat = try decoder.decode(Chat.self, from: data)
    #expect(chat.model == .opus)
    #expect(chat.backend == .claude)
}

@Test func backendIsSavedWithTheChat() throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    for model in [ChatModel(backend: .opencode, id: "openai/gpt-5.5"),
                  ChatModel(backend: .antigravity, id: "gemini-4-neon")] {
        let chat = Chat(firstMessage: "Hi", model: model)
        try store.save(chat)
        let loaded = try #require(store.loadAll().first { $0.id == chat.id })
        #expect(loaded.model == model)
    }
}

@MainActor @Test func aChatNeverMovesToAnotherBackend() async throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    let (router, clients) = router()
    let controller = ChatController(store: store, client: router)
    let codex = ChatModel(backend: .codex, id: "gpt-5.5")
    let id = controller.send("First", model: codex, to: nil)
    await controller.waitForReply(id)
    await controller.waitForTitle(id)

    // A follow-up and a regenerate with a Claude model still go to Codex.
    controller.send("Follow-up", model: .opus, effort: .max, to: id)
    await controller.waitForReply(id)
    controller.regenerate(id, model: .sonnet, effort: .high)
    await controller.waitForReply(id)

    #expect(clients.mapValues(\.requests.count) == [.codex: 3, .claude: 0, .opencode: 0, .antigravity: 0])
    let chat = try #require(controller.chat(id))
    #expect(chat.model == codex)
    #expect(chat.effort == .automatic)
    #expect(chat.title == "codex title")
}

/// Agent mode runs on every backend: the chat's own, with its folder and permissions.
@MainActor @Test func agentChatsRunOnTheirOwnBackend() async throws {
    let store = ChatStore.temporary()
    defer { store.removeDirectory() }
    let (router, clients) = router()
    let controller = ChatController(store: store, client: router)
    let folder = FileManager.default.temporaryDirectory
    for backend in [Backend.codex, .opencode, .antigravity] {
        let modelID = switch backend {
        case .codex: "gpt-5.5"
        case .opencode: "openai/gpt-5.5"
        case .antigravity: "gemini-4-neon"
        case .claude: "claude-sonnet-5-5"
        }
        let model = ChatModel(backend: backend, id: modelID)
        let id = controller.send("Run the tests", model: model, agentDirectory: folder, agentPermissions: .bypass, to: nil)
        await controller.waitForReply(id)
        #expect(controller.chat(id)?.messages.last?.error == nil)
        let request = try #require(clients[backend]?.requests.last)
        #expect(request.agentDirectory == folder && request.permissions == .bypass)
    }
    #expect(clients[.claude]?.requests.isEmpty == true)
}

@Test func claudeModelsComeFromTheCLIsInitializeResponse() throws {
    // The shape Claude Code answers the stream-json `initialize` request with.
    let models: [[String: Any]] = [
        ["value": "default", "resolvedModel": "claude-opus-5-5", "displayName": "Default (recommended)",
         "description": "Use the default model (currently Opus 5.5) · $4/$20 per Mtok", "supportedEffortLevels": ["low", "high"]],
        ["value": "opus", "resolvedModel": "claude-opus-5-5", "displayName": "Opus",
         "description": "Opus 5.5 · Best for everyday, complex tasks · $4/$20 per Mtok",
         "supportedEffortLevels": ["low", "medium", "high", "xhigh", "max"]],
        ["value": "claude-fable-5-2", "resolvedModel": "claude-fable-5-2", "displayName": "Claude Fable 5.2",
         "description": "From gateway", "supportedEffortLevels": ["low", "ultra"]],
        ["value": "haiku", "displayName": "Haiku", "description": "Haiku 5.5 · Fastest for quick answers · $0.10/$0.50 per Mtok"],
    ]
    let response: [String: Any] = ["type": "control_response",
                                   "response": ["subtype": "success", "request_id": "models", "response": ["models": models]]]
    let line = String(decoding: try JSONSerialization.data(withJSONObject: response), as: UTF8.self)
    let options = try #require(ClaudeBackend.modelOptions(fromOutput: #"{"type":"system"}"# + "\n" + line + "\n"))
    // The default row repeats Opus; the pinned id is saved, not the alias.
    #expect(options.map(\.model.id) == ["claude-opus-5-5", "claude-fable-5-2", "haiku"])
    #expect(options.allSatisfy { $0.model.backend == .claude })
    // Name and detail come from the description; the price is left out.
    #expect(options[0].name == "Opus 5.5" && options[0].detail == "Best for everyday, complex tasks")
    #expect(options[0].efforts == [.automatic, .low, .medium, .high, .xhigh, .max])
    // A gateway's row has no such description: it's named like the others, with no detail.
    #expect(options[1].name == "Fable 5.2" && options[1].detail.isEmpty)
    #expect(options[1].efforts == [.automatic, .low])
    #expect(options[2].name == "Haiku 5.5" && options[2].efforts == [.automatic])
    #expect(ClaudeBackend.modelOptions(fromOutput: #"{"type":"result"}"#) == nil)
}

@Test func aModelTheCLINoLongerListsGetsANameFromItsID() {
    #expect(ChatModel.sonnet.fallbackName == "Sonnet 5.5")
    #expect(ChatModel(backend: .claude, id: "claude-sonnet-4-5-20250929").fallbackName == "Sonnet 4.5")
    #expect(ChatModel(backend: .claude, id: "claude-sonnet-5").fallbackName == "Sonnet 5")
    #expect(ChatModel(backend: .codex, id: "gpt-5.5").fallbackName == "GPT-5.5")
    #expect(ChatModel(backend: .opencode, id: "openai/gpt-5.5-mini").fallbackName == "GPT-5.5-mini")
    #expect(ChatModel(backend: .opencode, id: "zai/glm-5.3").fallbackName == "glm-5.3")
}

@Test func modelIconDetectsProviderAndVariantAcrossBackends() {
    // Anthropic / Claude — identical across Claude Code, OpenCode, Antigravity, Copilot
    #expect(ModelIcon.icon(for: "claude-opus-5-5") == ModelIcon(provider: .anthropic, variant: .pro))
    #expect(ModelIcon.icon(for: "claude-haiku-5-5") == ModelIcon(provider: .anthropic, variant: .fast))
    #expect(ModelIcon.icon(for: "anthropic/claude-sonnet-5-5") == ModelIcon(provider: .anthropic, variant: .standard))
    #expect(ModelIcon.icon(for: "claude-fable-5-2") == ModelIcon(provider: .anthropic, variant: .creative))
    #expect(ModelIcon.icon(for: "haiku") == ModelIcon(provider: .anthropic, variant: .fast))
    #expect(ModelIcon.icon(for: "github-copilot/claude-opus-5-5") == ModelIcon.icon(for: "claude-opus-5-5"))
    #expect(ModelIcon.icon(for: "anthropic/claude-opus-5-5") == ModelIcon.icon(for: "claude-opus-5-5"))

    // OpenAI — standard, mini/nano, pro, reasoning (o-series), codex
    #expect(ModelIcon.icon(for: "gpt-6-sol") == ModelIcon(provider: .openAI, variant: .standard))
    #expect(ModelIcon.icon(for: "openai/gpt-5.5") == ModelIcon(provider: .openAI, variant: .standard))
    #expect(ModelIcon.icon(for: "gpt-5.5-mini") == ModelIcon(provider: .openAI, variant: .fast))
    #expect(ModelIcon.icon(for: "gpt-5.5-nano") == ModelIcon(provider: .openAI, variant: .fast))
    #expect(ModelIcon.icon(for: "gpt-5.5-pro") == ModelIcon(provider: .openAI, variant: .pro))
    #expect(ModelIcon.icon(for: "gpt-6-astra") == ModelIcon(provider: .openAI, variant: .pro))
    #expect(ModelIcon.icon(for: "gpt-6-luna") == ModelIcon(provider: .openAI, variant: .fast))
    #expect(ModelIcon.icon(for: "openai/o3") == ModelIcon(provider: .openAI, variant: .reasoning))
    #expect(ModelIcon.icon(for: "openai/o4-mini") == ModelIcon(provider: .openAI, variant: .fast))
    #expect(ModelIcon.icon(for: "gpt-5.3-codex") == ModelIcon(provider: .openAI, variant: .coding))
    #expect(ModelIcon.icon(for: "gpt-5.5-codex-mini") == ModelIcon(provider: .openAI, variant: .coding))

    // Google Gemini — Gemini 4 family, orchestrator, flash, pro
    #expect(ModelIcon.icon(for: "gemini-4-neon") == ModelIcon(provider: .googleGemini, variant: .neon))
    #expect(ModelIcon.icon(for: "gemini-4-carbon") == ModelIcon(provider: .googleGemini, variant: .carbon))
    #expect(ModelIcon.icon(for: "gemini-4-hydrogen") == ModelIcon(provider: .googleGemini, variant: .hydrogen))
    #expect(ModelIcon.icon(for: "gemini-pro-orchestrator") == ModelIcon(provider: .googleGemini, variant: .orchestrator))
    #expect(ModelIcon.icon(for: "gemini-pro-orchestrator-neon") == ModelIcon(provider: .googleGemini, variant: .orchestrator))
    #expect(ModelIcon.icon(for: "gemini-pro-orchestrator-argon") == ModelIcon(provider: .googleGemini, variant: .orchestrator))
    #expect(ModelIcon.icon(for: "gemini-3.8-flash") == ModelIcon(provider: .googleGemini, variant: .fast))
    #expect(ModelIcon.icon(for: "google/gemini-2.5-pro") == ModelIcon(provider: .googleGemini, variant: .pro))

    // Z.ai / GLM — provider prefix never leaks into variant (`zai-coding-plan/` is not `.coding`)
    #expect(ModelIcon.icon(for: "zai-coding-plan/glm-5.3") == ModelIcon(provider: .zai, variant: .standard))
    #expect(ModelIcon.icon(for: "zai/glm-4.5-flash") == ModelIcon(provider: .zai, variant: .fast))
    #expect(ModelIcon.icon(for: "zai/glm-4.5-pro") == ModelIcon(provider: .zai, variant: .pro))

    // Provider-prefix fallback and unknown fallback
    #expect(ModelIcon.icon(for: "openrouter/z-ai/custom") == ModelIcon(provider: .zai, variant: .standard))
    #expect(ModelIcon.icon(for: "acme/mystery-1") == ModelIcon(provider: .other, variant: .standard))
    #expect(ModelIcon.icon(for: "acme/my-pro-model") == ModelIcon(provider: .other, variant: .standard))

    // ModelOption and ChatModel expose the same icon
    let option = ModelOption(model: ChatModel(backend: .antigravity, id: "gemini-4-neon"), name: "Gemini 4 Neon")
    #expect(option.icon == ModelIcon(provider: .googleGemini, variant: .neon))
    #expect(option.model.icon == option.icon)
}

@Test func thePickerOffersOnlyTheNewestClaudeAndOpenAIModelOfEachFamily() {
    func options(_ backend: Backend, _ ids: [String]) -> [ModelOption] {
        ids.map { ModelOption(model: ChatModel(backend: backend, id: $0), name: $0) }
    }
    let claude = options(.claude, ["claude-opus-5-5", "claude-fable-5-2", "claude-sonnet-5-5", "claude-haiku-5-5",
                                   "claude-sonnet-5", "claude-opus-4-5-20251101"])
    #expect(ModelFamily.latest(claude).map(\.model.id)
            == ["claude-opus-5-5", "claude-fable-5-2", "claude-sonnet-5-5", "claude-haiku-5-5"])
    // A chat on an older model still finds it.
    let sonnet5 = ChatModel(backend: .claude, id: "claude-sonnet-5")
    #expect(ModelFamily.latest(claude, keeping: sonnet5).map(\.model.id).contains("claude-sonnet-5"))

    let codex = options(.codex, ["gpt-6-astra", "gpt-6-sol", "gpt-6-luna", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-5.6-luna"])
    // Terra has no newer version, so it stays.
    #expect(ModelFamily.latest(codex).map(\.model.id) == ["gpt-6-astra", "gpt-6-sol", "gpt-6-luna", "gpt-5.6-terra"])

    let openCode = options(.opencode, ["openai/gpt-5.5", "openai/gpt-5", "openai/gpt-5.5-mini", "openai/o3", "openai/o4-mini",
                                       "openai/o3-mini", "zai-coding-plan/glm-5.3", "zai-coding-plan/glm-5.2"])
    // Other providers aren't filtered.
    #expect(ModelFamily.latest(openCode).map(\.model.id)
            == ["openai/gpt-5.5", "openai/gpt-5.5-mini", "openai/o3", "openai/o4-mini",
                "zai-coding-plan/glm-5.3", "zai-coding-plan/glm-5.2"])
}
