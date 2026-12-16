import Foundation

/// The `agy` CLI (Google Antigravity) as a chat backend, through `agy acp` (see
/// `AntigravityClient`).
public enum AntigravityBackend: BackendDescriptor {
    public static let displayName = "Antigravity"
    public static let workdirName = "AntigravityWorkdir"
    public static let notFoundMessage =
        "Couldn't find the agy CLI. Install Antigravity (`brew install --cask antigravity-cli`) and run `agy login` in a terminal to sign in."

    public static func makeClient() -> any ChatStreamingClient { AntigravityClient() }

    public static func executableURL() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return CLILocator.executableURL(named: "agy", candidates: [
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "\(home)/.local/bin/agy",
        ])
    }

    /// The picker's models, from `agy models`. Read-only; nothing is sent to a model.
    /// Nil when `agy` isn't installed or the call fails.
    public static func models() async -> [ModelOption]? {
        await Task.detached {
            guard let executable = executableURL() else { return nil }
            let workingDirectory = AppPaths.workdir(for: .antigravity)
            try? FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
            let process = Process()
            process.executableURL = executable
            process.arguments = ["models"]
            process.currentDirectoryURL = workingDirectory
            process.environment = Subprocess.environment(inherited: ProcessInfo.processInfo.environment, executable: executable)
            let stdout = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = stdout
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            // Don't let a stuck CLI hold the picker.
            let watchdog = Task {
                try await Task.sleep(for: .seconds(20))
                if process.isRunning { process.terminate() }
            }
            let output = await Subprocess.readAll(stdout.fileHandleForReading)
            watchdog.cancel()
            process.waitUntilExit()
            guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
            let options = modelOptions(fromOutput: output)
            return options.isEmpty ? nil : options
        }.value
    }

    public static func doctor() async -> DoctorReport {
        await AntigravityDoctor.run(executable: Task.detached { executableURL() }.value)
    }

    /// Maps `agy models` output (`slug<TAB>Display name` per line) to picker options. Pure,
    /// so tests cover it without a CLI. Effort variants such as `gemini-4-neon-high` /
    /// `Gemini 4 Neon (High)` are grouped into one option (`gemini-4-neon`, "Gemini 4 Neon")
    /// with efforts in canonical order; levels `Effort` lacks (such as `none`) are dropped.
    static func modelOptions(fromOutput output: String) -> [ModelOption] {
        struct Entry {
            let id: String
            let name: String
            var efforts: Set<Effort> = []
        }
        var order: [String] = []
        var entries: [String: Entry] = [:]
        for rawLine in output.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let slug = line[..<tab].trimmingCharacters(in: .whitespaces)
            let displayName = line[line.index(after: tab)...].trimmingCharacters(in: .whitespaces)
            guard !slug.isEmpty, !displayName.isEmpty else { continue }

            let parsed = splitEffortVariant(slug: slug, displayName: displayName)
            if entries[parsed.id] == nil {
                order.append(parsed.id)
                entries[parsed.id] = Entry(id: parsed.id, name: parsed.name)
            }
            if let effort = parsed.effort {
                entries[parsed.id]?.efforts.insert(effort)
            }
        }
        return order.compactMap { id in
            guard let entry = entries[id] else { return nil }
            let sortedEfforts = Effort.allCases.filter { $0 != .automatic && entry.efforts.contains($0) }
            return ModelOption(model: ChatModel(backend: .antigravity, id: entry.id),
                               name: entry.name,
                               detail: "",
                               efforts: [.automatic] + sortedEfforts)
        }
    }

    /// Strips a trailing `(Low|Medium|High|XHigh|Max|None|Minimal)` from `displayName` when
    /// `slug` ends in the matching `-<effort>` suffix. Non-effort parentheticals such as
    /// `Orchestrator (Neon)` stay intact as their own model.
    private static func splitEffortVariant(slug: String, displayName: String) -> (id: String, name: String, effort: Effort?) {
        let pattern = /\s+\((Low|Medium|High|XHigh|Max|None|Minimal)\)$/
        guard let match = displayName.firstMatch(of: pattern) else {
            return (slug, displayName, nil)
        }
        let suffix = match.output.1.lowercased()
        let slugSuffix = "-" + suffix
        guard slug.lowercased().hasSuffix(slugSuffix), slug.count > slugSuffix.count else {
            return (slug, displayName, nil)
        }
        let baseID = String(slug.dropLast(slugSuffix.count))
        let baseName = String(displayName[..<match.range.lowerBound])
        let effort = Effort(rawValue: suffix).flatMap { $0 == .automatic ? nil : $0 }
        return (baseID, baseName, effort)
    }
}

/// Checks that the optional Antigravity CLI is installed and signed in, using only
/// read-only commands (`--version`, `login --status`).
public enum AntigravityDoctor {
    public typealias Runner = ClaudeDoctor.Runner

    public static func run(executable: URL?, runner: @escaping Runner = defaultRunner) async -> DoctorReport {
        guard let executable else {
            // A warning, not a failure: Antigravity chats are opt-in.
            return DoctorReport(checks: [DoctorCheck(
                title: "Antigravity CLI", status: .warning,
                detail: "Not found. Install Antigravity (`brew install --cask antigravity-cli`) and run `agy login` in Terminal to sign in, or keep using Claude."
            )], fullReport: nil)
        }
        async let version = runner(executable, ["--version"])
        async let login = runner(executable, ["login", "--status"])
        return DoctorReport(checks: [
            DoctorCheck(title: "Antigravity CLI", status: .ok, detail: executable.path),
            versionCheck(await version),
            signInCheck(await login),
        ], fullReport: nil)
    }

    /// Runs `agy` in its chat folder with a time limit, without Claude Code's settings variables.
    public static let defaultRunner: Runner = { executable, arguments in
        await Task.detached {
            let directory = AppPaths.workdir(for: .antigravity)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            process.currentDirectoryURL = directory
            process.environment = Subprocess.environment(inherited: ProcessInfo.processInfo.environment, executable: executable)
            let output = Pipe()
            process.standardOutput = output
            process.standardError = output
            process.standardInput = FileHandle.nullDevice
            do { try process.run() } catch { return nil }
            let handle = ProcessHandle(process)
            DispatchQueue.global().asyncAfter(deadline: .now() + 30) { handle.terminate() }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationReason == .exit else { return nil }
            return ClaudeDoctor.CommandResult(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
        }.value
    }

    private static func versionCheck(_ result: ClaudeDoctor.CommandResult?) -> DoctorCheck {
        let line = result?.output.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        guard let result, result.status == 0, !line.isEmpty else {
            return DoctorCheck(title: "Version", status: .failed, detail: "`agy --version` didn't run. Reinstall Antigravity.")
        }
        return DoctorCheck(title: "Version", status: .ok, detail: line.trimmingCharacters(in: .whitespaces))
    }

    private static func signInCheck(_ result: ClaudeDoctor.CommandResult?) -> DoctorCheck {
        guard let result else {
            return DoctorCheck(title: "Sign-in", status: .warning, detail: "Couldn't read the sign-in status.")
        }
        guard result.status == 0 else {
            return DoctorCheck(title: "Sign-in", status: .failed, detail: "Not signed in. Run `agy login` in Terminal to sign in.")
        }
        let method = ["Google OAuth", "API key", "Vertex AI"].first { result.output.localizedCaseInsensitiveContains($0) }
        return DoctorCheck(title: "Sign-in", status: .ok, detail: method ?? "Signed in")
    }
}
