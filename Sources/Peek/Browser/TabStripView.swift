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
    /// Private windows: an incognito mark right after the window controls.
    private let privateMark = NSImageView()
    private static let privateMarkSize: CGFloat = 18
    /// Always shown, left of the new tab button.
    let downloads = DownloadsButton()
    /// The window's Space, shown once there is more than one; click for the Spaces menu.
    private let spaceButton = HoverButton()
    /// Where tabs must stop: the leftmost of the trailing buttons.
    private var trailingControlsMinX: CGFloat {
        spaceButton.isHidden ? downloads.frame.minX : spaceButton.frame.minX
    }

    /// One point taller than the title bar: the strip overlaps the card's top border so the active
    /// tab covers it and flows into the toolbar without a line.
    static let height: CGFloat = 41
    /// Room for the traffic-light buttons.
    private static let defaultInset: CGFloat = 78
    var usesFullScreenInset = false { didSet { needsLayout = true } }
    /// Where tabs start: after the window controls, and after the incognito mark in a private window.
    private var leadingInset: CGFloat {
        windowControlsEnd + (controller?.isPrivateWindow == true ? Self.privateMarkSize + 10 : 0)
    }
    private var windowControlsEnd: CGFloat {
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
    private var groupBackgrounds: [(frame: NSRect, color: NSColor)] = []
    private var groupHeaders: [UUID: TabGroupHeaderView] = [:]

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
        privateMark.image = HugeIcon.incognito.image(size: Self.privateMarkSize, stroke: 1.6)
        privateMark.contentTintColor = .secondaryLabelColor
        privateMark.toolTip = "Private Window"
        privateMark.setAccessibilityLabel("Private window")
        privateMark.isHidden = true
        addSubview(privateMark)
        spaceButton.imagePosition = .imageLeading
        spaceButton.imageHugsTitle = true
        spaceButton.horizontalPadding = 8
        spaceButton.cornerRadius = 7
        spaceButton.contentTintColor = .secondaryLabelColor
        spaceButton.target = self
        spaceButton.action = #selector(showSpaces)
        spaceButton.toolTip = "Spaces (⌃1–⌃9)"
        addSubview(spaceButton)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshSpace), name: .spacesDidChange, object: nil)

    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }
    override var isFlipped: Bool { true }

    override func mouseUp(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) }
    }

    /// Tabs are down to icons (or some don't fit at all): the new tab button becomes a chevron with a menu.
    private var isCrowded = false {
        didSet {
            guard isCrowded != oldValue else { return }
            newTabButton.image = (isCrowded ? HugeIcon.chevronDown : .add).image(size: 17, label: isCrowded ? "All Tabs" : "New Tab")
            newTabButton.toolTip = isCrowded ? "All Tabs" : "New Tab (⌘T)"
            newTabButton.setAccessibilityLabel(isCrowded ? "All tabs" : "New Tab")
        }
    }

    @objc private func newTab() {
        guard isCrowded, let controller else { controller?.newTab(); return }
        let menu = NSMenu()
        let new = menu.addItem(withTitle: "New Tab", action: #selector(menuNewTab), keyEquivalent: "t")
        new.target = self
        menu.addItem(.separator())
        let namesByID = Dictionary(uniqueKeysWithValues: controller.namedTabGroups.map { ($0.id, $0.name) })
        for group in controller.tabGroups {
            guard let tab = group.first else { continue }
            let names = group.map(\.title).joined(separator: " · ")
            let title = tab.group.flatMap { namesByID[$0.id] }.map { "\($0)  ›  \(names)" } ?? names
            let item = NSMenuItem(title: title.count > 60 ? String(title.prefix(59)) + "…" : title,
                                  action: #selector(menuSelect(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tab
            item.state = group.contains { $0 === controller.activeTab } ? .on : .off
            item.image = (tab.isBlank ? NSImage.newTabMark : tab.favicon).map { img in
                let i = img.copy() as! NSImage
                i.size = NSSize(width: 16, height: 16)
                return i
            }
            if tab.isAsleep { item.toolTip = "Sleeping" }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if let active = controller.activeTab {
            let right = menu.addItem(withTitle: "Close Tabs to the Right", action: #selector(menuCloseRight), keyEquivalent: "")
            right.target = self
            right.representedObject = active
        }
        let others = menu.addItem(withTitle: "Close Other Unpinned Tabs", action: #selector(menuCloseOthers), keyEquivalent: "")
        others.target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: newTabButton.bounds.height + 4), in: newTabButton)
    }

    @objc func refreshSpace() {
        let multiple = Spaces.all.count > 1 && controller?.isPrivateWindow == false
        spaceButton.isHidden = !multiple
        if multiple, let name = controller?.currentSpace?.name {
            spaceButton.image = HugeIcon.spaces.image(size: 14, stroke: 1.6)
            spaceButton.attributedTitle = NSAttributedString(string: " " + name, attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor,
            ])
            spaceButton.setAccessibilityLabel("Space: \(name)")
        }
        needsLayout = true
    }

    @objc private func showSpaces() {
        guard let controller else { return }
        controller.spacesMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: spaceButton.bounds.height + 4), in: spaceButton)
    }

    @objc private func menuNewTab() { controller?.newTab() }
    @objc private func menuSelect(_ item: NSMenuItem) {
        if let tab = item.representedObject as? Tab { controller?.selectTabGroup(containing: tab) }
    }
    @objc private func menuCloseRight(_ item: NSMenuItem) {
        if let tab = item.representedObject as? Tab { controller?.closeTabs(rightOf: tab) }
    }
    @objc private func menuCloseOthers() { controller?.closeUnpinnedTabs(except: controller?.activeTab) }

    override func draw(_ dirtyRect: NSRect) {
        // The pinned group needs more fill in dark mode to read as a shape against the dark frame.
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        NSColor.labelColor.withAlphaComponent(dark ? 0.11 : 0.065).setFill()
        for g in pinnedGroups { NSBezierPath(roundedRect: g, xRadius: Chrome.pillRadius, yRadius: Chrome.pillRadius).fill() }
        for (frame, color) in groupBackgrounds {
            color.withAlphaComponent(dark ? 0.18 : 0.11).setFill()
            NSBezierPath(roundedRect: frame, xRadius: Chrome.pillRadius, yRadius: Chrome.pillRadius).fill()
        }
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
            view.groupColor = tab.group?.color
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
        if let group = tab.group, let header = groupHeaders[group.id], group.automaticallyNamed == true {
            header.name = controller.displayGroup(group).name
        }
    }

    func draggableItem(at pointInWindow: NSPoint) -> NSView? {
        let point = convert(pointInWindow, from: nil)
        guard bounds.contains(point), point.x < trailingControlsMinX else { return nil }
        if let header = groupHeaders.values.first(where: { $0.frame.contains(point) }) { return header }
        return items.values.first { !$0.isHidden && $0.acceptsTabPress(at: point) }
    }

    func canMoveWindow(at pointInWindow: NSPoint) -> Bool {
        let point = convert(pointInWindow, from: nil)
        return bounds.contains(point) && point.x >= leadingInset && !newTabButton.frame.contains(point)
            && !downloads.frame.contains(point) && (spaceButton.isHidden || !spaceButton.frame.contains(point))
            && !groupHeaders.values.contains { $0.frame.contains(point) }
            && !items.values.contains { !$0.isHidden && $0.containsBody(at: point) }
    }

    func drag(_ tab: Tab, centerX: CGFloat) {
        guard let controller, let source = items[ObjectIdentifier(tab)] else { return }
        let group = controller.tabGroups.compactMap { $0.first.flatMap { items[ObjectIdentifier($0)] } }
            .filter { !$0.isHidden && $0.groupPinned == source.groupPinned }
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
            guard tab.group == nil || tab.group?.id == $0.tab.group?.id else { return false }
            let peer = $0.frame.midX
            let threshold = (peer + current) / 2
            return goingLeft ? peer < current && centerX < threshold : peer > current && centerX > threshold
        }
        let target: Tab?
        if tab.group == nil && !source.groupPinned {
            let blocks = dragBlocks()
            let peers = blocks.filter { $0.tab !== tab }
            target = goingLeft
                ? peers.first(where: { $0.frame.midX < current && centerX < $0.frame.midX })?.tab
                : peers.last(where: { $0.frame.midX > current && centerX > $0.frame.midX })?.tab
        } else {
            target = (goingLeft ? candidates.first : candidates.last)?.tab
        }
        if let target {
            controller.moveTab(tab, to: target)
            layoutSubtreeIfNeeded()
        }
        BrowserMotion.setHorizontalOffset(draggedCenter - source.frame.midX, on: source)
    }

    func endDrag(at point: NSPoint?) {
        guard let draggedItem else { return }
        if let point, bounds.contains(point), let id = draggedItem.tab.group?.id {
            let blocks = dragBlocks()
            if let home = blocks.first(where: { $0.tab.group?.id == id }),
               point.x < home.frame.minX || point.x > home.frame.maxX {
                let next = blocks.first { point.x < $0.frame.midX }
                if let target = next ?? blocks.last {
                    controller?.detachTab(draggedItem.tab, past: target.tab, after: next == nil)
                    layoutSubtreeIfNeeded()
                }
            }
        }
        let offset = draggedItem.visualOffset
        self.draggedItem = nil
        BrowserMotion.slide(draggedItem, from: offset)
        if let active = items.values.first(where: \.isActive) {
            addSubview(active, positioned: .above, relativeTo: nil)
        }
    }

    private func dragBlocks() -> [(tab: Tab, frame: NSRect)] {
        var blocks: [(tab: Tab, frame: NSRect)] = []
        for unit in controller?.tabGroups ?? [] {
            guard let tab = unit.first, let item = items[ObjectIdentifier(tab)],
                  !item.isHidden, !item.groupPinned else { continue }
            let body = item.frame.insetBy(dx: Chrome.flare, dy: 0)
            if let id = tab.group?.id, let last = blocks.indices.last, blocks[last].tab.group?.id == id {
                blocks[last].frame = blocks[last].frame.union(body)
            } else {
                let frame = tab.group.flatMap { groupHeaders[$0.id] }.map { $0.frame.union(body) } ?? body
                blocks.append((tab, frame))
            }
        }
        return blocks
    }

    func dragGroup(_ id: UUID, to x: CGFloat) {
        let blocks = dragBlocks()
        guard let index = blocks.firstIndex(where: { $0.tab.group?.id == id }) else { return }
        if let target = blocks.prefix(index).first(where: { x < $0.frame.midX }) {
            controller?.moveTabGroup(id, past: target.tab, after: false)
        } else if let target = blocks.dropFirst(index + 1).last(where: { x > $0.frame.midX }) {
            controller?.moveTabGroup(id, past: target.tab, after: true)
        }
        layoutSubtreeIfNeeded()
    }

    func renameGroup(_ id: UUID) {
        guard let controller, let group = controller.namedTabGroups.first(where: { $0.id == id }) else { return }
        askGroupName(title: "Rename Tab Group", value: group.name) { [weak controller] name in
            if name != group.name { controller?.renameTabGroup(group, to: name) }
        }
    }

    func askGroupName(title: String, value: String, onSave: @escaping (String) -> Void) {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = value
        field.placeholderString = "Group name"
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { onSave(name) }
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

        privateMark.isHidden = !controller.isPrivateWindow
        if controller.isPrivateWindow {
            let side = Self.privateMarkSize
            privateMark.frame = NSRect(x: windowControlsEnd + 2, y: top + TabItemView.contentMid(h) - side / 2,
                                       width: side, height: side)
        }

        // The new tab button sits at the right edge, or (a setting) right after the last tab, in which case
        // downloads takes the edge slot.
        let plus: CGFloat = 28
        let afterTabs = Prefs.newTabButtonAfterTabs
        // Same right margin as the toolbar's and the Chat panel's last button (card inset + the toolbar's
        // edge), and the toolbar's 4pt spacing, so the strip's buttons line up with the icons below them.
        let edgeSlot = NSRect(x: bounds.width - Chrome.inset - NavBarView.edge - plus, y: top + TabItemView.contentMid(h) - 14,
                              width: plus, height: 28)
        if afterTabs {
            downloads.frame = edgeSlot
        } else {
            newTabButton.frame = edgeSlot
            downloads.frame = edgeSlot.offsetBy(dx: -(plus + 4), dy: 0)
        }
        if !spaceButton.isHidden {
            let w = min(140, ceil(spaceButton.intrinsicContentSize.width))
            spaceButton.frame = NSRect(x: downloads.frame.minX - 6 - w, y: downloads.frame.minY, width: w, height: 28)
        }
        // After the tabs, the button needs its room in the row too.
        let available = trailingControlsMinX - 8 - x - (afterTabs ? plus + gap : 0)
        // When even icon-sized tabs don't fit, the ones that don't are hidden (they stay in the chevron's
        // menu); the active tab always keeps a slot.
        let minWidth: CGFloat = 44
        let minSplitWidth: CGFloat = 120
        let headingWidth: CGFloat = 88
        let active = regular.first(where: \.isActive)
        func minimumWidth(_ tab: TabItemView) -> CGFloat { tab.splitTabs == nil ? minWidth : minSplitWidth }
        var spaceLeft = available - (active.map { minimumWidth($0) + gap } ?? 0)
        var shownGroups: Set<UUID> = []
        if let id = active?.tab.group?.id {
            shownGroups.insert(id)
            spaceLeft -= headingWidth
        }
        let shown = regular.filter { tab in
            if tab === active { return true }
            let id = tab.tab.group?.id
            let heading = id.map { !shownGroups.contains($0) } ?? false
            let cost = minimumWidth(tab) + gap + (heading ? headingWidth : 0)
            guard cost <= spaceLeft + gap || (active == nil && spaceLeft == available) else { return false }
            spaceLeft -= cost
            if let id { shownGroups.insert(id) }
            return true
        }
        // Keep the active tab usable even when the pinned tabs and toolbar take up most of the strip.
        if shown.count == 1, let first = shown.first, minimumWidth(first) + headingWidth > available {
            shownGroups.removeAll()
        }
        for tab in regular { tab.isHidden = !shown.contains { $0 === tab } }
        let count = CGFloat(max(shown.count, 1))
        let usable = available - gap * (count - 1) - headingWidth * CGFloat(shownGroups.count)
        let splitCount = CGFloat(shown.filter { $0.splitTabs != nil }.count)
        let splitWidth = max(minSplitWidth, min(190, usable / count))
        let standardWidth = max(minWidth, min(190, (usable - splitCount * splitWidth) / max(1, count - splitCount)))
        isCrowded = shown.count < regular.count || (standardWidth < 76 && CGFloat(regular.count) > splitCount)
        for (id, header) in groupHeaders where !shownGroups.contains(id) {
            header.removeFromSuperview()
            groupHeaders[id] = nil
        }
        let names = Dictionary(uniqueKeysWithValues: controller.namedTabGroups.map { ($0.id, $0.name) })
        groupBackgrounds = []
        for tab in shown {
            if let group = tab.tab.group, shownGroups.remove(group.id) != nil {
                let header = groupHeaders[group.id] ?? {
                    let header = TabGroupHeaderView(id: group.id, strip: self)
                    groupHeaders[group.id] = header
                    addSubview(header, positioned: .below, relativeTo: nil)
                    return header
                }()
                header.name = names[group.id] ?? group.name
                let previous = header.frame
                let frame = NSRect(x: x, y: top + TabItemView.pillTop, width: headingWidth,
                                   height: h - TabItemView.pillTop - TabItemView.pillBottomInset)
                if previous != frame {
                    let offset = header.layer?.presentation()?.transform.m41 ?? 0
                    header.frame = frame
                    if animateLayout, !previous.isEmpty {
                        BrowserMotion.slide(header, from: previous.midX + offset - frame.midX)
                    }
                }
                groupBackgrounds.append((NSRect(x: x, y: top + TabItemView.pillTop, width: 0,
                                                height: h - TabItemView.pillTop - TabItemView.pillBottomInset), group.color))
                x += headingWidth
            }
            let width = tab.splitTabs == nil ? standardWidth : splitWidth
            place(tab, at: NSRect(x: x - f, y: top, width: width + 2 * f, height: h))
            if let id = tab.tab.group?.id, groupHeaders[id] != nil, let index = groupBackgrounds.indices.last {
                groupBackgrounds[index].frame.size.width = x + width - groupBackgrounds[index].frame.minX
            }
            x += width + gap
        }
        if afterTabs {
            newTabButton.frame = NSRect(x: min(x, trailingControlsMinX - 8 - plus), y: edgeSlot.minY,
                                        width: plus, height: 28)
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

private final class TabGroupHeaderView: NSView {
    private let id: UUID
    private weak var strip: TabStripView?
    private let label = NSTextField(labelWithString: "")
    private var startX: CGFloat?
    private var dragging = false

    var name: String {
        get { label.stringValue }
        set {
            guard newValue != name else { return }
            label.stringValue = newValue
            toolTip = "\(newValue)\nDrag to move · Double-click to rename"
            setAccessibilityLabel(newValue)
        }
    }

    init(id: UUID, strip: TabStripView) {
        self.id = id
        self.strip = strip
        super.init(frame: .zero)
        wantsLayer = true
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        label.textColor = .labelColor
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityHelp("Rename tab group")
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }

    override func layout() {
        super.layout()
        label.frame = NSRect(x: 8, y: (bounds.height - 14) / 2, width: bounds.width - 16, height: 14)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func mouseDown(with event: NSEvent) {
        startX = event.locationInWindow.x
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let strip, let startX, dragging || abs(event.locationInWindow.x - startX) >= 5 else { return }
        NSCursor.closedHand.set()
        dragging = true
        strip.dragGroup(id, to: strip.convert(event.locationInWindow, from: nil).x)
    }

    override func mouseUp(with event: NSEvent) {
        if dragging {
            NSCursor.openHand.set()
            if strip?.controller?.isPrivateWindow == false { AppDelegate.shared.saveSession() }
        } else if event.clickCount == 2 {
            strip?.renameGroup(id)
        }
        dragging = false
        startX = nil
    }

    override func accessibilityPerformPress() -> Bool {
        strip?.renameGroup(id)
        return true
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
    /// Shows when the tab plays sound (or is muted); click to mute or unmute.
    private let audioButton = HoverButton()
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
    var groupColor: NSColor? { didSet { needsDisplay = true } }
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
        audioButton.cornerRadius = 5
        audioButton.target = self
        audioButton.action = #selector(toggleMute)
        audioButton.isHidden = true
        addSubview(audioButton)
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
            toolTip = tab.isAsleep ? "\(tab.title)\nSleeping (reloads when you open it)" : tab.title
        }
        let audible = splitTabs == nil && (tab.isPlayingAudio || tab.isMuted)
        audioButton.isHidden = !audible
        if audible {
            let label = tab.isMuted ? "Unmute tab" : "Mute tab"
            audioButton.image = (tab.isMuted ? HugeIcon.volumeOff : .volume).image(size: 13, stroke: 1.8, label: label)
            audioButton.toolTip = label
            audioButton.setAccessibilityLabel(label)
        }
        // Sleeping tabs read as resting: a dimmer icon and title.
        icon.alphaValue = tab.isAsleep && !isActive ? 0.5 : 1
        label.alphaValue = tab.isAsleep && !isActive ? 0.65 : 1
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
            for button in [closeButton, leftPaneClose, rightPaneClose, audioButton] {
                button.contentTintColor = text.withAlphaComponent(0.85)
                button.hoverColor = text.withAlphaComponent(0.12)
            }
            // Dark favicons vanish on the dark frame: give them a light plate (like Safari's favorites).
            let background = isActive ? activeColor : Chrome.frame
            // Peek (not Legacy): every favicon gets its own small treatment instead (tile, recolor, disc or fit).
            if !Edition.isLegacy, splitTabs == nil, !tab.isBlank, let favicon = tab.favicon {
                icon.image = FaviconStyle.tab(favicon, background: background.opaque(over: Chrome.frame), text: text)
            }
            let needsPlate = Edition.isLegacy && splitTabs == nil && !tab.isBlank && tab.favicon.map {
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
        if let groupColor {
            let mark = NSRect(x: body.minX + 9, y: pillRect.maxY - 3, width: body.width - 18, height: 2)
            groupColor.withAlphaComponent(isActive ? 0.85 : 0.55).setFill()
            NSBezierPath(roundedRect: mark, xRadius: 1, yRadius: 1).fill()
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
        var right = closeButton.isHidden ? b.maxX - 10 : b.maxX - 28
        if !audioButton.isHidden {
            if compact {
                // No room beside the icon: the speaker takes the icon's place.
                audioButton.frame = NSRect(x: b.midX - 9, y: mid - 9, width: 18, height: 18)
                icon.isHidden = true
            } else {
                audioButton.frame = NSRect(x: right - 18, y: mid - 9, width: 18, height: 18)
                right -= 20
            }
        }
        label.isHidden = compact
        label.frame = NSRect(x: b.minX + 32, y: mid - 8, width: max(0, right - b.minX - 32), height: 16)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // The flares belong to the neighbours.
        let translated = NSPoint(x: point.x - visualOffset, y: point.y)
        let local = convert(translated, from: superview)
        guard !isClosing, body.contains(local), let hit = super.hitTest(translated) else { return nil }
        return [closeButton, leftPaneClose, rightPaneClose, audioButton].contains { $0 === hit } ? hit : self
    }

    func containsBody(at point: NSPoint) -> Bool {
        body.contains(convert(NSPoint(x: point.x - visualOffset, y: point.y), from: superview))
    }

    func acceptsTabPress(at point: NSPoint) -> Bool {
        let local = convert(NSPoint(x: point.x - visualOffset, y: point.y), from: superview)
        return body.contains(local) && ![closeButton, leftPaneClose, rightPaneClose, audioButton].contains {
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

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        if splitTabs == nil, let bytes = tab.memoryFootprint {
            let mb = Double(bytes) / 1_048_576
            toolTip = "\(tab.title)\nMemory: \(mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : String(format: "%.0f MB", mb))"
        }
    }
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
        guard isDragging || abs(point.x - start.x) >= 5 || point.y - start.y > 24 else { return }
        isDragging = true
        // Pulled down onto the page: offer to open it side by side.
        let overPage = point.y > strip.bounds.maxY + 30 && splitTabs == nil && !groupPinned
            && strip.controller?.activeTab !== tab
        if overPage != isOverPage {
            isOverPage = overPage
            strip.controller?.setDropHint(overPage)
        }
        strip.drag(tab, centerX: point.x + grabOffset)
    }

    private var isOverPage = false

    override func mouseUp(with event: NSEvent) {
        defer { mouseDownPoint = nil; isDragging = false }
        guard mouseDownPoint != nil else { return }
        if isDragging {
            strip?.endDrag(at: strip?.convert(event.locationInWindow, from: nil))
            if isOverPage {
                isOverPage = false
                strip?.controller?.setDropHint(false)
                strip?.controller?.dropTabToSplit(tab)
            }
            if strip?.controller?.isPrivateWindow == false { AppDelegate.shared.saveSession() }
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
            if !groupPinned {
                let groups = NSMenu()
                groups.addItem(withTitle: "New Group…", action: #selector(createGroup), keyEquivalent: "").target = self
                let destinations = controller.namedTabGroups.filter { $0.id != tab.group?.id }
                if !destinations.isEmpty { groups.addItem(.separator()) }
                for destination in destinations {
                    let item = groups.addItem(withTitle: destination.name, action: #selector(moveToGroup(_:)), keyEquivalent: "")
                    item.target = self
                    item.representedObject = destination
                }
                let item = NSMenuItem(title: "Move Tab to Group", action: nil, keyEquivalent: "")
                item.submenu = groups
                m.addItem(item)
                if let group = tab.group.map(controller.displayGroup) {
                    m.addItem(withTitle: "Rename “\(group.name)”…", action: #selector(renameGroup), keyEquivalent: "").target = self
                    if group.automaticallyNamed != true {
                        m.addItem(withTitle: "Use Suggested Name", action: #selector(useSuggestedName), keyEquivalent: "").target = self
                    }
                    m.addItem(withTitle: "Remove Tab from Group", action: #selector(removeFromGroup), keyEquivalent: "").target = self
                    m.addItem(withTitle: "Ungroup All Tabs in “\(group.name)”", action: #selector(dissolveGroup), keyEquivalent: "").target = self
                }
                m.addItem(.separator())
            }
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
        m.addItem(withTitle: "Close Tabs to the Right", action: #selector(closeRight), keyEquivalent: "").target = self
        m.addItem(withTitle: "Close Other Unpinned Tabs", action: #selector(closeOthers), keyEquivalent: "").target = self
        if tab.isPlayingAudio || tab.isMuted {
            m.insertItem(withTitle: tab.isMuted ? "Unmute Tab" : "Mute Tab", action: #selector(toggleMute), keyEquivalent: "", at: 0).target = self
        }
        if !tab.isAsleep, tab.canSleep {
            m.insertItem(withTitle: "Put Tab to Sleep", action: #selector(sleepTab), keyEquivalent: "", at: 0).target = self
        }
        return m
    }

    @objc private func pin() { strip?.controller?.togglePinTabGroup(containing: tab) }
    @objc private func createGroup() {
        guard let strip, let controller = strip.controller else { return }
        let members = [tab] + (controller.splitPartner(of: tab).map { [$0] } ?? [])
        let suggestion = TabGroup.suggestedName(for: members)
        strip.askGroupName(title: "New Tab Group", value: suggestion) { [weak controller, tab] name in
            controller?.setTabGroup(TabGroup(name: name, automaticallyNamed: name == suggestion), for: tab)
        }
    }

    @objc private func moveToGroup(_ item: NSMenuItem) {
        guard let group = item.representedObject as? TabGroup else { return }
        strip?.controller?.setTabGroup(group, for: tab)
    }

    @objc private func renameGroup() {
        if let id = tab.group?.id { strip?.renameGroup(id) }
    }

    @objc private func useSuggestedName() {
        if let group = tab.group { strip?.controller?.renameTabGroup(group, to: nil) }
    }

    @objc private func removeFromGroup() { strip?.controller?.setTabGroup(nil, for: tab) }

    @objc private func dissolveGroup() {
        guard let group = tab.group, let controller = strip?.controller else { return }
        for member in controller.tabs where member.group?.id == group.id { member.group = nil }
        strip?.reload()
    }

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
    @objc private func closeRight() { strip?.controller?.closeTabs(rightOf: tab) }
    @objc private func toggleMute() {
        tab.toggleMute()
        refresh()
    }
    @objc private func sleepTab() { tab.sleep() }
}
