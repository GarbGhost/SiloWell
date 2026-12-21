import SwiftUI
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
                (usesScreenshotLayout ? DownloadsEditorialPalette.paper : Color(nsColor: .windowBackgroundColor))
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
                            EditorialSettingsPage(context: context)
                        } else {
                            Text("Безопасная конфигурация запуска недоступна")
                                .foregroundStyle(.secondary)
                        }
                    }
                    .environment(\.colorScheme, .light)
                }
            } else {
                Text("Безопасная конфигурация запуска недоступна")
                    .foregroundStyle(.secondary)
            }
        }
        .frame(
            minWidth: SiloWellMainWindowPolicy.minContentSize.width,
            maxWidth: .infinity,
            minHeight: SiloWellMainWindowPolicy.minContentSize.height,
            maxHeight: .infinity
        )
        .ignoresSafeArea()
        .background(DownloadsEditorialPalette.paper.ignoresSafeArea())
        .tint(DownloadsEditorialPalette.cobalt)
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

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottomLeading) {
                if let creamPaper = Bundle.module
                    .url(forResource: "CleanCreamPaper", withExtension: "png")
                    .flatMap(NSImage.init(contentsOf:)) {
                    Image(nsImage: creamPaper)
                        .resizable(resizingMode: .tile)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .accessibilityHidden(true)
                } else {
                    DownloadsEditorialPalette.paper
                }

                HStack(spacing: 0) {
                    sidebar
                        .frame(width: 174)
                        .overlay(alignment: .bottomLeading) {
                            if !brandFragment.large.isEmpty {
                                editorialWordmark(availableHeight: geometry.size.height)
                            }
                        }
                        .clipped()
                    Rectangle()
                        .fill(DownloadsEditorialPalette.rule.opacity(0.60))
                        .frame(width: 1)
                    content
                        .padding(.top, 24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                }
            }
        .frame(width: geometry.size.width, height: geometry.size.height)
        .clipped()
        }
        .ignoresSafeArea()
        .background(DownloadsEditorialPalette.paper.ignoresSafeArea())
        .tint(DownloadsEditorialPalette.cobalt)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 7) {
            sidebarLink(.downloads, title: t("downloads.preview.folderTitle"), symbol: "arrow.down.to.line", id: "downloads")
            sidebarLink(.apps, title: t("downloads.preview.nav.apps"), symbol: "square.grid.2x2", id: "apps")
            sidebarLink(.homebrew, title: t("downloads.preview.nav.homebrew"), symbol: "shippingbox", id: "homebrew")
            sidebarLink(.appearance, title: t("downloads.preview.nav.settings"), symbol: "gearshape", id: "settings")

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
        .padding(.top, 52)
        .padding(.bottom, 14)
        .frame(maxHeight: .infinity, alignment: .topLeading)
    }

    private func sidebarLink(_ section: SiloWellMainSection, title: String, symbol: String, id: String) -> some View {
        let isSelected = appState.selectedMainSection == section
        let isHovered = hoveredSection == section
        return Button { appState.selectedMainSection = section } label: {
            Label(title, systemImage: symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(2)
                .padding(.horizontal, 9)
                .frame(height: 40)
                .foregroundStyle(isSelected ? .white : DownloadsEditorialPalette.ink)
                .contentShape(RoundedRectangle(cornerRadius: 8))
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(DownloadsEditorialPalette.cobalt)
                            .matchedGeometryEffect(id: "editorial-sidebar-selection", in: navigationSelection)
                    } else if isHovered {
                        RoundedRectangle(cornerRadius: 8)
                            .fill(DownloadsEditorialPalette.cobalt.opacity(0.10))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8)
                                    .stroke(DownloadsEditorialPalette.cobalt.opacity(0.24), lineWidth: 1)
                            }
                    }
                }
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: isSelected)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.025, pressScale: 0.96, hoverOffsetY: -0.5, tiltDegrees: 0, focusCornerRadius: 8))
        .onHover { hoveredSection = $0 ? section : nil }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("downloads.editorial.sidebar.\(id)")
    }
}

private struct EditorialSettingsPage: View {
    let context: DownloadsRuntimeContext?
    @Environment(\.locale) private var locale

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                EditorialBrandWordmark(fontSize: 44)
                EditorialSectionSubtitle(
                    text: SiloWellLocalization.text("compact.settingsTitle", locale: locale),
                    symbol: "gearshape.fill",
                    color: DownloadsEditorialPalette.muted,
                    useAnimatedGear: true
                )
                .accessibilityAddTraits(.isHeader)
            }
            AppearanceSettingsView(runtimeContext: context)
        }
        .padding(.horizontal, 26)
        .padding(.top, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color.clear)
    }
}

