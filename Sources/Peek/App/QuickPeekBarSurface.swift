import AppKit
import QuartzCore

/// The black capsule grows from the middle while the search field stays at its readable size.
final class QuickPeekBarSurface: NSView {
    static let height: CGFloat = 62
    static let dismissalDuration: TimeInterval = 0.20

    let controls = NSView()
    private let shell = CALayer()
    private var barRect: NSRect { NSRect(x: 0, y: 0, width: bounds.width, height: 52) }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        shell.backgroundColor = NSColor.black.cgColor
        shell.cornerCurve = .continuous
        shell.cornerRadius = 24
        shell.borderColor = NSColor(white: 1, alpha: 0.16).cgColor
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

    func morph(opening: Bool) {
        guard let content = controls.layer else { return }
        let current = shell.presentation()
        let currentBounds = current?.bounds ?? shell.bounds
        let currentPosition = current?.position ?? shell.position
        let currentRadius = current?.cornerRadius ?? shell.cornerRadius
        let currentOpacity = current?.opacity ?? shell.opacity
        let contentOpacity = content.presentation()?.opacity ?? content.opacity
        let reversing = shell.animation(forKey: "position") != nil
        shell.removeAllAnimations()
        content.removeAllAnimations()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shell.opacity = opening ? 1 : 0
        content.opacity = opening ? 1 : 0
        CATransaction.commit()
        guard BrowserMotion.enabled(for: self) else { return }

        let seed = CGRect(x: 0, y: 0, width: min(116, barRect.width), height: 20)
        let source = CGPoint(x: bounds.midX, y: bounds.maxY - 10)
        if opening {
            let timing = CAMediaTimingFunction(controlPoints: 0.24, 0.82, 0.24, 1)
            let keys: [NSNumber] = [0, 0.74, 1]
            let overshoot = CGPoint(x: shell.position.x, y: shell.position.y - 2)
            keyframes(shell, "bounds", [reversing ? currentBounds : seed, shell.bounds, shell.bounds], keys, timing, 0.36)
            keyframes(shell, "position", [reversing ? currentPosition : source, overshoot, shell.position], keys, timing, 0.36)
            keyframes(shell, "cornerRadius", [reversing ? currentRadius : 10, 24, 24], keys, timing, 0.36)
            keyframes(shell, "opacity", [reversing ? currentOpacity : 0.32, 1, 1], [0, 0.38, 1], timing, 0.36)
            keyframes(content, "opacity", [reversing ? contentOpacity : 0, 0.15, 1], [0, 0.45, 1], timing, 0.30)
            BrowserMotion.animate(content, keyPath: "transform.translation.y", from: 7, to: 0, duration: 0.34)
        } else {
            let timing = CAMediaTimingFunction(controlPoints: 0.55, 0.08, 0.72, 0.35)
            let keys: [NSNumber] = [0, 1]
            let duration = Self.dismissalDuration
            keyframes(shell, "bounds", [currentBounds, seed], keys, timing, duration)
            keyframes(shell, "position", [currentPosition, source], keys, timing, duration)
            keyframes(shell, "cornerRadius", [currentRadius, 10], keys, timing, duration)
            keyframes(shell, "opacity", [currentOpacity, currentOpacity, 0], [0, 0.4, 1], timing, duration)
            keyframes(content, "opacity", [contentOpacity, 0], keys, timing, 0.11)
        }
    }

    private func keyframes(_ layer: CALayer, _ key: String, _ values: [Any], _ times: [NSNumber],
                           _ timing: CAMediaTimingFunction, _ duration: TimeInterval) {
        let animation = CAKeyframeAnimation(keyPath: key)
        animation.values = values
        animation.keyTimes = times
        animation.timingFunctions = Array(repeating: timing, count: values.count - 1)
        animation.duration = duration
        layer.add(animation, forKey: key)
    }
}
