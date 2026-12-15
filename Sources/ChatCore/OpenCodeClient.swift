import Foundation

/// Runs a long-lived child that must not outlive Reglance, however Reglance ends: quit,
/// `kill`, force quit or a crash. macOS has no "die with my parent" flag, so a small shell
/// sits between them holding a pipe from Reglance. The kernel closes Reglance's end when
/// it exits; the shell then reads end-of-file and stops the child. The shell also exits
/// when the child does, so `process.isRunning` says whether the child is up.
struct ParentGuard {
    let process: Process
    private let lifeline: FileHandle

    static let script = """
        exec 3<&0 </dev/null
        "$@" 3<&- &
        child=$!
        { read -r _ <&3; kill -TERM "$child" 2>/dev/null; } &
        watcher=$!
        exec 3<&-
        wait "$child"; status=$?
        kill "$watcher" 2>/dev/null
        exit $status
        """

    /// Starts `executable` under the guard. `configure` sets its directory, environment and
    /// output, which the child inherits from the shell.
    static func launch(_ executable: URL, arguments: [String], configure: (Process) -> Void) throws -> ParentGuard {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", script, "reglance-guard", executable.path] + arguments
        configure(process)
        let lifeline = Pipe()
        process.standardInput = lifeline
        try process.run()
        return ParentGuard(process: process, lifeline: lifeline.fileHandleForWriting)
    }

    /// Stops the child now, the same way Reglance exiting does.
    func release() {
        try? lifeline.close()
    }
}

