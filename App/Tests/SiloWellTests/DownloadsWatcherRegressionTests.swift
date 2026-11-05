import XCTest
import Combine
@testable import SiloWellApp

final class DownloadsWatcherRegressionTests: XCTestCase {
    private let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @MainActor
    private func fixture(script: String? = nil) throws -> (URL, URL, SandboxWatcher) {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "watcher-queue")
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let data = root.appendingPathComponent("Data", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        var sorter = project.appendingPathComponent("Engine/sort.py")
        if let script {
            sorter = root.appendingPathComponent("synthetic_engine.py")
            try script.write(to: sorter, atomically: true, encoding: .utf8)
        }
        let watcher = SandboxWatcher(downloadsDirectory: downloads, sorterScript: sorter,
            dataDirectory: data, projectRoot: project, allowsIsolatedTestPaths: true,
            preferences: IsolatedDownloadsPreferenceStore())
        return (downloads, data, watcher)
    }

    private func records(_ data: URL) throws -> [[String: Any]] {
        try String(contentsOf: data.appendingPathComponent("sort_history.jsonl"), encoding: .utf8)
            .split(separator: "\n").map {
                try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any])
            }
    }

    private func makeAppBundle(_ downloads: URL, name: String) throws -> URL {
        let app = downloads.appendingPathComponent(name, isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let executable = macOS.appendingPathComponent("Fixture")
        try Data("synthetic executable, never launched".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data(name.utf8).write(to: contents.appendingPathComponent("payload"))
        return app
    }

    @MainActor
    private func waitForCompletion(_ watcher: SandboxWatcher, count: Int) async throws {
        for _ in 0..<350 {
            if watcher.sortLaunchCount >= count && !watcher.sortingInProgress { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(watcher.sortLaunchCount, count,
                       "last result: \(watcher.lastSortResult); readiness: \(watcher.readinessStatus)")
        XCTAssertFalse(watcher.sortingInProgress)
        XCTAssertNil(watcher.processingFilename)
    }

    @MainActor
    func testParallelAndSuccessiveDownloadsWithRepeatedEvents() async throws {
        let (downloads, data, watcher) = try fixture()
        watcher.automaticSortingEnabled = true
        watcher.start()
        defer { watcher.stop() }
        var starts: [String] = []
        var states: [Bool] = []
        let observation = watcher.$sortingInProgress.dropFirst().sink { active in
            states.append(active)
            if active { starts.append(watcher.processingFilename ?? "MISSING") }
        }
        defer { observation.cancel() }
        for name in ["first.pdf", "second.pdf"] {
            try Data("synthetic text \(name)".utf8).write(to: downloads.appendingPathComponent(name))
        }
        try await waitForCompletion(watcher, count: 2)
        XCTAssertEqual(Set(starts), Set(["first.pdf", "second.pdf"]))
        try Data("third completed download".utf8).write(to: downloads.appendingPathComponent("third.txt"))
        try await waitForCompletion(watcher, count: 3)
        XCTAssertEqual(starts.last, "third.txt")
        XCTAssertEqual(states, [true, false, true, false, true, false])
        let before = try records(data)
        XCTAssertEqual(before.filter { $0["event"] as? String == "planned" }.count, 3)
        XCTAssertEqual(before.filter { $0["event"] as? String == "applied" }.count, 3)
        // Root events, already sorted category contents, and service-data writes
        // must not create additional candidates or launches.
        for index in 0..<4 {
            try Data("event".utf8).write(to: downloads.appendingPathComponent(".event-\(index)"))
            try Data("service update".utf8).write(to: data.appendingPathComponent("status"))
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        try await Task.sleep(nanoseconds: 6_500_000_000)
        XCTAssertEqual(watcher.sortLaunchCount, 3)
        XCTAssertFalse(watcher.sortingInProgress)
        XCTAssertEqual(try records(data).count, before.count)
    }

    @MainActor
    func testAutomaticSortingIncludesOnlyNewStableAppBundles() async throws {
        let (downloads, data, watcher) = try fixture()
        let existing = try makeAppBundle(downloads, name: "Existing.app")
        watcher.automaticSortingEnabled = true
        watcher.start()
        defer { watcher.stop() }
        XCTAssertTrue(watcher.showExistingDownloadsOffer)
        try await Task.sleep(nanoseconds: 300_000_000)
        let incoming = try makeAppBundle(downloads, name: "New.app")
        try await waitForCompletion(watcher, count: 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: existing.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: incoming.path))
        let moved = downloads.appendingPathComponent("Программы/New.app", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        let events = try records(data)
        let planned = try XCTUnwrap(events.first { $0["event"] as? String == "planned" })
        XCTAssertEqual(planned["file_kind"] as? String, "app_bundle")
        try await Task.sleep(nanoseconds: 5_500_000_000)
        XCTAssertEqual(watcher.sortLaunchCount, 1, "Repeated watcher events must not re-sort a completed app bundle")
    }

    @MainActor
    func testManuallyReturnedUnknownFileIsExpectedSkipAndOtherDownloadsContinue() async throws {
        let (downloads, data, watcher) = try fixture()
        let unknown = downloads.appendingPathComponent("watch")
        try Data("unknown type synthetic fixture".utf8).write(to: unknown)
        let client = SortEngineClient(
            scriptURL: project.appendingPathComponent("Engine/sort.py"),
            downloadsDirectory: downloads,
            dataDirectory: data,
            baseEnvironment: ["TMPDIR": downloads.deletingLastPathComponent().path]
        )
        let initialSort = client.makeProcess(arguments: ["--file", unknown.lastPathComponent])
        let initialOutput = Pipe()
        initialSort.standardOutput = initialOutput
        initialSort.standardError = initialOutput
        try initialSort.run()
        let initialText = initialOutput.fileHandleForReading.readDataToEndOfFile()
        initialSort.waitUntilExit()
        XCTAssertEqual(initialSort.terminationStatus, 0, String(decoding: initialText, as: UTF8.self))
        let categorized = downloads.appendingPathComponent("Остальное/watch")
        XCTAssertTrue(FileManager.default.fileExists(atPath: categorized.path))
        let firstPlan = try XCTUnwrap(records(data).first { $0["event"] as? String == "planned" })
        let operationID = try XCTUnwrap(firstPlan["id"] as? String)

        watcher.automaticSortingEnabled = true
        watcher.start()
        defer { watcher.stop() }
        let undo = client.makeProcess(arguments: ["--independent-toggle", operationID, "location"])
        let output = Pipe()
        undo.standardOutput = output
        undo.standardError = output
        try undo.run()
        let undoOutput = output.fileHandleForReading.readDataToEndOfFile()
        undo.waitUntilExit()
        XCTAssertEqual(undo.terminationStatus, 0, String(decoding: undoOutput, as: UTF8.self))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknown.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: categorized.path))

        let journalBeforeExpectedSkip = try records(data)
        try await waitForCompletion(watcher, count: 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknown.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: categorized.path))
        XCTAssertFalse(watcher.lastSortFailed)
        XCTAssertTrue(watcher.lastSortResult.contains("Повторная сортировка пропущена"), watcher.lastSortResult)
        XCTAssertEqual(try records(data).count, journalBeforeExpectedSkip.count,
                       "The expected watcher skip must not append a second sort operation")
        try await Task.sleep(nanoseconds: 6_500_000_000)
        XCTAssertEqual(watcher.sortLaunchCount, 1, "A manually returned file must not enter a retry loop")

        let neighbor = downloads.appendingPathComponent("neighbor.pdf")
        try Data("another completed download".utf8).write(to: neighbor)
        try await waitForCompletion(watcher, count: 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("Документы/neighbor.pdf").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: unknown.path))
        XCTAssertFalse(watcher.lastSortFailed)
    }

    @MainActor
    func testNoOpSuccessDoesNotRetryAndRestartPreservesBaseline() async throws {
        let (downloads, _, watcher) = try fixture(script: "print('Nothing moved')\n")
        watcher.automaticSortingEnabled = true
        watcher.start()
        defer { watcher.stop() }
        let first = downloads.appendingPathComponent("first.pdf")
        try Data("first".utf8).write(to: first)
        try await waitForCompletion(watcher, count: 1)
        try await Task.sleep(nanoseconds: 6_500_000_000)
        XCTAssertEqual(watcher.sortLaunchCount, 1)
        XCTAssertFalse(watcher.lastSortFailed)
        watcher.automaticSortingEnabled = false
        watcher.stop()
        try Data("while disabled".utf8).write(to: downloads.appendingPathComponent("disabled.pdf"))
        watcher.automaticSortingEnabled = true
        watcher.start()
        try Data("new".utf8).write(to: downloads.appendingPathComponent("new.pdf"))
        try await waitForCompletion(watcher, count: 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
    }

    @MainActor
    func testReplacementAtSamePathDuringProcessingIsNotLost() async throws {
        let (downloads, _, watcher) = try fixture(script: "import time\ntime.sleep(3)\nprint('synthetic slow completion')\n")
        watcher.automaticSortingEnabled = true
        watcher.start()
        defer { watcher.stop() }
        let incoming = downloads.appendingPathComponent("replacement.pdf")
        try Data("original".utf8).write(to: incoming)
        for _ in 0..<150 {
            if watcher.sortingInProgress { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertTrue(watcher.sortingInProgress)
        try FileManager.default.moveItem(at: incoming, to: downloads.appendingPathComponent(".old-file"))
        try Data("different identity".utf8).write(to: incoming)
        try await waitForCompletion(watcher, count: 2)
        XCTAssertEqual(try Data(contentsOf: incoming), Data("different identity".utf8))
    }
    @MainActor
    func testEngineFailureIsNotRetriedByEveryPoll() async throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "watcher-failure")
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let data = root.appendingPathComponent("Data", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        // A real Engine error: the managed destination is occupied by a regular file.
        try Data("not a directory".utf8).write(to: downloads.appendingPathComponent("Документы"))
        let watcher = SandboxWatcher(downloadsDirectory: downloads,
            sorterScript: project.appendingPathComponent("Engine/sort.py"), dataDirectory: data,
            projectRoot: project, allowsIsolatedTestPaths: true,
            preferences: IsolatedDownloadsPreferenceStore())
        watcher.automaticSortingEnabled = true
        watcher.start()
        defer { watcher.stop() }
        let file = downloads.appendingPathComponent("SiloWell-Test-2026.pdf")
        try Data("This is plain text, not a PDF.".utf8).write(to: file)
        for _ in 0..<150 {
            if watcher.sortLaunchCount > 0 && !watcher.sortingInProgress { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(watcher.sortLaunchCount, 1)
        XCTAssertTrue(watcher.lastSortResult.contains("Ошибка"), watcher.lastSortResult)
        let failedRecords = try records(data)
        XCTAssertEqual(failedRecords.filter { $0["event"] as? String == "planned" }.count, 1)
        XCTAssertEqual(failedRecords.filter { $0["event"] as? String == "failed" }.count, 1)
        try await Task.sleep(nanoseconds: 7_000_000_000)
        XCTAssertEqual(watcher.sortLaunchCount, 1, "Engine errors must not cause a retry loop")
        XCTAssertFalse(watcher.sortingInProgress)
        XCTAssertNil(watcher.processingFilename)
        XCTAssertTrue(watcher.lastSortFailed)
        XCTAssertEqual(try records(data).count, failedRecords.count)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))

        // A neighboring success must not hide the real failure from this monitoring session.
        try FileManager.default.removeItem(at: downloads.appendingPathComponent("Документы"))
        try FileManager.default.createDirectory(at: downloads.appendingPathComponent("Документы"),
                                                withIntermediateDirectories: false)
        let neighbor = downloads.appendingPathComponent("neighbor.pdf")
        try Data("safe neighboring success".utf8).write(to: neighbor)
        try await waitForCompletion(watcher, count: 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: neighbor.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("Документы/neighbor.pdf").path))
        XCTAssertTrue(watcher.lastSortFailed)
        XCTAssertTrue(watcher.lastSortError?.contains("Ошибка сортировки") == true)
        XCTAssertTrue(watcher.lastSortResult.contains("Перемещено:"))

        // An explicit new monitoring session clears the resolved, session-scoped error.
        watcher.stop()
        watcher.start()
        XCTAssertFalse(watcher.lastSortFailed)
        XCTAssertNil(watcher.lastSortError)
    }
    @MainActor
    func testCompletedTextPDFDoesNotLaunchEngineAgain() async throws {
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "watcher-cycle")
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let data = root.appendingPathComponent("Data", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let watcher = SandboxWatcher(downloadsDirectory: downloads,
            sorterScript: project.appendingPathComponent("Engine/sort.py"), dataDirectory: data,
            projectRoot: project, allowsIsolatedTestPaths: true,
            preferences: IsolatedDownloadsPreferenceStore())
        watcher.automaticSortingEnabled = true
        watcher.start()
        defer { watcher.stop() }
        XCTAssertTrue(watcher.isMonitoring)
        let file = downloads.appendingPathComponent("SiloWell-Test-2026.pdf")
        try Data("This is plain text, not a PDF.".utf8).write(to: file)
        for _ in 0..<150 {
            if watcher.sortLaunchCount > 0 && !watcher.sortingInProgress { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(watcher.sortLaunchCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(watcher.lastSortResult.contains("Перемещено:"), watcher.lastSortResult)
        try await Task.sleep(nanoseconds: 6_500_000_000)
        XCTAssertEqual(watcher.sortLaunchCount, 1, "Idle polling must not launch Engine again")
        XCTAssertFalse(watcher.sortingInProgress)
        XCTAssertNil(watcher.processingFilename)
        XCTAssertTrue(watcher.lastSortResult.contains("Перемещено:"), watcher.lastSortResult)
    }
    @MainActor
    func testExistingPartialStaysAfterCompletionAndOfferIsNotRepeated() async throws {
        let (downloads, _, watcher) = try fixture()
        let old = downloads.appendingPathComponent("old.txt")
        let partial = downloads.appendingPathComponent("incoming.crdownload")
        try Data("old".utf8).write(to: old)
        try Data("new".utf8).write(to: partial)
        watcher.automaticSortingEnabled = true
        watcher.start()
        defer { watcher.stop() }
        XCTAssertTrue(watcher.showExistingDownloadsOffer)
        watcher.showExistingDownloadsOffer = false
        try FileManager.default.moveItem(at: partial, to: downloads.appendingPathComponent("incoming.txt"))
        try Data("new completed file".utf8).write(to: downloads.appendingPathComponent("new.txt"))
        try await waitForCompletion(watcher, count: 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloads.appendingPathComponent("incoming.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: old.path))
        XCTAssertFalse(watcher.showExistingDownloadsOffer)
        watcher.stop()
        watcher.start()
        XCTAssertFalse(watcher.showExistingDownloadsOffer)
    }

}
