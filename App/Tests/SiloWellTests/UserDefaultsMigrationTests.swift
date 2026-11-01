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
            "tactra.appearance.menuTransparency",
            "tactra.sandbox.restoredFileIdentifiers"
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
}

private final class InMemoryMigrationStore: UserDefaultsMigrationStore {
    private var values: [String: Any]
    private(set) var writeCount = 0

    init(_ values: [String: Any] = [:]) {
        self.values = values
    }

    func object(forKey key: String) -> Any? { values[key] }

    func setValue(_ value: Any, forKey key: String) {
        writeCount += 1
        values[key] = value
    }
}
