import XCTest
@testable import TactraApp

final class DownloadsPresentationTests: XCTestCase {
    func testFileSystemEventCounterDoesNotPublishToEntireDownloadsScreen() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/TactraApp/Features/Downloads/DownloadsView.swift")
        let text = try String(contentsOf: source, encoding: .utf8)

        XCTAssertTrue(text.contains("private(set) var events = 0"))
        XCTAssertFalse(text.contains("@Published private(set) var events = 0"))
        XCTAssertTrue(text.contains("SortHistoryFileMetadata.sizeBytes(\n                        for: entry"),
                      "File sizes are collected during history refresh, on its utility queue.")
        let fileSizeFormatter = try XCTUnwrap(text.range(of: "private func historyFileSize"))
        let nextHelper = try XCTUnwrap(text.range(of: "private func sortedHistoryEntries", range: fileSizeFormatter.upperBound..<text.endIndex))
        XCTAssertFalse(text[fileSizeFormatter.lowerBound..<nextHelper.lowerBound].contains("SortHistoryFileMetadata"),
                       "Visible row formatting must not read file metadata synchronously.")
    }

    func testPrimarySectionsHaveTheSameRequiredOrderInBothModes() {
        XCTAssertEqual(
            DownloadsPrimarySection.allCases,
            [.automation, .categories, .duplicates, .history]
        )
        XCTAssertEqual(
            DownloadsPrimarySection.historyContent(isTestMode: false),
            .sortHistory
        )
        XCTAssertEqual(
            DownloadsPrimarySection.historyContent(isTestMode: true),
            .independentUndoRedo
        )
        XCTAssertEqual(DownloadsPrimarySection.sortHistorySource(isTestMode: false), .live)
        XCTAssertEqual(DownloadsPrimarySection.sortHistorySource(isTestMode: true), .sandbox)
    }

    func testDuplicateAndSortHistorySectionsStartCollapsedAndToggleIndependently() {
        var state = DownloadsDisclosureState()
        XCTAssertFalse(state.duplicatesExpanded)
        XCTAssertFalse(state.sortHistoryExpanded)

        state.toggleDuplicates()
        XCTAssertTrue(state.duplicatesExpanded)
        XCTAssertFalse(state.sortHistoryExpanded)

        state.toggleSortHistory()
        XCTAssertTrue(state.duplicatesExpanded)
        XCTAssertTrue(state.sortHistoryExpanded)

        state.toggleDuplicates()
        state.toggleSortHistory()
        XCTAssertFalse(state.duplicatesExpanded)
        XCTAssertFalse(state.sortHistoryExpanded)

        let relaunchedViewState = DownloadsDisclosureState()
        XCTAssertFalse(relaunchedViewState.sortHistoryExpanded)
    }

    func testCategoryCardsUseOnlyTheManagedCategoryResource() {
        XCTAssertEqual(
            Set(DownloadsCategory.managed.map(\.name)),
            DuplicateFileScanner.managedCategoryNames
        )
        XCTAssertEqual(DownloadsCategory.managed.count, DuplicateFileScanner.managedCategoryNames.count)
    }

    func testLiveSortAnimationRequiresAConfirmedManagedMove() {
        let categories = DownloadsCategory.managed

        let move = DownloadsPresentation.confirmedMove(
            from: "Перемещено: yearly-report.pdf → Документы/yearly-report.pdf",
            categories: categories
        )
        XCTAssertEqual(move?.category, "Документы")
        XCTAssertEqual(move?.symbol, "doc.richtext")

        XCTAssertNil(DownloadsPresentation.confirmedMove(
            from: "Ошибка сортировки: Перемещено: yearly-report.pdf → Документы/yearly-report.pdf",
            categories: categories
        ))
        XCTAssertNil(DownloadsPresentation.confirmedMove(
            from: "Предпросмотр: yearly-report.pdf → Документы/yearly-report.pdf",
            categories: categories
        ))
        XCTAssertNil(DownloadsPresentation.confirmedMove(
            from: "Перемещено: yearly-report.pdf → Неизвестная/yearly-report.pdf",
            categories: categories
        ))
    }
}
