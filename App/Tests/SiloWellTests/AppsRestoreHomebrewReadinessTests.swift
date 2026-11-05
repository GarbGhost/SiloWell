import XCTest
import Combine
@testable import SiloWellApp

@MainActor
private final class ReadinessInstallationSpy: HomebrewInstallationBackend {
    var installCalls = 0
    func install(progress: @escaping @MainActor (Double) -> Void) async -> HomebrewInstallOutcome {
        installCalls += 1
        XCTFail("Readiness must never install Homebrew")
        return .failed(.unavailable)
    }
    func cancel() {}
}

final class AppsRestoreHomebrewReadinessTests: XCTestCase {
    private func plan() -> [AppsRestorePlanRow] {
        let entries = [
            AppsBackupEntry(name: "Git", bundleIdentifier: nil, version: "1", kind: .homebrewFormula,
                            managerIdentifier: "git", installationManager: .homebrewFormula),
            AppsBackupEntry(name: "Sample", bundleIdentifier: nil, version: "2", kind: .homebrewCask,
                            managerIdentifier: "homebrew:cask:sample", installationManager: .homebrewCask)
        ]
        return AppsRestorePlanner.rows(from: entries.enumerated().map {
            AppsBackupComparison(id: $0.offset, entry: $0.element, status: .missing, installedVersions: [], installedCopies: [])
        })
    }

    @MainActor
    private func refresh(_ model: HomebrewInstallationCoordinator) async {
        let completed = expectation(description: "Injected readiness check completes")
        let observation = model.$isBusy.dropFirst().filter { !$0 }.prefix(1).sink { _ in completed.fulfill() }
        model.refresh()
        await fulfillment(of: [completed], timeout: 1)
        observation.cancel()
    }

    @MainActor
    func testThreeInjectedStatesHaveDistinctPresentationAndPreserveCommands() async {
        let plan = plan()
        let commands = AppsRestorePlanner.commands(for: plan, selectedIDs: [0, 1])
        let brewfile = AppsRestorePlanner.brewfilePreview(forPlan: plan, taps: [])
        let cases: [(HomebrewCheckResult, AppsRestoreHomebrewReadiness, String)] = [
            (.installed(version: "4.5.0", path: "/synthetic/brew"), .ready(version: "4.5.0", path: "/synthetic/brew"), "apps.restore.homebrew.ready"),
            (.missing, .missing, "apps.restore.homebrew.missing"),
            (.broken, .unknown, "apps.restore.homebrew.unknown")
        ]
        for (result, expected, key) in cases {
            let backend = ReadinessInstallationSpy()
            var checks = 0
            let model = HomebrewInstallationCoordinator(backend: backend, checker: { checks += 1; return result })
            await refresh(model)
            let presentation = AppsRestoreHomebrewReadiness.forPlan(plan, state: model.state)
            XCTAssertEqual(presentation, expected)
            XCTAssertEqual(presentation?.localizationKey, key)
            XCTAssertEqual(checks, 1)
            XCTAssertEqual(backend.installCalls, 0)
            XCTAssertEqual(AppsRestorePlanner.commands(for: plan, selectedIDs: [0, 1]), commands)
            XCTAssertEqual(commands, ["brew install git", "brew install --cask sample"])
            XCTAssertEqual(AppsRestorePlanner.commands(for: plan, selectedIDs: [1]), ["brew install --cask sample"])
            XCTAssertEqual(AppsRestorePlanner.brewfilePreview(forPlan: plan, taps: []), brewfile)
            XCTAssertEqual(brewfile, "brew \"git\"\ncask \"sample\"")
        }
    }

    @MainActor
    func testUnavailableInstallerDoesNotPreventReadiness() async {
        let model = HomebrewInstallationCoordinator(backend: UnavailableHomebrewInstallationBackend(),
            checker: { .installed(version: "4.5.0", path: "/synthetic/brew") })
        await refresh(model)
        XCTAssertEqual(AppsRestoreHomebrewReadiness.forPlan(plan(), state: model.state), .ready(version: "4.5.0", path: "/synthetic/brew"))
    }

    @MainActor
    func testRefreshUpdatesObservedStateInsteadOfKeepingOldSnapshot() async {
        var result = HomebrewCheckResult.missing
        let model = HomebrewInstallationCoordinator(backend: ReadinessInstallationSpy(), checker: { result })
        await refresh(model)
        XCTAssertEqual(AppsRestoreHomebrewReadiness.forPlan(plan(), state: model.state), .missing)
        result = .broken
        await refresh(model)
        XCTAssertEqual(AppsRestoreHomebrewReadiness.forPlan(plan(), state: model.state), .unknown)
    }

    func testCheckingAndWorkflowErrorsNeverClaimMissing() {
        for state in [HomebrewWorkflowState.checking, .installing(progress: 0.5)] {
            XCTAssertEqual(AppsRestoreHomebrewReadiness.forPlan(plan(), state: state), .checking)
        }
        for state in [HomebrewWorkflowState.broken(nil), .broken(.permissions), .installFailed(.network), .installFailed(.unavailable)] {
            XCTAssertEqual(AppsRestoreHomebrewReadiness.forPlan(plan(), state: state), .unknown)
        }
    }

    func testNoHomebrewStatusForPlanWithoutHomebrewOperations() {
        let app = AppsBackupComparison(id: 0, entry: AppsBackupEntry(name: "App", bundleIdentifier: "test.app", version: "1", kind: .macOSApplication),
            status: .missing, installedVersions: [], installedCopies: [])
        XCTAssertNil(AppsRestoreHomebrewReadiness.forPlan(AppsRestorePlanner.rows(from: [app]), state: .missing))
        XCTAssertNil(AppsRestoreHomebrewReadiness.forPlan([], state: .missing))
    }

    func testReadinessMessagesAreLocalizedAndDistinguishMissingFromUnknown() {
        for language in ["ru", "en"] {
            let locale = Locale(identifier: language)
            let keys = ["ready", "missing", "unknown", "checking"].map { "apps.restore.homebrew.\($0)" }
            let messages = keys.map { SiloWellLocalization.text($0, locale: locale) }
            for (key, message) in zip(keys, messages) { XCTAssertNotEqual(key, message) }
            XCTAssertEqual(Set(messages).count, 4)
        }
    }

    func testInaccessibleCandidateIsNotReportedAsMissing() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "brew-unavailable")
        let directory = root.appendingPathComponent("blocked", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let executable = directory.appendingPathComponent("brew")
        try Data("synthetic; never executed".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: directory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path) }
        let checker = HomebrewInstallationChecker(environment: [:], fixedPaths: [executable.path], runner: { _, _ in
            XCTFail("An inaccessible candidate must not execute any command")
            return nil
        })
        XCTAssertEqual(checker.check(), .broken)
    }
}
