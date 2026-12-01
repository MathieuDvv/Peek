import AppKit

/// ⌘K: one box for everything. It searches commands (menu actions, Spaces), open tabs in every window,
/// bookmarks, history and the web, and can ask Chat. Shown over the browser window; ↑↓ pick, ↩ runs,
/// Escape (or clicking elsewhere) closes it.
final class CommandBar: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private weak var controller: BrowserWindowController?
    private let panel: KeyPanel
    /// The surface: Peek's page color, with the container's continuous corners.
    private let card = NSView()
    /// The query field sits in a capsule, like Quick Peek and the new tab page's box.
    private let capsule = NSView()
    private let mark = NSImageView()
    private let field = NSTextField()
    private let go = MetallicButton()
    private let list = NSStackView()
    private let footer = NSTextField(labelWithString: "")
    private var rows: [SuggestionRow] = []
    private var selected = 0
    private var engine: [String] = []
    private var task: Task<Void, Never>?
    private static let width: CGFloat = 640
    private static let capsuleHeight: CGFloat = 48
    private static let rowHeight: CGFloat = 36
    private static let footerHeight: CGFloat = 30

    struct Command {
        let title: String
        let icon: HugeIcon
        let shortcut: String?
        let run: () -> Void
    }

    init(controller: BrowserWindowController) {
        self.controller = controller
        panel = KeyPanel(contentRect: .zero, styleMask: [.borderless], backing: .buffered, defer: true)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.animationBehavior = .none

        card.wantsLayer = true
        card.layer?.cornerRadius = Chrome.containerRadius + 4
        card.layer?.cornerCurve = .continuous
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 0.5

        capsule.wantsLayer = true
        capsule.layer?.cornerRadius = Self.capsuleHeight / 2
        capsule.layer?.cornerCurve = .continuous

        mark.image = .newTabMark
        mark.imageScaling = .scaleProportionallyUpOrDown
        mark.setAccessibilityElement(false)

        field.font = .systemFont(ofSize: 18)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = Self.placeholder
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setAccessibilityLabel("Command bar")

        go.icon = HugeIcon.arrowUp.image(size: 15, stroke: 2, label: "Run")
        go.target = self
        go.action = #selector(runSelected)
        go.toolTip = "Run (↩)"
        go.setAccessibilityLabel("Run")
        go.isHidden = true

        list.orientation = .vertical
        list.spacing = 0
        list.alignment = .leading
        list.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 4, right: 8)
        list.setAccessibilityRole(.list)

        footer.font = .systemFont(ofSize: 11)
        footer.attributedStringValue = Self.hints()

        for v in [mark, field, go] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            capsule.addSubview(v)
        }
        for v in [capsule, list, footer] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(v)
        }
        NSLayoutConstraint.activate([
            capsule.topAnchor.constraint(equalTo: card.topAnchor, constant: 8),
            capsule.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            capsule.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
            capsule.heightAnchor.constraint(equalToConstant: Self.capsuleHeight),
            mark.leadingAnchor.constraint(equalTo: capsule.leadingAnchor, constant: 16),
            mark.centerYAnchor.constraint(equalTo: capsule.centerYAnchor),
            mark.widthAnchor.constraint(equalToConstant: 18),
            mark.heightAnchor.constraint(equalToConstant: 18),
            field.leadingAnchor.constraint(equalTo: mark.trailingAnchor, constant: 12),
            field.trailingAnchor.constraint(equalTo: go.leadingAnchor, constant: -10),
            field.centerYAnchor.constraint(equalTo: capsule.centerYAnchor),
            go.trailingAnchor.constraint(equalTo: capsule.trailingAnchor, constant: -8),
            go.centerYAnchor.constraint(equalTo: capsule.centerYAnchor),
            go.widthAnchor.constraint(equalToConstant: 32),
            go.heightAnchor.constraint(equalToConstant: 32),
            list.topAnchor.constraint(equalTo: capsule.bottomAnchor),
            list.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            footer.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            footer.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            footer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -9),
        ])
        panel.contentView = card
    }

    /// "↑↓ Select   ↩ Run   esc Close", keys in the label color and words in gray.
    private static func hints() -> NSAttributedString {
        let s = NSMutableAttributedString()
        for (i, (key, word)) in [("↑↓", "Select"), ("↩", "Run"), ("esc", "Close")].enumerated() {
            if i > 0 { s.append(NSAttributedString(string: "     ")) }
            s.append(NSAttributedString(string: key, attributes: [.foregroundColor: NSColor.secondaryLabelColor,
                                                                  .font: NSFont.systemFont(ofSize: 11, weight: .semibold)]))
            s.append(NSAttributedString(string: " " + word, attributes: [.foregroundColor: NSColor.tertiaryLabelColor,
                                                                         .font: NSFont.systemFont(ofSize: 11)]))
        }
        return s
    }

    var isVisible: Bool { panel.isVisible }
    private static let placeholder = "Search tabs, history, commands, or ask…"

    /// Set while the bar stands in for a hidden address bar: what's entered replaces the current page.
    private var editsCurrentTab = false

    /// ⌘L with the address bar hidden: the bar opens on the page's address, selected, and loads what's
    /// entered in the current tab instead of a new one.
    func show(editing url: URL?) {
        show()
        editsCurrentTab = true
        field.placeholderString = "Search or enter address"
        guard let url else { return }
        field.stringValue = url.absoluteString
        field.currentEditor()?.selectAll(nil)
        rebuild(animated: false)
    }

    func show() {
        guard let parent = controller?.window else { return }
        editsCurrentTab = false
        field.placeholderString = Self.placeholder
        panel.appearance = parent.effectiveAppearance
        card.effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = Chrome.page.cgColor
            card.layer?.borderColor = NSColor.separatorColor.cgColor
            capsule.layer?.backgroundColor = Chrome.card.cgColor
            mark.contentTintColor = .secondaryLabelColor
            field.textColor = .labelColor
        }
        let appearing = !panel.isVisible
        field.stringValue = ""
        engine = []
        rebuild(animated: false)
        if appearing { parent.addChildWindow(panel, ordered: .above) }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
        if appearing, let layer = card.layer, BrowserMotion.enabled(for: card) {
            // Drops in a few points and settles, like the Quick Peek bar.
            BrowserMotion.animate(layer, keyPath: "opacity", from: 0, to: 1, duration: 0.16)
            BrowserMotion.animate(layer, keyPath: "transform.translation.y", from: 8, to: 0, duration: 0.26)
        }
    }

    func hide() {
        task?.cancel()
        guard panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) { hide() }

    // MARK: Rows

    private var query: String { field.stringValue.trimmingCharacters(in: .whitespaces) }

    private func rebuild(animated: Bool = true) {
        guard let controller else { return }
        let q = query
        var specs: [SuggestionRow.Spec] = []
        let commands = Self.commands(for: controller)
        if q.isEmpty {
            // Nothing typed: the open tabs, most recent first, then a few handy commands.
            let tabs = AppDelegate.shared.tabsForSuggestions(from: controller.activeTab)
                .filter { $0 !== controller.activeTab && ($0.isWebPage || $0.isAsleep) }
                .sorted { $0.lastActive > $1.lastActive }
            for tab in tabs.prefix(5) {
                guard let url = tab.url else { continue }
                specs.append(.page(id: "t:\(ObjectIdentifier(tab).hashValue)", url: url, title: tab.title,
                                   address: Suggestions.trimmed(url), detail: "Switch to Tab", typed: "",
                                   action: .switchTo(tab)))
            }
            for (i, c) in commands.prefix(4).enumerated() { specs.append(Self.spec(c, index: i)) }
        } else {
            let lower = q.lowercased()
            let matching = commands.enumerated().filter { _, c in
                c.title.lowercased().split(separator: " ").contains { $0.hasPrefix(lower) } || c.title.lowercased().hasPrefix(lower)
            }
            specs = matching.prefix(3).map { Self.spec($0.element, index: $0.offset) }
            specs += Suggestions.rows(typed: q, completion: nil, engine: engine, current: controller.activeTab,
                                      limit: 9 - specs.count)
        }
        var old = Dictionary(rows.map { ($0.identity, $0) }, uniquingKeysWith: { a, _ in a })
        var next: [SuggestionRow] = []
        for spec in specs {
            let row = old.removeValue(forKey: spec.id) ?? SuggestionRow(identity: spec.id)
            row.apply(spec)
            next.append(row)
        }
        old.values.forEach { $0.removeFromSuperview() }
        for (i, row) in next.enumerated() {
            row.onHover = { [weak self] in self?.select(i) }
            row.onClick = { [weak self] in self?.run(i) }
            if row.superview !== list {
                list.insertArrangedSubview(row, at: i)
                row.widthAnchor.constraint(equalTo: list.widthAnchor, constant: -16).isActive = true
                if animated { BrowserMotion.fadeIn(row, offset: -3) }
            } else if list.arrangedSubviews.firstIndex(of: row) != i {
                list.removeArrangedSubview(row)
                list.insertArrangedSubview(row, at: i)
            }
        }
        rows = next
        list.isHidden = rows.isEmpty
        BrowserMotion.setHidden(query.isEmpty, go, pop: true)
        select(0)
        position(animated: animated)
    }

    private static func spec(_ c: Command, index: Int) -> SuggestionRow.Spec {
        let text = NSAttributedString(string: c.title, attributes: [.font: NSFont.systemFont(ofSize: 14.5)])
        return SuggestionRow.Spec(id: "c:" + c.title, icon: c.icon, text: text, shortcut: c.shortcut,
                                  action: .command(index), label: c.title)
    }

    private func select(_ i: Int) {
        selected = rows.isEmpty ? 0 : max(0, min(i, rows.count - 1))
        for (j, row) in rows.enumerated() { row.isSelected = j == selected }
        if rows.indices.contains(selected) {
            go.toolTip = "\(rows[selected].verb) (↩)"
            go.setAccessibilityLabel(rows[selected].verb)
        }
    }

    @objc private func runSelected() { run(selected) }

    /// Keeps the top edge fixed; the height follows the rows, easing when the panel is already up so
    /// results arriving while typing don't make it jump.
    private func position(animated: Bool) {
        guard let parent = controller?.window else { return }
        let height = 8 + Self.capsuleHeight + (rows.isEmpty ? 6 : CGFloat(rows.count) * Self.rowHeight + 10) + Self.footerHeight
        let frame = parent.frame
        let width = min(Self.width, frame.width - 40)
        let target = NSRect(x: frame.midX - width / 2, y: frame.maxY - 110 - height, width: width, height: height)
        guard animated, panel.isVisible, panel.frame != target, BrowserMotion.enabled(for: card) else {
            panel.setFrame(target, display: true)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = BrowserMotion.timing
            panel.animator().setFrame(target, display: true)
        }
    }

    // MARK: Typing

    func controlTextDidChange(_ obj: Notification) {
        let q = query
        engine = engine.filter { $0.lowercased().hasPrefix(q.lowercased()) }
        rebuild()
        task?.cancel()
        guard !q.isEmpty, Suggestions.looksLikeAddress(q) == nil else { return }
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            let list = await Suggestions.fetchEngineSuggestions(q)
            guard !Task.isCancelled, let self, self.query == q else { return }
            let keep = self.selected
            self.engine = list
            self.rebuild()
            self.select(keep)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): select(selected + 1); return true
        case #selector(NSResponder.moveUp(_:)): select(selected - 1); return true
        case #selector(NSResponder.insertNewline(_:)): run(selected); return true
        case #selector(NSResponder.cancelOperation(_:)): hide(); return true
        default: return false
        }
    }

    private func run(_ i: Int) {
        guard rows.indices.contains(i), let controller else { return }
        let action = rows[i].action
        let replacesPage = editsCurrentTab
        hide()
        // Pages open in the current tab when it's a new tab page (or its address is being edited),
        // otherwise in a new tab.
        func target() -> Tab {
            controller.activeTab.flatMap { $0.isBlank || replacesPage ? $0 : nil } ?? controller.openTab(url: nil)
        }
        switch action {
        case .open(let url): controller.load(url, in: target())
        case .search(let q): if let url = WebSearch(q).url { controller.load(url, in: target()) }
        case .chat(let q): controller.answer(q, about: nil, in: target())
        case .switchTo(let tab):
            tab.window?.select(tab)
            tab.window?.showWindow(nil)
        case .command(let index):
            let commands = Self.commands(for: controller)
            if commands.indices.contains(index) { commands[index].run() }
        }
    }

    // MARK: Commands

    static func commands(for controller: BrowserWindowController) -> [Command] {
        let app = AppDelegate.shared
        func send(_ selector: Selector) -> () -> Void { { NSApp.sendAction(selector, to: app, from: nil) } }
        var list: [Command] = [
            Command(title: "New Tab", icon: .add, shortcut: "⌘T", run: send(#selector(AppDelegate.newTab(_:)))),
            Command(title: "New Private Window", icon: .incognito, shortcut: "⇧⌘N", run: send(#selector(AppDelegate.newPrivateWindow(_:)))),
            Command(title: "Show History", icon: .clock, shortcut: "⌘Y", run: send(#selector(AppDelegate.showHistory(_:)))),
            Command(title: "Find on Page", icon: .search, shortcut: "⌘F", run: send(#selector(AppDelegate.find(_:)))),
            Command(title: "Show Reader", icon: .reader, shortcut: "⌥⌘R", run: send(#selector(AppDelegate.toggleReader(_:)))),
            Command(title: "Ask Chat About This Page", icon: .chat, shortcut: "⇧⌘E", run: send(#selector(AppDelegate.askPage(_:)))),
            Command(title: "Split with New Tab", icon: .split, shortcut: "⌥⌘S", run: send(#selector(AppDelegate.splitTab(_:)))),
            Command(title: "Exit Split View", icon: .split, shortcut: "⇧⌥⌘S", run: send(#selector(AppDelegate.unsplitTab(_:)))),
            Command(title: "Pin Tab", icon: .add, shortcut: "⌘D", run: send(#selector(AppDelegate.togglePin(_:)))),
            Command(title: controller.isFocusMode ? "Exit Focus Mode" : "Focus Mode (Hide Tab and Address Bars)", icon: .square,
                    shortcut: "⌘\\", run: send(#selector(AppDelegate.toggleFocusMode(_:)))),
            Command(title: controller.isTabStripHidden ? "Show Tab Bar" : "Hide Tab Bar", icon: .tab, shortcut: "⌥⌘T",
                    run: send(#selector(AppDelegate.toggleTabStrip(_:)))),
            Command(title: controller.isAddressBarHidden ? "Show Address Bar" : "Hide Address Bar", icon: .link, shortcut: "⌥⌘L",
                    run: send(#selector(AppDelegate.toggleAddressBar(_:)))),
            Command(title: controller.isChatFloating ? "Dock Chat Beside the Page" : "Float Chat Over the Page", icon: .chat,
                    shortcut: "⌥⌘E", run: send(#selector(AppDelegate.toggleChatFloating(_:)))),
            Command(title: "Follow a Link with the Keyboard", icon: .link, shortcut: "⌘J",
                    run: send(#selector(AppDelegate.linkHints(_:)))),
            Command(title: "Open a Link in a Background Tab", icon: .link, shortcut: "⇧⌘J",
                    run: send(#selector(AppDelegate.linkHintsInBackground(_:)))),
            Command(title: Prefs.aiEnabled ? "Move Focus (Address, Page, Chat)" : "Move Focus (Address, Page)", icon: .arrowUpRight, shortcut: "F6",
                    run: send(#selector(AppDelegate.cycleFocus(_:)))),
            Command(title: controller.isInspectOpen ? "Hide Inspect" : "Inspect This Page (Console, Elements, Network)", icon: .inspect, shortcut: "⌥⌘I",
                    run: send(#selector(AppDelegate.toggleInspect(_:)))),
            Command(title: controller.isDeviceModeOn ? "Leave Device Mode" : "Device Mode (Test on Phone and Tablet Sizes)", icon: .phone, shortcut: "⇧⌥⌘M",
                    run: send(#selector(AppDelegate.toggleDeviceMode(_:)))),
            Command(title: "Select an Element to Inspect", icon: .inspect, shortcut: "⇧⌘C", run: send(#selector(AppDelegate.pickElement(_:)))),
            Command(title: "Mute Tab", icon: .volumeOff, shortcut: "⇧⌘M", run: send(#selector(AppDelegate.toggleMute(_:)))),
            Command(title: "Close Tabs to the Right", icon: .close, shortcut: nil, run: send(#selector(AppDelegate.closeTabsToRight(_:)))),
            Command(title: "Clean Up Unpinned Tabs", icon: .close, shortcut: "⇧⌘K", run: send(#selector(AppDelegate.cleanUpTabs(_:)))),
            Command(title: "Reopen Closed Tab", icon: .reload, shortcut: "⇧⌘T", run: send(#selector(AppDelegate.reopenClosedTab(_:)))),
            Command(title: "Put Background Tabs to Sleep", icon: .stop, shortcut: nil, run: { [weak controller] in
                controller?.sleepIdleTabs(olderThan: 0)
            }),
            Command(title: "Print", icon: .download, shortcut: "⌘P", run: send(#selector(AppDelegate.printPage(_:)))),
            Command(title: "Export as PDF", icon: .download, shortcut: nil, run: send(#selector(AppDelegate.exportPDF(_:)))),
            Command(title: "Toggle Blocker for This Site", icon: .shieldOn, shortcut: "⇧⌘B", run: send(#selector(AppDelegate.toggleBlockerForSite(_:)))),
            Command(title: "Quick Peek", icon: .sparkles, shortcut: nil, run: { QuickPeek.shared.toggle() }),
            Command(title: "Settings", icon: .settings, shortcut: "⌘,", run: send(#selector(AppDelegate.showSettings(_:)))),
            Command(title: "New Space…", icon: .spaces, shortcut: nil, run: { [weak controller] in controller?.promptNewSpace() }),
        ]
        if !Prefs.aiEnabled {
            list.removeAll { $0.title.contains("Chat") }
        } else if Prefs.showAgents {
            list.append(Command(title: "Show Agents", icon: .agents, shortcut: nil, run: { [weak controller] in
                controller?.showAgents()
            }))
        }
        for (i, space) in Spaces.all.enumerated() where space.id != (controller.space ?? Spaces.all.first?.id) {
            list.append(Command(title: "Switch to Space “\(space.name)”", icon: .spaces, shortcut: i < 9 ? "⌃\(i + 1)" : nil,
                                run: { [weak controller] in controller?.switchSpace(to: space.id) }))
        }
        return list
    }
}

/// A borderless panel that can take the keyboard (for the command bar and Quick Peek).
final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
