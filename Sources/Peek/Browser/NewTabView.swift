import AppKit
import QuartzCore

extension NSImage {
    /// The grid sphere (white lines fading toward the bottom) as a template, so it takes any tint.
    static let peekMark: NSImage? = Bundle.main.url(forResource: "PeekMark", withExtension: "svg")
        .flatMap { NSImage(contentsOf: $0) }
        .map { image in
            image.isTemplate = true
            image.accessibilityDescription = "Peek"
            return image
        }

    /// The tab-size sphere: fewer, heavier lines that stay legible at 16pt.
    static let newTabMark: NSImage? = Bundle.main.url(forResource: "PeekGlyph", withExtension: "svg")
        .flatMap { NSImage(contentsOf: $0) }
        .map { image in
            image.size = NSSize(width: 16, height: 16)
            image.isTemplate = true
            image.accessibilityDescription = "New Tab"
            return image
        }
}

/// The new tab page: bookmarks along the top, the Peek sphere slowly turning, and a bare caret in the middle of a
/// vignetted page (black edges in dark mode, white in light). Typing searches, opens or asks Chat.
final class NewTabView: NSView {
    private weak var controller: BrowserWindowController?
    private weak var tab: Tab?
    let composer = OmniboxView()
    private let bookmarkBar = NSScrollView()
    private let phoneTabsButton = NSButton(image: HugeIcon.phone.image(size: 17), target: nil, action: nil)
    private lazy var bookmarksAtEdge = bookmarkBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12)
    private lazy var bookmarksBeforePhone = bookmarkBar.trailingAnchor.constraint(equalTo: phoneTabsButton.leadingAnchor, constant: -8)
    private let bookmarks = NSStackView()
    private let logo = GlobeView()
    private let vignette = VignetteView()
    /// Private windows only: says that nothing here is kept.
    private let privateNote = NSTextField(labelWithString: "")
    private var attached: [Tab] = []
    private let addChip = ChipView(title: "Add tabs", image: HugeIcon.add.image(size: 14))

    init(controller: BrowserWindowController, tab: Tab) {
        self.controller = controller
        self.tab = tab
        super.init(frame: .zero)
        wantsLayer = true
        bookmarks.orientation = .horizontal
        bookmarks.spacing = 4
        bookmarkBar.drawsBackground = false
        bookmarkBar.hasHorizontalScroller = true
        bookmarkBar.autohidesScrollers = true
        bookmarkBar.scrollerStyle = .overlay
        bookmarkBar.documentView = bookmarks
        bookmarkBar.setAccessibilityLabel("Bookmarks")
        composer.chips.addArrangedSubview(addChip)
        addChip.onClick = { [weak self] in self?.showTabMenu() }
        addChip.setAccessibilityLabel("Add an open tab to the question")
        composer.onAction = { [weak self] action in self?.run(action) }
        composer.hostTab = tab

        // Private windows: always the dark, pure black page, so a private window is obvious at a glance.
        let isPrivate = controller.isPrivateWindow
        if isPrivate {
            appearance = NSAppearance(named: .darkAqua)
            vignette.isPrivate = true
            let note = NSMutableAttributedString()
            let icon = NSTextAttachment()
            icon.image = HugeIcon.incognito.image(size: 14, stroke: 1.6)
            icon.bounds = NSRect(x: 0, y: -2.5, width: 14, height: 14)
            note.append(NSAttributedString(attachment: icon))
            note.append(NSAttributedString(string: "  Private window · history, cookies, and site data are forgotten when it closes"))
            note.addAttributes([.foregroundColor: NSColor.secondaryLabelColor, .font: NSFont.systemFont(ofSize: 12)],
                               range: NSRange(location: 0, length: note.length))
            privateNote.attributedStringValue = note
            privateNote.alignment = .center
            privateNote.lineBreakMode = .byTruncatingTail
        }
        privateNote.isHidden = !isPrivate
        phoneTabsButton.isBordered = false
        phoneTabsButton.target = self
        phoneTabsButton.action = #selector(showPhoneTabs)
        phoneTabsButton.toolTip = "Tabs on iPhone"
        phoneTabsButton.setAccessibilityLabel("Tabs on iPhone")
        for v in [vignette, bookmarkBar, logo, composer, privateNote, phoneTabsButton] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            vignette.topAnchor.constraint(equalTo: topAnchor), vignette.bottomAnchor.constraint(equalTo: bottomAnchor),
            vignette.leadingAnchor.constraint(equalTo: leadingAnchor), vignette.trailingAnchor.constraint(equalTo: trailingAnchor),
            bookmarkBar.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            bookmarkBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            bookmarkBar.heightAnchor.constraint(equalToConstant: 28),
            phoneTabsButton.centerYAnchor.constraint(equalTo: bookmarkBar.centerYAnchor),
            phoneTabsButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            phoneTabsButton.widthAnchor.constraint(equalToConstant: 28),
            phoneTabsButton.heightAnchor.constraint(equalToConstant: 28),
            composer.centerXAnchor.constraint(equalTo: centerXAnchor),
            // The field's middle sits at the page's middle.
            composer.topAnchor.constraint(equalTo: centerYAnchor, constant: -20),
            composer.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -16),
            composer.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.8).withPriority(.preferred),
            composer.widthAnchor.constraint(lessThanOrEqualToConstant: 680),
            logo.centerXAnchor.constraint(equalTo: centerXAnchor),
            // The SVG canvas has padding around the sphere.
            logo.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: 4),
            logo.widthAnchor.constraint(equalToConstant: Edition.isLegacy ? 150 : 190),
            logo.heightAnchor.constraint(equalTo: logo.widthAnchor),
            privateNote.centerXAnchor.constraint(equalTo: centerXAnchor),
            privateNote.topAnchor.constraint(equalTo: composer.bottomAnchor, constant: 18),
            privateNote.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -32),
        ])
        updateColors()
        refreshPhoneTabs()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshPhoneTabs),
                                               name: .peekSyncDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBookmarks),
                                               name: .bookmarksDidChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = (vignette.isPrivate ? NSColor.black : Chrome.page).cgColor
            vignette.needsDisplay = true
            phoneTabsButton.contentTintColor = .secondaryLabelColor
            logo.tint = NSColor.labelColor.withAlphaComponent(dark ? 0.9 : 0.85)
        }
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    /// Called each time the page is shown.
    func refresh() {
        // Attaching tabs is for asking about them: gone with AI off.
        addChip.isHidden = !Prefs.aiEnabled
        attached = []
        composer.clear()
        composer.chipsPinned = false
        addChip.update(title: "Add tabs", image: HugeIcon.add.image(size: 14))
        addChip.onRemove = nil
        refreshBookmarks()
        if BrowserMotion.enabled(for: self) { BrowserMotion.popIn(logo, from: 0.94, duration: 0.45) }
    }

    @objc private func refreshBookmarks() {
        bookmarks.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for entry in Bookmarks.entries {
            let b = BookmarkButton(entry: entry)
            b.onOpen = { [weak self] url in
                guard let self, let tab = self.tab else { return }
                self.controller?.load(url, in: tab)
            }
            bookmarks.addArrangedSubview(b)
        }
        if bookmarks.arrangedSubviews.isEmpty {
            let hint = NSTextField(labelWithString: "Bookmark a page with ⇧⌘D")
            hint.font = .systemFont(ofSize: 12)
            hint.textColor = .secondaryLabelColor
            bookmarks.addArrangedSubview(hint)
        }
        bookmarks.setFrameSize(NSSize(width: bookmarks.fittingSize.width, height: 28))
    }

    func focus() { composer.focus() }

    /// Clicking anywhere on the empty page keeps the caret in the field.
    override func mouseDown(with event: NSEvent) { composer.focus() }

    private func run(_ action: OmniboxView.Action) {
        guard let tab else { return }
        switch action {
        case .open(let url):
            controller?.load(url, in: tab)
        case .search(let q):
            if let url = WebSearch(q).url {
                controller?.load(url, in: tab)
            }
        case .chat(let q):
            controller?.answer(q, about: attached, in: tab)
        case .switchTo(let target):
            // The blank tab was only a way to get there: close it, like other browsers do.
            guard let owner = target.window else { return }
            owner.select(target)
            owner.showWindow(nil)
            if tab.isBlank { controller?.closeTab(tab) }
        case .command:
            break
        }
    }

    @objc private func refreshPhoneTabs() {
        let show = !Edition.isLegacy && controller?.isPrivateWindow == false && !PeekSync.shared.phoneTabs.isEmpty
        phoneTabsButton.isHidden = !show
        if show {
            bookmarksAtEdge.isActive = false
            bookmarksBeforePhone.isActive = true
        } else {
            bookmarksBeforePhone.isActive = false
            bookmarksAtEdge.isActive = true
        }
    }

    @objc private func showPhoneTabs() {
        let menu = NSMenu()
        for tab in PeekSync.shared.phoneTabs {
            let item = NSMenuItem(title: tab.title, action: #selector(openPhoneTab(_:)), keyEquivalent: "")
            item.image = HugeIcon.tab.image(size: 15)
            item.target = self
            item.representedObject = tab.url
            menu.addItem(item)
        }
        guard !menu.items.isEmpty else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: phoneTabsButton)
    }

    @objc private func openPhoneTab(_ item: NSMenuItem) {
        guard let tab, let url = item.representedObject as? URL else { return }
        controller?.load(url, in: tab)
    }

    private func showTabMenu() {
        guard let controller else { return }
        let menu = NSMenu()
        for tab in controller.tabs where tab.isWebPage {
            let item = NSMenuItem(title: tab.title, action: #selector(attach(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tab
            item.state = attached.contains(tab) ? .on : .off
            item.image = tab.favicon.map { img in
                let i = img.copy() as! NSImage
                i.size = NSSize(width: 16, height: 16)
                return i
            }
            menu.addItem(item)
        }
        if menu.items.isEmpty { menu.addItem(withTitle: "No open pages", action: nil, keyEquivalent: "") }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -4), in: addChip)
    }

    @objc private func attach(_ item: NSMenuItem) {
        guard let tab = item.representedObject as? Tab else { return }
        // Several tabs can be attached ("compare these"); picking one again removes it.
        if let i = attached.firstIndex(of: tab) { attached.remove(at: i) } else { attached.append(tab) }
        if attached.isEmpty { refresh(); return }
        let title = attached.count == 1 ? attached[0].title : "\(attached.count) tabs"
        addChip.update(title: title, image: attached.count == 1 ? (tab.favicon ?? HugeIcon.globe.image(size: 14)) : HugeIcon.tab.image(size: 14))
        addChip.onRemove = { [weak self] in self?.refresh() }
        composer.chipsPinned = true
        composer.field.setAccessibilityLabel("Ask about \(attached.map(\.title).joined(separator: ", "))")
        composer.focus()
    }
}

