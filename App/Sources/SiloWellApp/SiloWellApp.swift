import SwiftUI
import AppKit
import Combine
import os

private enum UserDefaultsMigrationDiagnostics {
    static let logger = Logger(subsystem: "com.silowell.app", category: "UserDefaultsMigration")
}

@MainActor
final class SiloWellAppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private weak var appState: DownloadsApplicationState?
    private var appearanceSettings: AppearanceSettings?
    private var languageSettings: LanguageSettings?
    private var loginItemSettings: LoginItemSettingsModel?
    private var launchAdmission: SiloWellInstanceAcquisition?
    private var instanceLease: SiloWellInstanceLease?
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private var appStateSubscription: AnyCancellable?
    private var languageSubscription: AnyCancellable?
    private var localPopoverEventMonitor: Any?
    private var globalPopoverEventMonitor: Any?
    private var escapePopoverEventMonitor: Any?

    func configure(
        appState: DownloadsApplicationState,
        appearanceSettings: AppearanceSettings,
        languageSettings: LanguageSettings,
        loginItemSettings: LoginItemSettingsModel,
        launchAdmission: SiloWellInstanceAcquisition
    ) {
        self.appState = appState
        self.appearanceSettings = appearanceSettings
        self.languageSettings = languageSettings
        self.loginItemSettings = loginItemSettings
        self.launchAdmission = launchAdmission
        if case .acquired(let lease) = launchAdmission {
            instanceLease = lease
        }
        appStateSubscription = appState.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateStatusItem() }
        }
        languageSubscription = languageSettings.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.updateStatusItem() }
        }
    }

    func configure(
        appState: DownloadsApplicationState,
        appearanceSettings: AppearanceSettings,
        loginItemSettings: LoginItemSettingsModel,
        launchAdmission: SiloWellInstanceAcquisition
    ) {
        configure(appState: appState, appearanceSettings: appearanceSettings,
                  languageSettings: LanguageSettings(isIsolatedTest: true),
                  loginItemSettings: loginItemSettings, launchAdmission: launchAdmission)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        switch launchAdmission {
        case .alreadyRunning(let processIdentifier):
            if let processIdentifier,
               let runningInstance = NSRunningApplication(processIdentifier: processIdentifier) {
                runningInstance.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
            }
            NSApplication.shared.setActivationPolicy(.prohibited)
            NSApplication.shared.terminate(nil)
            return
        case .failed(let message):
            let alert = NSAlert()
            alert.messageText = SiloWellLocalization.text("app.launchFailed", locale: languageSettings?.locale ?? .autoupdatingCurrent)
            alert.informativeText = SiloWellLocalization.message(message, locale: languageSettings?.locale ?? .autoupdatingCurrent)
            alert.alertStyle = .critical
            alert.runModal()
            NSApplication.shared.setActivationPolicy(.prohibited)
            NSApplication.shared.terminate(nil)
            return
        case .acquired:
            break
        case .none:
            NSApplication.shared.terminate(nil)
            return
        }

        guard let appState, let appearanceSettings, let languageSettings, let loginItemSettings else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(togglePopover(_:))
        item.button?.toolTip = "SiloWell — сортировка загрузок"
        statusItem = item

        let menuPopover = NSPopover()
        menuPopover.behavior = .transient
        menuPopover.animates = true
        menuPopover.delegate = self
        let hostingController = NSHostingController(
            rootView: SiloWellMenuContent(appState: appState)
                .environmentObject(appearanceSettings)
                .environmentObject(languageSettings)
                .environmentObject(loginItemSettings)
                .environment(\.locale, languageSettings.locale)
                .tint(appearanceSettings.palette.primary)
                .preferredColorScheme(appearanceSettings.appearanceMode.colorScheme)
        )
        hostingController.sizingOptions = [.preferredContentSize]
        menuPopover.contentViewController = hostingController
        popover = menuPopover
        updateStatusItem()
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem?.button, let popover else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            if let window = popover.contentViewController?.view.window {
                SiloWellCompactPopoverWindowPolicy.configure(window)
            }
        }
    }

    func popoverWillShow(_ notification: Notification) {
        guard let window = popover?.contentViewController?.view.window else { return }
        SiloWellCompactPopoverWindowPolicy.configure(window)
        installPopoverEventMonitors()
    }

    func popoverDidClose(_ notification: Notification) {
        removePopoverEventMonitors()
    }

    private func installPopoverEventMonitors() {
        removePopoverEventMonitors()

        let mouseDownEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localPopoverEventMonitor = NSEvent.addLocalMonitorForEvents(matching: mouseDownEvents) { [weak self] event in
            guard let self, self.shouldClosePopover(for: event.window) else { return event }
            DispatchQueue.main.async { [weak self] in self?.closePopoverFromOutsideClick() }
            return event
        }
        globalPopoverEventMonitor = NSEvent.addGlobalMonitorForEvents(matching: mouseDownEvents) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.closePopoverFromOutsideClick() }
        }

        escapePopoverEventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53,
                  let self,
                  let popoverWindow = self.popover?.contentViewController?.view.window,
                  SiloWellPopoverEventPolicy.shouldCloseForEscape(
                    keyCode: event.keyCode,
                    eventWindow: event.window,
                    popoverWindow: popoverWindow
                  ) else { return event }
            DispatchQueue.main.async { [weak self] in self?.popover?.performClose(nil) }
            return nil
        }
    }

    private func shouldClosePopover(for eventWindow: NSWindow?) -> Bool {
        guard let popover, popover.isShown,
              let popoverWindow = popover.contentViewController?.view.window else { return false }
        return SiloWellPopoverEventPolicy.shouldClose(
            for: eventWindow,
            popoverWindow: popoverWindow,
            statusItemWindow: statusItem?.button?.window
        )
    }

    private func closePopoverFromOutsideClick() {
        guard let popover, popover.isShown else { return }
        popover.performClose(nil)
    }

    private func removePopoverEventMonitors() {
        if let localPopoverEventMonitor {
            NSEvent.removeMonitor(localPopoverEventMonitor)
            self.localPopoverEventMonitor = nil
        }
        if let globalPopoverEventMonitor {
            NSEvent.removeMonitor(globalPopoverEventMonitor)
            self.globalPopoverEventMonitor = nil
        }
        if let escapePopoverEventMonitor {
            NSEvent.removeMonitor(escapePopoverEventMonitor)
            self.escapePopoverEventMonitor = nil
        }
    }

    private func updateStatusItem() {
        guard let button = statusItem?.button, let appState else { return }
        button.image = SiloWellBranding.statusItemImage()
            ?? NSImage(systemSymbolName: appState.menuSymbol, accessibilityDescription: "SiloWell")
        button.contentTintColor = nil
        button.image?.isTemplate = false
        button.toolTip = SiloWellLocalization.text("menu.tooltip", locale: languageSettings?.locale ?? .autoupdatingCurrent)
    }

    func applicationWillTerminate(_ notification: Notification) {
        removePopoverEventMonitors()
        appState?.stopForApplicationTermination()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

enum SiloWellCompactPopoverWindowPolicy {
    static let collectionBehavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    static let cornerRadius: CGFloat = 14

    static func configure(_ window: NSWindow) {
        window.collectionBehavior.formUnion(collectionBehavior)
        window.isOpaque = false
        window.backgroundColor = .clear
        if let contentView = window.contentViewController?.view {
            contentView.wantsLayer = true
            contentView.layer?.cornerRadius = cornerRadius
            contentView.layer?.masksToBounds = true
        }
    }
}

enum SiloWellPopoverEventPolicy {
    static let escapeKeyCode: UInt16 = 53

    static func shouldClose(for eventWindow: NSWindow?, popoverWindow: NSWindow, statusItemWindow: NSWindow?) -> Bool {
        if eventWindow === popoverWindow { return false }
        if let statusItemWindow, eventWindow === statusItemWindow { return false }
        if let eventWindow, popoverWindow.childWindows?.contains(where: { $0 === eventWindow }) == true { return false }
        return true
    }

    static func shouldCloseForEscape(keyCode: UInt16, eventWindow: NSWindow?, popoverWindow: NSWindow) -> Bool {
        keyCode == escapeKeyCode && eventWindow === popoverWindow
    }
}

struct SiloWellApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: SiloWellAppDelegate
    @StateObject private var appState: DownloadsApplicationState
    @StateObject private var appearanceSettings: AppearanceSettings
    @StateObject private var languageSettings: LanguageSettings
    @StateObject private var loginItemSettings: LoginItemSettingsModel
    private let launchAdmission: SiloWellInstanceAcquisition

    init() {
        let configuration = try? SiloWellLaunchConfiguration.current.get()
        let isTestMode = configuration?.isIsolatedTest ?? true
        let mode: SiloWellInstanceMode = isTestMode
            ? .isolatedTest
            : .regular
        var admission: SiloWellInstanceAcquisition
        if let configuration {
            admission = SiloWellInstanceLease.acquire(mode: mode, projectRoot: configuration.projectRoot)
        } else {
            admission = .failed("Безопасная конфигурация запуска недоступна.")
        }

        var selectedRegularDataDirectory: URL?
        if let configuration, !configuration.isIsolatedTest,
           case .acquired(let instanceLease) = admission {
            let support = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
            let roots = DownloadsStorageBootstrap.storageRoots(applicationSupport: support)
            let backupRoot = roots.silowell.deletingLastPathComponent()
                .appendingPathComponent("DownloadsAutomation-PreCutoverBackup", isDirectory: true)
            let preparationRecordURL = roots.silowell.deletingLastPathComponent()
                .appendingPathComponent("DownloadsMigrationCutover/Prepared.json")
            let safetyGate = ProductionDownloadsMigrationSafetyGate(instanceLease: instanceLease)
            let bootstrap = DownloadsStorageBootstrap(instanceLease: instanceLease)
            switch bootstrap.resolve(
                legacyRoot: roots.legacy,
                silowellRoot: roots.silowell,
                intent: configuration.requestsDownloadsStorageCutover ? .controlledCutover : .ordinaryLaunch,
                safetyGate: safetyGate,
                sourceComparison: {
                    guard let bootSession = try? OfflineDownloadsCutoverCommand.systemBootSession() else {
                        return .strict
                    }
                    return OfflineDownloadsCutoverCoordinator.sourceComparisonForOrdinaryLaunch(
                        roots: roots,
                        backupRoot: backupRoot,
                        preparationRecordURL: preparationRecordURL,
                        currentBootSession: bootSession
                    )
                }
            ) {
            case .selected(let directory):
                selectedRegularDataDirectory = directory
            case .blocked(let messageKey):
                // A denied or ambiguous cutover must be admitted as a failed
                // launch so appState receives no context and cannot make watchers.
                admission = .failed(messageKey)
            }
        }

        // The migration runs only under com.silowell.app in regular mode and
        // precedes settings and DownloadsApplicationState initialization. A
        // failed controlled cutover is isolated from live UserDefaults as well.
        let migrationOutcome = UserDefaultsMigrationBootstrap.prepare(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            isIsolatedTest: isTestMode || !admission.permitsLaunch,
            openLegacyDomain: { try UserDefaultsMigrationBootstrap.openLegacyDefaultsDomain() },
            openDestination: { UserDefaults.standard }
        )
        switch migrationOutcome.status {
        case .failed:
            UserDefaultsMigrationDiagnostics.logger.error(
                "Could not read the legacy preferences domain; live automatic sorting is disabled."
            )
        case .legacyDomainAbsent:
            UserDefaultsMigrationDiagnostics.logger.info(
                "The legacy preferences domain is absent; no migration was performed."
            )
        case .migrated, .unchanged, .inactive:
            break
        }
        if let report = migrationOutcome.report, !report.cosmeticIssues.isEmpty {
            UserDefaultsMigrationDiagnostics.logger.warning(
                "Unsupported cosmetic preference values were preserved; safe defaults will be used where needed."
            )
        }
        if !migrationOutcome.allowsLiveAutomaticSorting,
           migrationOutcome.status != .failed {
            UserDefaultsMigrationDiagnostics.logger.error(
                "The Downloads Undo guard could not be confirmed; live automatic sorting is disabled."
            )
        }
        launchAdmission = admission

        let context = admission.runtimeContext {
            try DownloadsRuntimeContext.launch(
                configuration: configuration,
                regularDataDirectory: selectedRegularDataDirectory
            )
        }
        let state = DownloadsApplicationState(
            context: context,
            appsRealInventoryReview: configuration?.isAppsRealInventoryReview ?? false,
            appsSyntheticReview: configuration?.isAppsSyntheticReview ?? false,
            allowsLiveAutomaticSorting: migrationOutcome.allowsLiveAutomaticSorting
        )
        let settings = AppearanceSettings(isIsolatedTest: mode == .isolatedTest || !admission.permitsLaunch)
        let language = LanguageSettings(isIsolatedTest: mode == .isolatedTest || !admission.permitsLaunch)
        let loginSettings = LoginItemSettingsModel(
            isTestMode: isTestMode || context == nil,
            bundleURL: Bundle.main.bundleURL,
            bundleIdentifier: Bundle.main.bundleIdentifier
        )
        _appState = StateObject(wrappedValue: state)
        _appearanceSettings = StateObject(wrappedValue: settings)
        _languageSettings = StateObject(wrappedValue: language)
        _loginItemSettings = StateObject(wrappedValue: loginSettings)
        appDelegate.configure(appState: state, appearanceSettings: settings, languageSettings: language, loginItemSettings: loginSettings, launchAdmission: admission)
    }

    var body: some Scene {
        Window("SiloWell", id: "main") {
            ContentView(appState: appState)
                .environmentObject(appearanceSettings)
                .environmentObject(languageSettings)
                .environment(\.locale, languageSettings.locale)
                .tint(appearanceSettings.palette.primary)
                .preferredColorScheme(appearanceSettings.appearanceMode.colorScheme)
        }
        .defaultSize(width: 920, height: 700)
        Window(SiloWellLocalization.text("existing.title", locale: languageSettings.locale), id: "existing-downloads") {
            if let context = appState.context, let watcher = appState.activeWatcher {
                ExistingDownloadsView(context: context, watcher: watcher)
                    .environment(\.locale, languageSettings.locale)
                    .tint(appearanceSettings.palette.primary)
                    .preferredColorScheme(appearanceSettings.appearanceMode.colorScheme)
            }
        }
        .defaultSize(width: 760, height: 580)

    }
}

