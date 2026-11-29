import AppKit

/// A borderless button with a rounded background that appears on hover and darkens while pressed.
final class HoverButton: NSButton {
    /// Background at rest (clear for icon buttons, a soft fill for pills like Chat).
    var baseColor: NSColor = .clear { didSet { updateBackground() } }
    var hoverColor: NSColor = NSColor.labelColor.withAlphaComponent(0.07) { didSet { updateBackground() } }
    /// Corner radius of the hover background: a rounded square for icon buttons.
    var cornerRadius: CGFloat = 7 { didSet { needsDisplay = true } }
    /// Extra room on each side of the image and title (for pills like Chat).
    var horizontalPadding: CGFloat = 0 { didSet { invalidateIntrinsicContentSize() } }
    private var hovering = false
    private var pressing = false

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = "" // NSButton starts with the title "Button"
        imagePosition = .imageOnly
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        size.width += horizontalPadding * 2
        return size
    }

    /// The background shape: an exact square centered on the icon for icon buttons, the full width for
    /// buttons with a title (pills). Drawn here rather than on the layer, whose size AppKit adjusts.
    private var backgroundRect: NSRect {
        let b = bounds
        if imagePosition == .imageOnly || (title.isEmpty && attributedTitle.length == 0) {
            let side = min(b.width, b.height)
            return NSRect(x: b.midX - side / 2, y: b.midY - side / 2, width: side, height: side)
        }
        return b
    }

    private var currentFill: NSColor = .clear

    override func draw(_ dirtyRect: NSRect) {
        if currentFill.alphaComponent > 0 {
            currentFill.setFill()
            NSBezierPath(roundedRect: backgroundRect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }
        super.draw(dirtyRect)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; updateBackground() }
    override func mouseExited(with event: NSEvent) { hovering = false; updateBackground() }

    override func mouseDown(with event: NSEvent) {
        pressing = true
        updateBackground()
        super.mouseDown(with: event) // runs the click-tracking loop
        pressing = false
        updateBackground()
    }

    override var isEnabled: Bool { didSet { updateBackground() } }
    override func viewDidChangeEffectiveAppearance() { updateBackground() }

    private func updateBackground() {
        let color: NSColor
        if !isEnabled { color = baseColor }
        else if pressing { color = hoverColor.withAlphaComponent(min(1, hoverColor.alphaComponent * 1.5)) }
        else if hovering { color = hoverColor }
        else { color = baseColor }
        currentFill = color
        needsDisplay = true
    }
}

extension NSLayoutConstraint.Priority {
    /// For preferred sizes: below the window's "stay put" priority (500), so they never resize the window.
    static let preferred = NSLayoutConstraint.Priority(490)
}
