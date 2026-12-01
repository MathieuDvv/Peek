import AppKit
import QuartzCore

/// The Settings page's navigation: a centered capsule of icon-and-label tabs. The chosen tab sits on the
/// dark face ringed in flowing liquid metal (the send button's material), which glides to a new tab and
/// surges as it lands.
final class SettingsNav: NSView {
    struct Item { var title: String; var icon: HugeIcon }

    private(set) var selectedIndex = 0
    var onSelect: ((Int) -> Void)?

    private let selection = NSView()
    private let face = CAGradientLayer()
    private let rim = MetallicRim()
    private var items: [NavItem] = []
    private let stack = NSStackView()
    private var calm: DispatchWorkItem?
    private static let height: CGFloat = 40
    private static let inset: CGFloat = 4

    init(_ entries: [Item]) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = Self.height / 2
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Settings sections")

        let r = (Self.height - Self.inset * 2) / 2
        selection.wantsLayer = true
        selection.layer?.cornerRadius = r
        selection.layer?.masksToBounds = true
        PeekControlStyle.applyFace(face)
        selection.layer?.addSublayer(face)
        rim.cornerRadius = r
        rim.rimWidth = 1.75
        rim.speed = 0.5
        rim.time = 2.6
        addSubview(selection)
        addSubview(rim)

        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        for (i, entry) in entries.enumerated() {
            let item = NavItem(entry, index: i)
            item.onPress = { [weak self] index in self?.choose(index) }
            items.append(item)
            stack.addArrangedSubview(item)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            stack.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.inset),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
        ])
        restyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    func select(_ index: Int, animated: Bool) {
        guard items.indices.contains(index) else { return }
        selectedIndex = index
        restyle()
        if animated {
            layoutSubtreeIfNeeded()
            PeekControlStyle.animate(self, duration: 0.36) { self.placeSelection(animated: true) }
            surge()
        } else {
            needsLayout = true
        }
    }

    private func choose(_ index: Int) {
        guard index != selectedIndex else { return }
        select(index, animated: true)
        onSelect?(index)
    }

    /// The metal runs fast as the pill moves, then settles back to its slow flow.
    private func surge() {
        calm?.cancel()
        rim.speed = 2.4
        let work = DispatchWorkItem { [weak self] in self?.rim.speed = 0.5 }
        calm = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    override func layout() {
        super.layout()
        placeSelection(animated: false)
    }

    private func placeSelection(animated: Bool) {
        // The tabs get their frames from the stack's own layout pass: settle it before measuring.
        stack.layoutSubtreeIfNeeded()
        guard items.indices.contains(selectedIndex) else { return }
        let item = items[selectedIndex]
        let frame = convert(item.bounds, from: item)
        if animated {
            selection.animator().frame = frame
            rim.animator().frame = frame
        } else {
            selection.frame = frame
            rim.frame = frame
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        face.frame = CGRect(origin: .zero, size: frame.size)
        CATransaction.commit()
    }

    override func viewDidChangeEffectiveAppearance() { restyle() }

    private func restyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = PeekControlStyle.wash(self, 0.045, 0.07)
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
        for item in items { item.isSelected = item.index == selectedIndex }
    }
}

/// One tab: icon and label. White on the metal pill when chosen, quiet gray otherwise.
private final class NavItem: NSView {
    let index: Int
    var onPress: ((Int) -> Void)?
    var isSelected = false { didSet { restyle() } }
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let glyph: HugeIcon
    private var hovering = false { didSet { restyle() } }

    init(_ item: SettingsNav.Item, index: Int) {
        self.index = index
        glyph = item.icon
        super.init(frame: .zero)
        label.stringValue = item.title
        label.font = .systemFont(ofSize: 12.5, weight: .semibold)
        icon.imageScaling = .scaleNone
        // The tab itself is the control: its parts shouldn't be separate accessibility elements.
        icon.setAccessibilityElement(false)
        label.setAccessibilityElement(false)
        let row = NSStackView(views: [icon, label])
        row.spacing = 6
        row.alignment = .centerY
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 13),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -15),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(item.title)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
        restyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func mouseDown(with event: NSEvent) { onPress?(index) }
    override func accessibilityPerformPress() -> Bool { onPress?(index); return true }
    override func viewDidChangeEffectiveAppearance() { restyle() }

    private func restyle() {
        let color: NSColor = isSelected ? .white : (hovering ? .labelColor : .secondaryLabelColor)
        icon.image = glyph.image(size: 16, stroke: isSelected ? 1.8 : 1.6)
        icon.contentTintColor = color
        label.textColor = color
        setAccessibilityValue(isSelected)
    }
}
