import SwiftUI
import CoreText
import AppKit

struct ContentView: View {
    @ObservedObject var appState: DownloadsApplicationState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var hoveredNavigationSection: SiloWellMainSection?

    private var usesScreenshotLayout: Bool {
        appState.context?.isIsolatedTest == false || appState.isUIDesignPreview
    }

    var body: some View {
        Group {
            if usesScreenshotLayout {
                screenshotDesignContent
            } else {
                mainContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                SiloWellGlassWindowBackdrop(material: .hudWindow)
                MainWindowWindowConfigurator()
                    .frame(width: 0, height: 0)
            }
            .ignoresSafeArea()
        }
        .ignoresSafeArea()
        .onDisappear { appState.mainWindowDidClose() }
    }

    private var screenshotDesignContent: some View {
        Group {
            if let context = appState.context {
                EditorialApplicationShell(appState: appState, context: context) {
                    Group {
                        if appState.selectedMainSection == .downloads {
                            DownloadsView(context: context, appState: appState, usesScreenshotLayout: true)
                        } else if appState.selectedMainSection == .apps,
                                  let inventory = appState.appsInventory {
                            AppsView(inventory: inventory, isTestMode: context.isIsolatedTest,
                                     sandboxRoot: context.sandboxRoot,
                                     isAppsSyntheticReview: inventory.isAppsSyntheticReview,
                                     usesScreenshotLayout: true,
                                     initialScope: .applications)
                        } else if appState.selectedMainSection == .homebrew,
                                  let inventory = appState.appsInventory {
                            AppsView(inventory: inventory, isTestMode: context.isIsolatedTest,
                                     sandboxRoot: context.sandboxRoot,
                                     isAppsSyntheticReview: inventory.isAppsSyntheticReview,
                                     usesScreenshotLayout: true,
                                     initialScope: .homebrew)
                        } else if appState.selectedMainSection == .appearance {
                            EditorialSettingsPage(context: context, watcher: appState.activeWatcher)
                        } else {
                            Text("Безопасная конфигурация запуска недоступна")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                Text("Безопасная конфигурация запуска недоступна")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .tint(Color.accentColor)
    }

    private var screenshotNavigation: some View {
        HStack {
            screenshotNavigationItems
            Spacer(minLength: 0)
        }
        .padding(.horizontal, ScreenshotDesignPalette.contentHorizontalInset)
        .padding(.top, 10)
        .padding(.bottom, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ScreenshotDesignPalette.header(colorScheme))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }
    }

    private var screenshotNavigationItems: some View {
        HStack(spacing: 4) {
            screenshotNavigationButton(.downloads, key: "downloads.preview.nav.downloads", symbol: "arrow.down.to.line")
            screenshotNavigationButton(.apps, key: "downloads.preview.nav.apps", symbol: "square.grid.2x2.fill")
            screenshotNavigationButton(.homebrew, key: "downloads.preview.nav.homebrew", symbol: "shippingbox.fill")
            Spacer(minLength: 12)
            screenshotNavigationButton(.appearance, key: "downloads.preview.nav.settings", symbol: "gearshape.fill")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("main.navigation.group")
    }

    private func screenshotNavigationButton(_ section: SiloWellMainSection, key: String, symbol: String) -> some View {
        let selected = appState.selectedMainSection == section
        let hovered = hoveredNavigationSection == section
        let tint = navigationTint(for: section)
        let title = SiloWellLocalization.text(key, locale: locale)
        let identifier = switch section {
        case .downloads: "downloads"
        case .apps: "apps"
        case .homebrew: "homebrew"
        case .appearance: "settings"
        }
        return Button { appState.selectedMainSection = section } label: {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? tint : ScreenshotDesignPalette.muted(colorScheme))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected || hovered ? Color.primary : ScreenshotDesignPalette.muted(colorScheme))
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(ScreenshotNavigationButtonStyle(tint: tint, isSelected: selected, isHovered: hovered, reduceMotion: reduceMotion))
        .onHover { inside in
            guard hovered != inside else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                hoveredNavigationSection = inside ? section : nil
            }
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("main.navigation.\(identifier)")
    }

    private func navigationTint(for section: SiloWellMainSection) -> Color {
        ScreenshotDesignPalette.navigationTint(for: section)
    }

    private var mainContent: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            VStack(alignment: .leading, spacing: 6) {
                sidebarButton(.downloads, title: "Downloads", symbol: "arrow.down.circle", id: "main.sidebar.downloads")
                sidebarButton(.apps, title: "Apps", symbol: "square.grid.2x2", id: "main.sidebar.apps")
                sidebarButton(.homebrew, title: "Homebrew", symbol: "shippingbox", id: "main.sidebar.homebrew")
                sidebarButton(.appearance, title: "Оформление", symbol: "paintpalette", id: "main.sidebar.appearance")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
            .background(Color.clear)
            .accessibilityIdentifier("main.sidebar")
        } detail: {
            Group {
                switch appState.selectedMainSection {
                case .downloads:
                    if let context = appState.context {
                        DownloadsView(context: context, appState: appState)
                    } else {
                        Text("Безопасный запуск Downloads недоступен")
                            .foregroundStyle(.secondary)
                    }
                case .apps:
                    if let context = appState.context, let inventory = appState.appsInventory {
                        AppsView(inventory: inventory, isTestMode: context.isIsolatedTest,
                                 sandboxRoot: context.sandboxRoot,
                                 isAppsSyntheticReview: appState.appsInventory?.isAppsSyntheticReview == true,
                                 initialScope: .applications)
                    } else {
                        Text("Безопасный запуск Downloads недоступен")
                            .foregroundStyle(.secondary)
                    }
                case .homebrew:
                    if let context = appState.context, let inventory = appState.appsInventory {
                        AppsView(inventory: inventory, isTestMode: context.isIsolatedTest,
                                 sandboxRoot: context.sandboxRoot,
                                 isAppsSyntheticReview: appState.appsInventory?.isAppsSyntheticReview == true,
                                 initialScope: .homebrew)
                    } else {
                        Text("Безопасный запуск Downloads недоступен")
                            .foregroundStyle(.secondary)
                    }
                case .appearance:
                    AppearanceSettingsView()
                case nil:
                    Text("Select a section")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
        .background(Color.clear)
    }

    @ViewBuilder
    private var appBrand: some View {
        if usesScreenshotLayout {
            let version = AppVersionMetadata.displayText(from: Bundle.main.infoDictionary ?? [:])
            Text("SiloWell")
                .font(.system(size: 15, weight: .black))
                .tracking(-0.4)
                .foregroundStyle(DownloadsEditorialPalette.ink)
                .help(version ?? "SiloWell")
                .accessibilityValue(Text(verbatim: version ?? ""))
                .accessibilityIdentifier("main.toolbar.brand")
        } else {
            standardAppBrand
        }
    }

    private var standardAppBrand: some View {
        HStack(spacing: 8) {
            Rectangle()
                .fill(ScreenshotDesignPalette.border(colorScheme))
                .frame(width: 1, height: 24)
                .padding(.horizontal, 12)
            Image(nsImage: SiloWellBranding.image(size: NSSize(width: 24, height: 24)) ?? NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text("SiloWell").font(.headline)
            if let version = AppVersionMetadata.displayText(from: Bundle.main.infoDictionary ?? [:]) {
                Text(version)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("main.toolbar.version")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("main.toolbar.brand")
    }

    private func sidebarButton(
        _ section: SiloWellMainSection,
        title: LocalizedStringKey,
        symbol: String,
        id: String
    ) -> some View {
        let isSelected = appState.selectedMainSection == section
        return Button {
            appState.selectedMainSection = section
        } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    isSelected ? Color.accentColor.opacity(0.22) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

}

private struct EditorialApplicationShell<Content: View>: View {
    @ObservedObject var appState: DownloadsApplicationState
    let context: DownloadsRuntimeContext
    let content: Content
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredSection: SiloWellMainSection?
    @State private var hoveredSubtab: DownloadsSidebarSubtab?
    @Namespace private var navigationSelection

    init(
        appState: DownloadsApplicationState,
        context: DownloadsRuntimeContext,
        @ViewBuilder content: () -> Content
    ) {
        self.appState = appState
        self.context = context
        self.content = content()
    }

    private var t: (String) -> String { { SiloWellLocalization.text($0, locale: locale) } }

    private var brandFragment: (large: String, small: String) {
        switch appState.selectedMainSection {
        case .some(.downloads): ("S", "i")
        case .some(.apps): ("L", "o")
        case .some(.homebrew): ("W", "ell")
        case .some(.appearance), .none: ("", "")
        }
    }

    private func editorialWordmark(availableHeight: CGFloat) -> some View {
        let fragment = brandFragment
        let referenceSize = min(132, max(108, availableHeight * 0.175))
        // Balance W width inside the 174pt sidebar so Well never clips or overlaps content.
        let largeSize = referenceSize * (fragment.large == "W" ? 0.68 : 0.86)
        let smallSize: CGFloat = fragment.small == "ell" ? 28 : 38

        let letters = HStack(alignment: .firstTextBaseline, spacing: fragment.large == "W" ? -5 : 2) {
            Text(fragment.large)
                .font(.system(size: largeSize, weight: .black, design: .serif))

            Text(fragment.small)
                .font(.system(size: smallSize, weight: .black, design: .serif))
                .tracking(0.2)
                .offset(x: fragment.large == "W" ? -4 : 0, y: 4)
        }

        let coralFace: some View = Group {
            if let texture = Bundle.module
                .url(forResource: "CoralPaperTexture", withExtension: "png")
                .flatMap(NSImage.init(contentsOf:)) {
                letters
                    .foregroundStyle(Color.clear)
                    .overlay {
                        Image(nsImage: texture)
                            .resizable()
                            .scaledToFill()
                    }
                    .mask(letters)
            } else {
                letters.foregroundStyle(
                    LinearGradient(
                        colors: [
                            Color(red: 0.941, green: 0.322, blue: 0.220),
                            Color(red: 0.882, green: 0.263, blue: 0.165)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            }
        }

        return ZStack {
            // Layered paper-cut 3D extrusion matching the coral handmade paper texture
            letters
                .foregroundStyle(Color(red: 0.42, green: 0.10, blue: 0.05).opacity(0.26))
                .offset(x: 4.5, y: 5.5)
            letters
                .foregroundStyle(Color(red: 0.54, green: 0.14, blue: 0.07).opacity(0.52))
                .offset(x: 3.0, y: 3.5)
            letters
                .foregroundStyle(Color(red: 0.68, green: 0.20, blue: 0.11).opacity(0.82))
                .offset(x: 1.5, y: 1.8)
            // Front coral paper texture face clipped strictly to letter shapes
            coralFace
                .overlay(
                    letters
                        .foregroundStyle(
                            LinearGradient(
                                colors: [Color.white.opacity(0.14), Color.clear, Color.black.opacity(0.10)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .allowsHitTesting(false)
                )
        }
        .shadow(color: Color(red: 0.32, green: 0.08, blue: 0.04).opacity(0.24), radius: 6, x: 3, y: 6)
        .fixedSize()
        .padding(.leading, 14)
        .padding(.bottom, 18)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    @State private var isCloseHovered = false

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                HStack(spacing: 12) {
                    sidebar
                        .frame(width: 186)
                        .frame(maxHeight: .infinity, alignment: .topLeading)
                        .silowellGlassCard(cornerRadius: 18, interactive: false)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .padding(.leading, 12)
                        .padding(.top, 44)
                        .padding(.bottom, 14)
                    content
                        .padding(.top, 44)
                        .padding(.trailing, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // Custom close-only button (minimizing/maximizing disabled; app stays in menu bar)
                Button {
                    if let window = NSApp.keyWindow ?? SiloWellMainWindowOpening.mainWindow(in: NSApp.windows) {
                        window.close()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(isCloseHovered ? Color.white : Color.primary.opacity(0.75))
                        .frame(width: 24, height: 24)
                        .background {
                            if isCloseHovered {
                                Circle()
                                    .fill(Color(nsColor: .systemRed).opacity(0.90))
                                    .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.75))
                            } else {
                                Circle()
                                    .fill(Color.clear)
                                    .silowellGlassCapsule(interactive: false)
                            }
                        }
                        .contentShape(Circle())
                }
                .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.06, pressScale: 0.92, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 12))
                .onHover { isCloseHovered = $0 }
                .padding(.leading, 16)
                .padding(.top, 14)
                .help(locale.language.languageCode?.identifier == "ru" ? "Закрыть окно (приложение останется в меню-баре)" : "Close window (app stays in menu bar)")
                .accessibilityLabel(locale.language.languageCode?.identifier == "ru" ? "Закрыть окно" : "Close window")
                .accessibilityIdentifier("window.customCloseButton")
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .ignoresSafeArea()
        .tint(Color.accentColor)
    }

    private var sidebar: some View {
        let isRussian = locale.language.languageCode?.identifier == "ru"
        return VStack(alignment: .leading, spacing: 7) {
            downloadsSidebarLink
                .zIndex(10)

            downloadsSubmenuContainer(isRussian: isRussian)
                .zIndex(1)

            sidebarLink(.apps, title: t("downloads.preview.nav.apps"), symbol: "square.grid.2x2", id: "apps")
                .zIndex(5)
            sidebarLink(.homebrew, title: t("downloads.preview.nav.homebrew"), symbol: "shippingbox", id: "homebrew")
                .zIndex(5)
            sidebarLink(.appearance, title: t("downloads.preview.nav.settings"), symbol: "gearshape", id: "settings")
                .zIndex(5)

            Spacer(minLength: 12)
            if context.isIsolatedTest {
                if !appState.isUIDesignPreview {
                    Rectangle().fill(DownloadsEditorialPalette.rule).frame(height: 1).padding(.bottom, 2)
                }
                Label(t("downloads.editorial.isolated"), systemImage: "checkmark.shield.fill")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
                    .tracking(0.5)
                    .foregroundStyle(DownloadsEditorialPalette.cobalt)
                    .lineLimit(1)
                    .help(context.downloadsDirectory.path)
                    .accessibilityIdentifier("downloads.editorial.isolatedBanner")
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 14)
        .padding(.bottom, 14)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private var downloadsSidebarLink: some View {
        let isSelected = appState.selectedMainSection == .downloads
        let isHovered = hoveredSection == .downloads
        let isHighlighted = isSelected || isHovered
        let title = t("downloads.preview.folderTitle")
        return Button {
            let spring: Animation = .interpolatingSpring(mass: 0.72, stiffness: 175, damping: 14, initialVelocity: 0)
            withAnimation(reduceMotion ? nil : spring) {
                if appState.selectedMainSection == .downloads {
                    appState.isDownloadsSubmenuExpanded.toggle()
                } else {
                    appState.selectedMainSection = .downloads
                    appState.isDownloadsSubmenuExpanded = true
                }
            }
        } label: {
            HStack(spacing: 6) {
                Label(title, systemImage: "arrow.down.to.line")
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9.5, weight: .bold))
                    .opacity(0.85)
                    .rotationEffect(.degrees(appState.isDownloadsSubmenuExpanded ? 90 : 0))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .foregroundStyle(isHighlighted ? Color.white : Color.primary)
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.accentColor.opacity(0.92))
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                        )
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.clear)
                        .silowellGlassCard(cornerRadius: 9, interactive: false)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isSelected)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isHovered)
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 9))
        .onHover { hoveredSection = $0 ? .downloads : nil }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("downloads.editorial.sidebar.downloads")
    }

    @ViewBuilder
    private func downloadsSubmenuContainer(isRussian: Bool) -> some View {
        let isExpanded = appState.isDownloadsSubmenuExpanded
        VStack(alignment: .leading, spacing: 5) {
            downloadsSubtabLink(
                .files,
                title: isRussian ? "Файлы" : "Files",
                symbol: "doc.on.doc",
                count: 0,
                index: 0,
                isExpanded: isExpanded
            )
            downloadsSubtabLink(
                .history,
                title: isRussian ? "История" : "History",
                symbol: "clock.arrow.circlepath",
                count: 0,
                index: 1,
                isExpanded: isExpanded
            )
            downloadsSubtabLink(
                .duplicates,
                title: isRussian ? "Дубликаты" : "Duplicates",
                symbol: "square.on.square",
                count: 0,
                index: 2,
                isExpanded: isExpanded
            )
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, isExpanded ? 4 : 0)
        .scaleEffect(y: reduceMotion ? 1 : (isExpanded ? 1 : 0.72), anchor: .top)
        .frame(height: isExpanded ? 110 : 0, alignment: .top)
        .clipped()
        .opacity(isExpanded ? 1 : 0)
        .allowsHitTesting(isExpanded)
    }

    private func downloadsSubtabLink(
        _ subtab: DownloadsSidebarSubtab,
        title: String,
        symbol: String,
        count: Int,
        index: Int,
        isExpanded: Bool
    ) -> some View {
        let isSelected = appState.selectedMainSection == .downloads && appState.selectedDownloadsSubtab == subtab
        let isHovered = hoveredSubtab == subtab
        let isHighlighted = isSelected || isHovered
        return Button {
            appState.selectedMainSection = .downloads
            appState.selectedDownloadsSubtab = subtab
            if !appState.isDownloadsSubmenuExpanded {
                withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86)) {
                    appState.isDownloadsSubmenuExpanded = true
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 14)
                Text(title)
                    .font(.system(size: 11.5, weight: isHighlighted ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if count > 0 {
                    Text("\(count)")
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(isHighlighted ? Color.white : Color.primary.opacity(0.90))
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule()
                                .fill(isHighlighted ? Color.white.opacity(0.22) : Color.white.opacity(0.12))
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(isHighlighted ? 0.28 : 0.18), lineWidth: 0.65)
                        )
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .foregroundStyle(isHighlighted ? Color.white : Color.primary.opacity(0.90))
            .background {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.accentColor.opacity(isSelected ? 0.88 : 0.72))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.7)
                        )
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.7)
                        )
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isSelected)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.015, pressScale: 0.96, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 8))
        .onHover { hoveredSubtab = $0 ? subtab : nil }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("downloads.editorial.sidebar.subtab.\(subtab.rawValue)")
    }

    private func sidebarLink(_ section: SiloWellMainSection, title: String, symbol: String, id: String) -> some View {
        let isSelected = appState.selectedMainSection == section
        let isHovered = hoveredSection == section
        let isHighlighted = isSelected || isHovered
        return Button { appState.selectedMainSection = section } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .font(.system(size: 12.5, weight: .semibold))
                .lineLimit(2)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .foregroundStyle(isHighlighted ? Color.white : Color.primary)
                .background {
                    if isHighlighted {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.accentColor.opacity(0.92))
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.22), lineWidth: 0.8)
                            )
                    } else {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.clear)
                            .silowellGlassCard(cornerRadius: 9, interactive: false)
                    }
                }
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isSelected)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isHovered)
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 9))
        .onHover { hoveredSection = $0 ? section : nil }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("downloads.editorial.sidebar.\(id)")
    }
}

