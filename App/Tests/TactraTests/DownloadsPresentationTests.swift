import XCTest
@testable import TactraApp

final class DownloadsPresentationTests: XCTestCase {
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
