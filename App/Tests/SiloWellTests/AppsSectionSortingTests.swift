import Foundation
import XCTest
@testable import SiloWellApp

final class AppsSectionSortingTests: XCTestCase {
    private func item(_ name: String, path: String? = nil, kind: AppsInventoryKind = .macOSApplication,
                      version: String = "1", manager: String? = nil) -> AppsInventoryItem {
        AppsInventoryItem(path: path ?? "/Applications/\(name).app", bundleIdentifier: "test.\(name)",
                          displayName: name, version: version, sourcePath: "/Applications",
                          kind: kind, managerIdentifier: manager)
    }

    func testNameSortDirectionsAndStableTieBreak() {
        let items = [item("zeta"), item("Alpha"), item("alpha", path: "/Applications/alpha-copy.app")]
        let ascending = AppsSectionSorting.sorted(items, state: AppsSectionSortState(), metadata: [:])
        XCTAssertEqual(ascending.map(\.displayName), ["alpha", "Alpha", "zeta"])

        var descending = AppsSectionSortState()
        descending.direction = .descending
        XCTAssertEqual(AppsSectionSorting.sorted(items, state: descending, metadata: [:]).map(\.displayName),
                       ["zeta", "Alpha", "alpha"])
    }

    func testDateAndSizeSortKeepUnknownValuesLastInBothDirections() {
        let large = item("Large")
        let small = item("Small")
        let unknown = item("Unknown")
        let metadata = [
            large.id: AppsSortMetadata(addedDate: Date(timeIntervalSince1970: 300), sizeBytes: 900),
            small.id: AppsSortMetadata(addedDate: Date(timeIntervalSince1970: 100), sizeBytes: 100)
        ]

        for direction in [AppsSectionSortDirection.ascending, .descending] {
            let dateState = AppsSectionSortState(key: .addedDate, direction: direction)
            let sizeState = AppsSectionSortState(key: .size, direction: direction)
            XCTAssertEqual(AppsSectionSorting.sorted([unknown, large, small], state: dateState, metadata: metadata).last?.id,
                           unknown.id)
            XCTAssertEqual(AppsSectionSorting.sorted([unknown, large, small], state: sizeState, metadata: metadata).last?.id,
                           unknown.id)
        }
        XCTAssertEqual(AppsSectionSorting.sorted([large, small],
            state: AppsSectionSortState(key: .addedDate, direction: .descending), metadata: metadata).map(\.id),
                       [large.id, small.id])
        XCTAssertEqual(AppsSectionSorting.sorted([large, small],
            state: AppsSectionSortState(key: .size, direction: .ascending), metadata: metadata).map(\.id),
                       [small.id, large.id])
    }

    func testSectionSortStatesAreIndependentAndSelectReasonableDefaults() {
        var applications = AppsSectionSortState()
        var formulae = AppsSectionSortState()
        var casks = AppsSectionSortState()

        formulae.select(.size)
        applications.select(.addedDate)
        XCTAssertEqual(applications, AppsSectionSortState(key: .addedDate, direction: .descending))
        XCTAssertEqual(formulae, AppsSectionSortState(key: .size, direction: .descending))
        XCTAssertEqual(casks, AppsSectionSortState())
        casks.toggleDirection()
        XCTAssertEqual(casks.direction, .descending)
        XCTAssertEqual(formulae.direction, .descending)
    }

    func testMetadataScannerUsesOnlySyntheticSandboxAndSkipsSymbolicLinks() throws {
        let sandbox = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-sort-metadata")
        let root = sandbox.appendingPathComponent("Fixtures", isDirectory: true)
        let appURL = root.appendingPathComponent("Fixture.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL.appendingPathComponent("Contents", isDirectory: true),
                                                withIntermediateDirectories: true)
        try Data("0123456789".utf8).write(to: appURL.appendingPathComponent("Contents/data"))
        let target = sandbox.appendingPathComponent("outside-target")
        try Data(repeating: 0, count: 4096).write(to: target)
        try FileManager.default.createSymbolicLink(at: appURL.appendingPathComponent("Contents/linked"), withDestinationURL: target)

        let item = item("Fixture", path: appURL.path)
        let roots = AppsSortMetadataScanner.Roots(applicationRoots: [root], cellarRoot: nil, caskroomRoot: nil,
                                                   sandboxRoot: sandbox, isTestMode: true)
        let result = AppsSortMetadataScanner.scan(items: [item], roots: roots)
        XCTAssertEqual(result[item.id]?.sizeBytes, 10)
        XCTAssertEqual(AppsSortMetadataScanner.roots(isTestMode: true, sandboxRoot: sandbox,
                                                     applicationRoots: [URL(fileURLWithPath: "/Applications")])
            .applicationRoots.first?.path, sandbox.appendingPathComponent("AppsInventoryReview/Fixtures").path)
    }

    func testFormulaAndStandaloneCaskMetadataComeOnlyFromSandboxInstallRoots() throws {
        let sandbox = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-package-sort-metadata")
        let cellar = sandbox.appendingPathComponent("Homebrew/Cellar", isDirectory: true)
        let formulaRoot = cellar.appendingPathComponent("alpha/1.2", isDirectory: true)
        let caskroom = sandbox.appendingPathComponent("Homebrew/Caskroom", isDirectory: true)
        let caskRoot = caskroom.appendingPathComponent("font-token/4.0", isDirectory: true)
        try FileManager.default.createDirectory(at: formulaRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: caskRoot, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 21).write(to: formulaRoot.appendingPathComponent("lib"))
        try Data(repeating: 2, count: 37).write(to: caskRoot.appendingPathComponent("font"))

        let formula = item("alpha", kind: .homebrewFormula, version: "1.2", manager: "homebrew/core/alpha")
        let cask = item("Font", path: "package://homebrew:cask:font-token", kind: .homebrewCask,
                        version: "4.0", manager: "homebrew:cask:font-token")
        let roots = AppsSortMetadataScanner.Roots(applicationRoots: [],
                                                   cellarRoot: cellar, caskroomRoot: caskroom,
                                                   sandboxRoot: sandbox, isTestMode: true)
        let result = AppsSortMetadataScanner.scan(items: [formula, cask], roots: roots)
        XCTAssertEqual(result[formula.id]?.sizeBytes, 21)
        XCTAssertEqual(result[cask.id]?.sizeBytes, 37)
    }

    func testCancelledMetadataScanReturnsWithoutReadingRemainingItems() {
        let items = (0..<20).map { item("App\($0)") }
        let roots = AppsSortMetadataScanner.Roots(applicationRoots: [], cellarRoot: nil, caskroomRoot: nil,
                                                   sandboxRoot: nil, isTestMode: false)
        let result = AppsSortMetadataScanner.scan(items: items, roots: roots, isCancelled: { true })
        XCTAssertTrue(result.isEmpty)
    }
}
