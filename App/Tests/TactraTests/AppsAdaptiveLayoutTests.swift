import XCTest
@testable import SiloWellApp

final class AppsAdaptiveLayoutTests: XCTestCase {
    func testApplicationGridAdaptsFromNarrowWindowToSixWideColumns() {
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 240), 1)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 420), 2)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 700), 3)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 1_000), 5)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 1_400), 6)
        XCTAssertEqual(AppsApplicationGridPolicy.columns(forContentWidth: 1_400).count, 6)
        XCTAssertEqual(AppsApplicationGridPolicy.minimumCellWidth, 174)
        XCTAssertEqual(AppsApplicationGridPolicy.maximumColumns, 6)
        XCTAssertEqual(AppsAdaptiveGridPolicy.columns(forContentWidth: 800).count, 2,
                       "The existing comparison layout stays at two columns.")
    }

    func testFormulaAndCaskGridsUseTheMainContentWidth() {
        XCTAssertEqual(AppsFormulaGridPolicy.columnCount(forContentWidth: 700), 3)
        XCTAssertEqual(AppsCaskGridPolicy.columnCount(forContentWidth: 700), 3)
        XCTAssertEqual(AppsFormulaGridPolicy.columnCount(forContentWidth: 1_000), 5)
        XCTAssertEqual(AppsCaskGridPolicy.columnCount(forContentWidth: 1_000), 4)
        XCTAssertEqual(AppsFormulaGridPolicy.columnCount(forContentWidth: 1_400), 6)
        XCTAssertEqual(AppsCaskGridPolicy.columnCount(forContentWidth: 1_400), 4)
        XCTAssertEqual(AppsCaskGridPolicy.maximumColumns, 4)
        XCTAssertEqual(AppsCaskGridPolicy.minimumCellWidth, 200)
        XCTAssertEqual(AppsFormulaGridPolicy.columnCount(forContentWidth: 240), 1)
        XCTAssertEqual(AppsCaskGridPolicy.columnCount(forContentWidth: 240), 1)
        XCTAssertEqual(AppsFormulaGridPolicy.columnCount(forContentWidth: 420), 2)
        XCTAssertEqual(AppsCaskGridPolicy.columnCount(forContentWidth: 420), 2)
        XCTAssertEqual(AppsLibraryPreviewPolicy.previewLimit, 12)
    }
}
