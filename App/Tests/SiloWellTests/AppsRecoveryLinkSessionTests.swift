import XCTest
@testable import SiloWellApp

final class AppsRecoveryLinkSessionTests: XCTestCase {
    private let link = "https://vendor.com/download"
    private func item(_ path: String = "synthetic://Editor.app", id: String = "test.editor", version: String = "1") -> AppsInventoryItem {
        AppsInventoryItem(path: path, bundleIdentifier: id, displayName: "Editor", version: version, sourcePath: "synthetic://")
    }
    private func row(_ entry: AppsBackupEntry, status: AppsBackupStatus = .missing) -> AppsBackupComparison {
        AppsBackupComparison(id: 0, entry: entry, status: status, installedVersions: [], installedCopies: [])
    }

    func testValidInputEditDeleteAndInvalidInputPreservesSavedValue() {
        var state = AppsRecoveryLinkSession(); let app = item()
        XCTAssertNil(state.save(link, for: app, in: [app]))
        XCTAssertEqual(state.value(for: app), link)
        XCTAssertEqual(state.save("http://vendor.com", for: app, in: [app]), "apps.userSource.error.https")
        XCTAssertEqual(state.value(for: app), link)
        XCTAssertNil(state.save("https://vendor.com/new", for: app, in: [app]))
        XCTAssertEqual(state.exportItems([app])[0].userProvidedSourceURL, "https://vendor.com/new")
        XCTAssertNil(state.save(nil, for: app, in: [app]))
        XCTAssertNil(state.value(for: app))
        XCTAssertNil(state.exportItems([app])[0].userProvidedSourceURL)
    }
    func testDuplicateNamesAndBundleIDsDoNotTransferLinks() {
        var state = AppsRecoveryLinkSession()
        let first = item(), second = item("synthetic://Other/Editor.app")
        XCTAssertNil(state.save(link, for: first, in: [first, second]))
        let result = state.exportItems([first, second])
        XCTAssertEqual(result[0].userProvidedSourceURL, link)
        XCTAssertNil(result[1].userProvidedSourceURL)
        XCTAssertNotNil(state.save(link, for: first, in: [first, first]))
        XCTAssertNil(state.exportItems([first, first])[0].userProvidedSourceURL)
    }
    func testChangedIdentityAndRemovedRecordDoNotReceiveOldEdit() {
        var state = AppsRecoveryLinkSession(); let app = item()
        XCTAssertNil(state.save(link, for: app, in: [app]))
        let changed = item(version: "2")
        XCTAssertNotNil(state.save(link, for: app, in: [changed]))
        XCTAssertNil(state.exportItems([changed])[0].userProvidedSourceURL)
        state.reconcile(with: [])
        XCTAssertNil(state.value(for: app))
        var prefilled = app; prefilled.userProvidedSourceURL = link
        XCTAssertNil(state.save(nil, for: prefilled, in: [prefilled]))
        XCTAssertNil(state.exportItems([prefilled])[0].userProvidedSourceURL)
    }
    func testEditorStateIsUsedByActualZIPExportAndImportedPresentation() throws {
        let root = try TestFixtureSupport.makeDirectory(for: self, prefix: "recovery-link-editor")
        let store = AppsBackupFileStore(isTestMode: true, sandboxRoot: root)
        let app = item(); var state = AppsRecoveryLinkSession()
        XCTAssertNil(state.save(link, for: app, in: [app]))
        let archive = root.appendingPathComponent("edited.zip")
        try store.writeArchive(items: state.exportItems([app]), to: archive)
        let imported = try store.readBackup(from: archive)
        XCTAssertEqual(AppsSavedRecoveryLink.url(for: row(imported.applications[0]))?.absoluteString, link)
        XCTAssertNil(AppsSavedRecoveryLink.url(for: row(imported.applications[0], status: .review)))
        XCTAssertNil(AppsSavedRecoveryLink.url(for: row(imported.applications[0], status: .installed)))
        let old = root.appendingPathComponent("old.zip")
        try store.writeArchive(items: [app], to: old)
        XCTAssertNil(AppsSavedRecoveryLink.url(for: row(try store.readBackup(from: old).applications[0])))
    }
    func testInvalidImportedHintNeverBecomesActionAndHomebrewCommandsStaySame() throws {
        var entry = AppsBackupEntry(name: "Editor", bundleIdentifier: "test.editor", version: "1", userProvidedSourceURL: "javascript:alert(1)")
        XCTAssertNil(AppsSavedRecoveryLink.url(for: row(entry)))
        entry.kind = .homebrewCask; entry.installationManager = .homebrewCask; entry.managerIdentifier = "editor"
        let before = AppsRestorePlanner.rows(from: [row(entry)]).compactMap(\.command)
        entry.userProvidedSourceURL = link
        XCTAssertEqual(AppsRestorePlanner.rows(from: [row(entry)]).compactMap(\.command), before)
        XCTAssertNil(AppsSavedRecoveryLink.url(for: row(entry)))
        var state = AppsRecoveryLinkSession(); var package = item(); package.kind = .homebrewFormula
        XCTAssertNotNil(state.save(link, for: package, in: [package]))
    }
    func testEditorErrorsAndAllPresentationStringsAreLocalized() {
        XCTAssertEqual(AppsRecoveryLinkSession.errorKey(for: String(repeating: "a", count: 2049)), "apps.userSource.error.length")
        XCTAssertEqual(AppsRecoveryLinkSession.errorKey(for: "https://localhost"), "apps.userSource.error.address")
        for locale in ["en", "ru"] {
            for suffix in ["edit", "notice", "session", "delete", "cancel", "save", "backup", "open", "error.length", "error.https", "error.address", "error.changed"] {
                let key = "apps.userSource." + suffix
                XCTAssertNotEqual(SiloWellLocalization.text(key, locale: Locale(identifier: locale)), key)
            }
        }
    }
}

