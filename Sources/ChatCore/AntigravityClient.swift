import Foundation

/// How an ordinary Antigravity chat is kept to web search. `agy acp` has no tool-allowlist
/// or system-prompt flag, so Reglance writes a workspace custom agent (`.agents/agents/reglance.md`)
/// in `AntigravityWorkdir` with `excludeDefaultComponents: true`, empty MCP/skills lists,
/// only the web tools enabled, and Reglance's system prompt as the body, then launches
/// `agy acp --agent reglance`.
///
/// Note: global hooks in `~/.gemini/config/hooks.json` can't be disabled by a workspace
/// custom agent. Anything besides `allowedTools` that still appears in a `tool_call` ends
/// the turn with a violation, and every permission request is refused.
enum AntigravityLockdown {
    static let chatAgentName = "reglance"
    static let titleAgentName = "reglance-title"

    /// Tools an ordinary chat may invoke. `manage_task` is declared by the CLI even with
    /// `excludeDefaultComponents: true`; anything else means the lockdown didn't hold.
    static let allowedTools: Set<String> = ["search_web", "read_url_content", "manage_task"]

    /// Workspace agent markdown for an ordinary chat. Pure, so tests cover it.
    static func chatAgentContent(systemPrompt: String) -> String {
        """
        ---
        name: \(chatAgentName)
        description: ReGlance chat, limited to web search.
        tools:
          - search_web
          - read_url_content
        mainAgent: true
        subagent: false
        excludeDefaultComponents: true
        mcpServers: []
        skills: []
        ---
        \(systemPrompt)
        """
    }

    /// Workspace agent markdown for generating a short chat title, with no tools.
    static func titleAgentContent(systemPrompt: String = SystemPrompt.titleInstructions) -> String {
        """
        ---
        name: \(titleAgentName)
        description: ReGlance chat title generator.
        tools: []
        mainAgent: true
        subagent: false
        excludeDefaultComponents: true
        mcpServers: []
        skills: []
        ---
        \(systemPrompt)
        """
    }

    /// Writes `<workingDirectory>/.agents/agents/<name>.md` atomically.
    static func writeAgent(named name: String, content: String, in workingDirectory: URL) throws {
        let agentsDirectory = workingDirectory
            .appending(path: ".agents", directoryHint: .isDirectory)
            .appending(path: "agents", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: agentsDirectory, withIntermediateDirectories: true)
        let fileURL = agentsDirectory.appending(path: "\(name).md")
        try Data(content.utf8).write(to: fileURL, options: .atomic)
    }
}

/// The `agy` CLI as a streaming chat, through `agy acp` (Agent Client Protocol,
/// newline-delimited JSON-RPC 2.0 over stdio), one process per turn.
///
/// An ordinary chat runs in `AntigravityWorkdir` with `--agent reglance` (`AntigravityLockdown`).
/// An agent chat runs the person's own Antigravity environment in the chosen folder, appending
/// Reglance's widget instructions via `_meta.antigravity.systemPrompt.append`.
///
/// Steering isn't supported in this version: `agy acp` resolves a mid-turn prompt before the
/// previous reply ends, so the split point can't be found. `steering` is left unopened and
/// messages sent while streaming wait for the next turn.
public struct AntigravityClient: ChatStreamingClient {
    public let workingDirectory: URL
    /// The person's preferences from Settings, read for every message.
    public let preferences: @Sendable () -> String

    public init(workingDirectory: URL = AppPaths.workdir(for: .antigravity),
                preferences: @escaping @Sendable () -> String = {
                    UserDefaults.standard.string(forKey: SystemPrompt.preferencesKey) ?? ""
                }) {
        self.workingDirectory = workingDirectory
        self.preferences = preferences
    }

    static var initializeParams: [String: Any] {
        [
            "protocolVersion": 1,
            "clientCapabilities": [String: Any](),
        ]
    }

