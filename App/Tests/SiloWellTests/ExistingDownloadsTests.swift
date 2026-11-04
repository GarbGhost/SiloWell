import XCTest
@testable import SiloWellApp

final class ExistingDownloadsTests: XCTestCase {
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
        XCTAssertTrue(model.selected.isEmpty)
        XCTAssertEqual(model.files.count, 1)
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
