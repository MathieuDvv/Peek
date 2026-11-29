import AppKit

extension NSColor {
    /// Parses "#rgb", "#rrggbb", "#rrggbbaa", "rgb(r, g, b)" and "rgba(r, g, b, a)".
    static func parseCSS(_ raw: String) -> NSColor? {
        let s = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if s.hasPrefix("#") {
            var hex = String(s.dropFirst())
            if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard hex.count == 6 || hex.count == 8, let v = UInt64(hex, radix: 16) else { return nil }
            let has = hex.count == 8
            let r = CGFloat((v >> (has ? 24 : 16)) & 0xff) / 255
            let g = CGFloat((v >> (has ? 16 : 8)) & 0xff) / 255
            let b = CGFloat((v >> (has ? 8 : 0)) & 0xff) / 255
            let a = has ? CGFloat(v & 0xff) / 255 : 1
            return NSColor(srgbRed: r, green: g, blue: b, alpha: a)
        }
        guard let open = s.firstIndex(of: "("), let close = s.lastIndex(of: ")") else { return nil }
        let parts = s[s.index(after: open)..<close]
            .split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" })
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 3 else { return nil }
        let a = parts.count >= 4 ? parts[3] : 1
        return NSColor(srgbRed: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: a)
    }

    var luminance: CGFloat {
        guard let c = usingColorSpace(.sRGB) else { return 1 }
        func lin(_ component: CGFloat) -> CGFloat {
            let v = min(1, max(0, component))
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
    }

    /// Black or white, whichever reads better on this color.
    var contrastingText: NSColor {
        let l = luminance
        let blackContrast = (l + 0.05) / 0.05
        let whiteContrast = 1.05 / (l + 0.05)
        return blackContrast >= whiteContrast ? .black : .white
    }

    func opaque(over background: NSColor) -> NSColor {
        guard let color = usingColorSpace(.sRGB) else { return background }
        return color.withAlphaComponent(1).blended(withFraction: 1 - color.alphaComponent, of: background) ?? background
    }

    /// The dominant color of an image: the most common color after coarse quantization, so a header
    /// band wins over thin page margins, text and logos.
    static func dominant(of image: NSImage) -> NSColor? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = 48, h = 16
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var buckets: [Int: (n: Int, r: Int, g: Int, b: Int)] = [:]
        for i in stride(from: 0, to: px.count, by: 4) {
            let r = Int(px[i]), g = Int(px[i + 1]), b = Int(px[i + 2])
            let key = (r >> 4) << 8 | (g >> 4) << 4 | (b >> 4)
            let e = buckets[key] ?? (0, 0, 0, 0)
            buckets[key] = (e.n + 1, e.r + r, e.g + g, e.b + b)
        }
        guard let best = buckets.values.max(by: { $0.n < $1.n }) else { return nil }
        return NSColor(srgbRed: CGFloat(best.r) / CGFloat(best.n) / 255, green: CGFloat(best.g) / CGFloat(best.n) / 255,
                       blue: CGFloat(best.b) / CGFloat(best.n) / 255, alpha: 1)
    }
}

extension NSImage {
    /// The average luminance of an image's visible pixels (nil when it has none), used to spot
    /// dark favicons that would disappear on a dark background.
    var averageLuminance: CGFloat? {
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let w = 12, h = 12
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var total: CGFloat = 0, weight: CGFloat = 0
        for i in stride(from: 0, to: px.count, by: 4) {
            let a = CGFloat(px[i + 3]) / 255
            guard a > 0.3 else { continue }
            let c = NSColor(srgbRed: CGFloat(px[i]) / 255 / a, green: CGFloat(px[i + 1]) / 255 / a,
                            blue: CGFloat(px[i + 2]) / 255 / a, alpha: 1)
            total += c.luminance * a
            weight += a
        }
        return weight > 0 ? total / weight : nil
    }
}

extension NSView {
    /// `color` fixed to this view's appearance. System colors like `labelColor` are dynamic, but
    /// `withAlphaComponent` and attributed-string colors lock in whatever appearance is current when they
    /// are made: outside of drawing that can be macOS's (dark) rather than Peek's chosen (light) theme.
    func resolve(_ color: NSColor) -> NSColor {
        var out = color
        effectiveAppearance.performAsCurrentDrawingAppearance { out = NSColor(cgColor: color.cgColor) ?? color }
        return out
    }
}
