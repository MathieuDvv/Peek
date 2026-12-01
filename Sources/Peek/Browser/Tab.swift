import AppKit
import WebKit

enum Browser {
    static let newTabTitle = "New Tab"

    /// Every tab's web view starts from this. Each tab gets its own content controller so the
    /// blocker can be switched off for one site without touching the other tabs.
    static func makeConfiguration(dataStore: WKWebsiteDataStore? = nil) -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = dataStore ?? .default()
        if dataStore?.isPersistent != false { c.webExtensionController = ExtensionManager.shared.controller }
        c.userContentController = WKUserContentController()
        HeaderColor.shared.install(in: c.userContentController)
        AudioMonitor.shared.install(in: c.userContentController)
        LittlePeek.Handler.shared.install(in: c.userContentController)
        PictureInPicture.shared.install(in: c)
        c.applicationNameForUserAgent = "Version/\(safariVersion) Safari/605.1.15"
        c.preferences.isElementFullscreenEnabled = true
        c.preferences.isTextInteractionEnabled = true
        c.mediaTypesRequiringUserActionForPlayback = []
        c.allowsAirPlayForMediaPlayback = true
        if !passkeysAvailable {
            c.userContentController.addUserScript(WKUserScript(source: PageScripts.hideWebAuthn, injectionTime: .atDocumentStart,
                                                               forMainFrameOnly: false, in: .page))
        }
        return c
    }

    /// Passkeys work only when Peek is signed with Apple's web-browser public-key-credential entitlement.
    /// Without it WebKit advertises WebAuthn and then fails every request, so sites show errors.
    static let passkeysAvailable: Bool = {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(task, "com.apple.developer.web-browser.public-key-credential" as CFString, nil)
        return (value as? Bool) == true
    }()

    /// Sites check the user agent; reporting the installed Safari version keeps them happy.
    static let safariVersion: String = {
        let plist = URL(fileURLWithPath: "/Applications/Safari.app/Contents/Info.plist")
        if let d = NSDictionary(contentsOf: plist), let v = d["CFBundleShortVersionString"] as? String {
            return v.split(separator: ".").prefix(2).joined(separator: ".")
        }
        return "26.0"
    }()

    /// Turns what was typed in the address field into a URL: a web address, or a search.
    static func url(fromInput raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let u = URL(string: text), let scheme = u.scheme?.lowercased(),
           ["http", "https", "file", "about", "webkit-extension", "data"].contains(scheme) {
            return u
        }
        let looksLikeHost = !text.contains(" ") && (text.contains(".") || text.hasPrefix("localhost"))
        if looksLikeHost, let u = URL(string: "https://" + text), u.host != nil { return u }
        return WebSearch(text).url
    }

    /// The URL shown in the address field: hide the scheme, keep everything else.
    static func display(_ url: URL?) -> String {
        guard let url, url.absoluteString != "about:blank" else { return "" }
        return url.absoluteString
    }
}

/// A web view that adds extension context-menu items.
final class PeekWebView: WKWebView {
    weak var tab: Tab?

    private var inspectPoint: CGPoint = .zero

    @objc private func inspectElement() {
        tab?.window?.inspectElement(at: inspectPoint, in: tab)
    }