/// Reglance's own `opencode serve` (OpenCode 2's v2 API). There are two, each shared by
/// the chats of its kind.
///
/// Both listen on 127.0.0.1 only, on a free port, behind a random per-launch password,
/// because the API can run shell commands.
///
/// The chat server (`shared`) reads a private config folder (`XDG_CONFIG_HOME`), so the
/// person's MCP servers, plugins and instructions stay out, while their sign-ins (in
/// OpenCode's data folder) still work. The config defines one agent, `reglance`, whose
/// system prompt is Reglance's and whose permissions deny everything except web fetch and
/// search.
///
/// The agent server (`agent`) runs the person's own OpenCode: their config, agents, MCP
/// servers, plugins, and each folder's AGENTS.md. Reglance adds one layer of config, an
/// instructions file with the widget instructions. Nothing can be asked of the person
/// mid-turn, so it declines every permission request and cancels every question form
/// (`declineQuestions`), like Claude Code's `--permission-prompts none`.
///
/// The prompt holds the date and the person's preferences, so a server restarts (about a
/// second) when it changes, but never while a reply is streaming.
public actor OpenCodeServer {
    public enum Kind: Sendable { case chat, agent }

    public static let shared = OpenCodeServer(kind: .chat)
    public static let agent = OpenCodeServer(kind: .agent)

    let kind: Kind
    init(kind: Kind) { self.kind = kind }

    /// Everything but fetching and searching the web is denied. Later rules win.
    static let permissionRules: [[String: String]] = [
        ["action": "*", "resource": "*", "effect": "deny"],
        ["action": "webfetch", "resource": "*", "effect": "allow"],
        ["action": "websearch", "resource": "*", "effect": "allow"],
    ]
    static let agentID = "reglance"

    /// The config the server runs with, passed as `OPENCODE_CONFIG_CONTENT`.
    static func config(systemPrompt: String) -> [String: Any] {
        [
            "agents": [agentID: [
                "mode": "primary",
                "description": "Reglance chat",
                "system": systemPrompt,
                "permissions": permissionRules,
            ]],
            "default_agent": agentID,
            "permissions": permissionRules,
            "mcp": [String: Any](),
            "plugins": [Any](),
            "instructions": [Any](),
            "share": "disabled",
        ]
    }

    /// The agent server's extra config: the person's own config stays, and this adds a layer
    /// on top (OpenCode merges `OPENCODE_CONFIG_CONTENT` over it).
    static func agentConfig(instructionsFile: URL) -> [String: Any] {
        ["instructions": [instructionsFile.path]]
    }

    /// Where the agent server's instructions live: written before each start.
    static var agentInstructionsURL: URL {
        AppPaths.workdir(for: .opencode).appending(path: "AgentInstructions.md")
    }

    static func agentEnvironment(inherited: [String: String], executable: URL, instructionsFile: URL,
                                 password: String) -> [String: String] {
        var environment = Subprocess.environment(inherited: inherited, executable: executable)
        let config = try! JSONSerialization.data(withJSONObject: agentConfig(instructionsFile: instructionsFile))
        environment["OPENCODE_CONFIG_CONTENT"] = String(decoding: config, as: UTF8.self)
        environment["OPENCODE_SERVER_PASSWORD"] = password
        environment["OPENCODE_DISABLE_AUTOUPDATE"] = "1"
        return environment
    }

    static func environment(inherited: [String: String], executable: URL, configHome: URL,
                            systemPrompt: String, password: String) -> [String: String] {
        var environment = Subprocess.environment(inherited: inherited, executable: executable)
        environment["XDG_CONFIG_HOME"] = configHome.path
        let config = try! JSONSerialization.data(withJSONObject: config(systemPrompt: systemPrompt))
        environment["OPENCODE_CONFIG_CONTENT"] = String(decoding: config, as: UTF8.self)
        environment["OPENCODE_SERVER_PASSWORD"] = password
        // No CLAUDE.md or Claude Code skills, no project config or skills, no updates.
        for flag in ["OPENCODE_DISABLE_CLAUDE_CODE", "OPENCODE_DISABLE_PROJECT_CONFIG",
                     "OPENCODE_DISABLE_EXTERNAL_SKILLS", "OPENCODE_DISABLE_AUTOUPDATE"] {
            environment[flag] = "1"
        }
        return environment
    }

    /// `opencode serve`, stopped whenever Reglance ends (`ParentGuard`).
    private var server: ParentGuard?
    private var connection: Connection?
    private var systemPrompt: String?
    private var activeTurns = 0
    private var starting: Task<Connection, Error>?
    /// The agent server's listener that declines permission requests and questions.
    private var questions: Task<Void, Never>?

    /// A running server, started or restarted as needed. `systemPrompt` nil (listing
    /// models) accepts whatever prompt a running server has.
    public func connect(executable: URL, systemPrompt: String? = nil) async throws -> Connection {
        if let starting { return try await starting.value }
        if let connection, server?.process.isRunning == true,
           systemPrompt == nil || systemPrompt == self.systemPrompt || activeTurns > 0 {
            return connection
        }
        let prompt = systemPrompt ?? (kind == .chat ? OpenCodeClient.systemPrompt()
                                                    : SystemPrompt.agentAppendix(preferences: OpenCodeClient.storedPreferences))
        let task = Task { try await start(executable: executable, systemPrompt: prompt) }
        starting = task
        defer { starting = nil }
        return try await task.value
    }

    /// Like `connect`, and keeps the server from restarting until `endTurn()`.
    func beginTurn(executable: URL, systemPrompt: String) async throws -> Connection {
        let connection = try await connect(executable: executable, systemPrompt: systemPrompt)
        activeTurns += 1
        return connection
    }

    func endTurn() { activeTurns = max(0, activeTurns - 1) }

    private func start(executable: URL, systemPrompt: String) async throws -> Connection {
        stop()
        let workdir = AppPaths.workdir(for: .opencode)
        let configHome = workdir.appending(path: "Config", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: configHome, withIntermediateDirectories: true)
        let password = (0..<2).map { _ in UUID().uuidString }.joined().replacingOccurrences(of: "-", with: "")

        let environment: [String: String]
        switch kind {
        case .chat:
            environment = Self.environment(inherited: ProcessInfo.processInfo.environment, executable: executable,
                                           configHome: configHome, systemPrompt: systemPrompt, password: password)
        case .agent:
            try systemPrompt.write(to: Self.agentInstructionsURL, atomically: true, encoding: .utf8)
            environment = Self.agentEnvironment(inherited: ProcessInfo.processInfo.environment, executable: executable,
                                                instructionsFile: Self.agentInstructionsURL, password: password)
        }

        let output = Pipe()
        let server = try ParentGuard.launch(executable, arguments: ["serve", "--hostname", "127.0.0.1", "--port", "0"]) { process in
            process.currentDirectoryURL = workdir
            process.environment = environment
            process.standardOutput = output
            process.standardError = output
        }
        self.server = server

        // The first line names the URL; the rest is drained so the pipe never fills.
        let (urls, urlContinuation) = AsyncStream.makeStream(of: URL.self)
        Task.detached {
            var log = ""
            var found = false
            for await chunk in Subprocess.chunks(of: output.fileHandleForReading) where !found {
                log += String(decoding: chunk, as: UTF8.self)
                if let url = Self.listeningURL(in: log) {
                    found = true
                    urlContinuation.yield(url)
                    urlContinuation.finish()
                }
            }
            urlContinuation.finish()
        }
        let url = try await withThrowingTaskGroup(of: URL?.self) { group in
            group.addTask { await urls.first { _ in true } }
            group.addTask { try await Task.sleep(for: .seconds(20)); return nil }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
        guard let url else {
            stop()
            throw ChatError.failed("OpenCode's server didn't start. Check it in Settings.")
        }
        let connection = Connection(baseURL: url, password: password)
        // Agents load just after the server starts listening. The chat server must have
        // Reglance's; the agent server the person's own.
        for _ in 0..<60 {
            if let agents = try? await connection.send("GET", "/api/agent")["data"] as? [[String: Any]],
               kind == .chat ? agents.contains(where: { $0["id"] as? String == Self.agentID }) : !agents.isEmpty {
                if kind == .agent { questions = try await Self.declineQuestions(on: connection) }
                self.connection = connection
                self.systemPrompt = systemPrompt
                return connection
            }
            try await Task.sleep(for: .milliseconds(250))
        }
        stop()
        throw ChatError.failed(kind == .chat
            ? "OpenCode's server started without Reglance's chat agent. Is OpenCode 2 installed?"
            : "OpenCode's server started without any agents. Check your OpenCode config.")
    }

    /// What the agent says when Reglance turns down a permission request or question.
    static let declinedMessage = "ReGlance can't ask the user while you work, so this was declined. Continue without it, or say what you need in your reply."

    /// Declines every permission request and cancels every question form on the agent server,
    /// subagents' included, for as long as it runs. Subscribed before the server is used.
    private static func declineQuestions(on connection: Connection) async throws -> Task<Void, Never> {
        let events = try await connection.events()
        return Task {
            do {
                for try await event in events {
                    guard let request = declineRequest(for: event.value) else { continue }
                    _ = try? await connection.send(request.method, request.path, body: request.body)
                }
            } catch {}
        }
    }

    /// The API call that turns down an event's request: a permission is rejected, a form
    /// cancelled. Nil for any other event.
    static func declineRequest(for event: [String: Any]) -> (method: String, path: String, body: [String: Any]?)? {
        let data = event["data"] as? [String: Any] ?? [:]
        switch event["type"] as? String {
        case "permission.asked":
            guard let session = data["sessionID"] as? String, let id = data["id"] as? String else { return nil }
            return ("POST", "/api/session/\(session)/permission/\(id)/reply", ["decision": "reject", "message": declinedMessage])
        case "form.created":
            let form = data["form"] as? [String: Any] ?? [:]
            guard let session = form["sessionID"] as? String, let id = form["id"] as? String else { return nil }
            var components = URLComponents()
            components.queryItems = [URLQueryItem(name: "message", value: declinedMessage)]
            return ("DELETE", "/api/session/\(session)/form/\(id)" + (components.percentEncodedQuery.map { "?" + $0 } ?? ""), nil)
        default:
            return nil
        }
    }

    /// The URL from OpenCode's "server listening on http://127.0.0.1:61061" line.
    static func listeningURL(in log: String) -> URL? {
        guard let match = log.firstMatch(of: /listening on (http:\/\/127\.0\.0\.1:\d+)/) else { return nil }
        return URL(string: String(match.output.1))
    }

    private func stop() {
        questions?.cancel()
        questions = nil
        server?.release()
        server = nil
        connection = nil
    }

    /// The server's address and password.
    public struct Connection: Sendable {
        let baseURL: URL
        let password: String

        /// Long reads: a reply's events can pause while a model thinks.
        private static let session: URLSession = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 300
            configuration.timeoutIntervalForResource = 24 * 60 * 60
            return URLSession(configuration: configuration)
        }()

        func request(_ method: String, _ path: String, body: [String: Any]? = nil) -> URLRequest {
            // A path may carry a query (`?message=…`), which `appending(path:)` would escape.
            var request = URLRequest(url: URL(string: path, relativeTo: baseURL)?.absoluteURL ?? baseURL.appending(path: path))
            request.httpMethod = method
            request.setValue("Basic " + Data("opencode:\(password)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try? JSONSerialization.data(withJSONObject: body)
            }
            return request
        }

        /// One API call; the JSON object it returns (empty for no content).
        @discardableResult
        func send(_ method: String, _ path: String, body: [String: Any]? = nil) async throws -> [String: Any] {
            let (data, response) = try await Self.session.data(for: request(method, path, body: body))
            let json = try? JSONSerialization.jsonObject(with: data)
            // Lists may come bare; they're returned under "data", like the others.
            let object = json as? [String: Any] ?? (json as? [Any]).map { ["data": $0] } ?? [:]
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let message = object["message"] as? String ?? (object["error"] as? [String: Any])?["message"] as? String
                throw ChatError.failed("OpenCode: \(message ?? "request failed (\((response as? HTTPURLResponse)?.statusCode ?? 0))").")
            }
            return object
        }

        /// Server-sent events from `/api/event`, subscribed by the time this returns.
        func events() async throws -> AsyncThrowingStream<SendableJSON, Error> {
            let (bytes, response) = try await Self.session.bytes(for: request("GET", "/api/event"))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw ChatError.failed("OpenCode didn't open its event stream.")
            }
            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        for try await line in bytes.lines {
                            guard line.hasPrefix("data:"),
                                  let object = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any]
                            else { continue }
                            continuation.yield(SendableJSON(object))
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }
    }
}