/// The new tab page's background. Dark: a soft charcoal middle sinking to true (OLED) black at the edges.
/// Light: a near-white middle warming to soft orange. The top fades fully into the edge color so the tab and
/// toolbar above flow into the page. Drawn in a view of its own, below the page's content.
final class VignetteView: NSView {
    override var isOpaque: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    /// A private window's page: flat black, no glow.
    var isPrivate = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        if isPrivate {
            NSColor.black.setFill()
            bounds.fill()
            return
        }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        // Light mode: a near-white middle warming to a soft orange at the edges (and in the tab above).
        let center = dark ? NSColor(white: 0.13, alpha: 1) : NSColor(srgbRed: 1, green: 0.985, blue: 0.97, alpha: 1)
        let edge = Chrome.newTabEdge.usingColorSpace(.sRGB) ?? .white
        edge.setFill()
        bounds.fill()
        // Centered a little above the middle, where the mark and caret are; reaching past the corners.
        let c = NSPoint(x: bounds.midX, y: bounds.height * 0.45)
        let radius = hypot(bounds.width * 0.62, bounds.height * 0.7)
        NSGradient(colorsAndLocations: (center, 0), (center, 0.35), (edge, 1))?
            .draw(fromCenter: c, radius: 0, toCenter: c, radius: radius, options: [.drawsAfterEndingLocation])
        let fade = min(140, bounds.height / 3)
        NSGradient(starting: edge, ending: edge.withAlphaComponent(0))?
            .draw(in: NSRect(x: 0, y: bounds.height - fade, width: bounds.width, height: fade), angle: -90)
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

}

