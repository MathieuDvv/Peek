import AppKit
import WebKit

/// A screen to test a page on: its size in CSS pixels, its corner radius, and what it tells sites it is.
struct DeviceProfile: Equatable {
    enum Kind { case phone, tablet, desktop, responsive }
    enum Platform { case iOS, iPadOS, android, desktop }

    let name: String
    let size: CGSize
    let radius: CGFloat
    let kind: Kind
    let platform: Platform

    /// Sites should treat it as a touch device with a small screen.
    var mobile: Bool { platform == .iOS || platform == .android }
    var rotates: Bool { kind != .desktop }
    /// The bezel around the screen, in device points.
    var bezel: CGFloat {
        switch kind {
        case .phone: 11
        case .tablet: 15
        case .desktop, .responsive: 0
        }
    }

    /// iPads ask for desktop sites (as Safari does), so they keep Peek's own user agent.
    var userAgent: String? {
        switch platform {
        case .iOS:
            "Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(Browser.safariVersion) Mobile/15E148 Safari/604.1"
        case .android:
            "Mozilla/5.0 (Linux; Android 15; \(name)) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Mobile Safari/537.36"
        case .iPadOS, .desktop: nil
        }
    }

    static func responsive(mobile: Bool) -> DeviceProfile {
        DeviceProfile(name: "Responsive", size: .zero, radius: 10, kind: .responsive, platform: mobile ? .iOS : .desktop)
    }

    static let phones: [DeviceProfile] = [
        .init(name: "iPhone 17 Pro", size: CGSize(width: 402, height: 874), radius: 55, kind: .phone, platform: .iOS),
        .init(name: "iPhone 17 Pro Max", size: CGSize(width: 440, height: 956), radius: 60, kind: .phone, platform: .iOS),
        .init(name: "iPhone Air", size: CGSize(width: 420, height: 912), radius: 58, kind: .phone, platform: .iOS),
        .init(name: "iPhone 16e", size: CGSize(width: 390, height: 844), radius: 47, kind: .phone, platform: .iOS),
        .init(name: "iPhone SE", size: CGSize(width: 375, height: 667), radius: 0, kind: .phone, platform: .iOS),
        .init(name: "Pixel 10", size: CGSize(width: 412, height: 923), radius: 42, kind: .phone, platform: .android),
        .init(name: "Galaxy S25", size: CGSize(width: 360, height: 780), radius: 38, kind: .phone, platform: .android),
    ]
    static let tablets: [DeviceProfile] = [
        .init(name: "iPad mini", size: CGSize(width: 744, height: 1133), radius: 22, kind: .tablet, platform: .iPadOS),
        .init(name: "iPad Air 11″", size: CGSize(width: 820, height: 1180), radius: 18, kind: .tablet, platform: .iPadOS),
        .init(name: "iPad Pro 13″", size: CGSize(width: 1032, height: 1376), radius: 18, kind: .tablet, platform: .iPadOS),
    ]
    static let desktops: [DeviceProfile] = [
        .init(name: "Laptop", size: CGSize(width: 1280, height: 800), radius: 10, kind: .desktop, platform: .desktop),
        .init(name: "Desktop", size: CGSize(width: 1440, height: 900), radius: 10, kind: .desktop, platform: .desktop),
        .init(name: "Desktop HD", size: CGSize(width: 1920, height: 1080), radius: 10, kind: .desktop, platform: .desktop),
    ]
    static var all: [DeviceProfile] { phones + tablets + desktops }
}

/// Device mode: the page at a device's size, framed and scaled to fit, on a dotted stage.
///
/// The page is laid out at the device's width in CSS pixels however small the frame on screen: the web
/// view is sized to fit and its page zoom set to the same scale, so media queries see the real width.
final class DeviceStage: NSView {
    weak var session: DevToolsSession?
    private let screen = NSView()
    private let body = NSView()
    private let rim = MetallicRim()
    let bar = DeviceBar()
    private let caption = NSTextField(labelWithString: "")
    private let handles = [DeviceHandle(.right), DeviceHandle(.bottom), DeviceHandle(.corner)]
    private weak var webView: WKWebView?
    /// While a handle is dragged the scale holds still, so the device grows under the pointer.
    private var heldScale: CGFloat?
    private(set) var scale: CGFloat = 1

    override var isFlipped: Bool { true }

