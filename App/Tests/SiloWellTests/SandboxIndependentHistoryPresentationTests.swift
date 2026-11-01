import Foundation
import XCTest
@testable import SiloWellApp

final class SandboxIndependentHistoryPresentationTests: XCTestCase {
    func testProductionSortHistoryDecodesIndependentActionsAndLegacyRowsStayLegacy() throws {
        let current = try decodeSortHistory([
            "id": "aabbccddeeff00112233445566778899",
            "old_name": "IMG_8392.pdf", "new_name": "Сводка.pdf", "category": "Документы",
            "timestamp": "2026-10-26T12:00:00Z", "event": "applied", "undoable": false,
            "independent_version": 1, "file_id": "1:22", "current_name": "Сводка.pdf",
            "current_location": "Документы", "current_path": "/tmp/Документы/Сводка.pdf",
            "name_is_renamed": true, "is_categorized": true,
            "name_action_available": true, "name_reason": "", "location_action_available": true,
            "location_reason": "", "file_exists": true
        ])
        let card = try XCTUnwrap(current.independentCard)
        XCTAssertEqual(card.nameActionTitle, "Исходное имя")
        XCTAssertEqual(card.nameActionAccessibilityTitle, "Вернуть исходное имя")
        XCTAssertEqual(card.locationActionTitle, "В Загрузки")
        XCTAssertEqual(card.locationActionAccessibilityTitle, "Вернуть в Загрузки")
        XCTAssertEqual(card.currentLocationTitle, "Документы")
        XCTAssertTrue(card.nameActionVisible)
        XCTAssertTrue(card.locationActionVisible)

        let legacy = try decodeSortHistory([
            "id": "legacy", "old_name": "report.pdf", "new_name": "report.pdf",
            "category": "Документы", "timestamp": "2026-01-01T00:00:00Z",
            "event": "applied", "undoable": true
        ])
        XCTAssertNil(legacy.independentCard)
        XCTAssertTrue(legacy.undoable)
        XCTAssertEqual(legacy.stateDescription, "Старая запись · прежний Undo")
    }

    func testProductionHistoryExplainsUnchangedAxesAndBlockedFile() throws {
        let unchanged = try decodeSortHistory([
            "id": "aabbccddeeff00112233445566778899",
            "old_name": "report.pdf", "new_name": "report.pdf", "category": "Документы",
            "timestamp": "2026-10-26T12:00:00Z", "event": "applied", "undoable": false,
            "independent_version": 1, "file_id": "1:22", "current_name": "report.pdf",
            "current_location": "Документы", "name_is_renamed": false, "is_categorized": true,
            "name_action_available": false, "name_reason": "Файл, содержимое или файловый идентификатор изменились",
            "location_action_available": false, "location_reason": "Файл изменён",
            "file_exists": false
        ])
        let card = try XCTUnwrap(unchanged.independentCard)
        XCTAssertEqual(card.nameUnavailableMessage, "Файл, содержимое или файловый идентификатор изменились")
        XCTAssertEqual(card.locationUnavailableMessage, "Файл изменён")
        XCTAssertFalse(card.locationActionVisible)
        XCTAssertFalse(card.fileExists)
    }

    func testActionTitlesTrackCurrentIndependentNameAndLocationState() throws {
        let renamedAndCategorized = try makeItem(nameIsRenamed: true, isCategorized: true)
        XCTAssertEqual(renamedAndCategorized.nameActionTitle, "Исходное имя")
        XCTAssertEqual(renamedAndCategorized.nameActionAccessibilityTitle, "Вернуть исходное имя")
        XCTAssertEqual(renamedAndCategorized.locationActionTitle, "В Загрузки")
        XCTAssertEqual(renamedAndCategorized.locationActionAccessibilityTitle, "Вернуть в Загрузки")
        XCTAssertEqual(renamedAndCategorized.currentLocationTitle, "Документы")

        let originalAndInDownloads = try makeItem(nameIsRenamed: false, isCategorized: false)
        XCTAssertEqual(originalAndInDownloads.nameActionTitle, "Новое имя")
        XCTAssertEqual(originalAndInDownloads.nameActionAccessibilityTitle, "Применить новое имя")
        XCTAssertEqual(originalAndInDownloads.locationActionTitle, "В Документы")
        XCTAssertEqual(originalAndInDownloads.locationActionAccessibilityTitle, "Переместить в Документы")
        XCTAssertEqual(originalAndInDownloads.currentLocationTitle, "Загрузки")
    }

    func testCompactRowLabelsDescribeTheNextActionAndUseTheExactCategory() throws {
        let categorized = try makeItem(nameIsRenamed: true, isCategorized: true)
        XCTAssertEqual(categorized.nameActionTitle, "Исходное имя")
        XCTAssertEqual(categorized.locationActionTitle, "В Загрузки")
        XCTAssertEqual(categorized.currentLocationTitle, "Документы")

        let inDownloads = try makeItem(nameIsRenamed: false, isCategorized: false)
        XCTAssertEqual(inDownloads.nameActionTitle, "Новое имя")
        XCTAssertEqual(inDownloads.locationActionTitle, "В Документы")
        XCTAssertEqual(inDownloads.currentLocationTitle, "Загрузки")
    }

