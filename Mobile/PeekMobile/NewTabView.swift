import SwiftUI

/// The new tab page, as on the Mac: the dotted chrome globe turning over a charcoal vignette, and nothing else
/// (the notch below is where you type), unless your Mac is reading something you can carry on with here.
struct NewTabView: View {
    @Environment(Browser.self) private var browser
    let openCommand: () -> Void

    var body: some View {
        ZStack {
            if browser.isPrivate {
                // Private: flat black, no glow, like a private window on the Mac.
                Color.black
                VStack(spacing: 14) {
                    PeekIcon(.incognito, size: 40).foregroundStyle(Look.secondary)
                    Text("Private").monoLabel(11).foregroundStyle(Look.secondary)
                    Text("Nothing from these tabs is kept or synced.")
                        .font(.system(size: 13)).foregroundStyle(Look.tertiary)
                }
                .offset(y: -30)
            } else {
                Vignette()
                VStack(spacing: 0) {
                    GlobeView().frame(width: 190, height: 190)
                }
                .offset(y: -30)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: openCommand)
    }
}

/// Carry on with what the Mac is reading: one tap follows it.
struct ContinueCard: View {
    @Environment(Browser.self) private var browser
    let tab: MacTab

    var body: some View {
        let color = tab.color ?? .darkGray
        Button { if browser.sync.connected { browser.follow() } else { browser.open(tab) } } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color(color))
                    .frame(width: 38, height: 38)
                    .overlay(Text(tab.initial).font(Look.display(19)).foregroundStyle(color.ink))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        LiveDot()
                        Text("Continue from \(browser.sync.device)").monoLabel(9.5).foregroundStyle(Look.secondary)
                    }
                    Text(tab.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(.white).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text("\(Int(((browser.sync.scroll[tab.id]?.y ?? 0) * 100).rounded()))%")
                    .font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(Look.secondary)
            }
            .padding(.horizontal, 10).padding(.vertical, 10)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.black.opacity(0.85)))
            .overlay(MetalRim(shape: RoundedRectangle(cornerRadius: 18, style: .continuous), width: 1.2, intensity: 0.8))
        }
        .buttonStyle(PressStyle())
    }
}

/// Peek's globe: ordered-dither dots on a 4×4 Bayer grid, solid on the lat/long lines, dense on the lit side,
/// fading toward the bottom, seen through a chrome gradient. A port of Dither.sphere on the Mac.
struct GlobeView: View {
    var period: Double = 36

    private static let bayer: [Double] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5].map { ($0 + 0.5) / 16 }

    private static func sphere(_ nx: Double, _ ny: Double, phase: Double) -> Double {
        let r2 = nx * nx + ny * ny
        guard r2 <= 1 else { return -1 }
        let z = (1 - r2).squareRoot()
        let ca = cos(phase), sa = sin(phase)
        let xr = nx * ca - z * sa, zr = nx * sa + z * ca
        let lat = asin(ny), lon = atan2(xr, zr)
        let step = Double.pi / 7
        func off(_ v: Double) -> Double { abs(((v / step).truncatingRemainder(dividingBy: 1) + 1.5).truncatingRemainder(dividingBy: 1) - 0.5) }
        let w = 0.11
        let onGrid = off(lat) < w || off(lon) < w * 1.2 / max(0.25, cos(lat))
        let light = max(0, -0.45 * nx - 0.55 * ny + 0.7 * z)
        let rim = r2 > 0.93 ? 0.9 : 0
        var v = max(light * 0.55, onGrid ? 0.95 : 0, rim)
        v *= 1 - ((ny + 1) / 2) * 0.55
        return v
    }

    private static let chrome = Gradient(stops: [
        .init(color: Color(red: 1, green: 1, blue: 1), location: 0),
        .init(color: Color(red: 0.604, green: 0.616, blue: 0.639), location: 0.3),
        .init(color: Color(red: 0.957, green: 0.961, blue: 0.969), location: 0.5),
        .init(color: Color(red: 0.333, green: 0.345, blue: 0.369), location: 0.72),
        .init(color: Color(red: 0.839, green: 0.847, blue: 0.863), location: 1),
    ])

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30)) { context in
            Canvas { ctx, size in
                let t = context.date.timeIntervalSinceReferenceDate
                let phase = (t.truncatingRemainder(dividingBy: period) / period) * 2 * .pi
                let side = min(size.width, size.height)
                let d = (side * 0.7).rounded()
                let cells = max(12, Int(d / 3))
                let cell = d / CGFloat(cells)
                let gap = max(0.6, cell * 0.18)
                let origin = CGPoint(x: (size.width - d) / 2, y: (size.height - d) / 2)
                var dots = Path()
                for j in 0..<cells {
                    for i in 0..<cells {
                        let nx = ((Double(i) + 0.5) / Double(cells)) * 2 - 1
                        let ny = ((Double(j) + 0.5) / Double(cells)) * 2 - 1
                        let v = Self.sphere(nx * 1.04, ny * 1.04, phase: -phase)
                        guard v > Self.bayer[(j & 3) * 4 + (i & 3)] else { continue }
                        dots.addEllipse(in: CGRect(x: origin.x + CGFloat(i) * cell + gap / 2, y: origin.y + CGFloat(j) * cell + gap / 2,
                                                   width: cell - gap, height: cell - gap))
                    }
                }
                ctx.fill(dots, with: .linearGradient(Self.chrome,
                                                     startPoint: CGPoint(x: origin.x + d * 0.15, y: origin.y + d * 0.1),
                                                     endPoint: CGPoint(x: origin.x + d * 0.85, y: origin.y + d * 0.9)))
            }
        }
        .accessibilityHidden(true)
    }
}
