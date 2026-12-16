import Foundation
import Testing
@testable import ChatCore

private func jsonObject(_ line: String) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: Data(line.utf8)) as! [String: Any]
}

@discardableResult
private func consume(_ lines: [String], into parser: inout AntigravityStreamParser) -> [ChatEvent] {
    lines.compactMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
        .flatMap { parser.consume($0) }
}

// MARK: - Model list parsing

@Test func agyModelsGroupsEffortVariantsInCanonicalOrder() {
    let sample = """
        Fetching available models...
        gemini-4-neon-high\tGemini 4 Neon (High)
        gemini-4-neon-xhigh\tGemini 4 Neon (XHigh)
        gemini-4-neon-medium\tGemini 4 Neon (Medium)
        gemini-4-neon-low\tGemini 4 Neon (Low)
        gemini-4-neon-none\tGemini 4 Neon (None)
        gemini-pro-orchestrator-neon\tOrchestrator (Neon)
        gemini-pro-orchestrator\tOrchestrator (Carbon)
        claude-opus-5-5-low\tClaude Opus 5.5 (Low)
        claude-opus-5-5-high\tClaude Opus 5.5 (High)
        claude-opus-5-5-max\tClaude Opus 5.5 (Max)
        claude-opus-5-5-minimal\tClaude Opus 5.5 (Minimal)
        """
    let options = AntigravityBackend.modelOptions(fromOutput: sample)
    #expect(options.map(\.model) == [
        ChatModel(backend: .antigravity, id: "gemini-4-neon"),
        ChatModel(backend: .antigravity, id: "gemini-pro-orchestrator-neon"),
        ChatModel(backend: .antigravity, id: "gemini-pro-orchestrator"),
        ChatModel(backend: .antigravity, id: "claude-opus-5-5"),
    ])
    #expect(options[0].name == "Gemini 4 Neon")
    #expect(options[0].detail.isEmpty)
    // None is dropped because Effort lacks it; remaining efforts are in canonical order.
    #expect(options[0].efforts == [.automatic, .low, .medium, .high, .xhigh])

    // Non-effort parentheticals stay intact as their own models with Automatic only.
    #expect(options[1].name == "Orchestrator (Neon)")
    #expect(options[1].efforts == [.automatic])
    #expect(options[2].name == "Orchestrator (Carbon)")
    #expect(options[2].efforts == [.automatic])

    #expect(options[3].name == "Claude Opus 5.5")
    #expect(options[3].efforts == [.automatic, .minimal, .low, .high, .max])
}

@Test func agyModelsIgnoresPreambleAndEmptyOutput() {
    #expect(AntigravityBackend.modelOptions(fromOutput: "Fetching available models...\n").isEmpty)
    #expect(AntigravityBackend.modelOptions(fromOutput: "").isEmpty)
}

// MARK: - Notification and prompt response parsing

