import Foundation

/// Resolves the mode before SwiftUI/AppKit, preferences or watchers are initialized.
struct SiloWellLaunchConfiguration {
    static let reviewKey = "SiloWellReviewBuild"
    static let diagnosticsArgument = "--diagnose-launch"
    static let downloadsStorageCutoverArgument = "--downloads-storage-cutover"
    static let downloadsStorageCutoverPrepareArgument = OfflineDownloadsCutoverCommand.prepareArgument
    static let downloadsStorageCutoverCompleteArgument = OfflineDownloadsCutoverCommand.completeArgument
    static let offlineCutoverConfirmationArgument = OfflineDownloadsCutoverCommand.confirmationArgument
    static let realAppsInventoryReviewArgument = "--apps-real-inventory-review"
    static let syntheticAppsReviewArgument = "--apps-synthetic-review"
    static let current = Result {
        try resolve(arguments: CommandLine.arguments, bundleURL: Bundle.main.bundleURL,
                    info: Bundle.main.infoDictionary ?? [:])
    }

    let isIsolatedTest: Bool
    let isReviewBuild: Bool
    let isAppsRealInventoryReview: Bool
    let isAppsSyntheticReview: Bool
    let requestsDownloadsStorageCutover: Bool
    let offlineDownloadsCutoverMode: OfflineDownloadsCutoverCommand.Mode?
    let confirmsOfflineDownloadsCutover: Bool
    let projectRoot: URL

