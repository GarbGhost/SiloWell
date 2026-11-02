import Foundation
import XCTest
@testable import SiloWellApp

final class UserDefaultsMigrationTests: XCTestCase {
    func testMigrateCopiesKnownValuesWithoutChangingTypesOrRemovingSource() {
        let source = InMemoryMigrationStore([
            "tactra.appearance.palette": "teal",
            "tactra.appearance.mode": "dark",
            "tactra.appearance.menuBackground": "graphite",
            "tactra.appearance.menuMaterial": "frostedGraphite",
            "tactra.appearance.menuTransparency": 42.5,
            "tactra.interfaceLanguage": "russian",
            "tactra.sandbox.restoredFileIdentifiers": ["file-id-1", "file-id-2"]
        ])
        let destination = InMemoryMigrationStore()

        let report = UserDefaultsMigration().migrate(from: source, to: destination)

        XCTAssertEqual(report.copied.map(\.source), UserDefaultsMigration.mappings.map(\.source))
        XCTAssertTrue(report.destinationAlreadyPresent.isEmpty)
        XCTAssertTrue(report.sourceMissing.isEmpty)
        XCTAssertTrue(report.sourceInvalid.isEmpty)
        XCTAssertTrue(report.destinationInvalid.isEmpty)
        XCTAssertEqual(report.restoredFileIdentifiers, .trusted(["file-id-1", "file-id-2"]))
        XCTAssertEqual(destination.object(forKey: "silowell.appearance.palette") as? String, "teal")
        XCTAssertEqual(destination.object(forKey: "silowell.appearance.mode") as? String, "dark")
        XCTAssertEqual(destination.object(forKey: "silowell.appearance.menuBackground") as? String, "graphite")
        XCTAssertEqual(destination.object(forKey: "silowell.appearance.menuMaterial") as? String, "frostedGraphite")
        XCTAssertEqual(destination.object(forKey: "silowell.appearance.menuTransparency") as? Double, 42.5)
        XCTAssertEqual(destination.object(forKey: "silowell.interfaceLanguage") as? String, "russian")
        XCTAssertEqual(
            destination.object(forKey: "silowell.sandbox.restoredFileIdentifiers") as? [String],
            ["file-id-1", "file-id-2"]
        )
        XCTAssertEqual(source.object(forKey: "tactra.appearance.palette") as? String, "teal")
        XCTAssertEqual(
            source.object(forKey: "tactra.sandbox.restoredFileIdentifiers") as? [String],
            ["file-id-1", "file-id-2"]
        )
        XCTAssertTrue(destination.object(forKey: "silowell.appearance.menuTransparency") is Double)
    }

    func testRepeatedMigrationIsIdempotentAndDoesNotWriteExistingDestinationAgain() {
        let source = InMemoryMigrationStore(["tactra.interfaceLanguage": "english"])
        let destination = InMemoryMigrationStore()
        let migration = UserDefaultsMigration()

        let first = migration.migrate(from: source, to: destination)
        let writesAfterFirst = destination.writeCount
        let second = migration.migrate(from: source, to: destination)

        XCTAssertEqual(first.copied.map(\.source), ["tactra.interfaceLanguage"])
        XCTAssertEqual(writesAfterFirst, 1)
        XCTAssertTrue(second.copied.isEmpty)
        XCTAssertEqual(second.destinationAlreadyPresent.map(\.source), ["tactra.interfaceLanguage"])
        XCTAssertEqual(destination.writeCount, writesAfterFirst)
    }

    func testExistingDestinationValueIsNeverOverwritten() {
        let source = InMemoryMigrationStore(["tactra.appearance.palette": "teal"])
        let destination = InMemoryMigrationStore(["silowell.appearance.palette": "violet"])

        let report = UserDefaultsMigration().migrate(from: source, to: destination)

        XCTAssertEqual(report.destinationAlreadyPresent.map(\.source), ["tactra.appearance.palette"])
        XCTAssertEqual(destination.object(forKey: "silowell.appearance.palette") as? String, "violet")
        XCTAssertEqual(destination.writeCount, 0)
        XCTAssertEqual(source.object(forKey: "tactra.appearance.palette") as? String, "teal")
    }

