import Foundation

/// How an ordinary Codex chat is kept to web search. Codex reads the person's own
/// `~/.codex` (that's where its sign-in lives, and Reglance never copies credentials), so
/// everything there that could act on the Mac is switched off at launch, and anything that
/// still slips through ends the turn (`CodexClient.allowedItemTypes`).
enum CodexLockdown {
    /// Features that add tools beyond web search or run code: the shell and hooks, apps,
    /// plugins and skills (MCP), sub-agents and goals, image tools, sleep, the browser and
    /// computer use, and memories. Codex turns most of them on by default. `unified_exec`
    /// isn't listed: Codex ignores disabling it, and with `shell_tool` off no exec tool exists.
    static let disabledFeatures = [
        "shell_tool", "hooks", "apps", "plugins", "skill_search", "tool_suggest",
        "multi_agent", "goals", "image_generation", "view_image", "sleep_tool",
        "browser_use", "browser_use_external", "in_app_browser", "computer_use", "memories",
    ]

    /// `codex app-server` arguments: each MCP server from the config disabled by name
    /// (an empty `mcp_servers` table doesn't replace the configured ones), the features
    /// above off, and web search on.
    static func arguments(config: String) -> [String] {
        var arguments = ["app-server"]
        for name in mcpServerNames(in: config) {
            arguments += ["-c", "mcp_servers.\(name).enabled=false"]
        }
        for feature in disabledFeatures { arguments += ["--disable", feature] }
        arguments += ["-c", "tools.web_search=true"]
        return arguments
    }

    /// Server names, however the config writes them: `[mcp_servers.<name>]` headers (and
    /// sub-tables like `[mcp_servers.<name>.env]`), keys in an `[mcp_servers]` table, and
    /// `mcp_servers.<name>.…` keys before any table. Quoted names get double quotes so `-c`
    /// parses them.
    static func mcpServerNames(in config: String) -> [String] {
        let header = /^\s*\[\s*mcp_servers\s*\.\s*("[^"]+"|'[^']+'|[A-Za-z0-9_-]+)/
        let serversTable = /^\s*\[\s*mcp_servers\s*\]/
        let rootKey = /^\s*mcp_servers\s*\.\s*("[^"]+"|'[^']+'|[A-Za-z0-9_-]+)\s*[.=]/
        // A value continuing on later lines ("--flag",) has no `=` or `.` after its string.
        let tableKey = /^\s*("[^"]+"|'[^']+'|[A-Za-z0-9_-]+)\s*[.=]/
        enum Table { case root, servers, other }
        var table = Table.root
        var names: [String] = []
        for line in config.split(whereSeparator: \.isNewline).map(String.init) {
            var name: Substring?
            if let match = line.firstMatch(of: header) {
                table = .other
                name = match.output.1
            } else if line.firstMatch(of: serversTable) != nil {
                table = .servers
            } else if line.trimmingCharacters(in: .whitespaces).hasPrefix("[") {
                table = .other
            } else if table == .root, let match = line.firstMatch(of: rootKey) {
                name = match.output.1
            } else if table == .servers, let match = line.firstMatch(of: tableKey) {
                name = match.output.1
            }
            guard var name else { continue }
            if name.hasPrefix("'") { name = "\"" + name.dropFirst().dropLast() + "\"" }
            if !names.contains(String(name)) { names.append(String(name)) }
        }
        return names
    }

    /// The person's Codex config, in `CODEX_HOME` when it's set, like the CLI.
    static func configURL(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        let home = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex", directoryHint: .isDirectory)
        return home.appending(path: "config.toml")
    }

    static func currentArguments() -> [String] {
        arguments(config: (try? String(contentsOf: configURL(), encoding: .utf8)) ?? "")
    }
}

/// One `codex app-server` subprocess speaking newline-delimited JSON-RPC 2.0 over stdio.
/// Responses are matched to requests by id; notifications and server requests arrive on
/// one stream for a single consumer. `terminate()` ends the process.
final class CodexServer: @unchecked Sendable {
    private let process: Process
    let handle: ProcessHandle
    private let stdin = Pipe()
    private let lock = NSLock()
    private var nextID = 1
    private var responses: [Int: [String: Any]] = [:]
    private var errorOutput = ""
    private let errorReader: Task<String, Never>
    private let notificationContinuation: AsyncStream<SendableJSON>.Continuation
    let notifications: AsyncStream<SendableJSON>

