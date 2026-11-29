import AppKit

/// Peek's chrome colors. The page card and the active tab share `cardColor` unless the site has its own.
enum Chrome {
    /// Window background behind the tabs.
    static let frame = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            : NSColor(srgbRed: 0.91, green: 0.91, blue: 0.92, alpha: 1)
    }
    /// The container (active tab, URL row, Chat) when the site gives no color: a light gray, like Dia.
    static let card = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.15, green: 0.15, blue: 0.16, alpha: 1)
            : NSColor(srgbRed: 0.953, green: 0.957, blue: 0.965, alpha: 1)
    }
    /// Peek's own pages (new tab, answers), shown on the page card inside the container.
    static let page = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            : NSColor(srgbRed: 0.99, green: 0.99, blue: 0.99, alpha: 1)
    }
    /// The new tab page's edge color (its vignette fades to this): true black in dark mode, white in light.
    /// The active tab and toolbar take it on the new tab page so they flow into the page.
    static let newTabEdge = NSColor(name: nil) { a in
        a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .black
            : NSColor(srgbRed: 1, green: 0.86, blue: 0.70, alpha: 1)
    }
    /// Corner radius of pills and the pinned group.
    static let pillRadius: CGFloat = 9
    /// Space between floating pills and the active tab or toolbar.
    static let gap: CGFloat = 6
    /// The active tab's outer (flare) radius: concentric with a neighbouring pill's corner, so the gap
    /// stays exactly `gap` all the way around the corner.
    static let flare: CGFloat = pillRadius + gap
    static let inset: CGFloat = 6
    /// The container's corner radius; the page card inside it uses this minus the inset (concentric).
    static let containerRadius: CGFloat = 16
}

/// The single row of tabs in the title bar. Pinned tabs come first as small icon-only tabs.
/// The active tab is drawn as a raised shape that flows into the toolbar below it.
final class TabStripView: NSView {
    weak var controller: BrowserWindowController?
    /// The color of the active tab, URL row and container (set by the window: the page's color, or gray
    /// while the Chat panel is open).
    var containerColor: NSColor = Chrome.page { didSet { items.values.forEach { $0.refreshColors() } } }
    private var items: [ObjectIdentifier: TabItemView] = [:]
    private var itemOrder: [ObjectIdentifier] = []
    private var animateLayout = false
    private weak var draggedItem: TabItemView?
    private var draggedCenter: CGFloat = 0
    private let newTabButton = HoverButton()
    /// Always shown, left of the new tab button.
    let downloads = DownloadsButton()
    /// Where tabs must stop: the leftmost of the trailing buttons.
    private var trailingControlsMinX: CGFloat {
        downloads.frame.minX
    }

    /// One point taller than the title bar: the strip overlaps the card's top border so the active
    /// tab covers it and flows into the toolbar without a line.
    static let height: CGFloat = 41
    /// Room for the traffic-light buttons.
    private static let defaultInset: CGFloat = 78
    var usesFullScreenInset = false { didSet { needsLayout = true } }
    private var leadingInset: CGFloat {
        if usesFullScreenInset { return 12 }
        guard let zoom = window?.standardWindowButton(.zoomButton), zoom.window === window,
              !zoom.isHiddenOrHasHiddenAncestor else { return Self.defaultInset }
        let controls = convert(zoom.bounds, from: zoom)
        guard !controls.isEmpty else { return Self.defaultInset }
        let bottomGap = max(0, bounds.maxY - 1 - controls.maxY)
        return ceil(controls.maxX + bottomGap)
    }
    /// The shared gray container behind all pinned tabs.
    private var pinnedGroups: [NSRect] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        newTabButton.image = HugeIcon.add.image(size: 17, label: "New Tab")
        newTabButton.contentTintColor = .secondaryLabelColor
        newTabButton.target = self
        newTabButton.action = #selector(newTab)
        newTabButton.toolTip = "New Tab (⌘T)"
        newTabButton.setAccessibilityLabel("New Tab")
        addSubview(newTabButton)
        downloads.tint = .secondaryLabelColor
        addSubview(downloads)

    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override var isFlipped: Bool { true }

