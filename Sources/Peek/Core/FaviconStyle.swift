import AppKit

/// Makes every site's favicon sit well in a tab, whatever the site shipped. It looks at the
/// icon once and picks one small transformation:
/// - **Tile** (an opaque square, like X's or YouTube's app icons): rounded into a 3.5pt tile with a hairline
///   rim, so square logos stop looking like stickers.
/// - **Glyph** (a one-color mark that would vanish on the tab, like a black logo on a dark tab): recolored
///   to the tab's text color, instead of sitting on a light plate.
/// - **Low-contrast color logo**: set on a small flat disc, light on dark tabs and dark on light ones.
/// - **Anything else**: kept, but its visible part is scaled to fill the same box, so tiny and huge icons
///   line up.
enum FaviconStyle {
    private static let cache = NSCache<NSString, NSImage>()
    static let side: CGFloat = 16

    private struct Profile {
        var coverage: CGFloat = 0       // share of pixels that are opaque
        var edgesOpaque = false         // the outer ring is solid: a tile
        var luminance: CGFloat = 0.5    // of the visible pixels
        var saturation: CGFloat = 0     // of the visible pixels
        var box = CGRect(x: 0, y: 0, width: 1, height: 1) // visible part, in unit coordinates (y up)
    }

    /// The favicon prepared for a tab whose background is `background` and text is `text`.
    static func tab(_ image: NSImage, background: NSColor, text: NSColor) -> NSImage {
        guard !image.isTemplate else { return image }
        let darkBackground = background.luminance < 0.35
        let key = "\(ObjectIdentifier(image).hashValue)-\(darkBackground)-\(text.luminance > 0.5)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), let p = profile(of: cg) else { return image }
        let contrast = abs(p.luminance - background.luminance)
        let out: NSImage
        if p.edgesOpaque && p.coverage > 0.8 {
            out = tile(cg)
        } else if p.saturation < 0.18 && contrast < 0.35 {
            out = recolored(cg, box: p.box, to: text)
        } else if contrast < 0.18 {
            out = onDisc(cg, box: p.box, dark: darkBackground)
        } else {
            out = fitted(cg, box: p.box)
        }
        out.accessibilityDescription = image.accessibilityDescription
        cache.setObject(out, forKey: key)
        return out
    }

    // MARK: Looking

    private static func profile(of cg: CGImage) -> Profile? {
        let n = 32
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var p = Profile()
        var opaque = 0, edge = 0, edgeOpaque = 0
        var lum: CGFloat = 0, sat: CGFloat = 0, weight: CGFloat = 0
        var minX = n, minY = n, maxX = -1, maxY = -1
        for y in 0..<n {
            for x in 0..<n {
                let i = (y * n + x) * 4
                let a = CGFloat(px[i + 3]) / 255
                let onEdge = x < 2 || y < 2 || x >= n - 2 || y >= n - 2
                if onEdge { edge += 1; if a > 0.85 { edgeOpaque += 1 } }
                guard a > 0.1 else { continue }
                if a > 0.85 { opaque += 1 }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                let r = CGFloat(px[i]) / 255 / a, g = CGFloat(px[i + 1]) / 255 / a, b = CGFloat(px[i + 2]) / 255 / a
                let c = NSColor(srgbRed: min(1, r), green: min(1, g), blue: min(1, b), alpha: 1)
                lum += c.luminance * a
                sat += (max(r, g, b) - min(r, g, b)) * a
                weight += a
            }
        }
        guard weight > 0 else { return nil }
        p.coverage = CGFloat(opaque) / CGFloat(n * n)
        p.edgesOpaque = CGFloat(edgeOpaque) / CGFloat(edge) > 0.9
        p.luminance = lum / weight
        p.saturation = sat / weight
        // Bitmap rows run top to bottom here; flip to unit coordinates with y up.
        p.box = CGRect(x: CGFloat(minX) / CGFloat(n), y: 1 - CGFloat(maxY + 1) / CGFloat(n),
                       width: CGFloat(maxX - minX + 1) / CGFloat(n), height: CGFloat(maxY - minY + 1) / CGFloat(n))
        return p
    }

    // MARK: Drawing

    private static func draw(_ body: @escaping (CGContext, CGRect) -> Void) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.interpolationQuality = .high
            body(ctx, rect)
            return true
        }
    }

    /// Where the visible part of the image lands when it fills `target`: its box scaled up to fit, centered.
    private static func placement(of box: CGRect, in target: CGRect) -> CGRect {
        let b = box.width > 0 && box.height > 0 ? box : CGRect(x: 0, y: 0, width: 1, height: 1)
        let scale = min(target.width / b.width, target.height / b.height)
        let full = CGSize(width: scale, height: scale)
        let visible = CGSize(width: b.width * scale, height: b.height * scale)
        let origin = CGPoint(x: target.midX - visible.width / 2 - b.minX * scale,
                             y: target.midY - visible.height / 2 - b.minY * scale)
        return CGRect(origin: origin, size: full)
    }

    private static func tile(_ cg: CGImage) -> NSImage {
        draw { ctx, rect in
            let r = rect.insetBy(dx: 0.5, dy: 0.5)
            let shape = CGPath(roundedRect: r, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
            ctx.saveGState()
            ctx.addPath(shape)
            ctx.clip()
            ctx.draw(cg, in: r)
            ctx.restoreGState()
            ctx.addPath(shape)
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.22).cgColor)
            ctx.setLineWidth(0.75)
            ctx.strokePath()
        }
    }

    private static func recolored(_ cg: CGImage, box: CGRect, to color: NSColor) -> NSImage {
        let fill = color.usingColorSpace(.sRGB)?.cgColor ?? color.cgColor
        return draw { ctx, rect in
            let at = placement(of: box, in: rect.insetBy(dx: 1, dy: 1))
            ctx.clip(to: at, mask: cg)
            ctx.setFillColor(fill)
            ctx.fill(rect)
        }
    }

    private static func onDisc(_ cg: CGImage, box: CGRect, dark: Bool) -> NSImage {
        draw { ctx, rect in
            let disc = rect.insetBy(dx: 0.5, dy: 0.5)
            ctx.setFillColor(Look.rgb(dark ? 0xE6E7EA : 0x2A2B2F).cgColor)
            ctx.fillEllipse(in: disc)
            ctx.draw(cg, in: placement(of: box, in: rect.insetBy(dx: 3.5, dy: 3.5)))
        }
    }

    private static func fitted(_ cg: CGImage, box: CGRect) -> NSImage {
        // Already fills its canvas: leave it exactly as drawn.
        if box.width > 0.86 && box.height > 0.86 { return NSImage(cgImage: cg, size: NSSize(width: side, height: side)) }
        return draw { ctx, rect in ctx.draw(cg, in: placement(of: box, in: rect.insetBy(dx: 1, dy: 1))) }
    }
}