/// OpenCode as a streaming chat, through `OpenCodeServer`: every reply is its own
/// session (new, or forked from the previous reply's). An ordinary chat is prompted with the
/// restricted `reglance` agent on the chat server; an agent chat runs the person's default
/// agent on the agent server, in the chosen folder.
public struct OpenCodeClient: ChatStreamingClient {
    public let preferences: @Sendable () -> String

    public init(preferences: @escaping @Sendable () -> String = { OpenCodeClient.storedPreferences }) {
        self.preferences = preferences
    }

    public static var storedPreferences: String { UserDefaults.standard.string(forKey: SystemPrompt.preferencesKey) ?? "" }

    /// The models behind OpenCode vary, so the assistant doesn't claim a name.
    static func systemPrompt(preferences: String = storedPreferences) -> String {
        SystemPrompt.make(preferences: preferences, assistant: "an AI assistant")
    }

    /// An agent session's rules, on top of the agent's own (the person's OpenCode config).
    /// Auto mode adds none: what their config allows runs, and anything it would ask about
    /// is declined (`OpenCodeServer.declineQuestions`). Bypassing allows everything.
    static func agentRules(_ permissions: AgentPermissions) -> [[String: String]] {
        switch permissions {
        case .auto: []
        case .bypass: [["action": "*", "resource": "*", "effect": "allow"]]
        }
    }