    init(session: DevToolsSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        body.wantsLayer = true
        body.layer?.cornerCurve = .continuous
        body.shadow = {
            let s = NSShadow()
            s.shadowColor = NSColor.black.withAlphaComponent(0.28)
            s.shadowBlurRadius = 28
            s.shadowOffset = NSSize(width: 0, height: -10)
            return s
        }()
        screen.wantsLayer = true
        screen.layer?.masksToBounds = true
        screen.layer?.cornerCurve = .continuous
        rim.speed = 0
        rim.time = 3.2
        rim.patternSize = 260
        rim.rimWidth = 1.6
        caption.isSelectable = false
        caption.alignment = .center
        for v in [body, rim, screen, caption] as [NSView] { addSubview(v) }
        for h in handles {
            h.stage = self
            addSubview(h)
        }
        addSubview(bar)
        bar.stage = self
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    func host(_ webView: WKWebView) {
        self.webView = webView
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = []
        screen.addSubview(webView)
        needsLayout = true
    }

    /// Gives the web view back to the pane, at its own zoom.
    func release() {
        webView?.removeFromSuperview()
        webView = nil
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = Look.isDark(effectiveAppearance)
            let base = dark ? Look.rgb(0x0f0f11) : Look.rgb(0xeeeef1)
            layer?.backgroundColor = Self.dots(base: base, dot: dark ? NSColor.white.withAlphaComponent(0.075) : NSColor.black.withAlphaComponent(0.085)).cgColor
            body.layer?.backgroundColor = (dark ? Look.rgb(0x050506) : Look.rgb(0x111113)).cgColor
            screen.layer?.backgroundColor = NSColor.white.cgColor
        }
        updateCaption()
    }

    /// The stage's dot grid: the same dither dots as the new tab globe, quiet enough to sit behind a page.
    private static func dots(base: NSColor, dot: NSColor) -> NSColor {
        let cell: CGFloat = 12
        let image = NSImage(size: NSSize(width: cell, height: cell), flipped: false) { rect in
            base.setFill(); rect.fill()
            dot.setFill()
            NSBezierPath(ovalIn: NSRect(x: cell / 2 - 0.9, y: cell / 2 - 0.9, width: 1.8, height: 1.8)).fill()
            return true
        }
        return NSColor(patternImage: image)
    }

    func refresh() {
        bar.update(from: session)
        needsLayout = true
        updateCaption()
    }

    override func layout() {
        super.layout()
        guard let session, let device = session.device else { return }
        let size = device.kind == .responsive && session.deviceSize == .zero ? CGSize(width: 390, height: 844) : session.deviceSize
        if session.deviceSize == .zero { session.deviceSize = size }
        let barSize = bar.fittingSize
        bar.frame = NSRect(x: (bounds.width - barSize.width) / 2, y: 12, width: barSize.width, height: barSize.height)
        let top = bar.frame.maxY + 22, bottom: CGFloat = 58, side: CGFloat = 40
        let availW = max(60, bounds.width - side * 2), availH = max(60, bounds.height - top - bottom)
        let bezel = device.bezel
        var s = heldScale ?? min(1, availW / (size.width + bezel * 2), availH / (size.height + bezel * 2))
        s = max(0.1, (s * 100).rounded(.down) / 100)
        scale = s
        let w = (size.width * s).rounded(), h = (size.height * s).rounded()
        let x = ((bounds.width - w) / 2).rounded()
        let y = heldScale == nil ? (top + (availH - h) / 2).rounded() : top + bezel * s
        screen.frame = NSRect(x: x, y: y, width: w, height: h)
        let radius = device.radius * s
        screen.layer?.cornerRadius = radius
        let b = bezel * s
        body.frame = screen.frame.insetBy(dx: -b, dy: -b)
        body.layer?.cornerRadius = b > 0 ? radius + b : radius
        rim.frame = body.frame.insetBy(dx: -1.5, dy: -1.5)
        rim.cornerRadius = body.layer!.cornerRadius + 1.5
        rim.isHidden = device.kind == .desktop || device.kind == .responsive
        if device.kind == .desktop || device.kind == .responsive {
            body.layer?.borderWidth = 0.5
            body.layer?.borderColor = NSColor.separatorColor.cgColor
        } else {
            body.layer?.borderWidth = 0
        }
        if let webView {
            webView.frame = screen.bounds
            if abs(webView.pageZoom - s) > 0.001 { webView.pageZoom = s }
        }
        let gap: CGFloat = 10
        handles[0].frame = NSRect(x: rim.frame.maxX + gap, y: screen.frame.midY - 22, width: 10, height: 44)
        handles[1].frame = NSRect(x: screen.frame.midX - 22, y: rim.frame.maxY + gap, width: 44, height: 10)
        handles[2].frame = NSRect(x: rim.frame.maxX + gap - 2, y: rim.frame.maxY + gap - 2, width: 14, height: 14)
        caption.frame = NSRect(x: 0, y: min(bounds.height - 22, rim.frame.maxY + 32), width: bounds.width, height: 16)
        updateCaption()
    }

