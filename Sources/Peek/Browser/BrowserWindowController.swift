import AppKit
import WebKit
import UniformTypeIdentifiers

struct SavedTab: Codable {
    var url: String
    var title: String?
    var pinned: Bool
    var pinID: UUID?
    var group: TabGroup?
}
struct SavedWindow: Codable {
    var tabs: [SavedTab]
    /// The Space the window was showing (nil: the default one).
    var space: UUID?
    var active: Int
    var frame: String?
    var askOpen: Bool?
    var splitPairs: [[Int]]?
    var tabStripHidden: Bool?
    var addressBarHidden: Bool?
    var wasFrontmost: Bool?
}

final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    private(set) var tabs: [Tab] = []
    private(set) weak var activeTab: Tab?

    let strip = TabStripView()
    /// The toolbar under the tabs. Side by side, each pane has its own instead and this one hides.
    let mainBar = NavBarView()
    /// The toolbar of the tab being worked in: the pane's own when side by side.
    var navBar: NavBarView { (isSplitVisible ? activeTab.flatMap { panes[$0]?.bar } : nil) ?? mainBar }
    /// Address suggestions, one per toolbar.
    private var suggestionLists: [ObjectIdentifier: AddressSuggestions] = [:]
    private var webContainerBelowBar: NSLayoutConstraint!
    private var webContainerAtTop: NSLayoutConstraint!
    private let webContainer = IslandSplitView()
    private var splitPairs: [(left: Tab, right: Tab)] = []
    private var panes: [Tab: BrowserPane] = [:]
    /// Constraints that switch between "Ask closed" (page card full width) and "Ask open" (the panel is its
    /// own full-height card on the right, and the tabs and page card end before it).
    private var askClosedConstraints: [NSLayoutConstraint] = []
    private var askOpenConstraints: [NSLayoutConstraint] = []
    /// Side by side without Chat: the panes are islands inset on the neutral container, like with Chat open.
    private var splitConstraints: [NSLayoutConstraint] = []
    /// Two panes are showing.
    private var isSplitVisible: Bool { webContainer.arrangedSubviews.count == 2 }
    /// Chat docked open or side by side: pages sit on their own rounded cards on the neutral container.
    /// A floating Chat hovers over the page instead and leaves its layout alone.
    private var usesIslands: Bool { isChatDocked || isSplitVisible }
    private var isChatDocked: Bool { isAskOpen && !isChatFloating }
    /// The card's top: under the tab strip, or (tab strip hidden) inset from the window's top edge like
    /// its other three sides.
    private var cardBelowStrip: NSLayoutConstraint!
    private var cardAtWindowTop: NSLayoutConstraint!
    /// Side by side or with the address bar hidden: the page's top edge without the main toolbar above it,
    /// flush with the card when the page fills it.
    private var webContainerFlush: NSLayoutConstraint!
    private var askDocked: [NSLayoutConstraint] = []
    private var askFloating: [NSLayoutConstraint] = []

    /// The tab strip is hidden: the window is just the card, with the traffic lights tucked away.
    private(set) var isTabStripHidden = false
    /// The address bar is hidden; ⌘L opens it in the command bar instead.
    private(set) var isAddressBarHidden = false
    /// Both hidden: only the page, floating on an even border.
    var isFocusMode: Bool { isTabStripHidden && isAddressBarHidden }
    /// Chat floats over the page instead of taking a column of the window.
    private(set) var isChatFloating = Prefs.floatingChat
    private let toast = ChromeToast()
    lazy var askPanel = AskPanel(controller: self)
    private var extensionButtons: [ObjectIdentifier: NSButton] = [:]

    private(set) var isAskOpen = false

    /// A private window's own data store: nothing it loads is written to disk, and it keeps no history.
    let dataStore: WKWebsiteDataStore?
    var isPrivateWindow: Bool { dataStore != nil }
    /// The Space this window shows; its tabs are the window's unpinned tabs.
    var space: UUID?

    init(saved: SavedWindow? = nil, isPrivate: Bool = false, applyStartupPreference: Bool = false) {
        dataStore = isPrivate ? .nonPersistent() : nil
        space = saved?.space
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
        window.canDragWindow = { [weak self] point in
            // With the tab strip hidden, the even border around the page is the window's handle.
            guard let self, isTabStripHidden, let content = window.contentView else { return false }
            return !card.frame.contains(content.convert(point, from: nil))
        }
        window.onPaneInteraction = { [weak self] tab in
            guard let self, let activeTab, splitPartner(of: activeTab) === tab else { return }
            select(tab, focus: false)
        }
        buildLayout()
        let hideStrip = saved.map { $0.tabStripHidden ?? false } ?? Prefs.hideTabStrip
        let hideAddress = saved.map { $0.addressBarHidden ?? false } ?? Prefs.hideAddressBar
        if hideStrip || hideAddress { setChrome(tabStrip: !hideStrip, addressBar: !hideAddress, animated: false, announce: false) }

        if let f = saved?.frame { window.setFrame(NSRectFromString(f), display: false) } else { window.center() }
        let pins = Set(PinnedTabs.entries.map(\.id))
        var restored: [Int: Tab] = [:]
        if let saved, !saved.tabs.isEmpty {
            for (index, s) in saved.tabs.enumerated() {
                let t = Tab(dataStore: dataStore)
                if s.url.isEmpty {
                    // A new tab page: kept, so a split with one comes back as it was.
                } else if let u = URL(string: s.url) {
                    t.pinID = s.pinID.flatMap { pins.contains($0) ? $0 : nil }
                    t.isPinned = t.pinID != nil
                    t.restore(url: u, title: s.title)
                } else { continue }
                if !t.isPinned { t.group = s.group }
                append(t)
                restored[index] = t
            }
            restoreSplitPairs(saved.splitPairs ?? [], tabs: restored)
            arrangeTabGroups()
        }
        syncPinnedTabs()
        let last = saved.flatMap { restored[$0.active] ?? tabs.first }
        if applyStartupPreference {
            selectStartingTab(last: last)
        } else if let last {
            select(last)
        } else {
            newTab()
        }
        if saved?.askOpen == true, Prefs.aiEnabled {
            toggleAsk(pageContext: false)
        }

        NotificationCenter.default.addObserver(self, selector: #selector(refreshShield), name: .blockerStatusDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(aiSettingsChanged), name: .aiSettingsDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshAgents), name: .agentsDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshExtensionButtons), name: .extensionsDidChange, object: nil)
        if !isPrivateWindow { ExtensionManager.shared.controller.didOpenWindow(self) }
        refreshExtensionButtons()
        strip.refreshSpace()
        if isPrivate {
            window.title = "Private"
            mainBar.address.placeholderString = "Search privately or enter address"
        }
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
        webContainer.isVertical = true
        webContainer.dividerStyle = .thin
        webContainer.delegate = self

        strip.controller = self
        askPanel.isHidden = true

        for v in [frameMaterial, card, strip, toast] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        for v in [mainBar, webContainer, askPanel] as [NSView] {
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
            card.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: i),
            card.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -i),
            card.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -i),
            mainBar.topAnchor.constraint(equalTo: card.topAnchor),
            mainBar.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            mainBar.heightAnchor.constraint(equalToConstant: NavBarView.height),
            toast.centerXAnchor.constraint(equalTo: card.centerXAnchor),
            toast.topAnchor.constraint(equalTo: card.topAnchor, constant: 12),
            askPanel.widthAnchor.constraint(equalToConstant: 380).withPriority(.preferred),
            askPanel.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, multiplier: 0.42),
            askPanel.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).withPriority(.defaultHigh),
        ])
        // Chat closed: the page fills the container (one surface in the page's color).
        // Chat open: the page becomes an inset card on the gray container, beside the panel.
        askClosedConstraints = [
            mainBar.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            webContainer.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            webContainer.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            webContainer.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ]
        askOpenConstraints = [
            mainBar.trailingAnchor.constraint(equalTo: askPanel.leadingAnchor),
            webContainer.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: i),
            webContainer.trailingAnchor.constraint(equalTo: askPanel.leadingAnchor),
            webContainer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -i),
        ]
        splitConstraints = [
            mainBar.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            webContainer.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: i),
            webContainer.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -i),
            webContainer.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -i),
        ]
        NSLayoutConstraint.activate(askClosedConstraints)
        cardBelowStrip = card.topAnchor.constraint(equalTo: strip.bottomAnchor, constant: -1)
        cardAtWindowTop = card.topAnchor.constraint(equalTo: content.topAnchor, constant: i)
        cardBelowStrip.isActive = true

        askDocked = [
            askPanel.topAnchor.constraint(equalTo: card.topAnchor),
            askPanel.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            askPanel.trailingAnchor.constraint(equalTo: card.trailingAnchor),
        ]
        // Floating: over the page, clear of the toolbar, inset by the same border the card keeps from the
        // window, so its corners sit concentric with the card's instead of crowding them.
        let margin = Chrome.inset
        askFloating = [
            askPanel.topAnchor.constraint(equalTo: webContainer.topAnchor, constant: margin),
            askPanel.bottomAnchor.constraint(equalTo: webContainer.bottomAnchor, constant: -margin),
            askPanel.trailingAnchor.constraint(equalTo: webContainer.trailingAnchor, constant: -margin),
        ]
        NSLayoutConstraint.activate(isChatFloating ? askFloating : askDocked)
        askPanel.isFloating = isChatFloating

        webContainerBelowBar = webContainer.topAnchor.constraint(equalTo: mainBar.bottomAnchor)
        webContainerAtTop = webContainer.topAnchor.constraint(equalTo: card.topAnchor, constant: i)
        webContainerFlush = webContainer.topAnchor.constraint(equalTo: card.topAnchor)
        webContainerBelowBar.isActive = true
        wire(mainBar)
        positionTrafficLights()
    }

    /// Points a toolbar's controls at this window. Buttons act on the active tab, and clicking in a pane's
    /// own toolbar makes that pane active first, so one set of actions serves every toolbar.
    func wire(_ bar: NavBarView) {
        bar.onAppearanceChange = { [weak self] in self?.applyChromeColors() }
        bar.back.target = self; bar.back.action = #selector(goBack)
        bar.forward.target = self; bar.forward.action = #selector(goForward)
        bar.reload.target = self; bar.reload.action = #selector(reloadPage)
        bar.address.target = self; bar.address.action = #selector(addressEntered)
        bar.onResultMode = { [weak self] isChat, text in self?.submitResult(text, asChat: isChat) }
        bar.chat.target = self; bar.chat.action = #selector(chatButton)
        bar.agents.target = self; bar.agents.action = #selector(showAgents)
        bar.shield.target = self; bar.shield.action = #selector(toggleBlockerForSite)
        bar.pictureInPicture.target = self; bar.pictureInPicture.action = #selector(togglePictureInPicture)
        bar.unpinnedExtensions.target = self
        bar.unpinnedExtensions.action = #selector(showUnpinnedExtensions)
        suggestionLists[ObjectIdentifier(bar)] = AddressSuggestions(controller: self, field: bar.address, anchor: bar.addressPill)
    }

    /// The toolbar showing `tab`, if it is on screen.
    private func bar(for tab: Tab) -> NavBarView? {
        if isSplitVisible { return panes[tab]?.bar }
        return tab === activeTab ? mainBar : nil
    }

    /// The tabs on screen with their toolbars.
    private var visibleBars: [(tab: Tab, bar: NavBarView)] {
        if isSplitVisible {
            return webContainer.arrangedSubviews.compactMap { ($0 as? BrowserPane).map { ($0.tab, $0.bar) } }
        }
        return activeTab.map { [($0, mainBar)] } ?? []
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
        if !isPrivateWindow { ExtensionManager.shared.controller.didFocusWindow(self) }
    }

    func windowWillClose(_ notification: Notification) {
        littlePeek?.tab.close()
        littlePeek?.dismiss(animated: false)
        for t in tabs {
            if !isPrivateWindow { ExtensionManager.shared.controller.didCloseTab(t, windowIsClosing: true) }
            t.close()
        }
        tabs.removeAll()
        if !isPrivateWindow { ExtensionManager.shared.controller.didCloseWindow(self) }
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
        if !isPrivateWindow { ExtensionManager.shared.controller.didOpenTab(tab) }
        strip.reload()
    }

    func insert(_ tab: Tab, after other: Tab?, activate: Bool, groupWithSource: Bool = false) {
        tab.window = self
        var idx = tabs.count
        if let other, tabs.contains(other) {
            let sourceTabs = [other] + (splitPartner(of: other).map { [$0] } ?? [])
            let isPinned = sourceTabs.contains(where: \.isPinned)
            if groupWithSource {
                if isPinned {
                    if let id = sourceTabs.compactMap(\.pinID).first {
                        tab.group = tabs.first(where: { $0.group?.id == id })?.group
                            ?? TabGroup(id: id, name: TabGroup.suggestedName(for: [other]), automaticallyNamed: true)
                    }
                } else {
                    let group = other.group
                        ?? TabGroup(name: TabGroup.suggestedName(for: sourceTabs), automaticallyNamed: true)
                    for member in sourceTabs { member.group = group }
                    tab.group = group
                    arrangeTabGroups()
                }
            }
            let groupID = tab.group?.id ?? other.group?.id
            if let last = tabs.lastIndex(where: { sourceTabs.contains($0) || (groupID != nil && $0.group?.id == groupID) }) {
                idx = last + 1
            }
        }
        idx = max(idx, tabs.lastIndex(where: \.isPinned).map { $0 + 1 } ?? 0)
        tabs.insert(tab, at: idx)
        if !isPrivateWindow { ExtensionManager.shared.controller.didOpenTab(tab) }
        strip.reload()
        if activate { select(tab) }
    }

    @discardableResult
    func openTab(url: URL?, activate: Bool = true, after other: Tab? = nil, groupWithSource: Bool = false) -> Tab {
        let tab = Tab(dataStore: dataStore)
        if let url { tab.load(url) }
        insert(tab, after: other ?? (activate ? nil : activeTab), activate: activate, groupWithSource: groupWithSource)
        return tab
    }

    /// Opens several pages at once, as when another app hands over a batch of links. All the tabs go in
    /// first and the last one is selected once, so the strip, panes and toolbar update a single time
    /// instead of once per link. The selected page starts loading before the background ones.
    @discardableResult
    func openTabs(urls: [URL]) -> [Tab] {
        guard let lastURL = urls.last else { return [] }
        if urls.count == 1 { return [openTab(url: lastURL)] }
        let opened = urls.map { _ in Tab(dataStore: dataStore) }
        for tab in opened {
            tab.window = self
            tabs.append(tab)
            if !isPrivateWindow { ExtensionManager.shared.controller.didOpenTab(tab) }
        }
        let front = opened[opened.count - 1]
        front.load(lastURL)
        select(front)
        for (tab, url) in zip(opened.dropLast(), urls.dropLast()) { tab.load(url) }
        return opened
    }

    func newTab() {
        openTab(url: nil)
    }

    private func selectStartingTab(last: Tab?) {
        switch Prefs.startingTab {
        case .lastOpened:
            if let last { select(last); return }
        case .newTab:
            if let last, last.isBlank, last.group == nil, splitPartner(of: last) == nil {
                select(last)
                return
            }
        case .custom:
            if let url = Prefs.startingTabURL {
                if let tab = tabs.first(where: { $0.url == url }) { select(tab) }
                else { openTab(url: url) }
                return
            }
        }
        newTab()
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
        updateIslands()
        navBar.address.abortEditing()
        navBar.clearResultDraft()
        updateNavBar()
        if focus { panes[tab]?.focus() }
        strip.reload()
        refreshExtensionButtons()
        if !isPrivateWindow { ExtensionManager.shared.controller.didActivateTab(tab, previousActiveTab: previous) }
        tab.scheduleColorUpdate(after: 0.08)
        // Without the tab strip there's nothing else saying which tab this is.
        if isTabStripHidden, previous != nil {
            toast.show(tab.isBlank ? "New Tab" : tab.title, image: tab.favicon)
        }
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
        if !fromPinSync, !isPrivateWindow, let u = tab.url, !tab.isBlank {
            AppDelegate.shared.rememberClosed(url: u, title: tab.title)
        }
        tabs.remove(at: idx)
        if !isPrivateWindow { ExtensionManager.shared.controller.didCloseTab(tab, windowIsClosing: false) }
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
        guard !isPrivateWindow, let idx = tabs.firstIndex(of: tab) else { return }
        if let pin = tab.pinID {
            PinnedTabs.entries = PinnedTabs.entries.filter { $0.id != pin }
            tab.pinID = nil
        } else {
            guard let url = tab.url, !tab.isBlank, tab.answer == nil else { return }
            tab.group = nil
            splitPartner(of: tab)?.group = nil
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

    /// The first window opened: the one that keeps pinned pages loaded.
    private var isPrimaryWindow: Bool {
        AppDelegate.shared.windows.first(where: { !$0.isPrivateWindow }).map { $0 === self } ?? true
    }

    func syncPinnedTabs() {
        // Private windows don't carry pins: they would share nothing with the pinned sites' sign-ins.
        guard !isPrivateWindow else { return }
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
                tab = Tab(dataStore: dataStore)
                tab.pinID = pin.id
                tab.isPinned = true
                tab.restore(url: pin.url, title: pin.title)
                append(tab)
            }
            ordered.append(tab)
            // Pinned pages load in the first window only; other windows load a pin when it's opened,
            // so each pinned site runs once instead of once per window.
            if isPrimaryWindow || tab === activeTab { tab.wake() }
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

    var namedTabGroups: [TabGroup] {
        var seen: Set<UUID> = []
        return tabs.compactMap(\.group).filter { seen.insert($0.id).inserted }.map(displayGroup)
    }

    func displayGroup(_ group: TabGroup) -> TabGroup {
        guard group.automaticallyNamed == true else { return group }
        var display = group
        display.name = TabGroup.suggestedName(for: tabs.filter { $0.group?.id == group.id })
        return display
    }

    func setTabGroup(_ group: TabGroup?, for tab: Tab) {
        let members = [tab] + (splitPartner(of: tab).map { [$0] } ?? [])
        guard tabs.contains(tab), !members.contains(where: \.isPinned) else { return }
        let oldGroup = tab.group?.id
        let destination = group?.id ?? oldGroup
        let prior = tabs
        if let destination, destination != oldGroup || group == nil,
           let last = tabs.lastIndex(where: { !members.contains($0) && $0.group?.id == destination }) {
            let anchor = tabs[last]
            tabs.removeAll { members.contains($0) }
            if let index = tabs.firstIndex(of: anchor) { tabs.insert(contentsOf: members, at: index + 1) }
        }
        for member in members { member.group = group }
        arrangeTabGroups()
        finishTabMove(members, from: prior)
    }

    func renameTabGroup(_ group: TabGroup, to name: String?) {
        var updated = group
        if let name { updated.name = name }
        updated.automaticallyNamed = name == nil
        for tab in tabs where tab.group?.id == group.id { tab.group = updated }
        strip.reload()
        if !isPrivateWindow { AppDelegate.shared.saveSession() }
    }

    /// Keep a group's members adjacent, preserving their order and the position of its first tab.
    func arrangeTabGroups() {
        let members = Dictionary(grouping: tabs.filter { $0.group != nil }, by: { $0.group?.id })
        var seen: Set<UUID> = []
        tabs = tabs.flatMap { tab in
            guard let id = tab.group?.id else { return [tab] }
            return seen.insert(id).inserted ? members[id] ?? [] : []
        }
    }

    func moveTab(_ tab: Tab, to target: Tab) {
        var groups = tabGroups
        guard let from = groups.firstIndex(where: { $0.contains(tab) }),
              let to = groups.firstIndex(where: { $0.contains(target) }), from != to,
              groups[from].contains(where: \.isPinned) == groups[to].contains(where: \.isPinned) else { return }
        if tab.group?.id != target.group?.id {
            if tab.group == nil { moveTabs(groups[from], past: target, after: to > from) }
            return
        }
        let prior = tabs
        let members = groups.remove(at: from)
        groups.insert(members, at: to)
        let ordered = groups.flatMap { $0 }
        tabs = ordered.filter(\.isPinned) + ordered.filter { !$0.isPinned }
        finishTabMove(members, from: prior)
        if members.contains(where: \.isPinned) {
            let byID = Dictionary(PinnedTabs.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            PinnedTabs.entries = tabs.compactMap { $0.pinID.flatMap { byID[$0] } }
            AppDelegate.shared.syncPinnedTabs()
        }
    }

    func moveTabGroup(_ id: UUID, past target: Tab, after: Bool) {
        guard target.group?.id != id else { return }
        moveTabs(tabs.filter { $0.group?.id == id }, past: target, after: after)
    }

    func detachTab(_ tab: Tab, past target: Tab, after: Bool) {
        guard tab.group != nil, let members = tabGroups.first(where: { $0.contains(tab) }) else { return }
        moveTabs(members, past: target, after: after, removingGroup: true)
    }

    /// Place the moving tabs next to a complete group or split tab, keeping those units together.
    private func moveTabs(_ members: [Tab], past target: Tab, after: Bool, removingGroup: Bool = false) {
        guard !members.isEmpty, !members.contains(where: \.isPinned), !target.isPinned else { return }
        let prior = tabs
        let anchors: [Tab]
        if let group = target.group {
            anchors = tabs.filter { $0.group?.id == group.id }
        } else {
            anchors = [target] + (splitPartner(of: target).map { [$0] } ?? [])
        }
        let remaining = tabs.filter { !members.contains($0) }
        let matches: (Tab) -> Bool = { anchors.contains($0) }
        if let index = after ? remaining.lastIndex(where: matches) : remaining.firstIndex(where: matches) {
            tabs = remaining
            tabs.insert(contentsOf: members, at: index + (after ? 1 : 0))
        }
        if removingGroup { for member in members { member.group = nil } }
        if tabs != prior || removingGroup { finishTabMove(members, from: prior) }
    }

    private func finishTabMove(_ members: [Tab], from prior: [Tab]) {
        strip.reload()
        for member in members where !isPrivateWindow {
            if let oldIndex = prior.firstIndex(of: member), tabs.firstIndex(of: member) != oldIndex {
                ExtensionManager.shared.controller.didMoveTab(member, from: oldIndex, in: self)
            }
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

    /// Puts tabs to sleep that haven't been looked at for `age` seconds (pinned ones only in other windows
    /// than the first, or when `includingPinned`).
    func sleepIdleTabs(olderThan age: TimeInterval, includingPinned: Bool = false) {
        let cutoff = Date().addingTimeInterval(-age)
        for tab in tabs where panes[tab] == nil && tab.lastActive < cutoff && tab.canSleep {
            if tab.isPinned && !includingPinned && isPrimaryWindow { continue }
            tab.sleep()
        }
    }

    /// Closes the unpinned tabs to the right of `tab` (its split partner stays).
    func closeTabs(rightOf tab: Tab) {
        let groups = tabGroups
        guard let index = groups.firstIndex(where: { $0.contains(tab) }) else { return }
        for group in groups[(index + 1)...] where !group.contains(where: \.isPinned) {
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

    func restoreSplitPairs(_ pairs: [[Int]], tabs: [Int: Tab]) {
        for pair in pairs where pair.count == 2 {
            if let left = tabs[pair[0]], let right = tabs[pair[1]], left !== right,
               splitPartner(of: left) == nil, splitPartner(of: right) == nil {
                splitPairs.append((left, right))
            }
        }
    }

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
        let group = left.isPinned || right.isPinned ? nil : left.group ?? right.group
        left.group = group
        right.group = group
        arrangeTabGroups()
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

    /// ⌥⌘-click in a split: opens the link in the other pane. False when not side by side.
    func openInOtherPane(_ url: URL, from tab: Tab) -> Bool {
        guard let partner = splitPartner(of: tab) else { return false }
        load(url, in: partner)
        return true
    }

    /// ⌥⌘← / ⌥⌘→: moves focus to the left or right pane.
    func focusPane(left: Bool) {
        guard let activeTab, let pair = splitTabs(for: activeTab) else { return }
        select(left ? pair.left : pair.right)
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
        layoutChanged()
        webContainer.adjustSubviews()
        if visible.count == 2 {
            let midpoint = (webContainer.bounds.width - webContainer.dividerThickness) / 2
            if midpoint > 0 { webContainer.setPosition(midpoint, ofDividerAt: 0) }
        }
    }

    /// Answers a question on a full-tab answer page in the active tab (from the new tab page).
    func answer(_ question: String, about context: Tab?, in tab: Tab) {
        answer(question, about: context.map { [$0] } ?? [], in: tab)
    }

    /// Answers on a full-tab page, about any number of open tabs.
    func answer(_ question: String, about context: [Tab], in tab: Tab) {
        // With AI off, anything that would have gone to Chat is a plain web search.
        guard Prefs.aiEnabled else {
            if let url = WebSearch(question).url { load(url, in: tab) }
            return
        }
        showAnswer(for: WebSearch(question), about: context, in: tab, reuse: false)
    }

    private func showAnswer(for search: WebSearch, about context: [Tab], in tab: Tab, reuse: Bool) {
        select(tab, focus: false)
        if reuse, let view = tab.recentAnswer, view.search.query == search.query {
            view.search = search
            tab.showAnswer(view)
        } else {
            let view = AnswerView(search: search, openLink: { [weak self, weak tab] url in
                self?.openTab(url: url, after: tab, groupWithSource: true)
            })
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
        guard Prefs.aiEnabled else { return }
        if !isAskOpen { toggleAsk(pageContext: tab != nil) }
        askPanel.ask(question, about: tab)
    }

    // MARK: Little Peek

    private var littlePeek: LittlePeekView?

    /// Space-click on a link: the page opens in a card floating over this window (see `LittlePeek`).
    func showLittlePeek(_ url: URL, from source: Tab) {
        littlePeek?.tab.close()
        littlePeek?.dismiss(animated: false)
        guard let content = window?.contentView else { return }
        let view = LittlePeekView(url: url, source: source, controller: self)
        view.onDismiss = { [weak self, weak view] in
            guard let self, self.littlePeek === view else { return }
            self.littlePeek = nil
            self.focusActivePane()
        }
        littlePeek = view
        view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: content.topAnchor),
            view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        content.layoutSubtreeIfNeeded()
        view.present()
    }

    /// Asks each page on screen whether it still responds (see `Tab.checkResponsiveness`).
    func checkResponsiveness() {
        guard let window, window.isVisible, window.occlusionState.contains(.visible) else { return }
        for tab in panes.keys { tab.checkResponsiveness() }
    }

    func tabDidChange(_ tab: Tab) {
        panes[tab]?.updateOverlay()
        if tab.inspect != nil { panes[tab]?.updateInspect() }
        strip.refresh(tab)
        if bar(for: tab) != nil { updateNavBar() }
    }

    // MARK: Navigation bar

    private func updateNavBar() {
        guard let active = activeTab else { return }
        for (tab, bar) in visibleBars { update(bar, for: tab) }
        window?.title = active.title
        applyChromeColors()
        if isAskOpen { askPanel.updateToggle() }
    }

    private func update(_ bar: NavBarView, for tab: Tab) {
        let wv = tab.webView
        bar.back.isEnabled = wv.canGoBack
        bar.forward.isEnabled = wv.canGoForward
        bar.reload.image = (wv.isLoading ? HugeIcon.close : .reload).image(size: 17)
        bar.reload.setAccessibilityLabel(wv.isLoading ? "Stop loading" : "Reload")
        bar.showAddress(tab.url, title: tab.title, result: tab.resultSearch, isChat: tab.answer != nil)
        updateShield(bar, for: tab)
        updatePictureInPictureButton(for: tab)
        // Hidden on the new tab page (it has its own question box) and while the Chat panel is open.
        bar.chat.isHidden = !Prefs.aiEnabled || tab.isBlank || tab.isPeekPage || isAskOpen
        updateAgentsButton(bar)
    }

    // MARK: AI switch and agents

    @objc private func aiSettingsChanged() {
        if !Prefs.aiEnabled && isAskOpen { closeAsk() }
        if !Prefs.aiEnabled { agentsPopover?.close() }
        updateNavBar()
    }

    private var agentsPopover: NSPopover?

    @objc private func refreshAgents() {
        for (_, bar) in visibleBars { updateAgentsButton(bar) }
    }

    private func updateAgentsButton(_ bar: NavBarView) {
        let monitor = AgentMonitor.shared
        let visible = Prefs.aiEnabled && Prefs.showAgents && !isPrivateWindow && !monitor.sessions.isEmpty
        bar.showAgents(visible ? monitor.sessions : [])
    }

    /// The agents popover: what each coding agent on this Mac is doing, updated live.
    @objc func showAgents() {
        guard Prefs.aiEnabled else { return }
        if let agentsPopover, agentsPopover.isShown { agentsPopover.close(); return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = AgentsViewController()
        agentsPopover = popover
        let bar = navBar
        let anchor: NSView = bar.agents.isHidden ? bar.addressPill : bar.agents
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
    }

    /// Something an agent did over MCP in this window, said briefly at the top of the page.
    func announce(_ text: String) {
        toast.show(text, image: HugeIcon.agents.image(size: 14, stroke: 1.7))
    }

    /// The active tab, toolbar and card share the page's header color.
    func applyChromeColors() {
        guard let content = window?.contentView else { return }
        // One page: the page's own color (white included). Chat open or side by side: the neutral gray, like Dia.
        content.effectiveAppearance.performAsCurrentDrawingAppearance {
            let page = activeTab?.isBlank == true ? newTabEdge : Chrome.page
            let color: NSColor? = usesIslands ? nil : (activeTab?.themeColor?.opaque(over: page) ?? page)
            let fill = color ?? Chrome.card
            strip.containerColor = fill
            // The active tab paints this same color. Apply both together to avoid a seam.
            BrowserMotion.setBackground(fill.cgColor, of: card, duration: 0)
            if isSplitVisible {
                // Each pane's toolbar takes its own page's color.
                for (tab, bar) in visibleBars {
                    let page = tab.isBlank ? newTabEdge : Chrome.page
                    let color = tab.themeColor?.opaque(over: page) ?? page
                    BrowserMotion.setBackground(color.cgColor, of: bar, duration: 0)
                    bar.apply(color: color)
                }
            } else {
                mainBar.apply(color: color)
            }
        }
        strip.needsDisplay = true
    }

    /// The new tab page's edge, which the active tab and toolbar take on: black in a private window.
    private var newTabEdge: NSColor { isPrivateWindow ? .black : Chrome.newTabEdge }

    @objc func refreshShield() {
        for (tab, bar) in visibleBars { updateShield(bar, for: tab) }
    }

    private func updateShield(_ bar: NavBarView, for tab: Tab) {
        let host = tab.host
        let on = Prefs.blockerEnabled && !(host.map { Prefs.blockerAllowlist.contains($0) } ?? false)
        bar.setShield(on: on, available: Prefs.blockerEnabled && host != nil)
    }

    func focusActivePane() {
        if let activeTab { panes[activeTab]?.focus() }
    }

    /// ⌘L. With the address bar hidden, the command bar stands in for it, holding the page's address.
    func focusAddress() {
        if isAddressBarHidden {
            commandBar.show(editing: activeTab?.isWebPage == true ? activeTab?.url : nil)
            return
        }
        window?.makeFirstResponder(navBar.address)
    }

    func updatePictureInPictureButton(for tab: Tab) {
        guard let button = bar(for: tab)?.pictureInPicture else { return }
        let title = tab.isPictureInPictureActive ? "Exit Picture in Picture" : "Enter Picture in Picture"
        guard button.toolTip != title || button.isHidden != tab.pictureInPictureFrames.isEmpty else { return }
        button.isHidden = tab.pictureInPictureFrames.isEmpty
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.image = (tab.isPictureInPictureActive ? HugeIcon.pipExit : .pipEnter).image(size: 17)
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
            showAnswer(for: search, about: [], in: tab, reuse: true)
        } else if tab.returnToSearch(search) {
            panes[tab]?.focus()
        } else if let url = search.url {
            load(url, in: tab)
        }
    }

    @objc func goBack() { activeTab?.webView.goBack() }
    @objc func goForward() { activeTab?.webView.goForward() }
    @objc func reloadPage() {
        // ⌘R on a crashed or frozen page does what the banner's Reload does.
        if let tab = activeTab, tab.trouble != nil { tab.recoverPage(); return }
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
        guard Prefs.aiEnabled else { return }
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
        activateLayoutConstraints()
        updateIslands()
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

    // MARK: Hiding the chrome

    /// Shows or hides the tab strip and the address bar. Hiding both leaves only the page, floating on an
    /// even border, and the whole browser stays reachable from the keyboard: ⌘K for tabs and commands,
    /// ⌘L for the address, ⌘J for links.
    func setChrome(tabStrip showStrip: Bool, addressBar showAddress: Bool, animated: Bool = true, announce: Bool = true) {
        guard let window, let content = window.contentView else { return }
        let stripChanged = isTabStripHidden == showStrip
        let addressChanged = isAddressBarHidden == showAddress
        guard stripChanged || addressChanged else { return }
        if addressChanged, !showAddress, let editor = window.firstResponder as? NSView,
           visibleBars.contains(where: { editor.isDescendant(of: $0.bar) }) {
            focusActivePane()
        }
        content.layoutSubtreeIfNeeded()
        isTabStripHidden = !showStrip
        isAddressBarHidden = !showAddress
        Prefs.hideTabStrip = isTabStripHidden
        Prefs.hideAddressBar = isAddressBarHidden
        strip.isHidden = isTabStripHidden
        for kind in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            window.standardWindowButton(kind)?.isHidden = isTabStripHidden
        }
        // The empty toolbar only makes the title bar tall enough for the tabs.
        window.toolbar?.isVisible = !isTabStripHidden
        card.layer?.borderWidth = isTabStripHidden ? 0.5 : 0
        card.layer?.borderColor = NSColor.separatorColor.cgColor
        activateLayoutConstraints()
        updateIslands()
        if animated, BrowserMotion.enabled(for: content) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = BrowserMotion.timing
                context.allowsImplicitAnimation = true
                content.layoutSubtreeIfNeeded()
            }
        }
        strip.needsLayout = true
        updateNavBar()
        refreshExtensionButtons()
        guard announce else { return }
        if isFocusMode {
            toast.show("Focus mode · ⌘\\ to bring the bars back", image: nil)
        } else if stripChanged {
            toast.show(isTabStripHidden ? "Tab bar hidden · ⌥⌘T to show" : "Tab bar shown", image: nil)
        } else {
            toast.show(isAddressBarHidden ? "Address bar hidden · ⌘L still opens it" : "Address bar shown", image: nil)
        }
    }

    /// ⌘\: hides both bars, or brings back whichever are hidden.
    func toggleFocusMode() {
        let anyShown = !isTabStripHidden || !isAddressBarHidden
        setChrome(tabStrip: !anyShown, addressBar: !anyShown)
    }

    func toggleTabStrip() { setChrome(tabStrip: isTabStripHidden, addressBar: !isAddressBarHidden) }
    func toggleAddressBar() { setChrome(tabStrip: !isTabStripHidden, addressBar: isAddressBarHidden) }

    /// ⌥⌘E: Chat floats over the page, or docks as a column beside it.
    func toggleChatFloating() {
        guard let content = window?.contentView else { return }
        content.layoutSubtreeIfNeeded()
        isChatFloating.toggle()
        Prefs.floatingChat = isChatFloating
        askPanel.isFloating = isChatFloating
        activateLayoutConstraints()
        updateIslands()
        if isAskOpen, BrowserMotion.enabled(for: content) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = BrowserMotion.timing
                context.allowsImplicitAnimation = true
                content.layoutSubtreeIfNeeded()
            }
        }
        applyChromeColors()
        updateNavBar()
        if !isAskOpen { toggleAsk(pageContext: true) }
        toast.show(isChatFloating ? "Chat floats over the page" : "Chat docked beside the page", image: nil)
    }

    /// F6 / ⇧F6: moves the keyboard between the address bar, the page and Chat, like other browsers.
    func cycleFocus(backwards: Bool) {
        guard let window else { return }
        enum Stop { case address, page, chat }
        var stops: [Stop] = []
        if !isAddressBarHidden { stops.append(.address) }
        stops.append(.page)
        if isAskOpen { stops.append(.chat) }
        let current: Stop? = {
            guard let responder = window.firstResponder as? NSView else { return nil }
            if askPanel.hasFocus { return .chat }
            if visibleBars.contains(where: { responder.isDescendant(of: $0.bar) }) { return .address }
            return .page
        }()
        let index = current.flatMap { stops.firstIndex(of: $0) } ?? (backwards ? 0 : stops.count - 1)
        switch stops[(index + (backwards ? -1 : 1) + stops.count) % stops.count] {
        case .address: focusAddress()
        case .page: focusActivePane()
        case .chat: askPanel.focusInput()
        }
    }

    /// ⌘J: labels every link and control on screen; typing a label follows it. ⇧ on the last letter (or
    /// ⇧⌘J) opens a link in a background tab instead.
    func showLinkHints(newTab: Bool) {
        guard let tab = activeTab, tab.isWebPage, let window else { return }
        window.makeFirstResponder(tab.webView)
        tab.webView.callAsyncJavaScript(PageScripts.linkHints, arguments: ["newTab": newTab], in: nil,
                                        in: PageScripts.hintsWorld) { [weak self, weak tab] result in
            guard let self, let tab, case .success(let value) = result,
                  let href = value as? String, let url = URL(string: href) else { return }
            self.openTab(url: url, activate: false, after: tab, groupWithSource: true)
            self.toast.show("Opened in background", image: nil)
        }
    }

    // MARK: Page commands

    private lazy var commandBar = CommandBar(controller: self)

    /// ⌘K. Pressing it again closes it.
    func showCommandBar() {
        if commandBar.isVisible { commandBar.hide() } else { commandBar.show() }
    }

    /// A page finished loading: with the Chat panel open on it and the setting on, summarize it.
    func pageDidFinish(_ tab: Tab) {
        guard Prefs.summarizeOnOpen, isAskOpen, tab === activeTab, tab.isWebPage else { return }
        askPanel.summarizeIfNew(tab)
    }

    // MARK: Peek Inspect

    /// ⌥⌘I: Inspect on or off for the tab being worked in. Opening it puts the keyboard in the panel.
    func toggleInspect() {
        guard let tab = activeTab else { return }
        let session = tab.inspectSession
        if session.isOpen {
            session.close()
        } else {
            session.open()
            focusInspect(session)
        }
    }

    /// ⌥⌘J: the console, with the caret in its prompt.
    func showConsole() {
        guard let tab = activeTab else { return }
        tab.inspectSession.focusConsole()
    }

    /// ⇧⌘C: pick an element on the page with the pointer.
    func pickElement() {
        guard let tab = activeTab, tab.isWebPage else { NSSound.beep(); return }
        tab.inspectSession.startPicking()
        window?.makeFirstResponder(tab.webView)
    }

    /// The page's context menu: Inspect on the element under the pointer.
    func inspectElement(at point: CGPoint, in tab: Tab?) {
        guard let tab, tab.isWebPage else { return }
        if activeTab !== tab { select(tab, focus: false) }
        tab.inspectSession.inspectElement(at: point)
    }

    /// ⇧⌥⌘M: the page at a phone's size, or back to the window's size. Remembers the last device.
    func toggleDeviceMode() {
        guard let tab = activeTab else { return }
        let session = tab.inspectSession
        if session.device != nil {
            session.setDevice(nil)
        } else {
            let name = UserDefaults.standard.string(forKey: "inspectDevice")
            session.setDevice(DeviceProfile.all.first { $0.name == name } ?? DeviceProfile.phones[0])
        }
        if let name = session.device?.name, name != "Responsive" { UserDefaults.standard.set(name, forKey: "inspectDevice") }
    }

    func toggleInspectDock() {
        guard let session = activeTab?.inspect, session.isOpen else { return }
        session.setDock(InspectPrefs.dock == .bottom ? .right : .bottom)
    }

    private func focusInspect(_ session: DevToolsSession) {
        DispatchQueue.main.async { [weak self] in
            self?.window?.makeFirstResponder(session.panelWebView)
        }
    }

    var isInspectOpen: Bool { activeTab?.inspect?.isOpen == true }
    var isDeviceModeOn: Bool { activeTab?.inspect?.device != nil }

    func inspectDidChange(for tab: Tab?) {
        guard let tab else { return }
        panes[tab]?.updateInspect()
    }

    func inspectDockDidChange() {
        for pane in panes.values { pane.updateInspect() }
    }

    func showToast(_ text: String, image: NSImage? = nil) { toast.show(text, image: image) }

    func showFind() { activeTab.flatMap { panes[$0] }?.showFind() }
    func findNext(backwards: Bool) { activeTab.flatMap { panes[$0] }?.findNext(backwards: backwards) }

    /// Reader on or off for the active page.
    func toggleReader() {
        guard let tab = activeTab else { return }
        if tab.readerPage != nil { tab.hideReader(); panes[tab]?.focus(); return }
        guard tab.isWebPage else { return }
        let source = tab.webView
        let url = source.url
        tab.webView.evaluateJavaScript(PageScripts.readerArticle, in: nil, in: .defaultClient) { [weak self, weak tab] result in
            guard let self, let tab, self.activeTab === tab, tab.webView === source, source.url == url else { return }
            guard let article = (try? result.get()) as? [String: Any] else {
                let a = NSAlert()
                a.messageText = "Reader isn't available for this page"
                a.informativeText = "Peek couldn't find an article on it."
                if let window = self.window { a.beginSheetModal(for: window) } else { a.runModal() }
                return
            }
            tab.showReader(ReaderView(article: article, tab: tab))
            self.panes[tab]?.focus()
        }
    }

    func printPage() {
        guard let tab = activeTab, tab.isWebPage, let window else { return }
        let info = NSPrintInfo.shared
        info.horizontalPagination = .fit
        info.isVerticallyCentered = false
        let op = tab.webView.printOperation(with: info)
        op.view?.frame = tab.webView.bounds
        op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
    }

    /// Saves the whole page as a PDF.
    func exportPDF() {
        guard let tab = activeTab, tab.isWebPage, let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let name = tab.title.replacingOccurrences(of: "/", with: "-")
        panel.nameFieldStringValue = (name.isEmpty ? "Page" : name) + ".pdf"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            tab.webView.createPDF(configuration: WKPDFConfiguration()) { result in
                do {
                    try result.get().write(to: url, options: .atomic)
                } catch {
                    let alert = NSAlert(error: error)
                    alert.beginSheetModal(for: window)
                }
            }
        }
    }

    func toggleMute() {
        guard let tab = activeTab else { return }
        tab.toggleMute()
        strip.refresh(tab)
    }

    /// A tab dragged out of the strip and dropped on the page: open it side by side with the active tab.
    func dropTabToSplit(_ tab: Tab) {
        guard let activeTab, tab !== activeTab, !tab.isPinned, splitPartner(of: activeTab) !== tab else { return }
        split(activeTab, with: tab)
    }

    func setDropHint(_ on: Bool) {
        activeTab.flatMap { panes[$0] }?.setDropHint(on)
    }

    // MARK: Islands

    /// One of three layouts: Chat open, side by side, or the page filling the container.
    private func activateLayoutConstraints() {
        let wanted = isChatDocked ? askOpenConstraints : (isSplitVisible ? splitConstraints : askClosedConstraints)
        let all = askOpenConstraints + splitConstraints + askClosedConstraints
        NSLayoutConstraint.deactivate(all.filter { c in c.isActive && !wanted.contains { $0 === c } })
        // Side by side, the panes reach up to the tabs: each has its own toolbar. With the address bar
        // hidden, no toolbar at all: the page starts at the card's top.
        let showsMainBar = !isSplitVisible && !isAddressBarHidden
        let top: NSLayoutConstraint = showsMainBar ? webContainerBelowBar : (usesIslands ? webContainerAtTop : webContainerFlush)
        for c in [webContainerBelowBar, webContainerAtTop, webContainerFlush] as [NSLayoutConstraint] where c !== top {
            c.isActive = false
        }
        top.isActive = true
        mainBar.isHidden = !showsMainBar
        if !showsMainBar { mainBar.address.abortEditing() }
        cardBelowStrip.isActive = false
        cardAtWindowTop.isActive = false
        (isTabStripHidden ? cardAtWindowTop : cardBelowStrip).isActive = true
        NSLayoutConstraint.deactivate(isChatFloating ? askDocked : askFloating)
        NSLayoutConstraint.activate(isChatFloating ? askFloating : askDocked)
        NSLayoutConstraint.activate(wanted)
        appliedSplit = isSplitVisible
    }
    /// Whether the constraints last applied were the side-by-side ones.
    private var appliedSplit = false

    /// Rounds the panes, opens the gap between them and outlines them when side by side.
    private func updateIslands() {
        let split = isSplitVisible
        webContainer.gap = split ? Chrome.inset + 2 : 0
        for (tab, pane) in panes {
            pane.setIsland(usesIslands, split: split, active: tab === activeTab, showsBar: split && !isAddressBarHidden)
        }
    }

    /// Moves between the full-page and the side-by-side layouts, animated like opening Chat.
    private func layoutChanged() {
        guard let content = window?.contentView else { return }
        guard appliedSplit != isSplitVisible else { updateIslands(); updateNavBar(); return }
        content.layoutSubtreeIfNeeded()
        activateLayoutConstraints()
        updateIslands()
        if BrowserMotion.enabled(for: content) {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.22
                context.timingFunction = BrowserMotion.timing
                context.allowsImplicitAnimation = true
                content.layoutSubtreeIfNeeded()
            }
        }
        strip.needsLayout = true
        updateNavBar()
        refreshExtensionButtons()
    }

    // MARK: Extensions

    private var toolbarExtensionContexts: [WKWebExtensionContext] {
        guard !isPrivateWindow else { return [] }
        return ExtensionManager.shared.sortedContexts.filter { context in
            let manifest = context.webExtension.manifest
            return ["action", "browser_action", "page_action"].contains { manifest[$0] is [String: Any] }
        }
    }

    @objc func refreshExtensionButtons() {
        let manager = ExtensionManager.shared
        let contexts = toolbarExtensionContexts
        extensionButtons.removeAll()
        // Every toolbar on screen shows the pinned extensions for its own tab; popups anchor to the active one.
        for (tab, bar) in visibleBars {
            bar.extensions.arrangedSubviews.forEach { $0.removeFromSuperview() }
            bar.unpinnedExtensions.isHidden = contexts.allSatisfy { manager.isPinned($0.uniqueIdentifier) }
            for ctx in contexts where manager.isPinned(ctx.uniqueIdentifier) {
                let action = ctx.action(for: tab)
                let b = NavBarView.button(.puzzle, ctx.webExtension.displayName ?? "Extension")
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
                bar.extensions.addArrangedSubview(b)
                if tab === activeTab { extensionButtons[ObjectIdentifier(ctx)] = b }
            }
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
        for context in toolbarExtensionContexts where !manager.isPinned(context.uniqueIdentifier) {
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
            // New tab pages are kept too (as an empty address); Peek's own pages are not.
            let address: String
            if t.isBlank { address = "" } else if let u = t.url { address = u.absoluteString } else { return nil }
            indices[t] = nextIndex
            nextIndex += 1
            return SavedTab(url: address, title: t.title, pinned: t.isPinned, pinID: t.pinID, group: t.group)
        }
        let active = activeTab.flatMap { indices[$0] ?? splitPartner(of: $0).flatMap { indices[$0] } }
            ?? indices.max(by: { $0.key.lastActive < $1.key.lastActive })?.value
            ?? 0
        let pairs = splitPairs.compactMap { pair -> [Int]? in
            guard let left = indices[pair.left], let right = indices[pair.right] else { return nil }
            return [left, right]
        }
        return SavedWindow(tabs: list, space: space, active: active, frame: window.map { NSStringFromRect($0.frame) },
                           askOpen: isAskOpen, splitPairs: pairs.isEmpty ? nil : pairs,
                           tabStripHidden: isTabStripHidden ? true : nil, addressBarHidden: isAddressBarHidden ? true : nil)
    }
}

/// The split view between side-by-side panes: a plain gap instead of a drawn divider when they are islands.
final class IslandSplitView: NSSplitView {
    var gap: CGFloat = 0 { didSet { if gap != oldValue { adjustSubviews() } } }
    override var dividerThickness: CGFloat { gap > 0 ? gap : super.dividerThickness }
    override func drawDivider(in rect: NSRect) { if gap == 0 { super.drawDivider(in: rect) } }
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
    func isPrivate(for context: WKWebExtensionContext) -> Bool { isPrivateWindow }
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
