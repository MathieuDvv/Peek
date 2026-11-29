import AppKit

/// Site icons kept on disk (32 px PNGs in Application Support), so they show at once after a relaunch
/// instead of being downloaded again.
enum FaviconStore {
    private static let folder: URL = {
        let url = Prefs.supportDirectory.appendingPathComponent("Favicons", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    /// Hosts known to have no saved icon this launch, so the disk isn't checked on every keystroke.
    private static var missing: Set<String> = []

    private static func file(for host: String) -> URL {
        let safe = host.lowercased().replacingOccurrences(of: "/", with: "_")
        return folder.appendingPathComponent(safe + ".png")
    }

    static func load(_ host: String) -> NSImage? {
        guard !missing.contains(host) else { return nil }
        guard let image = NSImage(contentsOf: file(for: host)), image.isValid else { missing.insert(host); return nil }
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    static func save(_ image: NSImage, for host: String) {
        missing.remove(host.lowercased())
        let target = file(for: host)
        // Draw at 32 px (2×) so the file stays tiny whatever size the site served.
        let side = 32
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.representation(using: .png, properties: [:]) else { return }
        DispatchQueue.global(qos: .utility).async { try? data.write(to: target, options: .atomic) }
    }
}