    private func updateCaption() {
        guard let session, let device = session.device else { return }
        var parts = [device.name, "\(Int(session.deviceSize.width)) × \(Int(session.deviceSize.height))"]
        if scale < 0.995 { parts.append("\(Int((scale * 100).rounded()))%") }
        if device.userAgent != nil { parts.append(device.platform == .android ? "Android UA" : "iPhone UA") }
        if let scheme = session.colorScheme { parts.append(scheme == .darkAqua ? "Dark" : "Light") }
        let text = NSMutableAttributedString(attributedString: Look.label(parts.joined(separator: "   ·   "), size: 9.5, color: resolve(.tertiaryLabelColor)))
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        text.addAttribute(.paragraphStyle, value: centered, range: NSRange(location: 0, length: text.length))
        caption.attributedStringValue = text
        bar.update(from: session)
    }

    // MARK: Resizing by hand

    func beginResize() { heldScale = scale }

    func resize(by delta: CGSize, from start: CGSize) {
        guard let session else { return }
        let s = heldScale ?? scale
        session.resizeDevice(to: CGSize(width: start.width + delta.width * 2 / s, height: start.height + delta.height / s))
        bar.update(from: session)
        needsLayout = true
    }

    func endResize() {
        heldScale = nil
        needsLayout = true
    }
}

/// A grabber beside the device: drag to make it wider, taller, or both.
final class DeviceHandle: NSView {
    enum Edge { case right, bottom, corner }
    let edge: Edge
    weak var stage: DeviceStage?
    private var start: (mouse: NSPoint, size: CGSize)?
    private var hovering = false { didSet { needsDisplay = true } }

    init(_ edge: Edge) {
        self.edge = edge
        super.init(frame: .zero)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self))
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let color = hovering || start != nil ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor
        color.setFill()
        switch edge {
        case .right: NSBezierPath(roundedRect: NSRect(x: 3, y: 4, width: 4, height: bounds.height - 8), xRadius: 2, yRadius: 2).fill()
        case .bottom: NSBezierPath(roundedRect: NSRect(x: 4, y: 3, width: bounds.width - 8, height: 4), xRadius: 2, yRadius: 2).fill()
        case .corner:
            let p = NSBezierPath()
            p.lineWidth = 2
            p.lineCapStyle = .round
            p.move(to: NSPoint(x: 3, y: 11)); p.line(to: NSPoint(x: 11, y: 3))
            p.move(to: NSPoint(x: 7.5, y: 11)); p.line(to: NSPoint(x: 11, y: 7.5))
            color.setStroke(); p.stroke()
        }
    }

    override func resetCursorRects() {
        let cursor: NSCursor = switch edge {
        case .right: .resizeLeftRight
        case .bottom: .resizeUpDown
        case .corner: .crosshair
        }
        addCursorRect(bounds, cursor: cursor)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard let stage, let session = stage.session else { return }
        start = (NSEvent.mouseLocation, session.deviceSize)
        stage.beginResize()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start, let stage else { return }
        let now = NSEvent.mouseLocation
        let dx = edge == .bottom ? 0 : now.x - start.mouse.x
        let dy = edge == .right ? 0 : start.mouse.y - now.y
        stage.resize(by: CGSize(width: dx, height: dy), from: start.size)
    }

    override func mouseUp(with event: NSEvent) {
        start = nil
        needsDisplay = true
        stage?.endResize()
    }
}