    static func resolve(
        arguments: [String], bundleURL: URL, info: [String: Any],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws -> Self {
        guard !arguments.contains(where: {
            $0.hasPrefix(DownloadsRuntimeContext.testModeArgument)
                && $0 != DownloadsRuntimeContext.testModeArgument
        }) else { throw LaunchError.invalidTestArgument }
        guard !arguments.contains(where: {
            $0.hasPrefix(realAppsInventoryReviewArgument) && $0 != realAppsInventoryReviewArgument
        }) else { throw LaunchError.invalidRealAppsArgument }
        guard !arguments.contains(where: {
            $0.hasPrefix(syntheticAppsReviewArgument) && $0 != syntheticAppsReviewArgument
        }) else { throw LaunchError.invalidSyntheticAppsArgument }
        guard !arguments.contains(where: {
            $0.hasPrefix(downloadsStorageCutoverArgument)
                && $0 != downloadsStorageCutoverArgument
                && $0 != downloadsStorageCutoverPrepareArgument
                && $0 != downloadsStorageCutoverCompleteArgument
        }) else { throw LaunchError.invalidStorageCutoverArgument }
        guard !arguments.contains(where: {
            $0.hasPrefix(downloadsStorageCutoverPrepareArgument) && $0 != downloadsStorageCutoverPrepareArgument
        }), !arguments.contains(where: {
            $0.hasPrefix(downloadsStorageCutoverCompleteArgument) && $0 != downloadsStorageCutoverCompleteArgument
        }), !arguments.contains(where: {
            $0.hasPrefix(offlineCutoverConfirmationArgument) && $0 != offlineCutoverConfirmationArgument
        }) else { throw LaunchError.invalidStorageCutoverArgument }
        let requestsStorageCutover = arguments.contains(downloadsStorageCutoverArgument)
        let requestsPreparation = arguments.contains(downloadsStorageCutoverPrepareArgument)
        let requestsCompletion = arguments.contains(downloadsStorageCutoverCompleteArgument)
        let confirmsOfflineCutover = arguments.contains(offlineCutoverConfirmationArgument)
        guard !(requestsPreparation && requestsCompletion),
              !(requestsStorageCutover && (requestsPreparation || requestsCompletion)),
              !confirmsOfflineCutover || requestsPreparation || requestsCompletion,
              !(requestsPreparation || requestsCompletion) || confirmsOfflineCutover else {
            throw LaunchError.conflictingDownloadsCutoverModes
        }
        let offlineCutoverMode: OfflineDownloadsCutoverCommand.Mode? = requestsPreparation
            ? .prepare : (requestsCompletion ? .complete : nil)
        let requestsRealAppsReview = arguments.contains(realAppsInventoryReviewArgument)
        let requestsSyntheticAppsReview = arguments.contains(syntheticAppsReviewArgument)
        guard !(requestsRealAppsReview && arguments.contains(DownloadsRuntimeContext.testModeArgument)),
              !(requestsRealAppsReview && requestsSyntheticAppsReview) else {
            throw LaunchError.conflictingModes
        }

        let components = bundleURL.standardizedFileURL.pathComponents
        let sandboxIndex = components.indices.last {
            components[$0] == "Tests" && $0 + 1 < components.count
                && components[$0 + 1] == "DownloadsSandbox"
        }
        let markedReview = info[reviewKey] as? Bool == true
        // A marked review copied outside the sandbox must fail closed.
        guard !markedReview || sandboxIndex != nil else { throw LaunchError.reviewOutsideSandbox }
        guard !requestsRealAppsReview || sandboxIndex != nil else { throw LaunchError.realAppsReviewOutsideSandbox }
        guard !requestsSyntheticAppsReview
                || (sandboxIndex != nil && markedReview && info["SiloWellAppsSyntheticReview"] as? Bool == true) else {
            throw LaunchError.syntheticAppsReviewOutsideSandbox
        }
        let isolated = markedReview || sandboxIndex != nil
            || arguments.contains(DownloadsRuntimeContext.testModeArgument) || requestsRealAppsReview
        guard !requestsStorageCutover || !isolated else {
            throw LaunchError.storageCutoverUnavailableInIsolatedMode
        }
        guard offlineCutoverMode == nil || !isolated else {
            throw LaunchError.storageCutoverUnavailableInIsolatedMode
        }
        let project: URL
        if isolated, let sandboxIndex {
            project = URL(fileURLWithPath: NSString.path(withComponents: Array(components[..<sandboxIndex])),
                          isDirectory: true)
        } else if isolated {
            project = homeDirectory.appendingPathComponent("Developer/SiloWell", isDirectory: true)
        } else {
            project = homeDirectory.appendingPathComponent(
                "Library/Application Support/SiloWell/DownloadsAutomation/Runtime", isDirectory: true)
        }
        return Self(isIsolatedTest: isolated, isReviewBuild: markedReview || sandboxIndex != nil,
                    isAppsRealInventoryReview: requestsRealAppsReview,
                    isAppsSyntheticReview: requestsSyntheticAppsReview,
                    requestsDownloadsStorageCutover: requestsStorageCutover,
                    offlineDownloadsCutoverMode: offlineCutoverMode,
                    confirmsOfflineDownloadsCutover: confirmsOfflineCutover,
                    projectRoot: project.standardizedFileURL)
    }

    enum LaunchError: LocalizedError {
        case invalidTestArgument, invalidRealAppsArgument, invalidSyntheticAppsArgument, invalidStorageCutoverArgument
        case storageCutoverUnavailableInIsolatedMode, conflictingModes, conflictingDownloadsCutoverModes
        case reviewOutsideSandbox, realAppsReviewOutsideSandbox, syntheticAppsReviewOutsideSandbox
        var errorDescription: String? {
            switch self {
            case .invalidTestArgument: "Некорректный аргумент --downloads-test-mode. Запуск отменён."
            case .invalidRealAppsArgument: "Некорректный аргумент --apps-real-inventory-review. Запуск отменён."
            case .invalidSyntheticAppsArgument: "Некорректный аргумент --apps-synthetic-review. Запуск отменён."
            case .invalidStorageCutoverArgument: "Некорректный аргумент --downloads-storage-cutover. Запуск отменён."
            case .storageCutoverUnavailableInIsolatedMode: "Контролируемый перенос хранилища недоступен в review- и тестовом режиме."
            case .conflictingModes: "Выберите только один режим Apps: синтетический или обзор реального инвентаря."
            case .conflictingDownloadsCutoverModes: "Выберите только один режим обслуживания хранилища и используйте подтверждение только с ним."
            case .reviewOutsideSandbox: "Review-сборку можно запускать только внутри Tests/DownloadsSandbox."
            case .realAppsReviewOutsideSandbox: "Обзор реальных Apps доступен только в review-сборке из Tests/DownloadsSandbox."
            case .syntheticAppsReviewOutsideSandbox: "Синтетический Apps-каталог доступен только в review-сборке внутри Tests/DownloadsSandbox."
            }
        }
    }
}

enum SiloWellLaunchDiagnostics {
    /// Reads bundle metadata only; never creates NSApplication, a lock, a watcher or preferences.
    static func report(configuration: SiloWellLaunchConfiguration, bundle: Bundle) throws -> Data {
        guard let resources = bundle.resourceURL,
              let engine = DownloadsRuntimeContext.bundledSorter(in: resources) else {
            throw DownloadsRuntimeContext.ContextError.engineUnavailable
        }
        let categoriesURL = resources.appendingPathComponent(
            "SiloWell_SiloWellApp.bundle/Contents/Resources/managed_categories.json")
        let categories = try JSONDecoder().decode([String].self, from: Data(contentsOf: categoriesURL))
        guard categories.count == 9, Set(categories).count == 9 else {
            throw DownloadsRuntimeContext.ContextError.engineUnavailable
        }
        let sandbox = configuration.projectRoot.appendingPathComponent("Tests/DownloadsSandbox")
        let isolated = configuration.isIsolatedTest
        let home = FileManager.default.homeDirectoryForCurrentUser
        let payload: [String: Any] = [
            "guiStarted": false, "watcherStarted": false, "preferencesAccessed": false,
            "mode": configuration.isAppsSyntheticReview ? "appsSyntheticReview"
                : (configuration.isAppsRealInventoryReview ? "appsRealInventoryReview" : (isolated ? "isolatedTest" : "regular")),
            "reviewBuild": configuration.isReviewBuild,
            "appsScanned": false,
            "appsSyntheticReview": configuration.isAppsSyntheticReview,
            "appsSyntheticItemCount": configuration.isAppsSyntheticReview ? AppsSyntheticReviewCatalog.items.count : 0,
            "bundlePath": bundle.bundleURL.path,
            "version": bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            "build": bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            "downloads": (isolated ? sandbox.appendingPathComponent("Downloads") : home.appendingPathComponent("Downloads")).path,
            "data": (isolated ? sandbox.appendingPathComponent("Data") : home.appendingPathComponent("Library/Application Support/SiloWell/DownloadsAutomation")).path,
            "temporary": isolated ? sandbox.appendingPathComponent("Temp").path : "system",
            "appsRoots": configuration.isAppsRealInventoryReview
                ? AppsInventoryRoots.realLocations().map(\.path)
                : (isolated ? AppsInventoryRoots.locations(isTestMode: true, sandboxRoot: sandbox).map(\.path) : []),
            "engine": engine.path, "managedCategoryCount": categories.count
        ]
        return try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    }
}
