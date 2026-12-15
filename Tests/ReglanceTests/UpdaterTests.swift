import Foundation
import Testing
@testable import Reglance

@MainActor
@Suite struct UpdaterTests {
    private let install = HomebrewInstall(bundleURL: URL(filePath: "/opt/homebrew/Cellar/reglance/0.9.0/ReGlance.app"))

    /// Brew runs and the linked version, recorded instead of touching Homebrew.
    private final class FakeBrew {
        var commands: [[String]] = []
        var linked: AppVersion?
        var installs: AppVersion?
        var failure: Error?
    }

    private func makeUpdater(latest: String = "0.10.0", brew: FakeBrew = FakeBrew(), defaults: UserDefaults = testDefaults(),
                             onRelaunch: @escaping () -> Void = {}) -> Updater {
        Updater(install: install, runningVersion: AppVersion("0.9.0"), defaults: defaults,
                latestVersion: { AppVersion(latest)! },
                runBrew: { arguments in
                    brew.commands.append(arguments)
                    if let failure = brew.failure { throw failure }
                    if arguments.first == "upgrade" { brew.linked = brew.installs }
                },
                linkedVersion: { brew.linked },
                relaunch: onRelaunch)
    }

    @Test func versionsCompareByNumberNotText() throws {
        #expect(try #require(AppVersion("0.10.0")) > #require(AppVersion("0.9.0")))
        #expect(try #require(AppVersion("1.0")) == #require(AppVersion("1.0.0")))
        #expect(AppVersion("1.0.0-beta") == nil)
        #expect(AppVersion("") == nil)
    }

    @Test func theFormulaGivesTheReleaseItInstalls() throws {
        let formula = try String(contentsOf: URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Formula/reglance.rb"), encoding: .utf8)
        let version = try #require(ReleaseFeed.version(inFormula: formula))
        #expect(formula.contains("tags/v\(version).tar.gz"))
        #expect(ReleaseFeed.version(inFormula: "class Reglance < Formula\n  head \"https://github.com/x/y.git\"\n") == nil)
    }

    @Test func onlyAHomebrewReleaseInstallUpdatesItself() {
        #expect(install?.prefix.path == "/opt/homebrew")
        #expect(install?.brew.path == "/opt/homebrew/bin/brew")
        #expect(HomebrewInstall(bundleURL: URL(filePath: "/usr/local/Cellar/reglance/1.2.3/ReGlance.app"))?.prefix.path == "/usr/local")
        #expect(HomebrewInstall(bundleURL: URL(filePath: "/Users/me/reglance/build/ReGlance.app")) == nil)
        #expect(HomebrewInstall(bundleURL: URL(filePath: "/opt/homebrew/Cellar/reglance/HEAD-3947f7f/ReGlance.app")) == nil)

        let local = Updater(install: nil, runningVersion: AppVersion("0.9.0"), defaults: testDefaults(),
                            latestVersion: { Issue.record("A local build must not check"); return AppVersion("9.0.0")! })
        #expect(!local.canUpdate)
    }

    @Test func aNewerReleaseInstallsAndWaitsForARestart() async {
        let brew = FakeBrew()
        brew.installs = AppVersion("0.10.0")
        var relaunched = false
        let updater = makeUpdater(brew: brew, onRelaunch: { relaunched = true })
        await updater.check()
        #expect(brew.commands == [["update", "--quiet"], ["upgrade", Homebrew.formula]])
        #expect(updater.status == .ready(AppVersion("0.10.0")!))
        #expect(!relaunched, "Never restarts on its own")
        updater.restart()
        #expect(relaunched)
    }

    @Test func withAutomaticInstallsOffItOffersTheUpdate() async {
        let brew = FakeBrew()
        brew.installs = AppVersion("0.10.0")
        let defaults = testDefaults()
        defaults.set(false, forKey: Updater.autoInstallKey)
        let updater = makeUpdater(brew: brew, defaults: defaults)
        await updater.check()
        #expect(updater.status == .available(AppVersion("0.10.0")!))
        #expect(brew.commands.isEmpty)
        await updater.installUpdate()
        #expect(updater.status == .ready(AppVersion("0.10.0")!))
    }

    @Test func theSameVersionIsUpToDate() async {
        let brew = FakeBrew()
        let updater = makeUpdater(latest: "0.9.0", brew: brew)
        await updater.check()
        #expect(updater.status == .upToDate)
        #expect(brew.commands.isEmpty)
    }

    /// `brew upgrade` in Terminal installed it already: only a restart is left.
    @Test func anUpgradeFromTerminalOnlyNeedsARestart() async {
        let brew = FakeBrew()
        brew.linked = AppVersion("0.11.0")
        let updater = makeUpdater(latest: "0.11.0", brew: brew)
        await updater.check()
        #expect(updater.status == .ready(AppVersion("0.11.0")!))
        #expect(brew.commands.isEmpty)
    }

    @Test func aFailedOrEmptyUpgradeSaysSo() async {
        let failing = FakeBrew()
        failing.failure = UpdateError("Error: No such keg")
        let updater = makeUpdater(brew: failing)
        await updater.check()
        guard case .failed(let message) = updater.status else { Issue.record("Expected a failure"); return }
        #expect(message.contains("No such keg"))

        // brew exits cleanly but the new version never got linked.
        let empty = makeUpdater(brew: FakeBrew())
        await empty.check()
        guard case .failed = empty.status else { Issue.record("Expected a failure"); return }
    }

    @Test func itChecksAtMostOnceADay() async {
        let defaults = testDefaults()
        var checks = 0
        let updater = Updater(install: install, runningVersion: AppVersion("0.9.0"), defaults: defaults,
                              latestVersion: { checks += 1; return AppVersion("0.9.0")! },
                              runBrew: { _ in }, linkedVersion: { nil }, relaunch: {})
        await updater.checkIfDue()
        await updater.checkIfDue(now: .now.addingTimeInterval(60 * 60))
        #expect(checks == 1)
        await updater.checkIfDue(now: .now.addingTimeInterval(Updater.checkInterval + 1))
        #expect(checks == 2)
    }
}
