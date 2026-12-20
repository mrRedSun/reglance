import AppKit
import ObjectiveC
import Testing
@testable import Reglance

/// AppKit ends the app on an exception thrown while drawing, and macOS redacts its reason
/// from the crash report, so the app records every exception itself.
@MainActor
@Suite(.serialized)
struct ExceptionLogTests {
    @Test func aThrownExceptionIsLoggedWithItsReasonAndStack() throws {
        let log = FileManager.default.temporaryDirectory.appending(path: "Exceptions-\(UUID()).log")
        defer { try? FileManager.default.removeItem(at: log) }
        ExceptionLog.install(file: log)
        defer { ExceptionLog.install() }

        // Swift can't throw an Objective-C exception and survive, so call the hook the
        // runtime calls on every throw.
        let hook = objc_setExceptionPreprocessor { $0 }
        objc_setExceptionPreprocessor(hook)
        _ = hook(NSException(name: .invalidArgumentException, reason: "-[Box table]: unrecognized selector", userInfo: nil))

        let text = try String(contentsOf: log, encoding: .utf8)
        #expect(text.contains("NSInvalidArgumentException: -[Box table]: unrecognized selector"))
        #expect(text.contains("ReglanceTests ")) // the stack, down to this test
    }

    @Test func entryNamesVersionReasonAndStack() {
        let exception = NSException(name: .rangeException, reason: "index 3 beyond bounds", userInfo: nil)
        let entry = ExceptionLog.entry(for: exception, stack: ["0 frame", "1 frame"], date: Date(timeIntervalSince1970: 0))
        #expect(entry.hasPrefix("1970-01-01T00:00:00Z ReGlance "))
        #expect(entry.contains("NSRangeException: index 3 beyond bounds\n0 frame\n1 frame\n"))
    }
}
