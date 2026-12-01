import AppKit
import QuartzCore

/// Peek's own controls, drawn to match the browser chrome instead of stock AppKit: soft pill fills that
/// follow the label color, and for anything "on" or primary, the dark face ringed in liquid metal that
/// the send button wears. The metal only flows while something happens (hover, a toggle); at rest it's a
/// still frame, so a page full of controls costs nothing.
enum PeekControlStyle {
    /// The dark face under the metal: #2a2a2a at the top to black.
    static func applyFace(_ layer: CAGradientLayer) {
        layer.colors = [NSColor(srgbRed: 0x2a / 255, green: 0x2a / 255, blue: 0x2a / 255, alpha: 1).cgColor,
                        NSColor.black.cgColor]
        layer.startPoint = CGPoint(x: 0.5, y: 1)
        layer.endPoint = CGPoint(x: 0.5, y: 0)
    }

    static func isDark(_ view: NSView) -> Bool {
        view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// A soft wash of the label color, for tracks and plain buttons.
    static func wash(_ view: NSView, _ light: CGFloat, _ dark: CGFloat) -> CGColor {
        NSColor.labelColor.withAlphaComponent(isDark(view) ? dark : light).cgColor
    }

    /// Runs `changes` animated with Peek's curve, or at once with Reduce Motion or off screen.
    static func animate(_ view: NSView, duration: TimeInterval = 0.24, _ changes: @escaping () -> Void) {
        guard BrowserMotion.enabled(for: view) else { changes(); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = BrowserMotion.timing
            context.allowsImplicitAnimation = true
            changes()
        }
    }
}

// MARK: - Switch

/// An on/off switch. Off: a soft gray track. On: the dark metal-ringed face, with the knob on the right.
/// The metal surges as it turns on, then holds still.
final class PeekSwitch: NSControl {
    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            update(animated: true)
            if isOn { surge() }
        }
    }
    /// Called when the user flips it (not when `isOn` is set in code).
    var onChange: ((Bool) -> Void)?

    private let track = NSView()
    private let face = NSView()
    private let faceGradient = CAGradientLayer()
    private let rim = MetallicRim()
    private let knob = NSView()
    private var pressing = false { didSet { layoutKnob(animated: true) } }
    private var calm: DispatchWorkItem?
    static let size = NSSize(width: 38, height: 22)

    init(_ label: String) {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        wantsLayer = true
        focusRingType = .default
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: Self.size.width).isActive = true
        heightAnchor.constraint(equalToConstant: Self.size.height).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setAccessibilityLabel(label)

        let r = Self.size.height / 2
        track.wantsLayer = true
        track.layer?.cornerRadius = r
        face.wantsLayer = true
        face.layer?.cornerRadius = r
        face.layer?.masksToBounds = true
        PeekControlStyle.applyFace(faceGradient)
        face.layer?.addSublayer(faceGradient)
        rim.cornerRadius = r
        rim.rimWidth = 1.5
        rim.speed = 0
        rim.time = 2.6
        knob.wantsLayer = true
        knob.layer?.cornerRadius = (Self.size.height - 4) / 2
        knob.layer?.shadowColor = NSColor.black.cgColor
        knob.layer?.shadowOpacity = 0.28
        knob.layer?.shadowRadius = 2
        knob.layer?.shadowOffset = CGSize(width: 0, height: -1)
        for v in [track, face, rim, knob] { addSubview(v) }
        update(animated: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isEnabled: Bool { didSet { alphaValue = isEnabled ? 1 : 0.4 } }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
    }

    override func layout() {
        super.layout()
        track.frame = bounds
        face.frame = bounds
        rim.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        faceGradient.frame = face.bounds
        CATransaction.commit()
        layoutKnob(animated: false)
    }

    private var knobFrame: NSRect {
        let d = bounds.height - 4
        let w = pressing ? d + 5 : d
        return NSRect(x: isOn ? bounds.width - 2 - w : 2, y: 2, width: w, height: d)
    }

    private func layoutKnob(animated: Bool) {
        let frame = knobFrame
        if animated { PeekControlStyle.animate(self, duration: 0.22) { self.knob.animator().frame = frame } }
        else { knob.frame = frame }
    }

    private func update(animated: Bool) {
        let apply = {
            self.face.animator().alphaValue = self.isOn ? 1 : 0
            self.rim.animator().alphaValue = self.isOn ? 1 : 0
            self.knob.animator().frame = self.knobFrame
        }
        if animated { PeekControlStyle.animate(self, duration: 0.22, apply) }
        else { face.alphaValue = isOn ? 1 : 0; rim.alphaValue = isOn ? 1 : 0; knob.frame = knobFrame }
        setAccessibilityValue(isOn)
        updateColors()
    }

    private func surge() {
        calm?.cancel()
        rim.speed = 2.2
        let work = DispatchWorkItem { [weak self] in self?.rim.speed = 0 }
        calm = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = PeekControlStyle.isDark(self)
            track.layer?.backgroundColor = PeekControlStyle.wash(self, 0.11, 0.17)
            knob.layer?.backgroundColor = (isOn || !dark ? NSColor.white : NSColor(white: 0.9, alpha: 1)).cgColor
            knob.layer?.borderWidth = dark ? 0 : 0.5
            knob.layer?.borderColor = NSColor.black.withAlphaComponent(0.06).cgColor
        }
    }

    // MARK: Input

    private func flip() {
        guard isEnabled else { return }
        isOn.toggle()
        onChange?(isOn)
        if let action { sendAction(action, to: target) }
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressing = true
        var inside = true
        while let next = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            inside = bounds.contains(convert(next.locationInWindow, from: nil))
            if next.type == .leftMouseUp { break }
        }
        pressing = false
        if inside { flip() }
    }

    override func keyDown(with event: NSEvent) {
        if event.charactersIgnoringModifiers == " " { flip() } else { super.keyDown(with: event) }
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .switch }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityPerformPress() -> Bool { flip(); return true }
}

