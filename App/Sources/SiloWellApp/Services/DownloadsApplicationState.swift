import Combine
import Foundation

enum SiloWellMainSection: Hashable {
    case downloads
    case apps
    case homebrew
    case appearance
}

enum SiloWellMenuScreen: Equatable {
    case home
    case settings
    case appearance
}

enum DownloadsMenuStatus: Equatable {
    case unavailable
    case processing
    case waiting
    case failed
    case disabled

    func title(locale: Locale) -> String {
        return switch self {
        case .unavailable: SiloWellLocalization.text("menu.status.unavailable", locale: locale)
        case .processing: SiloWellLocalization.text("menu.status.processing", locale: locale)
        case .waiting: SiloWellLocalization.text("menu.status.waiting", locale: locale)
        case .failed: SiloWellLocalization.text("menu.status.failed", locale: locale)
        case .disabled: SiloWellLocalization.text("menu.status.disabled", locale: locale)
        }
    }

    var title: String { title(locale: Locale(identifier: "ru")) }

    var symbol: String {
        switch self {
        case .unavailable, .failed: "exclamationmark.triangle.fill"
        case .processing: "arrow.triangle.2.circlepath"
        case .waiting: "checkmark.circle.fill"
        case .disabled: "pause.circle"
        }
    }

    var isError: Bool {
        self == .unavailable || self == .failed
    }
}

enum DownloadsSidebarSubtab: String, Equatable, CaseIterable {
    case files
    case history
    case duplicates
}

@MainActor
final class DownloadsApplicationState: ObservableObject {
    let context: DownloadsRuntimeContext?
    @Published var selectedMainSection: SiloWellMainSection? = .downloads
    @Published var selectedDownloadsSubtab: DownloadsSidebarSubtab = .files
    @Published var isDownloadsSubmenuExpanded: Bool = true
    @Published var downloadsFilesCount: Int = 0
    @Published var downloadsHistoryCount: Int = 0
    @Published var downloadsDuplicatesCount: Int = 0
    @Published private(set) var menuScreen: SiloWellMenuScreen = .home
    let sandboxWatcher: SandboxWatcher?
    let liveDownloadsWatcher: SandboxWatcher?
    let appsInventory: AppsInventoryModel?
    let isUIDesignPreview: Bool
    private let allowsLiveAutomaticSorting: Bool

    private var watcherSubscription: AnyCancellable?

    var activeWatcher: SandboxWatcher? {
        guard let context else { return nil }
        return context.isIsolatedTest ? sandboxWatcher : liveDownloadsWatcher
    }

    var menuStatus: DownloadsMenuStatus {
        guard context != nil, let watcher = activeWatcher else { return .unavailable }
        if watcher.isMonitoring {
            return watcher.sortingInProgress ? .processing : .waiting
        }
        if watcher.automaticSortingEnabled || watcher.sortingInProgress { return .failed }
        return .disabled
    }

    var statusText: String {
        guard let context, let watcher = activeWatcher else {
            return "Ошибка · безопасная конфигурация недоступна"
        }
        if watcher.sortingInProgress, let filename = watcher.processingFilename { return "Сортировка · \(filename)" }
        if watcher.isMonitoring { return "Включено · наблюдение активно" }
        if watcher.automaticSortingEnabled { return "Ошибка · наблюдатель не запущен" }
        return context.isIsolatedTest ? "Выключено · тестовая песочница" : "Выключено"
    }

    var menuSymbol: String {
        guard let watcher = activeWatcher else { return "exclamationmark.triangle" }
        if watcher.isMonitoring { return "arrow.down.circle.fill" }
        if watcher.automaticSortingEnabled { return "exclamationmark.triangle" }
        return "arrow.down.circle"
    }

    init(context: DownloadsRuntimeContext?, appsRealInventoryReview: Bool = false,
         appsSyntheticReview: Bool = false,
         isUIDesignPreview: Bool = false,
         allowsLiveAutomaticSorting: Bool? = nil) {
        self.context = context
        self.isUIDesignPreview = isUIDesignPreview
        self.allowsLiveAutomaticSorting = allowsLiveAutomaticSorting ?? (context?.isIsolatedTest == true)
        guard let context else {
            sandboxWatcher = nil
            liveDownloadsWatcher = nil
            appsInventory = nil
            return
        }

        appsInventory = AppsInventoryModel(
            isTestMode: context.isIsolatedTest,
            sandboxRoot: context.sandboxRoot,
            appsRealInventoryReview: appsRealInventoryReview,
            appsSyntheticReview: appsSyntheticReview
        )

        let isolatedContext: DownloadsRuntimeContext?
        if context.isIsolatedTest {
            isolatedContext = context
        } else {
            isolatedContext = try? DownloadsRuntimeContext.isolatedTest(
                projectRoot: context.projectRoot,
                sorterScript: context.sorterScript
            )
        }

        let sandbox = SandboxWatcher(
            downloadsDirectory: isolatedContext?.downloadsDirectory ?? URL(fileURLWithPath: "/"),
            sorterScript: isolatedContext?.sorterScript ?? context.sorterScript,
            dataDirectory: isolatedContext?.dataDirectory ?? URL(fileURLWithPath: "/"),
            projectRoot: isolatedContext?.projectRoot ?? context.projectRoot,
            preferences: IsolatedDownloadsPreferenceStore()
        )
        sandboxWatcher = sandbox

        if context.isIsolatedTest {
            // In test mode there is no second watcher and no access to live preferences.
            liveDownloadsWatcher = sandbox
        } else {
            liveDownloadsWatcher = SandboxWatcher(
                downloadsDirectory: context.downloadsDirectory,
                sorterScript: context.sorterScript,
                dataDirectory: context.dataDirectory,
                projectRoot: context.projectRoot,
                runtimeContext: context,
                realDownloadsMode: true,
                preferences: UserDefaults.standard,
                allowsAutomaticSorting: self.allowsLiveAutomaticSorting
            )
        }

        if let watcher = context.isIsolatedTest ? sandboxWatcher : liveDownloadsWatcher {
            watcherSubscription = watcher.objectWillChange.sink { [weak self] _ in
                self?.objectWillChange.send()
            }
            if watcher.automaticSortingEnabled { watcher.start() }
        }
    }

    func setAutomaticSorting(_ enabled: Bool) {
        guard let watcher = activeWatcher else { return }
        guard !enabled || !watcher.realDownloadsMode || allowsLiveAutomaticSorting else { return }
        watcher.automaticSortingEnabled = enabled
        if enabled { watcher.start() } else { watcher.stop() }
    }

    func showAppearanceSettings() {
        selectedMainSection = .appearance
    }

    func showMenuAppearanceSettings() {
        menuScreen = .appearance
    }

    func showMenuSettings() {
        menuScreen = .settings
    }

    func showMenuHome() {
        menuScreen = .home
    }

    func mainWindowDidClose() {
        // The menu bar app owns the watcher for its entire process lifetime.
    }

    func stopForApplicationTermination() {
        guard let watcher = activeWatcher else { return }
        watcher.automaticSortingEnabled = false
        watcher.stop()
        if let sandboxWatcher, sandboxWatcher !== watcher {
            sandboxWatcher.automaticSortingEnabled = false
            sandboxWatcher.stop()
        }
    }
}
