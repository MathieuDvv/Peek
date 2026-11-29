import AppKit
import QuartzCore

/// A round black button ringed in flowing liquid metal (after Hyperiux's Metallic Button): a 2pt metal
/// rim, a #202020→#000000 face, a white icon. The metal speeds up on hover and surges for a moment on
/// click, the face dips slightly while pressed, and a soft ripple spreads from the click.
final class MetallicButton: NSButton {
    /// The white glyph on the face.
    var icon: NSImage? { didSet { glyph.image = icon } }

    private let rim = MetallicRim()
    private let face = NSView()
    private let faceGradient = CAGradientLayer()
    private let outline = CAShapeLayer()
    private let glyph = NSImageView()
    private var hovering = false { didSet { updateState() } }
    private var pressing = false { didSet { updateState() } }
    private var surge: DispatchWorkItem?
    private static let rimWidth: CGFloat = 2

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        imagePosition = .noImage
        wantsLayer = true
        focusRingType = .default
        layer?.masksToBounds = false

        rim.rimWidth = Self.rimWidth + 0.5 // tucks under the face's smoothed edge
        face.wantsLayer = true
        face.layer?.masksToBounds = true
        faceGradient.colors = [NSColor(srgbRed: 0x20 / 255, green: 0x20 / 255, blue: 0x20 / 255, alpha: 1).cgColor,
                               NSColor.black.cgColor]
        faceGradient.startPoint = CGPoint(x: 0.5, y: 1)
        faceGradient.endPoint = CGPoint(x: 0.5, y: 0)
        face.layer?.addSublayer(faceGradient)
        glyph.contentTintColor = .white
        glyph.imageScaling = .scaleNone
        let glyphShadow = NSShadow()
        glyphShadow.shadowColor = NSColor.black.withAlphaComponent(0.5)
        glyphShadow.shadowOffset = NSSize(width: 0, height: -1)
        glyphShadow.shadowBlurRadius = 2
        glyph.shadow = glyphShadow

        outline.fillColor = nil
        outline.lineWidth = 1
        layer?.addSublayer(outline)
        for v in [rim, face, glyph] as [NSView] { addSubview(v) }

        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
        updateState()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let b = bounds
        let radius = min(b.width, b.height) / 2
        rim.frame = b
        rim.cornerRadius = radius
        let inner = b.insetBy(dx: Self.rimWidth, dy: Self.rimWidth)
        face.frame = inner
        face.layer?.cornerRadius = radius - Self.rimWidth
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        faceGradient.frame = face.bounds
        // The hairline ring just outside the metal (0 0 0 1px in the original).
        outline.path = CGPath(roundedRect: b.insetBy(dx: -0.5, dy: -0.5), cornerWidth: radius + 0.5, cornerHeight: radius + 0.5,
                              transform: nil)
        layer?.shadowPath = CGPath(roundedRect: b, cornerWidth: radius, cornerHeight: radius, transform: nil)
        CATransaction.commit()
        // The arrowhead carries the glyph's weight at the top: sit it 1pt lower so it reads as centered.
        glyph.frame = b.offsetBy(dx: 0, dy: isFlipped ? 1 : -1)
        applyPressTransform(animated: false)
    }

    override func drawFocusRingMask() {
        NSBezierPath(ovalIn: bounds).fill()
    }

    override var focusRingMaskBounds: NSRect { bounds }

    // MARK: States

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false; pressing = false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressing = true
        ripple(at: convert(event.locationInWindow, from: nil))
        burst()
        super.mouseDown(with: event) // tracks until the mouse is released, then sends the action
        pressing = false
    }

    /// Keyboard and accessibility presses get the same surge.
    override func performClick(_ sender: Any?) {
        burst()
        super.performClick(sender)
    }

    private func burst() {
        surge?.cancel()
        rim.speed = 2.4
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.rim.speed = self.hovering ? 1 : 0.6
        }
        surge = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func updateState() {
        if surge == nil || surge?.isCancelled == true { rim.speed = hovering ? 1 : 0.6 }
        // Rest: a soft, deep shadow. Hover: tighter. Pressed: almost flat.
        let (opacity, radius, offset, ring): (Float, CGFloat, CGFloat, CGFloat) =
            pressing ? (0.3, 1, -1, 0.5) : hovering ? (0.2, 3, -2, 0.4) : (0.15, 5, -3, 0.3)
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.15)
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = opacity
        layer?.shadowRadius = radius
        layer?.shadowOffset = CGSize(width: 0, height: offset)
        outline.strokeColor = NSColor.black.withAlphaComponent(ring).cgColor
        CATransaction.commit()
        applyPressTransform(animated: true)
    }

    /// Pressed: 98% size, 1pt lower, springing back on release.
    private func applyPressTransform(animated: Bool) {
        guard let layer else { return }
        let b = bounds
        var t = CATransform3DIdentity
        if pressing {
            t = CATransform3DTranslate(t, b.midX, b.midY - 1, 0)
            t = CATransform3DScale(t, 0.98, 0.98, 1)
            t = CATransform3DTranslate(t, -b.midX, -b.midY, 0)
        }
        guard !CATransform3DEqualToTransform(layer.sublayerTransform, t) else { return }
        CATransaction.begin()
        if animated && BrowserMotion.enabled(for: self) {
            let spring = CASpringAnimation(keyPath: "sublayerTransform")
            spring.fromValue = NSValue(caTransform3D: layer.presentation()?.sublayerTransform ?? layer.sublayerTransform)
            spring.toValue = NSValue(caTransform3D: t)
            spring.damping = 14
            spring.stiffness = 300
            spring.duration = spring.settlingDuration
            layer.add(spring, forKey: "press")
        } else {
            CATransaction.setDisableActions(true)
        }
        layer.sublayerTransform = t
        CATransaction.commit()
    }

    /// A soft white glow that grows from the click and fades (0.6 s).
    private func ripple(at point: NSPoint) {
        guard BrowserMotion.enabled(for: self), let host = face.layer else { return }
        let p = face.convert(point, from: self)
        let dot = CAGradientLayer()
        dot.type = .radial
        dot.colors = [NSColor.white.withAlphaComponent(0.4).cgColor, NSColor.white.withAlphaComponent(0).cgColor]
        dot.locations = [0, 0.7]
        dot.startPoint = CGPoint(x: 0.5, y: 0.5)
        dot.endPoint = CGPoint(x: 1, y: 1)
        dot.bounds = CGRect(x: 0, y: 0, width: 20, height: 20)
        dot.position = p
        dot.opacity = 0
        host.addSublayer(dot)
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0
        grow.toValue = 4
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.6
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [grow, fade]
        group.duration = 0.6
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock { dot.removeFromSuperlayer() }
        dot.add(group, forKey: "ripple")
        CATransaction.commit()
    }
}