    /// `provider/model` and effort as the API's model reference.
    static func modelRef(_ model: ChatModel, effort: Effort) throws -> [String: Any] {
        let parts = model.id.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { throw ChatError.failed("OpenCode models are named provider/model, not \(model.id).") }
        var ref: [String: Any] = ["providerID": parts[0], "id": parts[1]]
        if effort != .automatic { ref["variant"] = effort.rawValue }
        return ref
    }

    public func send(_ content: [ContentBlock], model: ChatModel, effort: Effort = .automatic, resume sessionID: String?,
                     agentDirectory: URL? = nil, permissions: AgentPermissions = .auto,
                     steering: Steering = Steering()) -> AsyncThrowingStream<ChatEvent, Error> {
        .turn { continuation in
            try await run(content: content, model: model, effort: effort, resume: sessionID,
                          agent: agentDirectory.map { ($0, permissions) }, steering: steering, continuation: continuation)
        }
    }

    /// A new session's settings: Reglance's restricted agent, or for an agent chat the
    /// person's default agent in the folder, with the rules for its permissions.
    static func sessionBody(modelRef: [String: Any], agent: (folder: URL, permissions: AgentPermissions)?) -> [String: Any] {
        guard let agent else {
            return ["agent": OpenCodeServer.agentID, "model": modelRef, "permissions": OpenCodeServer.permissionRules]
        }
        return ["location": ["directory": agent.folder.path], "model": modelRef, "permissions": agentRules(agent.permissions)]
    }

