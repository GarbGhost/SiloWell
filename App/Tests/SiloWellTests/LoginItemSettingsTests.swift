import Foundation
import XCTest
@testable import SiloWellApp

final class LoginItemSettingsTests: XCTestCase {
    @MainActor
    func testInstalledBundleReflectsSystemStatusAndRegistersOnlyOnExplicitChoice() throws {
        let service = MockLoginItemService()
        let model = LoginItemSettingsModel(
            isTestMode: false,
            bundleURL: URL(fileURLWithPath: "/Applications/SiloWell.app"),
            bundleIdentifier: "com.silowell.app",
            service: service
        )
        XCTAssertTrue(model.isAvailable)
        XCTAssertFalse(model.isEnabled)
        XCTAssertEqual(service.registerCount, 0)

        model.setEnabled(true)
        XCTAssertEqual(service.registerCount, 1)
        XCTAssertTrue(model.isEnabled)
        model.setEnabled(false)
        XCTAssertEqual(service.unregisterCount, 1)
        XCTAssertFalse(model.isEnabled)
    }

    @MainActor
    func testTestModeAndNonInstalledBundleAreDisabledWithoutSideEffects() {
        let service = MockLoginItemService()
        let testMode = LoginItemSettingsModel(
            isTestMode: true,
            bundleURL: URL(fileURLWithPath: "/Applications/SiloWell.app"),
            bundleIdentifier: "com.silowell.app",
            service: service
        )
        XCTAssertFalse(testMode.isAvailable)
        XCTAssertEqual(testMode.statusMessage, "Доступно только в установленной версии")
        testMode.setEnabled(true)
        XCTAssertEqual(service.registerCount, 0)

        let staged = LoginItemSettingsModel(
            isTestMode: false,
            bundleURL: URL(fileURLWithPath: "/tmp/SiloWell.app"),
            bundleIdentifier: "com.silowell.app",
            service: service
        )
        XCTAssertFalse(staged.isAvailable)
        staged.setEnabled(true)
        XCTAssertEqual(service.registerCount, 0)
    }

    @MainActor
    func testLegacyBundleIdentifierCannotExposeLoginItemControls() {
        let service = MockLoginItemService()
        let model = LoginItemSettingsModel(
            isTestMode: false,
            bundleURL: URL(fileURLWithPath: "/Applications/SiloWell.app"),
            bundleIdentifier: UserDefaultsMigration.legacyBundleIdentifier,
            service: service
        )

        XCTAssertFalse(model.isAvailable)
        model.setEnabled(true)
        XCTAssertEqual(service.registerCount, 0)
        XCTAssertEqual(service.unregisterCount, 0)
    }

    @MainActor
    func testRequiresApprovalAndRegistrationErrorsAreVisible() {
        let service = MockLoginItemService()
        service.nextStatus = .requiresApproval
        let model = LoginItemSettingsModel(
            isTestMode: false,
            bundleURL: URL(fileURLWithPath: "/Applications/SiloWell.app"),
            bundleIdentifier: "com.silowell.app",
            service: service
        )
        model.setEnabled(true)
        XCTAssertTrue(model.statusMessage.contains("Требуется разрешение"))
        XCTAssertTrue(model.errorMessage?.contains("подтверждения") == true)

        service.shouldFail = true
        model.setEnabled(false)
        XCTAssertTrue(model.errorMessage?.contains("Не удалось изменить") == true)
    }
}

@MainActor
private final class MockLoginItemService: LoginItemService {
    private(set) var currentStatus: LoginItemStatus = .notRegistered
    var nextStatus: LoginItemStatus?
    var shouldFail = false
    private(set) var registerCount = 0
    private(set) var unregisterCount = 0

    var status: LoginItemStatus { currentStatus }

    func register() throws {
        registerCount += 1
        if shouldFail { throw NSError(domain: "MockLoginItemService", code: 1, userInfo: [NSLocalizedDescriptionKey: "mock failure"]) }
        currentStatus = nextStatus ?? .enabled
    }

    func unregister() throws {
        unregisterCount += 1
        if shouldFail { throw NSError(domain: "MockLoginItemService", code: 2, userInfo: [NSLocalizedDescriptionKey: "mock failure"]) }
        currentStatus = .notRegistered
    }
}