    override func mouseUp(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) }
    }

    @objc private func newTab() { controller?.newTab() }

    override func draw(_ dirtyRect: NSRect) {
        // The pinned group needs more fill in dark mode to read as a shape against the dark frame.
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        NSColor.labelColor.withAlphaComponent(dark ? 0.11 : 0.065).setFill()
        for g in pinnedGroups { NSBezierPath(roundedRect: g, xRadius: Chrome.pillRadius, yRadius: Chrome.pillRadius).fill() }
    }

    func reload() {
        guard let controller else { return }
        let groups = controller.tabGroups
        let order = groups.compactMap(\.first).map(ObjectIdentifier.init)
        let ids = Set(order)
        animateLayout = animateLayout || order != itemOrder
        itemOrder = order
        for (id, view) in items where !ids.contains(id) {
            items[id] = nil
            if draggedItem === view { draggedItem = nil }
            if BrowserMotion.enabled(for: view) {
                view.isClosing = true
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.15
                    context.timingFunction = BrowserMotion.timing
                    view.animator().alphaValue = 0
                } completionHandler: {
                    Task { @MainActor in view.removeFromSuperview() }
                }
            } else {
                view.removeFromSuperview()
            }
        }
        for group in groups {
            guard let tab = group.first else { continue }
            let id = ObjectIdentifier(tab)
            let view = items[id] ?? {
                let v = TabItemView(tab: tab, strip: self)
                items[id] = v
                addSubview(v)
                return v
            }()
            view.isActive = group.contains { $0 === controller.activeTab }
            view.groupPinned = group.contains(where: \.isPinned)
            view.splitTabs = controller.splitTabs(for: tab)
            view.refresh()
        }
        // The active tab's flares overlap its neighbours, so it goes on top.
        if let v = items.values.first(where: \.isActive) {
            addSubview(v, positioned: .above, relativeTo: nil)
        }
        if let draggedItem { addSubview(draggedItem, positioned: .above, relativeTo: nil) }
        needsLayout = true
    }

    func refresh(_ tab: Tab) {
        guard let controller else { return }
        let view = items[ObjectIdentifier(tab)] ?? controller.splitPartner(of: tab).flatMap { items[ObjectIdentifier($0)] }
        guard let view else { return }
        view.splitTabs = controller.splitTabs(for: view.tab)
        view.refresh()
    }

    func tabItem(at pointInWindow: NSPoint) -> TabItemView? {
        let point = convert(pointInWindow, from: nil)
        guard bounds.contains(point), point.x < trailingControlsMinX else { return nil }
        return items.values.first { $0.acceptsTabPress(at: point) }
    }

    func canMoveWindow(at pointInWindow: NSPoint) -> Bool {
        let point = convert(pointInWindow, from: nil)
        return bounds.contains(point) && point.x >= leadingInset && !newTabButton.frame.contains(point)
            && !downloads.frame.contains(point)
            && !items.values.contains { $0.containsBody(at: point) }
    }

    func drag(_ tab: Tab, centerX: CGFloat) {
        guard let controller, let source = items[ObjectIdentifier(tab)] else { return }
        let group = controller.tabGroups.compactMap { $0.first.flatMap { items[ObjectIdentifier($0)] } }
            .filter { $0.groupPinned == source.groupPinned }
        if draggedItem !== source {
            draggedItem = source
            addSubview(source, positioned: .above, relativeTo: nil)
        }
        let first = group.first?.frame.midX ?? centerX
        let last = group.last?.frame.midX ?? centerX
        let limit = max(first, min(last, trailingControlsMinX - source.frame.width / 2))
        draggedCenter = min(max(centerX, first), limit)
        let current = source.frame.midX
        let goingLeft = centerX < current
        let candidates = group.filter {
            let peer = $0.frame.midX
            let threshold = (peer + current) / 2
            return goingLeft ? peer < current && centerX < threshold : peer > current && centerX > threshold
        }
        if let target = goingLeft ? candidates.first : candidates.last {
            controller.moveTab(tab, to: target.tab)
            layoutSubtreeIfNeeded()
        }
        BrowserMotion.setHorizontalOffset(draggedCenter - source.frame.midX, on: source)
    }

    func endDrag() {
        guard let draggedItem else { return }
        let offset = draggedItem.visualOffset
        self.draggedItem = nil
        BrowserMotion.slide(draggedItem, from: offset)
        if let active = items.values.first(where: \.isActive) {
            addSubview(active, positioned: .above, relativeTo: nil)
        }
    }

    override func layout() {
        super.layout()
        guard let controller else { return }
        defer { animateLayout = false }
        // Dia's proportions: every tab view starts 3pt from the top (the active tab's shape fills it and
        // runs into the toolbar); inactive pills and the pinned group sit 2pt lower and stop 6pt above the
        // toolbar, so they never meet the active tab's flares. 6pt between tabs.
        let top: CGFloat = 3
        let h = bounds.height - top
        let gap = Chrome.gap
        let f = Chrome.flare
        var x = leadingInset
        let groups = controller.tabGroups.compactMap { $0.first.flatMap { items[ObjectIdentifier($0)] } }
        let pinned = groups.filter(\.groupPinned)
        let regular = groups.filter { !$0.groupPinned }

        // Pinned tabs share one gray container; slots touch its edges so an active pinned tab's corners
        // cover the container's corners exactly.
        let groupStart = x
        for tab in pinned {
            let pinW: CGFloat = tab.splitTabs == nil ? 36 : 150
            place(tab, at: NSRect(x: x - f, y: top, width: pinW + 2 * f, height: h))
            x += pinW
        }
        pinnedGroups = pinned.isEmpty ? [] : [NSRect(x: groupStart, y: top + TabItemView.pillTop, width: x - groupStart,
                                                      height: h - TabItemView.pillTop - TabItemView.pillBottomInset)]
        if !pinned.isEmpty { x += gap }

        // The new tab button always sits at the right edge.
        let plus: CGFloat = 28
        // Same right margin as the toolbar's and the Chat panel's last button (card inset + 8), and the
        // toolbar's 4pt spacing, so the strip's buttons line up with the icons below them.
        newTabButton.frame = NSRect(x: bounds.width - Chrome.inset - 8 - plus, y: top + TabItemView.contentMid(h) - 14,
                                    width: plus, height: 28)
        downloads.frame = newTabButton.frame.offsetBy(dx: -(plus + 4), dy: 0)
        let available = trailingControlsMinX - 8 - x
        let count = CGFloat(max(regular.count, 1))
        let usable = available - gap * (count - 1)
        let splitCount = CGFloat(regular.filter { $0.splitTabs != nil }.count)
        let splitWidth = max(120, min(190, usable / count))
        let standardWidth = max(44, min(190, (usable - splitCount * splitWidth) / max(1, count - splitCount)))
        for tab in regular {
            let width = tab.splitTabs == nil ? standardWidth : splitWidth
            place(tab, at: NSRect(x: x - f, y: top, width: width + 2 * f, height: h))
            x += width + gap
        }
        needsDisplay = true
    }

    private func place(_ item: TabItemView, at frame: NSRect) {
        guard item.frame != frame else { return }
        let previousFrame = item.frame
        let visualCenter = previousFrame.midX + item.visualOffset
        item.frame = frame
        if item === draggedItem {
            BrowserMotion.setHorizontalOffset(draggedCenter - frame.midX, on: item)
        } else if previousFrame.isEmpty {
            BrowserMotion.fadeIn(item, from: 0.15, offset: -5)
        } else if animateLayout {
            BrowserMotion.slide(item, from: visualCenter - frame.midX)
        }
    }
}

