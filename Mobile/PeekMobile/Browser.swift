import Observation
import SwiftUI
import UIKit

/// How the phone's front tab relates to the Mac.
enum LinkMode: Equatable {
    /// On its own (it may still be linked to a Mac tab, which the dot shows).
    case solo
    /// The phone shows what the Mac shows, and scrolls with it.
    case following
    /// The person scrolled the phone: now the Mac scrolls with the phone.
    case leading
}

@Observable
final class Browser {
    /// Two sets of tabs: everyday ones, which can sync, and private ones, which never do.
    private var normalTabs: [PageTab] = []
    private static let tabsKey = "openTabs"
    private static let activeTabKey = "activeTab"
    private struct SavedTab: Codable {
        let id: UUID
        let url: URL?
        let title: String
    }
    private var privateTabs: [PageTab] = []
    private var normalActive: UUID
    private var privateActive: UUID?
    private(set) var isPrivate = false
    private(set) var mode: LinkMode = .solo
    /// The conversation in the Ask sheet, while it's open.
    var ask: AskSession?
    let sync = SyncLink()
    let extensions = MobileExtensions.shared
    let history = MobileHistory.shared
    let downloads = Downloads.shared
    var allTabs: [PageTab] { normalTabs + privateTabs }
    var everydayTabs: [PageTab] { normalTabs }
    var everydayActive: PageTab? { normalTabs.first { $0.id == normalActive } }

    /// The tabs of the side you're on.
    private(set) var tabs: [PageTab] {
        get { isPrivate ? privateTabs : normalTabs }
        set { if isPrivate { privateTabs = newValue } else { normalTabs = newValue } }
    }

    private(set) var activeID: UUID {
        get { isPrivate ? (privateActive ?? privateTabs.first?.id ?? normalActive) : normalActive }
        set { if isPrivate { privateActive = newValue } else { normalActive = newValue } }
    }

    var active: PageTab { tabs.first { $0.id == activeID } ?? tabs[0] }

    init() {
        let saved = UserDefaults.standard.data(forKey: Self.tabsKey)
            .flatMap { try? JSONDecoder().decode([SavedTab].self, from: $0) } ?? []
        let restored = saved.map { PageTab(id: $0.id, restoredURL: $0.url, restoredTitle: $0.title) }
        let tabs = restored.isEmpty ? [PageTab()] : restored
        let active = UserDefaults.standard.string(forKey: Self.activeTabKey).flatMap(UUID.init(uuidString:))
        let first = tabs.first(where: { $0.id == active }) ?? tabs[0]
        normalTabs = tabs
        normalActive = first.id
        tabs.forEach(wire)
        extensions.browser = self
        extensions.restore()
        ContentBlocker.shared.start()
        first.resumeRestoredPage()
        sync.phoneSnapshot = { [weak self] in self?.phoneSnapshot() ?? [] }
        sync.onState = { [weak self] in self?.macStateChanged() }
        sync.onScroll = { [weak self] id, spot in self?.macScrolled(id, spot) }
        sync.onAnswer = { [weak self] message in self?.ask?.receive(message) }
        sync.onSiteTransfer = { [weak self] host in
            guard let self, !self.isPrivate, let url = self.active.url, SiteCookieTransfer.host(for: url) == host else { return }
            self.active.webView.reload()
        }
        sync.connect()
        #if DEBUG
        // Development: `-open <url>` at launch opens a page, so a build can be checked on a device untouched.
        let args = ProcessInfo.processInfo.arguments
        if let i = args.firstIndex(of: "-open"), args.indices.contains(i + 1), let url = URL(string: args[i + 1]) {
            first.load(url)
        }
        #endif
    }

    // MARK: Tabs

    @discardableResult
    func newTab(_ url: URL? = nil) -> PageTab {
        let tab = PageTab(url: url, isPrivate: isPrivate)
        wire(tab)
        tabs.append(tab)
        if !isPrivate { extensions.controller.didOpenTab(tab) }
        select(tab)
        return tab
    }

    func openExtensionTab(_ url: URL?, activate: Bool) -> PageTab {
        if activate && !isPrivate { return newTab(url) }
        let tab = PageTab(url: url)
        wire(tab)
        normalTabs.append(tab)
        extensions.controller.didOpenTab(tab)
        saveTabs()
        return tab
    }