    @objc private func writeWithChat() {
        guard let tab else { return }
        WriteWithChat.start(in: tab)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard let tab else { return }
        // Right-clicking in a text field: let Chat write it.
        if Prefs.aiEnabled {
            let write = NSMenuItem(title: "Write with Chat…", action: #selector(writeWithChat), keyEquivalent: "")
            write.target = self
            menu.insertItem(.separator(), at: 0)
            menu.insertItem(write, at: 0)
        }
        // Peek Inspect's own "Inspect Element", for the element under the pointer. WebKit's item (when it
        // shows) keeps opening Safari's Web Inspector, so it's renamed to say so.
        if tab.isWebPage {
            for item in menu.items where item.identifier?.rawValue == "WKMenuItemIdentifierInspectElement" {
                item.title = "Open Web Inspector"
            }
            let point = convert(event.locationInWindow, from: nil)
            let y = isFlipped ? point.y : bounds.height - point.y
            inspectPoint = CGPoint(x: point.x / max(pageZoom, 0.01), y: y / max(pageZoom, 0.01))
            let inspectItem = NSMenuItem(title: "Inspect Element", action: #selector(inspectElement), keyEquivalent: "")
            inspectItem.target = self
            menu.addItem(.separator())
            menu.addItem(inspectItem)
        }
        let items = tab.isPrivate ? [] : ExtensionManager.shared.contextMenuItems(for: tab)
        if !items.isEmpty {
            menu.addItem(.separator())
            items.forEach { menu.addItem($0) }
        }
    }
}

final class Tab: NSObject {
    /// Replaced by a fresh one when a sleeping tab wakes, which is what frees the page's memory.
    private(set) var webView: PeekWebView
    weak var window: BrowserWindowController?
    /// A private window's own data store (nothing written to disk); nil for the default one.
    let dataStore: WKWebsiteDataStore?
    var isPrivate: Bool { dataStore.map { !$0.isPersistent } ?? false }

    var isPinned = false
    var group: TabGroup?
    /// A short name for the tab that stays the same while it's open, for agents using Peek MCP.
    private(set) lazy var agentID = String(UUID().uuidString.prefix(8)).lowercased()
    var pinID: UUID?
    private(set) var title = Browser.newTabTitle
    private(set) var favicon: NSImage?
    private(set) var themeColor: NSColor?
    var lastActive = Date()
    /// The blocker's rule lists currently installed in this tab's content controller.
    var appliedRuleLists: [WKContentRuleList] = []
    /// The URL to load when a restored tab is first shown. Restored tabs load lazily.
    var pendingURL: URL?
    var pictureInPictureFrames: [String: PictureInPicture.Frame] = [:]
    var isPictureInPictureActive: Bool { pictureInPictureFrames.values.contains(where: \.isFloating) }
    /// Peek Inspect for this tab, made the first time it's opened here.
    private(set) var inspect: DevToolsSession?
    var inspectSession: DevToolsSession {
        if let inspect { return inspect }
        let session = DevToolsSession(tab: self)
        inspect = session
        return session
    }

    private var observers: [NSKeyValueObservation] = []
    private var colorWork: DispatchWorkItem?
    private var colorRevision = 0
    private var lastSnapshot = Date.distantPast
    private var themeHost: String?
    /// True while Peek's own "can't open this page" page loads: it is not a visit.
    private var showingErrorPage = false
    private var errorNavigation: WKNavigation?

    /// Asleep: the page was unloaded to free memory and reloads (at the same scroll position) when shown.
    private(set) var isAsleep = false
    private var restoreScroll: Double?
    /// Something in the page is playing sound (reported by the page; Web Audio isn't seen).
    private(set) var isPlayingAudio = false
    private(set) var isMuted = false

    /// Set when the page has crashed repeatedly or stopped responding: its pane shows a banner.
    fileprivate(set) var trouble: Trouble?
    /// When the pending "are you there" script was sent; nil when none is outstanding.
    fileprivate var pingSent: Date?
    fileprivate var lastCheck: Date?
    fileprivate var quietUntil = Date.distantPast
    fileprivate var crashTimes: [Date] = []
    /// Peek ended the page's process on purpose: the termination isn't a crash.
    fileprivate var expectingTermination = false

    var url: URL? { webView.url ?? pendingURL }
    var host: String? { url?.host?.lowercased() }
    var isBlank: Bool { !isPeekPage && (url == nil || url?.absoluteString == "about:blank") }
    /// Shows one of Peek's own pages (an answer or Settings) instead of the web view.
    var isPeekPage: Bool { answer != nil || settingsPage != nil || historyPage != nil || readerPage != nil }

    /// A real web page (not blank, not an answer page): something Ask can read.
    var isWebPage: Bool { !isPeekPage && webView.url != nil && !isBlank }

    /// Set while the tab shows Settings.
    private(set) var settingsPage: SettingsView?

    /// Set while the tab shows History.
    private(set) var historyPage: HistoryView?

    /// Set while the tab shows the page in Reader.
    private(set) var readerPage: ReaderView?

    /// Shows the current page as Reader: just the article, in clean type.
    func showReader(_ view: ReaderView) {
        readerPage = view
        window?.tabDidChange(self)
    }

    func hideReader() {
        guard readerPage != nil else { return }
        readerPage = nil
        window?.tabDidChange(self)
    }

    /// Turns this tab into the History page.
    func showHistory(_ view: HistoryView) {
        readerPage = nil
        answer = nil
        settingsPage = nil
        historyPage = view
        view.tab = self
        title = "History"
        favicon = HugeIcon.clock.image(size: 16, stroke: 1.7)
        themeColor = nil
        window?.tabDidChange(self)
    }

    /// Turns this tab into the Settings page.
    func showSettings(_ view: SettingsView) {
        readerPage = nil
        answer = nil
        historyPage = nil
        settingsPage = view
        title = "Settings"
        favicon = HugeIcon.settings.image(size: 16, stroke: 1.7)
        themeColor = nil
        window?.tabDidChange(self)
    }

    /// Set when the tab shows a full-tab answer instead of a web page.
    private(set) var answer: AnswerView?
    private(set) var recentAnswer: AnswerView?
    var resultSearch: WebSearch? { answer?.search ?? WebSearch.result(at: url) }

    /// Turns this tab into an answer page for `question`.
    func showAnswer(_ view: AnswerView) {
        if recentAnswer !== view { recentAnswer?.session.stop() }
        settingsPage = nil
        historyPage = nil
        readerPage = nil
        answer = view
        recentAnswer = view
        title = view.search.query
        favicon = HugeIcon.chat.image(size: 16, stroke: 1.8)
        themeColor = nil
        window?.tabDidChange(self)
    }

    init(configuration: WKWebViewConfiguration? = nil, dataStore: WKWebsiteDataStore? = nil) {
        let store = dataStore ?? configuration.flatMap { $0.websiteDataStore.isPersistent ? nil : $0.websiteDataStore }
        self.dataStore = store
        webView = PeekWebView(frame: .zero, configuration: configuration ?? Browser.makeConfiguration(dataStore: store))
        super.init()
        attach(webView)
        ContentBlocker.shared.prepare(self, for: nil)
    }

    private func attach(_ webView: PeekWebView) {
        webView.tab = self
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsMagnification = true
        webView.isInspectable = true
        webView.underPageBackgroundColor = .windowBackgroundColor
        observers = [
            webView.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.titleChanged() } },
            webView.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.urlChanged() } },
            webView.observe(\.isLoading) { [weak self] _, _ in MainActor.assumeIsolated { self?.changed(.loading) } },
        ]
    }

    private func detach(_ webView: PeekWebView) {
        observers.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.tab = nil
        webView.removeFromSuperview()
    }

    // MARK: Sleeping

    /// Whether the tab may be put to sleep now: not on screen, not a Peek page, not playing sound or
    /// floating in Picture in Picture.
    var canSleep: Bool {
        !isAsleep && webView.superview == nil && webView.url != nil && !isPeekPage && !webView.isLoading
            && !isPlayingAudio && !isPictureInPictureActive
    }

    /// Unloads the page to free its memory, keeping its address, title, icon and scroll position.
    /// Pages with typed-in text that hasn't been sent are left alone.
    func sleep() {
        guard canSleep, let url = webView.url else { return }
        webView.evaluateJavaScript(PageScripts.sleepState, in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.canSleep, self.webView.url == url else { return }
            let state = (try? result.get()) as? [String: Any]
            guard state?["dirty"] as? Bool == false else { return }
            self.restoreScroll = state?["y"] as? Double
            self.isAsleep = true
            self.pendingURL = url
            self.isPlayingAudio = false
            let old = self.webView
            let fresh = PeekWebView(frame: .zero, configuration: Browser.makeConfiguration(dataStore: self.dataStore))
            fresh.pageZoom = old.pageZoom
            self.detach(old)
            self.webView = fresh
            self.appliedRuleLists = []
            self.attach(fresh)
            ContentBlocker.shared.prepare(self, for: url)
            self.window?.tabDidChange(self)
        }
    }

    // MARK: Sound

    func audioChanged(_ playing: Bool) {
        guard playing != isPlayingAudio else { return }
        isPlayingAudio = playing
        changed(.playingAudio)
    }

    func toggleMute() {
        isMuted.toggle()
        webView.evaluateJavaScript("globalThis.__peekSetMuted?.(\(isMuted))", in: nil, in: .defaultClient, completionHandler: nil)
        changed(.muted)
    }

    // MARK: Memory

    /// Memory used by the process showing this page (shared by pages of the same site), in bytes.
    var memoryFootprint: UInt64? {
        guard !isAsleep, webView.url != nil,
              webView.responds(to: NSSelectorFromString("_webProcessIdentifier")),
              let pid = (webView.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value, pid > 0 else { return nil }
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    func load(_ url: URL) {
        restoreScroll = nil
        isAsleep = false
        loadPage(url)
    }

    private func loadPage(_ url: URL) {
        leaveAnswer()
        // Going somewhere new starts over: earlier crashes and a stuck page are behind it.
        crashTimes.removeAll()
        pingSent = nil
        setTrouble(nil)
        ContentBlocker.shared.prepare(self, for: url)
        pendingURL = nil
        // Files opened from Finder (as the default browser): let the page read its folder too, for its
        // images and stylesheets.
        if url.isFileURL {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        } else {
            webView.load(URLRequest(url: url))
        }
    }

    /// The web view remains behind a Chat result, including its scroll position.
    func returnToSearch(_ search: WebSearch) -> Bool {
        guard answer != nil, !webView.isLoading, let loaded = WebSearch.result(at: webView.url),
              loaded.query == search.query, loaded.template == search.template else { return false }
        leaveAnswer()
        return true
    }

    private func leaveAnswer() {
        guard isPeekPage else { return }
        answer = nil
        settingsPage = nil
        historyPage = nil
        readerPage = nil
        favicon = isPrivate ? nil : host.flatMap { Self.cachedFavicon(for: $0) }
        titleChanged()
    }

    /// Loads a restored tab's URL the first time it is shown.
    func wake() {
        isAsleep = false
        if let url = pendingURL, webView.url == nil { loadPage(url) }
    }

    func restore(url: URL, title: String?) {
        pendingURL = url
        if let title, !title.isEmpty { self.title = title }
        loadFavicon(candidates: [])
    }

    func close() {
        inspect?.close()
        recentAnswer?.session.stop()
        colorWork?.cancel()
        detach(webView)
    }

    // MARK: Changes

    private func changed(_ props: WKWebExtension.TabChangedProperties) {
        window?.tabDidChange(self)
        if !isPrivate { ExtensionManager.shared.controller.didChangeTabProperties(props, for: self) }
    }

    private func titleChanged() {
        guard !isPeekPage else { return }
        let t = webView.title ?? ""
        title = t.isEmpty ? (webView.url?.host ?? Browser.newTabTitle) : t
        if !showingErrorPage, !isPrivate, let url = webView.url { History.updateTitle(url, title: t) }
        changed(.title)
        scheduleColorUpdate(after: 0.3)
    }

    private func urlChanged() {
        // Page loads are recorded when they commit; this catches in-page changes (pushState, #anchors).
        if !webView.isLoading, !showingErrorPage, !isPeekPage, !isPrivate, let url = webView.url {
            History.record(url, title: webView.title)
        }
        changed(.URL)
    }

    // MARK: Header color

    func scheduleColorUpdate(after delay: TimeInterval) {
        colorWork?.cancel()
        colorRevision += 1
        let work = DispatchWorkItem { [weak self] in self?.updateThemeColor() }
        colorWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func updateThemeColor() {
        guard isWebPage, webView.window != nil, webView.bounds.width > 10 else { return }
        let revision = colorRevision
        webView.evaluateJavaScript("globalThis.peekHeaderColor?.() ?? ''", in: nil, in: .defaultClient) { [weak self] result in
            guard let self, self.colorRevision == revision else { return }
            if case .success(let value) = result, let value = value as? String, let color = NSColor.parseCSS(value) {
                self.setThemeColor(color)
            } else {
                self.sampleHeaderPixels(revision: revision)
            }
        }
    }

    func headerColorChanged(_ value: String?) {
        guard isWebPage, webView.window != nil, webView.bounds.width > 10 else { return }
        if let value, let color = NSColor.parseCSS(value) {
            colorWork?.cancel()
            colorRevision += 1
            setThemeColor(color)
        } else {
            sampleHeaderPixels(revision: colorRevision)
        }
    }

    private func sampleHeaderPixels(revision: Int) {
        guard revision == colorRevision, Date().timeIntervalSince(lastSnapshot) >= 0.14 else { return }
        lastSnapshot = Date()
        colorRevision += 1
        let snapshotRevision = colorRevision
        let cfg = WKSnapshotConfiguration()
        cfg.rect = CGRect(x: 0, y: 0, width: webView.bounds.width, height: 36)
        cfg.snapshotWidth = 96
        cfg.afterScreenUpdates = true
        webView.takeSnapshot(with: cfg) { [weak self] image, _ in
            guard let self, self.colorRevision == snapshotRevision, let image,
                  let color = NSColor.dominant(of: image) else { return }
            self.setThemeColor(color)
        }
    }

    private func setThemeColor(_ c: NSColor?) {
        guard !isPeekPage else { return }
        if let c, let old = themeColor?.usingColorSpace(.sRGB), let new = c.usingColorSpace(.sRGB),
           abs(old.redComponent - new.redComponent) + abs(old.greenComponent - new.greenComponent)
            + abs(old.blueComponent - new.blueComponent) < 0.02 { return }
        if c == nil && themeColor == nil { return }
        themeColor = c
        window?.tabDidChange(self)
    }

    // MARK: Favicon

    private static var faviconCache: [String: NSImage] = [:]

    /// The site's icon from memory, or from Peek's on-disk icon cache.
    static func cachedFavicon(for host: String) -> NSImage? {
        let key = host.lowercased()
        if let image = faviconCache[key] { return image }
        guard let image = FaviconStore.load(key) else { return nil }
        faviconCache[key] = image
        return image
    }

    /// Drops icons held in memory (they stay on disk), when memory runs low.
    static func trimFaviconCache() {
        faviconCache.removeAll()
        faviconLookups.values.forEach { $0.cancel() }
        faviconLookups.removeAll()
    }

    /// Lookups already started (or failed), so a site's icon is fetched once per launch.
    private static var faviconLookups: [String: Task<NSImage?, Never>] = [:]

    /// The site's icon for pages that aren't open, such as History rows: the cached one, or /favicon.ico.
    static func favicon(for url: URL) async -> NSImage? {
        guard let host = url.host?.lowercased(), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        if let cached = cachedFavicon(for: host) { return cached }
        if let lookup = faviconLookups[host] { return await lookup.value }
        let scheme = url.scheme ?? "https"
        let lookup = Task { () -> NSImage? in
            guard let icon = URL(string: "\(scheme)://\(host)/favicon.ico"),
                  let (data, resp) = try? await URLSession.shared.data(from: icon),
                  (resp as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                  let img = NSImage(data: data), img.isValid, img.size.width > 0 else { return nil }
            return img
        }
        faviconLookups[host] = lookup
        let image = await lookup.value
        if let image, faviconCache[host] == nil {
            faviconCache[host] = image
            FaviconStore.save(image, for: host)
        }
        return image
    }

    private func fetchFavicon() {
        guard !isPrivate else { return }
        webView.evaluateJavaScript(PageScripts.favicons, in: nil, in: .defaultClient) { [weak self] result in
            var list: [URL] = []
            if case .success(let v) = result, let arr = v as? [String] { list = arr.compactMap(URL.init(string:)) }
            self?.loadFavicon(candidates: list)
        }
    }

    private func loadFavicon(candidates: [URL]) {
        guard !isPrivate, let url, let host = url.host?.lowercased() else { return }
        if candidates.isEmpty, let cached = Self.cachedFavicon(for: host) { setFavicon(cached); return }
        var list = candidates
        if let base = URL(string: "\(url.scheme ?? "https")://\(host)/favicon.ico") { list.append(base) }
        Task { [weak self] in
            for candidate in list.prefix(4) {
                guard let (data, resp) = try? await URLSession.shared.data(from: candidate),
                      (resp as? HTTPURLResponse)?.statusCode ?? 200 < 400,
                      let img = NSImage(data: data), img.isValid, img.size.width > 0 else { continue }
                await MainActor.run {
                    Tab.faviconCache[host] = img
                    FaviconStore.save(img, for: host)
                    self?.setFavicon(img)
                }
                return
            }
        }
    }

    private func setFavicon(_ img: NSImage?) {
        favicon = img
        window?.tabDidChange(self)
    }
}

// MARK: - Navigation

extension Tab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        if action.shouldPerformDownload { return (.download, preferences) }
        // ⌥⌘-click: side by side, open the link in the other pane.
        if action.navigationType == .linkActivated, action.modifierFlags.contains([.command, .option]),
           let url = action.request.url, let window, window.openInOtherPane(url, from: self) {
            return (.cancel, preferences)
        }
        // Cmd-click or middle-click opens a background tab.
        if action.navigationType == .linkActivated, window != nil,
           action.modifierFlags.contains(.command) || action.buttonNumber == 2,
           let url = action.request.url {
            window?.openTab(url: url, activate: action.modifierFlags.contains(.shift), after: self, groupWithSource: true)
            return (.cancel, preferences)
        }
        if action.targetFrame?.isMainFrame ?? true {
            ContentBlocker.shared.prepare(self, for: action.request.url)
        }
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if !response.canShowMIMEType { return .download }
        if let http = response.response as? HTTPURLResponse,
           let disp = http.value(forHTTPHeaderField: "Content-Disposition"), disp.lowercased().hasPrefix("attachment") {
            return .download
        }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = Downloads.shared
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = Downloads.shared
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        pictureInPictureFrames.removeAll()
        guard !isPeekPage else { return }
        colorWork?.cancel()
        colorRevision += 1
        lastSnapshot = .distantPast
        let newHost = webView.url?.host?.lowercased()
        if themeHost != newHost { themeColor = nil }
        themeHost = newHost
        favicon = isPrivate ? nil : webView.url?.host.flatMap { Self.cachedFavicon(for: $0) }
        if !showingErrorPage, !isPrivate, let url = webView.url { History.record(url, title: nil) }
        if readerPage != nil { readerPage = nil }
        isPlayingAudio = false
        window?.tabDidChange(self)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard navigation !== errorNavigation else { return }
        showingErrorPage = false
        errorNavigation = nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if !showingErrorPage, !isPrivate, let url = webView.url { History.updateTitle(url, title: webView.title) }
        if let y = restoreScroll {
            restoreScroll = nil
            webView.evaluateJavaScript("window.scrollTo(0, \(y))", in: nil, in: .defaultClient, completionHandler: nil)
        }
        if isMuted { webView.evaluateJavaScript("globalThis.__peekSetMuted?.(true)", in: nil, in: .defaultClient, completionHandler: nil) }
        scheduleColorUpdate(after: 0.08)
        fetchFavicon()
        changed(.loading)
        window?.pageDidFinish(self)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        changed(.loading)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        if ns.code == NSURLErrorCancelled || ns.domain == "WebKitErrorDomain" && ns.code == 102 { return }
        let html = """
        <html><head><meta name="color-scheme" content="light dark"><title>Can't open page</title>
        <style>body{font:15px -apple-system;display:flex;height:90vh;align-items:center;justify-content:center;color:#888}
        div{max-width:420px;text-align:center}h1{font-size:20px;color:CanvasText}</style></head>
        <body><div><h1>Peek can't open this page</h1><p>\(ns.localizedDescription)</p></div></body></html>
        """
        errorNavigation = webView.loadHTMLString(html, baseURL: (ns.userInfo[NSURLErrorFailingURLErrorKey] as? URL))
        showingErrorPage = true
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        pingSent = nil
        if expectingTermination {
            // Peek ended a frozen page's process itself: start it over without counting a crash.
            expectingTermination = false
            webView.reload()
            return
        }
        // One crash reloads the page. Another soon after stops there: reloading a page that crashes as it
        // loads would only crash it again, over and over.
        let now = Date()
        crashTimes = crashTimes.filter { now.timeIntervalSince($0) < Self.crashWindow } + [now]
        if crashTimes.count >= 2 {
            setTrouble(.crashed)
        } else {
            webView.reload()
        }
    }
}

// MARK: - Crashes and frozen pages

extension Tab {
    enum Trouble { case crashed, unresponsive }

    /// Crashes this close together count as a crash loop.
    fileprivate static let crashWindow: TimeInterval = 60
    /// A page that hasn't answered for this long has stopped responding.
    private static let unresponsiveAfter: TimeInterval = 6

    /// Checks that the page still answers, by asking it to run a trivial script: a page stuck in a loop
    /// can't. Called every couple of seconds for the tabs on screen.
    func checkResponsiveness() {
        let now = Date()
        // The checks paused (the Mac slept, or a modal dialog held the run loop): an old question
        // proves nothing.
        if let last = lastCheck, now.timeIntervalSince(last) > 5 { pingSent = nil }
        lastCheck = now
        guard !isAsleep, webView.url != nil, !isPeekPage else { pingSent = nil; return }
        if let sent = pingSent {
            if trouble == nil, now.timeIntervalSince(sent) > Self.unresponsiveAfter, now >= quietUntil {
                setTrouble(.unresponsive)
            }
            return
        }
        guard trouble == nil else { return }
        pingSent = now
        let view = webView
        view.evaluateJavaScript("0", in: nil, in: .defaultClient) { [weak self] _ in
            guard let self, self.webView === view else { return }
            self.pingSent = nil
            // It came back on its own.
            if self.trouble == .unresponsive { self.setTrouble(nil) }
        }
    }

    /// Reload from the banner. A frozen page's process is ended first: it would never get to the reload.
    func recoverPage() {
        let wasFrozen = trouble == .unresponsive
        setTrouble(nil)
        pingSent = nil
        crashTimes.removeAll()
        let kill = NSSelectorFromString("_killWebContentProcess")
        if wasFrozen, webView.responds(to: kill) {
            expectingTermination = true
            webView.perform(kill)
        } else {
            webView.reload()
        }
    }

    /// Hides the "isn't responding" banner for a while, leaving the page to finish what it's doing.
    func waitForPage() {
        quietUntil = Date().addingTimeInterval(20)
        setTrouble(nil)
    }

    fileprivate func setTrouble(_ new: Trouble?) {
        guard trouble != new else { return }
        trouble = new
        window?.tabDidChange(self)
    }
}

// MARK: - UI (new windows, alerts, file pickers)

extension Tab: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let window else {
            if let url = action.request.url { webView.load(URLRequest(url: url)) }
            return nil
        }
        let tab = Tab(configuration: configuration)
        window.insert(tab, after: self, activate: true, groupWithSource: true)
        return tab.webView
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void) {
        Task {
            let decision = await SitePermissions.decide(origin: origin, kind: SitePermissions.Kind(type),
                                                        in: webView.window, remember: !isPrivate)
            decisionHandler(decision)
        }
    }

    func webViewDidClose(_ webView: WKWebView) {
        window?.closeTab(self)
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        let a = NSAlert()
        a.messageText = frame.request.url?.host ?? "This page"
        a.informativeText = message
        a.runModal()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let a = NSAlert()
        a.messageText = frame.request.url?.host ?? "This page"
        a.informativeText = message
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String,
                 defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let a = NSAlert()
        a.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = defaultText ?? ""
        a.accessoryView = field
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return panel.runModal() == .OK ? panel.urls : nil
    }
}