    private func run(content: [ContentBlock], model: ChatModel, effort: Effort, resume sessionID: String?,
                     agent: (folder: URL, permissions: AgentPermissions)?, steering: Steering,
                     continuation: AsyncThrowingStream<ChatEvent, Error>.Continuation) async throws {
        defer { steering.end() }
        guard let executable = OpenCodeBackend.executableURL() else { throw ChatError.cliNotFound(.opencode) }
        if let agent { _ = try AgentFolder.require(agent.folder) }
        let modelRef = try Self.modelRef(model, effort: effort)
        let files = TemporaryFiles()
        defer { files.removeAll() }
        let firstFiles = try files.write(content)

        let server = agent == nil ? OpenCodeServer.shared : OpenCodeServer.agent
        let prompt = agent == nil ? Self.systemPrompt(preferences: preferences())
                                  : SystemPrompt.agentAppendix(preferences: preferences())
        let connection = try await server.beginTurn(executable: executable, systemPrompt: prompt)
        defer { Task { await server.endTurn() } }

        // Each reply gets its own session, so earlier ids stay resumable for regenerate.
        let session: [String: Any]
        if let sessionID {
            session = try await connection.send("POST", "/api/session/\(sessionID)/fork", body: [:])
        } else {
            session = try await connection.send("POST", "/api/session", body: Self.sessionBody(modelRef: modelRef, agent: agent))
        }
        guard let id = (session["data"] as? [String: Any])?["id"] as? String else {
            throw ChatError.failed("OpenCode didn't start a conversation.")
        }
        if sessionID != nil {
            // A follow-up may pick another model or effort than the forked session had.
            try await connection.send("POST", "/api/session/\(id)/model", body: ["model": modelRef])
            // A fork's own rules aren't documented to carry over, so an agent chat sets them again.
            if let agent {
                try await connection.send("PATCH", "/api/session/\(id)", body: ["permissions": Self.agentRules(agent.permissions)])
            }
        }
        continuation.yield(.session(id: id))

        let events = try await connection.events()
        try await connection.send("POST", "/api/session/\(id)/prompt", body: Self.promptBody(content, files: firstFiles))
        // A prompt to a busy session steers it: OpenCode takes it at the next step.
        steering.open { content in
            guard let written = try? files.write(content) else { return false }
            return (try? await connection.send("POST", "/api/session/\(id)/prompt", body: Self.promptBody(content, files: written))) != nil
        }

        var parser = OpenCodeStreamParser(sessionID: id, isAgent: agent != nil)
        parser.contextWindow = await Self.contextWindow(of: model, connection: connection)
        do {
            try await withTaskCancellationHandler {
                for try await event in events {
                    let chatEvents = parser.consume(event.value)
                    steering.noteTaken(chatEvents)
                    try parser.turn.deliver(chatEvents, to: continuation)
                    // A message steered just as the turn ended runs next, in the same stream.
                    if parser.isFinished {
                        let done = parser.droppedSteers ? true : await steering.close()
                        if done {
                            steering.end()
                            break
                        }
                    }
                }
            } onCancel: {
                steering.end()
            }
            try parser.turn.finish(orElse: "OpenCode stopped before the reply was complete.")
        } catch {
            await Self.stopTurn(steering: steering) {
                _ = try? await connection.send("POST", "/api/session/\(id)/interrupt")
            }
            throw error
        }
        steering.end()
        _ = await steering.close()
    }