// MARK: - Button

/// A pill button. `.plain`: a soft fill that deepens on hover. `.primary`: the dark face in a liquid-metal
/// ring, which flows while the pointer is over it.
class PeekButton: NSButton {
    enum Style { case plain, primary }

    let style: Style
    var onPress: (() -> Void)?
    var text: String {
        get { label.stringValue }
        set { label.stringValue = newValue; setAccessibilityLabel(newValue); invalidateIntrinsicContentSize() }
    }

    let label = NSTextField(labelWithString: "")
    private let fill = NSView()
    private let faceGradient = CAGradientLayer()
    private let rim = MetallicRim()
    /// Extra room on the right for a trailing glyph (the menu button's chevron).
    var trailingRoom: CGFloat = 0 { didSet { invalidateIntrinsicContentSize() } }
    private var hovering = false { didSet { updateState() } }
    private var pressing = false { didSet { updateState() } }
    static let height: CGFloat = 28

    init(_ title: String, style: Style = .plain) {
        self.style = style
        super.init(frame: .zero)
        isBordered = false
        self.title = ""
        imagePosition = .noImage
        wantsLayer = true
        focusRingType = .default
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: Self.height).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        target = self
        action = #selector(pressed)

        fill.wantsLayer = true
        fill.layer?.cornerRadius = 8
        fill.layer?.cornerCurve = .continuous
        fill.layer?.masksToBounds = true
        addSubview(fill)
        if style == .primary {
            PeekControlStyle.applyFace(faceGradient)
            fill.layer?.addSublayer(faceGradient)
            rim.cornerRadius = 8
            rim.rimWidth = 1.5
            rim.speed = 0
            rim.time = 2.6
            addSubview(rim)
        }
        label.font = .systemFont(ofSize: 12.5, weight: style == .primary ? .semibold : .medium)
        label.alignment = .center
        label.lineBreakMode = .byClipping
        addSubview(label)
        text = title
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
        updateState()
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func pressed() { onPress?() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(label.intrinsicContentSize.width) + 26 + trailingRoom, height: Self.height)
    }

    override var isEnabled: Bool { didSet { updateState() } }

    override func layout() {
        super.layout()
        fill.frame = bounds
        rim.frame = bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        faceGradient.frame = fill.bounds
        CATransaction.commit()
        let h = label.intrinsicContentSize.height
        label.frame = NSRect(x: 13, y: (bounds.height - h) / 2, width: bounds.width - 26 - trailingRoom, height: h)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill() }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        pressing = true
        super.mouseDown(with: event)
        pressing = false
    }

    override func viewDidChangeEffectiveAppearance() { updateState() }

    func updateState() {
        alphaValue = isEnabled ? 1 : (style == .primary ? 0.7 : 0.45)
        // A disabled primary button steps down to the plain look: a dimmed metal ring reads as broken.
        let metal = style == .primary && isEnabled
        rim.isHidden = !metal
        faceGradient.isHidden = !metal
        if metal { rim.speed = hovering ? (pressing ? 2.2 : 0.8) : 0 }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            switch metal ? Style.primary : .plain {
            case .plain:
                let alpha: (CGFloat, CGFloat) = pressing ? (0.16, 0.22) : (hovering && isEnabled ? (0.11, 0.16) : (0.065, 0.1))
                fill.layer?.backgroundColor = PeekControlStyle.wash(self, alpha.0, alpha.1)
                label.textColor = .labelColor
            case .primary:
                fill.layer?.backgroundColor = NSColor.black.cgColor
                label.textColor = .white
            }
        }
        // Pressed: a touch smaller, springing back.
        let scale: CGFloat = pressing ? 0.97 : 1
        layer?.sublayerTransform = {
            let b = bounds
            var t = CATransform3DMakeTranslation(b.midX, b.midY, 0)
            t = CATransform3DScale(t, scale, scale, 1)
            return CATransform3DTranslate(t, -b.midX, -b.midY, 0)
        }()
    }
}

// MARK: - Menu button

/// A pill showing the current choice and a chevron; clicking opens the choices as a menu.
final class PeekMenuButton: PeekButton {
    struct Option { var title: String; var enabled = true }

