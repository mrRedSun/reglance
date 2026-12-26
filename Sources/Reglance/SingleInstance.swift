import AppKit
import ChatCore

/// Keeps one ReGlance running. macOS allows one instance per bundle path, but Homebrew puts
/// each version at its own path, so the login item, the windows macOS restores at login and a
/// local build can each start a copy. Two copies fight over the shortcut and the saved chats.
enum SingleInstance {
    struct Instance: Equatable {
        let pid: pid_t
        let version: AppVersion?
        let launched: Date

        /// The newer version stays; between equals, the copy that was there first. Every copy
        /// ranks them the same way, so two that start together agree on which one stays.
        func outranks(_ other: Instance) -> Bool {
            let zero = AppVersion("0")!
            let (mine, theirs) = (version ?? zero, other.version ?? zero)
            if mine != theirs { return mine > theirs }
            if launched != other.launched { return launched < other.launched }
            return pid < other.pid
        }
    }

    /// The copy `current` should make way for, or nil when it's the one that stays.
    static func winner(over current: Instance, among others: [Instance]) -> Instance? {
        others.filter { $0.outranks(current) }.max { $1.outranks($0) }
    }

    /// Call before the app touches chats or the shortcut. Quits the copies this one replaces,
    /// or shows the one that stays and exits. Demo mode runs beside the real app.
    static func claim() {
        guard !DemoMode.isEnabled, let bundleID = Bundle.main.bundleIdentifier else { return }
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != getpid() && !$0.isTerminated }
        guard !others.isEmpty else { return }

        if let winner = winner(over: instance(.current), among: others.map(instance)),
           let app = others.first(where: { $0.processIdentifier == winner.pid }) {
            yield(to: app)
        }
        // A normal quit, so a reply in progress is saved.
        for app in others { app.terminate() }
        for app in others where !hasExited(app.processIdentifier, within: 10) { yield(to: app) }
    }

    private static func instance(_ app: NSRunningApplication) -> Instance {
        let info = app.bundleURL.flatMap { NSDictionary(contentsOf: $0.appending(path: "Contents/Info.plist")) }
        return Instance(pid: app.processIdentifier,
                        version: (info?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init),
                        launched: app.launchDate ?? .distantPast)
    }

    private static func hasExited(_ pid: pid_t, within seconds: TimeInterval) -> Bool {
        let deadline = Date.now.addingTimeInterval(seconds)
        while kill(pid, 0) == 0 {
            guard Date.now < deadline else { return false }
            usleep(50_000)
        }
        return true
    }

    /// Opens the running copy the way a Dock click does, which shows its chats window.
    private static func yield(to app: NSRunningApplication) -> Never {
        if let url = app.bundleURL {
            let opened = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: url, configuration: .init()) { @Sendable _, _ in opened.signal() }
            _ = opened.wait(timeout: .now() + 5)
        }
        exit(0)
    }
}
