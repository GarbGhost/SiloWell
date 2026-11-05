import Foundation
import Darwin
import XCTest
@testable import SiloWellApp

final class SortEngineClientTests: XCTestCase {
    func testDownloadsEngineBridgePreviewApplyIndependentLocationAndError() throws {
        let fixtureRoot = try TestFixtureSupport.makeDirectory(
            for: self,
            prefix: "downloads-engine-bridge"
        )
        let downloads = fixtureRoot.appendingPathComponent("Downloads", isDirectory: true)
        let data = fixtureRoot.appendingPathComponent("Data", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)

        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let script = project.appendingPathComponent("Engine/sort.py")
        let client = SortEngineClient(
            scriptURL: script,
            downloadsDirectory: downloads,
            dataDirectory: data
        )
        let source = downloads.appendingPathComponent("bridge-report.pdf")
        let bytes = Data("synthetic Swift to Python fixture".utf8)
        try bytes.write(to: source)

        let preview = try run(client, arguments: ["--preview"])
        XCTAssertEqual(preview.status, 0, preview.output)
        XCTAssertTrue(preview.output.contains("bridge-report.pdf → Документы/bridge-report.pdf"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: downloads.appendingPathComponent("Документы").path
        ))
        XCTAssertFalse(FileManager.default.fileExists(
            atPath: data.appendingPathComponent("sort_history.jsonl").path
        ))

        let applied = try run(client, arguments: ["--apply"])
        XCTAssertEqual(applied.status, 0, applied.output)
        let moved = downloads.appendingPathComponent("Документы/bridge-report.pdf")
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: moved), bytes)

        let history = try run(client, arguments: ["--history"])
        XCTAssertEqual(history.status, 0, history.output)
        let response = try JSONDecoder().decode(
            SortHistoryResponse.self,
            from: Data(history.output.utf8)
        )
        let operation = try XCTUnwrap(response.operations.first)
        XCTAssertEqual(operation.oldName, "bridge-report.pdf")
        XCTAssertEqual(operation.newName, "bridge-report.pdf")
        XCTAssertEqual(operation.category, "Документы")
        XCTAssertEqual(operation.event, "applied")
        XCTAssertFalse(operation.undoable)
        XCTAssertTrue(try XCTUnwrap(operation.independentCard).locationActionVisible)

        let undone = try run(client, arguments: ["--independent-toggle", operation.id, "location"])
        XCTAssertEqual(undone.status, 0, undone.output)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: source), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path))

        let restoredHistory = try run(client, arguments: ["--history"])
        XCTAssertEqual(restoredHistory.status, 0, restoredHistory.output)
        let restored = try JSONDecoder().decode(
            SortHistoryResponse.self,
            from: Data(restoredHistory.output.utf8)
        )
        XCTAssertEqual(restored.operations.first?.event, "independent_committed")
        XCTAssertFalse(try XCTUnwrap(restored.operations.first?.independentCard).isCategorized)
        XCTAssertFalse(try XCTUnwrap(restored.operations.first).undoable)

        let rejectedUndo = try run(client, arguments: ["--undo", "missing-operation"])
        XCTAssertEqual(rejectedUndo.status, 1, rejectedUndo.output)
        XCTAssertTrue(rejectedUndo.output.contains("Нет выполненной сортировки"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: source), bytes)

        let incoming = downloads.appendingPathComponent("watcher-fixture.pdf")
        try bytes.write(to: incoming)
        let staleIdentifier = try run(client, arguments: [
            "--file", incoming.lastPathComponent,
            "--expected-file-id", "0:0"
        ])
        XCTAssertEqual(staleIdentifier.status, 1, staleIdentifier.output)
        XCTAssertTrue(FileManager.default.fileExists(atPath: incoming.path))

        var statBuffer = stat()
        XCTAssertEqual(lstat(incoming.path, &statBuffer), 0)
        let expectedIdentifier = "\(statBuffer.st_dev):\(statBuffer.st_ino)"
        let singleFileSort = try run(client, arguments: [
            "--file", incoming.lastPathComponent,
            "--expected-file-id", expectedIdentifier
        ])
        XCTAssertEqual(singleFileSort.status, 0, singleFileSort.output)
        let watchedTarget = downloads.appendingPathComponent("Документы/watcher-fixture.pdf")
        XCTAssertFalse(FileManager.default.fileExists(atPath: incoming.path))
        XCTAssertEqual(try Data(contentsOf: watchedTarget), bytes)

        let journalURL = data.appendingPathComponent("sort_history.jsonl")
        let journalBeforeClear = try Data(contentsOf: journalURL)
        let historyBeforeClear = try run(client, arguments: ["--history"])
        let historyRows = try JSONDecoder().decode(
            SortHistoryResponse.self,
            from: Data(historyBeforeClear.output.utf8)
        ).operations
        let operationToProtect = try XCTUnwrap(historyRows.first { $0.oldName == incoming.lastPathComponent })
        let clear = try run(client, arguments: ["--clear-history"])
        XCTAssertEqual(clear.status, 0, clear.output)
        let journalAfterClear = try Data(contentsOf: journalURL)
        XCTAssertTrue(journalAfterClear.starts(with: journalBeforeClear))
        XCTAssertTrue(String(decoding: journalAfterClear, as: UTF8.self).contains("history_cleared"))
        let historyAfterClear = try run(client, arguments: ["--history"])
        XCTAssertEqual(historyAfterClear.status, 0, historyAfterClear.output)
        let clearedRows = try JSONDecoder().decode(
            SortHistoryResponse.self,
            from: Data(historyAfterClear.output.utf8)
        ).operations
        XCTAssertTrue(clearedRows.isEmpty)
        let oldUndo = try run(client, arguments: ["--undo", operationToProtect.id])
        XCTAssertEqual(oldUndo.status, 1)
        XCTAssertEqual(try Data(contentsOf: watchedTarget), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: incoming.path))

        let configuredProcess = client.makeProcess(arguments: ["--history"])
        XCTAssertEqual(configuredProcess.executableURL?.path, "/usr/bin/env")
        XCTAssertEqual(configuredProcess.arguments?.prefix(2).joined(separator: " "), "\(PythonRuntimeResolver.command) -B")
        XCTAssertEqual(configuredProcess.environment?["PYTHONDONTWRITEBYTECODE"], "1")
        XCTAssertEqual(configuredProcess.environment?["SMART_DOWNLOADS_DOWNLOADS"], downloads.path)
        XCTAssertEqual(configuredProcess.environment?["SMART_DOWNLOADS_DATA"], data.path)
    }

    func testExistingAppBundleRequiresPreviewConsentAndUsesAtomicHistoryRoute() throws {
        let fixtureRoot = try TestFixtureSupport.makeDirectory(for: self, prefix: "downloads-engine-app")
        let downloads = fixtureRoot.appendingPathComponent("Downloads", isDirectory: true)
        let data = fixtureRoot.appendingPathComponent("Data", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let client = SortEngineClient(scriptURL: project.appendingPathComponent("Engine/sort.py"),
                                      downloadsDirectory: downloads, dataDirectory: data)
        let app = downloads.appendingPathComponent("Pretype.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let executable = macOS.appendingPathComponent("Fixture")
        try Data("synthetic executable; never launch".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data("bundle payload".utf8).write(to: contents.appendingPathComponent("payload"))
        let internalLink = contents.appendingPathComponent("Current")
        let linkResult = "payload".withCString { target in
            internalLink.path.withCString { path in symlink(target, path) }
        }
        XCTAssertEqual(linkResult, 0)

        let unconfirmed = try run(client, arguments: ["--apply"])
        XCTAssertEqual(unconfirmed.status, 0, unconfirmed.output)
        XCTAssertTrue(try app.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: data.appendingPathComponent("sort_history.jsonl").path))

        let preview = try run(client, arguments: ["--existing-preview"])
        XCTAssertEqual(preview.status, 0, preview.output)
        let previewObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(preview.output.utf8)) as? [String: Any])
        let rows = try XCTUnwrap(previewObject["files"] as? [[String: Any]])
        let row = try XCTUnwrap(rows.first { $0["name"] as? String == app.lastPathComponent })
        XCTAssertEqual(row["category"] as? String, "Программы")
        XCTAssertEqual(row["file_kind"] as? String, "app_bundle")
        let encodedConsent = String(decoding: try JSONSerialization.data(withJSONObject: row), as: UTF8.self)
        let applied = try run(client, arguments: ["--existing-file", encodedConsent])
        XCTAssertEqual(applied.status, 0, applied.output)
        let moved = downloads.appendingPathComponent("Программы/Pretype.app", isDirectory: true)
        XCTAssertTrue(try moved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        XCTAssertEqual(try Data(contentsOf: moved.appendingPathComponent("Contents/payload")), Data("bundle payload".utf8))
        XCTAssertTrue(try moved.appendingPathComponent("Contents/Current")
            .resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)

        let history = try run(client, arguments: ["--history"])
        XCTAssertEqual(history.status, 0, history.output)
        let rowInHistory = try XCTUnwrap(JSONDecoder().decode(SortHistoryResponse.self, from: Data(history.output.utf8)).operations.first)
        XCTAssertTrue(try XCTUnwrap(rowInHistory.independentCard).locationActionAvailable)
        let returned = try run(client, arguments: ["--independent-toggle", rowInHistory.id, "location"])
        XCTAssertEqual(returned.status, 0, returned.output)
        XCTAssertTrue(try app.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
        let recategorized = try run(client, arguments: ["--independent-toggle", rowInHistory.id, "location"])
        XCTAssertEqual(recategorized.status, 0, recategorized.output)
        XCTAssertTrue(try moved.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
    }

    func testMultiFileApplyHistoryReorderingKeepsUndoIDsAndActionsBoundToFiles() throws {
        let fixtureRoot = try TestFixtureSupport.makeDirectory(for: self, prefix: "history-multifile-sort")
        let downloads = fixtureRoot.appendingPathComponent("Downloads", isDirectory: true)
        let data = fixtureRoot.appendingPathComponent("Data", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let client = SortEngineClient(
            scriptURL: project.appendingPathComponent("Engine/sort.py"),
            downloadsDirectory: downloads,
            dataDirectory: data
        )
        let pdf = downloads.appendingPathComponent("annual-report.pdf")
        let jpeg = downloads.appendingPathComponent("holiday-photo.jpg")
        try Data("synthetic report".utf8).write(to: pdf)
        try Data("synthetic photo".utf8).write(to: jpeg)

        let applied = try run(client, arguments: ["--apply"])
        XCTAssertEqual(applied.status, 0, applied.output)
        let historyResult = try run(client, arguments: ["--history"])
        XCTAssertEqual(historyResult.status, 0, historyResult.output)
        let journalURL = data.appendingPathComponent("sort_history.jsonl")
        let journalBeforeReorder = try Data(contentsOf: journalURL)
        let rows = try JSONDecoder().decode(SortHistoryResponse.self, from: Data(historyResult.output.utf8)).operations
        XCTAssertEqual(rows.count, 2)
        let originalIDs = Set(rows.map(\.id))
        let ordered = SortHistoryOrder.ordered(rows, by: .fileType)
        XCTAssertEqual(Set(ordered.map(\.id)), originalIDs)
        XCTAssertEqual(ordered.map { URL(fileURLWithPath: $0.oldName).pathExtension.lowercased() }, ["jpg", "pdf"])
        XCTAssertEqual(try Data(contentsOf: journalURL), journalBeforeReorder)

        let selectedOperation = try XCTUnwrap(rows.first { $0.oldName == "annual-report.pdf" })
        let undone = try run(client, arguments: ["--independent-toggle", selectedOperation.id, "location"])
        XCTAssertEqual(undone.status, 0, undone.output)
        XCTAssertTrue(FileManager.default.fileExists(atPath: pdf.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: jpeg.path))

        let refreshed = try run(client, arguments: ["--history"])
        XCTAssertEqual(refreshed.status, 0, refreshed.output)
        let refreshedRows = try JSONDecoder().decode(SortHistoryResponse.self, from: Data(refreshed.output.utf8)).operations
        XCTAssertEqual(Set(refreshedRows.map(\.id)), originalIDs)
        XCTAssertEqual(refreshedRows.first { $0.id == selectedOperation.id }?.event, "independent_committed")
        XCTAssertFalse(try XCTUnwrap(refreshedRows.first { $0.id == selectedOperation.id }?.independentCard).isCategorized)
        XCTAssertEqual(refreshedRows.first { $0.oldName == "holiday-photo.jpg" }?.event, "applied")
    }

    func testSortingPresentationLeavesAppendOnlyJournalAndClearBoundaryUntouched() throws {
        let fixtureRoot = try TestFixtureSupport.makeDirectory(for: self, prefix: "history-sort-clear-boundary")
        let downloads = fixtureRoot.appendingPathComponent("Downloads", isDirectory: true)
        let data = fixtureRoot.appendingPathComponent("Data", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let client = SortEngineClient(
            scriptURL: project.appendingPathComponent("Engine/sort.py"),
            downloadsDirectory: downloads,
            dataDirectory: data
        )
        try Data("synthetic report".utf8).write(to: downloads.appendingPathComponent("annual-report.pdf"))
        try Data("synthetic image".utf8).write(to: downloads.appendingPathComponent("holiday-photo.jpg"))

        let applied = try run(client, arguments: ["--apply"])
        XCTAssertEqual(applied.status, 0, applied.output)
        let journalURL = data.appendingPathComponent("sort_history.jsonl")
        let beforeSort = try Data(contentsOf: journalURL)
        let firstHistory = try run(client, arguments: ["--history"])
        XCTAssertEqual(firstHistory.status, 0, firstHistory.output)
        let rows = try JSONDecoder().decode(SortHistoryResponse.self, from: Data(firstHistory.output.utf8)).operations
        XCTAssertEqual(rows.count, 2)
        let operationIDs = Set(rows.map(\.id))

        for preset in SortHistoryPreset.allCases {
            let sorted = SortHistoryOrder.ordered(rows, by: preset.order)
            XCTAssertEqual(Set(sorted.map(\.id)), operationIDs)
            XCTAssertEqual(try Data(contentsOf: journalURL), beforeSort)
        }
        XCTAssertEqual(rows.map(\.id).count, operationIDs.count)

        let cleared = try run(client, arguments: ["--clear-history"])
        XCTAssertEqual(cleared.status, 0, cleared.output)
        let journalAfterClear = try Data(contentsOf: journalURL)
        XCTAssertTrue(journalAfterClear.starts(with: beforeSort))
        XCTAssertTrue(String(decoding: journalAfterClear, as: UTF8.self).contains("history_cleared"))

        let refreshed = try run(client, arguments: ["--history"])
        XCTAssertEqual(refreshed.status, 0, refreshed.output)
        XCTAssertTrue(try JSONDecoder().decode(SortHistoryResponse.self, from: Data(refreshed.output.utf8)).operations.isEmpty)
        for operationID in operationIDs {
            let undo = try run(client, arguments: ["--undo", operationID])
            XCTAssertEqual(undo.status, 1, undo.output)
        }
        XCTAssertEqual(try Data(contentsOf: journalURL), journalAfterClear)
        XCTAssertEqual(try Data(contentsOf: downloads.appendingPathComponent("Документы/annual-report.pdf")), Data("synthetic report".utf8))
        XCTAssertEqual(try Data(contentsOf: downloads.appendingPathComponent("Изображения/holiday-photo.jpg")), Data("synthetic image".utf8))
    }

    private func run(
        _ client: SortEngineClient,
        arguments: [String]
    ) throws -> (status: Int32, output: String) {
        let process = client.makeProcess(arguments: arguments)
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: bytes, as: UTF8.self))
    }
}