final class TabItemView: NSView {
    let tab: Tab
    private weak var strip: TabStripView?
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let rightLabel = NSTextField(labelWithString: "")
    private let closeButton = HoverButton()
    private let leftPaneClose = HoverButton()
    private let rightPaneClose = HoverButton()
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            updateClose()
            guard BrowserMotion.enabled(for: self) else { hoverAmount = hovering ? 1 : 0; return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = hovering ? 0.12 : 0.2
                context.timingFunction = BrowserMotion.timing
                animator().hoverAmount = hovering ? 1 : 0
            }
        }
    }
    /// 0…1: how much of the hover pill shows (animated).
    @objc dynamic var hoverAmount: CGFloat = 0 { didSet { needsDisplay = true } }

    override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        key == "hoverAmount" ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }
    var isActive = false { didSet { if oldValue != isActive { needsDisplay = true } } }
    var groupPinned = false
    var splitTabs: (left: Tab, right: Tab)?
    var isClosing = false
    var visualOffset: CGFloat { layer?.presentation()?.transform.m41 ?? layer?.transform.m41 ?? 0 }
    private var mouseDownPoint: NSPoint?
    private var grabOffset: CGFloat = 0
    private var isDragging = false

    init(tab: Tab, strip: TabStripView) {
        self.tab = tab
        self.strip = strip
        super.init(frame: .zero)
        wantsLayer = true
        icon.imageScaling = .scaleProportionallyDown
        for title in [label, rightLabel] {
            title.font = .systemFont(ofSize: 12.5, weight: .regular)
            title.lineBreakMode = .byTruncatingTail
        }
        icon.wantsLayer = true
        for button in [closeButton, leftPaneClose, rightPaneClose] {
            button.image = HugeIcon.close.image(size: 12, stroke: 2)
            button.cornerRadius = 5
            button.target = self
        }
        closeButton.setAccessibilityLabel("Close tab")
        leftPaneClose.setAccessibilityLabel("Close left split pane")
        rightPaneClose.setAccessibilityLabel("Close right split pane")
        closeButton.action = #selector(closeTab)
        leftPaneClose.action = #selector(closePane(_:))
        rightPaneClose.action = #selector(closePane(_:))
        [icon, label, rightLabel, closeButton, leftPaneClose, rightPaneClose].forEach(addSubview)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// The tab body, without the flares.
    private var body: NSRect { bounds.insetBy(dx: Chrome.flare, dy: 0) }

    func refresh() {
        if let splitTabs {
            icon.image = HugeIcon.split.image(size: 16, label: "Split tab")
            label.stringValue = splitTabs.left.title
            rightLabel.stringValue = splitTabs.right.title
            leftPaneClose.toolTip = "Close \(splitTabs.left.title)"
            rightPaneClose.toolTip = "Close \(splitTabs.right.title)"
            toolTip = "\(splitTabs.left.title) · \(splitTabs.right.title)"
        } else {
            icon.image = tab.isBlank ? (.newTabMark ?? HugeIcon.square.image(size: 16))
                : (tab.favicon ?? HugeIcon.globe.image(size: 16))
            label.stringValue = tab.title
            toolTip = tab.title
        }
        refreshColors()
        updateClose()
        needsDisplay = true
        needsLayout = true
    }

    /// Icon-only tabs (too narrow for a title).
    private var compact: Bool { body.width < 76 }

    private func updateClose() {
        let wasHidden = closeButton.isHidden
        closeButton.isHidden = splitTabs != nil || groupPinned || !(hovering || (isActive && !compact))
        if wasHidden && !closeButton.isHidden { BrowserMotion.fadeIn(closeButton) }
        leftPaneClose.isHidden = splitTabs == nil
        rightPaneClose.isHidden = splitTabs == nil
        rightLabel.isHidden = splitTabs == nil
        icon.isHidden = !groupPinned && compact && !closeButton.isHidden
        needsLayout = true
    }

    private var activeColor: NSColor { strip?.containerColor ?? Chrome.page }

    func refreshColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let text: NSColor = isActive ? activeColor.contrastingText : .labelColor
            label.textColor = text
            rightLabel.textColor = text
            icon.contentTintColor = tab.isBlank && splitTabs == nil ? text.withAlphaComponent(0.7) : text
            for button in [closeButton, leftPaneClose, rightPaneClose] {
                button.contentTintColor = text.withAlphaComponent(0.85)
                button.hoverColor = text.withAlphaComponent(0.12)
            }
            // Dark favicons vanish on the dark frame: give them a light plate (like Safari's favorites).
            let background = isActive ? activeColor : Chrome.frame
            let needsPlate = splitTabs == nil && !tab.isBlank && tab.favicon.map {
                !$0.isTemplate && ($0.averageLuminance ?? 1) < 0.22 && background.luminance < 0.2
            } ?? false
            if needsPlate, let favicon = tab.favicon {
                let small = favicon.copy() as! NSImage
                small.size = NSSize(width: 13, height: 13)
                icon.image = small
            }
            icon.layer?.backgroundColor = needsPlate ? NSColor(white: 0.92, alpha: 1).cgColor : nil
            icon.layer?.cornerRadius = 5
            icon.layer?.cornerCurve = .continuous
        }
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColors()
    }

    override func draw(_ dirtyRect: NSRect) {
        if isActive {
            // Rounded top corners, and true quarter-circle flares that turn smoothly into the toolbar.
            // The flare radius is the pill radius plus the gap, so it is concentric with the corner
            // of the pill or pinned group beside it and the gap stays even around the curve.
            let r: CGFloat = 10, f = Chrome.flare, h = bounds.height, w = bounds.width
            let p = NSBezierPath()
            p.move(to: NSPoint(x: 0, y: h))
            // bottom-left flare: concave arc centered outside the tab
            p.appendArc(withCenter: NSPoint(x: 0, y: h - f), radius: f, startAngle: 90, endAngle: 0, clockwise: true)
            p.line(to: NSPoint(x: f, y: r))
            p.appendArc(withCenter: NSPoint(x: f + r, y: r), radius: r, startAngle: 180, endAngle: 270, clockwise: false)
            p.line(to: NSPoint(x: w - f - r, y: 0))
            p.appendArc(withCenter: NSPoint(x: w - f - r, y: r), radius: r, startAngle: 270, endAngle: 360, clockwise: false)
            p.line(to: NSPoint(x: w - f, y: h - f))
            p.appendArc(withCenter: NSPoint(x: w, y: h - f), radius: f, startAngle: 180, endAngle: 90, clockwise: true)
            p.close()
            activeColor.setFill()
            p.fill()
        } else if hoverAmount > 0 {
            // Same top as the active tab; stops short of the card so the gap reads clearly.
            var pill = pillRect
            if groupPinned { pill = pill.insetBy(dx: 2, dy: 2) }
            let r: CGFloat = groupPinned ? Chrome.pillRadius - 2 : Chrome.pillRadius
            let path = NSBezierPath(roundedRect: pill, xRadius: r, yRadius: r)
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            NSColor.labelColor.withAlphaComponent((dark ? 0.13 : 0.09) * hoverAmount).setFill()
            path.fill()
        }
    }

    /// The band icons and titles sit in, identical for active and inactive tabs so nothing moves on select.
    /// Inactive pills (and the pinned group) start this far below the tab's top…
    static let pillTop: CGFloat = 2
    /// …and stop this far above the toolbar, clear of the active tab's flares.
    static let pillBottomInset: CGFloat = Chrome.gap
    /// Vertical center for icons and titles, the same for active and inactive tabs.
    static func contentMid(_ height: CGFloat) -> CGFloat { (pillTop + height - pillBottomInset) / 2 }
    private var pillRect: NSRect {
        NSRect(x: body.minX, y: Self.pillTop, width: body.width, height: bounds.height - Self.pillTop - Self.pillBottomInset)
    }

    override func layout() {
        super.layout()
        let b = body
        let mid = Self.contentMid(bounds.height)
        if splitTabs != nil {
            icon.frame = NSRect(x: b.minX + 9, y: mid - 8, width: 16, height: 16)
            label.isHidden = false
            let start = b.minX + 30
            let slot = max(0, (b.maxX - 6 - start) / 2)
            for (index, pair) in [(label, leftPaneClose), (rightLabel, rightPaneClose)].enumerated() {
                let (title, close) = pair
                let x = start + CGFloat(index) * slot
                let titleWidth = max(0, slot - 18)
                let textWidth = min(titleWidth, ceil(title.intrinsicContentSize.width))
                title.frame = NSRect(x: x, y: mid - 8, width: titleWidth, height: 16)
                close.frame = NSRect(x: x + textWidth, y: mid - 7, width: 14, height: 14)
            }
            return
        }
        if groupPinned {
            label.isHidden = true
            icon.frame = NSRect(x: b.midX - 8, y: mid - 8, width: 16, height: 16)
            if icon.layer?.backgroundColor != nil { icon.frame = icon.frame.insetBy(dx: -1.5, dy: -1.5) }
            return
        }
        icon.frame = NSRect(x: compact ? b.midX - 8 : b.minX + 10, y: mid - 8, width: 16, height: 16)
        if icon.layer?.backgroundColor != nil { icon.frame = icon.frame.insetBy(dx: -1.5, dy: -1.5) }
        closeButton.frame = compact ? NSRect(x: b.midX - 9, y: mid - 9, width: 18, height: 18)
                                    : NSRect(x: b.maxX - 24, y: mid - 9, width: 18, height: 18)
        let right = closeButton.isHidden ? b.maxX - 10 : b.maxX - 28
        label.isHidden = compact
        label.frame = NSRect(x: b.minX + 32, y: mid - 8, width: max(0, right - b.minX - 32), height: 16)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The flares belong to the neighbours.
        let translated = NSPoint(x: point.x - visualOffset, y: point.y)
        let local = convert(translated, from: superview)
        guard !isClosing, body.contains(local), let hit = super.hitTest(translated) else { return nil }
        return [closeButton, leftPaneClose, rightPaneClose].contains { $0 === hit } ? hit : self
    }

    func containsBody(at point: NSPoint) -> Bool {
        body.contains(convert(NSPoint(x: point.x - visualOffset, y: point.y), from: superview))
    }

    func acceptsTabPress(at point: NSPoint) -> Bool {
        let local = convert(NSPoint(x: point.x - visualOffset, y: point.y), from: superview)
        return body.contains(local) && ![closeButton, leftPaneClose, rightPaneClose].contains {
            !$0.isHidden && $0.frame.contains(local)
        }
    }

    /// Hover is tracked on the visible body only. The view itself is wider (it draws the flares), and
    /// neighbouring tab views overlap, so tracking the whole view lit up two pinned tabs at once.
    override func updateTrackingAreas() {
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: body, options: [.mouseEnteredAndExited, .activeInActiveApp],
                                       owner: self, userInfo: nil))
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func mouseDown(with event: NSEvent) {
        guard let strip else { return }
        let point = strip.convert(event.locationInWindow, from: nil)
        mouseDownPoint = point
        grabOffset = frame.midX + visualOffset - point.x
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let strip, let start = mouseDownPoint else { return }
        let point = strip.convert(event.locationInWindow, from: nil)
        guard isDragging || abs(point.x - start.x) >= 5 else { return }
        isDragging = true
        strip.drag(tab, centerX: point.x + grabOffset)
    }

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPoint = nil; isDragging = false }
        guard mouseDownPoint != nil else { return }
        if isDragging {
            strip?.endDrag()
            AppDelegate.shared.saveSession()
        } else {
            strip?.controller?.selectTabGroup(containing: tab)
        }
    }

    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { closeTab() }
    }

    @objc private func closeTab() { strip?.controller?.closeTabGroup(containing: tab) }

    @objc private func closePane(_ sender: HoverButton) {
        guard let splitTabs else { return }
        strip?.controller?.closeTab(sender === leftPaneClose ? splitTabs.left : splitTabs.right)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let m = NSMenu()
        m.addItem(withTitle: groupPinned ? "Unpin Tab" : "Pin Tab", action: #selector(pin), keyEquivalent: "").target = self
        m.addItem(withTitle: "Duplicate Tab", action: #selector(duplicate), keyEquivalent: "").target = self
        m.addItem(withTitle: "Copy Link", action: #selector(copyLink), keyEquivalent: "").target = self
        if let controller = strip?.controller {
            let splitMenu = NSMenu()
            splitMenu.addItem(withTitle: "New Tab", action: #selector(splitWithNewTab), keyEquivalent: "").target = self
            let partner = controller.splitPartner(of: tab)
            let otherTabs = controller.tabGroups.compactMap(\.first).filter { $0 !== tab && $0 !== partner }
            if !otherTabs.isEmpty { splitMenu.addItem(.separator()) }
            for other in otherTabs {
                let item = NSMenuItem(title: other.title, action: #selector(splitWithTab(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = other
                splitMenu.addItem(item)
            }
            let splitItem = NSMenuItem(title: "Split with", action: nil, keyEquivalent: "")
            splitItem.submenu = splitMenu
            m.addItem(splitItem)
            if controller.splitPartner(of: tab) != nil {
                m.addItem(withTitle: "Exit Split View", action: #selector(unsplit), keyEquivalent: "").target = self
            }
        }
        m.addItem(.separator())
        m.addItem(withTitle: splitTabs == nil ? "Close Tab" : "Close Split Tab", action: #selector(closeTab), keyEquivalent: "").target = self
        m.addItem(withTitle: "Close Other Unpinned Tabs", action: #selector(closeOthers), keyEquivalent: "").target = self
        return m
    }

    @objc private func pin() { strip?.controller?.togglePinTabGroup(containing: tab) }
    @objc private func splitWithNewTab() { strip?.controller?.split(tab) }
    @objc private func splitWithTab(_ item: NSMenuItem) {
        guard let other = item.representedObject as? Tab else { return }
        strip?.controller?.split(tab, with: other)
    }
    @objc private func unsplit() { strip?.controller?.unsplit(tab) }
    @objc private func duplicate() {
        if let u = tab.url { strip?.controller?.openTab(url: u, activate: true, after: tab) }
    }
    @objc private func copyLink() {
        guard let u = tab.url else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(u.absoluteString, forType: .string)
    }
    @objc private func closeOthers() { strip?.controller?.closeUnpinnedTabs(except: tab) }
}