private struct EditorialSettingsPage: View {
    let context: DownloadsRuntimeContext?
    let watcher: SandboxWatcher?
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                EditorialBrandWordmark(fontSize: 44)
                EditorialSectionSubtitle(
                    text: SiloWellLocalization.text("compact.settingsTitle", locale: locale),
                    symbol: "gearshape.fill",
                    color: Color(red: 0.18, green: 0.80, blue: 0.76),
                    useAnimatedGear: true
                )
                .accessibilityAddTraits(.isHeader)
            }
            AppearanceSettingsView(runtimeContext: context, watcher: watcher)
        }
        .padding(.horizontal, 24)
        .padding(.top, 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.clear)
    }
}

enum DownloadsEditorialPalette {
    static let paper = Color(nsColor: .windowBackgroundColor).opacity(0.01)
    static let cardPaper = Color(nsColor: .controlBackgroundColor).opacity(0.62)
    static let ink = Color.primary.opacity(0.92)
    static let muted = Color.primary.opacity(0.72)
    static let rule = Color(nsColor: .separatorColor)
    static let cobalt = Color.accentColor
    static let coral = Color(nsColor: .systemOrange)
    static let paleBlue = Color.accentColor.opacity(0.16)
}

struct EditorialNativeMenuOption: Identifiable, Equatable {
    let id: String
    let title: String
    let isSelected: Bool
}