final class AppsRecoveryLinkPresentationTests: XCTestCase {
    private func app(_ path: String = "synthetic://Utility.app") -> AppsInventoryItem {
        AppsInventoryItem(path: path, bundleIdentifier: "test.utility", displayName: "Utility Inspector",
                          version: "1", sourcePath: "synthetic://")
    }

    func testCardSaveEditDeleteAndReopenReadCurrentSessionValue() {
        var session = AppsRecoveryLinkSession()
        let item = app()
        XCTAssertEqual(session.presentation(for: item).actionKey, "apps.userSource.edit")
        XCTAssertNil(session.presentation(for: item).statusKey)
        XCTAssertNil(session.save("https://example.com/download", for: item, in: [item]))
        let saved = session.presentation(for: item)
        XCTAssertEqual(saved.statusKey, "apps.userSource.saved")
        XCTAssertEqual(saved.actionKey, "apps.userSource.change")
        XCTAssertEqual(saved.value, "https://example.com/download")
        // A newly created card receives the original inventory record, not an enriched copy.
        XCTAssertNil(item.userProvidedSourceURL)
        XCTAssertEqual(session.presentation(for: app()), saved)
        XCTAssertEqual(session.presentation(for: item).value, session.value(for: item))
        XCTAssertNil(session.save("https://example.com/new", for: item, in: [item]))
        XCTAssertEqual(session.presentation(for: app()).value, "https://example.com/new")
        XCTAssertNil(session.save(nil, for: item, in: [item]))
        XCTAssertEqual(session.presentation(for: item).actionKey, "apps.userSource.edit")
        XCTAssertNil(session.presentation(for: item).statusKey)
        XCTAssertNil(session.presentation(for: app()).value)
    }

    func testDuplicateNameAndBundleIDKeepIndependentPresentationAndLocalizedLabels() {
        var session = AppsRecoveryLinkSession()
        let first = app(), second = app("synthetic://Other/Utility.app")
        XCTAssertNil(session.save("https://example.com/download", for: first, in: [first, second]))
        XCTAssertEqual(session.presentation(for: first).actionKey, "apps.userSource.change")
        XCTAssertEqual(session.presentation(for: second).actionKey, "apps.userSource.edit")
        XCTAssertNil(session.presentation(for: second).value)
        for language in ["ru", "en"] {
            for key in ["apps.userSource.saved", "apps.userSource.change"] {
                XCTAssertNotEqual(SiloWellLocalization.text(key, locale: Locale(identifier: language)), key)
            }
        }
    }
}
