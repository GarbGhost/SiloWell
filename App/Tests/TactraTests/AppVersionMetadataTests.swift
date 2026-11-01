import XCTest
@testable import SiloWellApp

final class AppVersionMetadataTests: XCTestCase {
    func testReadsVersionAndBuildFromBundleMetadata() {
        XCTAssertEqual(
            AppVersionMetadata.displayText(from: ["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "58"]),
            "v1.2.3 · build 58"
        )
    }

    func testMissingOrEmptyMetadataHidesVersionWithoutAnError() {
        XCTAssertNil(AppVersionMetadata.displayText(from: [:]))
        XCTAssertNil(AppVersionMetadata.displayText(from: ["CFBundleShortVersionString": "1.2.3"]))
        XCTAssertNil(AppVersionMetadata.displayText(from: ["CFBundleShortVersionString": " ", "CFBundleVersion": "58"]))
    }
}