struct EditorialNativeMenuButton: View {
    let title: String
    let options: [EditorialNativeMenuOption]
    var height: CGFloat = 32
    var minWidth: CGFloat? = nil
    var cornerRadius: CGFloat = 9
    var alignMenuTrailing: Bool = false
    let onSelect: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isOpen = false
    @State private var isHovered = false
    @State private var hoveredOptionID: String?
    @State private var monitorController = DropdownEventMonitor()

    private var openSpring: Animation {
        .interpolatingSpring(mass: 0.72, stiffness: 175, damping: 14, initialVelocity: 0)
    }

    private var closeAnimation: Animation {
        .easeOut(duration: 0.13)
    }

    private func setOpen(_ open: Bool) {
        if open {
            hoveredOptionID = nil
            withAnimation(reduceMotion ? nil : openSpring) {
                isOpen = true
            }
            monitorController.start(
                onEscape: { setOpen(false) },
                onOutsideClick: { setOpen(false) }
            )
        } else {
            monitorController.stop()
            var tx = Transaction(animation: nil)
            tx.disablesAnimations = true
            withTransaction(tx) {
                hoveredOptionID = nil
            }
            withAnimation(reduceMotion ? nil : closeAnimation) {
                isOpen = false
            }
        }
    }

    var body: some View {
        Button {
            setOpen(!isOpen)
        } label: {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                if minWidth != nil {
                    Spacer(minLength: 4)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(Color.secondary)
                    .rotationEffect(.degrees(isOpen ? 180 : 0))
            }
            .padding(.horizontal, 11)
            .frame(minWidth: minWidth, minHeight: height, maxHeight: height, alignment: .leading)
            .silowellGlassCard(
                cornerRadius: cornerRadius,
                interactive: false,
                tint: (isHovered || isOpen) ? Color.accentColor.opacity(0.16) : nil
            )
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isOpen ? Color.white.opacity(0.55) : (isHovered ? Color.white.opacity(0.32) : Color.clear),
                        lineWidth: isOpen ? 1.0 : 0.75
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: cornerRadius))
        .background(DropdownAnchorView(controller: monitorController, isButton: true).allowsHitTesting(false))
        .onHover { isHovered = $0 }
        .overlay(alignment: alignMenuTrailing ? .topTrailing : .topLeading) {
            if isOpen {
                let panelWidth = max(minWidth ?? 220, 220)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(options) { option in
                        let isRowHovered = hoveredOptionID == option.id
                        Button {
                            setOpen(false)
                            onSelect(option.id)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .opacity(option.isSelected ? 1 : 0)
                                    .frame(width: 12)
                                Text(option.title)
                                    .font(.system(size: 12, weight: option.isSelected ? .semibold : .medium))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 9)
                            .frame(height: 28)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .foregroundStyle(isRowHovered ? Color.white : Color.primary.opacity(0.94))
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(isRowHovered ? Color.accentColor.opacity(0.92) : (option.isSelected ? Color.white.opacity(0.10) : Color.clear))
                            )
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isRowHovered)
                            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.0, pressScale: 0.98, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 7))
                        .onHover { hoveredOptionID = $0 ? option.id : nil }
                    }
                }
                .padding(5)
                .frame(width: panelWidth)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .background(Color.black.opacity(0.24), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.9)
                )
                .background(DropdownAnchorView(controller: monitorController, isButton: false).allowsHitTesting(false))
                .shadow(color: Color.black.opacity(0.32), radius: 16, x: 0, y: 8)
                .compositingGroup()
                .offset(y: height + 6)
                .transition(
                    .asymmetric(
                        insertion: .opacity
                            .combined(with: .scale(scale: 0.88, anchor: alignMenuTrailing ? .topTrailing : .topLeading))
                            .combined(with: .offset(y: -8)),
                        removal: .opacity
                            .combined(with: .scale(scale: 0.96, anchor: alignMenuTrailing ? .topTrailing : .topLeading))
                    )
                )
                .zIndex(999)
            }
        }
        .zIndex(isOpen ? 500 : 1)
        .onDisappear {
            monitorController.stop()
            isOpen = false
            isHovered = false
            hoveredOptionID = nil
        }
        .fixedSize(horizontal: true, vertical: true)
    }
}