/// A bookmark with a favicon and a truncated title.
final class BookmarkButton: NSView {
    var onOpen: ((URL) -> Void)?
    private let entry: Bookmarks.Entry

    init(entry: Bookmarks.Entry) {
        self.entry = entry
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.backgroundColor = NSColor.clear.cgColor
        let icon = NSImageView(image: HugeIcon.globe.image(size: 14))
        icon.contentTintColor = .secondaryLabelColor
        if let host = entry.url.host, let img = Tab.cachedFavicon(for: host) { icon.image = img }
        let label = NSTextField(labelWithString: entry.title)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: 26),
            icon.widthAnchor.constraint(equalToConstant: 14), icon.heightAnchor.constraint(equalToConstant: 14),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 130),
        ])
        toolTip = entry.url.absoluteString
        setAccessibilityElement(true)
        setAccessibilityRole(.link)
        setAccessibilityLabel(entry.title)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            BrowserMotion.setBackground(NSColor.labelColor.withAlphaComponent(0.06).cgColor, of: self, duration: 0.13)
        }
    }
    override func mouseExited(with event: NSEvent) {
        BrowserMotion.setBackground(NSColor.clear.cgColor, of: self, duration: 0.13)
    }
    override func mouseUp(with event: NSEvent) { onOpen?(entry.url) }
    override func accessibilityPerformPress() -> Bool { onOpen?(entry.url); return true }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        menu.addItem(withTitle: "Remove Bookmark", action: #selector(removeBookmark), keyEquivalent: "").target = self
        return menu
    }

    @objc private func removeBookmark() { Bookmarks.remove(entry.url) }
}

extension NSLayoutConstraint {
    func withPriority(_ p: NSLayoutConstraint.Priority) -> NSLayoutConstraint {
        priority = p
        return self
    }
}
