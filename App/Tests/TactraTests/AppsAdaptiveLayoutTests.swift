import XCTest
@testable import TactraApp

final class AppsAdaptiveLayoutTests: XCTestCase {
    func testApplicationGridAdaptsFromNarrowWindowToFourThroughSixWideColumns() {
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 240), 1)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 420), 2)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 600), 4)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 760), 5)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 920), 6)
        XCTAssertEqual(AppsApplicationGridPolicy.columnCount(forContentWidth: 1_400), 6)
        XCTAssertEqual(AppsApplicationGridPolicy.columns(forContentWidth: 760).count, 5)
        XCTAssertEqual(AppsAdaptiveGridPolicy.columns(forContentWidth: 800).count, 2,
                       "The existing comparison layout stays at two columns.")
    }
}