    func testMigrationSupportsRenamingKeysWithinTheSameDefaultsDomain() {
        let store = InMemoryMigrationStore(["tactra.interfaceLanguage": "english"])

        let report = UserDefaultsMigration().migrate(from: store, to: store)

        XCTAssertEqual(report.copied.map(\.source), ["tactra.interfaceLanguage"])
        XCTAssertEqual(store.object(forKey: "tactra.interfaceLanguage") as? String, "english")
        XCTAssertEqual(store.object(forKey: "silowell.interfaceLanguage") as? String, "english")
    }

    func testMissingAndMalformedSourceValuesAreSkipped() {
        let source = InMemoryMigrationStore([
            "tactra.appearance.palette": 7,
            "tactra.appearance.mode": "sepia",
            "tactra.appearance.menuTransparency": true,
            "tactra.interfaceLanguage": "english",
            "tactra.sandbox.restoredFileIdentifiers": ["valid", 9]
        ])
        let destination = InMemoryMigrationStore()

        let report = UserDefaultsMigration().migrate(from: source, to: destination)

        XCTAssertEqual(report.sourceInvalid.map(\.source), [
            "tactra.appearance.palette",
            "tactra.appearance.mode",
            "tactra.appearance.menuTransparency"
        ])
        XCTAssertEqual(report.sourceMissing.map(\.source), [
            "tactra.appearance.menuBackground",
            "tactra.appearance.menuMaterial"
        ])
        XCTAssertEqual(report.copied.map(\.source), ["tactra.interfaceLanguage"])
        XCTAssertNil(destination.object(forKey: "silowell.appearance.palette"))
        XCTAssertNil(destination.object(forKey: "silowell.appearance.mode"))
        XCTAssertNil(destination.object(forKey: "silowell.appearance.menuTransparency"))
        XCTAssertNil(destination.object(forKey: "silowell.sandbox.restoredFileIdentifiers"))
        XCTAssertEqual(report.restoredFileIdentifiers, .unsafe(.malformedLegacyValue))
    }

    func testTestOnlyPreferencesAndUnknownKeysAreNotMigrated() {
        let source = InMemoryMigrationStore([
            "tactra.sandbox.automaticSorting": true,
            "tactra.sandbox.fixturePath": "/synthetic/fixture",
            "tactra.downloads.history": "synthetic journal marker"
        ])
        let destination = InMemoryMigrationStore()

        let report = UserDefaultsMigration().migrate(from: source, to: destination)

        XCTAssertTrue(report.copied.isEmpty)
        XCTAssertEqual(report.sourceMissing.count, UserDefaultsMigration.mappings.count)
        XCTAssertNil(destination.object(forKey: "silowell.sandbox.automaticSorting"))
        XCTAssertNil(destination.object(forKey: "silowell.sandbox.fixturePath"))
        XCTAssertNil(destination.object(forKey: "silowell.downloads.history"))
        XCTAssertEqual(source.object(forKey: "tactra.sandbox.automaticSorting") as? Bool, true)
    }

