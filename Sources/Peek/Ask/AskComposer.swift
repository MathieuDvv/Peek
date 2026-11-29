import AppKit

/// A rounded pill: optional icon, a title, and an optional trailing remove button.
final class ChipView: NSView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let remove = NSButton()
    var onClick: (() -> Void)?
    var onRemove: (() -> Void)? { didSet { remove.isHidden = onRemove == nil } }

    init(title: String, image: NSImage?) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 13
        layer?.borderWidth = 1
        icon.image = image
        icon.imageScaling = .scaleProportionallyDown
        icon.contentTintColor = .secondaryLabelColor
        label.stringValue = title
        label.font = .systemFont(ofSize: 12.5)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        remove.image = HugeIcon.close.image(size: 11, stroke: 2, label: "Remove")
        remove.setAccessibilityLabel("Remove")
        remove.isBordered = false
        remove.contentTintColor = .secondaryLabelColor
        remove.target = self
        remove.action = #selector(removeTapped)
        remove.isHidden = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
        let stack = NSStackView(views: [icon, label, remove])
        stack.spacing = 5
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 9, bottom: 0, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: 26),
            icon.widthAnchor.constraint(equalToConstant: 14), icon.heightAnchor.constraint(equalToConstant: 14),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 180),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(title: String, image: NSImage?) {
        label.stringValue = title
        icon.image = image
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }
    override func mouseUp(with event: NSEvent) { onClick?() }
    override func mouseEntered(with event: NSEvent) {
        guard onClick != nil else { return }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            BrowserMotion.setBackground(NSColor.labelColor.withAlphaComponent(0.07).cgColor, of: self, duration: 0.14)
        }
    }
    override func mouseExited(with event: NSEvent) {
        BrowserMotion.setBackground(NSColor.clear.cgColor, of: self, duration: 0.2)
    }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool { onClick?(); return onClick != nil }
    @objc private func removeTapped() { onRemove?() }
}

/// The page attached to a question: favicon in a white tile, title and domain (Dia's context card).
final class PageContextCard: NSView {
    private let tile = NSView()
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let host = NSTextField(labelWithString: "")
    private let remove = NSButton()
    var onRemove: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 12
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 8
        icon.imageScaling = .scaleProportionallyDown
        title.font = .systemFont(ofSize: 13, weight: .medium)
        title.lineBreakMode = .byTruncatingTail
        host.font = .systemFont(ofSize: 12)
        host.textColor = .secondaryLabelColor
        host.lineBreakMode = .byTruncatingTail
        remove.image = HugeIcon.close.image(size: 12, stroke: 2, label: "Remove page")
        remove.setAccessibilityLabel("Remove page")
        remove.isBordered = false
        remove.contentTintColor = .secondaryLabelColor
        remove.target = self
        remove.action = #selector(removeTapped)
        remove.isHidden = true
        let text = NSStackView(views: [title, host])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        for v in [tile, icon, text, remove] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 52),
            widthAnchor.constraint(lessThanOrEqualToConstant: 220),
            tile.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            tile.centerYAnchor.constraint(equalTo: centerYAnchor),
            tile.widthAnchor.constraint(equalToConstant: 32), tile.heightAnchor.constraint(equalToConstant: 32),
            icon.centerXAnchor.constraint(equalTo: tile.centerXAnchor), icon.centerYAnchor.constraint(equalTo: tile.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18), icon.heightAnchor.constraint(equalToConstant: 18),
            text.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 10),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -26),
            remove.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            remove.topAnchor.constraint(equalTo: topAnchor, constant: 6),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ tab: Tab) {
        title.stringValue = tab.title
        host.stringValue = (tab.host ?? "").replacingOccurrences(of: "www.", with: "")
        icon.image = tab.favicon ?? HugeIcon.globe.image(size: 18)
        icon.contentTintColor = .secondaryLabelColor
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.05).cgColor
            tile.layer?.backgroundColor = (dark ? NSColor(white: 0.28, alpha: 1) : NSColor.white).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }
    override func mouseEntered(with event: NSEvent) { if onRemove != nil { BrowserMotion.setHidden(false, remove, pop: true) } }
    override func mouseExited(with event: NSEvent) { BrowserMotion.setHidden(true, remove) }
    @objc private func removeTapped() { onRemove?() }
}

