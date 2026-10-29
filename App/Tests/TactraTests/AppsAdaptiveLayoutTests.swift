import XCTest
@testable import TactraApp

final class AppsAdaptiveLayoutTests: XCTestCase {
    func testApplicationGridUsesTwoColumnsOnlyWhenDetailWidthCanFitThem() {
        XCTAssertEqual(AppsAdaptiveGridPolicy.columns(forContentWidth: 420).count, 1)
        XCTAssertEqual(AppsAdaptiveGridPolicy.columns(forContentWidth: 579).count, 1)
        XCTAssertEqual(AppsAdaptiveGridPolicy.columns(forContentWidth: 580).count, 2)
        XCTAssertEqual(AppsAdaptiveGridPolicy.columns(forContentWidth: 820).count, 2)
    }
}
