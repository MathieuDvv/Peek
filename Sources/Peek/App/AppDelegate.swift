import AppKit
import WebKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static var shared: AppDelegate { NSApp.delegate as! AppDelegate }

    private(set) var windows: [BrowserWindowController] = []
    /// Tabs closed this session, newest last (History ▸ Recently Closed, ⇧⌘T).
    private(set) var recentlyClosed: [(url: URL, title: String)] = []
    private var sleepTimer: Timer?
    private var responsivenessTimer: Timer?
    private var memoryPressure: DispatchSourceMemoryPressure?
    private var cleanTimer: Timer?
    private var appearanceObserver: NSKeyValueObservation?
    private let extensionsMenu = NSMenu(title: "Extensions")
    private let bookmarksMenu = NSMenu(title: "Bookmarks")
    private let historyMenu = NSMenu(title: "History")
    private let spacesMenu = NSMenu(title: "Spaces")
    private var pendingOpenURLs: [URL] = []
    private var launched = false
    private var quickPeekOnly = false
    private var quickPeekStatusItem: NSStatusItem?

    var current: BrowserWindowController? {
        (NSApp.keyWindow?.windowController as? BrowserWindowController)
            ?? (NSApp.mainWindow?.windowController as? BrowserWindowController)
            ?? windows.last
    }

    func tabsForSuggestions(from tab: Tab?) -> [Tab] {
        if let tab, tab.isPrivate { return tab.window?.tabs ?? [] }
        return windows.filter { !$0.isPrivateWindow }.flatMap(\.tabs)
    }

    private var sessionURL: URL { Prefs.supportDirectory.appendingPathComponent("session.json") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Prefs.applyTheme()
        // With the "System" theme, follow macOS switching between light and dark.
        appearanceObserver = NSApp.observe(\.effectiveAppearance) { _, _ in
            MainActor.assumeIsolated { Prefs.syncCurrentAppearance() }
        }
        buildMenu()
        ContentBlocker.shared.start()
        ExtensionManager.shared.loadInstalled()
        ExtensionManager.shared.installDefaults()
        restoreSession(applyStartupPreference: true)
        if windows.isEmpty { makeWindow(saved: nil, applyStartupPreference: true) }
        launched = true
        if !pendingOpenURLs.isEmpty { open(pendingOpenURLs); pendingOpenURLs = [] }

        // Auto-clean checks every few minutes; the check itself is a few comparisons.
        cleanTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.autoClean()
                self?.saveSession()
            }
        }
        cleanTimer?.tolerance = 60
        // Idle tabs go to sleep after the time set in Settings; checked every minute.
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sleepIdleTabs() }
        }
        sleepTimer?.tolerance = 20
        // Pages on screen are checked for having stopped responding.
        responsivenessTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.windows.forEach { $0.checkResponsiveness() } }
        }
        responsivenessTimer?.tolerance = 0.5
        watchMemoryPressure()
        QuickPeek.shared.registerHotKey()
        // AI extras start only when switched on in Settings › AI.
        PeekMCP.shared.updateRunning()
        AgentMonitor.shared.updateRunning()
        if !Edition.isLegacy { PeekSync.shared.updateRunning() }
        NSApp.activate()
    }

    /// Set once quitting starts, so windows closing on the way out don't overwrite the saved session.
    private var terminating = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        saveSession()
        History.flush()
        terminating = true
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) { if !terminating { saveSession() } }
    func applicationDidResignActive(_ notification: Notification) { saveSession(); History.flush() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if quickPeekOnly { reopenBrowser(nil) }
        else if !flag && windows.isEmpty { newWindow(nil) }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard launched else { pendingOpenURLs.append(contentsOf: urls); return }
        // Web links arrive one Apple event per link, so a batch opened from another app shows up as a
        // run of separate calls. Gather them briefly and open them together.
        let first = incomingURLs.isEmpty
        incomingURLs.append(contentsOf: urls)
        guard first else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [self] in
            let batch = incomingURLs
            incomingURLs = []
            open(batch)
        }
    }

    /// Links handed over by other apps in the last moment, opened together as one batch.
    private var incomingURLs: [URL] = []

    private func open(_ urls: [URL]) {
        // A single link from another app opens in the Quick Peek panel (⌘O moves it into a tab), when on.
        // Batches and files go straight to tabs.
        if Prefs.linksInQuickPeek, urls.count == 1, let url = urls.first, !url.isFileURL {
            QuickPeek.shared.present(url)
            NSApp.activate()
            return
        }
        let remaining = urls
        restoreBrowserIfNeeded()
        let w = current.flatMap { $0.isPrivateWindow ? nil : $0 } ?? makeWindow(saved: nil, blank: false)
        w.openTabs(urls: remaining)
        w.showWindow(nil)
        NSApp.activate()
    }

    // MARK: Page commands

    @objc func find(_ sender: Any?) { current?.showFind() }
    @objc func findNext(_ sender: Any?) { current?.findNext(backwards: false) }
    @objc func findPrevious(_ sender: Any?) { current?.findNext(backwards: true) }
    @objc func toggleReader(_ sender: Any?) { current?.toggleReader() }
    @objc func printPage(_ sender: Any?) { current?.printPage() }
    @objc func exportPDF(_ sender: Any?) { current?.exportPDF() }
    @objc func toggleMute(_ sender: Any?) { current?.toggleMute() }
    @objc func closeTabsToRight(_ sender: Any?) { if let c = current, let t = c.activeTab { c.closeTabs(rightOf: t) } }
    @objc func focusLeftPane(_ sender: Any?) { current?.focusPane(left: true) }
    @objc func focusRightPane(_ sender: Any?) { current?.focusPane(left: false) }
    @objc func showCommandBar(_ sender: Any?) { current?.showCommandBar() }
    @objc func toggleFocusMode(_ sender: Any?) { current?.toggleFocusMode() }
    @objc func toggleTabStrip(_ sender: Any?) { current?.toggleTabStrip() }
    @objc func toggleAddressBar(_ sender: Any?) { current?.toggleAddressBar() }
    @objc func toggleChatFloating(_ sender: Any?) { current?.toggleChatFloating() }
    @objc func linkHints(_ sender: Any?) { current?.showLinkHints(newTab: false) }
    @objc func linkHintsInBackground(_ sender: Any?) { current?.showLinkHints(newTab: true) }
    @objc func cycleFocus(_ sender: Any?) { current?.cycleFocus(backwards: false) }
    @objc func cycleFocusBackwards(_ sender: Any?) { current?.cycleFocus(backwards: true) }
    @objc func showQuickPeek(_ sender: Any?) { QuickPeek.shared.toggle() }
    @objc func showAgents(_ sender: Any?) { current?.showAgents() }

    private weak var aiMenu: NSMenu?
    private static let aiActions: Set<Selector> = [#selector(ask(_:)), #selector(askPage(_:)),
                                                   #selector(toggleChatFloating(_:)), #selector(showAgents(_:))]

    /// With AI off, its menu items are gone (their shortcuts too).
    @objc private func updateAIMenu() {
        for entry in aiMenu?.items ?? [] {
            if entry.representedObject as? String == "ai" { entry.isHidden = !Prefs.aiEnabled }
            if let action = entry.action, Self.aiActions.contains(action) {
                entry.isHidden = !Prefs.aiEnabled || (action == #selector(showAgents(_:)) && !Prefs.showAgents)
            }
        }
    }

    // MARK: Quick Peek in the menu bar

    @objc func quitBrowser(_ sender: Any?) {
        guard !quickPeekOnly else { return }
        saveSession()
        History.flush()
        quickPeekOnly = true
        for controller in windows { controller.window?.close() }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = .newTabMark ?? NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)
        item.button?.setAccessibilityLabel("Quick Peek")
        item.button?.toolTip = "Quick Peek"
        let menu = NSMenu()
        menu.addItem(self.item("Quick Peek…", #selector(showQuickPeek(_:)), ""))
        menu.addItem(self.item("Reopen Peek", #selector(reopenBrowser(_:)), ""))
        menu.addItem(.separator())
        menu.addItem(self.item("Quit Peek Completely", #selector(quitCompletely(_:)), ""))
        item.menu = menu
        quickPeekStatusItem = item
        NSApp.setActivationPolicy(.accessory)
    }

    @objc func quitCompletely(_ sender: Any?) { NSApp.terminate(nil) }

    @objc func reopenBrowser(_ sender: Any?) {
        restoreBrowserIfNeeded()
        if let browser = current { browser.showWindow(nil) }
        else { newWindow(nil) }
        NSApp.activate()
    }

    private func restoreBrowserIfNeeded() {
        guard quickPeekOnly else { return }
        NSApp.setActivationPolicy(.regular)
        // Keep the saved session intact as the individual windows restore.
        restoreSession()
        quickPeekOnly = false
        if let item = quickPeekStatusItem { NSStatusBar.system.removeStatusItem(item) }
        quickPeekStatusItem = nil
    }

    // MARK: Windows

    @discardableResult
    private func makeWindow(saved: SavedWindow?, blank: Bool = true, isPrivate: Bool = false,
                            applyStartupPreference: Bool = false) -> BrowserWindowController {
        let w = BrowserWindowController(saved: saved, isPrivate: isPrivate, applyStartupPreference: applyStartupPreference)
        windows.append(w)
        if let last = windows.dropLast().last?.window, saved == nil {
            w.window?.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 24, y: last.frame.maxY - 24))
        }
        w.showWindow(nil)
        return w
    }

    @objc func newWindow(_ sender: Any?) { makeWindow(saved: nil) }
    @objc func newPrivateWindow(_ sender: Any?) { makeWindow(saved: nil, isPrivate: true) }

    /// The window links and new tabs go to: the current one, but never a private window unless it's in front.
    var browsingWindow: BrowserWindowController {
        restoreBrowserIfNeeded()
        if let c = current, !c.isPrivateWindow || NSApp.keyWindow === c.window { return c }
        return windows.last(where: { !$0.isPrivateWindow }) ?? makeWindow(saved: nil)
    }

    // MARK: Memory

    private func sleepIdleTabs() {
        let minutes = Prefs.sleepMinutes
        guard minutes > 0 else { return }
        for w in windows { w.sleepIdleTabs(olderThan: TimeInterval(minutes) * 60) }
    }

    /// When macOS runs low on memory: sleep background tabs now (all of them when it's critical) and drop caches.
    private func watchMemoryPressure() {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self, weak source] in
            MainActor.assumeIsolated {
                guard let self, let event = source?.data else { return }
                let critical = event.contains(.critical)
                for w in self.windows {
                    w.sleepIdleTabs(olderThan: critical ? 0 : 120, includingPinned: critical)
                }
                URLCache.shared.removeAllCachedResponses()
                Tab.trimFaviconCache()
                Suggestions.trimCaches()
            }
        }
        source.activate()
        memoryPressure = source
    }

    func rememberClosed(url: URL, title: String) {
        recentlyClosed.removeAll { $0.url == url }
        recentlyClosed.append((url, title))
        if recentlyClosed.count > 25 { recentlyClosed.removeFirst(recentlyClosed.count - 25) }
    }

    @objc private func reopenClosed(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        recentlyClosed.removeAll { $0.url == url }
        browsingWindow.openTab(url: url)
    }

    /// Registers a window created elsewhere (for example by an extension).
    func adopt(_ w: BrowserWindowController) {
        windows.append(w)
        w.showWindow(nil)
    }

    func windowClosed(_ w: BrowserWindowController) {
        let wasPrimary = windows.first(where: { !$0.isPrivateWindow }) === w
        windows.removeAll { $0 === w }
        if wasPrimary && !terminating && !quickPeekOnly { windows.first(where: { !$0.isPrivateWindow })?.syncPinnedTabs() }
        if !terminating { saveSession() }
    }

    private func autoClean() {
        let hours = Prefs.autoCleanHours
        guard hours > 0 else { return }
        for w in windows { w.cleanStaleTabs(olderThan: TimeInterval(hours) * 3600) }
    }

    // MARK: Session

    func syncPinnedTabs() {
        for window in windows { window.syncPinnedTabs() }
        saveSession()
    }

    func saveSession() {
        guard !quickPeekOnly else { return }
        // Private windows leave nothing behind.
        let regular = windows.filter { !$0.isPrivateWindow }
        let front = current.flatMap { regular.contains($0) ? $0 : nil } ?? regular.last
        let snapshots = regular.map { window in
            var snapshot = window.saved
            snapshot.wasFrontmost = window === front ? true : nil
            return snapshot
        }
        let data = try? JSONEncoder().encode(snapshots)
        try? data?.write(to: sessionURL, options: .atomic)
    }

    private func restoreSession(applyStartupPreference: Bool = false) {
        guard let data = try? Data(contentsOf: sessionURL),
              var saved = try? JSONDecoder().decode([SavedWindow].self, from: data) else { return }
        PinnedTabs.migrate(&saved)
        let restorable = saved.filter { !$0.tabs.isEmpty }
        var frontIndex = restorable.lastIndex { $0.wasFrontmost == true } ?? restorable.indices.last
        if applyStartupPreference, Prefs.startingTab == .custom, let url = Prefs.startingTabURL?.absoluteString {
            func containsCustomTab(_ window: SavedWindow) -> Bool { window.tabs.contains { $0.url == url } }
            if let index = frontIndex, !containsCustomTab(restorable[index]) {
                frontIndex = restorable.lastIndex(where: containsCustomTab) ?? index
            }
        }
        var front: BrowserWindowController?
        for (index, snapshot) in restorable.enumerated() {
            let window = makeWindow(saved: snapshot, applyStartupPreference: applyStartupPreference && index == frontIndex)
            if index == frontIndex { front = window }
        }
        front?.showWindow(nil)
    }

    // MARK: Menu actions

    @objc func newTab(_ sender: Any?) { (current ?? makeWindow(saved: nil)).newTab() }
    @objc func closeTab(_ sender: Any?) {
        if let panel = NSApp.keyWindow as? ResultPanel { panel.close(); return }
        if let w = NSApp.keyWindow, !(w.windowController is BrowserWindowController) { w.performClose(nil); return }
        if let c = current, let t = c.activeTab { c.closeTabGroup(containing: t) }
    }
    @objc func closeWindow(_ sender: Any?) {
        if let panel = NSApp.keyWindow as? ResultPanel { panel.close() }
        else { NSApp.keyWindow?.performClose(nil) }
    }
    @objc func reopenClosedTab(_ sender: Any?) {
        guard let closed = recentlyClosed.popLast() else { return }
        browsingWindow.openTab(url: closed.url)
    }
    @objc func openLocation(_ sender: Any?) { current?.focusAddress() }
    @objc func reload(_ sender: Any?) {
        if let panel = NSApp.keyWindow as? ResultPanel { panel.navigate("r") }
        else { current?.reloadPage() }
    }
    @objc func hardReload(_ sender: Any?) { current?.activeTab?.webView.reloadFromOrigin() }
    @objc func goBack(_ sender: Any?) {
        if let panel = NSApp.keyWindow as? ResultPanel { panel.navigate("[") }
        else { current?.goBack() }
    }

    @objc func goForward(_ sender: Any?) {
        if let panel = NSApp.keyWindow as? ResultPanel { panel.navigate("]") }
        else { current?.goForward() }
    }
    @objc func nextTab(_ sender: Any?) { current?.selectAdjacentTab(1) }
    @objc func previousTab(_ sender: Any?) { current?.selectAdjacentTab(-1) }
    @objc func selectTabNumber(_ sender: NSMenuItem) { current?.selectTab(at: sender.tag) }
    @objc func togglePin(_ sender: Any?) { if let c = current, let t = c.activeTab { c.togglePinTabGroup(containing: t) } }
    @objc func splitTab(_ sender: Any?) { if let c = current, let t = c.activeTab { c.split(t) } }
    @objc func unsplitTab(_ sender: Any?) { if let c = current, let t = c.activeTab { c.unsplit(t) } }
    @objc func cleanUpTabs(_ sender: Any?) { current?.closeUnpinnedTabs(except: current?.activeTab) }
    @objc func ask(_ sender: Any?) { current?.toggleAsk(pageContext: false) }
    @objc func askPage(_ sender: Any?) { current?.toggleAsk(pageContext: true) }
    @objc func pictureInPicture(_ sender: Any?) { current?.togglePictureInPicture() }
    @objc private func toggleBookmark(_ sender: Any?) {
        guard let tab = current?.activeTab, let url = tab.url, Bookmarks.supports(url) else { return }
        Bookmarks.toggle(url, title: tab.title)
    }

    @objc private func openBookmark(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        let browser = current ?? makeWindow(saved: nil)
        if let tab = browser.activeTab { browser.load(url, in: tab) }
    }
    @objc func toggleBlockerForSite(_ sender: Any?) { current?.toggleBlockerForSite() }
    @objc func zoomIn(_ sender: Any?) { if let wv = current?.activeTab?.webView { wv.pageZoom = min(wv.pageZoom + 0.1, 3) } }
    @objc func zoomOut(_ sender: Any?) { if let wv = current?.activeTab?.webView { wv.pageZoom = max(wv.pageZoom - 0.1, 0.3) } }
    @objc func zoomReset(_ sender: Any?) { current?.activeTab?.webView.pageZoom = 1 }
    @objc func toggleInspect(_ sender: Any?) { current?.toggleInspect() }
    @objc func showConsole(_ sender: Any?) { current?.showConsole() }
    @objc func pickElement(_ sender: Any?) { current?.pickElement() }
    @objc func toggleDeviceMode(_ sender: Any?) { current?.toggleDeviceMode() }
    @objc func toggleInspectDock(_ sender: Any?) { current?.toggleInspectDock() }

    /// Settings open in a tab: an existing Settings tab is brought forward, otherwise a new tab opens.
    @objc func showSettings(_ sender: Any?) {
        for w in windows {
            if let tab = w.tabs.first(where: { $0.settingsPage != nil }) {
                w.select(tab)
                w.showWindow(nil)
                return
            }
        }
        let w = current ?? makeWindow(saved: nil)
        let tab = w.openTab(url: nil)
        tab.showSettings(SettingsView())
        w.select(tab, focus: false)
        w.showWindow(nil)
    }

    /// History opens in a tab: an existing History tab is brought forward, otherwise the blank active tab
    /// or a new tab shows it.
    @objc func showHistory(_ sender: Any?) {
        for w in windows {
            if let tab = w.tabs.first(where: { $0.historyPage != nil }) {
                w.select(tab)
                w.showWindow(nil)
                return
            }
        }
        let w = current ?? makeWindow(saved: nil)
        let tab = w.activeTab.flatMap { $0.isBlank ? $0 : nil } ?? w.openTab(url: nil)
        tab.showHistory(HistoryView())
        w.select(tab, focus: false)
        w.showWindow(nil)
        w.focusActivePane()
    }

    @objc private func openHistoryItem(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        let browser = current ?? makeWindow(saved: nil)
        if let tab = browser.activeTab, tab.isBlank { browser.load(url, in: tab) } else { browser.openTab(url: url) }
    }

    @objc func installFromStore(_ sender: Any?) {
        let a = NSAlert()
        a.messageText = "Install from the Chrome Web Store"
        a.informativeText = "Paste the extension's Chrome Web Store link or its ID."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        if let u = current?.activeTab?.url?.absoluteString, ExtensionManager.storeID(from: u) != nil {
            field.stringValue = u
        }
        field.placeholderString = "https://chromewebstore.google.com/detail/…"
        a.accessoryView = field
        a.addButton(withTitle: "Install")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let input = field.stringValue
        Task { @MainActor in
            do { try await ExtensionManager.shared.installFromStore(input) }
            catch { Self.show(error, title: "Couldn't install the extension") }
        }
    }

    @objc func loadUnpacked(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose an unpacked extension folder (the one with manifest.json)."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { @MainActor in
            do { try await ExtensionManager.shared.installUnpacked(url) }
            catch { Self.show(error, title: "Couldn't load the extension") }
        }
    }

    @objc private func extensionToggle(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        Task { @MainActor in
            do { try await ExtensionManager.shared.setEnabled(id, !(sender.state == .on)) }
            catch { Self.show(error, title: "Couldn't load the extension") }
        }
    }
    @objc private func extensionOptions(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        ExtensionManager.shared.openOptions(id)
    }
    @objc private func extensionPin(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        ExtensionManager.shared.togglePin(id)
    }
    @objc private func extensionRemove(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        let a = NSAlert()
        a.messageText = "Remove \(sender.menu?.title ?? "this extension")?"
        a.informativeText = "Its files and saved data are deleted."
        a.addButton(withTitle: "Remove")
        a.addButton(withTitle: "Cancel")
        if a.runModal() == .alertFirstButtonReturn { ExtensionManager.shared.remove(id) }
    }

    static func show(_ error: Error, title: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = error.localizedDescription
        a.runModal()
    }

    // MARK: Menu bar

    /// Rebuilt when Spaces change or another window comes forward, so ⌃1…⌃9 always match.
    @objc func rebuildSpacesMenu() {
        let menu = spacesMenu
        menu.removeAllItems()
        let current = current?.currentSpace?.id
        for (i, sp) in Spaces.all.enumerated() {
            let entry = item(sp.name, #selector(pickSpace(_:)), i < 9 ? "\(i + 1)" : "", .control)
            entry.representedObject = sp.id
            entry.state = sp.id == current ? .on : .off
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        menu.addItem(item("New Space…", #selector(newSpace(_:)), ""))
        menu.addItem(item("Rename Space…", #selector(renameSpace(_:)), ""))
        let delete = item("Delete Space…", #selector(deleteSpace(_:)), "")
        delete.isEnabled = Spaces.all.count > 1
        menu.addItem(delete)
    }

    @objc private func pickSpace(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        browsingWindow.switchSpace(to: id)
    }
    @objc private func newSpace(_ sender: Any?) { browsingWindow.promptNewSpace() }
    @objc private func renameSpace(_ sender: Any?) { browsingWindow.renameCurrentSpace() }
    @objc private func deleteSpace(_ sender: Any?) { browsingWindow.deleteCurrentSpace() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === spacesMenu { rebuildSpacesMenu(); return }
        if menu === historyMenu {
            menu.removeAllItems()
            menu.addItem(item("Back", #selector(goBack(_:)), "["))
            menu.addItem(item("Forward", #selector(goForward(_:)), "]"))
            menu.addItem(.separator())
            menu.addItem(item("Show All History", #selector(showHistory(_:)), "y"))
            menu.addItem(item("Reopen Closed Tab", #selector(reopenClosedTab(_:)), "t", [.command, .shift]))
            if !recentlyClosed.isEmpty {
                let closedMenu = NSMenu(title: "Recently Closed")
                for closed in recentlyClosed.reversed() {
                    let name = closed.title.isEmpty ? Suggestions.trimmed(closed.url) : closed.title
                    let link = item(name.count > 60 ? String(name.prefix(59)) + "…" : name, #selector(reopenClosed(_:)), "")
                    link.representedObject = closed.url
                    link.toolTip = closed.url.absoluteString
                    closedMenu.addItem(link)
                }
                let closedItem = NSMenuItem(title: "Recently Closed", action: nil, keyEquivalent: "")
                closedItem.submenu = closedMenu
                menu.addItem(closedItem)
            }
            let recent = History.entries.lazy.filter { $0.query == nil }.prefix(12)
            if !recent.isEmpty {
                menu.addItem(.separator())
                let header = NSMenuItem(title: "Recently Visited", action: nil, keyEquivalent: "")
                header.isEnabled = false
                menu.addItem(header)
            }
            for e in recent {
                let name = e.title.isEmpty ? Suggestions.trimmed(e.url) : e.title
                let link = item(name.count > 60 ? String(name.prefix(59)) + "…" : name, #selector(openHistoryItem(_:)), "")
                link.representedObject = e.url
                link.toolTip = e.url.absoluteString
                link.image = e.url.host.flatMap { Tab.cachedFavicon(for: $0) }.map { img in
                    let i = img.copy() as! NSImage
                    i.size = NSSize(width: 16, height: 16)
                    return i
                }
                menu.addItem(link)
            }
            return
        }
        if menu === bookmarksMenu {
            menu.removeAllItems()
            let entries = Bookmarks.entries
            let url = current?.activeTab?.url
            let saved = entries.contains { $0.url == url }
            menu.addItem(item(saved ? "Remove Bookmark for This Page" : "Bookmark This Page",
                              #selector(toggleBookmark(_:)), "d", [.command, .shift]))
            if !entries.isEmpty { menu.addItem(.separator()) }
            for entry in entries {
                let link = item(entry.title, #selector(openBookmark(_:)), "")
                link.representedObject = entry.url
                menu.addItem(link)
            }
            return
        }
        guard menu === extensionsMenu else { return }
        menu.removeAllItems()
        menu.addItem(item("Install from Chrome Web Store…", #selector(installFromStore(_:)), ""))
        menu.addItem(item("Load Unpacked Extension…", #selector(loadUnpacked(_:)), ""))
        let installed = ExtensionManager.shared.installed
        if !installed.isEmpty { menu.addItem(.separator()) }
        for ext in installed {
            let sub = NSMenu(title: ext.name)
            let toggle = NSMenuItem(title: "Enabled", action: #selector(extensionToggle(_:)), keyEquivalent: "")
            toggle.state = ext.enabled ? .on : .off
            let options = NSMenuItem(title: "Options…", action: #selector(extensionOptions(_:)), keyEquivalent: "")
            let pinned = ExtensionManager.shared.isPinned(ext.id)
            let pin = NSMenuItem(title: pinned ? "Unpin from Toolbar" : "Pin to Toolbar",
                                 action: #selector(extensionPin(_:)), keyEquivalent: "")
            let remove = NSMenuItem(title: "Remove…", action: #selector(extensionRemove(_:)), keyEquivalent: "")
            for i in [toggle, pin, options, remove] { i.target = self; i.representedObject = ext.id; sub.addItem(i) }
            options.isEnabled = ExtensionManager.shared.hasOptions(ext.id)
            let parent = NSMenuItem(title: ext.name, action: nil, keyEquivalent: "")
            if let errors = ExtensionManager.shared.loadErrors[ext.id] { parent.toolTip = errors }
            parent.submenu = sub
            menu.addItem(parent)
        }
    }

    private func item(_ title: String, _ action: Selector, _ key: String, _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.keyEquivalentModifierMask = mods
        i.target = self
        return i
    }

    private func buildMenu() {
        let main = NSMenu()

        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Peek", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(item("Settings…", #selector(showSettings(_:)), ","))
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Peek", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(.separator())
        appMenu.addItem(item("Quit Peek", #selector(quitBrowser(_:)), "q"))
        appMenu.addItem(item("Quit Peek Completely", #selector(quitCompletely(_:)), ""))

        let file = NSMenu(title: "File")
        file.addItem(item("New Tab", #selector(newTab(_:)), "t"))
        file.addItem(item("New Window", #selector(newWindow(_:)), "n"))
        file.addItem(item("New Private Window", #selector(newPrivateWindow(_:)), "n", [.command, .shift]))
        file.addItem(item("Open Location", #selector(openLocation(_:)), "l"))
        file.addItem(.separator())
        file.addItem(item("Reopen Closed Tab", #selector(reopenClosedTab(_:)), "t", [.command, .shift]))
        file.addItem(item("Close Tab", #selector(closeTab(_:)), "w"))
        file.addItem(item("Close Window", #selector(closeWindow(_:)), "w", [.command, .shift]))
        file.addItem(.separator())
        file.addItem(item("Export as PDF…", #selector(exportPDF(_:)), ""))
        file.addItem(item("Print…", #selector(printPage(_:)), "p"))

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(.separator())
        let findMenu = NSMenu(title: "Find")
        findMenu.addItem(item("Find…", #selector(find(_:)), "f"))
        findMenu.addItem(item("Find Next", #selector(findNext(_:)), "g"))
        findMenu.addItem(item("Find Previous", #selector(findPrevious(_:)), "g", [.command, .shift]))
        let findItem = NSMenuItem(title: "Find", action: nil, keyEquivalent: "")
        findItem.submenu = findMenu
        edit.addItem(findItem)

        let view = NSMenu(title: "View")
        view.addItem(item("Reload Page", #selector(reload(_:)), "r"))
        view.addItem(item("Reload Without Cache", #selector(hardReload(_:)), "r", [.command, .shift]))
        view.addItem(item("Show Reader", #selector(toggleReader(_:)), "r", [.command, .option]))
        view.addItem(item("Command Bar", #selector(showCommandBar(_:)), "k"))
        view.addItem(.separator())
        view.addItem(item("Focus Mode", #selector(toggleFocusMode(_:)), "\\"))
        view.addItem(item("Hide Tab Bar", #selector(toggleTabStrip(_:)), "t", [.command, .option]))
        view.addItem(item("Hide Address Bar", #selector(toggleAddressBar(_:)), "l", [.command, .option]))
        view.addItem(item("Follow Link…", #selector(linkHints(_:)), "j"))
        view.addItem(item("Open Link in Background…", #selector(linkHintsInBackground(_:)), "j", [.command, .shift]))
        let f6 = String(Character(UnicodeScalar(NSF6FunctionKey)!))
        view.addItem(item("Move Focus Forward", #selector(cycleFocus(_:)), f6, []))
        view.addItem(item("Move Focus Backward", #selector(cycleFocusBackwards(_:)), f6, [.shift]))
        view.addItem(item("Quick Peek", #selector(showQuickPeek(_:)), ""))
        view.addItem(.separator())
        view.addItem(item("Zoom In", #selector(zoomIn(_:)), "+"))
        view.addItem(item("Zoom Out", #selector(zoomOut(_:)), "-"))
        view.addItem(item("Actual Size", #selector(zoomReset(_:)), "0"))
        view.addItem(item("Toggle Picture in Picture", #selector(pictureInPicture(_:)), "p", [.command, .option]))
        let aiSeparator = NSMenuItem.separator()
        aiSeparator.representedObject = "ai"
        view.addItem(aiSeparator)
        view.addItem(item("Ask", #selector(ask(_:)), "e"))
        view.addItem(item("Ask on This Page", #selector(askPage(_:)), "e", [.command, .shift]))
        view.addItem(item("Float Chat", #selector(toggleChatFloating(_:)), "e", [.command, .option]))
        view.addItem(item("Show Agents", #selector(showAgents(_:)), ""))
        aiMenu = view
        updateAIMenu()
        NotificationCenter.default.addObserver(self, selector: #selector(updateAIMenu), name: .aiSettingsDidChange, object: nil)
        view.addItem(.separator())
        view.addItem(item("Toggle Blocker for This Site", #selector(toggleBlockerForSite(_:)), "b", [.command, .shift]))
        view.addItem(.separator())
        let fs = NSMenuItem(title: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        fs.keyEquivalentModifierMask = [.command, .control]
        view.addItem(fs)

        // Filled in when opened (recent pages); the shortcuts must work before that.
        historyMenu.delegate = self
        historyMenu.addItem(item("Back", #selector(goBack(_:)), "["))
        historyMenu.addItem(item("Forward", #selector(goForward(_:)), "]"))
        historyMenu.addItem(.separator())
        historyMenu.addItem(item("Show All History", #selector(showHistory(_:)), "y"))

        let tabs = NSMenu(title: "Tabs")
        tabs.addItem(item("Pin Tab", #selector(togglePin(_:)), "d"))
        tabs.addItem(item("Split with New Tab", #selector(splitTab(_:)), "s", [.command, .option]))
        tabs.addItem(item("Exit Split View", #selector(unsplitTab(_:)), "s", [.command, .option, .shift]))
        tabs.addItem(item("Clean Up Unpinned Tabs", #selector(cleanUpTabs(_:)), "k", [.command, .shift]))
        tabs.addItem(item("Close Tabs to the Right", #selector(closeTabsToRight(_:)), ""))
        tabs.addItem(item("Mute Tab", #selector(toggleMute(_:)), "m", [.command, .shift]))
        tabs.addItem(.separator())
        tabs.addItem(item("Focus Left Pane", #selector(focusLeftPane(_:)), String(Character(UnicodeScalar(NSLeftArrowFunctionKey)!)), [.command, .option]))
        tabs.addItem(item("Focus Right Pane", #selector(focusRightPane(_:)), String(Character(UnicodeScalar(NSRightArrowFunctionKey)!)), [.command, .option]))
        tabs.addItem(.separator())
        tabs.addItem(item("Next Tab", #selector(nextTab(_:)), "]", [.command, .shift]))
        tabs.addItem(item("Previous Tab", #selector(previousTab(_:)), "[", [.command, .shift]))
        let ctrlTab = item("Next Tab", #selector(nextTab(_:)), "\t", .control)
        ctrlTab.isHidden = true
        ctrlTab.allowsKeyEquivalentWhenHidden = true
        tabs.addItem(ctrlTab)
        let ctrlShiftTab = item("Previous Tab", #selector(previousTab(_:)), "\t", [.control, .shift])
        ctrlShiftTab.isHidden = true
        ctrlShiftTab.allowsKeyEquivalentWhenHidden = true
        tabs.addItem(ctrlShiftTab)
        tabs.addItem(.separator())
        for n in 1...9 {
            let i = item(n == 9 ? "Last Tab" : "Tab \(n)", #selector(selectTabNumber(_:)), "\(n)")
            i.tag = n - 1
            tabs.addItem(i)
        }

        extensionsMenu.delegate = self
        bookmarksMenu.delegate = self
        bookmarksMenu.addItem(item("Bookmark This Page", #selector(toggleBookmark(_:)), "d", [.command, .shift]))

        spacesMenu.delegate = self
        spacesMenu.autoenablesItems = false
        rebuildSpacesMenu()
        NotificationCenter.default.addObserver(self, selector: #selector(rebuildSpacesMenu), name: .spacesDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(rebuildSpacesMenu), name: NSWindow.didBecomeKeyNotification, object: nil)

        let develop = NSMenu(title: "Develop")
        develop.addItem(item("Show Inspect", #selector(toggleInspect(_:)), "i", [.command, .option]))
        develop.addItem(item("Console", #selector(showConsole(_:)), "j", [.command, .option]))
        develop.addItem(item("Select Element", #selector(pickElement(_:)), "c", [.command, .shift]))
        develop.addItem(item("Device Mode", #selector(toggleDeviceMode(_:)), "m", [.command, .option, .shift]))
        develop.addItem(.separator())
        develop.addItem(item("Dock Inspect to the Right", #selector(toggleInspectDock(_:)), ""))
        develop.addItem(item("Reload Without Cache", #selector(hardReload(_:)), ""))

        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
        NSApp.windowsMenu = window

        for (title, menu) in [("Peek", appMenu), ("File", file), ("Edit", edit), ("View", view), ("History", historyMenu),
                              ("Bookmarks", bookmarksMenu),
                              ("Tabs", tabs), ("Spaces", spacesMenu), ("Extensions", extensionsMenu), ("Develop", develop), ("Window", window)] {
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = menu
            main.addItem(top)
        }
        NSApp.mainMenu = main
    }
}

extension AppDelegate: NSMenuItemValidation {
    /// Keeps the View menu's toggles named for what they'll do in the current window.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if let action = item.action, Self.aiActions.contains(action), !Prefs.aiEnabled { return false }
        guard let controller = current else { return true }
        switch item.action {
        case #selector(toggleFocusMode(_:)):
            item.title = controller.isFocusMode ? "Exit Focus Mode" : "Focus Mode"
        case #selector(toggleTabStrip(_:)):
            item.title = controller.isTabStripHidden ? "Show Tab Bar" : "Hide Tab Bar"
        case #selector(toggleAddressBar(_:)):
            item.title = controller.isAddressBarHidden ? "Show Address Bar" : "Hide Address Bar"
        case #selector(toggleChatFloating(_:)):
            item.title = controller.isChatFloating ? "Dock Chat" : "Float Chat"
        case #selector(toggleInspect(_:)):
            item.title = controller.isInspectOpen ? "Hide Inspect" : "Show Inspect"
        case #selector(toggleDeviceMode(_:)):
            item.state = controller.isDeviceModeOn ? .on : .off
        case #selector(toggleInspectDock(_:)):
            item.title = InspectPrefs.dock == .bottom ? "Dock Inspect to the Right" : "Dock Inspect to the Bottom"
            return controller.isInspectOpen
        default:
            break
        }
        return true
    }
}