/// Dia's question box: a white rounded card with the question on top, context chips and a round
/// send button underneath. Used on the new tab page and in the Ask panel.
final class AskComposer: NSView, NSTextFieldDelegate {
    let field = NSTextField()
    let chips = NSStackView()
    /// Panel style only: trailing buttons next to the field (for example "+").
    let accessories = NSStackView()
    private let send = NSButton()
    private let panel: Bool
    private let searchIcon = NSImageView()
    /// Called with the text and the modifier keys held when it was sent.
    var onSubmit: ((String, NSEvent.ModifierFlags) -> Void)?

    /// `large`: the new tab page (field on top, chips and a gray send button below).
    /// Otherwise the Ask panel (context chips on top, field and a black send button below).
    init(placeholder: String, large: Bool) {
        panel = !large
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.borderWidth = 0.5
        shadow = NSShadow()
        layer?.shadowOpacity = 1
        layer?.shadowRadius = large ? 10 : 5
        layer?.shadowOffset = CGSize(width: 0, height: -1)

        searchIcon.image = HugeIcon.search.image(size: large ? 17 : 15)
        searchIcon.contentTintColor = .tertiaryLabelColor
        searchIcon.isHidden = !large

        field.placeholderString = placeholder
        field.font = .systemFont(ofSize: large ? 16 : 13.5)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.usesSingleLineMode = false
        field.maximumNumberOfLines = 8
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        send.image = HugeIcon.arrowUp.image(size: 16, stroke: 2, label: "Send")
        send.setAccessibilityLabel("Send")
        send.isBordered = false
        send.wantsLayer = true
        send.layer?.cornerRadius = 14
        send.target = self
        send.action = #selector(submit)

        chips.orientation = .horizontal
        chips.spacing = 6

        accessories.spacing = 4
        let pad: CGFloat = large ? 14 : 12
        var constraints = [
            send.widthAnchor.constraint(equalToConstant: large ? 28 : 32),
            send.heightAnchor.constraint(equalToConstant: large ? 28 : 32),
            field.heightAnchor.constraint(greaterThanOrEqualToConstant: large ? 22 : 18),
        ]
        if large {
            let top = NSStackView(views: [searchIcon, field])
            top.spacing = 8
            top.alignment = .firstBaseline
            let bottom = NSStackView(views: [chips, NSView(), send])
            bottom.spacing = 6
            for v in [top, bottom] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
            constraints += [
                top.topAnchor.constraint(equalTo: topAnchor, constant: 16),
                top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad + 2),
                top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
                bottom.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 16),
                bottom.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
                bottom.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -pad),
                bottom.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -pad),
            ]
        } else {
            send.layer?.cornerRadius = 16
            chips.alignment = .top
            let bottom = NSStackView(views: [field, accessories, send])
            bottom.spacing = 8
            bottom.alignment = .centerY
            let column = NSStackView(views: [chips, bottom])
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = 10
            column.translatesAutoresizingMaskIntoConstraints = false
            addSubview(column)
            constraints += [
                column.topAnchor.constraint(equalTo: topAnchor, constant: pad),
                column.leadingAnchor.constraint(equalTo: leadingAnchor, constant: pad),
                column.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                column.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
                bottom.widthAnchor.constraint(equalTo: column.widthAnchor),
            ]
        }
        NSLayoutConstraint.activate(constraints)
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    var placeholder: String {
        get { field.placeholderString ?? "" }
        set { field.placeholderString = newValue }
    }

    private func updateColors() {
        let hasText = !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = (dark ? NSColor(white: 0.2, alpha: 1) : NSColor.white).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.4 : 0.07).cgColor
            // Gray until there is something to send, then solid black (Dia).
            send.layer?.backgroundColor = hasText ? NSColor.labelColor.withAlphaComponent(0.9).cgColor
                                                  : NSColor.labelColor.withAlphaComponent(0.06).cgColor
            send.contentTintColor = hasText ? (dark ? .black : .white) : .secondaryLabelColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }
    func controlTextDidChange(_ obj: Notification) { updateColors() }

    func focus() { window?.makeFirstResponder(field) }

    override func mouseDown(with event: NSEvent) { focus() }

    // Return sends; Shift-Return adds a line.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            submit()
            return true
        }
        return false
    }

    @objc private func submit() {
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let mods = NSApp.currentEvent?.modifierFlags ?? []
        field.stringValue = ""
        updateColors()
        onSubmit?(text, mods)
    }
}