    /// Refuse new prompts, finish any POST already in flight, then stop the session. An
    /// earlier interrupt could leave a late POST waking the old session after we leave it.
    static func stopTurn(steering: Steering, interrupt: @escaping @Sendable () async -> Void) async {
        steering.end()
        await Task.detached {
            _ = await steering.close()
            await interrupt()
        }.value
    }

    struct TemporaryFile {
        let url: URL
        let name: String
    }

    /// A turn's images and PDFs, steered messages' included, removed when it ends.
    final class TemporaryFiles: @unchecked Sendable {
        private let lock = NSLock()
        private var urls: [URL] = []

        func write(_ content: [ContentBlock]) throws -> [TemporaryFile] {
            let files = try OpenCodeClient.writeFiles(content)
            lock.withLock { urls += files.map(\.url) }
            return files
        }

        func removeAll() {
            for url in lock.withLock({ urls }) { try? FileManager.default.removeItem(at: url) }
        }
    }

    /// Images and PDFs as temp files, passed by URI (OpenCode reads them itself).
    static func writeFiles(_ content: [ContentBlock]) throws -> [TemporaryFile] {
        try content.compactMap { block -> TemporaryFile? in
            let (data, ext, name): (Data, String, String)
            switch block {
            case .text: return nil
            case .image(let mediaType, let bytes):
                (data, ext, name) = (bytes, mediaType.split(separator: "/").last.map(String.init) ?? "png", "image")
            case .document(_, let bytes, let title):
                (data, ext, name) = (bytes, "pdf", title)
            }
            let url = FileManager.default.temporaryDirectory.appending(path: "reglance-opencode-\(UUID().uuidString).\(ext)")
            try data.write(to: url)
            return TemporaryFile(url: url, name: name)
        }
    }

    static func promptBody(_ content: [ContentBlock], files: [TemporaryFile]) -> [String: Any] {
        let text = content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n\n")
        var body: [String: Any] = ["text": text]
        if !files.isEmpty {
            body["files"] = files.map { ["uri": $0.url.absoluteString, "name": $0.name] }
        }
        return body
    }