    init(executable: URL, workingDirectory: URL, arguments: [String] = CodexLockdown.currentArguments()) throws {
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
        process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        // Not ClaudeClient's environment: that adds Claude Code's settings variables.
        process.environment = Subprocess.environment(inherited: ProcessInfo.processInfo.environment, executable: executable)
        let stdout = Pipe(), stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr
        handle = ProcessHandle(process)
        (notifications, notificationContinuation) = AsyncStream.makeStream()
        try process.run()
        _ = Subprocess.ignoreBrokenPipe

        errorReader = Task.detached { await Subprocess.readAll(stderr.fileHandleForReading) }
        let continuation = notificationContinuation
        Task.detached { [weak self] in
            for await line in Subprocess.lines(of: stdout.fileHandleForReading) {
                guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
                self?.receive(object, continuation: continuation)
            }
            await self?.waitForErrorOutput()
            continuation.finish()
        }
    }

    private func waitForErrorOutput() async {
        let text = await errorReader.value
        lock.withLock { errorOutput = text }
    }

    /// A response answers one of our requests; anything with a method is a notification
    /// or a server request (such as an approval) for the consumer.
    private func receive(_ object: [String: Any], continuation: AsyncStream<SendableJSON>.Continuation) {
        if object["method"] == nil, let id = Self.rpcID(object) {
            lock.withLock { responses[id] = object }
        } else {
            continuation.yield(SendableJSON(object))
        }
    }

    static func rpcID(_ object: [String: Any]) -> Int? {
        if let int = object["id"] as? Int { return int }
        if let string = object["id"] as? String { return Int(string) }
        return nil
    }

    /// `initialize` and the `initialized` notification, which must precede everything else.
    func handshake() async throws {
        _ = try await request("initialize", params: ["clientInfo": ["name": "Reglance", "version": "1"]])
        send(["jsonrpc": "2.0", "method": "initialized", "params": [String: Any]()])
    }

    /// Sends a request and waits for its response.
    @discardableResult
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        let id = post(method, params: params)
        while true {
            try Task.checkCancellation()
            if let response = lock.withLock({ responses.removeValue(forKey: id) }) {
                if let error = response["error"] as? [String: Any] {
                    throw ChatError.failed("Codex: \(error["message"] as? String ?? "the request failed").")
                }
                return response["result"] as? [String: Any] ?? [:]
            }
            guard process.isRunning else {
                await waitForErrorOutput()
                throw ChatError.failed(exitMessage)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Sends a request without waiting for the response; returns its id.
    @discardableResult
    func post(_ method: String, params: [String: Any]) -> Int {
        let id = lock.withLock {
            defer { nextID += 1 }
            return nextID
        }
        send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        return id
    }

    /// Answers a server request with a refusal, in the shape its method expects. Reglance
    /// has no prompt to show mid-turn: an approval Codex still asks for is declined, an MCP
    /// server's question cancelled, and a request for the person's input left unanswered.
    func refuse(_ request: [String: Any]) {
        guard let id = request["id"] else { return }
        let method = request["method"] as? String ?? ""
        if let result = Self.refusal(for: method) {
            send(["jsonrpc": "2.0", "id": id, "result": result])
        } else {
            send(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "ReGlance doesn't handle \(method)."]])
        }
    }

    static func refusal(for method: String) -> [String: Any]? {
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval": ["decision": "decline"]
        case "execCommandApproval", "applyPatchApproval": ["decision": "denied"]
        case "mcpServer/elicitation/request": ["action": "decline"]
        case "item/tool/requestUserInput": ["answers": [String: Any]()]
        case "item/permissions/requestApproval": ["permissions": [String: Any]()]
        default: nil
        }
    }

    private func send(_ object: [String: Any]) {
        guard var line = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        line.append(UInt8(ascii: "\n"))
        try? stdin.fileHandleForWriting.write(contentsOf: line)
    }

    /// Why the process ended, from its stderr when it said anything.
    var exitMessage: String {
        let detail = lock.withLock { errorOutput }.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastLine = detail.split(whereSeparator: \.isNewline).last.map(String.init)
        return lastLine.map { "Codex stopped: \($0)" } ?? "Codex stopped unexpectedly."
    }