private final class DropdownEventMonitor {
    weak var buttonView: NSView?
    weak var panelView: NSView?
    private var monitor: Any?

    func start(onEscape: @escaping () -> Void, onOutsideClick: @escaping () -> Void) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    onEscape()
                    return nil
                }
                return event
            }
            guard let window = event.window else { return event }
            let location = event.locationInWindow
            let inButton = self.buttonView.map { view in
                view.window === window && view.convert(view.bounds, to: nil).contains(location)
            } ?? false
            let inPanel = self.panelView.map { view in
                view.window === window && view.convert(view.bounds, to: nil).contains(location)
            } ?? false
            if !inButton && !inPanel {
                DispatchQueue.main.async {
                    onOutsideClick()
                }
            }
            return event
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    deinit {
        stop()
    }
}

private struct DropdownAnchorView: NSViewRepresentable {
    let controller: DropdownEventMonitor
    let isButton: Bool

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        if isButton {
            controller.buttonView = view
        } else {
            controller.panelView = view
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if isButton {
            controller.buttonView = nsView
        } else {
            controller.panelView = nsView
        }
    }
}

private struct EditorialMenuClickOverlay: NSViewRepresentable {
    let options: [EditorialNativeMenuOption]
    let alignMenuTrailing: Bool
    let onSelect: (String) -> Void
    let onPressChange: (Bool) -> Void

