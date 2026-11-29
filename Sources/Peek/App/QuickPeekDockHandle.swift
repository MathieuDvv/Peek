import AppKit

enum QuickPeekEdge {
    case left, right

    init?(near window: NSRect, in screen: NSRect) {
        let left = abs(window.minX - screen.minX)
        let right = abs(screen.maxX - window.maxX)
        guard min(left, right) <= 32 else { return nil }
        self = left < right ? .left : .right
    }

    var outward: CGFloat { self == .left ? -1 : 1 }

    func windowX(width: CGFloat, in screen: NSRect) -> CGFloat {
        self == .left ? screen.minX + 8 : screen.maxX - width - 8
    }
}

/// The only visible part of a tucked-away Quick Peek. It never takes focus from another app.
final class QuickPeekDockHandle {
    private let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: true)
    private let button = QuickPeekHandleButton()
    var screen: NSScreen? { window.screen }

    init(target: AnyObject, action: Selector) {
        window.isOpaque = false
        window.hasShadow = false
        window.backgroundColor = .clear
        // Cover the system window's hairline in the small overlap where the grip joins the frame.
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.animationBehavior = .none
        button.contentTintColor = .secondaryLabelColor
        button.target = target
        button.action = action
        window.contentView = button
    }

    func place(at edge: QuickPeekEdge, of panel: NSRect, in screen: NSRect, tucked: Bool, inMotion: Bool = false) {
        let size = NSSize(width: 24, height: 64)
        let x: CGFloat
        switch (edge, tucked) {
        case (.left, true): x = screen.minX
        case (.right, true): x = screen.maxX - size.width
        case (.left, false): x = panel.maxX - 3
        case (.right, false): x = panel.minX - size.width + 3
        }
        let y = min(max(panel.midY - size.height / 2, screen.minY + 8), screen.maxY - size.height - 8)
        let pointsRight = (edge == .right) != tucked
        if !inMotion { button.configure(edge: edge, pointsRight: pointsRight, tucked: tucked) }
        let clampedX = max(screen.minX, min(x, screen.maxX - size.width))
        let frame = NSRect(origin: NSPoint(x: clampedX, y: y), size: size)
        if window.frame != frame { window.setFrame(frame, display: true) }
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func hide() { window.orderOut(nil) }
}

private final class QuickPeekHandleButton: NSButton {
    private var edge: QuickPeekEdge = .right
    private var pointsRight = false
    private var hovering = false
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        title = ""
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(edge: QuickPeekEdge, pointsRight: Bool, tucked: Bool) {
        if self.edge != edge { self.edge = edge; needsDisplay = true }
        let title = tucked ? "Show Quick Peek" : "Hide Quick Peek"
        if accessibilityLabel() != title || self.pointsRight != pointsRight {
            self.pointsRight = pointsRight
            let icon: HugeIcon = pointsRight ? .forward : .back
            image = icon.image(size: 13, stroke: 1.6, label: title)
            setAccessibilityLabel(title)
            window?.title = title
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0, dy: 1)
        let seam = edge == .right ? rect.maxX : rect.minX
        let outside = edge == .right ? rect.minX + 0.5 : rect.maxX - 0.5
        let radius: CGFloat = 11
        let shoulder = outside + edge.outward * radius
        let path = NSBezierPath()
        path.move(to: NSPoint(x: seam, y: rect.minY))
        path.line(to: NSPoint(x: shoulder, y: rect.minY))
        path.curve(to: NSPoint(x: outside, y: rect.minY + radius),
                   controlPoint1: NSPoint(x: outside + edge.outward * 3, y: rect.minY),
                   controlPoint2: NSPoint(x: outside, y: rect.minY + 3))
        path.line(to: NSPoint(x: outside, y: rect.maxY - radius))
        path.curve(to: NSPoint(x: shoulder, y: rect.maxY),
                   controlPoint1: NSPoint(x: outside, y: rect.maxY - 3),
                   controlPoint2: NSPoint(x: outside + edge.outward * 3, y: rect.maxY))
        path.line(to: NSPoint(x: seam, y: rect.maxY))
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let fill = hovering || isHighlighted
                ? Chrome.frame.blended(withFraction: isHighlighted ? 0.16 : 0.09, of: .labelColor) ?? Chrome.frame
                : Chrome.frame
            fill.setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.10).setStroke()
            path.lineWidth = 0.5
            path.stroke() // Leave the edge shared with the window open.
        }
        super.draw(dirtyRect)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        contentTintColor = .tertiaryLabelColor
        needsDisplay = true
    }
}