    func terminate() {
        notificationContinuation.finish()
        handle.terminate()
    }

    deinit { terminate() }
}

/// The `codex` CLI as a streaming chat: one `codex app-server` per turn (it starts in a
/// fraction of a second). An ordinary chat is restricted to web search by `CodexLockdown`,
/// with Reglance's system prompt replacing Codex's own. An agent chat runs the person's own
/// Codex (config, MCP servers, skills, AGENTS.md) in the chosen folder, with Codex's system
/// prompt and Reglance's widget instructions added as developer instructions.
public struct CodexClient: ChatStreamingClient {
    public let workingDirectory: URL
    /// The person's preferences from Settings, read for every message.
    public let preferences: @Sendable () -> String

    public init(workingDirectory: URL = AppPaths.workdir(for: .codex),
                preferences: @escaping @Sendable () -> String = {
                    UserDefaults.standard.string(forKey: SystemPrompt.preferencesKey) ?? ""
                }) {
        self.workingDirectory = workingDirectory
        self.preferences = preferences
    }

    /// Thread items an ordinary chat may produce. Anything else (a command, a file change,
    /// an MCP or dynamic tool call, a sub-agent) means the lockdown didn't hold.
    static let allowedItemTypes: Set<String> = [
        "userMessage", "agentMessage", "reasoning", "plan", "webSearch", "contextCompaction",
    ]

    /// Thread settings for every turn. The person's own config may default to full access,
    /// so the sandbox and approvals are always set here.
    ///
    /// An agent chat in auto mode runs in Codex's workspace sandbox, where edits and commands
    /// in the folder just run; anything needing more (the network, other folders) goes to
    /// Codex's auto-review, a subagent that approves or denies it, like Claude Code's auto
    /// mode. Bypassing gives full access with no approvals.
    static func threadParams(cwd: URL, model: ChatModel, instructions: String,
                             agent: AgentPermissions? = nil) -> [String: Any] {
        var params: [String: Any] = [
            "cwd": cwd.path,
            "model": model.id,
            // Forked by the next turn and by regenerate, so it must be saved.
            "ephemeral": false,
        ]
        switch agent {
        case nil:
            params["sandbox"] = "read-only"
            params["approvalPolicy"] = "never"
            params["baseInstructions"] = instructions
        case .auto:
            params["sandbox"] = "workspace-write"
            params["approvalPolicy"] = "on-request"
            params["approvalsReviewer"] = "auto_review"
            params["developerInstructions"] = instructions
        case .bypass:
            params["sandbox"] = "danger-full-access"
            params["approvalPolicy"] = "never"
            params["developerInstructions"] = instructions
        }
        return params
    }

    public func send(_ content: [ContentBlock], model: ChatModel, effort: Effort = .automatic, resume sessionID: String?,
                     agentDirectory: URL? = nil, permissions: AgentPermissions = .auto,
                     steering: Steering = Steering()) -> AsyncThrowingStream<ChatEvent, Error> {
        .turn { continuation in
            try await run(content: content, model: model, effort: effort, resume: sessionID,
                          agent: agentDirectory.map { ($0, permissions) }, steering: steering, continuation: continuation)
        }
    }

    static func containsPDF(_ content: [ContentBlock]) -> Bool {
        content.contains { if case .document = $0 { true } else { false } }
    }