struct SiloWellMenuContent: View {
    @ObservedObject var appState: DownloadsApplicationState
    @EnvironmentObject private var appearanceSettings: AppearanceSettings
    @EnvironmentObject private var languageSettings: LanguageSettings
    @EnvironmentObject private var loginItemSettings: LoginItemSettingsModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var watcher: SandboxWatcher? { appState.activeWatcher }
    private var status: DownloadsMenuStatus { appState.menuStatus }
    private var menuBackground: SiloWellMenuBackground { appearanceSettings.menuBackground }
    private var menuColorScheme: ColorScheme {
        menuBackground.colorScheme(matching: colorScheme, mode: appearanceSettings.appearanceMode)
    }
    private var menuAccent: Color { menuBackground.accent(for: menuColorScheme, palette: appearanceSettings.palette) }
    private var statusColor: Color {
        switch status {
        case .unavailable, .failed: .red
        case .waiting, .processing: .green
        case .disabled: .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            switch appState.menuScreen {
            case .home:
                header
                sortingControl
                actions
            case .settings:
                compactSettingsScreen
            case .appearance:
                compactSettingsScreen
            }
        }
        .padding(18)
        .frame(width: 360, alignment: .leading)
        .modifier(OptionalExistingDownloadsOffer(watcher: watcher))
        .environment(\.colorScheme, menuColorScheme)
        .environment(\.locale, languageSettings.locale)
        .tint(menuAccent)
        .background {
            SiloWellMenuMaterialSurface(
                material: appearanceSettings.menuMaterial,
                backgroundColor: menuBackground.background(for: menuColorScheme, palette: appearanceSettings.palette),
                styleTint: appearanceSettings.menuMaterial.tint(for: menuColorScheme, palette: appearanceSettings.palette),
                colorScheme: menuColorScheme,
                appearanceMode: appearanceSettings.appearanceMode,
                transparency: appearanceSettings.menuTransparency,
                reduceTransparency: reduceTransparency
            )
            .clipShape(RoundedRectangle(cornerRadius: SiloWellCompactPopoverWindowPolicy.cornerRadius, style: .continuous))
        }
    }