    func select(_ tab: PageTab) {
        guard tab.id != activeID else { return }
        let previous = everydayActive
        activeID = tab.id
        if mode != .solo { mode = .solo }
        tab.resumeRestoredPage()
        if !isPrivate {
            extensions.controller.didActivateTab(tab, previousActiveTab: previous)
            saveTabs()
        }
    }

    func hasAdjacent(_ delta: Int) -> Bool {
        guard let i = tabs.firstIndex(where: { $0.id == activeID }) else { return false }
        return tabs.indices.contains(i + delta)
    }

    func selectAdjacent(_ delta: Int) {
        guard let i = tabs.firstIndex(where: { $0.id == activeID }) else { return }
        let next = i + delta
        guard tabs.indices.contains(next) else { return }
        select(tabs[next])
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    func close(_ tab: PageTab) {
        guard let i = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        tabs.remove(at: i)
        if !isPrivate { extensions.controller.didCloseTab(tab, windowIsClosing: false) }
        if tabs.isEmpty { newTab(); return }
        if tab.id == activeID {
            // A popup that closes (a finished sign-in) goes back to the page that opened it.
            select(tabs.first { $0.id == tab.openerID } ?? tabs[min(i, tabs.count - 1)])
        }
        if !isPrivate { saveTabs() }
    }

    /// Switches between everyday and private tabs. Private starts with a fresh tab the first time.
    func setPrivate(_ on: Bool) {
        guard on != isPrivate else { return }
        mode = .solo
        isPrivate = on
        if on, privateTabs.isEmpty { newTab() }
    }

    /// Closes every private tab; their cookies and storage go with the last one.
    func closePrivateTabs() {
        privateTabs = []
        privateActive = nil
        if isPrivate { isPrivate = false }
    }

    var privateTabCount: Int { privateTabs.count }

    /// Goes to an address, or searches for anything that isn't one.
    func go(_ input: String) {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let url: URL
        if !text.contains(where: \.isWhitespace), let u = URL(string: text), u.host != nil,
           ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
            url = u
        } else if text.contains("."), !text.contains(" "), !text.contains("://"),
                  let u = URL(string: "https://\(text)"), u.host != nil {
            url = u
        } else {
            url = Settings.searchEngine.url(for: text)
        }
        unlink(active)
        active.load(url)
    }