/// The floating bar above the device: which device, its size, rotate, light or dark, screenshot, done.
final class DeviceBar: NSView {
    weak var stage: DeviceStage?
    private let picker = HoverButton()
    private let size = NSTextField(labelWithString: "")
    private let rotate = HoverButton()
    private let scheme = HoverButton()
    private let shot = HoverButton()
    private let done = HoverButton()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        shadow = {
            let s = NSShadow()
            s.shadowColor = NSColor.black.withAlphaComponent(0.16)
            s.shadowBlurRadius = 12
            s.shadowOffset = NSSize(width: 0, height: -3)
            return s
        }()
        picker.imagePosition = .imageTrailing
        picker.image = HugeIcon.chevronDown.image(size: 11, stroke: 2)
        picker.font = .systemFont(ofSize: 12, weight: .semibold)
        picker.horizontalPadding = 8
        picker.cornerRadius = 7
        picker.target = self
        picker.action = #selector(showDevices)
        picker.toolTip = "Choose a device"
        size.font = Look.mono(11, .medium)
        size.textColor = .secondaryLabelColor
        for (button, icon, tip, action) in [(rotate, HugeIcon.rotate, "Rotate", #selector(rotateDevice)),
                                            (scheme, .contrast, "Light or dark", #selector(cycleScheme)),
                                            (shot, .camera, "Screenshot to Downloads and the clipboard", #selector(screenshot)),
                                            (done, .close, "Leave device mode (⇧⌥⌘M)", #selector(close))] {
            button.image = icon.image(size: 15, stroke: 1.7, label: tip)
            button.toolTip = tip
            button.contentTintColor = .secondaryLabelColor
            button.target = self
            button.action = action
            button.cornerRadius = 7
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 28).isActive = true
            button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        }
        let stack = NSStackView(views: [picker, size, Self.divider(), rotate, scheme, shot, Self.divider(), done])
        stack.spacing = 4
        stack.setCustomSpacing(10, after: picker)
        stack.setCustomSpacing(8, after: size)
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            picker.heightAnchor.constraint(equalToConstant: 28),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func divider() -> NSView {
        let v = NSBox()
        v.boxType = .separator
        v.translatesAutoresizingMaskIntoConstraints = false
        v.heightAnchor.constraint(equalToConstant: 16).isActive = true
        return v
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Chrome.card.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    func update(from session: DevToolsSession?) {
        guard let session, let device = session.device else { return }
        picker.title = device.name
        size.stringValue = "\(Int(session.deviceSize.width)) × \(Int(session.deviceSize.height))"
        rotate.isEnabled = device.rotates
        rotate.alphaValue = device.rotates ? 1 : 0.35
        let tip = switch session.colorScheme {
        case .some(.darkAqua): "Page in dark mode (click for light)"
        case .some: "Page in light mode (click to follow Peek)"
        default: "Page follows Peek’s appearance (click for dark)"
        }
        scheme.toolTip = tip
        scheme.contentTintColor = session.colorScheme == nil ? .secondaryLabelColor : .controlAccentColor
    }

    @objc private func showDevices() {
        guard let session = stage?.session else { return }
        let menu = NSMenu()
        func section(_ title: String, _ list: [DeviceProfile]) {
            let header = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            for profile in list {
                let item = NSMenuItem(title: profile.name, action: #selector(pick(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = profile.name
                item.state = session.device?.name == profile.name ? .on : .off
                let w = Int(profile.size.width), h = Int(profile.size.height)
                let title = NSMutableAttributedString(string: profile.name + "   ", attributes: [.font: NSFont.menuFont(ofSize: 0)])
                title.append(NSAttributedString(string: "\(w) × \(h)", attributes: [.font: Look.mono(10.5, .regular), .foregroundColor: NSColor.secondaryLabelColor]))
                item.attributedTitle = title
                menu.addItem(item)
            }
        }
        section("Phones", DeviceProfile.phones)
        menu.addItem(.separator())
        section("Tablets", DeviceProfile.tablets)
        menu.addItem(.separator())
        section("Computers", DeviceProfile.desktops)
        menu.addItem(.separator())
        let responsive = NSMenuItem(title: "Responsive (drag the handles)", action: #selector(pick(_:)), keyEquivalent: "")
        responsive.target = self
        responsive.representedObject = "Responsive"
        responsive.state = session.device?.kind == .responsive ? .on : .off
        menu.addItem(responsive)
        menu.popUp(positioning: nil, at: NSPoint(x: picker.frame.minX, y: picker.frame.minY - 4), in: self)
    }

    @objc private func pick(_ item: NSMenuItem) {
        guard let session = stage?.session, let name = item.representedObject as? String else { return }
        if name == "Responsive" {
            let mobile = session.device?.mobile ?? false
            let size = session.deviceSize
            session.setDevice(.responsive(mobile: mobile))
            session.deviceSize = size
        } else if let profile = DeviceProfile.all.first(where: { $0.name == name }) {
            session.setDevice(profile)
        }
        stage?.refresh()
    }

    @objc private func rotateDevice() {
        stage?.session?.rotate()
        stage?.refresh()
    }

    @objc private func cycleScheme() {
        guard let session = stage?.session else { return }
        session.colorScheme = switch session.colorScheme {
        case nil: .darkAqua
        case .some(.darkAqua): .aqua
        default: nil
        }
        stage?.refresh()
    }

    @objc private func screenshot() {
        guard let session = stage?.session else { return }
        session.screenshot { [weak self] url in
            let window = session.tab?.window
            let icon = HugeIcon.camera.image(size: 14, stroke: 1.7)
            window?.showToast(url == nil ? "Screenshot copied" : "Screenshot copied and saved to Downloads", image: icon)
            _ = self
        }
    }

    @objc private func close() {
        stage?.session?.tab?.window?.toggleDeviceMode()
    }
}
