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
            VStack(alignment: .leading, spacing: 6) {
                sidebarButton(.downloads, title: "Downloads", symbol: "arrow.down.circle", id: "main.sidebar.downloads")
                sidebarButton(.apps, title: "Apps", symbol: "square.grid.2x2", id: "main.sidebar.apps")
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
                                 isAppsSyntheticReview: appState.appsInventory?.isAppsSyntheticReview == true)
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
        .toolbar {
            ToolbarItem(placement: .navigation) {
                HStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit().frame(width: 24, height: 24)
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
        }
        .background(Color.clear)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .frame(minWidth: 660, minHeight: 500)
        .background {
            SiloWellMainWindowBackdrop(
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
