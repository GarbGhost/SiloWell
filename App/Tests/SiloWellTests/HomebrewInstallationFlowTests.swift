import XCTest
@testable import SiloWellApp

@MainActor
final class HomebrewInstallationFlowTests: XCTestCase {
    private final class ScriptedBackend: HomebrewInstallationBackend {
        var outcome: HomebrewInstallOutcome
        var delay: UInt64
        private(set) var installCount = 0
        private(set) var cancelCount = 0

        init(_ outcome: HomebrewInstallOutcome = .completed, delay: UInt64 = 0) {
            self.outcome = outcome
            self.delay = delay
        }

        func install(progress: @escaping @MainActor (Double) -> Void) async -> HomebrewInstallOutcome {
            installCount += 1
            progress(0.5)
            if delay > 0 {
                do { try await Task.sleep(nanoseconds: delay) }
                catch { return .failed(.cancelled) }
            }
            return outcome
        }

        func cancel() { cancelCount += 1 }
    }

    func testInstalledCheckIsGreenAndDoesNotInstall() async {
        let backend = ScriptedBackend()
        let model = HomebrewInstallationCoordinator(backend: backend) {
            .installed(version: "4.5.1", path: "/synthetic/bin/brew")
        }
        model.refresh()
        await settle(model)
        XCTAssertEqual(model.state, .installed(version: "4.5.1", path: "/synthetic/bin/brew"))
        XCTAssertEqual(backend.installCount, 0)
    }

    func testConfirmationIsRequiredAndMissingStateStaysOrangeUntilConfirmed() async {
        let backend = ScriptedBackend()
        let model = HomebrewInstallationCoordinator(backend: backend) { .missing }
        model.setSyntheticState(.missing)
        model.installConfirmed(false)
        XCTAssertEqual(model.state, .missing)
        XCTAssertEqual(backend.installCount, 0)
        model.installConfirmed(true)
        XCTAssertEqual(model.state, .installing(progress: 0))
        await settle(model)
        XCTAssertEqual(model.state, .missing)
    }

    func testSimulatedSuccessBecomesGreenOnlyAfterSuccessfulRecheck() async {
        let backend = ScriptedBackend(.completed)
        var checks = 0
        let model = HomebrewInstallationCoordinator(backend: backend) {
            checks += 1
            return .installed(version: "4.5.0", path: "/synthetic/homebrew/bin/brew")
        }
        model.setSyntheticState(.missing)
        model.installConfirmed(true)
        await settle(model)
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(model.state, .installed(version: "4.5.0", path: "/synthetic/homebrew/bin/brew"))
    }

    func testSimulatedSuccessWithoutVerifiedInstallationIsNotGreen() async {
        let backend = ScriptedBackend(.completed)
        let model = HomebrewInstallationCoordinator(backend: backend) { .missing }
        model.setSyntheticState(.missing)
        model.installConfirmed(true)
        await settle(model)
        XCTAssertEqual(model.state, .missing)
    }

    func testInstallErrorsRemainDiagnosableInTheModelAndCanRetry() async {
        for reason in [HomebrewInstallFailure.network, .permissions, .exitCode(17), .timedOut] {
            let backend = ScriptedBackend(.failed(reason))
            let model = HomebrewInstallationCoordinator(backend: backend) { .missing }
            model.setSyntheticState(.missing)
            model.installConfirmed(true)
            await settle(model)
            XCTAssertEqual(model.state, .installFailed(reason))
            XCTAssertEqual(model.state.checkResult, .missing)
            backend.outcome = .failed(.network)
            // A fresh missing check lets the user retry; requests never overlap.
            model.refresh()
            await settle(model)
            XCTAssertEqual(model.state, .missing)
            model.installConfirmed(true)
            await settle(model)
            XCTAssertEqual(backend.installCount, 2)
        }
    }

    func testCancellationDuringSimulationReturnsToMissingAndInvalidatesLateResult() async {
        let backend = ScriptedBackend(.completed, delay: 2_000_000_000)
        let model = HomebrewInstallationCoordinator(backend: backend) { .installed(version: "4.5.0", path: "/synthetic/brew") }
        model.setSyntheticState(.missing)
        model.installConfirmed(true)
        model.cancelInstallation()
        try? await Task.sleep(nanoseconds: 15_000_000)
        XCTAssertEqual(model.state, .missing)
        XCTAssertFalse(model.isBusy)
        XCTAssertEqual(backend.cancelCount, 1)
    }