    func makeNSView(context: Context) -> EditorialMenuClickView {
        let view = EditorialMenuClickView()
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: EditorialMenuClickView, context: Context) {
        context.coordinator.options = options
        context.coordinator.alignMenuTrailing = alignMenuTrailing
        context.coordinator.onSelect = onSelect
        context.coordinator.onPressChange = onPressChange
        nsView.coordinator = context.coordinator
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            options: options,
            alignMenuTrailing: alignMenuTrailing,
            onSelect: onSelect,
            onPressChange: onPressChange
        )
    }

    final class Coordinator: NSObject {
        var options: [EditorialNativeMenuOption]
        var alignMenuTrailing: Bool
        var onSelect: (String) -> Void
        var onPressChange: (Bool) -> Void

        init(
            options: [EditorialNativeMenuOption],
            alignMenuTrailing: Bool,
            onSelect: @escaping (String) -> Void,
            onPressChange: @escaping (Bool) -> Void
        ) {
            self.options = options
            self.alignMenuTrailing = alignMenuTrailing
            self.onSelect = onSelect
            self.onPressChange = onPressChange
        }

        @objc func handleMenuItem(_ sender: NSMenuItem) {
            guard let id = sender.representedObject as? String else { return }
            onSelect(id)
        }

        func showMenu(from view: NSView) {
            let menu = NSMenu()
            menu.autoenablesItems = false
            for option in options {
                let item = NSMenuItem(title: option.title, action: #selector(handleMenuItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = option.id
                item.state = option.isSelected ? .on : .off
                item.isEnabled = true
                menu.addItem(item)
            }
            let menuWidth = menu.size.width
            let xOffset: CGFloat = alignMenuTrailing ? max(0, view.bounds.width - menuWidth) : 0
            onPressChange(true)
            DispatchQueue.main.async { [weak view] in
                guard let view else { return }
                menu.popUp(positioning: nil, at: NSPoint(x: xOffset, y: view.bounds.height + 6), in: view)
                self.onPressChange(false)
            }
        }
    }
}

