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

    /// Grows a view in from slightly smaller while fading it in (for buttons and chips that appear).
    static func popIn(_ view: NSView, from scale: CGFloat = 0.85, duration: CFTimeInterval = 0.22) {
        guard enabled(for: view) else { return }
        view.wantsLayer = true
        view.superview?.layoutSubtreeIfNeeded()
        guard let layer = view.layer else { return }
        let b = layer.bounds
        let start = CATransform3DConcat(CATransform3DConcat(CATransform3DMakeTranslation(-b.midX, -b.midY, 0),
                                                            CATransform3DMakeScale(scale, scale, 1)),
                                        CATransform3DMakeTranslation(b.midX, b.midY, 0))
        animate(layer, keyPath: "opacity", from: 0, to: 1, duration: duration * 0.8)
        animate(layer, keyPath: "transform", from: NSValue(caTransform3D: start),
                to: NSValue(caTransform3D: layer.transform), duration: duration)
    }

    /// Shows or hides a view with a fade (and a pop when it appears). Hidden views keep their layout
    /// behavior: the change of `isHidden` happens at the start (show) or the end (hide).
    static func setHidden(_ hidden: Bool, _ view: NSView, pop: Bool = false) {
        guard view.isHidden != hidden || (hidden && view.alphaValue < 1) else { return }
        guard enabled(for: view) else { view.isHidden = hidden; view.alphaValue = 1; return }
        if hidden {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = timing
                view.animator().alphaValue = 0
            } completionHandler: {
                Task { @MainActor in
                    // A show may have started meanwhile.
                    if view.alphaValue == 0 { view.isHidden = true; view.alphaValue = 1 }
                }
            }
        } else {
            view.alphaValue = 1
            view.isHidden = false
            if pop { popIn(view) } else { fadeIn(view) }
        }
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