enum DownloadsEditorialPalette {
    static let paper = Color(red: 0.965, green: 0.944, blue: 0.908)
    static let cardPaper = Color(red: 0.980, green: 0.961, blue: 0.929)
    static let ink = Color(red: 0.075, green: 0.067, blue: 0.058)
    static let muted = Color(red: 0.38, green: 0.37, blue: 0.36)
    static let rule = Color(red: 0.72, green: 0.68, blue: 0.61)
    static let cobalt = Color(red: 0.04, green: 0.22, blue: 0.90)
    static let coral = Color(red: 0.95, green: 0.26, blue: 0.12)
    static let paleBlue = Color(red: 0.86, green: 0.88, blue: 0.98)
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
    var cornerRadius: CGFloat = 8
    var alignMenuTrailing: Bool = false
    let onSelect: (String) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var isPressed = false

    var body: some View {
        EditorialNativeMenuRepresentable(
            options: options,
            alignMenuTrailing: alignMenuTrailing,
            onSelect: onSelect,
            onHoverChange: { isHovered = $0 },
            onPressChange: { isPressed = $0 }
        ) {
            HStack(spacing: 6) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DownloadsEditorialPalette.cobalt)
                    .lineLimit(1)
                if minWidth != nil {
                    Spacer(minLength: 4)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(DownloadsEditorialPalette.cobalt.opacity(0.85))
            }
            .padding(.horizontal, 11)
            .frame(minWidth: minWidth, minHeight: height, maxHeight: height, alignment: .leading)
            .background(
                isHovered
                    ? DownloadsEditorialPalette.paleBlue.opacity(0.65)
                    : DownloadsEditorialPalette.cardPaper.opacity(0.92),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(
                        isHovered
                            ? DownloadsEditorialPalette.cobalt.opacity(0.45)
                            : DownloadsEditorialPalette.rule.opacity(0.7),
                        lineWidth: isHovered ? 1.0 : 0.9
                    )
            )
            .shadow(
                color: Color.black.opacity(isHovered && !isPressed ? 0.06 : 0.0),
                radius: isHovered ? 3 : 0,
                x: 0,
                y: isHovered ? 1.5 : 0
            )
            .scaleEffect(reduceMotion ? 1.0 : (isPressed ? 0.96 : (isHovered ? 1.02 : 1.0)))
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: isHovered)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.08), value: isPressed)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .padding(5)
        }
        .fixedSize(horizontal: true, vertical: true)
        .padding(-5)
    }
}

private struct EditorialNativeMenuRepresentable<Content: View>: NSViewRepresentable {
    let options: [EditorialNativeMenuOption]
    let alignMenuTrailing: Bool
    let onSelect: (String) -> Void
    let onHoverChange: (Bool) -> Void
    let onPressChange: (Bool) -> Void
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> EditorialMenuHostView<Content> {
        let view = EditorialMenuHostView(rootView: content())
        view.coordinator = context.coordinator
        return view
    }

    func updateNSView(_ nsView: EditorialMenuHostView<Content>, context: Context) {
        context.coordinator.options = options
        context.coordinator.alignMenuTrailing = alignMenuTrailing
        context.coordinator.onSelect = onSelect
        context.coordinator.onHoverChange = onHoverChange
        context.coordinator.onPressChange = onPressChange
        nsView.coordinator = context.coordinator
        nsView.hostingView.rootView = content()
        nsView.invalidateIntrinsicContentSize()
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            options: options,
            alignMenuTrailing: alignMenuTrailing,
            onSelect: onSelect,
            onHoverChange: onHoverChange,
            onPressChange: onPressChange
        )
    }

    final class Coordinator: NSObject {
        var options: [EditorialNativeMenuOption]
        var alignMenuTrailing: Bool
        var onSelect: (String) -> Void
        var onHoverChange: (Bool) -> Void
        var onPressChange: (Bool) -> Void

        init(
            options: [EditorialNativeMenuOption],
            alignMenuTrailing: Bool,
            onSelect: @escaping (String) -> Void,
            onHoverChange: @escaping (Bool) -> Void,
            onPressChange: @escaping (Bool) -> Void
        ) {
            self.options = options
            self.alignMenuTrailing = alignMenuTrailing
            self.onSelect = onSelect
            self.onHoverChange = onHoverChange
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
            // Open with a crisp 6 pt gap below the visible button border (accounting for 5 pt inner buffer).
            onPressChange(true)
            menu.popUp(positioning: nil, at: NSPoint(x: alignMenuTrailing ? max(5, view.bounds.width - menuWidth - 5) : 5, y: view.bounds.height + 1), in: view)
            onPressChange(false)
        }
    }
}

