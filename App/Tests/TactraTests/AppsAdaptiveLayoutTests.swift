import XCTest
@testable import TactraApp

final class AppsAdaptiveLayoutTests: XCTestCase {
    func testApplicationGridAdaptsFromNarrowWindowToEightWideColumns() {
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 240), 1)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 420), 2)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 700), 4)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 1_000), 6)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 1_400), 8)
        XCTAssertEqual(AppsApplicationGridPolicy.columns(forContentWidth: 1_400).count, 8)
        XCTAssertEqual(AppsApplicationGridPolicy.minimumCellWidth, 140)
        XCTAssertEqual(AppsApplicationGridPolicy.maximumColumns, 8)
        XCTAssertEqual(AppsAdaptiveGridPolicy.columns(forContentWidth: 800).count, 2,
                       "The existing comparison layout stays at two columns.")
    }

    func testFormulaAndCaskGridsUseTheMainContentWidth() {
        for policyCount in [AppsFormulaGridPolicy.columnCount(forContentWidth: 700),
                            AppsCaskGridPolicy.columnCount(forContentWidth: 700)] {
            XCTAssertEqual(policyCount, 2)
        }
        XCTAssertEqual(AppsFormulaGridPolicy.columnCount(forContentWidth: 1_000), 3)
        XCTAssertEqual(AppsCaskGridPolicy.columnCount(forContentWidth: 1_000), 3)
        XCTAssertEqual(AppsFormulaGridPolicy.columnCount(forContentWidth: 1_400), 3)
        XCTAssertEqual(AppsCaskGridPolicy.columnCount(forContentWidth: 1_400), 3)
        XCTAssertEqual(AppsFormulaGridPolicy.columnCount(forContentWidth: 420), 1)
        XCTAssertEqual(AppsCaskGridPolicy.columnCount(forContentWidth: 420), 1)
    }
}