    private func run(content: [ContentBlock], model: ChatModel, effort: Effort, resume sessionID: String?,
                     agent: (folder: URL, permissions: AgentPermissions)?, steering: Steering,
                     continuation: AsyncThrowingStream<ChatEvent, Error>.Continuation) async throws {
        guard let executable = CodexBackend.executableURL() else { throw ChatError.cliNotFound(.codex) }
        if Self.containsPDF(content) {
            throw ChatError.failed("Codex chats can't read PDFs. Remove the PDF, or ask in a Claude chat.")
        }
        let directory = try agent.map { try AgentFolder.require($0.folder) } ?? workingDirectory
        let server = try CodexServer(executable: executable, workingDirectory: directory,
                                     arguments: agent == nil ? CodexLockdown.currentArguments() : ["app-server"])
        defer { server.terminate() }
        let turn = TurnHandle(server: server)
        defer { turn.removeImages() }
        let images = try turn.writeImages(content)
        try await withTaskCancellationHandler {
            try await server.handshake()
            let instructions = agent == nil
                ? SystemPrompt.make(preferences: preferences(), assistant: "Codex")
                : SystemPrompt.agentAppendix(preferences: preferences())
            var params = Self.threadParams(cwd: directory, model: model, instructions: instructions,
                                           agent: agent?.permissions)
            // Each turn gets its own thread: a new one, or a fork of the previous reply's.
            // Earlier ids stay unchanged, which regenerate relies on.
            let thread: [String: Any]
            if let sessionID {
                params["threadId"] = sessionID
                thread = try await server.request("thread/fork", params: params)
            } else {
                thread = try await server.request("thread/start", params: params)
            }
            guard let threadID = (thread["thread"] as? [String: Any])?["id"] as? String else {
                throw ChatError.failed("Codex didn't start a conversation.")
            }
            continuation.yield(.session(id: threadID))

            var turnParams: [String: Any] = ["threadId": threadID, "input": Self.userInput(content, images: images)]
            if effort != .automatic { turnParams["effort"] = effort.rawValue }
            let started = try await server.request("turn/start", params: turnParams)
            turn.set(threadID: threadID, turnID: (started["turn"] as? [String: Any])?["id"] as? String)
            steering.open { content in await turn.steer(content) }

            var parser = CodexStreamParser(isAgent: agent != nil)
            for await notification in server.notifications {
                let object = notification.value
                if Self.isServerRequest(object) {
                    server.refuse(object)
                    continue
                }
                let events = parser.consume(object)
                steering.noteTaken(events)
                try parser.turn.deliver(events, to: continuation)
                // A steer still on its way is refused once the turn is over, and goes with
                // the next turn.
                if parser.isFinished {
                    _ = await steering.close()
                    break
                }
            }
            try parser.turn.finish(orElse: server.exitMessage)
        } onCancel: {
            turn.interrupt()
        }
    }

    /// The running turn, so cancelling can interrupt it before the process ends and
    /// steered messages can join it.
    private final class TurnHandle: @unchecked Sendable {
        private let server: CodexServer
        private let lock = NSLock()
        private var ids: (thread: String, turn: String)?
        private var images: [URL] = []

        init(server: CodexServer) { self.server = server }

        func set(threadID: String, turnID: String?) {
            guard let turnID else { return }
            lock.withLock { ids = (threadID, turnID) }
        }

        /// The turn's images as temp files, removed when it ends (`removeImages`).
        func writeImages(_ content: [ContentBlock]) throws -> [Int: URL] {
            let urls = try CodexClient.writeImages(content)
            lock.withLock { images += urls.values }
            return urls
        }

        func removeImages() {
            for url in lock.withLock({ images }) { try? FileManager.default.removeItem(at: url) }
        }

        /// Adds a message to the running turn with `turn/steer`; Codex refuses it once the
        /// turn is over. Its `userMessage` item carries our client id (`CodexStreamParser`).
        func steer(_ content: [ContentBlock]) async -> Bool {
            guard let ids = lock.withLock({ ids }), !CodexClient.containsPDF(content),
                  let images = try? writeImages(content) else { return false }
            do {
                try await server.request("turn/steer", params: [
                    "threadId": ids.thread, "expectedTurnId": ids.turn,
                    "clientUserMessageId": CodexStreamParser.steerIDPrefix + UUID().uuidString,
                    "input": CodexClient.userInput(content, images: images),
                ])
                return true
            } catch {
                return false
            }
        }

        func interrupt() {
            if let ids = lock.withLock({ ids }) {
                server.post("turn/interrupt", params: ["threadId": ids.thread, "turnId": ids.turn])
            }
            server.terminate()
        }
    }

    /// A request from the server (it has both an id and a method), such as an approval.
    static func isServerRequest(_ object: [String: Any]) -> Bool {
        object["method"] != nil && object["id"] != nil
    }

    /// Images as temp files, keyed by their position in `content`.
    static func writeImages(_ content: [ContentBlock]) throws -> [Int: URL] {
        var urls: [Int: URL] = [:]
        for (index, block) in content.enumerated() {
            guard case .image(let mediaType, let data) = block else { continue }
            let ext = mediaType.split(separator: "/").last.map(String.init) ?? "png"
            let url = FileManager.default.temporaryDirectory.appending(path: "reglance-codex-\(UUID().uuidString).\(ext)")
            try data.write(to: url)
            urls[index] = url
        }
        return urls
    }

