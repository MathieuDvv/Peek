import AppKit

extension NSImage {
    static let peekMark: NSImage? = Bundle.main.url(forResource: "PeekMark", withExtension: "svg")
        .flatMap { NSImage(contentsOf: $0) }

    static let newTabMark: NSImage? = {
        guard let mark = peekMark else { return nil }
        let icon = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { destination in
            let crop = NSRect(x: 196, y: 228, width: 632, height: 632)
            mark.draw(in: destination, from: crop, operation: .sourceOver, fraction: 1)
            return true
        }
        icon.isTemplate = true
        icon.accessibilityDescription = "Peek"
        return icon
    }()
}

/// The new tab page with bookmarks, the Peek mark, and the "Ask anything" box.
/// The box works like the address bar; questions, or picking Chat, open a full-tab answer page.
final class NewTabView: NSView {
    private weak var controller: BrowserWindowController?
    private weak var tab: Tab?
    let composer = OmniboxView()
    private let bookmarkBar = NSScrollView()
    private let bookmarks = NSStackView()
    private var attached: Tab?
    private let addChip = ChipView(title: "Add tabs", image: NSImage(systemSymbolName: "plus", accessibilityDescription: nil))
    private var placeholder: String { attached == nil ? "Search, enter an address, or ask anything…" : "Ask about this page…" }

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
        composer.chips.addArrangedSubview(addChip)
        addChip.onClick = { [weak self] in self?.showTabMenu() }
        composer.onAction = { [weak self] action in self?.run(action) }

        let logo = NSImageView()
        logo.image = .peekMark
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.setAccessibilityLabel("Peek")

        for v in [bookmarkBar, logo, composer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            bookmarkBar.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            bookmarkBar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            bookmarkBar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            bookmarkBar.heightAnchor.constraint(equalToConstant: 28),
            composer.centerXAnchor.constraint(equalTo: centerXAnchor),
            composer.topAnchor.constraint(equalTo: centerYAnchor, constant: -60),
            composer.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.8).withPriority(.preferred),
            composer.widthAnchor.constraint(lessThanOrEqualToConstant: 650),
            logo.centerXAnchor.constraint(equalTo: centerXAnchor),
            // The icon canvas has transparent padding around the mark.
            logo.bottomAnchor.constraint(equalTo: composer.topAnchor, constant: 7),
            logo.widthAnchor.constraint(equalToConstant: 128),
            logo.heightAnchor.constraint(equalTo: logo.widthAnchor),
        ])
        updateColors()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBookmarks),
                                               name: .bookmarksDidChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Chrome.page.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    /// Called each time the page is shown.
    func refresh() {
        attached = nil
        composer.clear()
        composer.field.placeholderString = placeholder
        addChip.update(title: "Add tabs", image: NSImage(systemSymbolName: "plus", accessibilityDescription: nil))
        addChip.onRemove = nil
        refreshBookmarks()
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
        }
    }

    private func showTabMenu() {
        guard let controller else { return }
        let menu = NSMenu()
        for tab in controller.tabs where tab.isWebPage {
            let item = NSMenuItem(title: tab.title, action: #selector(attach(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = tab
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
        attached = tab
        addChip.update(title: tab.title, image: tab.favicon ?? NSImage(systemSymbolName: "globe", accessibilityDescription: nil))
        addChip.onRemove = { [weak self] in self?.refresh() }
        composer.field.placeholderString = placeholder
        composer.focus()
    }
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
        let icon = NSImageView(image: NSImage(systemSymbolName: "globe", accessibilityDescription: nil)!)
        icon.contentTintColor = .secondaryLabelColor
        if let host = entry.url.host, let img = Tab.cachedFavicon(for: host) { icon.image = img }
        let label = NSTextField(labelWithString: entry.title)
        label.font = .systemFont(ofSize: 12)
        label.textColor = .labelColor.withAlphaComponent(0.8)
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