@Test func agyMapsMessageChunksAndSplitsParagraphWhenMessageIDChanges() throws {
    var parser = AntigravityStreamParser()
    let events = consume([
        #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"First "},"messageId":"step-1"}}}"#,
        #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"part."},"messageId":"step-1"}}}"#,
        #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"tc-1","name":"search_web","args":{"query":"swift 6.2"},"status":"in_progress","kind":"search"}}}"#,
        #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"tool_call_update","toolCallId":"tc-1","status":"completed"}}}"#,
        #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Second part."},"messageId":"step-3"}}}"#,
    ], into: &parser)
    let finished = parser.consumePromptResponse(try jsonObject(#"{"jsonrpc":"2.0","id":5,"result":{"stopReason":"end_turn","usage":{}}}"#),
                                                sessionID: "ses-1")

    #expect(parser.text == "First part.\n\nSecond part.")
    #expect(events.contains(.text("\n\n")))
    #expect(events.contains(.tool(name: "WebSearch", detail: "swift 6.2")))
    #expect(parser.isFinished)
    #expect(parser.errorMessage == nil)
    #expect(finished == [.finished(sessionID: "ses-1")])
}

@Test func agyMapsThoughtChunksAndIgnoresMetadataUpdates() {
    var parser = AntigravityStreamParser()
    let events = consume([
        #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"available_commands_update","commands":[]}}}"#,
        #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"config_option_update","configOptions":[]}}}"#,
        #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"session_info_update","title":"Test"}}}"#,
        #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Thinking..."},"messageId":"t-1"}}}"#,
        #"{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"Answer"},"messageId":"m-1"}}}"#,
    ], into: &parser)

    #expect(events == [.thinking("Thinking..."), .text("Answer")])
    #expect(parser.text == "Answer")
}

@Test func agyHandlesCancelledAndErrorPromptResponses() throws {
    var cancelled = AntigravityStreamParser()
    let cancelEvents = cancelled.consumePromptResponse(
        try jsonObject(#"{"jsonrpc":"2.0","id":5,"result":{"stopReason":"cancelled"}}"#),
        sessionID: "ses-1"
    )
    #expect(cancelEvents.isEmpty)
    #expect(cancelled.isFinished)
    #expect(cancelled.errorMessage == "Stopped")

    var errored = AntigravityStreamParser()
    let errorEvents = errored.consumePromptResponse(
        try jsonObject(#"{"jsonrpc":"2.0","id":5,"error":{"code":-32000,"message":"Quota exceeded"}}"#),
        sessionID: "ses-1"
    )
    #expect(errorEvents.isEmpty)
    #expect(errored.isFinished)
    #expect(errored.errorMessage == "Quota exceeded")
}

@Test func agyMapsToolCallsInAgentMode() {
    var parser = AntigravityStreamParser(isAgent: true)
    let events = consume([
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"1","name":"search_web","args":{"query":"swift testing"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"2","name":"read_url_content","args":{"Url":"https://swift.org/blog/"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"3","name":"run_command","args":{"CommandLine":"swift test\necho done"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"4","name":"read_file","args":{"Path":"/tmp/a.swift"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"5","name":"view_file","args":{"Path":"/tmp/b.swift"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"6","name":"write_to_file","args":{"TargetFile":"/tmp/c.swift"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"7","name":"replace_file_content","args":{"TargetFile":"/tmp/d.swift"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"8","name":"multi_replace_file_content","args":{"TargetFile":"/tmp/e.swift"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"9","name":"grep_search","args":{"Query":"Antigravity"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"10","name":"list_dir","args":{"DirectoryPath":"/tmp"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"11","name":"invoke_subagent","args":{"Role":"Researcher"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call_update","toolCallId":"11","status":"completed"}}}"#,
    ], into: &parser)

    #expect(parser.violation == nil)
    #expect(events == [
        .tool(name: "WebSearch", detail: "swift testing"),
        .tool(name: "WebFetch", detail: "https://swift.org/blog/"),
        .tool(name: "Bash", detail: "swift test"),
        .tool(name: "Read", detail: "/tmp/a.swift"),
        .tool(name: "Read", detail: "/tmp/b.swift"),
        .tool(name: "Edit", detail: "/tmp/c.swift"),
        .tool(name: "Edit", detail: "/tmp/d.swift"),
        .tool(name: "Edit", detail: "/tmp/e.swift"),
        .tool(name: "grep_search", detail: "Antigravity"),
        .tool(name: "list_dir", detail: "/tmp"),
        .tool(name: "Agent", detail: "Researcher"),
    ])
}

@Test func agyMapsSubagentsToImageAndAgentSteps() {
    var parser = AntigravityStreamParser(isAgent: true)
    let events = consume([
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"1","name":"invoke_subagent","args":{"TypeName":"image-generator","Role":"Image Editor","Prompt":"Edit the uploaded photo at /Users/a/.gemini/brain/s/.user_uploaded/uploaded_media_1.png so that the dog looks happier. Keep lighting natural."}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"2","name":"invoke_subagent","args":{"TypeName":"image-generator","Role":"Image Editor"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"3","name":"invoke_subagent","args":{"TypeName":"image-generator"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"4","name":"invoke_subagent","args":{"TypeName":"self","Role":"Image Upscaler","Prompt":"Upscale the dog photo"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"5","name":"invoke_subagent","args":{"TypeName":"research","Role":"Codebase Researcher","Prompt":"Find markdown parser"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"6","name":"invoke_subagent","args":{"TypeName":"research","Prompt":"Search for all tests\nIgnore fixtures"}}}}"#,
    ], into: &parser)

    #expect(parser.violation == nil)
    #expect(events == [
        .tool(name: "Image", detail: "Edit the uploaded photo at /Users/a/.gemini/brain/s/.user_uploaded/uploaded_media_1.png so that the dog looks happier."),
        .tool(name: "Image", detail: "Editing image"),
        .tool(name: "Image", detail: "Generating image"),
        .tool(name: "Image", detail: "Upscale the dog photo"),
        .tool(name: "Agent", detail: "Codebase Researcher"),
        .tool(name: "Agent", detail: "Search for all tests"),
    ])
}

@Test func agyOrdinaryChatRejectsDisallowedToolsAndAllowsWebTools() {
    for disallowed in ["run_command", "read_file", "view_file", "write_to_file", "replace_file_content",
                       "list_dir", "grep_search", "find_by_name", "browser_open", "invoke_subagent"] {
        var parser = AntigravityStreamParser()
        let events = consume([
            #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"x","name":"\#(disallowed)","args":{}}}}"#,
        ], into: &parser)
        #expect(events.isEmpty)
        #expect(parser.violation?.contains(disallowed) == true, "\(disallowed)")
    }

    var parser = AntigravityStreamParser()
    let allowedEvents = consume([
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"1","name":"search_web","args":{"query":"news"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"2","name":"read_url_content","args":{"url":"https://example.com"}}}}"#,
        #"{"method":"session/update","params":{"update":{"sessionUpdate":"tool_call","toolCallId":"3","name":"manage_task","args":{"Action":"list"}}}}"#,
    ], into: &parser)
    #expect(parser.violation == nil)
    #expect(allowedEvents == [
        .tool(name: "WebSearch", detail: "news"),
        .tool(name: "WebFetch", detail: "https://example.com"),
    ])
}

// MARK: - Lockdown agent files

@Test func agyLockdownAgentFileRestrictsToolsAndIncludesSystemPrompt() throws {
    let prompt = "You are Antigravity, answering in a small floating chat window."
    let content = AntigravityLockdown.chatAgentContent(systemPrompt: prompt)
    #expect(content.hasPrefix("---\n"))
    #expect(content.contains("name: reglance\n"))
    #expect(content.contains("  - search_web\n"))
    #expect(content.contains("  - read_url_content\n"))
    #expect(content.contains("mainAgent: true\n"))
    #expect(content.contains("subagent: false\n"))
    #expect(content.contains("excludeDefaultComponents: true\n"))
    #expect(content.contains("mcpServers: []\n"))
    #expect(content.contains("skills: []\n"))
    #expect(content.hasSuffix("---\n" + prompt))

    let titleContent = AntigravityLockdown.titleAgentContent()
    #expect(titleContent.contains("name: reglance-title\n"))
    #expect(titleContent.contains("tools: []\n"))
    #expect(titleContent.contains("excludeDefaultComponents: true\n"))
    #expect(titleContent.hasSuffix("---\n" + SystemPrompt.titleInstructions))

    let dir = FileManager.default.temporaryDirectory.appending(path: "agy-lockdown-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    try AntigravityLockdown.writeAgent(named: AntigravityLockdown.chatAgentName, content: content, in: dir)
    let file = dir.appending(path: ".agents/agents/reglance.md")
    #expect(try String(contentsOf: file, encoding: .utf8) == content)
}

// MARK: - Launch arguments, sessions, attachments, permission refusals

@Test func agyArgumentsAndSessionParamsReflectMode() {
    #expect(AntigravityClient.arguments(agent: nil) == ["acp", "--agent", "reglance"])
    #expect(AntigravityClient.arguments(agent: .auto) == ["acp"])
    #expect(AntigravityClient.arguments(agent: .bypass) == ["acp", "--dangerously-skip-permissions"])

    let folder = URL(filePath: "/tmp/work")
    let chatNew = AntigravityClient.sessionParams(cwd: folder, resume: nil, systemPromptAppend: nil)
    #expect(chatNew["cwd"] as? String == "/tmp/work")
    #expect((chatNew["mcpServers"] as? [Any])?.isEmpty == true)
    #expect(chatNew["sessionId"] == nil)
    #expect(chatNew["_meta"] == nil)

    let agentFork = AntigravityClient.sessionParams(cwd: folder, resume: "ses-prev", systemPromptAppend: "Widgets.")
    #expect(agentFork["sessionId"] as? String == "ses-prev")
    let meta = agentFork["_meta"] as? [String: Any]
    let agy = meta?["antigravity"] as? [String: Any]
    let systemPrompt = agy?["systemPrompt"] as? [String: Any]
    #expect(systemPrompt?["append"] as? String == "Widgets.")
}

@Test func agyPromptBlocksEncodeBase64ImagesAndDetectPDFs() {
    let png = Data([0x89, 0x50, 0x4E, 0x47])
    let blocks = AntigravityClient.promptBlocks([
        .text("Describe this"),
        .image(mediaType: "image/png", data: png),
    ])
    #expect(blocks.count == 2)
    #expect(blocks[0]["type"] as? String == "text")
    #expect(blocks[0]["text"] as? String == "Describe this")
    #expect(blocks[1]["type"] as? String == "image")
    #expect(blocks[1]["mimeType"] as? String == "image/png")
    #expect(blocks[1]["data"] as? String == png.base64EncodedString())

    #expect(!AntigravityClient.containsPDF([.text("hi"), .image(mediaType: "image/png", data: png)]))
    #expect(AntigravityClient.containsPDF([.document(mediaType: "application/pdf", data: Data(), title: "a.pdf")]))
}

@Test func agyRefusesPermissionsAndEchoesOriginalIDType() throws {
    // String id with reject_once option
    let stringReq = try jsonObject(#"""
        {"jsonrpc":"2.0","id":"1","method":"session/request_permission","params":{"toolCall":{"name":"run_command"},"options":[{"optionId":"allow","kind":"allow_once"},{"optionId":"deny","kind":"reject_once"}]}}
        """#)
    let stringReply = try #require(AntigravityClient.serverRequestReply(for: stringReq))
    let stringJSON = String(decoding: try JSONSerialization.data(withJSONObject: stringReply), as: UTF8.self)
    #expect(stringJSON.contains(#""id":"1""#))
    let outcome1 = ((stringReply["result"] as? [String: Any])?["outcome"] as? [String: Any])
    #expect(outcome1?["outcome"] as? String == "selected")
    #expect(outcome1?["optionId"] as? String == "deny")

    // Int id without reject option falls back to cancelled
    let intReq = try jsonObject(#"""
        {"jsonrpc":"2.0","id":9,"method":"session/request_permission","params":{"options":[{"optionId":"allow","kind":"allow_once"}]}}
        """#)
    let intReply = try #require(AntigravityClient.serverRequestReply(for: intReq))
    let intJSON = String(decoding: try JSONSerialization.data(withJSONObject: intReply), as: UTF8.self)
    #expect(intJSON.contains(#""id":9"#))
    let outcome2 = ((intReply["result"] as? [String: Any])?["outcome"] as? [String: Any])
    #expect(outcome2?["outcome"] as? String == "cancelled")

    // Unknown server request returns JSON-RPC -32601 with original string id
    let unknownReq = try jsonObject(#"{"jsonrpc":"2.0","id":"req-7","method":"fs/read_text_file","params":{}}"#)
    let unknownReply = try #require(AntigravityClient.serverRequestReply(for: unknownReq))
    let unknownJSON = String(decoding: try JSONSerialization.data(withJSONObject: unknownReply), as: UTF8.self)
    #expect(unknownJSON.contains(#""id":"req-7""#))
    let err = unknownReply["error"] as? [String: Any]
    #expect(err?["code"] as? Int == -32601)
}

// MARK: - Doctor

private func fakeRunner(_ answers: [String: ClaudeDoctor.CommandResult?]) -> ClaudeDoctor.Runner {
    { _, arguments in answers[arguments.joined(separator: " ")] ?? nil }
}

private let agy = URL(filePath: "/opt/homebrew/bin/agy")

@Test func agyDoctorWarnsWhenNotInstalled() async {
    let report = await AntigravityDoctor.run(executable: nil, runner: { _, _ in
        Issue.record("ran a command"); return nil
    })
    #expect(report.checks.map(\.status) == [.warning])
    #expect(report.checks[0].detail.contains("brew install --cask antigravity-cli"))
    #expect(report.checks[0].detail.contains("agy login"))
}

@Test func agyDoctorPassesWhenSignedIn() async {
    let report = await AntigravityDoctor.run(executable: agy, runner: fakeRunner([
        "--version": .init(status: 0, output: "1.5.31\n"),
        "login --status": .init(status: 0, output: "Signed in as user@example.com (Google OAuth).\n"),
    ]))
    #expect(report.checks.map(\.status) == [.ok, .ok, .ok])
    #expect(report.checks[0].detail == agy.path)
    #expect(report.checks[1].detail == "1.5.31")
    #expect(report.checks[2].detail == "Google OAuth")
}

@Test func agyDoctorFlagsSignedOut() async {
    let report = await AntigravityDoctor.run(executable: agy, runner: fakeRunner([
        "--version": .init(status: 0, output: "1.5.31\n"),
        "login --status": .init(status: 1, output: "Not signed in.\n"),
    ]))
    #expect(report.checks[2].status == .failed)
    #expect(report.checks[2].detail.contains("agy login"))
}

// MARK: - Shared RPCProcess (string ids and ordered posted-request responses)

@Test func rpcProcessDeliversNotificationsAndPostedResponseInOrder() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "rpc-test-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    // Reads request 1 (initialize) and replies; reads posted request 2 (session/prompt),
    // emits a notification, a server request with string id "s1", waits for its reply,
    // then emits the final response for id 2.
    let script = #"""
        read line1
        printf '{"jsonrpc":"2.0","id":1,"result":{"ok":true}}\n'
        read line2
        printf '{"jsonrpc":"2.0","method":"session/update","params":{"update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"hi"},"messageId":"m1"}}}\n'
        printf '{"jsonrpc":"2.0","id":"s1","method":"session/request_permission","params":{"options":[{"optionId":"deny","kind":"reject_once"}]}}\n'
        read permReply
        printf '{"jsonrpc":"2.0","id":2,"result":{"stopReason":"end_turn"}}\n'
        """#
    let rpc = try RPCProcess(name: "Antigravity", executable: URL(filePath: "/bin/sh"),
                             workingDirectory: directory, arguments: ["-c", script])
    defer { rpc.terminate() }

    let initResult = try await rpc.request("initialize", params: [:])
    #expect(initResult["ok"] as? Bool == true)

    let promptID = rpc.post("session/prompt", params: [:])
    var parser = AntigravityStreamParser()
    var repliedToPermission = false
    for await message in rpc.notifications {
        let obj = message.value
        if RPCProcess.isServerRequest(obj) {
            if let reply = AntigravityClient.serverRequestReply(for: obj) {
                rpc.send(reply)
                repliedToPermission = true
            }
            continue
        }
        if obj["method"] == nil, RPCProcess.rpcID(obj) == promptID {
            _ = parser.consumePromptResponse(obj, sessionID: "s")
            break
        }
        _ = parser.consume(obj)
    }
    #expect(repliedToPermission)
    #expect(parser.text == "hi")
    #expect(parser.isFinished)
    #expect(parser.errorMessage == nil)
}
