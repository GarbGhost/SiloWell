import Foundation

/// Explicit in-memory review data. Paths use synthetic URI schemes and are never read from disk.
enum AppsSyntheticReviewCatalog {
    static let items: [AppsInventoryItem] = makeItems()
    static let metadata: [String: AppsSortMetadata] = makeMetadata(for: items)

    static let expectedCounts = (applications: 28, formulae: 24, casks: 7, linkedCasks: 5, standaloneCasks: 2)

    private static func makeItems() -> [AppsInventoryItem] {
        let applicationNames = [
            "Aurora", "Calendar Sketch", "CaskHub Demo", "ChatGPT Demo", "Cloud Canvas",
            "Code Orchard", "Comet Notes", "Design Harbor", "Echo Player", "Fable Reader",
            "Focus Garden", "Graphite Studio", "Loop Demo", "Lumen Capture", "Maccy Demo",
            "Mellow Timer", "WailBrew Demo", "Paper Lantern", "Quartz Tasks", "River Radio",
            "Strata 0.1.0", "Strata 0.7.5", "Summit", "Wallspace Demo", "Very Long Demonstration Application Name for Narrow Window Layout",
            "Waveform", "Widget Atelier", "Zenith"
        ]
        let symbols = ["sparkles", "calendar", "shippingbox", "bubble.left.and.bubble.right", "cloud",
                       "chevron.left.forwardslash.chevron.right", "note.text", "paintbrush.pointed",
                       "waveform", "book", "scope", "cube", "circle.hexagongrid", "camera",
                       "archivebox", "timer", "safari", "doc.text", "checklist", "radio",
                       "circle.hexagongrid", "circle.hexagongrid", "mountain.2", "water.waves",
                       "app.dashed", "waveform.path", "square.grid.3x3", "sun.max"]
        let missingIcons: Set<Int> = [2, 8, 24]
        var result = applicationNames.enumerated().map { index, name in
            let slug = "app-\(index + 1)"
            return AppsInventoryItem(
                path: "synthetic://apps/\(slug)",
                bundleIdentifier: index == 20 || index == 21
                    ? "dev.strata.app" : "demo.silowell.\(slug)",
                displayName: name,
                version: index == 20 ? "0.1.0" : (index == 21 ? "0.7.5" : ["1.0", "2.4.1", "0.9.8", "3.2"][index % 4]),
                sourcePath: "Тестовый каталог",
                installationManager: index == 12 ? .homebrewCask : nil,
                installationManagerName: index == 12 ? "Loop Demo" : nil,
                installationManagerVersion: index == 12 ? "1.4.0" : nil,
                syntheticIconName: missingIcons.contains(index) ? nil : symbols[index]
            )
        }

        let linkedTokens = ["caskhub-demo", "loop-demo", "maccy-demo", "wailbrew-demo", "wallspace-demo"]
        for (index, token) in linkedTokens.enumerated() {
            let appIndex = [2, 12, 14, 16, 23][index]
            let app = result[appIndex]
            result[appIndex] = AppsInventoryItem(
                path: app.path, bundleIdentifier: app.bundleIdentifier, displayName: app.displayName,
                version: app.version, sourcePath: app.sourcePath, kind: app.kind,
                managerIdentifier: "homebrew:cask:\(token)", installationManager: .homebrewCask,
                installationManagerName: token.replacingOccurrences(of: "-demo", with: "").capitalized,
                installationManagerVersion: ["0.9.3", "1.4.2", "2.7.1", "0.14.0", "1.5.1"][index],
                syntheticIconName: app.syntheticIconName
            )
        }

        let formulaNames = [
            "alpha-tools", "archive-kit", "async-core", "base64x", "blueprint", "brotli-demo",
            "c-ares-demo", "cacheline", "certifi-demo", "cloud-protocol", "codec-lab", "delta-utils",
            "fontconfig-demo", "gamma-shell", "geo-parser", "http-toolkit", "image-math", "json-garden",
            "key-value-kit", "lumen-cli", "network-atlas", "openssl-demo", "sqlite-garden", "zlib-demo"
        ]
        let formulae = formulaNames.enumerated().map { index, name in
            AppsInventoryItem(path: "synthetic://formulae/\(name)", bundleIdentifier: "",
                              displayName: name, version: "1.\(index + 2).\(index % 7)",
                              sourcePath: "Тестовый каталог", kind: .homebrewFormula,
                              managerIdentifier: "demo/tap/\(name)")
        }

        let caskRecords: [(String, String, String, Bool)] = [
            ("caskhub-demo", "CaskHub Demo", "0.9.3", true),
            ("loop-demo", "Loop Demo", "1.4.2", true),
            ("maccy-demo", "Maccy Demo", "2.7.1", true),
            ("wailbrew-demo", "WailBrew Demo", "0.14.0", true),
            ("wallspace-demo", "Wallspace Demo", "1.5.1", true),
            ("font-hack-demo", "Hack Nerd Font Demo", "3.5.1", false),
            ("font-meslo-demo", "MesloLGS Nerd Font Demo", "3.5.1", false)
        ]
        let casks = caskRecords.map { token, name, version, _ in
            AppsInventoryItem(path: "synthetic://casks/\(token)", bundleIdentifier: "",
                              displayName: name, version: version, sourcePath: "Тестовый каталог",
                              kind: .homebrewCask, managerIdentifier: "homebrew:cask:\(token)",
                              installationManager: .homebrewCask)
        }
        return result + formulae + casks
    }

    private static func makeMetadata(for items: [AppsInventoryItem]) -> [String: AppsSortMetadata] {
        let base = Date(timeIntervalSince1970: 1_735_689_600)
        return Dictionary(uniqueKeysWithValues: items.enumerated().map { index, item in
            let metadata = AppsSortMetadata(
                addedDate: index.isMultiple(of: 11) ? nil : base.addingTimeInterval(Double(index) * 86_400),
                sizeBytes: index.isMultiple(of: 9) ? nil : Int64(2_048 + index * 131_071)
            )
            return (item.id, metadata)
        })
    }
}
