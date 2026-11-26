import Foundation
import Testing
@testable import ChatCore

private func shellFixture(_ body: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let shell = directory.appending(path: "shell")
    try ("#!/bin/sh\n" + body).write(to: shell, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: shell.path)
    return shell
}

@Test func shellLookupReadsInteractiveStartupFiles() throws {
    let shell = try shellFixture("for arg in \"$@\"; do if [ \"$arg\" = '-i' ]; then echo /bin/sh; exit 0; fi; done\nexit 1\n")
    defer { try? FileManager.default.removeItem(at: shell.deletingLastPathComponent()) }
    #expect(CLILocator.loginShellLookup("fixture", shell: shell.path) == URL(filePath: "/bin/sh"))
}

@Test func shellLookupCachesTheExecutable() throws {
    let shell = try shellFixture("echo lookup >> \"$0.calls\"\necho /bin/sh\n")
    defer { try? FileManager.default.removeItem(at: shell.deletingLastPathComponent()) }
    for _ in 0..<3 {
        #expect(CLILocator.loginShellLookup("fixture", shell: shell.path) == URL(filePath: "/bin/sh"))
    }
    let calls = try String(contentsOfFile: shell.path + ".calls", encoding: .utf8)
    #expect(calls.split(whereSeparator: \.isNewline).count == 1)
}

@Test func shellLookupDoesNotWaitForeverForStartup() throws {
    let shell = try shellFixture("/bin/sleep 4\necho /bin/sh\n")
    defer { try? FileManager.default.removeItem(at: shell.deletingLastPathComponent()) }
    let start = ContinuousClock.now
    #expect(CLILocator.loginShellLookup("fixture", shell: shell.path) == nil)
    #expect(start.duration(to: .now) < .seconds(3.8))
}