    /// `turn/start` input: text as text, images as the temp files written for them.
    static func userInput(_ content: [ContentBlock], images: [Int: URL]) -> [[String: Any]] {
        content.enumerated().compactMap { index, block in
            switch block {
            case .text(let text): ["type": "text", "text": text]
            case .image: images[index].map { ["type": "localImage", "path": $0.path] }
            case .document: nil
            }
        }
    }

    /// A short title on the chat's own model: an ephemeral thread, low effort.
    public func title(question: String, answer: String, model: ChatModel) async -> String? {
        guard let executable = CodexBackend.executableURL() else { return nil }
        let prompt = ChatTitle.prompt(question: question, answer: answer)
        let workingDirectory = workingDirectory
        return await Task.detached {
            guard let server = try? CodexServer(executable: executable, workingDirectory: workingDirectory) else { return nil }
            defer { server.terminate() }
            do {
                try await server.handshake()
                var params = Self.threadParams(cwd: workingDirectory, model: model, instructions: SystemPrompt.titleInstructions)
                params["ephemeral"] = true
                let thread = try await server.request("thread/start", params: params)
                guard let threadID = (thread["thread"] as? [String: Any])?["id"] as? String else { return nil }
                try await server.request("turn/start", params: [
                    "threadId": threadID, "input": [["type": "text", "text": prompt]], "effort": "low",
                ])
                var parser = CodexStreamParser()
                for await notification in server.notifications {
                    if Self.isServerRequest(notification.value) { server.refuse(notification.value); continue }
                    _ = parser.consume(notification.value)
                    if parser.isFinished || parser.violation != nil { break }
                }
                guard parser.isFinished, parser.errorMessage == nil, parser.violation == nil else { return nil }
                return ChatTitle.clean(parser.text)
            } catch {
                return nil
            }
        }.value
    }
}

/// Turns `codex app-server` notifications into `ChatEvent`s, like `StreamParser` does for Claude.
/// In an ordinary chat anything beyond web search stops the reply; in an agent chat each
/// command, file change and tool call shows as a step.
struct CodexStreamParser {
    let isAgent: Bool
    private(set) var turn = TurnState()
    var text: String { turn.text }
    var isFinished: Bool { turn.isFinished }
    var errorMessage: String? { turn.errorMessage }
    /// Set when Codex starts something an ordinary chat must not do; the turn then stops.
    var violation: String? { turn.violation }
    private var messageCount = 0
    /// The reply's usage so far: one `last` breakdown per model call, added up.
    private var usage: TokenUsage?
    /// Starts the client id of a steered message, which the turn's own message lacks.
    static let steerIDPrefix = "reglance-steer-"

    /// Explicit: the private stored properties make a memberwise initializer private on
    /// some Swift toolchains, and Homebrew builds with whichever one the person has.
    init(isAgent: Bool = false) { self.isAgent = isAgent }

