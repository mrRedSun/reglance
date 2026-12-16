import Foundation
import Synchronization

/// Helpers every backend uses to run its CLI as a child process.
enum Subprocess {
    /// Writing to a pipe whose reader exited (the CLI quit early or was cancelled) raises
    /// SIGPIPE, which would kill the app. Ignored, the write then just fails.
    static let ignoreBrokenPipe: Void = { signal(SIGPIPE, SIG_IGN) }()

    /// `inherited` with a PATH that also finds tools next to `executable` and in Homebrew,
    /// such as `node`: apps launched from Finder get a minimal PATH.
    static func environment(inherited: [String: String], executable: URL) -> [String: String] {
        var environment = inherited
        let extraPath = [executable.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"]
        environment["PATH"] = (extraPath + [environment["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        return environment
    }

    /// Pipe data as soon as it's written. (`FileHandle.bytes` buffers, which delays streaming.)
    static func chunks(of handle: FileHandle) -> AsyncStream<Data> {
        AsyncStream { continuation in
            handle.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    continuation.finish()
                } else {
                    continuation.yield(data)
                }
            }
        }
    }

    /// Newline-delimited output, one line at a time (without the newline) as it arrives.
    static func lines(of handle: FileHandle) -> AsyncStream<Data> {
        AsyncStream { continuation in
            let task = Task {
                var buffer = Data()
                for await chunk in chunks(of: handle) {
                    // The buffer so far has no newline: search only the new chunk, and drop
                    // finished lines once per chunk. A long line (a replayed image) then costs
                    // its length, not its length times its chunks.
                    var searchFrom = buffer.endIndex
                    buffer.append(chunk)
                    var lineStart = buffer.startIndex
                    while let newline = buffer[searchFrom...].firstIndex(of: UInt8(ascii: "\n")) {
                        continuation.yield(Data(buffer[lineStart..<newline]))
                        lineStart = newline + 1
                        searchFrom = lineStart
                    }
                    if lineStart != buffer.startIndex { buffer.removeSubrange(..<lineStart) }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func readAll(_ handle: FileHandle) async -> String {
        var data = Data()
        do { for try await byte in handle.bytes { data.append(byte) } } catch {}
        return String(decoding: data, as: UTF8.self)
    }
}

/// `Process` isn't Sendable; this only exposes `terminate()`, which is safe from any thread.
final class ProcessHandle: @unchecked Sendable {
    private let process: Process
    init(_ process: Process) { self.process = process }
    func terminate() { if process.isRunning { process.terminate() } }
}

/// A JSON object from `JSONSerialization`, handed from the reader task to one consumer.
struct SendableJSON: @unchecked Sendable {
    let value: [String: Any]
    init(_ value: [String: Any]) { self.value = value }
}

/// A JSON-RPC request or response id: integer or string, keeping its original JSON type.
enum RPCID: Hashable, Sendable {
    case int(Int)
    case string(String)

    init?(_ value: Any?) {
        switch value {
        case let string as String:
            self = .string(string)
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID():
            self = .int(number.intValue)
        default:
            return nil
        }
    }

    /// Numeric value when the id is an integer or a numeric string (e.g. `3` or `"3"`).
    var intValue: Int? {
        switch self {
        case .int(let int): int
        case .string(let string): Int(string)
        }
    }
}

/// One CLI subprocess speaking newline-delimited JSON-RPC 2.0 over stdio (used by Codex
/// and Antigravity). Responses to `request(...)` are matched by id; notifications, server
/// requests, and responses to `post(...)` arrive in order on `notifications` for a single
/// consumer. `terminate()` ends the process.
final class RPCProcess: @unchecked Sendable {
    private let name: String
    private let process: Process
    let handle: ProcessHandle
    private let stdin = Pipe()
    private let lock = NSLock()
    private var nextID = 1
    private var awaitedIDs: Set<Int> = []
    private var responses: [Int: [String: Any]] = [:]
    private var errorOutput = ""
    private let errorReader: Task<String, Never>
    private let notificationContinuation: AsyncStream<SendableJSON>.Continuation
    let notifications: AsyncStream<SendableJSON>

    init(name: String, executable: URL, workingDirectory: URL, arguments: [String]) throws {
        self.name = name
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

    /// Matches a response to a pending `request(...)`; notifications, server requests, and
    /// responses to `post(...)` stream in arrival order on `notifications`.
    private func receive(_ object: [String: Any], continuation: AsyncStream<SendableJSON>.Continuation) {
        if object["method"] == nil, let id = Self.rpcID(object) {
            let awaited = lock.withLock {
                guard awaitedIDs.remove(id) != nil else { return false }
                responses[id] = object
                return true
            }
            if awaited { return }
        }
        continuation.yield(SendableJSON(object))
    }

    static func rpcID(_ object: [String: Any]) -> Int? {
        RPCID(object["id"])?.intValue
    }

    /// A request from the server (it has both an id — integer or string — and a method),
    /// such as a permission or approval prompt.
    static func isServerRequest(_ object: [String: Any]) -> Bool {
        object["method"] != nil && RPCID(object["id"]) != nil
    }

    /// Sends a request and waits for its response.
    @discardableResult
    func request(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        let id = lock.withLock {
            defer { nextID += 1 }
            awaitedIDs.insert(nextID)
            return nextID
        }
        defer {
            lock.withLock {
                _ = awaitedIDs.remove(id)
                _ = responses.removeValue(forKey: id)
            }
        }
        send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        while true {
            try Task.checkCancellation()
            if let response = lock.withLock({ responses.removeValue(forKey: id) }) {
                return try Self.unwrap(response, name: name)
            }
            guard process.isRunning else {
                await waitForErrorOutput()
                if let response = lock.withLock({ responses.removeValue(forKey: id) }) {
                    return try Self.unwrap(response, name: name)
                }
                throw ChatError.failed(exitMessage)
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private static func unwrap(_ response: [String: Any], name: String) throws -> [String: Any] {
        if let error = response["error"] as? [String: Any] {
            throw ChatError.failed("\(name): \(error["message"] as? String ?? "the request failed").")
        }
        return response["result"] as? [String: Any] ?? [:]
    }

    /// Sends a request without awaiting the response; its response arrives on `notifications`
    /// in order with any notifications emitted while the server handles it.
    @discardableResult
    func post(_ method: String, params: [String: Any]) -> Int {
        let id = lock.withLock {
            defer { nextID += 1 }
            return nextID
        }
        send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        return id
    }

    /// Sends a JSON-RPC notification (no id, no response expected).
    func notify(_ method: String, params: [String: Any]) {
        send(["jsonrpc": "2.0", "method": method, "params": params])
    }

    /// Replies to a server request, echoing `id` with its original JSON type.
    func reply(to id: Any, result: [String: Any]) {
        send(["jsonrpc": "2.0", "id": id, "result": result])
    }

    /// Rejects a server request with a JSON-RPC error, echoing `id` with its original type.
    func replyError(to id: Any, code: Int, message: String) {
        send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    func send(_ object: [String: Any]) {
        guard var line = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        line.append(UInt8(ascii: "\n"))
        try? stdin.fileHandleForWriting.write(contentsOf: line)
    }

    /// Why the process ended, from its stderr when it said anything.
    var exitMessage: String {
        let detail = lock.withLock { errorOutput }.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastLine = detail.split(whereSeparator: \.isNewline).last.map(String.init)
        return lastLine.map { "\(name) stopped: \($0)" } ?? "\(name) stopped unexpectedly."
    }

    func terminate() {
        notificationContinuation.finish()
        handle.terminate()
    }

    deinit { terminate() }
}

/// Finds a CLI binary. Apps launched from Finder don't inherit the shell PATH, so check
/// the usual install locations first, then ask an interactive login shell once.
public enum CLILocator {
    private static let shellCache = Mutex<[String: URL]>([:])
    public static func executableURL(named name: String, candidates: [String]) -> URL? {
        if let path = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
            return URL(filePath: path)
        }
        return loginShellLookup(name)
    }

    static func loginShellLookup(_ name: String, shell: String = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh") -> URL? {
        shellCache.withLock { cache in
            let key = shell + ":" + name
            if let cached = cache[key], FileManager.default.isExecutableFile(atPath: cached.path) { return cached }
            cache[key] = nil

            // A file, not a pipe: noisy startup files can't fill stdout and block the shell,
            // and a child holding stdout open can't keep the lookup alive after its timeout.
            let outputURL = FileManager.default.temporaryDirectory.appending(path: "reglance-lookup-\(UUID().uuidString)")
            guard FileManager.default.createFile(atPath: outputURL.path, contents: nil,
                                                 attributes: [.posixPermissions: 0o600]),
                  let output = try? FileHandle(forWritingTo: outputURL) else { return nil }
            defer {
                try? output.close()
                try? FileManager.default.removeItem(at: outputURL)
            }
            let process = Process()
            process.executableURL = URL(filePath: shell)
            process.arguments = ["-l", "-i", "-c", "command -v \"$1\"", "reglance-cli-lookup", name]
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.standardInput = FileHandle.nullDevice
            let ended = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in ended.signal() }
            guard (try? process.run()) != nil else { return nil }
            guard ended.wait(timeout: .now() + 3) == .success else {
                if process.isRunning { process.terminate() }
                return nil
            }
            let data = (try? Data(contentsOf: outputURL)) ?? Data()
            let path = String(decoding: data, as: UTF8.self)
                .split(whereSeparator: \.isNewline).last
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            guard process.terminationStatus == 0, path.hasPrefix("/"),
                  FileManager.default.isExecutableFile(atPath: path) else { return nil }
            let url = URL(filePath: path)
            cache[key] = url
            return url
        }
    }
}