    func testRestoredFileGuardMovesButJournalAndUndoDataRemainUnchanged() {
        let journalMarker = Data(#"{"event":"applied","id":"synthetic-undo"}"#.utf8)
        let source = InMemoryMigrationStore([
            "tactra.sandbox.restoredFileIdentifiers": ["synthetic-file-id"],
            "synthetic.downloads.journal": journalMarker
        ])
        let destination = InMemoryMigrationStore()

        let report = UserDefaultsMigration().migrate(from: source, to: destination)

        XCTAssertTrue(report.copied.contains { $0.source == "tactra.sandbox.restoredFileIdentifiers" })
        XCTAssertEqual(
            destination.object(forKey: "silowell.sandbox.restoredFileIdentifiers") as? [String],
            ["synthetic-file-id"]
        )
        XCTAssertEqual(source.object(forKey: "synthetic.downloads.journal") as? Data, journalMarker)
        XCTAssertEqual(source.object(forKey: "tactra.sandbox.restoredFileIdentifiers") as? [String], ["synthetic-file-id"])
        XCTAssertNil(destination.object(forKey: "synthetic.downloads.journal"))
    }

    @MainActor
    func testBootstrapRunsBeforeSettingsReadMigratedValues() {
        let source = InMemoryMigrationStore([
            "tactra.appearance.palette": "iris",
            "tactra.appearance.mode": "dark",
            "tactra.appearance.menuBackground": "deepColor",
            "tactra.appearance.menuMaterial": "crystalGlass",
            "tactra.appearance.menuTransparency": 57.0,
            "tactra.interfaceLanguage": "russian",
            "tactra.sandbox.restoredFileIdentifiers": ["synthetic-restored-id"],
            "tactra.sandbox.automaticSorting": true
        ])
        let destination = InMemoryMigrationStore()

        let outcome = UserDefaultsMigrationBootstrap.prepare(
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier,
            isIsolatedTest: false,
            openLegacyDomain: { source },
            openDestination: { destination }
        )

        XCTAssertEqual(outcome.status, .migrated(keys: UserDefaultsMigration.mappings.map(\.source)))
        XCTAssertTrue(outcome.allowsLiveAutomaticSorting)
        let appearance = AppearanceSettings(
            isIsolatedTest: false,
            preferences: destination,
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier
        )
        let language = LanguageSettings(
            isIsolatedTest: false,
            preferences: destination,
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier
        )
        _ = SandboxWatcher(
            downloadsDirectory: URL(fileURLWithPath: "/synthetic/Downloads"),
            sorterScript: URL(fileURLWithPath: "/synthetic/Engine/sort.py"),
            dataDirectory: URL(fileURLWithPath: "/synthetic/Data"),
            projectRoot: URL(fileURLWithPath: "/synthetic"),
            preferences: destination,
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier
        )

        XCTAssertEqual(appearance.palette, .iris)
        XCTAssertEqual(appearance.appearanceMode, .dark)
        XCTAssertEqual(appearance.menuBackground, .deepColor)
        XCTAssertEqual(appearance.menuMaterial, .crystalGlass)
        XCTAssertEqual(appearance.menuTransparency, 57)
        XCTAssertEqual(language.language, .russian)
        XCTAssertEqual(destination.stringArrayReadKeys, ["silowell.sandbox.restoredFileIdentifiers"])
        XCTAssertEqual(
            destination.stringArray(forKey: "silowell.sandbox.restoredFileIdentifiers"),
            ["synthetic-restored-id"]
        )
        XCTAssertNil(destination.object(forKey: "silowell.sandbox.automaticSorting"))
        XCTAssertEqual(source.object(forKey: "tactra.interfaceLanguage") as? String, "russian")
    }

    func testBootstrapIsInactiveForCurrentIdentityAndIsolatedTestsWithoutOpeningStores() {
        for (bundleIdentifier, isIsolatedTest) in [
            (UserDefaultsMigration.legacyBundleIdentifier, false),
            (UserDefaultsMigration.targetBundleIdentifier, true)
        ] {
            var legacyOpened = false
            var destinationOpened = false
            let outcome = UserDefaultsMigrationBootstrap.prepare(
                bundleIdentifier: bundleIdentifier,
                isIsolatedTest: isIsolatedTest,
                openLegacyDomain: {
                    legacyOpened = true
                    return InMemoryMigrationStore()
                },
                openDestination: {
                    destinationOpened = true
                    return InMemoryMigrationStore()
                }
            )

            XCTAssertEqual(outcome.status, .inactive)
            XCTAssertFalse(legacyOpened)
            XCTAssertFalse(destinationOpened)
        }
    }

    func testBootstrapReportsAbsentLegacyDomainAndAllowsCleanInstallDefaults() {
        var destinationOpened = false
        let outcome = UserDefaultsMigrationBootstrap.prepare(
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier,
            isIsolatedTest: false,
            openLegacyDomain: { nil },
            openDestination: {
                destinationOpened = true
                return InMemoryMigrationStore()
            }
        )

        XCTAssertEqual(outcome.status, .legacyDomainAbsent)
        XCTAssertTrue(outcome.allowsLiveAutomaticSorting)
        XCTAssertTrue(destinationOpened)
    }

    func testBootstrapReportsLegacyDomainReadFailure() {
        enum SyntheticReadError: Error { case unavailable }
        let destination = InMemoryMigrationStore()
        let outcome = UserDefaultsMigrationBootstrap.prepare(
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier,
            isIsolatedTest: false,
            openLegacyDomain: { throw SyntheticReadError.unavailable },
            openDestination: { destination }
        )

        XCTAssertEqual(outcome.status, .failed)
        XCTAssertFalse(outcome.allowsLiveAutomaticSorting)
        XCTAssertEqual(destination.writeCount, 0)
    }

    func testBootstrapReportsUnsupportedValuesAndKeepsSourceForRetry() {
        let source = InMemoryMigrationStore(["tactra.appearance.palette": "unsupported"])
        let destination = InMemoryMigrationStore()
        let outcome = UserDefaultsMigrationBootstrap.prepare(
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier,
            isIsolatedTest: false,
            openLegacyDomain: { source },
            openDestination: { destination }
        )

        XCTAssertEqual(outcome.status, .unchanged)
        XCTAssertTrue(outcome.allowsLiveAutomaticSorting)
        XCTAssertEqual(outcome.report?.cosmeticIssues, ["tactra.appearance.palette"])
        XCTAssertNil(destination.object(forKey: "silowell.appearance.palette"))
        XCTAssertEqual(source.object(forKey: "tactra.appearance.palette") as? String, "unsupported")
    }

    func testExistingDestinationWinsOnBootstrapRetryAndTestOnlyKeyIsNotMapped() {
        let source = InMemoryMigrationStore([
            "tactra.interfaceLanguage": "russian",
            "tactra.sandbox.automaticSorting": true
        ])
        let destination = InMemoryMigrationStore(["silowell.interfaceLanguage": "english"])
        let runBootstrap = {
            UserDefaultsMigrationBootstrap.prepare(
                bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier,
                isIsolatedTest: false,
                openLegacyDomain: { source },
                openDestination: { destination }
            )
        }

        let first = runBootstrap()
        let writesAfterFirst = destination.writeCount
        let second = runBootstrap()

        XCTAssertEqual(first.status, .unchanged)
        XCTAssertEqual(second.status, .unchanged)
        XCTAssertTrue(first.allowsLiveAutomaticSorting)
        XCTAssertTrue(second.allowsLiveAutomaticSorting)
        XCTAssertEqual(destination.writeCount, writesAfterFirst)
        XCTAssertEqual(destination.string(forKey: "silowell.interfaceLanguage"), "english")
        XCTAssertNil(destination.object(forKey: "silowell.sandbox.automaticSorting"))
        XCTAssertEqual(
            UserDefaultsMigration.activeKey(
                forLegacyKey: "tactra.sandbox.automaticSorting",
                bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier
            ),
            "tactra.sandbox.automaticSorting"
        )
    }

    @MainActor
    func testMalformedCosmeticValuesUseDefaultsWithoutBlockingStartupOrChangingLegacyValues() {
        let source = InMemoryMigrationStore([
            "tactra.appearance.palette": "unknown-palette",
            "tactra.appearance.menuTransparency": "not-a-number",
            "tactra.interfaceLanguage": "unknown-language"
        ])
        let destination = InMemoryMigrationStore()
        let outcome = UserDefaultsMigrationBootstrap.prepare(
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier,
            isIsolatedTest: false,
            openLegacyDomain: { source },
            openDestination: { destination }
        )

        XCTAssertEqual(outcome.status, .unchanged)
        XCTAssertTrue(outcome.allowsLiveAutomaticSorting)
        XCTAssertEqual(outcome.report?.cosmeticIssues, [
            "tactra.appearance.palette",
            "tactra.appearance.menuTransparency",
            "tactra.interfaceLanguage"
        ])

        let appearance = AppearanceSettings(
            isIsolatedTest: false,
            preferences: destination,
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier
        )
        let language = LanguageSettings(
            isIsolatedTest: false,
            preferences: destination,
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier
        )
        XCTAssertEqual(appearance.palette, .teal)
        XCTAssertEqual(appearance.menuTransparency, 42)
        XCTAssertEqual(language.language, .system)
        XCTAssertEqual(source.object(forKey: "tactra.appearance.palette") as? String, "unknown-palette")
        XCTAssertEqual(source.object(forKey: "tactra.appearance.menuTransparency") as? String, "not-a-number")
        XCTAssertEqual(source.object(forKey: "tactra.interfaceLanguage") as? String, "unknown-language")
        XCTAssertEqual(destination.writeCount, 0)
    }

    @MainActor
    func testMalformedExistingCosmeticValuesAreDiagnosedButNeverOverwritten() {
        let source = InMemoryMigrationStore([
            "tactra.appearance.palette": "iris",
            "tactra.interfaceLanguage": "russian"
        ])
        let destination = InMemoryMigrationStore([
            "silowell.appearance.palette": 7,
            "silowell.interfaceLanguage": "klingon"
        ])

        let report = UserDefaultsMigration().migrate(from: source, to: destination)
        let appearance = AppearanceSettings(
            isIsolatedTest: false,
            preferences: destination,
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier
        )
        let language = LanguageSettings(
            isIsolatedTest: false,
            preferences: destination,
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier
        )

        XCTAssertEqual(report.destinationInvalid.map(\.source), [
            "tactra.appearance.palette",
            "tactra.interfaceLanguage"
        ])
        XCTAssertEqual(destination.object(forKey: "silowell.appearance.palette") as? Int, 7)
        XCTAssertEqual(destination.object(forKey: "silowell.interfaceLanguage") as? String, "klingon")
        XCTAssertEqual(appearance.palette, .teal)
        XCTAssertEqual(language.language, .system)
        XCTAssertEqual(source.object(forKey: "tactra.appearance.palette") as? String, "iris")
        XCTAssertEqual(source.object(forKey: "tactra.interfaceLanguage") as? String, "russian")
        XCTAssertEqual(destination.writeCount, 0)
    }

    func testMalformedLegacyRestoredIdentifiersDisableAutomaticSortingWithoutReplacingValue() {
        let source = InMemoryMigrationStore([
            "tactra.sandbox.restoredFileIdentifiers": ["valid-id", 9]
        ])
        let destination = InMemoryMigrationStore()

        let report = UserDefaultsMigration().migrate(from: source, to: destination)

        XCTAssertEqual(report.restoredFileIdentifiers, .unsafe(.malformedLegacyValue))
        XCTAssertNil(destination.object(forKey: "silowell.sandbox.restoredFileIdentifiers"))
        let legacyIdentifiers = source.object(forKey: "tactra.sandbox.restoredFileIdentifiers") as? [Any]
        XCTAssertEqual(legacyIdentifiers?.count, 2)
        XCTAssertEqual(legacyIdentifiers?.first as? String, "valid-id")
    }

    func testMalformedExistingRestoredIdentifiersDisableSortingAndPreserveBothDomains() {
        let source = InMemoryMigrationStore([
            "tactra.sandbox.restoredFileIdentifiers": ["restored-id"]
        ])
        let destination = InMemoryMigrationStore([
            "silowell.sandbox.restoredFileIdentifiers": ["restored-id", 4]
        ])

        let report = UserDefaultsMigration().migrate(from: source, to: destination)

        XCTAssertEqual(report.restoredFileIdentifiers, .unsafe(.malformedSiloWellValue))
        XCTAssertEqual(source.object(forKey: "tactra.sandbox.restoredFileIdentifiers") as? [String], ["restored-id"])
        let siloWellIdentifiers = destination.object(forKey: "silowell.sandbox.restoredFileIdentifiers") as? [Any]
        XCTAssertEqual(siloWellIdentifiers?.count, 2)
        XCTAssertEqual(destination.writeCount, 0)
    }

    func testConflictingRestoredIdentifierSetsAreNotMergedOrWritten() {
        let source = InMemoryMigrationStore([
            "tactra.sandbox.restoredFileIdentifiers": ["legacy-id"]
        ])
        let destination = InMemoryMigrationStore([
            "silowell.sandbox.restoredFileIdentifiers": ["current-id"]
        ])

        let report = UserDefaultsMigration().migrate(from: source, to: destination)

        XCTAssertEqual(report.restoredFileIdentifiers, .unsafe(.conflictingValues))
        XCTAssertEqual(source.object(forKey: "tactra.sandbox.restoredFileIdentifiers") as? [String], ["legacy-id"])
        XCTAssertEqual(destination.object(forKey: "silowell.sandbox.restoredFileIdentifiers") as? [String], ["current-id"])
        XCTAssertEqual(destination.writeCount, 0)
    }

    func testMatchingRestoredIdentifierSetsAreSafeRegardlessOfOrderAndRemainUnchanged() {
        let source = InMemoryMigrationStore([
            "tactra.sandbox.restoredFileIdentifiers": ["first", "second"]
        ])
        let destination = InMemoryMigrationStore([
            "silowell.sandbox.restoredFileIdentifiers": ["second", "first"]
        ])

        let report = UserDefaultsMigration().migrate(from: source, to: destination)

        XCTAssertEqual(report.restoredFileIdentifiers, .trusted(["second", "first"]))
        XCTAssertEqual(destination.writeCount, 0)
    }

    func testMissingRestoredIdentifierKeyIsTrustedAsEmptyForLegacyAndCleanInstall() {
        let legacyDomain = InMemoryMigrationStore()
        let destination = InMemoryMigrationStore()
        let report = UserDefaultsMigration().migrate(from: legacyDomain, to: destination)
        let cleanInstall = UserDefaultsMigrationBootstrap.prepare(
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier,
            isIsolatedTest: false,
            openLegacyDomain: { nil },
            openDestination: { InMemoryMigrationStore() }
        )
        let existingTargetOnly = InMemoryMigrationStore([
            "silowell.sandbox.restoredFileIdentifiers": ["target-id"]
        ])
        let targetOnlyReport = UserDefaultsMigration().migrate(from: legacyDomain, to: existingTargetOnly)

        XCTAssertEqual(report.restoredFileIdentifiers, .trusted([]))
        XCTAssertEqual(cleanInstall.status, .legacyDomainAbsent)
        XCTAssertTrue(cleanInstall.allowsLiveAutomaticSorting)
        XCTAssertEqual(targetOnlyReport.restoredFileIdentifiers, .trusted(["target-id"]))
    }

    func testPartialCosmeticMigrationIsRepeatableWhileUndoGuardRemainsTrusted() {
        let source = InMemoryMigrationStore([
            "tactra.appearance.palette": "iris",
            "tactra.interfaceLanguage": "unsupported-language",
            "tactra.sandbox.restoredFileIdentifiers": ["undo-id"]
        ])
        let destination = InMemoryMigrationStore()
        let runMigration = {
            UserDefaultsMigrationBootstrap.prepare(
                bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier,
                isIsolatedTest: false,
                openLegacyDomain: { source },
                openDestination: { destination }
            )
        }

        let first = runMigration()
        let writesAfterFirst = destination.writeCount
        let second = runMigration()

        XCTAssertEqual(first.status, .migrated(keys: [
            "tactra.appearance.palette",
            "tactra.sandbox.restoredFileIdentifiers"
        ]))
        XCTAssertEqual(second.status, .unchanged)
        XCTAssertEqual(first.report?.cosmeticIssues, ["tactra.interfaceLanguage"])
        XCTAssertTrue(first.allowsLiveAutomaticSorting)
        XCTAssertTrue(second.allowsLiveAutomaticSorting)
        XCTAssertEqual(destination.writeCount, writesAfterFirst)
        XCTAssertEqual(destination.object(forKey: "silowell.appearance.palette") as? String, "iris")
        XCTAssertEqual(destination.object(forKey: "silowell.sandbox.restoredFileIdentifiers") as? [String], ["undo-id"])
        XCTAssertEqual(source.object(forKey: "tactra.interfaceLanguage") as? String, "unsupported-language")
    }

    @MainActor
    func testUnsafeRestoredIdentifierStateCannotStartOrEnableLiveWatcher() {
        let preferences = InMemoryMigrationStore()
        let watcher = SandboxWatcher(
            downloadsDirectory: URL(fileURLWithPath: "/synthetic/Downloads"),
            sorterScript: URL(fileURLWithPath: "/synthetic/Engine/sort.py"),
            dataDirectory: URL(fileURLWithPath: "/synthetic/Data"),
            projectRoot: URL(fileURLWithPath: "/synthetic"),
            realDownloadsMode: true,
            preferences: preferences,
            bundleIdentifier: UserDefaultsMigration.targetBundleIdentifier,
            allowsAutomaticSorting: false
        )

        watcher.automaticSortingEnabled = true
        watcher.start()

        XCTAssertFalse(watcher.automaticSortingEnabled)
        XCTAssertFalse(watcher.isMonitoring)
        XCTAssertEqual(watcher.automaticSortingSafetyIssueKey, "downloads.automation.undoStateUnavailable")
        XCTAssertEqual(preferences.writeCount, 0)
    }
}

private final class InMemoryMigrationStore: UserDefaultsMigrationStore,
    AppearancePreferenceStore,
    LanguagePreferenceStore,
    DownloadsPreferenceStore {
    private var values: [String: Any]
    private(set) var writeCount = 0
    private(set) var stringArrayReadKeys: [String] = []

    init(_ values: [String: Any] = [:]) {
        self.values = values
    }

    func object(forKey key: String) -> Any? { values[key] }

    func setValue(_ value: Any, forKey key: String) {
        writeCount += 1
        values[key] = value
    }

    func string(forKey key: String) -> String? { object(forKey: key) as? String }

    func double(forKey key: String) -> Double? { object(forKey: key) as? Double }

    func set(_ value: Any?, forKey key: String) {
        writeCount += 1
        values[key] = value
    }

    func stringArray(forKey key: String) -> [String]? {
        stringArrayReadKeys.append(key)
        return object(forKey: key) as? [String]
    }
}
