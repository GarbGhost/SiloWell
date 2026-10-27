import AppKit
import XCTest
@testable import TactraApp

final class TactraBrandingTests: XCTestCase {
    func testApprovedAppIconIsAvailableToCompactMenuAndStatusItem() throws {
        let bundledIcon = try XCTUnwrap(TactraBranding.iconURL())
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundledIcon.path))

        let menuImage = try XCTUnwrap(TactraBranding.image(size: NSSize(width: 42, height: 42)))
        XCTAssertEqual(menuImage.size, NSSize(width: 42, height: 42))
        XCTAssertFalse(menuImage.isTemplate)

        let statusImage = try XCTUnwrap(TactraBranding.statusItemImage())
        XCTAssertEqual(statusImage.size, TactraBranding.menuBarIconSize)
        XCTAssertFalse(statusImage.isTemplate)
    }
}
