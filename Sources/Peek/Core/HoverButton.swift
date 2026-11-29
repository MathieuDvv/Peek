import AppKit

/// A borderless button with a rounded background that fades in on hover, darkens and shrinks slightly
/// while pressed, and shows a focus ring for keyboard users.
class HoverButton: NSButton {
    /// Background at rest (clear for icon buttons, a soft fill for pills like Chat).
    var baseColor: NSColor = .clear { didSet { updateBackground(animated: false) } }
    /// nil: a light wash of the label color, resolved for this button's appearance.
    var hoverColor: NSColor? { didSet { updateBackground(animated: false) } }
    /// Corner radius of the hover background: a rounded square for icon buttons.
    var cornerRadius: CGFloat = 7 { didSet { needsDisplay = true } }
    /// Extra room on each side of the image and title (for pills like Chat).
    var horizontalPadding: CGFloat = 0 { didSet { invalidateIntrinsicContentSize() } }
    private var hovering = false
    private var pressing = false
    /// The fill is drawn (not a sublayer, which would cover the icon) and cross-fades via `mix`.
    private var fromFill: NSColor = .clear
    private var toFill: NSColor = .clear
    @objc dynamic var mix: CGFloat = 1 { didSet { needsDisplay = true } }

    override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        key == "mix" ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = "" // NSButton starts with the title "Button"
        imagePosition = .imageOnly
        wantsLayer = true
        focusRingType = .default
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += horizontalPadding * 2
        return size
    }

    override var toolTip: String? {
        didSet { if accessibilityLabel()?.isEmpty ?? true { setAccessibilityLabel(toolTip) } }
    }

    /// The background shape: an exact square centered on the icon for icon buttons, the full width for
    /// buttons with a title (pills).
    private var backgroundRect: NSRect {
        let b = bounds
        if imagePosition == .imageOnly || (title.isEmpty && attributedTitle.length == 0) {
            let side = min(b.width, b.height)
            return NSRect(x: b.midX - side / 2, y: b.midY - side / 2, width: side, height: side)
        }
        return b
    }

    override func draw(_ dirtyRect: NSRect) {
        let color = mix >= 1 ? toFill : (fromFill.usingColorSpace(.sRGB).flatMap { from in
            toFill.usingColorSpace(.sRGB).map { from.blended(withFraction: mix, of: $0) ?? $0 }
        } ?? toFill)
        if color.alphaComponent > 0 {
            color.setFill()
            NSBezierPath(roundedRect: backgroundRect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
        super.draw(dirtyRect)
    }

    override var focusRingMaskBounds: NSRect { backgroundRect }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: backgroundRect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; updateBackground() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateBackground() }

    override func mouseDown(with event: NSEvent) {
        pressing = true
        updateBackground(duration: 0.08)
        setPressedScale(0.92)
        super.mouseDown(with: event) // runs the click-tracking loop
        pressing = false
        updateBackground()
        setPressedScale(1)
    }

    override var isEnabled: Bool { didSet { updateBackground(animated: false) } }
    override func viewDidChangeEffectiveAppearance() { updateBackground(animated: false) }

    private func setPressedScale(_ scale: CGFloat) {
        guard let layer, BrowserMotion.enabled(for: self) else { return }
        // Scale around the center: the layer's anchor point is its origin in AppKit.
        let b = layer.bounds
        let t = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-b.midX, -b.midY, 0),
                                                        CATransform3DMakeScale(scale, scale, 1)),
                                    CATransform3DMakeTranslation(b.midX, b.midY, 0))
        let from = layer.presentation()?.transform ?? layer.transform
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = t
        CATransaction.commit()
        BrowserMotion.animate(layer, keyPath: "transform", from: NSValue(caTransform3D: from),
                              to: NSValue(caTransform3D: t), duration: scale < 1 ? 0.1 : 0.22)
    }

    private func updateBackground(animated: Bool = true, duration: CFTimeInterval = 0.15) {
        // Everything is resolved in this view's appearance, so the blend never picks up the wrong mode.
        var resolved: NSColor = .clear
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let hover = hoverColor ?? NSColor.labelColor.withAlphaComponent(0.08)
            let color: NSColor
            if !isEnabled { color = baseColor }
            else if pressing { color = hover.withAlphaComponent(min(1, hover.alphaComponent * 1.6)) }
            else if hovering { color = hover }
            else { color = baseColor }
            resolved = NSColor(cgColor: color.cgColor) ?? color
        }
        let current: NSColor = mix >= 1 ? toFill : (fromFill.blended(withFraction: mix, of: toFill) ?? toFill)
        fromFill = current.withAlphaComponent(current.alphaComponent) // a copy: `toFill` changes next
        toFill = resolved
        guard animated, BrowserMotion.enabled(for: self) else { mix = 1; return }
        mix = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = BrowserMotion.timing
            animator().mix = 1
        }
    }
}

extension NSLayoutConstraint.Priority {
    /// For preferred sizes: below the window's "stay put" priority (500), so they never resize the window.
    static let preferred = NSLayoutConstraint.Priority(490)
}