    static func arguments(agent: AgentPermissions?) -> [String] {
        switch agent {
        case nil: ["acp", "--agent", AntigravityLockdown.chatAgentName]
        case .auto: ["acp"]
        case .bypass: ["acp", "--dangerously-skip-permissions"]
        }
    }

    static func sessionParams(cwd: URL, resume sessionID: String?, systemPromptAppend: String?) -> [String: Any] {
        var params: [String: Any] = [
            "cwd": cwd.path,
            "mcpServers": [Any](),
        ]
        if let sessionID { params["sessionId"] = sessionID }
        if let systemPromptAppend, !systemPromptAppend.isEmpty {
            params["_meta"] = ["antigravity": ["systemPrompt": ["append": systemPromptAppend]]]
        }
        return params
    }

    static func containsPDF(_ content: [ContentBlock]) -> Bool {
        content.contains { if case .document = $0 { true } else { false } }
    }

    /// `session/prompt` content blocks: text and inline base64 images.
    static func promptBlocks(_ content: [ContentBlock]) -> [[String: Any]] {
        content.compactMap { block in
            switch block {
            case .text(let text):
                ["type": "text", "text": text]
            case .image(let mediaType, let data):
                ["type": "image", "mimeType": mediaType, "data": data.base64EncodedString()]
            case .document:
                nil
            }
        }
    }

    /// Refusal payload for `session/request_permission`: picks a reject option if offered,
    /// falling back to `cancelled` so a turn never hangs waiting for interactive approval.
    static func permissionRefusal(for params: [String: Any]) -> [String: Any] {
        let options = params["options"] as? [[String: Any]] ?? []
        let reject = options.first { $0["kind"] as? String == "reject_once" }
            ?? options.first { ($0["kind"] as? String)?.hasPrefix("reject") == true }
        if let optionID = reject?["optionId"] as? String {
            return ["outcome": ["outcome": "selected", "optionId": optionID]]
        }
        return ["outcome": ["outcome": "cancelled"]]
    }