    var options: [Option] = [] { didSet { refresh() } }
    private(set) var selectedIndex = 0
    var onSelect: ((Int) -> Void)?
    private let chevron = NSImageView()

    init(_ accessibility: String, options titles: [String] = []) {
        super.init("", style: .plain)
        trailingRoom = 14
        chevron.image = HugeIcon.chevronDown.image(size: 11, stroke: 2)
        chevron.contentTintColor = .secondaryLabelColor
        addSubview(chevron)
        setAccessibilityRole(.popUpButton)
        setAccessibilityTitle(accessibility)
        onPress = { [weak self] in self?.showMenu() }
        options = titles.map { Option(title: $0) }
    }

    required init?(coder: NSCoder) { fatalError() }

    func select(_ index: Int) {
        guard options.indices.contains(index) else { return }
        selectedIndex = index
        refresh()
    }

    private func refresh() {
        text = options.indices.contains(selectedIndex) ? options[selectedIndex].title : (options.first?.title ?? "")
        setAccessibilityValue(text)
    }

    override func layout() {
        super.layout()
        chevron.frame = NSRect(x: bounds.width - 13 - 12, y: (bounds.height - 12) / 2, width: 12, height: 12)
    }

    private func showMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (i, option) in options.enumerated() {
            let item = NSMenuItem(title: option.title, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.isEnabled = option.enabled
            item.state = i == selectedIndex ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: menu.item(at: selectedIndex), at: NSPoint(x: 4, y: isFlipped ? bounds.height - 4 : 4), in: self)
    }

    @objc private func pick(_ item: NSMenuItem) {
        guard item.tag != selectedIndex else { return }
        select(item.tag)
        onSelect?(item.tag)
    }
}

// MARK: - Segments

/// A few mutually exclusive choices side by side; a raised thumb slides to the chosen one.
final class PeekSegments: NSView {
    private(set) var selectedIndex = 0
    var onSelect: ((Int) -> Void)?
    private let thumb = NSView()
    private var buttons: [NSButton] = []
    private let stack = NSStackView()

    init(_ titles: [String], accessibility: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(accessibility)
        thumb.wantsLayer = true
        thumb.layer?.cornerRadius = 7
        thumb.layer?.cornerCurve = .continuous
        thumb.layer?.shadowColor = NSColor.black.cgColor
        thumb.layer?.shadowRadius = 2
        thumb.layer?.shadowOffset = CGSize(width: 0, height: -1)
        addSubview(thumb)
        stack.spacing = 0
        stack.alignment = .centerY
        stack.distribution = .fillEqually
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for (i, t) in titles.enumerated() {
            let b = NSButton(title: t, target: self, action: #selector(tapped(_:)))
            b.isBordered = false
            b.tag = i
            b.setAccessibilityRole(.radioButton)
            b.translatesAutoresizingMaskIntoConstraints = false
            b.heightAnchor.constraint(equalToConstant: 24).isActive = true
            b.widthAnchor.constraint(greaterThanOrEqualToConstant: ceil((t as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: .semibold)]).width) + 24).isActive = true
            buttons.append(b)
            stack.addArrangedSubview(b)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 28),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: 2),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
        ])
        setContentHuggingPriority(.required, for: .horizontal)
        restyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    func select(_ index: Int, animated: Bool = false) {
        guard buttons.indices.contains(index) else { return }
        selectedIndex = index
        restyle()
        if animated { PeekControlStyle.animate(self, duration: 0.26) { self.placeThumb(animated: true) } }
        else { needsLayout = true }
    }

    @objc private func tapped(_ sender: NSButton) {
        guard sender.tag != selectedIndex else { restyle(); return }
        select(sender.tag, animated: true)
        onSelect?(sender.tag)
    }

    override func layout() {
        super.layout()
        placeThumb(animated: false)
    }

    private func placeThumb(animated: Bool) {
        // The segments get their frames from the stack's own layout pass: settle it before measuring.
        stack.layoutSubtreeIfNeeded()
        guard buttons.indices.contains(selectedIndex) else { return }
        let b = buttons[selectedIndex]
        let x = convert(b.bounds, from: b).minX
        // The full height of the track inside its 2pt inset, whatever the label's own height.
        let frame = NSRect(x: x, y: 2, width: b.bounds.width, height: bounds.height - 4)
        if animated { thumb.animator().frame = frame } else { thumb.frame = frame }
    }

    override func viewDidChangeEffectiveAppearance() { restyle() }

    private func restyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = PeekControlStyle.isDark(self)
            layer?.backgroundColor = PeekControlStyle.wash(self, 0.065, 0.1)
            thumb.layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.16) : NSColor.white).cgColor
            thumb.layer?.shadowOpacity = dark ? 0 : 0.14
            for b in buttons {
                let on = b.tag == selectedIndex
                b.setAccessibilityValue(on)
                b.attributedTitle = NSAttributedString(string: b.title, attributes: [
                    .font: NSFont.systemFont(ofSize: 12.5, weight: on ? .semibold : .medium),
                    .foregroundColor: on ? NSColor.labelColor : NSColor.secondaryLabelColor,
                ])
            }
        }
    }
}
