import Foundation
import Testing
@testable import ChatCore

@Test func agentChatsNeverWaitForUnsupportedPrompts() {
    for permissions in [AgentPermissions.auto, .bypass] {
        let args = ClaudeClient.arguments(model: "model", resume: nil, agent: permissions)
        let index = args.firstIndex(of: "--permission-prompts")
        #expect(index.map { args[$0 + 1] } == "none")
    }
}

@Test func codexWaitsForStderrWhenStdoutClosesFirst() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let server = try CodexServer(executable: URL(filePath: "/bin/sh"), workingDirectory: directory,
                                 arguments: ["-c", "exec 1>&-; /bin/sleep 0.1; printf 'invalid test config\\n' >&2"])
    defer { server.terminate() }
    for await _ in server.notifications {}
    #expect(server.exitMessage == "Codex stopped: invalid test config")
}

@Test func codexRequestKeepsTheExitReason() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let server = try CodexServer(executable: URL(filePath: "/bin/sh"), workingDirectory: directory,
                                 arguments: ["-c", "printf 'invalid test config\\n' >&2"])
    defer { server.terminate() }
    do {
        try await server.handshake()
        Issue.record("The fixture should exit without answering.")
    } catch {
        #expect(error.localizedDescription == "Codex stopped: invalid test config")
    }
}
