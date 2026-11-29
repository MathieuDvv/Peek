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
        window.backgroundColor = .clear
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.animationBehavior = .none
        button.target = target
        button.action = action
        window.contentView = button
    }

    func place(at edge: QuickPeekEdge, of panel: NSRect, in screen: NSRect, tucked: Bool) {
        let size = NSSize(width: 24, height: 64)
        let x: CGFloat
        switch (edge, tucked) {
        case (.left, true): x = screen.minX
        case (.right, true): x = screen.maxX - size.width
        case (.left, false): x = panel.maxX - 1
        case (.right, false): x = panel.minX - size.width + 1
        }
        let y = min(max(panel.midY - size.height / 2, screen.minY + 8), screen.maxY - size.height - 8)
        let pointsRight = (edge == .right) != tucked
        button.configure(edge: edge, pointsRight: pointsRight, tucked: tucked)
        window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
        if !window.isVisible { window.orderFrontRegardless() }
    }

    func hide() { window.orderOut(nil) }
}

private final class QuickPeekHandleButton: HoverButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func configure(edge: QuickPeekEdge, pointsRight: Bool, tucked: Bool) {
        layer?.cornerRadius = 11
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.maskedCorners = edge == .right
            ? [.layerMinXMinYCorner, .layerMinXMaxYCorner]
            : [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        cornerRadius = 0
        layer?.borderWidth = 0.5
        viewDidChangeEffectiveAppearance()
        let title = tucked ? "Show Quick Peek" : "Hide Quick Peek"
        if toolTip != title || self.pointsRight != pointsRight {
            self.pointsRight = pointsRight
            let icon: HugeIcon = pointsRight ? .forward : .back
            image = icon.image(size: 14, label: title)
            setAccessibilityLabel(title)
            toolTip = title
            window?.title = title
        }
    }

    private var pointsRight = false

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layer?.backgroundColor = resolve(Chrome.card).cgColor
        layer?.borderColor = resolve(.separatorColor).cgColor
        contentTintColor = .labelColor
    }
}
