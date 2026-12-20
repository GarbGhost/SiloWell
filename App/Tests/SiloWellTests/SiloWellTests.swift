import XCTest
import Foundation
@testable import SiloWellApp

final class SiloWellTests: XCTestCase {
    func testEnvironmentIsReady() {
        XCTAssertTrue(true, "Тестовая среда SiloWell работает")
    }

    @MainActor
    func testManualAutomationOnlySortsFilesCreatedAfterEnablement() async throws {
        let project = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fixtureRoot = try TestFixtureSupport.makeDirectory(for: self, prefix: "manual-automation")
        let downloads = fixtureRoot.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let data = fixtureRoot.appendingPathComponent("Data", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let script = project.appendingPathComponent("Engine/sort.py")
        let suffix = UUID().uuidString
        let existing = downloads.appendingPathComponent("preexisting-\(suffix).pdf")
        let existingPartial = downloads.appendingPathComponent("partial-\(suffix).download")
        let completedExistingPartial = downloads.appendingPathComponent("partial-\(suffix).pdf")
        let incoming = downloads.appendingPathComponent("incoming-\(suffix).pdf")
        let fixtureFiles = [existing, existingPartial, completedExistingPartial, incoming]
        guard fixtureFiles.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) else {
            throw NSError(
                domain: "SiloWellTests.Fixture",
                code: 7,
                userInfo: [NSLocalizedDescriptionKey: "Refusing to overwrite an existing Downloads sandbox fixture"]
            )
        }
        let preferences = InMemoryDownloadsPreferenceStore()
        let watcher = SandboxWatcher(
            downloadsDirectory: downloads,
            sorterScript: script,
            dataDirectory: data,
            projectRoot: script.deletingLastPathComponent().deletingLastPathComponent(),
            allowsIsolatedTestPaths: true,
            preferences: preferences
        )
        var sortedFile: URL?

        try Data("preexisting sandbox fixture".utf8).write(to: existing)
        try Data("partial sandbox fixture".utf8).write(to: existingPartial)
        defer {
            watcher.automaticSortingEnabled = false
            watcher.stop()
            try? FileManager.default.removeItem(at: existing)
            try? FileManager.default.removeItem(at: existingPartial)
            try? FileManager.default.removeItem(at: completedExistingPartial)
            try? FileManager.default.removeItem(at: incoming)
            if let sortedFile,
               sortedFile.standardizedFileURL.path.hasPrefix(downloads.standardizedFileURL.path + "/") {
                try? FileManager.default.removeItem(at: sortedFile)
                let category = sortedFile.deletingLastPathComponent()
                let categoryName = category.lastPathComponent
                if !categoryName.isEmpty,
                   let values = try? category.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                   values.isDirectory == true,
                   values.isSymbolicLink != true,
                   let entries = try? FileManager.default.contentsOfDirectory(atPath: category.path),
                   entries.isEmpty {
                    try? FileManager.default.removeItem(at: category)
                }
            }
        }

        watcher.start()
        XCTAssertFalse(watcher.automaticSortingEnabled, "Automation must start disabled")
        watcher.automaticSortingEnabled = true
        try FileManager.default.moveItem(at: existingPartial, to: completedExistingPartial)
        let incomingBytes = Data("new sandbox fixture".utf8)
        try Data(incomingBytes.prefix(12)).write(to: incoming)

        let journal = data.appendingPathComponent("sort_history.jsonl")
        try await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: incoming.path),
            "A file still being written must remain in the root before its contents stabilize"
        )
        XCTAssertFalse(
            (try? String(contentsOf: journal, encoding: .utf8))?.contains("\"old_name\":\"\(incoming.lastPathComponent)\"") ?? false,
            "The watcher must not plan a move while the incoming file is still being written"
        )
        let incomingWriter = try FileHandle(forWritingTo: incoming)
        try incomingWriter.seekToEnd()
        try incomingWriter.write(contentsOf: Data(incomingBytes.suffix(incomingBytes.count - 12)))
        try incomingWriter.close()
        let incomingSHA256 = try FileHasher.sha256(at: incoming)
        for _ in 0..<30 {
            if let content = try? String(contentsOf: journal, encoding: .utf8),
               content.contains("\"old_name\":\"\(incoming.lastPathComponent)\"") {
                let records = content.split(separator: "\n").compactMap { line in
                    try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                }
                if let planned = records.first(where: {
                    $0["old_name"] as? String == incoming.lastPathComponent
                        && $0["event"] as? String == "planned"
                }), let operationID = planned["id"] as? String,
                   records.contains(where: {
                       $0["id"] as? String == operationID && $0["event"] as? String == "applied"
                   }), let category = planned["category"] as? String,
                   let name = planned["new_name"] as? String {
                    sortedFile = downloads.appendingPathComponent(category).appendingPathComponent(name)
                    break
                }
            }
            try await Task.sleep(nanoseconds: 1_000_000_000)
        }

        XCTAssertTrue(FileManager.default.fileExists(atPath: existing.path), "Files present when enabled must remain untouched")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: completedExistingPartial.path),
            "A partial file present when enabled must remain untouched after it finishes"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: incoming.path), "The newly completed file should be sorted")
        XCTAssertNotNil(
            sortedFile,
            "events=\(watcher.events), last=\(watcher.lastCompletedDownload), status=\(watcher.readinessStatus)"
        )
        try await Task.sleep(nanoseconds: 4_500_000_000)
        XCTAssertTrue(
            watcher.lastSortResult.contains("Перемещено:"),
            "The Python command result should reach the watcher state: \(watcher.lastSortResult)"
        )
        let settledRecords = (try? String(contentsOf: journal, encoding: .utf8))?
            .split(separator: "\n")
            .compactMap { line in
                try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            } ?? []
        XCTAssertEqual(
            settledRecords.filter {
                $0["old_name"] as? String == incoming.lastPathComponent
                    && $0["event"] as? String == "planned"
            }.count,
            1,
            "Repeated watcher checks must not create another sort operation for a completed file"
        )
        if let sortedFile {
            XCTAssertTrue(FileManager.default.fileExists(atPath: sortedFile.path))
            XCTAssertEqual(try Data(contentsOf: sortedFile), incomingBytes)
            XCTAssertEqual(try FileHasher.sha256(at: sortedFile), incomingSHA256)
        }
    }

    @MainActor
    func testIndependentLocationUndoRemainsInDownloadsRootAfterWatcherWait() async throws {
        let temporary = try TestFixtureSupport.makeDirectory(for: self, prefix: "undo-watcher")
        let downloads = temporary.appendingPathComponent("Downloads", isDirectory: true)
        let data = temporary.appendingPathComponent("Data", isDirectory: true)
        try FileManager.default.createDirectory(
            at: downloads,
            withIntermediateDirectories: true
        )
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Engine/sort.py")
        let source = downloads.appendingPathComponent("undo-regression.pdf")
        let originalBytes = Data("sandbox fixture".utf8)
        try originalBytes.write(to: source)
        let originalSHA256 = try FileHasher.sha256(at: source)
        let preferences = InMemoryDownloadsPreferenceStore()

        let watcher = SandboxWatcher(
            downloadsDirectory: downloads,
            sorterScript: script,
            dataDirectory: data,
            projectRoot: script.deletingLastPathComponent().deletingLastPathComponent(),
            allowsIsolatedTestPaths: true,
            preferences: preferences
        )
        watcher.start()
        XCTAssertTrue(watcher.isMonitoring, "The synthetic watcher fixture must be actively monitored")
        defer {
            watcher.automaticSortingEnabled = false
            watcher.stop()
        }

        try runSorter(script: script, downloads: downloads, data: data, arguments: ["--apply"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        let moved = downloads.appendingPathComponent("Документы/undo-regression.pdf")
        XCTAssertTrue(FileManager.default.fileExists(atPath: moved.path))
        XCTAssertEqual(try FileHasher.sha256(at: moved), originalSHA256)

        watcher.automaticSortingEnabled = true
        let initialHistory = try runSorter(script: script, downloads: downloads, data: data, arguments: ["--history"])
        let historyObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(initialHistory.utf8)) as? [String: Any]
        )
        let operations = try XCTUnwrap(historyObject["operations"] as? [[String: Any]])
        let operationID = try XCTUnwrap(operations.first?["id"] as? String)
        try runSorter(
            script: script, downloads: downloads, data: data,
            arguments: ["--independent-toggle", operationID, "location"]
        )

        try await Task.sleep(nanoseconds: 5_000_000_000)

        XCTAssertTrue(
            FileManager.default.fileExists(atPath: source.path),
            "Undo-restored file should remain in the Downloads root"
        )
        XCTAssertEqual(try Data(contentsOf: source), originalBytes)
        XCTAssertEqual(try FileHasher.sha256(at: source), originalSHA256)
        XCTAssertFalse(FileManager.default.fileExists(atPath: moved.path))
        let history = try runSorter(script: script, downloads: downloads, data: data, arguments: ["--history"])
        XCTAssertTrue(history.contains("independent_committed"), history)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path), "Watcher must not move the restored file again")
    }

    private func runSorter(
        script: URL,
        downloads: URL,
        data: URL,
        arguments: [String]
    ) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", script.path] + arguments
        process.environment = ProcessInfo.processInfo.environment.merging([
            "SMART_DOWNLOADS_DOWNLOADS": downloads.path,
            "SMART_DOWNLOADS_DATA": data.path
        ]) { _, new in new }
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let result = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: result, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw NSError(
                domain: "SiloWellTests.Sorter",
                code: Int(process.terminationStatus),
                userInfo: [NSLocalizedDescriptionKey: text]
            )
        }
        return text
    }
}