    private var compactSettingsScreen: some View {
        VStack(alignment: .leading, spacing: 14) {
            menuBackButton
            VStack(alignment: .leading, spacing: 3) {
                Text(SiloWellLocalization.text("compact.settingsTitle", locale: languageSettings.locale))
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(SiloWellLocalization.text("compact.settingsSubtitle", locale: languageSettings.locale))
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.secondary)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    loginItemControl
                    languageSettingsRow

                    Text(SiloWellLocalization.text("appearance.title", locale: languageSettings.locale))
                        .font(.system(.headline, design: .rounded, weight: .semibold))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 8)

                    VStack(spacing: 2) {
                        appearancePickerRow("appearance.palette") {
                            Picker(SiloWellLocalization.text("appearance.palette", locale: languageSettings.locale), selection: $appearanceSettings.palette) {
                                ForEach(SiloWellPalette.allCases) { palette in
                                    Text(palette.name(locale: languageSettings.locale)).tag(palette)
                                }
                            }
                            .labelsHidden()
                        }
                        appearancePickerRow("appearance.background") {
                            Picker(SiloWellLocalization.text("appearance.background", locale: languageSettings.locale), selection: $appearanceSettings.menuBackground) {
                                ForEach(SiloWellMenuBackground.allCases) { background in
                                    Text(background.name(locale: languageSettings.locale)).tag(background)
                                }
                            }
                            .labelsHidden()
                        }
                        appearancePickerRow("appearance.material") {
                            Picker(SiloWellLocalization.text("appearance.material", locale: languageSettings.locale), selection: $appearanceSettings.menuMaterial) {
                                ForEach(SiloWellMenuMaterial.allCases) { material in
                                    Text(material.name(locale: languageSettings.locale)).tag(material)
                                }
                            }
                            .labelsHidden()
                        }
                        VStack(alignment: .leading, spacing: 7) {
                            Text(SiloWellLocalization.text("appearance.mode", locale: languageSettings.locale))
                                .font(.system(.subheadline, design: .rounded))
                                .foregroundStyle(.primary)
                            Picker(SiloWellLocalization.text("appearance.mode", locale: languageSettings.locale), selection: $appearanceSettings.appearanceMode) {
                                ForEach(SiloWellAppearanceMode.allCases) { mode in
                                    Text(mode.name(locale: languageSettings.locale)).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(SiloWellLocalization.text("appearance.glassTransparency", locale: languageSettings.locale))
                                    .font(.system(.subheadline, design: .rounded))
                                Spacer()
                                Text("\(Int(appearanceSettings.menuTransparency.rounded()))%")
                                    .font(.system(.caption, design: .rounded, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: $appearanceSettings.menuTransparency, in: 0...AppearanceSettings.maximumMenuTransparency)
                                .accessibilityLabel(SiloWellLocalization.text("appearance.glassTransparency", locale: languageSettings.locale))
                                .accessibilityValue(String(format: SiloWellLocalization.text("menu.opacity.value", locale: languageSettings.locale), locale: languageSettings.locale, Int(appearanceSettings.menuTransparency.rounded())))
                                .accessibilityHint(SiloWellLocalization.text("appearance.glassHint", locale: languageSettings.locale))
                            HStack {
                                Text(SiloWellLocalization.text("appearance.glassOpaque", locale: languageSettings.locale))
                                Spacer()
                                Text(SiloWellLocalization.text("appearance.glassTransparent", locale: languageSettings.locale))
                            }
                            .font(.system(.caption2, design: .rounded))
                            .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 7)
                    }
                    .pickerStyle(.menu)
                    .controlSize(.small)
                    .padding(8)
                    .background(
                        menuBackground.surface(for: menuColorScheme, palette: appearanceSettings.palette).opacity(0.42),
                        in: RoundedRectangle(cornerRadius: SiloWellCompactPopoverWindowPolicy.cornerRadius, style: .continuous)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: SiloWellCompactPopoverWindowPolicy.cornerRadius, style: .continuous)
                            .strokeBorder(panelBorder, lineWidth: 1)
                    }

                    Divider().padding(.vertical, 5)
                    quitMenuAction
                }
            }
            .frame(maxHeight: 520)
        }
    }

    private var menuBackButton: some View {
        HStack {
            Button {
                appState.showMenuHome()
            } label: {
                Label(SiloWellLocalization.text("compact.back", locale: languageSettings.locale), systemImage: "chevron.left")
                    .font(.system(.subheadline, design: .rounded, weight: .medium))
                    .foregroundStyle(menuAccent)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(SiloWellLocalization.text("compact.backToMenu", locale: languageSettings.locale))
            Spacer(minLength: 0)
        }
    }

    private var languageSettingsRow: some View {
        VStack(spacing: 2) {
            compactPickerRow("language.title") {
                Picker(SiloWellLocalization.text("language.title", locale: languageSettings.locale), selection: $languageSettings.language) {
                    ForEach(InterfaceLanguage.allCases) { language in
                        Text(language.displayName(locale: languageSettings.locale)).tag(language)
                    }
                }
                .labelsHidden()
                .accessibilityLabel(SiloWellLocalization.text("language.title", locale: languageSettings.locale))
            }
        }
        .pickerStyle(.menu)
        .controlSize(.small)
        .padding(8)
        .background(
            menuBackground.surface(for: menuColorScheme, palette: appearanceSettings.palette).opacity(0.42),
            in: RoundedRectangle(cornerRadius: SiloWellCompactPopoverWindowPolicy.cornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: SiloWellCompactPopoverWindowPolicy.cornerRadius, style: .continuous)
                .strokeBorder(panelBorder, lineWidth: 1)
        }
    }

    private var loginItemControl: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("Запускать при входе в macOS", isOn: Binding(
                get: { loginItemSettings.isEnabled },
                set: { loginItemSettings.setEnabled($0) }
            ))
            .disabled(!loginItemSettings.isAvailable)
            .accessibilityHint(loginItemSettings.localizedStatusMessage(locale: languageSettings.locale))
            Text(loginItemSettings.localizedStatusMessage(locale: languageSettings.locale))
                .font(.system(.caption, design: .rounded))
                .foregroundStyle(loginItemSettings.status == .requiresApproval ? .orange : .secondary)
            if let message = loginItemSettings.localizedErrorMessage(locale: languageSettings.locale) {
                Text(message)
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .onAppear { loginItemSettings.refresh() }
    }

    private var quitMenuAction: some View {
        MenuActionButton(
            title: SiloWellLocalization.text("compact.quit", locale: languageSettings.locale),
            systemImage: "power",
            accent: menuAccent,
            isDestructive: true
        ) {
            NSApplication.shared.terminate(nil)
        }
    }

    private var panelBorder: Color {
        appearanceSettings.menuMaterial.border(
            for: menuColorScheme,
            increaseContrast: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        )
    }

    private func appearancePickerRow<PickerContent: View>(
        _ titleKey: String,
        @ViewBuilder picker: () -> PickerContent
    ) -> some View {
        HStack(spacing: 8) {
            Text(SiloWellLocalization.text(titleKey, locale: languageSettings.locale))
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            picker()
                .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .accessibilityElement(children: .contain)
    }

    private func compactPickerRow<PickerContent: View>(
        _ titleKey: String,
        @ViewBuilder picker: () -> PickerContent
    ) -> some View {
        HStack(spacing: 8) {
            Text(SiloWellLocalization.text(titleKey, locale: languageSettings.locale))
                .font(.system(.subheadline, design: .rounded))
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            picker().fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Group {
                if let image = SiloWellBranding.image(size: NSSize(width: 42, height: 42)) {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                } else {
                    Image(systemName: "arrow.down.to.line.compact")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(menuAccent)
                        .frame(width: 42, height: 42)
                        .background(menuAccent.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .frame(width: 42, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text("SiloWell")
                    .font(.system(.title3, design: .rounded, weight: .semibold))
                    .foregroundStyle(.primary)
                Text("Автоматическая сортировка загрузок")
                    .font(.system(.caption, design: .rounded))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if appState.context?.isIsolatedTest == true {
                Text("ТЕСТ")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(menuAccent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(menuAccent.opacity(0.12), in: Capsule())
                    .accessibilityLabel("Тестовая песочница")
            }
        }
    }

    private var sortingControl: some View {
        HStack(spacing: 10) {
            Text("Автоматическая сортировка")
                .font(.system(.subheadline, design: .rounded, weight: .semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Toggle("Автоматическая сортировка", isOn: Binding(
                get: { watcher?.automaticSortingEnabled ?? false },
                set: { appState.setAutomaticSorting($0) }
            ))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(watcher == nil)
            .accessibilityLabel("Автоматическая сортировка")
            .accessibilityHint("Сортирует только новые завершённые загрузки. Состояние: \(status.title(locale: languageSettings.locale))")
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
                .accessibilityLabel("Состояние: \(status.title(locale: languageSettings.locale))")
                .accessibilityAddTraits(.updatesFrequently)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(menuBackground.surface(for: menuColorScheme, palette: appearanceSettings.palette).opacity(0.42), in: RoundedRectangle(cornerRadius: SiloWellCompactPopoverWindowPolicy.cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: SiloWellCompactPopoverWindowPolicy.cornerRadius, style: .continuous)
                .strokeBorder(panelBorder, lineWidth: 1)
        }
        .accessibilityElement(children: .contain)
    }

    private var actions: some View {
        VStack(spacing: 2) {
            MenuActionButton(title: SiloWellLocalization.text("compact.openApp", locale: languageSettings.locale), systemImage: "macwindow", accent: menuAccent) {
                SiloWellMainWindowOpening.openAndFocus(
                    openWindow: { openWindow(id: "main") },
                    scheduleFocus: { focus in
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: focus)
                    },
                    focusWindow: {
                        NSApplication.shared.activate(ignoringOtherApps: true)
                        SiloWellMainWindowOpening.mainWindow(in: NSApplication.shared.windows)?.makeKeyAndOrderFront(nil)
                    }
                )
            }
            MenuActionButton(title: SiloWellLocalization.text("compact.settings", locale: languageSettings.locale), systemImage: "gearshape", accent: menuAccent) {
                appState.showMenuSettings()
            }
            if let context = appState.context {
                MenuActionButton(title: SiloWellLocalization.text("compact.openDownloads", locale: languageSettings.locale), systemImage: "folder", accent: menuAccent) {
                    NSWorkspace.shared.open(context.downloadsDirectory)
                }
            }
            Divider().padding(.vertical, 5)
            quitMenuAction
        }
    }
}

enum SiloWellMainWindowOpening {
    static func openAndFocus(
        openWindow: () -> Void,
        scheduleFocus: (@escaping () -> Void) -> Void,
        focusWindow: @escaping () -> Void
    ) {
        openWindow()
        scheduleFocus(focusWindow)
    }

    static func mainWindow(in windows: [NSWindow]) -> NSWindow? {
        windows.first { $0.title == "SiloWell" && $0.styleMask.contains(.titled) }
    }
}


struct SiloWellMainWindowBackdrop: View {
    let material: SiloWellMenuMaterial
    let background: Color
    let tint: Color
    let transparency: Double
    let colorScheme: ColorScheme
    let appearanceMode: SiloWellAppearanceMode
    let reduceTransparency: Bool

    var body: some View {
        ZStack {
            SiloWellMenuMaterialSurface(
                material: material,
                backgroundColor: background,
                styleTint: tint,
                colorScheme: colorScheme,
                appearanceMode: appearanceMode,
                transparency: transparency,
                reduceTransparency: reduceTransparency
            )
            MainWindowTransparencyConfigurator()
                .frame(width: 0, height: 0)
        }
        .accessibilityHidden(true)
    }
}

private struct MainWindowTransparencyConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { MainWindowConfigurationView() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

enum SiloWellMainWindowPolicy {
    static func configure(_ window: NSWindow) {
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.backgroundColor = NSColor.clear.cgColor
    }
}

private final class MainWindowConfigurationView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, window.styleMask.contains(.titled) else { return }
        SiloWellMainWindowPolicy.configure(window)
    }
}

private struct SiloWellMenuMaterialSurface: View {
    let material: SiloWellMenuMaterial
    let backgroundColor: Color
    let styleTint: Color
    let colorScheme: ColorScheme
    let appearanceMode: SiloWellAppearanceMode
    let transparency: Double
    let reduceTransparency: Bool

    private var backgroundTintOpacity: Double { AppearanceSettings.glassTintOpacity(for: transparency) }
    private var visualEffectMaterial: NSVisualEffectView.Material {
        material.visualEffectMaterial
    }

    var body: some View {
        ZStack {
            if !AppearanceSettings.nativeGlassAllowed(reduceTransparency: reduceTransparency) {
                backgroundColor
            } else {
                AppKitVisualEffectBackground(
                    material: visualEffectMaterial,
                    appearanceName: SiloWellAppearanceStyle.resolve(mode: appearanceMode, systemColorScheme: colorScheme).nativeAppearanceName
                )
                backgroundColor.opacity(backgroundTintOpacity)
                styleTint.opacity((material == .smokedGlass ? 0.32 : 0.13) * backgroundTintOpacity)
                if material == .crystalGlass {
                    LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0.02), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .opacity(1 - backgroundTintOpacity)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct AppKitVisualEffectBackground: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let appearanceName: NSAppearance.Name?

    private var nativeAppearance: NSAppearance? {
        appearanceName.flatMap { NSAppearance(named: $0) }
    }

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = nativeAppearance
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = .behindWindow
        nsView.state = .active
        nsView.appearance = nativeAppearance
    }
}

private struct MenuActionButton: View {
    let title: String
    let systemImage: String
    let accent: Color
    var isDestructive = false
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isFocused: Bool
    @State private var isHovered = false

    private var isHighlighted: Bool { isHovered || isFocused }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isDestructive ? Color.secondary : accent)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(.subheadline, design: .rounded))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($isFocused)
        .background(
            isHighlighted ? accent.opacity(0.16) : .clear,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(accent.opacity(isFocused ? 0.8 : 0), lineWidth: 1.5)
        }
        .onHover { isHovered = $0 }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHighlighted)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isButton)
    }
}