    func testInapplicableActionsHaveVisibleExplanationsAndBlockedActionsKeepTheirReason() throws {
        let unchanged = try makeItem(
            nameIsRenamed: false,
            isCategorized: false,
            canRename: false,
            canMove: false,
            nameAvailable: false,
            locationAvailable: false
        )
        XCTAssertFalse(unchanged.nameActionVisible)
        XCTAssertFalse(unchanged.locationActionVisible)
        XCTAssertEqual(unchanged.nameUnavailableMessage, "Действие недоступно")
        XCTAssertEqual(unchanged.locationUnavailableMessage, "Действие недоступно")
        XCTAssertEqual(unchanged.nameActionInactiveTitle, "Имя недоступно")
        XCTAssertEqual(unchanged.locationActionInactiveTitle, "Расположение недоступно")

        let externallyChanged = try makeItem(
            nameIsRenamed: true,
            isCategorized: true,
            nameAvailable: false,
            nameReason: "Файл, содержимое или inode изменились"
        )
        XCTAssertEqual(externallyChanged.nameUnavailableMessage, "Файл, содержимое или inode изменились")
        XCTAssertEqual(externallyChanged.nameActionInactiveTitle, "Имя недоступно")
    }


    func testManualRenameAndUnknownCategoryHaveExplicitActionsAndReasons() throws {
        let manual = try decodeSortHistory([
            "id": "aabbccddeeff00112233445566778899",
            "old_name": "IMG_0042.png", "new_name": "IMG_0042.png", "category": "Изображения",
            "timestamp": "2026-10-26T12:00:00Z", "event": "applied", "undoable": false,
            "independent_version": 1, "file_id": "1:22", "current_name": "IMG_0042.png",
            "manual_name": "", "needs_manual_name": true, "current_location": "Загрузки",
            "current_path": "/tmp/Downloads/IMG_0042.png",
            "name_is_renamed": false, "is_categorized": false,
            "name_action_available": true, "name_reason": "Для имени не было предложения; задайте имя вручную",
            "location_action_available": true, "location_reason": "", "file_exists": true
        ])
        let manualCard = try XCTUnwrap(manual.independentCard)
        XCTAssertEqual(manualCard.nameActionTitle, "Переименовать…")
        XCTAssertEqual(manualCard.currentPath, "/tmp/Downloads/IMG_0042.png")
        XCTAssertEqual(manualCard.nameActionAccessibilityTitle, "Задать имя вручную")
        XCTAssertTrue(manualCard.nameActionVisible)
        XCTAssertTrue(manualCard.locationActionVisible)

        let unknown = try decodeSortHistory([
            "id": "bbccddeeff00112233445566778899aa",
            "old_name": "sample.bin", "new_name": "sample.bin", "category": "Остальное",
            "timestamp": "2026-10-26T12:00:00Z", "event": "applied", "undoable": false,
            "independent_version": 1, "file_id": "1:23", "current_name": "sample.bin",
            "needs_manual_name": true, "current_location": "Загрузки",
            "current_path": "/tmp/Downloads/sample.bin",
            "name_is_renamed": false, "is_categorized": false,
            "name_action_available": true, "name_reason": "Для имени не было предложения; задайте имя вручную",
            "location_action_available": false, "location_reason": "Для этого типа файла категория не определяется однозначно",
            "file_exists": true
        ])
        let unknownCard = try XCTUnwrap(unknown.independentCard)
        XCTAssertEqual(unknownCard.locationUnavailableMessage, "Для этого типа файла категория не определяется однозначно")
        XCTAssertFalse(unknownCard.locationActionVisible)
    }

    func testBlockedExtensionHistoryShowsReasonWithoutManualRenameAction() throws {
        let blocked = try decodeSortHistory([
            "id": "ccddee112233445566778899aabbccdd",
            "old_name": "deploy_8392.sh", "new_name": "deploy_8392.sh", "category": "Документы",
            "timestamp": "2026-10-26T12:00:00Z", "event": "applied", "undoable": false,
            "independent_version": 2, "file_id": "1:24", "current_name": "deploy_8392.sh",
            "needs_manual_name": false, "current_location": "Документы",
            "current_path": "/tmp/Downloads/Документы/deploy_8392.sh",
            "name_is_renamed": false, "is_categorized": true,
            "name_action_available": false, "name_reason": "Переименование недоступно для этого типа",
            "location_action_available": true, "location_reason": "", "file_exists": true
        ])
        let card = try XCTUnwrap(blocked.independentCard)
        XCTAssertFalse(card.nameActionVisible)
        XCTAssertFalse(card.needsManualName)
        XCTAssertEqual(card.nameActionInactiveTitle, "Переименование недоступно для этого типа")
        XCTAssertEqual(card.nameUnavailableMessage, "Переименование недоступно для этого типа")
        XCTAssertTrue(card.locationActionVisible)
    }

    private func makeItem(
        nameIsRenamed: Bool,
        isCategorized: Bool,
        canRename: Bool = true,
        canMove: Bool = true,
        nameAvailable: Bool = true,
        nameReason: String = "",
        locationAvailable: Bool = true,
        locationReason: String = ""
    ) throws -> SandboxIndependentHistoryItem {
        let object: [String: Any] = [
            "id": "aabbccddeeff00112233445566778899",
            "name": nameIsRenamed ? "Предложенное имя.pdf" : "IMG_9001.pdf",
            "original_name": "IMG_9001.pdf",
            "renamed_name": "Предложенное имя.pdf",
            "category": "Документы",
            "name_is_renamed": nameIsRenamed,
            "is_categorized": isCategorized,
            "can_rename": canRename,
            "can_move": canMove,
            "name_action_available": nameAvailable,
            "name_reason": nameReason,
            "location_action_available": locationAvailable,
            "location_reason": locationReason,
            "file_exists": true,
            "watcher_suppressed": false
        ]
        return try JSONDecoder().decode(SandboxIndependentHistoryItem.self, from: JSONSerialization.data(withJSONObject: object))
    }

    private func decodeSortHistory(_ object: [String: Any]) throws -> SortHistoryItem {
        try JSONDecoder().decode(SortHistoryItem.self, from: JSONSerialization.data(withJSONObject: object))
    }
}
