import AppKit
import ObjectiveC

/// Records every Objective-C exception with its reason and stack, in
/// `~/Library/Logs/Reglance/Exceptions.log` (Console.app lists it under Log Reports).
///
/// AppKit ends the app on an exception thrown while drawing or handling an event without
/// calling `reportException` or the uncaught-exception handler, and the crash report and
/// system log redact the reason. The runtime's exception preprocessor sees each exception
/// as it's thrown, before anything can swallow it, so that's where this hooks in.
nonisolated enum ExceptionLog {
    static let defaultFile = URL.libraryDirectory.appending(path: "Logs/Reglance/Exceptions.log")
    /// The log starts over past this size, so a loop of caught exceptions can't fill the disk.
    static let maxSize = 512 * 1024

    nonisolated(unsafe) private static var file = defaultFile
    nonisolated(unsafe) private static var previous: objc_exception_preprocessor?
    nonisolated(unsafe) private static var installed = false

    /// Call once, first thing at launch. Tests pass their own file.
    static func install(file: URL = defaultFile) {
        self.file = file
        guard !installed else { return }
        installed = true
        previous = objc_setExceptionPreprocessor { object in
            if let exception = object as? NSException { ExceptionLog.record(exception) }
            return ExceptionLog.previous?(object) ?? object
        }
    }

    /// The entry for `exception`: when, which version, name and reason, and the thrower's stack.
    /// A thrown exception has no `callStackSymbols` yet, so the stack is the current thread's.
    static func entry(for exception: NSException, stack: [String] = Thread.callStackSymbols, date: Date = .now) -> String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
        return """
        \(date.ISO8601Format()) ReGlance \(version), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)
        \(exception.name.rawValue): \(exception.reason ?? "(no reason)")
        \(stack.joined(separator: "\n"))


        """
    }

    static func record(_ exception: NSException) {
        let text = Data(entry(for: exception).utf8)
        let manager = FileManager.default
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let size = (try? manager.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
        guard size > 0, size < maxSize, let handle = try? FileHandle(forWritingTo: file) else {
            try? text.write(to: file)
            return
        }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: text)
    }
}
