import SwiftUI
import AppKit

struct TactraSidebarState: Equatable {
    var isVisible = true
    mutating func toggle() { isVisible.toggle() }
}

struct ContentView: View {
    @ObservedObject var appState: DownloadsApplicationState
    @EnvironmentObject private var appearanceSettings: AppearanceSettings
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sidebarState = TactraSidebarState()

    @ViewBuilder
    var body: some View {
        if #available(macOS 14.5, *) {
            mainContent.toolbar(removing: .sidebarToggle)
        } else {
            mainContent
        }
    }

    private var mainContent: some View {
        NavigationSplitView(columnVisibility: Binding(
            get: { sidebarState.isVisible ? .all : .detailOnly },
            set: { sidebarState.isVisible = $0 != .detailOnly }
        )) {
            VStack(spacing: 0) {
                HStack {
                    if #available(macOS 14.5, *) {
                        sidebarToggleButton
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
                .padding(.bottom, 2)

                List(selection: $appState.selectedMainSection) {
                    Label("Downloads", systemImage: "arrow.down.circle")
                        .tag(TactraMainSection.downloads)
                    Label("Apps", systemImage: "square.grid.2x2")
                        .tag(TactraMainSection.apps)
                    Label("Оформление", systemImage: "paintpalette")
                        .tag(TactraMainSection.appearance)
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .background(Color.clear)
            }
            .navigationTitle("SiloWell")
        } detail: {
            switch appState.selectedMainSection {
            case .downloads:
                if let context = appState.context {
                    DownloadsView(context: context, appState: appState)
                } else {
                    Text("Безопасный запуск Downloads недоступен")
                        .foregroundStyle(.secondary)
                }
            case .apps:
                if let context = appState.context {
                    AppsView(isTestMode: context.isIsolatedTest, sandboxRoot: context.sandboxRoot)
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
        .background(Color.clear)
        .toolbar {
            if #available(macOS 14.5, *), !sidebarState.isVisible {
                ToolbarItem(placement: .navigation) {
                    sidebarToggleButton
                }
            }
        }
        .toolbarBackground(.hidden, for: .windowToolbar)
        .frame(minWidth: 660, minHeight: 500)
        .background {
            TactraMainWindowBackdrop(
                material: appearanceSettings.menuMaterial,
                background: appearanceSettings.menuBackground.background(for: appearanceSettings.menuBackground.colorScheme(matching: colorScheme, mode: appearanceSettings.appearanceMode), palette: appearanceSettings.palette),
                tint: appearanceSettings.menuMaterial.tint(for: appearanceSettings.menuBackground.colorScheme(matching: colorScheme, mode: appearanceSettings.appearanceMode), palette: appearanceSettings.palette),
                transparency: appearanceSettings.menuTransparency,
                colorScheme: appearanceSettings.menuBackground.colorScheme(matching: colorScheme, mode: appearanceSettings.appearanceMode),
                appearanceMode: appearanceSettings.appearanceMode,
                reduceTransparency: reduceTransparency
            )
            .ignoresSafeArea()
        }
        .onDisappear {
            appState.mainWindowDidClose()
        }
    }

    private var sidebarToggleButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                sidebarState.toggle()
            }
        } label: {
            Image(systemName: "sidebar.leading")
        }
        .help(SiloWellLocalization.text(sidebarState.isVisible ? "sidebar.hide" : "sidebar.show", locale: locale))
        .accessibilityLabel(SiloWellLocalization.text(sidebarState.isVisible ? "sidebar.hide" : "sidebar.show", locale: locale))
    }
}
