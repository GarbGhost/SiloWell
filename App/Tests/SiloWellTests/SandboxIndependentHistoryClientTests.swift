import Foundation
import XCTest
@testable import SiloWellApp

final class SandboxIndependentHistoryClientTests: XCTestCase {
    private let project = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    func testFourIndependentStatesRepeatAndPersistAcrossClientRestart() throws {
        let runtime = try makeRuntime()
        defer { try? FileManager.default.removeItem(at: runtime) }
        let context = try DownloadsRuntimeContext.isolatedTest(projectRoot: project)
        let client = SandboxIndependentHistoryClient(context: context, runtimeDirectory: runtime)
        let initial = try client.history()
        XCTAssertEqual(initial.count, 5)
        let item = try XCTUnwrap(initial.first { $0.originalName == "IMG_9001.pdf" })
        let fileRoot = runtime.appendingPathComponent("Files", isDirectory: true)
        let payload = try Data(contentsOf: fileRoot.appendingPathComponent("Category/Сводка интерфейса.pdf"))

        let nameUndone = try client.toggle(operationID: item.id, axis: "name")
        var state = try XCTUnwrap(nameUndone.first { $0.id == item.id })
        XCTAssertFalse(state.nameIsRenamed)
        XCTAssertTrue(state.isCategorized)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileRoot.appendingPathComponent("Category/IMG_9001.pdf").path))

        let bothUndone = try client.toggle(operationID: item.id, axis: "location")
        state = try XCTUnwrap(bothUndone.first { $0.id == item.id })
        XCTAssertFalse(state.nameIsRenamed)
        XCTAssertFalse(state.isCategorized)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileRoot.appendingPathComponent("Downloads/IMG_9001.pdf").path))

        _ = try client.toggle(operationID: item.id, axis: "location")
        _ = try client.toggle(operationID: item.id, axis: "name")
        let restartedClient = SandboxIndependentHistoryClient(context: context, runtimeDirectory: runtime)
        state = try XCTUnwrap(try restartedClient.history().first { $0.id == item.id })
        XCTAssertTrue(state.nameIsRenamed)
        XCTAssertTrue(state.isCategorized)
        XCTAssertEqual(try Data(contentsOf: fileRoot.appendingPathComponent("Category/Сводка интерфейса.pdf")), payload)
    }

    func testOnlyApplicableButtonsAreEnabledAndWatcherGuardIsPersisted() throws {
        let runtime = try makeRuntime()
        defer { try? FileManager.default.removeItem(at: runtime) }
        let context = try DownloadsRuntimeContext.isolatedTest(projectRoot: project)
        let client = SandboxIndependentHistoryClient(context: context, runtimeDirectory: runtime)
        let rows = try client.history()
        let unchanged = try XCTUnwrap(rows.first { $0.originalName == "Уже понятное имя.txt" })
        XCTAssertFalse(unchanged.canRename)
        XCTAssertFalse(unchanged.nameActionAvailable)
        XCTAssertTrue(unchanged.locationActionAvailable)

        let legacy = try XCTUnwrap(rows.first { $0.originalName == "IMG_9001.pdf" })
        let returned = try client.toggle(operationID: legacy.id, axis: "location")
        let state = try XCTUnwrap(returned.first { $0.id == legacy.id })
        XCTAssertTrue(state.watcherSuppressed)
    }

    func testDefaultClientStagesTrackedBridgeAndUsesSandboxRuntime() throws {
        let context = try DownloadsRuntimeContext.isolatedTest(projectRoot: project)
        let client = SandboxIndependentHistoryClient(context: context)

        XCTAssertEqual(try client.history().count, 5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: client.runtimeDirectory.path))
        XCTAssertTrue(client.runtimeDirectory.path.hasPrefix(context.sandboxRoot.path + "/"))
    }

    func testRegularModeCannotInvokeExperimentalService() throws {
        let sandbox = project.appendingPathComponent("Tests/DownloadsSandbox/Temp/regular-context", isDirectory: true)
        let context = DownloadsRuntimeContext.regular(
            projectRoot: project,
            downloadsDirectory: sandbox.appendingPathComponent("Downloads", isDirectory: true),
            dataDirectory: sandbox.appendingPathComponent("Data", isDirectory: true),
            temporaryDirectory: sandbox.appendingPathComponent("Temp", isDirectory: true)
        )
        let client = SandboxIndependentHistoryClient(context: context)
        XCTAssertFalse(client.isEnabled)
        XCTAssertThrowsError(try client.history()) { error in
            XCTAssertEqual(error.localizedDescription, "Независимые Undo/Redo доступны только с --downloads-test-mode.")
        }
    }

    private func makeRuntime() throws -> URL {
        let base = project.appendingPathComponent("Tests/DownloadsSandbox/UndoRedoSwiftUITests", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let runtime = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
        return runtime
    }

}
