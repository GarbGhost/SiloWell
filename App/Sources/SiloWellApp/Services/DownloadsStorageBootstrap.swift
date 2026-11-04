import Foundation

/// Chooses the Downloads data root before any watcher or Engine client is made.
/// The controlled mode is a request to attempt cutover, never proof that legacy
/// Engine processes have stopped; the production gate currently rejects it.
struct DownloadsStorageBootstrap {
    enum Intent: Equatable {
        case ordinaryLaunch
        case controlledCutover
    }

    enum Outcome: Equatable {
        case selected(URL)
        case blocked(messageKey: String)
    }

    static func storageRoots(applicationSupport: URL) -> (legacy: URL, silowell: URL) {
        (
            applicationSupport.appendingPathComponent("Tactra/DownloadsAutomation", isDirectory: true),
            applicationSupport.appendingPathComponent("SiloWell/DownloadsAutomation", isDirectory: true)
        )
    }

    private let instanceLease: SiloWellInstanceLease
    private let operationLockURL: URL
    private let migration: DownloadsDataMigration

    init(
        instanceLease: SiloWellInstanceLease,
        operationLockURL: URL = DownloadsMigrationOperationLease.productionURL,
        migration: DownloadsDataMigration = DownloadsDataMigration()
    ) {
        self.instanceLease = instanceLease
        self.operationLockURL = operationLockURL
        self.migration = migration
    }

    func resolve(
        legacyRoot: URL,
        silowellRoot: URL,
        intent: Intent,
        safetyGate: DownloadsDataMigrationSafetyGate,
        sourceComparison: () -> DownloadsDataMigration.SourceComparison = { .strict }
    ) -> Outcome {
        let inspection: DownloadsDataMigration.StoreInspection
        do {
            inspection = try withExtendedLifetime(instanceLease) {
                let operationLease = try DownloadsMigrationOperationLease(lockURL: operationLockURL)
                return try withExtendedLifetime(operationLease) {
                    try migration.inspectStore(
                        from: legacyRoot, to: silowellRoot, sourceComparison: sourceComparison()
                    )
                }
            }
        } catch let failure as DownloadsMigrationOperationLease.Failure {
            return .blocked(messageKey: failure == .busy
                ? "downloads.migration.engineBusy"
                : "downloads.migration.lockUnsafe")
        } catch {
            return .blocked(messageKey: "downloads.migration.conflict")
        }

        switch inspection {
        case .cleanInstall, .completedMigration:
            return .selected(silowellRoot)
        case .legacyAvailable where intent == .ordinaryLaunch:
            // Never route a regular app launch back to the retired Tactra store.
            // A legacy store requires the explicit, guarded maintenance flow.
            return .blocked(messageKey: "downloads.migration.conflict")
        case .interruptedMigration where intent == .ordinaryLaunch:
            return .blocked(messageKey: "downloads.migration.conflict")
        case .legacyAvailable, .interruptedMigration:
            return attemptMigration(from: legacyRoot, to: silowellRoot, using: safetyGate)
        }
    }

    private func attemptMigration(
        from legacyRoot: URL,
        to silowellRoot: URL,
        using safetyGate: DownloadsDataMigrationSafetyGate
    ) -> Outcome {
        do {
            _ = try migration.migrate(from: legacyRoot, to: silowellRoot, using: safetyGate)
            return .selected(silowellRoot)
        } catch let failure as ProductionDownloadsMigrationSafetyGate.Failure
            where failure == .legacyEngineQuiescenceUnproven {
            return .blocked(messageKey: "downloads.migration.legacyEngineUnproven")
        } catch let failure as DownloadsMigrationOperationLease.Failure {
            return .blocked(messageKey: failure == .busy
                ? "downloads.migration.engineBusy"
                : "downloads.migration.lockUnsafe")
        } catch {
            return .blocked(messageKey: "downloads.migration.failed")
        }
    }
}