    /// Builds the JSON-RPC reply to a server request, echoing `id` with its original type.
    static func serverRequestReply(for request: [String: Any]) -> [String: Any]? {
        guard let id = request["id"] else { return nil }
        let method = request["method"] as? String ?? ""
        if method == "session/request_permission" {
            let params = request["params"] as? [String: Any] ?? [:]
            return ["jsonrpc": "2.0", "id": id, "result": permissionRefusal(for: params)]
        }
        return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "ReGlance doesn't handle \(method)."]]
    }

    public func send(_ content: [ContentBlock], model: ChatModel, effort: Effort = .automatic, resume sessionID: String?,
                     agentDirectory: URL? = nil, permissions: AgentPermissions = .auto,
                     steering: Steering = Steering()) -> AsyncThrowingStream<ChatEvent, Error> {
        .turn { continuation in
            try await run(content: content, model: model, effort: effort, resume: sessionID,
                          agent: agentDirectory.map { ($0, permissions) }, continuation: continuation)
        }
    }

    private func run(content: [ContentBlock], model: ChatModel, effort: Effort, resume sessionID: String?,
                     agent: (folder: URL, permissions: AgentPermissions)?,
                     continuation: AsyncThrowingStream<ChatEvent, Error>.Continuation) async throws {
        guard let executable = AntigravityBackend.executableURL() else { throw ChatError.cliNotFound(.antigravity) }
        if Self.containsPDF(content) {
            throw ChatError.failed("Antigravity chats can't read PDFs. Remove the PDF, or ask in a Claude chat.")
        }
        let directory: URL
        if let agent {
            directory = try AgentFolder.require(agent.folder)
        } else {
            directory = workingDirectory
            let prompt = SystemPrompt.make(preferences: preferences(), assistant: "Antigravity")
            try AntigravityLockdown.writeAgent(named: AntigravityLockdown.chatAgentName,
                                               content: AntigravityLockdown.chatAgentContent(systemPrompt: prompt),
                                               in: directory)
        }
        let rpc = try RPCProcess(name: "Antigravity", executable: executable, workingDirectory: directory,
                                 arguments: Self.arguments(agent: agent?.permissions))
        defer { rpc.terminate() }
        let turn = TurnHandle(rpc: rpc)

        try await withTaskCancellationHandler {
            try await rpc.request("initialize", params: Self.initializeParams)
            let append = agent == nil ? nil : SystemPrompt.agentAppendix(preferences: preferences())
            let method = sessionID == nil ? "session/new" : "session/fork"
            let session = try await rpc.request(method, params: Self.sessionParams(cwd: directory, resume: sessionID,
                                                                                   systemPromptAppend: append))
            guard let newSessionID = session["sessionId"] as? String else {
                throw ChatError.failed("Antigravity didn't start a conversation.")
            }
            turn.set(sessionID: newSessionID)
            continuation.yield(.session(id: newSessionID))

            try await rpc.request("session/set_config_option", params: [
                "sessionId": newSessionID, "configId": "model", "value": model.id,
            ])
            if effort != .automatic {
                try await rpc.request("session/set_config_option", params: [
                    "sessionId": newSessionID, "configId": "thought_level", "value": effort.rawValue,
                ])
            }
            if agent?.permissions == .auto {
                try await rpc.request("session/set_mode", params: ["sessionId": newSessionID, "modeId": "auto"])
            }

            let promptID = rpc.post("session/prompt", params: [
                "sessionId": newSessionID,
                "prompt": Self.promptBlocks(content),
            ])
            var parser = AntigravityStreamParser(isAgent: agent != nil)
            for await message in rpc.notifications {
                let object = message.value
                if RPCProcess.isServerRequest(object) {
                    if let reply = Self.serverRequestReply(for: object) { rpc.send(reply) }
                    continue
                }
                if object["method"] == nil, RPCProcess.rpcID(object) == promptID {
                    let events = parser.consumePromptResponse(object, sessionID: newSessionID)
                    try parser.turn.deliver(events, to: continuation)
                    break
                }
                let events = parser.consume(object)
                try parser.turn.deliver(events, to: continuation)
            }
            try parser.turn.finish(orElse: rpc.exitMessage)
        } onCancel: {
            turn.cancel()
        }
    }

    /// Sends `session/cancel` before ending the process when a turn is cancelled.
    private final class TurnHandle: @unchecked Sendable {
        private let rpc: RPCProcess
        private let lock = NSLock()
        private var sessionID: String?

        init(rpc: RPCProcess) { self.rpc = rpc }

        func set(sessionID: String) {
            lock.withLock { self.sessionID = sessionID }
        }

        func cancel() {
            if let sessionID = lock.withLock({ sessionID }) {
                rpc.notify("session/cancel", params: ["sessionId": sessionID])
            }
            rpc.terminate()
        }
    }

    /// A short title on the chat's own model: a tool-less workspace agent and low thought level.
    public func title(question: String, answer: String, model: ChatModel) async -> String? {
        guard let executable = AntigravityBackend.executableURL() else { return nil }
        let prompt = ChatTitle.prompt(question: question, answer: answer)
        let workingDirectory = workingDirectory
        return await Task.detached {
            do {
                try AntigravityLockdown.writeAgent(named: AntigravityLockdown.titleAgentName,
                                                   content: AntigravityLockdown.titleAgentContent(),
                                                   in: workingDirectory)
            } catch {
                return nil
            }
            guard let rpc = try? RPCProcess(name: "Antigravity", executable: executable,
                                            workingDirectory: workingDirectory,
                                            arguments: ["acp", "--agent", AntigravityLockdown.titleAgentName]) else {
                return nil
            }
            defer { rpc.terminate() }
            do {
                try await rpc.request("initialize", params: Self.initializeParams)
                let session = try await rpc.request("session/new", params: Self.sessionParams(cwd: workingDirectory,
                                                                                              resume: nil,
                                                                                              systemPromptAppend: nil))
                guard let sessionID = session["sessionId"] as? String else { return nil }
                try await rpc.request("session/set_config_option", params: [
                    "sessionId": sessionID, "configId": "model", "value": model.id,
                ])
                _ = try? await rpc.request("session/set_config_option", params: [
                    "sessionId": sessionID, "configId": "thought_level", "value": "low",
                ])
                let promptID = rpc.post("session/prompt", params: [
                    "sessionId": sessionID,
                    "prompt": [["type": "text", "text": prompt]],
                ])
                var parser = AntigravityStreamParser()
                for await message in rpc.notifications {
                    let object = message.value
                    if RPCProcess.isServerRequest(object) {
                        if let reply = Self.serverRequestReply(for: object) { rpc.send(reply) }
                        continue
                    }
                    if object["method"] == nil, RPCProcess.rpcID(object) == promptID {
                        _ = parser.consumePromptResponse(object, sessionID: sessionID)
                        break
                    }
                    _ = parser.consume(object)
                    if parser.violation != nil { break }
                }
                guard parser.isFinished, parser.errorMessage == nil, parser.violation == nil else { return nil }
                return ChatTitle.clean(parser.text)
            } catch {
                return nil
            }
        }.value
    }
}

