import ServiceManagement
import Testing
@testable import Reglance

@MainActor
private final class FakeLoginItem: LoginItemService {
    var status: SMAppService.Status = .notRegistered
    var enables = 0
    var disables = 0
    var fails = false

    enum Failure: Error { case denied }

    func enable() throws {
        enables += 1
        if fails { throw Failure.denied }
        status = .enabled
    }

    func disable() async throws {
        disables += 1
        if fails { throw Failure.denied }
        status = .notRegistered
    }
}

@MainActor
@Test func loginSettingUsesSystemStatusAndDoesNotRegisterOnLaunch() async {
    let service = FakeLoginItem()
    let settings = LoginSettings(service: service)
    #expect(!settings.isEnabled && service.enables == 0)
    await settings.setEnabled(true)
    #expect(settings.isEnabled && service.enables == 1)
    await settings.setEnabled(false)
    #expect(!settings.isEnabled && service.disables == 1)
    service.status = .requiresApproval
    settings.refresh()
    #expect(settings.isEnabled && settings.status == .requiresApproval)
    service.status = .notRegistered
    settings.refresh()
    #expect(!settings.isEnabled)
}

@MainActor
@Test func loginSettingReportsErrorsWithoutSavingAFakeEnabledState() async {
    let service = FakeLoginItem()
    let settings = LoginSettings(service: service)
    service.fails = true
    await settings.setEnabled(true)
    #expect(!settings.isEnabled)
    #expect(settings.error != nil)
    #expect(!settings.isUpdating)
    service.fails = false
    await settings.setEnabled(true)
    #expect(settings.isEnabled && settings.error == nil)
}

@MainActor
@Test func anEnabledLoginItemMovesToEachInstalledVersionOnce() async throws {
    func install(_ version: String) throws -> HomebrewInstall {
        try #require(HomebrewInstall(bundleURL: URL(filePath: "/opt/homebrew/Cellar/reglance/\(version)/ReGlance.app")))
    }
    let defaults = testDefaults()
    let service = FakeLoginItem()
    let settings = LoginSettings(service: service)

    await settings.follow(try install("0.11.3"), defaults: defaults)
    #expect(service.enables == 0 && service.disables == 0)

    service.status = .enabled
    await settings.follow(try install("0.11.3"), defaults: defaults)
    await settings.follow(try install("0.11.3"), defaults: defaults)
    #expect(settings.isEnabled && service.enables == 1 && service.disables == 1)

    await settings.follow(try install("0.11.4"), defaults: defaults)
    #expect(settings.isEnabled && service.enables == 2 && service.disables == 2)

    service.status = .requiresApproval
    await settings.follow(try install("0.11.5"), defaults: defaults)
    #expect(service.enables == 2 && service.disables == 2)
}
