import AppKit
import Darwin
import Foundation
import XCTest
@testable import SiloWellApp

final class SiloWellInstanceLockTests: XCTestCase {
    func testSecondIndependentOpenIsRejectedAcrossBundleIndependentLockPath() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "instance-lock-second")
        let lockURL = fixture.appendingPathComponent("shared-instance.lock")

        let first = try XCTUnwrap(acquired(SiloWellInstanceLease.acquire(lockFileURL: lockURL)))
        let second = SiloWellInstanceLease.acquire(lockFileURL: lockURL)

        guard case .alreadyRunning(let processIdentifier) = second else {
            return XCTFail("A second open of the same OS lock must be rejected regardless of bundle identifier.")
        }
        XCTAssertEqual(processIdentifier, getpid())
        withExtendedLifetime(first) {}
    }

    func testConcurrentLaunchAttemptsHaveExactlyOneWinner() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "instance-lock-race")
        let lockURL = fixture.appendingPathComponent("shared-instance.lock")
        let resultLock = NSLock()
        var leases: [SiloWellInstanceLease] = []
        var acquiredCount = 0
        let attempts = 24

        DispatchQueue.concurrentPerform(iterations: attempts) { _ in
            let result = SiloWellInstanceLease.acquire(lockFileURL: lockURL)
            if case .acquired(let lease) = result {
                resultLock.lock()
                acquiredCount += 1
                leases.append(lease)
                resultLock.unlock()
            }
        }

        XCTAssertEqual(acquiredCount, 1)
        XCTAssertEqual(leases.count, 1)
        leases.removeAll()
    }

    func testSecondProcessCannotAcquireWhileFirstProcessHoldsLock() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "instance-lock-process")
        let lockURL = fixture.appendingPathComponent("shared-instance.lock")
        let lease = try XCTUnwrap(acquired(SiloWellInstanceLease.acquire(lockFileURL: lockURL)))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [
            "-c",
            "import fcntl, os, sys; fd=os.open(sys.argv[1], os.O_RDWR);\ntry: fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)\nexcept BlockingIOError: sys.exit(0)\nsys.exit(1)",
            lockURL.path
        ]

        try process.run()
        process.waitUntilExit()

        XCTAssertEqual(process.terminationStatus, 0, "A competing process must observe the exclusive lock.")
        withExtendedLifetime(lease) {}
    }

    func testProcessCrashAutomaticallyReleasesLock() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "instance-lock-crash")
        let lockURL = fixture.appendingPathComponent("shared-instance.lock")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [
            "-c",
            "import fcntl, os, sys; fd=os.open(sys.argv[1], os.O_CREAT | os.O_RDWR, 0o600); fcntl.flock(fd, fcntl.LOCK_EX); os._exit(23)",
            lockURL.path
        ]

        try process.run()
        process.waitUntilExit()

        XCTAssertEqual(process.terminationStatus, 23)
        XCTAssertNotNil(acquired(SiloWellInstanceLease.acquire(lockFileURL: lockURL)),
                        "The kernel must release flock when its owner exits without cleanup.")
    }

    func testTestAndRegularModeLocksAreSeparateAndTestLockStaysInSandbox() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "instance-lock-modes")
        let tempDirectory = fixture.appendingPathComponent("Temp", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        let regularURL = try SiloWellInstanceLease.lockURL(
            mode: .regular,
            projectRoot: fixture,
            regularLockDirectory: tempDirectory
        )
        let testURL = try SiloWellInstanceLease.lockURL(mode: .isolatedTest, projectRoot: fixture)

        XCTAssertNotEqual(regularURL, testURL)
        XCTAssertTrue(testURL.path.hasPrefix(fixture.path + "/Tests/DownloadsSandbox/Temp/"))
        XCTAssertNotNil(acquired(SiloWellInstanceLease.acquire(lockFileURL: regularURL)))
        XCTAssertNotNil(acquired(SiloWellInstanceLease.acquire(lockFileURL: testURL)))
    }

    func testRegularLockIdentityDoesNotDependOnProjectOrBundleLocation() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "instance-lock-identity")
        let lockDirectory = fixture.appendingPathComponent("LockDirectory", isDirectory: true)
        try FileManager.default.createDirectory(at: lockDirectory, withIntermediateDirectories: true)
        let firstAppURL = try SiloWellInstanceLease.lockURL(
            mode: .regular,
            projectRoot: fixture.appendingPathComponent("AppCopyOne"),
            regularLockDirectory: lockDirectory
        )
        let secondAppURL = try SiloWellInstanceLease.lockURL(
            mode: .regular,
            projectRoot: fixture.appendingPathComponent("AppCopyTwo"),
            regularLockDirectory: lockDirectory
        )

        XCTAssertEqual(firstAppURL, secondAppURL)
        XCTAssertTrue(firstAppURL.lastPathComponent.contains(String(getuid())))
    }

    func testRegularLockFilenameRemainsStableAcrossBrandRename() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "instance-lock-brand")
        let url = try SiloWellInstanceLease.lockURL(mode: .regular, projectRoot: fixture)
        XCTAssertEqual(url.path, "/tmp/silowell-instance-\(getuid()).lock")
    }

    @MainActor
    func testRejectedInstanceCannotCreateRuntimeContextOrWatcher() {
        let acquisition = SiloWellInstanceAcquisition.alreadyRunning(processIdentifier: getpid())
        var contextLaunchCalled = false

        let context = acquisition.runtimeContext {
            contextLaunchCalled = true
            throw NSError(domain: "SiloWellInstanceLockTests", code: 1)
        }
        let state = DownloadsApplicationState(context: context)

        XCTAssertFalse(contextLaunchCalled)
        XCTAssertNil(state.sandboxWatcher)
        XCTAssertNil(state.liveDownloadsWatcher)
        XCTAssertNil(state.activeWatcher)
    }

    private func acquired(_ acquisition: SiloWellInstanceAcquisition) -> SiloWellInstanceLease? {
        guard case .acquired(let lease) = acquisition else { return nil }
        return lease
    }
}

@MainActor
final class SiloWellCompactPopoverWindowPolicyTests: XCTestCase {
    func testCompactPopoverCanJoinActiveAndFullscreenSpacesWithoutMovingMainWindow() {
        let popoverWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: .borderless,
            backing: .buffered,
            defer: true
        )
        let mainWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: .titled,
            backing: .buffered,
            defer: true
        )
        let mainWindowBehavior = mainWindow.collectionBehavior

        SiloWellCompactPopoverWindowPolicy.configure(popoverWindow)

        XCTAssertTrue(popoverWindow.collectionBehavior.contains(.canJoinAllSpaces))
        XCTAssertTrue(popoverWindow.collectionBehavior.contains(.fullScreenAuxiliary))
        XCTAssertFalse(popoverWindow.collectionBehavior.contains(.moveToActiveSpace))
        XCTAssertEqual(mainWindow.collectionBehavior, mainWindowBehavior)
    }
}