private final class EditorialMenuHostView<Content: View>: NSView {
    let hostingView: NSHostingView<Content>
    weak var coordinator: EditorialNativeMenuRepresentable<Content>.Coordinator?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        hostingView.intrinsicContentSize
    }

    init(rootView: Content) {
        self.hostingView = NSHostingView(rootView: rootView)
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        hostingView.wantsLayer = true
        hostingView.layer?.masksToBounds = false
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds.insetBy(dx: 5, dy: 5),
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        coordinator?.onHoverChange(true)
        NSCursor.pointingHand.set()
    }

    override func mouseExited(with event: NSEvent) {
        coordinator?.onHoverChange(false)
        NSCursor.arrow.set()
    }

    override func mouseDown(with event: NSEvent) {
        coordinator?.showMenu(from: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: .pointingHand)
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
                        .foregroundStyle(DownloadsEditorialPalette.ink)
                        .rotationEffect(.degrees(spinAngle))
                }
            }
            .frame(width: size, height: size)
            .background(
                DownloadsEditorialPalette.cardPaper.opacity(0.92),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isRefreshing
                            ? DownloadsEditorialPalette.cobalt.opacity(0.45)
                            : DownloadsEditorialPalette.rule.opacity(0.7),
                        lineWidth: 0.9
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(EditorialTactileButtonStyle(hoverScale: 1.08, pressScale: 0.90, hoverOffsetY: -1, tiltDegrees: 8, focusCornerRadius: 8))
        .disabled(isDisabled || isRefreshing)
        .help(helpText ?? "")
    }
}

struct EditorialBrandWordmark: View {
    var fontSize: CGFloat = 44
    var text: String = "SiloWell"

    var body: some View {
        Group {
            if let texture = Bundle.module
                .url(forResource: "SiloWellLetterTexture", withExtension: "png")
                .flatMap(NSImage.init(contentsOf:)) {
                Text(text)
                    .foregroundStyle(ImagePaint(image: Image(nsImage: texture), scale: 0.28))
            } else {
                Text(text)
                    .foregroundStyle(DownloadsEditorialPalette.ink)
            }
        }
        .font(.custom("Futura-Bold", size: fontSize))
        .tracking(-1.2)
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
    var pressScale: CGFloat = 0.945
    var hoverOffsetY: CGFloat = -1.5
    var tiltDegrees: Double = 0.6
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
    @FocusState private var isFocused: Bool

    private var activeScale: CGFloat {
        guard isEnabled else { return 1.0 }
        if configuration.isPressed { return pressScale }
        if isHovered { return hoverScale }
        return 1.0
    }

    private var activeOffsetY: CGFloat {
        guard isEnabled, !reduceMotion else { return 0 }
        if configuration.isPressed { return 1.5 }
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
        if isHovered { return 5 }
        return 0
    }

    var body: some View {
        configuration.label
            .scaleEffect(reduceMotion ? 1.0 : activeScale)
            .offset(y: activeOffsetY)
            .rotationEffect(.degrees(activeRotation))
            .shadow(
                color: Color.black.opacity(isEnabled && isHovered && !configuration.isPressed ? 0.14 : 0),
                radius: shadowRadius,
                x: 0,
                y: isHovered ? 3 : 0
            )
            .overlay {
                if isFocused && isEnabled {
                    RoundedRectangle(cornerRadius: focusCornerRadius, style: .continuous)
                        .strokeBorder(DownloadsEditorialPalette.cobalt.opacity(0.65), lineWidth: 2)
                        .padding(-2)
                        .allowsHitTesting(false)
                }
            }
            .brightness(isEnabled && configuration.isPressed ? -0.05 : (isEnabled && isHovered ? 0.03 : 0))
            .animation(
                reduceMotion ? nil : (
                    configuration.isPressed
                        ? .spring(response: 0.16, dampingFraction: 0.62)
                        : .spring(response: 0.28, dampingFraction: 0.68)
                ),
                value: isHovered
            )
            .animation(
                reduceMotion ? nil : .spring(response: 0.14, dampingFraction: 0.58),
                value: configuration.isPressed
            )
            .onHover { hovering in
                isHovered = hovering
                if isEnabled {
                    if hovering { NSCursor.pointingHand.push() }
                    else { NSCursor.pop() }
                }
            }
            .onDisappear {
                if isHovered {
                    isHovered = false
                    NSCursor.pop()
                }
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
    static let accent = Color(red: 0.05, green: 0.22, blue: 0.82)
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