private final class EditorialMenuClickView: NSView {
    weak var coordinator: EditorialMenuClickOverlay.Coordinator?
    override var isFlipped: Bool { true }

    override func mouseDown(with event: NSEvent) {
        coordinator?.showMenu(from: self)
    }
}

struct EditorialRefreshButton: View {
    var size: CGFloat = 32
    var isRefreshing: Bool = false
    var isDisabled: Bool = false
    var helpText: String? = nil
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinAngle: Double = 0

    var body: some View {
        Button {
            if !reduceMotion {
                withAnimation(.easeInOut(duration: 0.5)) {
                    spinAngle += 360
                }
            }
            action()
        } label: {
            Group {
                if isRefreshing {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(Color.primary)
                        .rotationEffect(.degrees(spinAngle))
                }
            }
            .frame(width: size, height: size)
            .silowellGlassCard(
                cornerRadius: 9,
                interactive: false,
                tint: isRefreshing ? Color.accentColor.opacity(0.22) : nil
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.03, pressScale: 0.95, hoverOffsetY: 0, tiltDegrees: 0, focusCornerRadius: 9))
        .disabled(isDisabled || isRefreshing)
        .help(helpText ?? "")
    }
}

private enum EditorialFontLoader {
    private static let registered: Bool = {
        guard let url = Bundle.module.url(forResource: "Fraunces", withExtension: "ttf") else {
            return false
        }
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        return true
    }()

    static func brandFont(size: CGFloat) -> Font {
        _ = registered
        return .custom("Fraunces-Bold", size: size)
    }
}

struct EditorialBrandWordmark: View {
    var fontSize: CGFloat = 44
    var text: String = "SiloWell"

    var body: some View {
        Text(text)
            .foregroundStyle(Color.primary)
            .font(EditorialFontLoader.brandFont(size: fontSize))
            .tracking(-0.5)
            .lineLimit(1)
        .accessibilityHidden(true)
    }
}

/// Unique layered coral paper-folder emblem with continuous gentle sorting motion.
struct EditorialAnimatedFolderIcon: View {
    var color: Color = DownloadsEditorialPalette.coral
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Back folder tab
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(color.opacity(0.62))
                .frame(width: 12, height: 6)
                .offset(x: 1, y: -12)

            // Back sliding paper sheet
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(DownloadsEditorialPalette.cardPaper)
                .overlay(
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .strokeBorder(color.opacity(0.45), lineWidth: 0.7)
                )
                .frame(width: 14, height: 12)
                .rotationEffect(.degrees(phase ? -9 : 4), anchor: .bottom)
                .offset(x: phase ? 3 : 7, y: phase ? -7 : -3)

            // Front sliding paper sheet
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(Color.white.opacity(0.95))
                .overlay(
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .strokeBorder(color.opacity(0.55), lineWidth: 0.7)
                )
                .frame(width: 13, height: 11)
                .rotationEffect(.degrees(phase ? 7 : -6), anchor: .bottom)
                .offset(x: phase ? 8 : 3, y: phase ? -5 : -8)

            // Front folder pocket
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [color, color.opacity(0.86)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: 24, height: 14)
                .shadow(color: color.opacity(0.28), radius: 2, x: 0, y: 1)
        }
        .frame(width: 26, height: 22, alignment: .bottomLeading)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.2).repeatForever(autoreverses: true)) {
                phase = true
            }
        }
        .accessibilityHidden(true)
    }
}

