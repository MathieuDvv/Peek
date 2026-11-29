import AppKit

/// ⌘K: one box for everything. It searches commands (menu actions, Spaces), open tabs in every window,
/// bookmarks, history and the web, and can ask Chat. Shown over the browser window; ↑↓ pick, ↩ runs,
/// Escape (or clicking elsewhere) closes it.
final class CommandBar: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    private weak var controller: BrowserWindowController?
    private let panel: KeyPanel
    private let card = NSVisualEffectView()
    private let tint = NSView()
    private let field = NSTextField()
    private let list = NSStackView()
    private var rows: [SuggestionRow] = []
    private var selected = 0
    private var engine: [String] = []
    private var task: Task<Void, Never>?
    private static let width: CGFloat = 640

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
        panel.animationBehavior = .utilityWindow

        card.material = .popover
        card.blendingMode = .behindWindow
        card.state = .active
        card.wantsLayer = true
        card.layer?.cornerRadius = 16
        card.layer?.cornerCurve = .continuous
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 0.5
        tint.wantsLayer = true

        field.font = .systemFont(ofSize: 20)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = "Search tabs, history, commands, or ask…"
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setAccessibilityLabel("Command bar")
        let glass = NSImageView(image: HugeIcon.search.image(size: 20, stroke: 1.7))
        glass.contentTintColor = .secondaryLabelColor
        let top = NSStackView(views: [glass, field])
        top.spacing = 12
        top.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 12, right: 18)
        let divider = NSBox()
        divider.boxType = .separator
        list.orientation = .vertical
        list.spacing = 2
        list.alignment = .leading
        list.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 8, right: 8)
        list.setAccessibilityRole(.list)
        let column = NSStackView(views: [top, divider, list])
        column.orientation = .vertical
        column.spacing = 0
        column.alignment = .leading
        for v in [tint, column] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(v)
        }
        NSLayoutConstraint.activate([
            tint.topAnchor.constraint(equalTo: card.topAnchor), tint.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            tint.leadingAnchor.constraint(equalTo: card.leadingAnchor), tint.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            column.topAnchor.constraint(equalTo: card.topAnchor),
            column.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            top.widthAnchor.constraint(equalTo: column.widthAnchor),
            divider.widthAnchor.constraint(equalTo: column.widthAnchor),
            list.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])
        panel.contentView = card
    }

    var isVisible: Bool { panel.isVisible }

    func show() {
        guard let parent = controller?.window else { return }
        panel.appearance = parent.effectiveAppearance
        card.effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.borderColor = NSColor.separatorColor.cgColor
            tint.layer?.backgroundColor = Chrome.card.withAlphaComponent(0.88).cgColor
        }
        field.stringValue = ""
        engine = []
        rebuild()
        if !panel.isVisible { parent.addChildWindow(panel, ordered: .above) }
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(field)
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

    private func rebuild() {
        guard let controller else { return }
        let q = query
        var specs: [SuggestionRow.Spec] = []
        let commands = Self.commands(for: controller)
        if q.isEmpty {
            // Nothing typed: the open tabs, most recent first, then a few handy commands.
            let tabs = AppDelegate.shared.windows.flatMap(\.tabs)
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
            } else if list.arrangedSubviews.firstIndex(of: row) != i {
                list.removeArrangedSubview(row)
                list.insertArrangedSubview(row, at: i)
            }
        }
        rows = next
        list.isHidden = rows.isEmpty
        select(0)
        position()
    }

    private static func spec(_ c: Command, index: Int) -> SuggestionRow.Spec {
        let text = NSAttributedString(string: c.title, attributes: [.font: NSFont.systemFont(ofSize: 14.5)])
        return SuggestionRow.Spec(id: "c:" + c.title, icon: c.icon, text: text, shortcut: c.shortcut,
                                  action: .command(index), label: c.title)
    }

    private func select(_ i: Int) {
        selected = rows.isEmpty ? 0 : max(0, min(i, rows.count - 1))
        for (j, row) in rows.enumerated() { row.isSelected = j == selected }
    }

    private func position() {
        guard let parent = controller?.window else { return }
        let height = 60 + (rows.isEmpty ? 0 : CGFloat(rows.count) * 38 + 14)
        let frame = parent.frame
        let width = min(Self.width, frame.width - 40)
        panel.setFrame(NSRect(x: frame.midX - width / 2, y: frame.maxY - 110 - height, width: width, height: height),
                       display: true)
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
        hide()
        // Pages open in the current tab when it's a new tab page, otherwise in a new tab.
        func target() -> Tab { controller.activeTab.flatMap { $0.isBlank ? $0 : nil } ?? controller.openTab(url: nil) }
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
            Command(title: "Exit Split View", icon: .split, shortcut: nil, run: send(#selector(AppDelegate.unsplitTab(_:)))),
            Command(title: "Pin Tab", icon: .add, shortcut: "⌘D", run: send(#selector(AppDelegate.togglePin(_:)))),
            Command(title: "Mute Tab", icon: .volumeOff, shortcut: "⇧⌘M", run: send(#selector(AppDelegate.toggleMute(_:)))),
            Command(title: "Close Tabs to the Right", icon: .close, shortcut: nil, run: send(#selector(AppDelegate.closeTabsToRight(_:)))),
            Command(title: "Clean Up Unpinned Tabs", icon: .close, shortcut: "⇧⌘K", run: send(#selector(AppDelegate.cleanUpTabs(_:)))),
            Command(title: "Reopen Closed Tab", icon: .reload, shortcut: "⇧⌘T", run: send(#selector(AppDelegate.reopenClosedTab(_:)))),
            Command(title: "Put Background Tabs to Sleep", icon: .stop, shortcut: nil, run: { [weak controller] in
                controller?.sleepIdleTabs(olderThan: 0, includingPinned: false, force: false)
            }),
            Command(title: "Print", icon: .download, shortcut: "⌘P", run: send(#selector(AppDelegate.printPage(_:)))),
            Command(title: "Export as PDF", icon: .download, shortcut: nil, run: send(#selector(AppDelegate.exportPDF(_:)))),
            Command(title: "Toggle Blocker for This Site", icon: .shieldOn, shortcut: "⇧⌘B", run: send(#selector(AppDelegate.toggleBlockerForSite(_:)))),
            Command(title: "Quick Peek", icon: .sparkles, shortcut: nil, run: { QuickPeek.shared.toggle() }),
            Command(title: "Settings", icon: .settings, shortcut: "⌘,", run: send(#selector(AppDelegate.showSettings(_:)))),
            Command(title: "New Space…", icon: .spaces, shortcut: nil, run: { [weak controller] in controller?.promptNewSpace() }),
        ]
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
