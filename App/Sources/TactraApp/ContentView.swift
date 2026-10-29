import SwiftUI
import AppKit

struct ContentView: View {
    @ObservedObject var appState: DownloadsApplicationState
    @EnvironmentObject private var appearanceSettings: AppearanceSettings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View { mainContent }

    private var mainContent: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: $appState.selectedMainSection) {
                Label("Downloads", systemImage: "arrow.down.circle")
                    .tag(TactraMainSection.downloads)
                    .accessibilityIdentifier("main.sidebar.downloads")
                Label("Apps", systemImage: "square.grid.2x2")
                    .tag(TactraMainSection.apps)
                    .accessibilityIdentifier("main.sidebar.apps")
                Label("Оформление", systemImage: "paintpalette")
                    .tag(TactraMainSection.appearance)
                    .accessibilityIdentifier("main.sidebar.appearance")
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
            .scrollContentBackground(.hidden)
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
                        AppsView(inventory: inventory, isTestMode: context.isIsolatedTest, sandboxRoot: context.sandboxRoot)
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
        .toolbarBackground(.visible, for: .windowToolbar)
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

}