/// Unique layered cobalt 2x2 app-grid emblem with continuous gentle shuffling motion.
struct EditorialAnimatedAppsIcon: View {
    var color: Color = DownloadsEditorialPalette.cobalt
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false

    var body: some View {
        ZStack {
            // Top-left tile
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(color)
                .frame(width: 10, height: 10)
                .offset(x: phase ? -6 : -6, y: phase ? -7 : -5)
                .scaleEffect(phase ? 1.06 : 0.94)

            // Top-right tile
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(DownloadsEditorialPalette.cardPaper)
                .overlay(
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(color.opacity(0.65), lineWidth: 1.0)
                )
                .frame(width: 10, height: 10)
                .offset(x: phase ? 6 : 6, y: phase ? -5 : -7)
                .rotationEffect(.degrees(phase ? 6 : -3))

            // Bottom-left tile
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(color.opacity(0.45))
                .frame(width: 10, height: 10)
                .offset(x: -6, y: phase ? 5 : 7)
                .rotationEffect(.degrees(phase ? -5 : 4))

            // Bottom-right tile
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(color.opacity(0.82))
                .frame(width: 10, height: 10)
                .offset(x: 6, y: phase ? 7 : 5)
                .scaleEffect(phase ? 0.92 : 1.08)
        }
        .frame(width: 24, height: 24)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.0).repeatForever(autoreverses: true)) {
                phase = true
            }
        }
        .accessibilityHidden(true)
    }
}

struct EditorialSectionIcon: View {
    let symbol: String
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(color.opacity(0.14))
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(color.opacity(0.28), lineWidth: 0.9)
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(color)
                .scaleEffect(pulse ? 1.09 : 0.95)
        }
        .frame(width: 26, height: 26)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 2.0).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .accessibilityHidden(true)
    }
}

/// Unique warm-amber package box emblem with expressive continuous pop-open animation.
struct EditorialAnimatedBoxIcon: View {
    var color: Color = Color(red: 0.85, green: 0.47, blue: 0.02)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase = false

    var body: some View {
        ZStack(alignment: .bottom) {
            // Crisp package slip popping clearly out of the box
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(DownloadsEditorialPalette.cobalt)
                .overlay(
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(Color.white.opacity(0.85))
                        .frame(width: 6, height: 2)
                        .offset(y: -1.5)
                )
                .frame(width: 11, height: 9)
                .scaleEffect(phase ? 1.12 : 0.72)
                .offset(y: phase ? -16 : -6)
                .rotationEffect(.degrees(phase ? 10 : -8))
                .opacity(phase ? 1.0 : 0.55)

            // Top flaps swinging visibly open and closed
            HStack(spacing: 0) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(color.opacity(0.82))
                    .frame(width: 11, height: 4.5)
                    .rotationEffect(.degrees(phase ? -48 : -4), anchor: .bottomTrailing)
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(color.opacity(0.68))
                    .frame(width: 11, height: 4.5)
                    .rotationEffect(.degrees(phase ? 48 : 4), anchor: .bottomLeading)
            }
            .offset(y: -13)

            // Box body with subtle squash & stretch bounce
            RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [color, color.opacity(0.86)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(alignment: .center) {
                    Rectangle()
                        .fill(DownloadsEditorialPalette.cardPaper.opacity(0.82))
                        .frame(width: 4, height: 14)
                }
                .frame(width: 22, height: 14)
                .scaleEffect(x: phase ? 1.05 : 0.96, y: phase ? 0.94 : 1.04, anchor: .bottom)
                .shadow(color: color.opacity(0.30), radius: 2, x: 0, y: 1)
        }
        .frame(width: 26, height: 26, alignment: .bottom)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 1.45).repeatForever(autoreverses: true)) {
                phase = true
            }
        }
        .accessibilityHidden(true)
    }
}

/// Smoothly rotating minimal gear emblem matching the other animated section headers.
struct EditorialAnimatedGearIcon: View {
    var color: Color = DownloadsEditorialPalette.muted
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(color.opacity(0.14))
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(color.opacity(0.28), lineWidth: 0.9)
            Image(systemName: "gearshape.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .rotationEffect(.degrees(spinning ? 360 : 0))
        }
        .frame(width: 26, height: 26)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 9.0).repeatForever(autoreverses: false)) {
                spinning = true
            }
        }
        .accessibilityHidden(true)
    }
}

struct EditorialSectionSubtitle: View {
    let text: String
    let symbol: String
    let color: Color
    var useAnimatedFolder: Bool = false
    var useAnimatedApps: Bool = false
    var useAnimatedBox: Bool = false
    var useAnimatedGear: Bool = false

    var body: some View {
        HStack(spacing: 9) {
            if useAnimatedFolder {
                EditorialAnimatedFolderIcon(color: color)
            } else if useAnimatedApps {
                EditorialAnimatedAppsIcon(color: color)
            } else if useAnimatedBox {
                EditorialAnimatedBoxIcon(color: color)
            } else if useAnimatedGear {
                EditorialAnimatedGearIcon(color: color)
            } else {
                EditorialSectionIcon(symbol: symbol, color: color)
            }
            Text(text)
                .font(.custom("AvenirNext-DemiBold", size: 18))
                .tracking(0.1)
                .foregroundStyle(DownloadsEditorialPalette.ink.opacity(0.84))
                .lineLimit(1)
        }
    }
}