    func testSecondInstallAndRefreshAreIgnoredWhileOperationIsRunning() async {
        let backend = ScriptedBackend(.failed(.network), delay: 35_000_000)
        let model = HomebrewInstallationCoordinator(backend: backend) { .missing }
        model.setSyntheticState(.missing)
        model.installConfirmed(true)
        model.installConfirmed(true)
        model.refresh()
        await settle(model)
        XCTAssertEqual(backend.installCount, 1)
        XCTAssertEqual(model.state, .installFailed(.network))
    }

    func testSyntheticBackendUsesOnlyInMemorySimulationAndRechecksFixtureState() async {
        let backend = SyntheticHomebrewInstallationBackend()
        backend.setCheckResult(.missing)
        backend.scenario = .success
        let model = HomebrewInstallationCoordinator(backend: backend) { await backend.check() }
        model.setSyntheticState(.missing)
        model.installConfirmed(true)
        await settle(model)
        XCTAssertEqual(model.state, .installed(version: "4.5.0", path: "/synthetic/homebrew/bin/brew"))
        let fixtureResult = await backend.check()
        XCTAssertEqual(fixtureResult, .installed(version: "4.5.0", path: "/synthetic/homebrew/bin/brew"))
    }

    func testSyntheticTimeoutSettlesToRedAndCanRecoverWithoutAProcess() async {
        let backend = SyntheticHomebrewInstallationBackend()
        backend.setCheckResult(.missing)
        backend.scenario = .timeout
        let model = HomebrewInstallationCoordinator(backend: backend) { await backend.check() }
        model.setSyntheticState(.missing)
        model.installConfirmed(true)
        await settle(model)
        XCTAssertEqual(model.state, .installFailed(.timedOut))
        XCTAssertFalse(model.isBusy)
        backend.setCheckResult(.missing)
        model.refresh()
        await settle(model)
        XCTAssertEqual(model.state, .missing)
    }

    func testSyntheticInstallationCanBeCancelledMidProgressWithoutGreenStatus() async {
        let backend = SyntheticHomebrewInstallationBackend()
        backend.setCheckResult(.missing)
        backend.scenario = .success
        let model = HomebrewInstallationCoordinator(backend: backend) { await backend.check() }
        model.setSyntheticState(.missing)
        model.installConfirmed(true)
        try? await Task.sleep(nanoseconds: 100_000_000)
        model.cancelInstallation()
        await settle(model)
        XCTAssertEqual(model.state, .missing)
        XCTAssertFalse(model.isBusy)
    }

    func testUnavailableProductionBackendNeverRunsAnInstaller() async {
        let model = HomebrewInstallationCoordinator(backend: UnavailableHomebrewInstallationBackend()) { .missing }
        model.setSyntheticState(.missing)
        model.installConfirmed(true)
        await settle(model)
        XCTAssertEqual(model.state, .installFailed(.unavailable))
    }

    func testPlatformCompatibilityShowsWarningForUnsupportedOrLimitedConfigurations() {
        if case .warning(let key) = HomebrewPlatformSupport.assessment(majorVersion: 14, isAppleSilicon: true) {
            XCTAssertEqual(key, "apps.homebrew.platform.warning")
        } else { XCTFail("macOS 14 Apple Silicon should show the documented support warning") }
        if case .warning(let key) = HomebrewPlatformSupport.assessment(majorVersion: 12, isAppleSilicon: true) {
            XCTAssertEqual(key, "apps.homebrew.platform.unsupported")
        } else { XCTFail("macOS 12 should be treated as unsupported") }
        if case .warning = HomebrewPlatformSupport.assessment(majorVersion: 15, isAppleSilicon: false) { }
        else { XCTFail("Intel configuration should show a limited-support warning") }
        if case .supported = HomebrewPlatformSupport.assessment(majorVersion: 15, isAppleSilicon: true) { }
        else { XCTFail("Apple Silicon macOS 15 should be supported") }
    }

    private func settle(_ model: HomebrewInstallationCoordinator, timeout: UInt64 = 3_000_000_000) async {
        let start = DispatchTime.now().uptimeNanoseconds
        while model.isBusy && DispatchTime.now().uptimeNanoseconds - start < timeout {
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTAssertFalse(model.isBusy, "Homebrew workflow failed to settle")
    }
}
