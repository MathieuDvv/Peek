import AppKit
import WebKit

struct SavedTab: Codable { var url: String; var title: String?; var pinned: Bool; var pinID: UUID? }
struct SavedWindow: Codable {
    var tabs: [SavedTab]
    var active: Int
    var frame: String?
    var askOpen: Bool?
    var splitPairs: [[Int]]?
}

final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    private(set) var tabs: [Tab] = []
    private(set) weak var activeTab: Tab?

    let strip = TabStripView()
    let navBar = NavBarView()
    private let webContainer = NSSplitView()
    private var splitPairs: [(left: Tab, right: Tab)] = []
    private var panes: [Tab: BrowserPane] = [:]
    /// Constraints that switch between "Ask closed" (page card full width) and "Ask open" (the panel is its
    /// own full-height card on the right, and the tabs and page card end before it).
    private var askClosedConstraints: [NSLayoutConstraint] = []
    private var askOpenConstraints: [NSLayoutConstraint] = []
    lazy var askPanel = AskPanel(controller: self)
    private var extensionButtons: [ObjectIdentifier: NSButton] = [:]

    private(set) var isAskOpen = false

    init(saved: SavedWindow? = nil) {
        let window = BrowserWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // Peek routes tab drags itself. The window server otherwise claims title-bar presses.
        window.isMovable = false
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 520, height: 360)
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        super.init(window: window)
        window.delegate = self
        window.tabStrip = strip
        window.onPaneInteraction = { [weak self] tab in
            guard let self, let activeTab, splitPartner(of: activeTab) === tab else { return }
            select(tab, focus: false)
        }
        buildLayout()

        if let f = saved?.frame { window.setFrame(NSRectFromString(f), display: false) } else { window.center() }
        let pins = Set(PinnedTabs.entries.map(\.id))
        var restored: [Int: Tab] = [:]
        if let saved, !saved.tabs.isEmpty {
            for (index, s) in saved.tabs.enumerated() {
                guard let u = URL(string: s.url) else { continue }
                let t = Tab()
                t.pinID = s.pinID.flatMap { pins.contains($0) ? $0 : nil }
                t.isPinned = t.pinID != nil
                t.restore(url: u, title: s.title)
                append(t)
                restored[index] = t
            }
            for pair in saved.splitPairs ?? [] where pair.count == 2 {
                if let left = restored[pair[0]], let right = restored[pair[1]], left !== right,
                   splitPartner(of: left) == nil, splitPartner(of: right) == nil {
                    splitPairs.append((left, right))
                }
            }
        }
        syncPinnedTabs()
        if let saved, let tab = restored[saved.active] ?? tabs.first {
            select(tab)
            if saved.askOpen == true { toggleAsk(pageContext: false) }
        } else {
            newTab()
        }

        NotificationCenter.default.addObserver(self, selector: #selector(refreshShield), name: .blockerStatusDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshExtensionButtons), name: .extensionsDidChange, object: nil)
        ExtensionManager.shared.controller.didOpenWindow(self)
        refreshExtensionButtons()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// The page sits on a rounded card inset from the window edges, like Dia. The toolbar is the top of
    /// the card, and the active tab flows into it.
    private let card = NSView()

    /// Dia's structure: a translucent material behind everything (tab row and window edges), one rounded
    /// container in the active tab's color, and inside it the URL row, the page on its own rounded card,
    /// and the Chat panel, which has no background of its own.
    private let frameMaterial = NSVisualEffectView()

    private func buildLayout() {
        guard let content = window?.contentView else { return }
        frameMaterial.material = .underWindowBackground
        frameMaterial.blendingMode = .behindWindow
        frameMaterial.state = .followsWindowActiveState

        card.wantsLayer = true
        card.layer?.cornerRadius = Chrome.containerRadius
        card.layer?.masksToBounds = true
        webContainer.wantsLayer = true
        webContainer.layer?.cornerRadius = Chrome.containerRadius - Chrome.inset
        webContainer.layer?.masksToBounds = true
        webContainer.isVertical = true
        webContainer.dividerStyle = .thin
        webContainer.delegate = self

        strip.controller = self
        askPanel.isHidden = true

        for v in [frameMaterial, card, strip] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        for v in [navBar, webContainer, askPanel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            card.addSubview(v)
        }
        let i = Chrome.inset
        NSLayoutConstraint.activate([
            frameMaterial.topAnchor.constraint(equalTo: content.topAnchor),
            frameMaterial.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            frameMaterial.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            frameMaterial.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            strip.topAnchor.constraint(equalTo: content.topAnchor),
            strip.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            strip.heightAnchor.constraint(equalToConstant: TabStripView.height),
            card.topAnchor.constraint(equalTo: strip.bottomAnchor, constant: -1),
            card.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: i),
            card.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -i),
            card.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -i),
            navBar.topAnchor.constraint(equalTo: card.topAnchor),
            navBar.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            navBar.heightAnchor.constraint(equalToConstant: NavBarView.height),
            webContainer.topAnchor.constraint(equalTo: navBar.bottomAnchor),
            askPanel.topAnchor.constraint(equalTo: card.topAnchor),
            askPanel.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            askPanel.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            askPanel.widthAnchor.constraint(equalToConstant: 380).withPriority(.preferred),
            askPanel.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, multiplier: 0.42),
            askPanel.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).withPriority(.defaultHigh),
        ])
        // Chat closed: the page fills the container (one surface in the page's color).
        // Chat open: the page becomes an inset card on the gray container, beside the panel.
        askClosedConstraints = [
            navBar.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            webContainer.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            webContainer.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            webContainer.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ]
        askOpenConstraints = [
            navBar.trailingAnchor.constraint(equalTo: askPanel.leadingAnchor),
            webContainer.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: i),
            webContainer.trailingAnchor.constraint(equalTo: askPanel.leadingAnchor),
            webContainer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -i),
        ]
        NSLayoutConstraint.activate(askClosedConstraints)

        navBar.onAppearanceChange = { [weak self] in self?.applyChromeColors() }
        navBar.back.target = self; navBar.back.action = #selector(goBack)
        navBar.forward.target = self; navBar.forward.action = #selector(goForward)
        navBar.reload.target = self; navBar.reload.action = #selector(reloadPage)
        navBar.address.target = self; navBar.address.action = #selector(addressEntered)
        navBar.onResultMode = { [weak self] isChat, text in self?.submitResult(text, asChat: isChat) }
        navBar.chat.target = self; navBar.chat.action = #selector(chatButton)
        navBar.shield.target = self; navBar.shield.action = #selector(toggleBlockerForSite)
        navBar.pictureInPicture.target = self; navBar.pictureInPicture.action = #selector(togglePictureInPicture)
        navBar.unpinnedExtensions.target = self
        navBar.unpinnedExtensions.action = #selector(showUnpinnedExtensions)
        positionTrafficLights()
    }

    /// An empty compact toolbar makes the title bar taller and keeps the traffic lights centered in it;
    /// the tab strip is drawn underneath.
    private func positionTrafficLights() {
        guard let window, window.toolbar == nil else { return }
        let toolbar = NSToolbar(identifier: "PeekToolbar")
        toolbar.allowsUserCustomization = false
        window.toolbar = toolbar
        window.toolbarStyle = .unifiedCompact
    }

    func windowDidExitFullScreen(_ notification: Notification) { strip.usesFullScreenInset = false }
    func windowWillEnterFullScreen(_ notification: Notification) { strip.usesFullScreenInset = true }

    func windowDidBecomeKey(_ notification: Notification) {
        strip.needsLayout = true
        ExtensionManager.shared.controller.didFocusWindow(self)
    }

    func windowWillClose(_ notification: Notification) {
        for t in tabs {
            ExtensionManager.shared.controller.didCloseTab(t, windowIsClosing: true)
            t.close()
        }
        tabs.removeAll()
        ExtensionManager.shared.controller.didCloseWindow(self)
        AppDelegate.shared.windowClosed(self)
    }

    // MARK: Tabs

    var tabGroups: [[Tab]] {
        var seen: Set<Tab> = []
        return tabs.compactMap { tab in
            guard seen.insert(tab).inserted else { return nil }
            guard let partner = splitPartner(of: tab) else { return [tab] }
            seen.insert(partner)
            return [tab, partner]
        }
    }

    func selectTabGroup(containing tab: Tab) {
        if let activeTab, splitPartner(of: tab) === activeTab {
            select(activeTab)
        } else {
            select(tab)
        }
    }

    private func append(_ tab: Tab) {
        tab.window = self
        if tab.isPinned {
            let idx = tabs.lastIndex(where: \.isPinned).map { $0 + 1 } ?? 0
            tabs.insert(tab, at: idx)
        } else {
            tabs.append(tab)
        }
        ExtensionManager.shared.controller.didOpenTab(tab)
        strip.reload()
    }

    func insert(_ tab: Tab, after other: Tab?, activate: Bool) {
        tab.window = self
        var idx = tabs.count
        if let other, let i = tabs.firstIndex(of: other) { idx = i + 1 }
        idx = max(idx, tabs.lastIndex(where: \.isPinned).map { $0 + 1 } ?? 0)
        tabs.insert(tab, at: idx)
        ExtensionManager.shared.controller.didOpenTab(tab)
        strip.reload()
        if activate { select(tab) }
    }

    @discardableResult
    func openTab(url: URL?, activate: Bool = true, after other: Tab? = nil) -> Tab {
        let tab = Tab()
        if let url { tab.load(url) }
        insert(tab, after: other ?? (activate ? nil : activeTab), activate: activate)
        return tab
    }

    func newTab() {
        openTab(url: nil)
    }

    func select(_ tab: Tab, focus: Bool = true) {
        guard tabs.contains(tab) else { return }
        let previous = activeTab
        if previous === tab {
            if focus { panes[tab]?.focus() }
            return
        }
        previous?.lastActive = Date()
        activeTab = tab
        tab.lastActive = Date()
        updatePanes()
        navBar.address.abortEditing()
        navBar.clearResultDraft()
        updateNavBar()
        if focus { panes[tab]?.focus() }
        strip.reload()
        refreshExtensionButtons()
        ExtensionManager.shared.controller.didActivateTab(tab, previousActiveTab: previous)
        tab.scheduleColorUpdate(after: 0.08)
    }

    func closeTab(_ tab: Tab, fromPinSync: Bool = false) {
        guard let idx = tabs.firstIndex(of: tab) else { return }
        let removePin = fromPinSync ? nil : tab.pinID
        defer {
            if let removePin {
                PinnedTabs.entries = PinnedTabs.entries.filter { $0.id != removePin }
                AppDelegate.shared.syncPinnedTabs()
            }
        }
        let partner = splitPartner(of: tab)
        removeSplit(containing: tab)
        if !fromPinSync, let u = tab.url, !tab.isBlank { AppDelegate.shared.recentlyClosed.append(u) }
        tabs.remove(at: idx)
        ExtensionManager.shared.controller.didCloseTab(tab, windowIsClosing: false)
        if tab === activeTab {
            activeTab = nil
            if tabs.isEmpty {
                tab.close()
                window?.close()
                return
            }
            select(partner ?? tabs[min(idx, tabs.count - 1)])
        } else if partner === activeTab {
            updatePanes()
        }
        tab.close()
        strip.reload()
    }

    func togglePin(_ tab: Tab) {
        guard let idx = tabs.firstIndex(of: tab) else { return }
        if let pin = tab.pinID {
            PinnedTabs.entries = PinnedTabs.entries.filter { $0.id != pin }
            tab.pinID = nil
        } else {
            guard let url = tab.url, !tab.isBlank, tab.answer == nil else { return }
            let pin = PinnedTabs.Entry(id: UUID(), url: url, title: tab.title)
            PinnedTabs.entries = PinnedTabs.entries + [pin]
            tab.pinID = pin.id
        }
        tabs.remove(at: idx)
        tab.isPinned = tab.pinID != nil
        let pinnedEnd = tabs.lastIndex(where: \.isPinned).map { $0 + 1 } ?? 0
        tabs.insert(tab, at: pinnedEnd)
        strip.reload()
        ExtensionManager.shared.controller.didChangeTabProperties(.pinned, for: tab)
        AppDelegate.shared.syncPinnedTabs()
    }

    func syncPinnedTabs() {
        let pins = PinnedTabs.entries
        let ids = Set(pins.map(\.id))
        for tab in tabs {
            guard let id = tab.pinID, !ids.contains(id) else { continue }
            if tab === activeTab || tabs.count == 1 || splitPartner(of: tab) != nil {
                tab.pinID = nil
                tab.isPinned = false
                ExtensionManager.shared.controller.didChangeTabProperties(.pinned, for: tab)
            } else {
                closeTab(tab, fromPinSync: true)
            }
        }
        var ordered: [Tab] = []
        for pin in pins {
            let tab: Tab
            if let existing = tabs.first(where: { $0.pinID == pin.id }) {
                tab = existing
            } else {
                tab = Tab()
                tab.pinID = pin.id
                tab.isPinned = true
                tab.restore(url: pin.url, title: pin.title)
                append(tab)
            }
            ordered.append(tab)
            tab.wake()
        }
        tabs = ordered + tabs.filter { !$0.isPinned }
        strip.reload()
    }

    func togglePinTabGroup(containing tab: Tab) {
        let group = [tab] + (splitPartner(of: tab).map { [$0] } ?? [])
        let shouldPin = !group.contains(where: \.isPinned)
        for member in group where member.isPinned != shouldPin { togglePin(member) }
    }

    func closeTabGroup(containing tab: Tab) {
        if let partner = splitPartner(of: tab) { closeTab(partner) }
        closeTab(tab)
    }

    func moveTab(_ tab: Tab, to target: Tab) {
        var groups = tabGroups
        guard let from = groups.firstIndex(where: { $0.contains(tab) }),
              let to = groups.firstIndex(where: { $0.contains(target) }), from != to,
              groups[from].contains(where: \.isPinned) == groups[to].contains(where: \.isPinned) else { return }
        let group = groups.remove(at: from)
        groups.insert(group, at: to)
        let prior = tabs
        let ordered = groups.flatMap { $0 }
        tabs = ordered.filter(\.isPinned) + ordered.filter { !$0.isPinned }
        strip.reload()
        for member in group {
            if let oldIndex = prior.firstIndex(of: member), tabs.firstIndex(of: member) != oldIndex {
                ExtensionManager.shared.controller.didMoveTab(member, from: oldIndex, in: self)
            }
        }
        if group.contains(where: \.isPinned) {
            let byID = Dictionary(PinnedTabs.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            PinnedTabs.entries = tabs.compactMap { $0.pinID.flatMap { byID[$0] } }
            AppDelegate.shared.syncPinnedTabs()
        }
    }

    func closeUnpinnedTabs(except keep: Tab?) {
        let protected = keep.flatMap { splitPartner(of: $0) }
        for group in tabGroups where !group.contains(where: \.isPinned) {
            for t in group where t !== keep && t !== protected { closeTab(t) }
        }
    }

    /// Auto-clean: closes unpinned tabs that haven't been looked at for a while.
    func cleanStaleTabs(olderThan age: TimeInterval) {
        let cutoff = Date().addingTimeInterval(-age)
        for group in tabGroups where group.allSatisfy({
            !$0.isPinned && !$0.isPictureInPictureActive && panes[$0] == nil && $0.lastActive < cutoff
        }) {
            group.forEach { closeTab($0) }
        }
    }

    func selectTab(at index: Int) {
        let groups = tabGroups
        if index == 8, let last = groups.last?.first { selectTabGroup(containing: last); return }
        if groups.indices.contains(index), let tab = groups[index].first { selectTabGroup(containing: tab) }
    }

    func selectAdjacentTab(_ delta: Int) {
        let groups = tabGroups
        guard let activeTab, let i = groups.firstIndex(where: { $0.contains(activeTab) }),
              let tab = groups[(i + delta + groups.count) % groups.count].first else { return }
        selectTabGroup(containing: tab)
    }

    // MARK: Split view

    func splitPartner(of tab: Tab) -> Tab? {
        guard let pair = splitPairs.first(where: { $0.left === tab || $0.right === tab }) else { return nil }
        return pair.left === tab ? pair.right : pair.left
    }

    func splitTabs(for tab: Tab) -> (left: Tab, right: Tab)? {
        splitPairs.first(where: { $0.left === tab || $0.right === tab })
    }

    func split(_ left: Tab, with existing: Tab? = nil) {
        guard tabs.contains(left), existing !== left else { return }
        let right = existing ?? openTab(url: nil, activate: false, after: left)
        guard tabs.contains(right) else { return }
        removeSplit(containing: left)
        removeSplit(containing: right)
        splitPairs.append((left, right))
        select(existing == nil ? right : left)
        updatePanes()
        strip.reload()
    }

    func unsplit(_ tab: Tab) {
        guard splitPartner(of: tab) != nil else { return }
        removeSplit(containing: tab)
        select(tab)
        updatePanes()
        strip.reload()
    }

    private func removeSplit(containing tab: Tab) {
        splitPairs.removeAll { $0.left === tab || $0.right === tab }
    }

    private func updatePanes() {
        guard let activeTab else { return }
        let pair = splitPairs.first { $0.left === activeTab || $0.right === activeTab }
        let visible = pair.map { [$0.left, $0.right] } ?? [activeTab]
        let displayed = webContainer.arrangedSubviews.compactMap { ($0 as? BrowserPane)?.tab }
        guard visible != displayed else { return }
        for (tab, pane) in panes where !visible.contains(tab) {
            pane.detach()
            pane.removeFromSuperview()
            panes[tab] = nil
        }
        for (index, tab) in visible.enumerated() {
            if let pane = panes[tab] {
                if webContainer.arrangedSubviews.firstIndex(of: pane) != index {
                    webContainer.removeArrangedSubview(pane)
                    webContainer.insertArrangedSubview(pane, at: index)
                }
            } else {
                let pane = BrowserPane(tab: tab, controller: self)
                panes[tab] = pane
                pane.frame = webContainer.bounds
                webContainer.insertArrangedSubview(pane, at: index)
                BrowserMotion.fadeIn(pane, from: 0.55)
                tab.lastActive = Date()
                tab.wake()
            }
        }
        webContainer.adjustSubviews()
        if visible.count == 2 {
            let midpoint = (webContainer.bounds.width - webContainer.dividerThickness) / 2
            if midpoint > 0 { webContainer.setPosition(midpoint, ofDividerAt: 0) }
        }
    }

    /// Answers a question on a full-tab answer page in the active tab (from the new tab page).
    func answer(_ question: String, about context: Tab?, in tab: Tab) {
        showAnswer(for: WebSearch(question), about: context, in: tab, reuse: false)
    }

    private func showAnswer(for search: WebSearch, about context: Tab?, in tab: Tab, reuse: Bool) {
        select(tab, focus: false)
        if reuse, let view = tab.recentAnswer, view.search.query == search.query {
            view.search = search
            tab.showAnswer(view)
        } else {
            let view = AnswerView(search: search, openLink: { [weak self, weak tab] url in self?.openTab(url: url, after: tab) })
            tab.showAnswer(view)
            view.ask(search.query, about: context)
        }
        panes[tab]?.focus()
        updateNavBar()
    }

    /// Loads a URL from the new tab page into its own pane.
    func load(_ url: URL, in tab: Tab) {
        select(tab, focus: false)
        tab.load(url)
        panes[tab]?.updateOverlay()
        panes[tab]?.focus()
        updateNavBar()
    }

    /// Opens the Ask panel and asks a question, optionally about a specific tab.
    func ask(_ question: String, about tab: Tab?) {
        if !isAskOpen { toggleAsk(pageContext: tab != nil) }
        askPanel.ask(question, about: tab)
    }

    func tabDidChange(_ tab: Tab) {
        panes[tab]?.updateOverlay()
        strip.refresh(tab)
        if tab === activeTab { updateNavBar() }
    }

    // MARK: Navigation bar

    private func updateNavBar() {
        guard let tab = activeTab else { return }
        let wv = tab.webView
        navBar.back.isEnabled = wv.canGoBack
        navBar.forward.isEnabled = wv.canGoForward
        navBar.reload.image = NSImage(systemSymbolName: wv.isLoading ? "xmark" : "arrow.clockwise",
                                      accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .medium))
        navBar.showAddress(tab.url, title: tab.title, result: tab.resultSearch, isChat: tab.answer != nil)
        window?.title = tab.title
        applyChromeColors()
        refreshShield()
        updatePictureInPictureButton(for: tab)
        // Hidden on the new tab page (it has its own question box) and while the Chat panel is open.
        navBar.chat.isHidden = tab.isBlank || tab.answer != nil || isAskOpen
        if isAskOpen { askPanel.updateToggle() }
    }

    /// The active tab, toolbar and card share the page's header color.
    func applyChromeColors() {
        guard let content = window?.contentView else { return }
        // Chat closed: the page's own color (white included). Chat open: the neutral gray, like Dia.
        webContainer.layer?.cornerRadius = isAskOpen ? Chrome.containerRadius - Chrome.inset : 0
        content.effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor? = isAskOpen ? nil : (activeTab?.themeColor?.opaque(over: Chrome.page) ?? Chrome.page)
            let fill = color ?? Chrome.card
            strip.containerColor = fill
            // The active tab paints this same color. Apply both together to avoid a seam.
            BrowserMotion.setBackground(fill.cgColor, of: card, duration: 0)
            navBar.apply(color: color)
        }
        strip.needsDisplay = true
    }

    @objc func refreshShield() {
        guard let tab = activeTab else { return }
        let host = tab.host
        let on = Prefs.blockerEnabled && !(host.map { Prefs.blockerAllowlist.contains($0) } ?? false)
        navBar.setShield(on: on, available: Prefs.blockerEnabled && host != nil)
    }

    func focusAddress() {
        window?.makeFirstResponder(navBar.address)
    }

    func updatePictureInPictureButton(for tab: Tab) {
        guard tab === activeTab else { return }
        let button = navBar.pictureInPicture
        let title = tab.isPictureInPictureActive ? "Exit Picture in Picture" : "Enter Picture in Picture"
        guard button.toolTip != title || button.isHidden != tab.pictureInPictureFrames.isEmpty else { return }
        button.isHidden = tab.pictureInPictureFrames.isEmpty
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.image = NSImage(systemSymbolName: tab.isPictureInPictureActive ? "pip.exit" : "pip.enter",
                               accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 14, weight: .medium))
    }

    @objc func togglePictureInPicture() {
        guard let tab = activeTab, tab.isWebPage else { return }
        Task {
            _ = await PictureInPicture.shared.toggle(in: tab)
        }
    }

    @objc private func addressEntered() {
        let text = navBar.addressInput
        if let tab = activeTab, tab.resultSearch != nil {
            submitResult(text, asChat: tab.answer != nil)
            return
        }
        guard let url = Browser.url(fromInput: text) else { return }
        let tab = activeTab ?? openTab(url: nil)
        tab.load(url)
        panes[tab]?.updateOverlay()
        panes[tab]?.focus()
    }

    private func submitResult(_ text: String, asChat: Bool) {
        guard let tab = activeTab, let previous = tab.resultSearch else { return }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { updateNavBar(); return }
        let search = WebSearch(query, template: previous.template)
        if asChat {
            showAnswer(for: search, about: nil, in: tab, reuse: true)
        } else if tab.returnToSearch(search) {
            panes[tab]?.focus()
        } else if let url = search.url {
            load(url, in: tab)
        }
    }

    @objc func goBack() { activeTab?.webView.goBack() }
    @objc func goForward() { activeTab?.webView.goForward() }
    @objc func reloadPage() {
        guard let wv = activeTab?.webView else { return }
        if wv.isLoading { wv.stopLoading() } else if wv.url == nil { activeTab?.wake() } else { wv.reload() }
    }

    @objc func toggleBlockerForSite() {
        guard let tab = activeTab, let host = tab.host else { return }
        var list = Prefs.blockerAllowlist
        if list.contains(host) { list.remove(host) } else { list.insert(host) }
        Prefs.blockerAllowlist = list
        ContentBlocker.shared.reapplyAll()
        NotificationCenter.default.post(name: .blockerStatusDidChange, object: nil)
        tab.webView.reload()
    }

    // MARK: Ask

    func toggleAsk(pageContext: Bool) {
        if !isAskOpen {
            setAskOpen(true)
            askPanel.usePage = pageContext
            askPanel.focusInput()
        } else if askPanel.usePage != pageContext {
            askPanel.usePage = pageContext
            askPanel.focusInput()
        } else {
            closeAsk()
        }
    }

    @objc private func chatButton() { toggleAsk(pageContext: true) }

    func closeAsk() {
        setAskOpen(false)
        if let tab = activeTab { panes[tab]?.focus() }
    }

    private func setAskOpen(_ open: Bool) {
        guard open != isAskOpen, let content = window?.contentView else { return }
        content.layoutSubtreeIfNeeded()
        isAskOpen = open
        NSLayoutConstraint.deactivate(open ? askClosedConstraints : askOpenConstraints)
        NSLayoutConstraint.activate(open ? askOpenConstraints : askClosedConstraints)
        if BrowserMotion.enabled(for: content) {
            if open && askPanel.isHidden {
                askPanel.alphaValue = 0
                askPanel.isHidden = false
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = BrowserMotion.timing
                context.allowsImplicitAnimation = true
                askPanel.animator().alphaValue = open ? 1 : 0
                content.layoutSubtreeIfNeeded()
            } completionHandler: { [weak self] in
                Task { @MainActor in
                    guard let self, !self.isAskOpen else { return }
                    self.askPanel.isHidden = true
                }
            }
        } else {
            askPanel.isHidden = !open
            askPanel.alphaValue = open ? 1 : 0
        }
        strip.needsLayout = true
        applyChromeColors()
        updateNavBar()
    }

    // MARK: Extensions

    @objc func refreshExtensionButtons() {
        let manager = ExtensionManager.shared
        let contexts = manager.sortedContexts
        navBar.extensions.arrangedSubviews.forEach { $0.removeFromSuperview() }
        extensionButtons.removeAll()
        navBar.unpinnedExtensions.isHidden = contexts.allSatisfy { manager.isPinned($0.uniqueIdentifier) }
        for ctx in contexts where manager.isPinned(ctx.uniqueIdentifier) {
            let action = ctx.action(for: activeTab)
            let b = NavBarView.button("puzzlepiece.extension", ctx.webExtension.displayName ?? "Extension")
            if let img = action?.icon(for: NSSize(width: 16, height: 16)) ?? ctx.webExtension.icon(for: NSSize(width: 16, height: 16)) {
                img.size = NSSize(width: 16, height: 16)
                b.image = img
            }
            b.toolTip = action?.label.isEmpty == false ? action?.label : ctx.webExtension.displayName
            if let badge = action?.badgeText, !badge.isEmpty {
                b.toolTip = "\(b.toolTip ?? "") (\(badge))"
            }
            b.isEnabled = action?.isEnabled ?? true
            b.target = self
            b.action = #selector(extensionButtonClicked(_:))
            b.identifier = NSUserInterfaceItemIdentifier(ctx.uniqueIdentifier)
            let menu = NSMenu()
            let unpin = menu.addItem(withTitle: "Unpin from Toolbar", action: #selector(unpinExtension(_:)), keyEquivalent: "")
            unpin.target = self
            unpin.representedObject = ctx.uniqueIdentifier
            b.menu = menu
            navBar.extensions.addArrangedSubview(b)
            extensionButtons[ObjectIdentifier(ctx)] = b
        }
        applyChromeColors()
    }

    func button(for context: WKWebExtensionContext) -> NSButton? {
        extensionButtons[ObjectIdentifier(context)]
            ?? (navBar.unpinnedExtensions.isHidden ? nil : navBar.unpinnedExtensions)
    }

    @objc private func unpinExtension(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        ExtensionManager.shared.togglePin(id)
    }

    @objc private func showUnpinnedExtensions() {
        let manager = ExtensionManager.shared
        let menu = NSMenu()
        menu.autoenablesItems = false
        for context in manager.sortedContexts where !manager.isPinned(context.uniqueIdentifier) {
            let name = context.webExtension.displayName ?? "Extension"
            let item = menu.addItem(withTitle: name, action: #selector(runUnpinnedExtension(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = context.uniqueIdentifier
            item.isEnabled = context.action(for: activeTab)?.isEnabled ?? true
        }
        menu.popUp(positioning: nil, at: .zero, in: navBar.unpinnedExtensions)
    }

    @objc private func runUnpinnedExtension(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        runExtension(id)
    }

    @objc private func extensionButtonClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue else { return }
        runExtension(id)
    }

    private func runExtension(_ id: String) {
        guard let ctx = ExtensionManager.shared.controller.extensionContexts.first(where: { $0.uniqueIdentifier == id }) else { return }
        ctx.performAction(for: activeTab)
    }

    // MARK: Session

    var saved: SavedWindow {
        var indices: [Tab: Int] = [:]
        var nextIndex = 0
        let list = tabs.compactMap { t -> SavedTab? in
            guard let u = t.url, !t.isBlank else { return nil }
            indices[t] = nextIndex
            nextIndex += 1
            return SavedTab(url: u.absoluteString, title: t.title, pinned: t.isPinned, pinID: t.pinID)
        }
        let active = activeTab.flatMap { indices[$0] ?? splitPartner(of: $0).flatMap { indices[$0] } } ?? 0
        let pairs = splitPairs.compactMap { pair -> [Int]? in
            guard let left = indices[pair.left], let right = indices[pair.right] else { return nil }
            return [left, right]
        }
        return SavedWindow(tabs: list, active: active, frame: window.map { NSStringFromRect($0.frame) },
                           askOpen: isAskOpen, splitPairs: pairs.isEmpty ? nil : pairs)
    }
}

extension BrowserWindowController: NSSplitViewDelegate {
    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        min(160, splitView.bounds.width / 3)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat,
                   ofSubviewAt dividerIndex: Int) -> CGFloat {
        splitView.bounds.width - splitView.dividerThickness - min(160, splitView.bounds.width / 3)
    }
}

// MARK: - Extension window

extension BrowserWindowController: WKWebExtensionWindow {
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { tabs }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { activeTab }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let w = window else { return .normal }
        if w.styleMask.contains(.fullScreen) { return .fullscreen }
        if w.isMiniaturized { return .minimized }
        return w.isZoomed ? .maximized : .normal
    }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }
    func frame(for context: WKWebExtensionContext) -> CGRect { window?.frame ?? .null }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { window?.screen?.frame ?? .null }
    func setFrame(_ frame: CGRect, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        window?.setFrame(frame, display: true)
        completionHandler(nil)
    }
    func focus(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
        completionHandler(nil)
    }
    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        window?.close()
        completionHandler(nil)
    }
}
