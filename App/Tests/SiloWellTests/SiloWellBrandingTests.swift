import AppKit
import XCTest
@testable import SiloWellApp

final class SiloWellBrandingTests: XCTestCase {
    func testApprovedAppIconIsAvailableToCompactMenuAndStatusItem() throws {
        let bundledIcon = try XCTUnwrap(SiloWellBranding.iconURL())
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundledIcon.path))

        let menuImage = try XCTUnwrap(SiloWellBranding.image(size: NSSize(width: 42, height: 42)))
        XCTAssertEqual(menuImage.size, NSSize(width: 42, height: 42))
        XCTAssertFalse(menuImage.isTemplate)

        let statusImage = try XCTUnwrap(SiloWellBranding.statusItemImage())
        XCTAssertEqual(statusImage.size, SiloWellBranding.menuBarIconSize)
        XCTAssertFalse(statusImage.isTemplate)
    }
}
