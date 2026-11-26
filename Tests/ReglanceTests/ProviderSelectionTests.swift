@testable import ChatCore
import Foundation
import Testing
@testable import Reglance

@MainActor
struct ProviderSelectionTests {
    @Test func unavailableModelsStaySavedWhenAnotherModelChanges() {
        let available = [ModelOption(model: ChatModel(backend: .opencode, id: "online/new"), name: "New")]
        #expect(OpenCodeModelSettings.savedSelection(["offline/old", "online/new"], available: available)
                == ["online/new", "offline/old"])
        #expect(OpenCodeModelSettings.savedSelection(["offline/old"], available: available) == ["offline/old"])
    }

    @Test func enablingABackendDuringChecksQueuesAnotherPass() async {
        let checks = PausedChecks()
        let doctor = ProviderDoctor(enabledBackends: { checks.enabled },
                                    check: { await checks.check($0) }, refresh: {})
        let first = Task { await doctor.run() }
        while checks.pause == nil { await Task.yield() }
        checks.enabled.append(.codex)
        await doctor.run()
        await doctor.run()
        checks.pause?.resume()
        checks.pause = nil
        await first.value
        #expect(doctor.reports[.claude] != nil)
        #expect(doctor.reports[.codex] != nil)
        #expect(!doctor.isRunning)
        #expect(checks.checked.filter { $0 == .claude }.count == 2)
        #expect(checks.checked.filter { $0 == .codex }.count == 1)
        #expect(!checks.checked.contains(.opencode))
    }
}

@MainActor
private final class PausedChecks {
    var enabled: [Backend] = [.claude]
    var pause: CheckedContinuation<Void, Never>?
    private var didPause = false
    var checked: [Backend] = []

    func check(_ backend: Backend) async -> DoctorReport {
        checked.append(backend)
        if !didPause {
            didPause = true
            await withCheckedContinuation { pause = $0 }
        }
        return DoctorReport(checks: [], fullReport: nil)
    }
}