/// Tactile paper-stamp button style: adds lively hover lift, subtle tilt, press stamp,
/// and keyboard focus ring without altering the button's shape or colors.
struct EditorialTactileButtonStyle: ButtonStyle {
    var hoverScale: CGFloat = 1.03
    var pressScale: CGFloat = 0.95
    var hoverOffsetY: CGFloat = 0
    var tiltDegrees: Double = 0
    var focusCornerRadius: CGFloat = 9
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        EditorialTactileButtonBody(
            configuration: configuration,
            hoverScale: hoverScale,
            pressScale: pressScale,
            hoverOffsetY: hoverOffsetY,
            tiltDegrees: tiltDegrees,
            focusCornerRadius: focusCornerRadius,
            reduceMotion: reduceMotion,
            isEnabled: isEnabled
        )
    }
}

private struct EditorialTactileButtonBody: View {
    let configuration: ButtonStyle.Configuration
    let hoverScale: CGFloat
    let pressScale: CGFloat
    let hoverOffsetY: CGFloat
    let tiltDegrees: Double
    let focusCornerRadius: CGFloat
    let reduceMotion: Bool
    let isEnabled: Bool

    @State private var isHovered = false
    @State private var isCursorPushed = false
    @FocusState private var isFocused: Bool

    private var activeScale: CGFloat {
        guard isEnabled else { return 1.0 }
        if configuration.isPressed { return pressScale }
        if isHovered { return hoverScale }
        return 1.0
    }

    private var activeOffsetY: CGFloat {
        guard isEnabled, !reduceMotion else { return 0 }
        if configuration.isPressed { return hoverOffsetY == 0 ? 0 : 1.5 }
        if isHovered { return hoverOffsetY }
        return 0
    }

    private var activeRotation: Double {
        guard isEnabled, !reduceMotion else { return 0 }
        if configuration.isPressed { return -tiltDegrees * 0.5 }
        if isHovered { return tiltDegrees }
        return 0
    }

    private var shadowRadius: CGFloat {
        guard isEnabled else { return 0 }
        if configuration.isPressed { return 1 }
        if isHovered { return 4 }
        return 0
    }

    private func setCursor(_ active: Bool) {
        if active && !isCursorPushed {
            NSCursor.pointingHand.push()
            isCursorPushed = true
        } else if !active && isCursorPushed {
            NSCursor.pop()
            isCursorPushed = false
        }
    }

    var body: some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : activeScale)
            .offset(y: activeOffsetY)
            .rotationEffect(.degrees(activeRotation))
            .shadow(
                color: Color.black.opacity(isEnabled && isHovered && !configuration.isPressed ? 0.12 : 0),
                radius: shadowRadius,
                x: 0,
                y: isHovered ? 2 : 0
            )
            .overlay {
                if isFocused && isEnabled {
                    RoundedRectangle(cornerRadius: focusCornerRadius, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 2)
                        .padding(-2)
                        .allowsHitTesting(false)
                }
            }
            .brightness(isEnabled && configuration.isPressed ? -0.05 : (isEnabled && isHovered ? 0.03 : 0))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.13), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: configuration.isPressed)
            .onHover { hovering in
                isHovered = hovering
                setCursor(hovering && isEnabled)
            }
            .onChange(of: isEnabled) { enabled in
                if !enabled { setCursor(false) }
            }
            .onDisappear {
                isHovered = false
                setCursor(false)
            }
            .focused($isFocused)
    }
}

struct ScreenshotNavigationButtonStyle: ButtonStyle {
    let tint: Color
    let isSelected: Bool
    let isHovered: Bool
    let reduceMotion: Bool

    func makeBody(configuration: Configuration) -> some View {
        return configuration.label
            .background {
                if isHovered && !isSelected {
                    Rectangle().fill(tint.opacity(0.045))
                }
            }
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(isSelected ? tint : .clear)
                    .frame(height: 2)
            }
            .opacity(configuration.isPressed ? 0.72 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isSelected)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
    }
}

enum ScreenshotDesignPalette {
    static let accent = Color.accentColor
    static let contentHorizontalInset: CGFloat = 25

    static func navigationTint(for section: SiloWellMainSection) -> Color {
        switch section {
        case .downloads, .apps, .homebrew: Color(red: 0.05, green: 0.22, blue: 0.82)
        case .appearance: Color(red: 0.91, green: 0.25, blue: 0.13)
        }
    }

    static func canvas(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.105, green: 0.098, blue: 0.086) : Color(red: 0.957, green: 0.941, blue: 0.906)
    }

    static func header(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.145, green: 0.133, blue: 0.114) : Color(red: 0.985, green: 0.976, blue: 0.953)
    }

    static func surface(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.16, green: 0.147, blue: 0.126) : Color(red: 0.99, green: 0.98, blue: 0.957)
    }

    static func raised(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.22, green: 0.198, blue: 0.165) : Color(red: 0.91, green: 0.875, blue: 0.81)
    }

    static func border(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.31, green: 0.276, blue: 0.224) : Color(red: 0.79, green: 0.75, blue: 0.67)
    }

    static func navigationPanelBorder(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.40, green: 0.34, blue: 0.26) : Color(red: 0.67, green: 0.61, blue: 0.50)
    }

    static func muted(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.71, green: 0.67, blue: 0.59) : Color(red: 0.34, green: 0.31, blue: 0.27)
    }
}
