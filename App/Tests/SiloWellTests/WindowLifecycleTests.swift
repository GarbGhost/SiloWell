import AppKit
import Foundation
import XCTest
@testable import SiloWellApp

@MainActor
final class WindowLifecycleTests: XCTestCase {
    func testClosingLastWindowKeepsProcessWatcherAndInstanceLease() throws {
        let projectRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let context = try DownloadsRuntimeContext.isolatedTest(projectRoot: projectRoot)
        let lockURL = context.temporaryDirectory
            .appendingPathComponent("window-lifecycle-\(UUID().uuidString).lock")
        var admission = SiloWellInstanceLease.acquire(lockFileURL: lockURL)
        guard case .acquired = admission else {
            return XCTFail("The first isolated SiloWell instance should acquire its lock.")
        }

        let state = DownloadsApplicationState(context: context)
        let watcher = try XCTUnwrap(state.activeWatcher)
        state.setAutomaticSorting(true)
        XCTAssertTrue(watcher.isMonitoring)

        var delegate: SiloWellAppDelegate? = SiloWellAppDelegate()
        let settings = AppearanceSettings(isIsolatedTest: true)
        let loginSettings = LoginItemSettingsModel(
            isTestMode: true,
            bundleURL: URL(fileURLWithPath: "/tmp/SiloWell.app"),
            bundleIdentifier: nil
        )
        delegate?.configure(appState: state, appearanceSettings: settings, loginItemSettings: loginSettings, launchAdmission: admission)
        admission = .failed("lease is owned by the delegate")

        XCTAssertFalse(delegate?.applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared) ?? true)
        state.mainWindowDidClose()

        XCTAssertTrue(watcher.automaticSortingEnabled)
        XCTAssertTrue(watcher.isMonitoring)
        XCTAssertTrue(state.activeWatcher === watcher, "Reopening the scene must reuse the same state and watcher.")
        guard case .alreadyRunning = SiloWellInstanceLease.acquire(lockFileURL: lockURL) else {
            return XCTFail("Closing the last window must leave the single-instance lease held.")
        }

        delegate?.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        XCTAssertFalse(watcher.automaticSortingEnabled)
        XCTAssertFalse(watcher.isMonitoring)

        delegate = nil
        var reacquiredLease = acquired(SiloWellInstanceLease.acquire(lockFileURL: lockURL))
        XCTAssertNotNil(reacquiredLease,
                        "The process lease must become available after orderly termination releases its owner.")
        reacquiredLease = nil
        try FileManager.default.removeItem(at: lockURL)
    }

    private func acquired(_ acquisition: SiloWellInstanceAcquisition) -> SiloWellInstanceLease? {
        guard case .acquired(let lease) = acquisition else { return nil }
        return lease
    }
}
