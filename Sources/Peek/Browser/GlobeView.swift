import AppKit
import QuartzCore

/// The Peek mark, live: the grid sphere turning slowly about its tilted axis. Drawn with the same geometry
/// as `PeekMark.svg` (a 1024 canvas, radius 330, tilted 30° toward the viewer, 16 meridians, three
/// parallels), with lines fading toward the bottom. Only the near side is drawn. It holds still when
/// Reduce Motion is on or the view isn't on screen.
final class GlobeView: NSView {
    var tint: NSColor = .labelColor { didSet { updateColors() } }
    /// Seconds per full turn.
    var period: CFTimeInterval = 26

    private let ink = CAGradientLayer()
    private let lines = CAShapeLayer()
    /// The sphere as ordered-dither dots (Peek Legacy draws lines), seen through a chrome gradient.
    private let dots = CALayer()
    private var link: CADisplayLink?
    private var start = CACurrentMediaTime()
    private var phase: CGFloat = 0
    private var lastSize = CGSize.zero

    private static let canvas: CGFloat = 1024
    private static let radius: CGFloat = 330
    private static let tilt: CGFloat = .pi / 6
    private static let meridians = 16
    private static let parallels: [CGFloat] = [35, 0, -35].map { $0 * .pi / 180 }
    private static let lineWidth: CGFloat = 9

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        lines.fillColor = nil
        lines.strokeColor = NSColor.black.cgColor
        lines.lineCap = .round
        lines.lineJoin = .round
        ink.mask = lines
        if !Edition.isLegacy {
            dots.magnificationFilter = .nearest
            dots.actions = ["contents": NSNull(), "frame": NSNull(), "bounds": NSNull(), "position": NSNull()]
            ink.mask = dots
        }
        layer?.addSublayer(ink)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Peek")
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ink.frame = bounds
        lines.frame = bounds
        dots.frame = bounds
        CATransaction.commit()
        if bounds.size != lastSize { lastSize = bounds.size; redraw() }
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        guard window != nil else { return }
        let l = displayLink(target: self, selector: #selector(tick))
        // A slow turn: 30 fps is plenty and halves the work.
        l.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        l.add(to: .main, forMode: .common)
        link = l
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard !isHiddenOrHasHiddenAncestor, window?.occlusionState.contains(.visible) == true,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            // Pick up where it left off rather than jumping when it resumes.
            start = CACurrentMediaTime() - CFTimeInterval(phase) / (2 * .pi) * period
            return
        }
        let t = CACurrentMediaTime() - start
        phase = CGFloat(t.truncatingRemainder(dividingBy: period) / period) * 2 * .pi
        redraw()
    }

    private func redrawDots(_ side: CGFloat) {
        // About the line sphere's footprint (radius 330 of 1024), a dot every ~3pt.
        let d = (side * 0.7).rounded()
        let cells = max(12, Int(d / 3))
        let scale = window?.backingScaleFactor ?? 2
        let image = Dither.image(bounds.size, scale: scale) { ctx in
            ctx.translateBy(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2)
            let cell = d / CGFloat(cells)
            Dither.fill(ctx, cols: cells, rows: cells, cell: cell, round: true, color: NSColor.white.cgColor) { i, j in
                let nx = ((CGFloat(i) + 0.5) / CGFloat(cells)) * 2 - 1
                let ny = ((CGFloat(j) + 0.5) / CGFloat(cells)) * 2 - 1
                return Dither.sphere(nx * 1.04, ny * 1.04, phase: -phase)
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        dots.contentsScale = scale
        dots.contents = image
        CATransaction.commit()
    }

    private func updateColors() {
        if !Edition.isLegacy {
            // Chrome: bright and dark bands across the sphere, like polished metal catching a light.
            let dark = Look.isDark(effectiveAppearance)
            let stops: [UInt32] = dark ? [0xFFFFFF, 0x9A9DA3, 0xF4F5F7, 0x55585E, 0xD6D8DC]
                                       : [0x3A3B40, 0x9EA1A7, 0x1E1F22, 0x7D8086, 0x2A2B2F]
            ink.colors = stops.map { Look.rgb($0).cgColor }
            ink.locations = [0, 0.3, 0.5, 0.72, 1]
            ink.startPoint = CGPoint(x: 0.15, y: 0.1)
            ink.endPoint = CGPoint(x: 0.85, y: 0.9)
            return
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let c = tint.usingColorSpace(.sRGB) ?? tint
            ink.colors = [c.cgColor, c.withAlphaComponent(c.alphaComponent * 0.7).cgColor,
                          c.withAlphaComponent(c.alphaComponent * 0.12).cgColor]
        }
        // The SVG's gradient runs from the top of the sphere (y 182) to its bottom (y 842).
        ink.locations = [0, 0.55, 1]
        ink.startPoint = CGPoint(x: 0.5, y: 182 / Self.canvas)
        ink.endPoint = CGPoint(x: 0.5, y: 842 / Self.canvas)
    }

    private func redraw() {
        let side = min(bounds.width, bounds.height)
        guard side > 0 else { return }
        if !Edition.isLegacy { redrawDots(side); return }
        let scale = side / Self.canvas
        let origin = CGPoint(x: bounds.midX, y: bounds.midY)
        let r = Self.radius * scale
        let ct = cos(Self.tilt), st = sin(Self.tilt)

        // A point on the sphere, projected: x right, y down, z toward the viewer.
        func project(_ lat: CGFloat, _ lon: CGFloat) -> (CGPoint, CGFloat) {
            let x = cos(lat) * sin(lon), y = sin(lat), z = cos(lat) * cos(lon)
            let y2 = y * ct - z * st, z2 = y * st + z * ct
            return (CGPoint(x: origin.x + r * x, y: origin.y - r * y2), z2)
        }
        let path = CGMutablePath()
        // Adds the visible stretches of a curve, ending exactly on the outline where it turns away.
        func addVisible(_ samples: [(CGPoint, CGFloat)]) {
            var drawing = false
            for i in samples.indices {
                let (p, z) = samples[i]
                if z >= 0 {
                    if !drawing {
                        if i > 0, samples[i - 1].1 < 0 {
                            path.move(to: crossing(samples[i - 1], samples[i]))
                            path.addLine(to: p)
                        } else {
                            path.move(to: p)
                        }
                        drawing = true
                    } else {
                        path.addLine(to: p)
                    }
                } else if drawing {
                    path.addLine(to: crossing(samples[i - 1], samples[i]))
                    drawing = false
                }
            }
        }
        func crossing(_ a: (CGPoint, CGFloat), _ b: (CGPoint, CGFloat)) -> CGPoint {
            let t = a.1 / (a.1 - b.1)
            return CGPoint(x: a.0.x + (b.0.x - a.0.x) * t, y: a.0.y + (b.0.y - a.0.y) * t)
        }

        path.addEllipse(in: CGRect(x: origin.x - r, y: origin.y - r, width: 2 * r, height: 2 * r))
        for lat in Self.parallels {
            addVisible((0...96).map { project(lat, 2 * .pi * CGFloat($0) / 96) })
        }
        let step = 2 * .pi / CGFloat(Self.meridians)
        for m in 0..<Self.meridians {
            let lon = CGFloat(m) * step + phase
            addVisible((0...64).map { project(.pi / 2 - .pi * CGFloat($0) / 64, lon) })
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        lines.lineWidth = Self.lineWidth * scale
        lines.path = path
        CATransaction.commit()
    }
}
