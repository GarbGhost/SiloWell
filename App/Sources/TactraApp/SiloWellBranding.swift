import AppKit

enum SiloWellBranding {
    static let menuBarIconSize = NSSize(width: 18, height: 18)

    static func iconURL() -> URL? {
        Bundle.main.url(forResource: "AppIcon", withExtension: "icns")
            ?? Bundle.module.url(forResource: "AppIcon", withExtension: "icns")
    }

    static func image(size: NSSize? = nil) -> NSImage? {
        guard let url = iconURL(), let image = NSImage(contentsOf: url) else { return nil }
        if let size { image.size = size }
        image.isTemplate = false
        return image
    }

    static func statusItemImage() -> NSImage? {
        image(size: menuBarIconSize)
    }
}