/// Turns `agy acp` `session/update` notifications and the `session/prompt` response into
/// `ChatEvent`s. In an ordinary chat anything outside `AntigravityLockdown.allowedTools`
/// stops the reply; in an agent chat every tool call shows as a step.
struct AntigravityStreamParser {
    let isAgent: Bool
    private(set) var turn = TurnState()
    var text: String { turn.text }
    var isFinished: Bool { turn.isFinished }
    var errorMessage: String? { turn.errorMessage }
    /// Set when Antigravity starts something an ordinary chat must not do; the turn then stops.
    var violation: String? { turn.violation }
    private var lastMessageID: String?

    init(isAgent: Bool = false) { self.isAgent = isAgent }

    mutating func consume(_ notification: [String: Any]) -> [ChatEvent] {
        guard notification["method"] as? String == "session/update",
              let params = notification["params"] as? [String: Any],
              let update = params["update"] as? [String: Any],
              let kind = update["sessionUpdate"] as? String else { return [] }

        switch kind {
        case "agent_message_chunk":
            guard let content = update["content"] as? [String: Any],
                  content["type"] as? String == "text",
                  let chunk = content["text"] as? String, !chunk.isEmpty else { return [] }
            var events: [ChatEvent] = []
            let messageID = update["messageId"] as? String
            if let messageID, let lastMessageID, messageID != lastMessageID {
                events += turn.startParagraph()
            }
            if let messageID { lastMessageID = messageID }
            events += turn.append(chunk)
            return events

        case "agent_thought_chunk":
            guard let content = update["content"] as? [String: Any],
                  content["type"] as? String == "text",
                  let chunk = content["text"] as? String, !chunk.isEmpty else { return [] }
            return [.thinking(chunk)]

        case "tool_call":
            return toolCall(update)

        case "usage_update":
            guard let meta = update["_meta"] as? [String: Any],
                  let antigravity = meta["antigravity"] as? [String: Any],
                  let turnUsage = antigravity["turnUsage"] as? [String: Any] else { return [] }
            let inputTokens = Int(json: turnUsage["inputTokens"]) ?? 0
            let cachedRead = Int(json: turnUsage["cachedReadTokens"]) ?? 0
            let outputTokens = Int(json: turnUsage["outputTokens"]) ?? 0
            let usage = TokenUsage(
                input: inputTokens + cachedRead,
                cachedInput: cachedRead,
                output: outputTokens,
                context: Int(json: update["used"]),
                contextWindow: Int(json: update["size"])
            )
            return [.usage(usage)]

        default:
            return []
        }
    }

