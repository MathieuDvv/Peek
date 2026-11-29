import AppKit
import QuartzCore

/// Keep the text field at its final size while the background grows out of the notch.
final class QuickPeekBarSurface: NSView {
    static let height: CGFloat = 54
    let controls = NSView()
    private let shell = CAGradientLayer()
    private var barRect: NSRect { NSRect(x: 0, y: 0, width: bounds.width, height: Self.height - 7) }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        shell.colors = [NSColor(white: 0.14, alpha: 1).cgColor, NSColor(white: 0.045, alpha: 1).cgColor]
        shell.startPoint = CGPoint(x: 0.35, y: 1)
        shell.endPoint = CGPoint(x: 0.6, y: 0)
        shell.cornerCurve = .continuous
        shell.cornerRadius = 16
        shell.borderColor = NSColor(white: 1, alpha: 0.22).cgColor
        shell.borderWidth = 1
        layer?.addSublayer(shell)
        controls.wantsLayer = true
        addSubview(controls)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shell.frame = barRect
        CATransaction.commit()
        controls.frame = barRect
    }

    func morph(from point: NSPoint, opening: Bool) {
        let current = shell.presentation()
        let currentBounds = current?.bounds ?? shell.bounds
        let currentPosition = current?.position ?? shell.position
        let currentRadius = current?.cornerRadius ?? shell.cornerRadius
        let currentOpacity = current?.opacity ?? shell.opacity
        shell.removeAllAnimations()
        guard let contentLayer = controls.layer else { return }
        let visibleContent = contentLayer.presentation()?.opacity ?? contentLayer.opacity
        contentLayer.removeAllAnimations()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shell.opacity = opening ? 1 : 0
        contentLayer.opacity = opening ? 1 : 0
        CATransaction.commit()
        guard BrowserMotion.enabled(for: self) else { return }

        let seedBounds = CGRect(x: 0, y: 0, width: 44, height: 8)
        let duration = opening ? 0.34 : 0.16
        BrowserMotion.animate(shell, keyPath: "bounds", from: opening ? seedBounds : currentBounds,
                              to: opening ? shell.bounds : seedBounds, duration: duration)
        BrowserMotion.animate(shell, keyPath: "position", from: opening ? point : currentPosition,
                              to: opening ? shell.position : point, duration: duration)
        BrowserMotion.animate(shell, keyPath: "cornerRadius", from: opening ? 4 : currentRadius,
                              to: opening ? shell.cornerRadius : 4, duration: duration)
        BrowserMotion.animate(shell, keyPath: "opacity", from: opening ? 0.8 : currentOpacity,
                              to: opening ? 1 : 0, duration: duration)
        if opening {
            let reveal = CAKeyframeAnimation(keyPath: "opacity")
            reveal.values = [0, 0, 1]
            reveal.keyTimes = [0, 0.22, 1]
            reveal.timingFunctions = [BrowserMotion.timing, BrowserMotion.timing]
            reveal.duration = 0.25
            contentLayer.add(reveal, forKey: "opacity")
            BrowserMotion.animate(contentLayer, keyPath: "transform.translation.y", from: 5, to: 0, duration: 0.26)
        } else {
            BrowserMotion.animate(contentLayer, keyPath: "opacity", from: visibleContent, to: 0, duration: 0.09)
        }
    }
}
