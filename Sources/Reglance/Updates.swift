import AppKit
import ChatCore
import Observation

/// A dotted version such as 0.10.0, compared part by part (0.10.0 is newer than 0.9.0).
struct AppVersion: Comparable, CustomStringConvertible {
    let parts: [Int]

    init?(_ string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        self.parts = parts.map { $0! }
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        for index in 0..<max(lhs.parts.count, rhs.parts.count) {
            let left = index < lhs.parts.count ? lhs.parts[index] : 0
            let right = index < rhs.parts.count ? rhs.parts[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
}

/// The running app as Homebrew installed it: `<prefix>/Cellar/reglance/<version>/ReGlance.app`.
/// Homebrew builds ReGlance from source, so updating means `brew upgrade`.
struct HomebrewInstall: Equatable {
    let prefix: URL
    /// This version's own bundle, with links resolved.
    let app: URL

    /// Nil for a copy Homebrew didn't install (a local build) and for a `--HEAD` install,
    /// which `brew upgrade` doesn't move to a release.
    init?(bundleURL: URL) {
        let path = bundleURL.resolvingSymlinksInPath().path
        guard let match = path.wholeMatch(of: /(.+)\/Cellar\/reglance\/([^\/]+)\/ReGlance\.app\/?/),
              AppVersion(String(match.2)) != nil else { return nil }
        prefix = URL(filePath: String(match.1))
        app = URL(filePath: path)
    }

    var brew: URL { prefix.appending(path: "bin/brew") }
    /// Homebrew's link to the newest installed version. It survives upgrades.
    var linkedApp: URL { prefix.appending(path: "opt/reglance/ReGlance.app") }

    /// The version the link points at. Newer than the running app once an upgrade is installed.
    func linkedVersion() -> AppVersion? {
        let link = prefix.appending(path: "opt/reglance").path
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: link) else { return nil }
        return AppVersion(URL(filePath: target).lastPathComponent)
    }
}

/// Where installed copies learn about releases: the formula on `main`, the same file
/// `brew upgrade` installs from. A release's tag can exist before the formula points at it
/// (scripts/release.sh sets the checksum second), so the tags aren't checked.
enum ReleaseFeed {
    static let formulaURL = URL(string: "https://raw.githubusercontent.com/mrRedSun/reglance/main/Formula/reglance.rb")!

    /// The version of the formula's tarball: `url ".../tags/v0.9.0.tar.gz"` → 0.9.0.
    static func version(inFormula formula: String) -> AppVersion? {
        guard let match = formula.firstMatch(of: /\n\s*url\s+"[^"]*\/v(\d+(?:\.\d+)*)\.tar\.gz"/) else { return nil }
        return AppVersion(String(match.1))
    }

    static func latestVersion() async throws -> AppVersion {
        var request = URLRequest(url: formulaURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.setValue("ReGlance", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let version = version(inFormula: String(decoding: data, as: UTF8.self)) else {
            throw UpdateError("Couldn't read the latest version from GitHub.")
        }
        return version
    }
}

struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Keeps a Homebrew install up to date. Once a day it reads the latest version; when it's
/// newer, it runs `brew upgrade` (automatically, unless that's turned off in Settings) and
/// offers a restart. It never restarts on its own, so a reply in progress isn't cut off. A
/// copy that isn't a Homebrew install doesn't check.
@MainActor
@Observable
final class Updater {
    enum Status: Equatable {
        case idle
        case checking
        case upToDate
        case available(AppVersion)
        case installing(AppVersion)
        /// Installed; a restart runs it.
        case ready(AppVersion)
        case failed(String)
    }

    static let autoInstallKey = "installUpdatesAutomatically"
    private static let lastCheckKey = "lastUpdateCheck"
    static let checkInterval: TimeInterval = 24 * 60 * 60

    private(set) var status = Status.idle
    /// Nil when this copy can't update itself.
    let install: HomebrewInstall?
    let runningVersion: AppVersion?

    private let defaults: UserDefaults
    private let latestVersion: () async throws -> AppVersion
    private let runBrew: ([String]) async throws -> Void
    private let linkedVersion: () -> AppVersion?
    private let relaunch: () -> Void
    private var timer: Timer?

    init(install: HomebrewInstall?, runningVersion: AppVersion?,
         defaults: UserDefaults = Preferences.store,
         latestVersion: @escaping () async throws -> AppVersion = ReleaseFeed.latestVersion,
         runBrew: (([String]) async throws -> Void)? = nil,
         linkedVersion: (() -> AppVersion?)? = nil,
         relaunch: (() -> Void)? = nil) {
        self.install = runningVersion == nil ? nil : install
        self.runningVersion = runningVersion
        self.defaults = defaults
        self.latestVersion = latestVersion
        self.runBrew = runBrew ?? { arguments in
            guard let install else { throw UpdateError("ReGlance wasn't installed with Homebrew.") }
            try await Homebrew.run(install.brew, arguments)
        }
        self.linkedVersion = linkedVersion ?? { install?.linkedVersion() }
        self.relaunch = relaunch ?? { install.map { Self.relaunch(into: $0.linkedApp) } }
    }

    /// The running app. Demo mode never updates.
    static func forThisApp() -> Updater {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
        return Updater(install: DemoMode.isEnabled ? nil : HomebrewInstall(bundleURL: Bundle.main.bundleURL),
                       runningVersion: version)
    }

    var canUpdate: Bool { install != nil }

    var installsAutomatically: Bool {
        get {
            access(keyPath: \.installsAutomatically)
            return defaults.object(forKey: Self.autoInstallKey) as? Bool ?? true
        }
        set {
            withMutation(keyPath: \.installsAutomatically) { defaults.set(newValue, forKey: Self.autoInstallKey) }
            if newValue, case .available = status { Task { await installUpdate() } }
        }
    }

    /// Checks soon after launch if a day has passed, and again each hour after that.
    func start() {
        guard canUpdate, timer == nil else { return }
        Task {
            try? await Task.sleep(for: .seconds(10))
            await checkIfDue()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.checkIfDue() }
        }
    }

    func checkIfDue(now: Date = .now) async {
        let last = defaults.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
        guard now.timeIntervalSince(last) >= Self.checkInterval else { return }
        await check()
    }

    /// Reads the latest version, then installs it or offers it.
    func check() async {
        guard canUpdate, let runningVersion else { return }
        switch status {
        case .checking, .installing, .ready: return
        default: break
        }
        // Installed already, by an earlier check or a `brew upgrade` in Terminal.
        if let linked = linkedVersion(), linked > runningVersion {
            status = .ready(linked)
            return
        }
        status = .checking
        do {
            let latest = try await latestVersion()
            defaults.set(Date.now, forKey: Self.lastCheckKey)
            if latest > runningVersion {
                status = .available(latest)
                if installsAutomatically { await installUpdate() }
            } else {
                status = .upToDate
            }
        } catch {
            status = .failed("Couldn't check for updates. \(error.localizedDescription)")
        }
    }

    /// `brew update` fetches the new formula, `brew upgrade` builds it (about a minute).
    func installUpdate() async {
        guard case .available(let version) = status, let runningVersion else { return }
        status = .installing(version)
        do {
            try await runBrew(["update", "--quiet"])
            try await runBrew(["upgrade", Homebrew.formula])
            guard let linked = linkedVersion(), linked > runningVersion else {
                throw UpdateError("Homebrew finished without installing \(version).")
            }
            status = .ready(linked)
        } catch {
            status = .failed("Couldn't install \(version). \(error.localizedDescription)")
        }
    }

    func restart() {
        guard case .ready = status else { return }
        relaunch()
    }

    /// Quits, then opens the new version once this process has exited (a second copy would
    /// find the shortcut taken).
    private static func relaunch(into app: URL) {
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = ["-c", "while /bin/kill -0 \"$0\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$1\"",
                             String(ProcessInfo.processInfo.processIdentifier), app.path]
        guard (try? process.run()) != nil else { return }
        NSApp.terminate(nil)
    }
}

/// Runs `brew` the way Terminal would, without Homebrew's own auto-update and cleanup: the
/// updater runs `brew update` itself, and cleanup would delete the running version's files.
enum Homebrew {
    static let formula = "mrredsun/reglance/reglance"

    static func run(_ brew: URL, _ arguments: [String], timeout: Duration = .seconds(20 * 60)) async throws {
        var environment = ProcessInfo.processInfo.environment
        // Apps opened from Finder get a minimal PATH; the build needs git and the Swift toolchain.
        environment["PATH"] = [brew.deletingLastPathComponent().path, "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
            .joined(separator: ":")
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        environment["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        environment["HOMEBREW_NO_ENV_HINTS"] = "1"

        let process = Process()
        process.executableURL = brew
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        let collected = OutputBuffer()
        output.fileHandleForReading.readabilityHandler = { handle in collected.append(handle.availableData) }

        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch {
                process.terminationHandler = nil
                continuation.resume(throwing: error)
                return
            }
            let handle = ProcessHandle(process)
            Task {
                try? await Task.sleep(for: timeout)
                handle.terminate()
            }
        }
        output.fileHandleForReading.readabilityHandler = nil
        guard status == 0 else {
            let lines = collected.text.split(whereSeparator: \.isNewline).map(String.init)
            throw UpdateError(lines.last { $0.contains("Error") } ?? lines.last ?? "brew \(arguments.first ?? "") failed.")
        }
    }

    /// brew's output, gathered on the pipe's thread.
    nonisolated private final class OutputBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ chunk: Data) { lock.withLock { data.append(chunk) } }
        var text: String { lock.withLock { String(decoding: data, as: UTF8.self) } }
    }

    /// `Process` isn't Sendable; this only ends it, which is safe from any task.
    nonisolated private final class ProcessHandle: @unchecked Sendable {
        private let process: Process
        init(_ process: Process) { self.process = process }
        func terminate() { if process.isRunning { process.terminate() } }
    }
}
