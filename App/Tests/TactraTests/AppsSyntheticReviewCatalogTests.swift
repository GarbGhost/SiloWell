import Foundation
import XCTest
@testable import SiloWellApp

final class AppsSyntheticReviewCatalogTests: XCTestCase {
    func testSyntheticCatalogHasExpectedKindsCountsStrataAndOnlySyntheticPaths() {
        let items = AppsSyntheticReviewCatalog.items
        XCTAssertEqual(items.filter { $0.kind == .macOSApplication }.count, 28)
        XCTAssertEqual(items.filter { $0.kind == .homebrewFormula }.count, 24)
        XCTAssertEqual(items.filter { $0.kind == .homebrewCask }.count, 7)
        XCTAssertEqual(items.filter { $0.kind == .npmGlobal }.count, 0)
        XCTAssertTrue(items.allSatisfy { $0.path.hasPrefix("synthetic://") })
        XCTAssertTrue(items.allSatisfy { $0.sourcePath == "Тестовый каталог" })
        XCTAssertEqual(items.filter { $0.bundleIdentifier == "dev.strata.app" }.map(\.version).sorted(),
                       ["0.1.0", "0.7.5"])

        let casks = AppsLibraryPresentation.casks(in: items, query: "", filter: .all, sort: .name)
        XCTAssertEqual(casks.count, 7)
        XCTAssertEqual(AppsLibraryPresentation.casks(in: items, query: "", filter: .linked, sort: .name).count, 5)
        XCTAssertEqual(AppsLibraryPresentation.casks(in: items, query: "", filter: .standalone, sort: .name).count, 2)
        XCTAssertEqual(AppsCaskInventoryCounts.count(items).linkedToApplications, 5)
        XCTAssertEqual(AppsCaskInventoryCounts.count(items).listedSeparately, 2)
    }

    func testSyntheticCatalogSearchAndIndependentSortMetadataCoverEverySection() throws {
        let items = AppsSyntheticReviewCatalog.items
        let metadata = AppsSyntheticReviewCatalog.metadata
        XCTAssertEqual(metadata.count, 59)
        XCTAssertLessThan(metadata.count, items.count + 1)
        XCTAssertEqual(AppsLibraryPresentation.sortedApplications(
            in: items, query: "dev.strata.app", filter: .all,
            state: AppsSectionSortState(), metadata: metadata
        ).count, 2)
        XCTAssertEqual(AppsLibraryPresentation.sortedFormulae(
            in: items, query: "sqlite-garden",
            state: AppsSectionSortState(), metadata: metadata
        ).map(\.displayName), ["sqlite-garden"])
        XCTAssertEqual(AppsLibraryPresentation.sortedCasks(
            in: items, query: "font", filter: .standalone,
            state: AppsSectionSortState(), metadata: metadata
        ).count, 2)

        let appItems = items.filter { $0.kind == .macOSApplication }
        let known = appItems.filter { metadata[$0.id]?.sizeBytes != nil }
        let sorted = AppsSectionSorting.sorted(
            appItems,
            state: AppsSectionSortState(key: .size, direction: .descending),
            metadata: metadata
        )
        let firstUnknown = try XCTUnwrap(sorted.firstIndex { metadata[$0.id]?.sizeBytes == nil })
        XCTAssertTrue(sorted[firstUnknown...].allSatisfy { metadata[$0.id]?.sizeBytes == nil })
        XCTAssertEqual(Set(sorted.map(\.id)), Set(appItems.map(\.id)))
        XCTAssertGreaterThan(known.count, 0)
    }

    @MainActor
    func testSyntheticAppsInventoryRefreshNeverCallsInjectedDiscoveryScanner() async throws {
        let sandbox = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-synthetic-model")
        let forbiddenScannerResult = AppsInventoryResult(items: [
            AppsInventoryItem(path: "/Applications/ForbiddenRealApp.app", bundleIdentifier: "real.app",
                              displayName: "Must Never Appear", version: "9", sourcePath: "/Applications")
        ], issues: [])
        let model = AppsInventoryModel(isTestMode: true, sandboxRoot: sandbox, appsSyntheticReview: true) { _, _, _ in
            forbiddenScannerResult
        }
        XCTAssertEqual(model.items.count, 59)
        XCTAssertFalse(model.items.contains { $0.displayName == "Must Never Appear" })
        model.refresh(locale: Locale(identifier: "en"))
        for _ in 0..<50 {
            if model.hasLoaded && !model.isLoading { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(model.items.count, 59)
        XCTAssertFalse(model.items.contains { $0.displayName == "Must Never Appear" })
    }

    func testSyntheticExportContainsOnlySyntheticRecordsAndNoRealInstallPaths() throws {
        let sandbox = try TestFixtureSupport.makeDirectory(for: self, prefix: "apps-synthetic-export")
        let output = sandbox.appendingPathComponent("synthetic-backup.zip")
        try AppsBackupArchiveCodec.write(items: AppsSyntheticReviewCatalog.items,
                                         date: Date(timeIntervalSince1970: 1_735_689_600),
                                         to: output)
        let manifest = try AppsBackupArchiveCodec.manifest(items: AppsSyntheticReviewCatalog.items,
                                                            date: Date(timeIntervalSince1970: 1_735_689_600))
        let json = String(decoding: try AppsBackupArchiveCodec.encodeManifest(manifest), as: UTF8.self)
        XCTAssertEqual(manifest.applications.count, 28)
        XCTAssertEqual(manifest.formulae.count, 24)
        XCTAssertEqual(manifest.casks.count, 7)
        XCTAssertEqual(manifest.applications.filter { $0.bundleIdentifier == "dev.strata.app" }.count, 2)
        XCTAssertFalse(json.contains("/Applications/"))
        XCTAssertFalse(json.contains("/System/Applications"))
        XCTAssertFalse(json.contains("homebrew/core/git"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertGreaterThanOrEqual(try AppsBackupFileStore(isTestMode: true, sandboxRoot: sandbox)
            .readBackup(from: output).applications.count, 59)
    }
}