    /// A short title from a throwaway session on the chat's own model, deleted afterwards.
    public func title(question: String, answer: String, model: ChatModel) async -> String? {
        guard let executable = OpenCodeBackend.executableURL(),
              let modelRef = try? Self.modelRef(model, effort: .automatic) else { return nil }
        // A turn of its own, so a changed system prompt can't restart the server mid-title.
        let server = OpenCodeServer.shared
        guard let connection = try? await server.beginTurn(executable: executable,
                                                           systemPrompt: Self.systemPrompt(preferences: preferences())) else { return nil }
        defer { Task { await server.endTurn() } }
        guard let session = try? await connection.send("POST", "/api/session", body: [
                  "agent": OpenCodeServer.agentID, "model": modelRef, "permissions": OpenCodeServer.permissionRules,
              ]),
              let id = (session["data"] as? [String: Any])?["id"] as? String else { return nil }
        defer { Task { _ = try? await connection.send("DELETE", "/api/session/\(id)") } }
        let prompt = SystemPrompt.titleInstructions + "\n\n" + ChatTitle.prompt(question: question, answer: answer)
        guard let response = try? await connection.send("POST", "/api/session/\(id)/generate", body: ["prompt": prompt]),
              let text = Self.generatedText(response) else { return nil }
        return ChatTitle.clean(text)
    }

    /// The model's context limit from `/api/model`, for the ⌥ stats. Nil when it can't be read.
    static func contextWindow(of model: ChatModel, connection: OpenCodeServer.Connection) async -> Int? {
        guard let ref = try? modelRef(model, effort: .automatic),
              let models = (try? await connection.send("GET", "/api/model"))?["data"] as? [[String: Any]] else { return nil }
        let entry = models.first {
            $0["providerID"] as? String == ref["providerID"] as? String
                && ($0["id"] as? String ?? $0["modelID"] as? String) == ref["id"] as? String
        }
        return (entry?["limit"] as? [String: Any]).flatMap { Int(json: $0["context"]) }
    }

    /// The text of a `generate` response, whichever shape it has.
    static func generatedText(_ response: [String: Any]) -> String? {
        if let text = response["data"] as? String { return text }
        if let data = response["data"] as? [String: Any] {
            return data["text"] as? String ?? data["output"] as? String
        }
        return response["text"] as? String
    }
}

/// Turns v2 `/api/event` events for one session into `ChatEvent`s. In an ordinary chat
/// anything but a web fetch or search stops the reply; in an agent chat every tool shows as
/// a step.
struct OpenCodeStreamParser {
    let sessionID: String
    var isAgent = false
    private(set) var turn = TurnState()
    var text: String { turn.text }
    var isFinished: Bool { turn.isFinished }
    var errorMessage: String? { turn.errorMessage }
    /// Set when OpenCode starts anything but a web fetch or search; the reply then stops.
    var violation: String? { turn.violation }
    private var toolNames: [String: String] = [:]
    /// From the model list; the events don't carry it.
    var contextWindow: Int?
    /// The reply's usage so far, added up over its steps (model calls).
    private var usage: TokenUsage?
    /// Prompts OpenCode took from the session's inbox: the turn's own, then steered ones.
    private var deliveredPrompts = 0
    /// OpenCode interrupted the reply itself, which empties the inbox: a steered prompt it
    /// accepted won't run, so the turn doesn't wait for it.
    private(set) var droppedSteers = false

    static let allowedTools: [String: String] = ["webfetch": "WebFetch", "websearch": "WebSearch"]

    init(sessionID: String, isAgent: Bool = false) {
        self.sessionID = sessionID
        self.isAgent = isAgent
    }

    /// OpenCode's tools under Claude Code's names, so agent steps read the same everywhere.
    static let agentToolNames: [String: String] = [
        "bash": "Bash", "edit": "Edit", "write": "Write", "read": "Read", "glob": "Glob", "grep": "Grep",
        "list": "LS", "patch": "Edit", "apply_patch": "Edit", "multiedit": "MultiEdit", "task": "Agent",
        "todowrite": "TodoWrite", "todoread": "TodoRead", "skill": "Skill",
    ]

    /// The step for a tool: its display name and what it acted on.
    func step(name: String, input: [String: Any]) -> ChatEvent? {
        if let display = Self.allowedTools[name] {
            return .tool(name: display, detail: input["url"] as? String ?? input["query"] as? String ?? "")
        }
        guard isAgent else { return nil }
        let detail = ["command", "filePath", "path", "pattern", "description"].lazy
            .compactMap { (input[$0] as? String)?.split(whereSeparator: \.isNewline).first.map(String.init) }.first ?? ""
        return .tool(name: Self.agentToolNames[name] ?? name, detail: detail)
    }

