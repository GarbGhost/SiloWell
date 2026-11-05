import XCTest
import Darwin
@testable import SiloWellApp

final class SortHistoryPresentationTests: XCTestCase {
    private func item(
        _ id: String,
        _ name: String,
        _ timestamp: String,
        newName: String? = nil,
        event: String = "applied",
        undoable: Bool = true
    ) throws -> SortHistoryItem {
        let renamedName = newName ?? "renamed.\(URL(fileURLWithPath: name).pathExtension)"
        let json = #"{"id":"\#(id)","old_name":"\#(name)","new_name":"\#(renamedName)","category":"Документы","timestamp":"\#(timestamp)","event":"\#(event)","undoable":\#(undoable)}"#
        return try JSONDecoder().decode(SortHistoryItem.self, from: Data(json.utf8))
    }

    func testDateModesAreStableAndTypeModeUsesNormalizedExtensions() throws {
        let rows = [
            try item("pdf", "report.pdf", "2026-10-27T10:00:00Z"),
            try item("jpg", "photo.jpg", "2026-10-27T11:00:00Z"),
            try item("jpeg", "image.jpeg", "2026-10-27T11:00:00Z"),
            try item("mp4", "clip.mp4", "2026-10-27T09:00:00Z")
        ]
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .newestFirst).map(\.id), ["jpeg", "jpg", "pdf", "mp4"])
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .oldestFirst).map(\.id), ["mp4", "pdf", "jpeg", "jpg"])
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .fileType).map(\.id), ["jpeg", "jpg", "mp4", "pdf"])
        XCTAssertEqual(Set(SortHistoryOrder.ordered(rows, by: .fileType).map(\.id)), Set(rows.map(\.id)))
    }

    func testDateSortAcceptsFractionalSecondsOffsetsAndLegacyWholeSeconds() throws {
        let rows = [
            try item("new", "new.pdf", "2026-10-27T11:00:00.750000+00:00"),
            try item("old", "old.pdf", "2026-10-27T10:00:00+00:00"),
            try item("bad", "unknown.pdf", "not-an-iso-date")
        ]

        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .newestFirst).map(\.id), ["new", "old", "bad"])
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .oldestFirst).map(\.id), ["old", "new", "bad"])
    }

    func testLargeHistorySortEvaluatesPerEntryMetadataOnceAndKeepsEveryRow() throws {
        let rows = try (0..<5_000).map { index in
            try item("entry-\(index)", "report-\(index).pdf", "2026-10-27T10:00:00Z")
        }
        var sizeLookupCount = 0

        let ordered = SortHistoryOrder.ordered(rows, by: .newestFirst, fileSize: { _ in
            sizeLookupCount += 1
            return nil
        })

        XCTAssertEqual(ordered.count, rows.count)
        XCTAssertEqual(Set(ordered.map(\.id)).count, rows.count)
        XCTAssertEqual(sizeLookupCount, rows.count, "Sort keys must be prepared once per record, not inside the comparator.")
    }

    func testNameSortUsesCaseInsensitiveLocaleAwareAlphabeticalOrder() throws {
        let rows = [
            try item("s", "sukoji.pdf", "2026-10-27T12:00:00Z", newName: "sukoji.pdf"),
            try item("o", "Open Source.pdf", "2026-10-27T11:00:00Z", newName: "Open Source.pdf"),
            try item("i", "Ira.pdf", "2026-10-27T10:00:00Z", newName: "Ira.pdf")
        ]
        var order = SortHistoryOrder.newestFirst
        order.select(.name)

        XCTAssertEqual(
            SortHistoryOrder.ordered(rows, by: order, locale: Locale(identifier: "en_US")).map(\.id),
            ["i", "o", "s"]
        )
    }

    func testSizeSortKeepsUnknownSizesLastInBothDirections() throws {
        let rows = [
            try item("large", "large.pdf", "2026-10-27T10:00:00Z"),
            try item("missing", "missing.pdf", "2026-10-27T10:00:00Z"),
            try item("small", "small.pdf", "2026-10-27T10:00:00Z")
        ]
        let sizes: [String: Int64] = ["large": 20, "small": 5]
        var ascending = SortHistoryOrder.newestFirst
        ascending.select(.size)
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: ascending, fileSize: { sizes[$0.id] }).map(\.id), ["small", "large", "missing"])

        ascending.select(.size)
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: ascending, fileSize: { sizes[$0.id] }).map(\.id), ["large", "small", "missing"])
    }

    func testRepeatedTimestampsAndEqualValuesKeepStableNameThenInputOrdering() throws {
        let rows = [
            try item("b", "same.jpg", "2026-10-27T11:00:00Z"),
            try item("a", "same.jpeg", "2026-10-27T11:00:00Z"),
            try item("c", "same.pdf", "2026-10-27T11:00:00Z")
        ]

        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .newestFirst).map(\.id), ["a", "b", "c"])
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .oldestFirst).map(\.id), ["a", "b", "c"])
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .fileType).map(\.id), ["a", "b", "c"])
    }

    func testNameTypeSortingNormalizesCommonExtensionPairs() throws {
        let rows = [
            try item("jpeg", "portrait.JPEG", "2026-10-27T10:00:00Z"),
            try item("jpg", "portrait.jpg", "2026-10-27T10:00:00Z"),
            try item("html", "page.HTML", "2026-10-27T10:00:00Z"),
            try item("htm", "page.htm", "2026-10-27T10:00:00Z")
        ]

        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .fileType).map(\.id), ["htm", "html", "jpeg", "jpg"])
    }

    func testVisiblePresetsCoverNewestOldestAndFileTypeAlphabeticalOrders() {
        XCTAssertEqual(
            SortHistoryPreset.allCases.map(\.order),
            [
                .newestFirst,
                .oldestFirst,
                SortHistoryOrder(column: .name, ascending: true),
                SortHistoryOrder(column: .name, ascending: false),
                SortHistoryOrder(column: .size, ascending: true),
                SortHistoryOrder(column: .size, ascending: false),
                .fileType,
                SortHistoryOrder(column: .type, ascending: false)
            ]
        )
        XCTAssertEqual(
            SortHistoryPreset.allCases.map(\.titleKey),
            [
                "history.newest", "history.oldest", "history.nameAscending", "history.nameDescending",
                "history.smallestFirst", "history.largestFirst", "history.fileType", "history.fileTypeReverse"
            ]
        )
        XCTAssertEqual(Set(SortHistoryPreset.allCases.map(\.id)).count, SortHistoryPreset.allCases.count)
    }

    func testAllSortOrdersRemainSelectableAfterRefreshAndUndoRowsChange() throws {
        let rows = [
            try item("a", "report-10.pdf", "2026-10-27T10:00:00Z", event: "undone", undoable: false),
            try item("b", "report-2.jpg", "2026-10-27T10:00:00Z", event: "applied", undoable: true),
            try item("c", "archive", "2026-10-26T10:00:00Z", newName: "archive", event: "independent_committed", undoable: false)
        ]
        let originalIDs = rows.map(\.id)
        for preset in SortHistoryPreset.allCases {
            let ordered = SortHistoryOrder.ordered(rows, by: preset.order, locale: Locale(identifier: "en_US"))
            XCTAssertEqual(Set(ordered.map(\.id)), Set(originalIDs), "\(preset.id) must retain every operation")
            XCTAssertEqual(rows.map(\.id), originalIDs, "\(preset.id) must not mutate journal response order")
        }
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .newestFirst).map(\.id), ["b", "a", "c"])
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .oldestFirst).map(\.id), ["c", "b", "a"])
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: SortHistoryOrder(column: .name, ascending: true), locale: Locale(identifier: "en_US")).map(\.id), ["c", "b", "a"])
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: SortHistoryOrder(column: .name, ascending: false), locale: Locale(identifier: "en_US")).map(\.id), ["a", "b", "c"])
    }

    func testUnicodeAndVeryLongFileNamesStayIntactInHistoryPresentationModel() throws {
        let longName = String(repeating: "ОченьДлинноеИмя📄résumé混合", count: 80) + ".PDF"
        let longPath = "/synthetic/Загрузки/" + String(repeating: "папка📁/", count: 30) + longName
        let json = try JSONSerialization.data(withJSONObject: [
            "id": "unicode-long",
            "old_name": longName,
            "new_name": longName,
            "category": "Документы",
            "timestamp": "2026-10-27T10:00:00Z",
            "event": "applied",
            "undoable": true,
            "independent_version": 2,
            "file_id": "1:42",
            "current_name": longName,
            "current_location": "Документы",
            "current_path": longPath,
            "name_is_renamed": false,
            "is_categorized": true,
            "name_action_available": true,
            "location_action_available": true,
            "file_exists": true
        ])
        let row = try JSONDecoder().decode(SortHistoryItem.self, from: json)

        XCTAssertEqual(row.oldName, longName)
        XCTAssertEqual(row.newName, longName)
        XCTAssertEqual(row.currentPath, longPath)
        XCTAssertEqual(row.independentCard?.currentPath, longPath)
        XCTAssertEqual(SortHistoryFilenameLayout.maximumLines, 3)
        XCTAssertEqual(SortHistoryOrder.ordered([row], by: .newestFirst).first?.id, row.id)
        XCTAssertTrue(SortHistoryOrder.ordered([], by: .newestFirst).isEmpty)
    }

    func testLegacyHistorySupportsZeroOrMultipleRowsWithoutIndependentActions() throws {
        XCTAssertTrue(SortHistoryOrder.ordered([], by: .newestFirst).isEmpty)

        let rows = [
            try item("legacy-one", "старое имя.pdf", "2026-10-27T10:00:00Z", newName: "новое имя.pdf"),
            try item("legacy-two", "no-extension", "2026-10-27T10:00:00Z", newName: "no-extension", undoable: false)
        ]
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0.independentCard == nil })
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .fileType).map(\.id), ["legacy-one", "legacy-two"])
    }

    func testClearHistoryControlIsPresentButCannotClearTestOrEmptyHistory() {
        let live = SortHistoryToolbarState(isTestMode: false, hasEntries: true, operationInProgress: false)
        XCTAssertTrue(live.showsClearHistory)
        XCTAssertTrue(live.canClearHistory)

        let testMode = SortHistoryToolbarState(isTestMode: true, hasEntries: true, operationInProgress: false)
        XCTAssertTrue(testMode.showsClearHistory)
        XCTAssertFalse(testMode.canClearHistory)

        XCTAssertFalse(SortHistoryToolbarState(isTestMode: false, hasEntries: false, operationInProgress: false).canClearHistory)
        XCTAssertFalse(SortHistoryToolbarState(isTestMode: false, hasEntries: true, operationInProgress: true).canClearHistory)
    }

    func testTypeSortUsesCurrentNameAndLeavesExtensionlessAndLegacyNamesLast() throws {
        let rows = [
            try item("legacy", "old-no-extension", "invalid", newName: ""),
            try item("jpeg", "photo.jpeg", "2026-10-27T10:00:00Z"),
            try item("extensionless", "plain", "2026-10-27T10:00:00Z"),
            try item("pdf", "report.pdf", "2026-10-27T10:00:00Z", newName: "renamed.pdf"),
            try item("jpg", "photo.jpg", "2026-10-27T10:00:00Z")
        ]

        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .fileType).map(\.id), ["jpeg", "jpg", "pdf", "legacy", "extensionless"])
    }

    func testEqualTimestampAndEqualNamePreserveInputOrderForBothDateDirections() throws {
        let rows = [
            try item("first", "same.pdf", "2026-10-27T11:00:00Z"),
            try item("second", "same.pdf", "2026-10-27T11:00:00Z"),
            try item("third", "same.pdf", "2026-10-27T11:00:00Z")
        ]

        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .newestFirst).map(\.id), ["first", "second", "third"])
        XCTAssertEqual(SortHistoryOrder.ordered(rows, by: .oldestFirst).map(\.id), ["first", "second", "third"])
    }

    func testReorderingHistoryRowsNeverChangesJournalOperationIDsOrRowValues() throws {
        let rows = [
            try item("operation-b", "b.pdf", "2026-10-27T10:00:00Z"),
            try item("operation-a", "a.jpg", "2026-10-27T11:00:00Z")
        ]
        let originalIDs = rows.map(\.id)
        let originalNames = rows.map(\.oldName)

        let ordered = SortHistoryOrder.ordered(rows, by: .fileType)

        XCTAssertEqual(Set(ordered.map(\.id)), Set(originalIDs))
        XCTAssertEqual(rows.map(\.id), originalIDs)
        XCTAssertEqual(rows.map(\.oldName), originalNames)
        XCTAssertEqual(ordered.map(\.id), ["operation-a", "operation-b"])
    }

    func testSortOrderSurvivesUndoRedoRowsClearAndHistoryRefresh() throws {
        let original = [
            try item("old", "one.pdf", "2026-10-27T10:00:00Z"),
            try item("new", "two.pdf", "2026-10-27T11:00:00Z")
        ]
        var order = SortHistoryOrder.newestFirst
        order.select(.name)
        XCTAssertEqual(order, SortHistoryOrder(column: .name, ascending: true))
        XCTAssertEqual(SortHistoryOrder.ordered(original, by: order).map(\.id), ["old", "new"])

        // New immutable response rows model refresh/restart and undo/redo event changes.
        let refreshed = [
            try item("old", "one.pdf", "2026-10-27T10:00:00Z", event: "undone", undoable: false),
            try item("new", "two.pdf", "2026-10-27T11:00:00Z", event: "applied", undoable: true)
        ]
        XCTAssertEqual(refreshed.map(\.event), ["undone", "applied"])
        XCTAssertEqual(SortHistoryOrder.ordered(refreshed, by: order).map(\.id), ["old", "new"])
        XCTAssertEqual(order, SortHistoryOrder(column: .name, ascending: true))
        XCTAssertTrue(SortHistoryOrder.ordered([], by: order).isEmpty)
        XCTAssertEqual(order, SortHistoryOrder(column: .name, ascending: true))
    }

    func testHistoryFileSizeUsesOnlyDirectRegularFilesAndRejectsSymlinks() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "history-size")
        let downloads = fixture.appendingPathComponent("Downloads", isDirectory: true)
        let documents = downloads.appendingPathComponent("Документы", isDirectory: true)
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        let regular = documents.appendingPathComponent("renamed.pdf")
        try Data([1, 2, 3, 4]).write(to: regular)
        let link = documents.appendingPathComponent("linked.pdf")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: regular)

        let regularItem = try item("regular", "original.pdf", "2026-10-27T10:00:00Z")
        XCTAssertEqual(SortHistoryFileMetadata.sizeBytes(for: regularItem, root: downloads, managedCategories: ["Документы"]), 4)
        try FileManager.default.removeItem(at: regular)

        let linkItem = try item("link", "linked.pdf", "2026-10-27T10:00:00Z")
        XCTAssertNil(SortHistoryFileMetadata.sizeBytes(for: linkItem, root: downloads, managedCategories: ["Документы"]))
    }

    func testHistoryReportsLogicalAppBundleBytesWithoutFollowingSymlinks() throws {
        let fixture = try TestFixtureSupport.makeDirectory(for: self, prefix: "history-app-size")
        let downloads = fixture.appendingPathComponent("Downloads", isDirectory: true)
        let programs = downloads.appendingPathComponent("Программы", isDirectory: true)
        let app = programs.appendingPathComponent("Synthetic.app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let macOS = contents.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundlePackageType": "APPL", "CFBundleExecutable": "Fixture"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: contents.appendingPathComponent("Info.plist"))
        let executable = macOS.appendingPathComponent("Fixture")
        try Data(repeating: 1, count: 5).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data(repeating: 2, count: 11).write(to: contents.appendingPathComponent("payload"))
        let payloadLink = contents.appendingPathComponent("payload-link")
        let linkResult = "payload".withCString { target in payloadLink.path.withCString { symlink(target, $0) } }
        XCTAssertEqual(linkResult, 0)

        let json = #"{"id":"app","old_name":"Synthetic.app","new_name":"Synthetic.app","category":"Программы","timestamp":"2026-10-27T10:00:00Z","event":"applied","undoable":true,"file_kind":"app_bundle"}"#
        let row = try JSONDecoder().decode(SortHistoryItem.self, from: Data(json.utf8))
        XCTAssertEqual(row.fileKind, "app_bundle")
        XCTAssertEqual(SortHistoryFileMetadata.sizeBytes(for: row, root: downloads, managedCategories: ["Программы"]), Int64(plist.count + 16))
    }
}
