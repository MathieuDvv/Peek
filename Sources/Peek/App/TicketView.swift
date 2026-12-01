import AppKit
import QuartzCore
import UniformTypeIdentifiers

/// The Profile ticket: a pass for this Mac. A dark face (the send button's) in a ring of liquid
/// metal, with chrome type, laid out like a logistics label: a big pass number up the left edge, the name
/// and a grid of local stats, a halftone band, a tear line and a barcode stub. It tilts in 3D toward the
/// pointer; a sheen and a disc of halftone dots follow it, and the metal surges. Every number is counted on
/// this Mac; nothing here leaves Peek.
final class TicketView: NSView {
    static let cardSize = NSSize(width: 300, height: 540)
    static let margin: CGFloat = 28
    private static let radius: CGFloat = 22
    private static let rimWidth: CGFloat = 2.5

    let card = TicketCard(frame: NSRect(origin: .zero, size: TicketView.cardSize))
    private let rim = MetallicRim()
    private let sheen = CAGradientLayer()
    private let glare = CALayer()
    private var calm: DispatchWorkItem?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        translatesAutoresizingMaskIntoConstraints = false
        let size = NSSize(width: Self.cardSize.width + 2 * Self.margin, height: Self.cardSize.height + 2 * Self.margin)
        widthAnchor.constraint(equalToConstant: size.width).isActive = true
        heightAnchor.constraint(equalToConstant: size.height).isActive = true

        card.wantsLayer = true
        card.layer?.cornerRadius = Self.radius
        card.layer?.cornerCurve = .continuous
        card.layer?.masksToBounds = true
        rim.cornerRadius = Self.radius + Self.rimWidth
        rim.rimWidth = Self.rimWidth + 0.5
        rim.speed = 0.25
        rim.time = 2.6
        addSubview(rim)
        addSubview(card)

