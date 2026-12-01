import AppKit

extension HugeIcon {
    private static var cache: [String: NSImage] = [:]

    /// The icon as a template image (tinted by `contentTintColor`), drawn at `size` points with the
    /// given stroke width (Hugeicons' default is 1.5 on its 24pt grid).
    func image(size: CGFloat = 16, stroke: CGFloat = 1.5, label: String? = nil) -> NSImage {
        let key = "\(rawValue)-\(size)-\(stroke)"
        if let cached = Self.cache[key] {
            let copy = cached.copy() as! NSImage
            copy.accessibilityDescription = label
            return copy
        }
        // Peek draws its own set; Peek Legacy keeps Hugeicons.
        let source = Edition.isLegacy ? svgBody : PeekIcons.body(for: self)
        let body = source.replacingOccurrences(of: "stroke-width=\"1.5\"", with: "stroke-width=\"\(stroke)\"")
        let svg = #"<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24" viewBox="0 0 24 24" fill="none">"#
            + body + "</svg>"
        let image = NSImage(data: Data(svg.utf8)) ?? NSImage(size: NSSize(width: size, height: size))
        image.size = NSSize(width: size, height: size)
        image.isTemplate = true
        Self.cache[key] = image
        let copy = image.copy() as! NSImage
        copy.accessibilityDescription = label
        return copy
    }
}
