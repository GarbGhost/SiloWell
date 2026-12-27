import XCTest
@testable import SiloWellApp

final class ExistingDownloadsTests: XCTestCase {
    private func execute(_ client: SortEngineClient, _ arguments: [String]) async throws -> (Int32, String) {
        try await Task.detached {
            let process = client.makeProcess(arguments: arguments)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }.value
    }

    @MainActor
    func testWatcherWinsConsentRaceWithoutFalseBatchFailure() async throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "manual-watcher-consent")
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let data = root.appendingPathComponent("Data", isDirectory: true)
        for directory in [downloads, data] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let client = SortEngineClient(scriptURL: project.appendingPathComponent("Engine/sort.py"), downloadsDirectory: downloads, dataDirectory: data)
        let app = downloads.appendingPathComponent("Pretype.app/Contents", isDirectory: true)
        try FileManager.default.createDirectory(at: app.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture", "CFBundleIdentifier": "test.fixture"], format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Info.plist"))
        let executable = app.appendingPathComponent("MacOS/Fixture")
        try Data("not executed".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data("unknown extensionless file".utf8).write(to: downloads.appendingPathComponent("watch-debug-test"))
        let model = ExistingDownloadsModel(client: client)
        await model.refresh()
        XCTAssertNil(model.error)
        let watched = try XCTUnwrap(model.files.first { $0.name == "watch-debug-test" })
        model.selected = Set(model.files.map(\.id))
        // Completion of this real watcher command is the synchronization point;
        // the UI retains exactly the consent snapshot it showed before the move.
        let auto = try await execute(client, ["--file", watched.name, "--expected-file-id", watched.file_id])
        XCTAssertEqual(auto.0, 0, auto.1)
        await model.sortSelected()
        XCTAssertEqual(model.successes.count, 1)
        XCTAssertEqual(model.alreadySorted, [watched.id])
        XCTAssertTrue(model.skipped.isEmpty)
        XCTAssertTrue(model.failures.isEmpty)
        XCTAssertEqual(model.completed, 2)
        XCTAssertFalse(model.canSort)
        let journal = data.appendingPathComponent("sort_history.jsonl")
        let before = try Data(contentsOf: journal)
        await model.sortSelected()
        XCTAssertEqual(try Data(contentsOf: journal), before)
        let duplicateAuto = try await execute(client, ["--file", watched.name, "--expected-file-id", watched.file_id])
        XCTAssertEqual(duplicateAuto.0, 0, duplicateAuto.1)
        XCTAssertEqual(try Data(contentsOf: journal), before)
        let records = try before.split(separator: 10).map { try JSONSerialization.jsonObject(with: Data($0)) as! [String: Any] }
        XCTAssertEqual(records.filter { $0["event"] as? String == "planned" }.count, 2)
        XCTAssertEqual(records.filter { $0["event"] as? String == "applied" }.count, 2)
    }
    @MainActor
    func testConsentDefaultsPartialFailureAndRefresh() async throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "existing-consent")
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let data = root.appendingPathComponent("Data", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        for name in ["one.txt", "two.txt"] { try Data(name.utf8).write(to: downloads.appendingPathComponent(name)) }
        let model = ExistingDownloadsModel(client: SortEngineClient(scriptURL: project.appendingPathComponent("Engine/sort.py"), downloadsDirectory: downloads, dataDirectory: data))
        await model.refresh()
        XCTAssertNil(model.error)
        XCTAssertEqual(model.files.count, 2)
        XCTAssertTrue(model.selected.isEmpty)
        XCTAssertFalse(model.canSort)
        await model.sortSelected()
        XCTAssertEqual(model.total, 0)
        let changed = try XCTUnwrap(model.files.first)
        try Data("changed".utf8).write(to: downloads.appendingPathComponent(changed.name))
        model.selected = Set(model.files.map(\.id))
        await model.sortSelected()
        XCTAssertEqual(model.completed, 2)
        XCTAssertEqual(model.successes.count, 1)
        XCTAssertEqual(model.failures.count, 1)
        XCTAssertFalse(model.isBusy)
        XCTAssertTrue(FileManager.default.fileExists(atPath: downloads.appendingPathComponent(changed.name).path))
        await model.refresh()
        XCTAssertEqual(model.files.count, 1)
        XCTAssertEqual(model.selected, Set(model.files.map(\.id)))
    }
    @MainActor
    func testManualBatchAndLiveWatcherShareEngineWithoutDuplicateMoves() async throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "existing-concurrent")
        let downloads = root.appendingPathComponent("Downloads", isDirectory: true)
        let data = root.appendingPathComponent("Data", isDirectory: true)
        for directory in [downloads, data] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let script = project.appendingPathComponent("Engine/sort.py")
        for name in ["old-one.txt", "old-two.txt"] { try Data(name.utf8).write(to: downloads.appendingPathComponent(name)) }
        let model = ExistingDownloadsModel(client: SortEngineClient(scriptURL: script, downloadsDirectory: downloads, dataDirectory: data))
        await model.refresh()
        XCTAssertEqual(model.files.count, 2)
        model.selected = Set(model.files.map(\.id))
        let watcher = SandboxWatcher(downloadsDirectory: downloads, sorterScript: script, dataDirectory: data,
                                     projectRoot: project, allowsIsolatedTestPaths: true,
                                     preferences: IsolatedDownloadsPreferenceStore())
        watcher.automaticSortingEnabled = true
        watcher.start()
        XCTAssertTrue(watcher.isMonitoring, "The fixture must satisfy the production watcher path contract")
        defer { watcher.stop() }
        let batch = Task { await model.sortSelected() }
        for name in ["new-one.txt", "new-two.txt"] { try Data(name.utf8).write(to: downloads.appendingPathComponent(name)) }
        await batch.value
        for _ in 0..<350 {
            if watcher.sortLaunchCount == 2 && !watcher.sortingInProgress { break }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTAssertEqual(model.successes.count, 2)
        XCTAssertTrue(model.failures.isEmpty)
        XCTAssertEqual(watcher.sortLaunchCount, 2)
        XCTAssertFalse(watcher.lastSortFailed)
        let records = try String(contentsOf: data.appendingPathComponent("sort_history.jsonl"), encoding: .utf8)
            .split(separator: "\n").map { try XCTUnwrap(JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any]) }
        XCTAssertEqual(records.filter { $0["event"] as? String == "applied" }.count, 4)
        XCTAssertEqual(records.filter { $0["event"] as? String == "planned" }.count, 4)
        for name in ["old-one.txt", "old-two.txt", "new-one.txt", "new-two.txt"] {
            XCTAssertEqual(try String(contentsOf: downloads.appendingPathComponent("Документы/" + name), encoding: .utf8), name)
        }
    }

}