    mutating func consume(_ notification: [String: Any]) -> [ChatEvent] {
        guard let method = notification["method"] as? String else { return [] }
        let params = notification["params"] as? [String: Any] ?? [:]
        switch method {
        case "mcpServer/startupStatus/updated":
            guard !isAgent else { return [] }
            let name = params["name"] as? String ?? "an MCP server"
            turn.violation = "Codex started \(name), which Reglance chats don't allow. Remove it from ~/.codex/config.toml or ask in a Claude chat."
            return []
        case "item/started":
            return itemStarted(params["item"] as? [String: Any] ?? [:])
        case "item/completed":
            return itemCompleted(params["item"] as? [String: Any] ?? [:])
        case "item/agentMessage/delta":
            return turn.append(params["delta"] as? String ?? "")
        case "item/reasoning/summaryTextDelta", "item/reasoning/textDelta":
            guard let delta = params["delta"] as? String, !delta.isEmpty else { return [] }
            return [.thinking(delta)]
        case "thread/tokenUsage/updated":
            guard let tokens = params["tokenUsage"] as? [String: Any],
                  let last = tokens["last"] as? [String: Any] else { return [] }
            var total = usage ?? TokenUsage(input: 0, output: 0)
            // Codex counts cached and reasoning tokens inside input and output.
            total.input += Int(json: last["inputTokens"]) ?? 0
            total.cachedInput += Int(json: last["cachedInputTokens"]) ?? 0
            total.output += Int(json: last["outputTokens"]) ?? 0
            total.context = Int(json: last["totalTokens"])
            total.contextWindow = Int(json: tokens["modelContextWindow"])
            usage = total
            return [.usage(total)]
        case "error":
            // A retried error (a dropped connection) isn't final.
            if params["willRetry"] as? Bool != true {
                turn.errorMessage = (params["error"] as? [String: Any])?["message"] as? String ?? "Codex couldn't answer."
            }
            return []
        case "turn/completed":
            turn.isFinished = true
            let result = params["turn"] as? [String: Any] ?? [:]
            switch result["status"] as? String {
            case "failed":
                turn.errorMessage = turn.errorMessage
                    ?? ((result["error"] as? [String: Any])?["message"] as? String) ?? "Codex couldn't answer."
                return []
            case "interrupted":
                turn.errorMessage = "Stopped"
                return []
            default:
                guard turn.errorMessage == nil else { return [] }
                return [.finished(sessionID: params["threadId"] as? String)]
            }
        default:
            return []
        }
    }

    private mutating func itemStarted(_ item: [String: Any]) -> [ChatEvent] {
        let type = item["type"] as? String ?? ""
        if isAgent, let step = Self.agentStep(item) { return [step] }
        guard isAgent || CodexClient.allowedItemTypes.contains(type) else {
            turn.violation = "Codex tried to use a tool (\(type)) that Reglance chats don't allow, so the reply was stopped."
            return []
        }
        switch type {
        case "userMessage":
            guard (item["clientId"] as? String)?.hasPrefix(Self.steerIDPrefix) == true else { return [] }
            messageCount = 0
            usage = nil
            return turn.steered()
        case "agentMessage":
            messageCount += 1
            // A later message starts a new paragraph.
            return messageCount > 1 ? turn.startParagraph() : []
        case "webSearch":
            // Usually empty: the query comes with the completed item.
            return [.tool(name: "WebSearch", detail: item["query"] as? String ?? "")]
        default:
            return []
        }
    }

    /// An agent chat's step, named like Claude Code's tools so both read the same: a command
    /// is Bash, a file change Edit, a viewed image Read, a sub-agent Agent.
    static func agentStep(_ item: [String: Any]) -> ChatEvent? {
        func firstLine(_ value: Any?) -> String {
            (value as? String)?.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        }
        switch item["type"] as? String {
        case "commandExecution":
            return .tool(name: "Bash", detail: firstLine(item["command"]))
        case "fileChange":
            let paths = (item["changes"] as? [[String: Any]] ?? []).compactMap { $0["path"] as? String }
            return .tool(name: "Edit", detail: paths.count > 1 ? "\(paths.count) files" : paths.first ?? "")
        case "mcpToolCall":
            let server = item["server"] as? String ?? "MCP"
            return .tool(name: "\(server) \(item["tool"] as? String ?? "")".trimmingCharacters(in: .whitespaces), detail: "")
        case "dynamicToolCall":
            return .tool(name: item["tool"] as? String ?? "Tool", detail: "")
        case "collabAgentToolCall":
            return .tool(name: "Agent", detail: firstLine(item["prompt"]))
        case "imageView":
            return .tool(name: "Read", detail: item["path"] as? String ?? "")
        case "imageGeneration":
            return .tool(name: "Image", detail: "")
        default:
            return nil
        }
    }

    /// A finished web search says what it did: searched for a query, or opened or searched
    /// within a page (shown as reading it).
    private func itemCompleted(_ item: [String: Any]) -> [ChatEvent] {
        guard item["type"] as? String == "webSearch" else { return [] }
        let action = item["action"] as? [String: Any] ?? [:]
        if ["openPage", "findInPage"].contains(action["type"] as? String),
           let url = action["url"] as? String, !url.isEmpty {
            return [.toolResolved(name: "WebFetch", detail: url)]
        }
        let query = (item["query"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? action["query"] as? String
        guard let query, !query.isEmpty else { return [] }
        return [.toolResolved(name: "WebSearch", detail: query)]
    }
}
