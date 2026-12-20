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
        guard let source = image(size: menuBarIconSize) else { return nil }
        let targetSize = menuBarIconSize
        let rounded = NSImage(size: targetSize, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 4.2, yRadius: 4.2)
            path.addClip()
            source.draw(in: rect)
            return true
        }
        rounded.isTemplate = false
        return rounded
    }
}