    mutating func consumePromptResponse(_ response: [String: Any], sessionID: String) -> [ChatEvent] {
        turn.isFinished = true
        if let error = response["error"] as? [String: Any] {
            turn.errorMessage = error["message"] as? String ?? "Antigravity couldn't answer."
            return []
        }
        let result = response["result"] as? [String: Any] ?? [:]
        switch result["stopReason"] as? String {
        case "cancelled":
            turn.errorMessage = "Stopped"
            return []
        default:
            guard turn.errorMessage == nil else { return [] }
            return [.finished(sessionID: sessionID)]
        }
    }

    private mutating func toolCall(_ update: [String: Any]) -> [ChatEvent] {
        let name = update["name"] as? String ?? ""
        guard isAgent || AntigravityLockdown.allowedTools.contains(name) else {
            turn.violation = "Antigravity tried to use a tool (\(name.isEmpty ? "unknown" : name)) that Reglance chats don't allow, so the reply was stopped."
            return []
        }
        if !isAgent && name == "manage_task" { return [] }
        let args = update["args"] as? [String: Any] ?? [:]
        let rawInput = update["rawInput"] as? [String: Any] ?? [:]
        let title = update["title"] as? String ?? ""
        return [Self.toolStep(name: name, args: args, rawInput: rawInput, title: title)]
    }

    /// Maps Antigravity's tool names to Claude Code-style names so steps read the same
    /// across backends.
    static func toolStep(name: String, args: [String: Any], rawInput: [String: Any] = [:], title: String = "") -> ChatEvent {
        func value(_ keys: [String]) -> String {
            for source in [args, rawInput] {
                for key in keys {
                    if let string = source[key] as? String, !string.isEmpty { return string }
                }
            }
            return ""
        }
        func firstLine(_ text: String) -> String {
            text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        }
        func firstSentence(_ text: String) -> String {
            let line = text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .first { !$0.isEmpty } ?? ""
            guard !line.isEmpty else { return "" }
            var index = line.startIndex
            while index < line.endIndex {
                let char = line[index]
                if char == "." || char == "!" || char == "?" {
                    let next = line.index(after: index)
                    if next == line.endIndex || line[next].isWhitespace {
                        return String(line[...index])
                    }
                }
                index = line.index(after: index)
            }
            return line
        }
        switch name {
        case "search_web":
            return .tool(name: "WebSearch", detail: value(["query", "Query"]))
        case "read_url_content":
            return .tool(name: "WebFetch", detail: value(["url", "Url", "URL"]))
        case "run_command":
            return .tool(name: "Bash", detail: firstLine(value(["CommandLine", "commandLine", "command"])))
        case "read_file", "view_file":
            return .tool(name: "Read", detail: value(["Path", "AbsolutePath", "path", "TargetFile"]))
        case "write_to_file", "write_file", "edit_file", "replace_file_content", "multi_replace_file_content":
            return .tool(name: "Edit", detail: value(["TargetFile", "Path", "AbsolutePath", "path"]))
        case "invoke_subagent":
            let typeName = value(["TypeName", "typeName"])
            let role = value(["Role", "role"])
            let prompt = value(["Prompt", "prompt"])
            if typeName.lowercased() == "image-generator" || role.localizedCaseInsensitiveContains("image") {
                let description = firstSentence(prompt)
                let fallback = role.localizedCaseInsensitiveContains("edit") ? "Editing image" : "Generating image"
                return .tool(name: "Image", detail: description.isEmpty ? fallback : description)
            }
            return .tool(name: "Agent", detail: firstLine(role.isEmpty ? prompt : role))
        default:
            let detail = firstLine(value([
                "Query", "query", "Pattern", "pattern", "Path", "DirectoryPath", "SearchPath",
                "SearchDirectory", "TargetFile", "Url", "url", "URL", "Role", "Prompt", "prompt",
                "Action", "action", "CommandLine", "command",
            ]))
            let fallback = detail.isEmpty && title != name ? firstLine(title) : detail
            return .tool(name: name.isEmpty ? "Tool" : name, detail: fallback)
        }
    }
}
