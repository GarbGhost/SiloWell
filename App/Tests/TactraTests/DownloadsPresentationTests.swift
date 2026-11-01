import XCTest
@testable import SiloWellApp

final class DownloadsPresentationTests: XCTestCase {
    func testFileSystemEventCounterDoesNotPublishToEntireDownloadsScreen() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/SiloWellApp/Features/Downloads/DownloadsView.swift")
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

    func testCategoryHoverStateIsIsolatedFromDownloadsScreenAndHasPerformanceSignposts() throws {
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Sources/SiloWellApp/Features/Downloads/DownloadsView.swift")
        let text = try String(contentsOf: source, encoding: .utf8)
        let screen = try XCTUnwrap(text.range(of: "struct DownloadsView: View"))
        let card = try XCTUnwrap(text.range(of: "private struct DownloadsCategoryCard: View"))
        let screenSource = String(text[screen.lowerBound..<card.lowerBound])
        let cardEnd = try XCTUnwrap(text.range(of: "private struct DownloadsCategoryCardButtonStyle", range: card.upperBound..<text.endIndex))
        let cardSource = String(text[card.lowerBound..<cardEnd.lowerBound])

        XCTAssertFalse(screenSource.contains("hoveredCategory"),
                       "Pointer movement over category tiles must not invalidate the full Downloads screen.")
        XCTAssertTrue(cardSource.contains("@State private var isHovered = false"))
        XCTAssertTrue(cardSource.contains(".onHover { hovering in"))
        XCTAssertTrue(text.contains("name: \"Downloads body\""),
                      "Instruments should expose Downloads body recomputation intervals.")
        XCTAssertTrue(text.contains("name: \"Category hover\""),
                      "Instruments should expose category hover activity while scrolling.")
        XCTAssertTrue(cardSource.contains(".animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isHovered)"),
                      "The existing hover animation must remain intact.")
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