        // A soft diagonal band of light, Y2K chrome style.
        sheen.colors = [NSColor.white.withAlphaComponent(0).cgColor, NSColor.white.withAlphaComponent(0.16).cgColor,
                        NSColor.white.withAlphaComponent(0).cgColor]
        sheen.locations = [0.35, 0.5, 0.65]
        sheen.startPoint = CGPoint(x: 0, y: 0)
        sheen.endPoint = CGPoint(x: 1, y: 1)
        sheen.opacity = 0
        glare.opacity = 0
        for l in [sheen, glare] {
            l.actions = ["position": NSNull(), "contents": NSNull(), "bounds": NSNull(), "frame": NSNull()]
            card.layer?.addSublayer(l)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    func reload() {
        card.stats = TicketCard.Stats.current()
        card.needsDisplay = true
        setAccessibilityLabel("Peek pass \(card.stats.number) for \(card.stats.name)")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { reload(); renderGlare() }
    }

    override func layout() {
        super.layout()
        let f = NSRect(x: Self.margin, y: Self.margin, width: Self.cardSize.width, height: Self.cardSize.height)
        card.frame = f
        rim.frame = f.insetBy(dx: -Self.rimWidth, dy: -Self.rimWidth)
        sheen.frame = CGRect(x: -f.width, y: -f.height, width: f.width * 3, height: f.height * 3)
    }

    // MARK: Tilt

    private var tiltAllowed: Bool { Prefs.ticketTilt && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Perspective plus rotation about the card's center (backing layers anchor at their corner).
    private func transform(rx: CGFloat, ry: CGFloat) -> CATransform3D {
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        var p = CATransform3DIdentity
        p.m34 = -1 / 900
        let r = CATransform3DConcat(CATransform3DMakeRotation(rx, 1, 0, 0), CATransform3DMakeRotation(ry, 0, 1, 0))
        let toOrigin = CATransform3DMakeTranslation(-c.x, -c.y, 0)
        let back = CATransform3DMakeTranslation(c.x, c.y, 0)
        return CATransform3DConcat(CATransform3DConcat(CATransform3DConcat(toOrigin, r), p), back)
    }

    override func mouseMoved(with event: NSEvent) {
        guard tiltAllowed, let layer else { return }
        let p = convert(event.locationInWindow, from: nil)
        let px = max(-0.5, min(0.5, (p.x - bounds.midX) / bounds.width))
        let py = max(-0.5, min(0.5, (p.y - bounds.midY) / bounds.height))
        layer.removeAnimation(forKey: "settle")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The side under the pointer presses away, like a card held at its edges.
        layer.sublayerTransform = transform(rx: -py * 0.32, ry: px * 0.38)
        let local = card.convert(p, from: self)
        glare.position = local
        glare.opacity = 0.55
        // The sheen slides against the pointer, so the light seems fixed while the card turns.
        sheen.position = CGPoint(x: card.bounds.midX - px * card.bounds.width * 1.4,
                                 y: card.bounds.midY - py * card.bounds.height * 1.4)
        sheen.opacity = 1
        CATransaction.commit()
    }

    override func mouseEntered(with event: NSEvent) {
        mouseMoved(with: event)
        surge(to: 1.2)
    }

    override func mouseExited(with event: NSEvent) {
        settle()
        surge(to: 0.25)
    }

    private func surge(to speed: Double) {
        calm?.cancel()
        rim.speed = 2.4
        let work = DispatchWorkItem { [weak self] in self?.rim.speed = speed }
        calm = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    private func settle() {
        guard let layer else { return }
        let spring = CASpringAnimation(keyPath: "sublayerTransform")
        spring.fromValue = NSValue(caTransform3D: layer.presentation()?.sublayerTransform ?? layer.sublayerTransform)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.damping = 14
        spring.stiffness = 160
        spring.duration = spring.settlingDuration
        layer.sublayerTransform = CATransform3DIdentity
        layer.add(spring, forKey: "settle")
        for l in [glare, sheen] {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = l.opacity
            fade.toValue = 0
            fade.duration = 0.3
            l.opacity = 0
            l.add(fade, forKey: "fade")
        }
    }

    /// The glare: a disc of white halftone dots, moved under the pointer.
    private func renderGlare() {
        let side: CGFloat = 460
        let scale = window?.backingScaleFactor ?? 2
        glare.contents = Dither.image(CGSize(width: side, height: side), scale: scale) { ctx in
            Dither.halftone(ctx, size: CGSize(width: side, height: side), cell: 6, color: NSColor.white.cgColor) { x, y in
                let v = max(0, 1 - hypot(x - 0.5, y - 0.5) * 2)
                return v * v * 0.55
            }
        }
        glare.contentsScale = scale
        glare.bounds = CGRect(x: 0, y: 0, width: side, height: side)
    }

    // MARK: Export

    func pngData() -> Data? {
        guard let rep = card.bitmapImageRepForCachingDisplay(in: card.bounds) else { return nil }
        card.cacheDisplay(in: card.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}

/// The printed face of the ticket, drawn in one pass so it stays crisp at any tilt.
final class TicketCard: NSView {
    struct Stats {
        var number = "0000"
        var name = ""
        var cells: [(String, String)] = []

        static func current() -> Stats {
            var s = Stats()
            let first = Prefs.firstLaunch
            let earliest = History.entries.map(\.lastVisit).min().map { min($0, first) } ?? first
            s.number = String(format: "%04d", abs(Int(first.timeIntervalSince1970) / 7) % 10000)
            s.name = Prefs.ticketName.isEmpty ? "Operator" : Prefs.ticketName
            let since = DateFormatter()
            since.dateFormat = "dd.MM.yy"
            let pages = History.entries.reduce(0) { $0 + $1.visits }
            let sites = Set(History.entries.compactMap { $0.url.host }).count
            let tabs = AppDelegate.shared.windows.filter { !$0.isPrivateWindow }.flatMap(\.tabs)
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
            s.cells = [
                ("Since", since.string(from: earliest)), ("Build", version),
                ("Pages read", grouped(pages)), ("Sites", grouped(sites)),
                ("Tabs open", grouped(tabs.count)), ("Bookmarks", grouped(Bookmarks.entries.count)),
            ]
            return s
        }

        private static func grouped(_ n: Int) -> String {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.groupingSeparator = " "
            f.groupingSize = 3
            return f.string(from: NSNumber(value: n)) ?? "\(n)"
        }
    }

    var stats = Stats()
    override var isFlipped: Bool { true }

    private static let column: CGFloat = 84
    private static let stubTop: CGFloat = 412
    private static let silver = NSColor(white: 1, alpha: 0.92)
    private static let dim = NSColor(white: 1, alpha: 0.5)
    private static let hair = NSColor(white: 1, alpha: 0.16)

    /// Polished chrome, top to bottom: the same bands as the dotted globe.
    private static let chrome = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                                           colors: [0xFFFFFF, 0x9A9DA3, 0xF4F5F7, 0x55585E, 0xD6D8DC].map { Look.rgb($0).cgColor } as CFArray,
                                           locations: [0, 0.3, 0.5, 0.72, 1])!

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let W = bounds.width

        // The send button's face: #2a2a2a at the top to black.
        let face = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [Look.rgb(0x2A2A2A).cgColor, NSColor.black.cgColor] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(face, start: .zero, end: CGPoint(x: 0, y: bounds.height), options: [])

        // Left column: the pass number in chrome, reading upward.
        Self.hair.setFill()
        NSRect(x: Self.column, y: 0, width: 1, height: Self.stubTop).fill()
        // Sized so the digits' height (their width once turned) fills the column with an even gutter.
        let probe = Look.display(100, .black, width: .compressed)
        let numberFont = Look.display(100 * (Self.column - 22) / probe.capHeight, .black, width: .compressed)
        ctx.saveGState()
        ctx.translateBy(x: (Self.column - numberFont.capHeight) / 2 - (numberFont.ascender - numberFont.capHeight), y: Self.stubTop - 16)
        ctx.rotate(by: -.pi / 2)
        chromeText(stats.number, font: numberFont, at: .zero, in: ctx)
        ctx.restoreGState()

        // Header.
        let x0 = Self.column + 14, w = W - x0 - 16
        Look.label("Peek", size: 9.5, color: Self.silver, weight: .bold).draw(at: NSPoint(x: x0, y: 16))
        Look.label("Operator pass", size: 9.5, color: Self.dim).draw(at: NSPoint(x: x0, y: 29))
        if let mark = Dither.sphereImage(side: 34, cells: 17, phase: 0.5, color: NSColor.white.cgColor, round: true,
                                         scale: window?.backingScaleFactor ?? 2) {
            ctx.saveGState()
            ctx.translateBy(x: W - 16 - 34, y: 14 + 34)
            ctx.scaleBy(x: 1, y: -1)
            ctx.clip(to: CGRect(x: 0, y: 0, width: 34, height: 34), mask: mark)
            ctx.drawLinearGradient(Self.chrome, start: CGPoint(x: 0, y: 34), end: .zero, options: [])
            ctx.restoreGState()
        }

        // Name.
        let nameStyle = NSMutableParagraphStyle()
        nameStyle.lineHeightMultiple = 0.88
        nameStyle.lineBreakMode = .byWordWrapping
        NSAttributedString(string: stats.name.uppercased(), attributes: [
            .font: Look.display(30, .heavy), .foregroundColor: NSColor.white, .paragraphStyle: nameStyle,
        ]).draw(with: NSRect(x: x0, y: 60, width: w, height: 64), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])

        // Stats grid: hairlines, mono labels, condensed numbers.
        let gridTop: CGFloat = 134, cellH: CGFloat = 44, half = w / 2
        Self.dim.setFill()
        NSRect(x: x0, y: gridTop, width: w, height: 1).fill()
        let showStats = Prefs.ticketStats
        for (k, cell) in stats.cells.enumerated() {
            let col = CGFloat(k % 2), row = CGFloat(k / 2)
            let cx = x0 + col * half + (col == 0 ? 0 : 9)
            let cy = gridTop + row * cellH
            Self.hair.setFill()
            NSRect(x: x0, y: cy + cellH, width: w, height: 1).fill()
            if col == 0 { NSRect(x: x0 + half, y: cy + 1, width: 1, height: cellH - 1).fill() }
            Look.label(cell.0, size: 8, color: Self.dim).draw(at: NSPoint(x: cx, y: cy + 7))
            NSAttributedString(string: showStats ? cell.1 : "—", attributes: [
                .font: Look.display(19, .bold), .foregroundColor: Self.silver,
            ]).draw(at: NSPoint(x: cx, y: cy + 19))
        }

        // Halftone band, denser toward the stub, in chrome.
        let bandTop = gridTop + 3 * cellH + 14
        let band = NSRect(x: x0, y: bandTop, width: w, height: Self.stubTop - bandTop - 14)
        if let dots = Dither.image(band.size, scale: window?.backingScaleFactor ?? 2, { c in
            Dither.halftone(c, size: band.size, cell: 6.5, color: NSColor.white.cgColor) { x, y in pow(x * 0.5 + y * 0.8, 1.7) - 0.06 }
        }) {
            ctx.saveGState()
            ctx.translateBy(x: band.minX, y: band.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.clip(to: CGRect(origin: .zero, size: band.size), mask: dots)
            ctx.drawLinearGradient(Self.chrome, start: CGPoint(x: 0, y: band.height), end: CGPoint(x: band.width, y: 0), options: [])
            ctx.restoreGState()
        }
        Self.silver.setFill()
        crosshair(at: NSPoint(x: band.maxX - 7, y: band.minY + 7))

        // Tear line, with a punched hole at each end.
        ctx.saveGState()
        ctx.setLineDash(phase: 0, lengths: [4, 4])
        ctx.setLineWidth(1)
        ctx.setStrokeColor(Self.dim.cgColor)
        ctx.move(to: CGPoint(x: 18, y: Self.stubTop))
        ctx.addLine(to: CGPoint(x: W - 18, y: Self.stubTop))
        ctx.strokePath()
        ctx.restoreGState()
        Chrome.page.setFill()
        for x in [CGFloat(9), W - 9] {
            NSBezierPath(ovalIn: NSRect(x: x - 4, y: Self.stubTop - 4, width: 8, height: 8)).fill()
        }

        // Stub: barcode, code line, chrome stamp.
        Self.silver.setFill()
        var seed = UInt32(truncatingIfNeeded: Int(stats.number) ?? 417) &+ 16807
        func rnd() -> CGFloat { seed = seed &* 16807 % 2147483647; return CGFloat(seed % 1000) / 1000 }
        var bx: CGFloat = 16
        while bx < 194 {
            let bw = (rnd() * 3).rounded(.up) * 1.2
            if rnd() > 0.42 { NSRect(x: bx, y: Self.stubTop + 20, width: bw, height: 60).fill() }
            bx += bw + 1
        }
        let year = Calendar.current.component(.year, from: Date()) % 100
        Look.label("PK-\(stats.number)-\(year) · Admit one browser", size: 8.5, color: Self.dim).draw(at: NSPoint(x: 16, y: Self.stubTop + 92))
        let stampFont = Look.display(46, .black, width: .compressed)
        chromeText("P", font: stampFont, at: NSPoint(x: W - 54, y: Self.stubTop + 12), in: ctx)
        chromeText("01", font: stampFont, at: NSPoint(x: W - 64, y: Self.stubTop + 54), in: ctx)
    }

    /// Text filled with the chrome gradient: the glyphs clip, the gradient paints. `point` is the top-left of
    /// the line box in this (flipped) view's coordinates, or the current transform's.
    private func chromeText(_ text: String, font: NSFont, at point: NSPoint, in ctx: CGContext) {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font, .kern: -1.5]))
        let bounds = CTLineGetImageBounds(line, ctx)
        ctx.saveGState()
        ctx.translateBy(x: point.x, y: point.y + font.ascender)
        ctx.scaleBy(x: 1, y: -1)
        ctx.textPosition = .zero
        ctx.setTextDrawingMode(.clip)
        CTLineDraw(line, ctx)
        ctx.drawLinearGradient(Self.chrome, start: CGPoint(x: 0, y: font.capHeight), end: CGPoint(x: bounds.width * 0.3, y: 0),
                               options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
    }

    private func crosshair(at p: NSPoint) {
        NSRect(x: p.x - 6, y: p.y - 0.5, width: 12, height: 1).fill()
        NSRect(x: p.x - 0.5, y: p.y - 6, width: 1, height: 12).fill()
    }
}

// MARK: - Settings

extension Prefs {
    /// When Peek first showed the Profile ticket: the "since" date when history doesn't go further back.
    static var firstLaunch: Date {
        if let d = UserDefaults.standard.object(forKey: "profile.firstLaunch") as? Date { return d }
        let now = Date()
        UserDefaults.standard.set(now, forKey: "profile.firstLaunch")
        return now
    }

    static var ticketName: String {
        get { UserDefaults.standard.string(forKey: "profile.ticketName") ?? NSFullUserName() }
        set { UserDefaults.standard.set(newValue, forKey: "profile.ticketName") }
    }

    static var ticketStats: Bool {
        get { UserDefaults.standard.object(forKey: "profile.ticketStats") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "profile.ticketStats") }
    }

    static var ticketTilt: Bool {
        get { UserDefaults.standard.object(forKey: "profile.ticketTilt") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "profile.ticketTilt") }
    }
}
