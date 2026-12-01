import AppKit
import QuartzCore

/// Peek's look: colors, type and the dot dither behind the new tab globe, the Profile ticket and the
/// app icon (scripts/icon-art.py mirrors Dither.sphere). Peek Legacy draws none of these.
enum Look {
    nonisolated static func isDark(_ a: NSAppearance) -> Bool { a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
    nonisolated static func rgb(_ v: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255,
                blue: CGFloat(v & 0xff) / 255, alpha: alpha)
    }

    static func mono(_ size: CGFloat, _ weight: NSFont.Weight = .medium) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: weight)
    }

    static func display(_ size: CGFloat, _ weight: NSFont.Weight = .heavy, width: NSFont.Width = .condensed) -> NSFont {
        .systemFont(ofSize: size, weight: weight, width: width)
    }

    /// An uppercase mono label with a little tracking.
    static func label(_ text: String, size: CGFloat = 10.5, color: NSColor, weight: NSFont.Weight = .medium) -> NSAttributedString {
        NSAttributedString(string: text.uppercased(), attributes: [
            .font: mono(size, weight), .foregroundColor: color, .kern: size * 0.08,
        ])
    }
}

// MARK: - Dither

/// Ordered dithering on a 4×4 Bayer grid: tone is carried by how many dots are on, never by blur or alpha.
enum Dither {
    private static let bayer: [CGFloat] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { (CGFloat($0) + 0.5) / 16 }

    static func threshold(_ i: Int, _ j: Int) -> CGFloat { bayer[(j & 3) * 4 + (i & 3)] }

    /// A bitmap context in points, `scale` pixels per point, origin top-left.
    static func image(_ size: CGSize, scale: CGFloat, _ draw: (CGContext) -> Void) -> CGImage? {
        let w = max(1, Int(ceil(size.width * scale))), h = max(1, Int(ceil(size.height * scale)))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.setShouldAntialias(true)
        draw(ctx)
        return ctx.makeImage()
    }

    /// Fills cells of `cell` points wherever `tone(i, j)` beats the Bayer threshold. Square dots, or round.
    static func fill(_ ctx: CGContext, cols: Int, rows: Int, cell: CGFloat, round: Bool, color: CGColor,
                     _ tone: (Int, Int) -> CGFloat) {
        ctx.setFillColor(color)
        let gap = max(0.6, cell * 0.18)
        for j in 0..<rows {
            for i in 0..<cols {
                let v = tone(i, j)
                guard v > threshold(i, j) else { continue }
                let r = CGRect(x: CGFloat(i) * cell + gap / 2, y: CGFloat(j) * cell + gap / 2, width: cell - gap, height: cell - gap)
                if round { ctx.fillEllipse(in: r) } else { ctx.fill(r) }
            }
        }
    }

    /// True halftone: a dot in every cell, its area following `tone` (0…1).
    static func halftone(_ ctx: CGContext, size: CGSize, cell: CGFloat, color: CGColor, _ tone: (CGFloat, CGFloat) -> CGFloat) {
        ctx.setFillColor(color)
        var y: CGFloat = 0
        while y < size.height {
            var x: CGFloat = 0
            while x < size.width {
                let v = min(1, tone(x / size.width, y / size.height))
                if v > 0.02 {
                    let d = cell * 1.05 * sqrt(v)
                    ctx.fillEllipse(in: CGRect(x: x + (cell - d) / 2, y: y + (cell - d) / 2, width: d, height: d))
                }
                x += cell
            }
            y += cell
        }
    }

    /// The Peek sphere as dots: lit side dense, far side sparse, lat/long lines solid, fading toward the
    /// bottom like the original mark. `phase` turns it. Returns -1 outside the sphere.
    static func sphere(_ nx: CGFloat, _ ny: CGFloat, phase: CGFloat) -> CGFloat {
        let r2 = nx * nx + ny * ny
        guard r2 <= 1 else { return -1 }
        let z = sqrt(1 - r2)
        let ca = cos(phase), sa = sin(phase)
        let xr = nx * ca - z * sa, zr = nx * sa + z * ca
        let lat = asin(ny), lon = atan2(xr, zr)
        let step = CGFloat.pi / 7
        func off(_ v: CGFloat) -> CGFloat { abs((((v / step).truncatingRemainder(dividingBy: 1)) + 1.5).truncatingRemainder(dividingBy: 1) - 0.5) }
        let w: CGFloat = 0.11
        let onGrid = off(lat) < w || off(lon) < w * 1.2 / max(0.25, cos(lat))
        let light = max(0, -0.45 * nx - 0.55 * ny + 0.7 * z)
        let rim: CGFloat = r2 > 0.93 ? 0.9 : 0
        var v = max(light * 0.55, onGrid ? 0.95 : 0, rim)
        v *= 1 - ((ny + 1) / 2) * 0.55
        return v
    }

    /// The sphere drawn into a square of `side` points with `cells` dots across.
    static func sphereImage(side: CGFloat, cells: Int, phase: CGFloat, color: CGColor, round: Bool, scale: CGFloat) -> CGImage? {
        image(CGSize(width: side, height: side), scale: scale) { ctx in
            let cell = side / CGFloat(cells)
            fill(ctx, cols: cells, rows: cells, cell: cell, round: round, color: color) { i, j in
                let nx = ((CGFloat(i) + 0.5) / CGFloat(cells)) * 2 - 1
                let ny = ((CGFloat(j) + 0.5) / CGFloat(cells)) * 2 - 1
                return sphere(nx * 1.04, ny * 1.04, phase: phase)
            }
        }
    }
}