    /// Why an interrupted reply ended. Only a stop the person asked for reads "Stopped";
    /// OpenCode's own reasons (`shutdown`, `superseded`, `inactivity`) say what happened.
    static func interruption(reason: String?) -> String {
        switch reason {
        case "shutdown": "OpenCode's server shut down before the reply finished."
        case "superseded": "OpenCode replaced this reply with a newer one."
        case "inactivity": "OpenCode stopped the reply after it went quiet for too long."
        default: "Stopped"
        }
    }

    mutating func consume(_ event: [String: Any]) -> [ChatEvent] {
        guard let type = event["type"] as? String,
              let data = event["data"] as? [String: Any],
              data["sessionID"] as? String == sessionID else { return [] }
        switch type {
        case "session.inbox.delivered":
            deliveredPrompts += 1
            guard deliveredPrompts > 1 else { return [] }
            usage = nil
            return turn.steered()
        case "session.step.ended":
            guard let tokens = data["tokens"] as? [String: Any] else { return [] }
            let cache = tokens["cache"] as? [String: Any] ?? [:]
            let read = Int(json: cache["read"]) ?? 0
            // OpenCode counts cache reads and writes, and reasoning, apart from input and output.
            let input = (Int(json: tokens["input"]) ?? 0) + read + (Int(json: cache["write"]) ?? 0)
            let output = (Int(json: tokens["output"]) ?? 0) + (Int(json: tokens["reasoning"]) ?? 0)
            var total = usage ?? TokenUsage(input: 0, output: 0, contextWindow: contextWindow)
            total.input += input
            total.cachedInput += read
            total.output += output
            total.context = input + output
            if let cost = data["cost"] as? Double ?? (data["cost"] as? Int).map(Double.init) { total.cost = (total.cost ?? 0) + cost }
            usage = total
            return [.usage(total)]
        case "session.text.started":
            // A new text part after a tool call starts a new paragraph.
            return turn.startParagraph()
        case "session.text.delta":
            return turn.append(data["delta"] as? String ?? "")
        case "session.reasoning.delta":
            guard let delta = data["delta"] as? String, !delta.isEmpty else { return [] }
            return [.thinking(delta)]
        case "session.tool.input.started":
            let name = data["name"] as? String ?? ""
            if let id = data["id"] as? String { toolNames[id] = name }
            if !isAgent, Self.allowedTools[name] == nil {
                turn.violation = "OpenCode tried to use a tool (\(name.isEmpty ? "unknown" : name)) that Reglance chats don't allow, so the reply was stopped."
            }
            return []
        case "session.tool.called":
            let name = (data["id"] as? String).flatMap { toolNames[$0] } ?? data["name"] as? String ?? ""
            guard let step = step(name: name, input: data["input"] as? [String: Any] ?? [:]) else {
                turn.violation = "OpenCode tried to use a tool (\(name.isEmpty ? "unknown" : name)) that Reglance chats don't allow, so the reply was stopped."
                return []
            }
            return [step]
        case "session.execution.succeeded":
            turn.isFinished = true
            return [.finished(sessionID: sessionID)]
        case "session.execution.failed":
            turn.isFinished = true
            turn.errorMessage = (data["error"] as? [String: Any])?["message"] as? String ?? "OpenCode couldn't answer."
            return []
        case "session.execution.interrupted":
            turn.isFinished = true
            droppedSteers = true
            turn.errorMessage = Self.interruption(reason: data["reason"] as? String)
            return []
        default:
            // An agent chat's requests are declined by its server (`declineQuestions`).
            if !isAgent, type.contains("permission") {
                turn.violation = "OpenCode asked for a permission Reglance chats don't grant, so the reply was stopped."
            }
            return []
        }
    }
}
