import AppKit
import QuartzCore

enum BrowserMotion {
    static func enabled(for view: NSView) -> Bool {
        view.window?.isVisible == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static let timing = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)

    static func fadeIn(_ view: NSView, from opacity: Float = 0, offset: CGFloat = 0) {
        guard enabled(for: view) else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        animate(layer, keyPath: "opacity", from: opacity, to: 1, duration: 0.2)
        if offset != 0 { animate(layer, keyPath: "transform.translation.y", from: offset, to: 0, duration: 0.23) }
    }

    static func setBackground(_ color: CGColor, of view: NSView, duration: CFTimeInterval = 0.2) {
        guard let layer = view.layer, layer.backgroundColor != color else { return }
        let previous = layer.presentation()?.backgroundColor ?? layer.backgroundColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.backgroundColor = color
        CATransaction.commit()
        if let previous, duration > 0, enabled(for: view) {
            animate(layer, keyPath: "backgroundColor", from: previous, to: color, duration: duration)
        }
    }

    static func setHorizontalOffset(_ offset: CGFloat, on view: NSView) {
        guard let layer = view.layer else { return }
        layer.removeAnimation(forKey: "transform.translation.x")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = CATransform3DMakeTranslation(offset, 0, 0)
        CATransaction.commit()
    }

    static func slide(_ view: NSView, from offset: CGFloat) {
        setHorizontalOffset(0, on: view)
        guard abs(offset) > 0.5, enabled(for: view), let layer = view.layer else { return }
        animate(layer, keyPath: "transform.translation.x", from: offset, to: 0, duration: 0.23)
    }

    static func animate(_ layer: CALayer, keyPath: String, from: Any, to: Any, duration: CFTimeInterval) {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = timing
        layer.add(animation, forKey: keyPath)
    }
}