    private func saveTabs() {
        let snapshot = normalTabs.map { SavedTab(id: $0.id, url: $0.url, title: $0.title) }
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.tabsKey)
            UserDefaults.standard.set(normalActive.uuidString, forKey: Self.activeTabKey)
        }
        sync.publishPhoneTabs()
    }

    private func phoneSnapshot() -> [[String: Any]] {
        normalTabs.compactMap { tab in
            guard let url = tab.url, url.host != nil, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return ["id": tab.id.uuidString, "url": url.absoluteString, "title": tab.title, "active": tab.id == normalActive]
        }
    }

    private func wire(_ tab: PageTab) {
        tab.onOpenWindow = { [weak self, weak tab] configuration, url in
            guard let self, let tab else { return nil }
            let popup = PageTab(isPrivate: tab.isPrivate, popup: configuration, opening: url)
            self.wire(popup)
            if tab.isPrivate { self.privateTabs.insert(popup, at: (self.privateTabs.firstIndex { $0.id == tab.id } ?? -1) + 1) }
            else {
                self.normalTabs.insert(popup, at: (self.normalTabs.firstIndex { $0.id == tab.id } ?? -1) + 1)
                self.extensions.controller.didOpenTab(popup)
            }
            if tab.isPrivate == self.isPrivate { self.select(popup) }
            return popup
        }
        tab.onCloseRequested = { [weak self, weak tab] in
            guard let self, let tab, tab.isPrivate == self.isPrivate else { return }
            self.close(tab)
        }
        if !tab.isPrivate {
            tab.onVisited = { [weak self] url, title in self?.history.visit(url, title: title) }
            tab.onStateChanged = { [weak self, weak tab] in
                guard let self, let tab else { return }
                self.extensions.controller.didChangeTabProperties([.title, .URL], for: tab)
                self.saveTabs()
            }
        }
        tab.onUserScroll = { [weak self, weak tab] in
            guard let self, let tab else { return }
            self.userScrolled(tab)
        }
        tab.onUserNavigated = { [weak self, weak tab] in
            guard let self, let tab, tab.macID != nil else { return }
            // A link tapped here leaves the Mac's page: the two go their own ways.
            self.unlink(tab)
        }
    }

    private func unlink(_ tab: PageTab) {
        tab.macID = nil
        tab.followedURL = nil
        if tab.id == activeID { mode = .solo }
    }

    // MARK: Ask

    /// Asks about the page you're on (or anything, from a new tab). The Mac answers.
    func ask(_ question: String, shown: String? = nil) {
        guard Settings.canAsk(isPrivate: isPrivate, aiEnabled: Settings.aiEnabled, askModel: Settings.askModel) else { return }
        let session = ask ?? AskSession(sync: sync)
        ask = session
        let tab = active
        Task {
            // A private page only goes to the on-device model: it never leaves the phone.
            let page = tab.url == nil ? nil : await tab.pageForAsk()
            session.send(question, shown: shown, page: page, isPrivate: tab.isPrivate)
        }
    }

    // MARK: Live sync

    /// Is this tab showing a page the Mac has open right now? Never for a private tab.
    func isOnMac(_ tab: PageTab) -> Bool {
        guard sync.connected, !tab.isPrivate else { return false }
        if let id = tab.macID, sync.tabs.contains(where: { $0.id == id }) { return true }
        return sync.tabs.contains { $0.url?.samePage(as: tab.url) ?? false }
    }

    /// Show what the Mac shows, where the Mac is, and keep showing it. Always in an everyday tab.
    func follow() {
        guard let front = sync.front, let url = front.url else { return }
        if isPrivate { isPrivate = false }
        let tab: PageTab
        if let linked = tabs.first(where: { $0.macID == front.id }) { tab = linked }
        else if active.url == nil { tab = active }
        else { tab = newTab() }
        select(tab)
        bring(tab, to: front, url: url)
        mode = sync.connected ? .following : .solo
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    /// Open a Mac tab here, linked to it, without moving the Mac.
    func open(_ macTab: MacTab) {
        guard let url = macTab.url else { return }
        if isPrivate { isPrivate = false }
        let tab = tabs.first(where: { $0.macID == macTab.id }) ?? (active.url == nil ? active : newTab())
        select(tab)
        bring(tab, to: macTab, url: url)
        mode = .solo
    }

    func stopLink() { mode = .solo }

    func sendToMac(_ tab: PageTab) {
        guard let url = tab.url, !tab.isPrivate else { return }
        sync.open(url)
    }

    private func bring(_ tab: PageTab, to macTab: MacTab, url: URL) {
        tab.macID = macTab.id
        if !url.samePage(as: tab.followedURL), !url.samePage(as: tab.url) {
            tab.followedURL = url
            tab.load(url)
        }
        if let spot = sync.scroll[macTab.id] { tab.apply(spot) }
    }

    private func macStateChanged() {
        // A dropped connection doesn't end following: it picks up again when the Mac is back.
        guard sync.connected, mode == .following, let front = sync.front, let url = front.url else { return }
        // The Mac moved to another tab, or to another page in the same one: go with it.
        if active.macID != front.id || !url.samePage(as: active.followedURL) { follow() }
    }

    private func macScrolled(_ id: String, _ spot: ScrollSpot) {
        guard mode == .following, active.macID == id else { return }
        active.apply(spot)
    }

    @ObservationIgnored private var lastSent = Date.distantPast
    @ObservationIgnored private var reading = false

    private func userScrolled(_ tab: PageTab) {
        guard tab.id == activeID, !tab.isPrivate, let id = tab.macID, sync.connected else { return }
        if mode == .following {
            // Touching the page takes the lead, with nothing to tap first.
            mode = .leading
            UIImpactFeedbackGenerator(style: .soft).impactOccurred()
        }
        guard mode == .leading, !reading else { return }
        // About 20 updates a second, plus the resting point once the page stops.
        let settling = !tab.webView.scrollView.isTracking && !tab.webView.scrollView.isDecelerating
        guard settling || Date().timeIntervalSince(lastSent) > 0.05 else { return }
        lastSent = Date()
        reading = true
        Task {
            if let spot = await tab.readSpot() { sync.scroll(id, to: spot) }
            reading = false
            // One more once the page comes to rest, so the Mac lands exactly where the phone stopped.
            try? await Task.sleep(for: .milliseconds(180))
            if mode == .leading, Date().timeIntervalSince(lastSent) > 0.15, let spot = await tab.readSpot() {
                sync.scroll(id, to: spot)
            }
        }
    }
}
