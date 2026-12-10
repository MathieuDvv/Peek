import AppKit
import UniformTypeIdentifiers

/// The Settings page, shown in a tab. A centered navigation at the top picks a section (General,
/// Browsing, Privacy, AI, Sync); each section is a readable column of cards, a label on the left and one of
/// Peek's own controls on the right, with a short explanation under a card when one helps.
final class SettingsView: NSView {
    enum Page: Int, CaseIterable {
        case general, browsing, privacy, ai, profile, sync
        /// The sections in nav order. Peek leads with Profile and its ticket; Peek Legacy has no Profile.
        static var shown: [Page] { Edition.isLegacy ? [.general, .browsing, .privacy, .ai] : [.profile, .general, .browsing, .privacy, .ai, .sync] }
        var item: SettingsNav.Item {
            switch self {
            case .profile: .init(title: "Profile", icon: .ticket)
            case .general: .init(title: "General", icon: .settings)
            case .browsing: .init(title: "Browsing", icon: .tab)
            case .privacy: .init(title: "Privacy", icon: .shieldOn)
            case .ai: .init(title: "AI", icon: .sparkles)
            case .sync: .init(title: "Sync", icon: .phone)
            }
        }
    }

    /// The section shown last, so Settings reopens where it was left.
    private static var lastPage: Page = .general

    private let scroll = NSScrollView()
    private let content = FlippedView()
    private let nav = SettingsNav(Page.shown.map(\.item))
    private var pages: [Page: NSView] = [:]
    private var page: Page = SettingsView.lastPage

    // Profile
    private let ticket = TicketView()
    private let ticketName = NSTextField(string: "")
    private let ticketStats = PeekSwitch("Print stats on ticket")
    private let ticketTilt = PeekSwitch("Tilt with pointer")
    private let saveTicket = PeekButton("Save Image…")

    // General
    private let theme = PeekSegments(["System", "Light", "Dark"], accessibility: "Appearance")
    private let themeValues = ["system", "light", "dark"]
    private let newTabButton = PeekSegments(["Right edge", "After tabs"], accessibility: "New tab button")
    private let defaultStatus = Detail()
    private let defaultButton = PeekButton("Make Default", style: .primary)
    private let search = PeekMenuButton("Search engine")
    private let startingTab = PeekMenuButton("Starting tab", options: Prefs.StartingTab.allCases.map(\.title))
    private let startingTabPage = Detail()
    private let chooseStartingTab = PeekButton("Choose Open Tab…")
    private lazy var startupCard = Card([
        Row("Starting tab", detail: "Which tab to show when Peek launches", trailing: startingTab),
        Row("Custom tab", detailView: startingTabPage, trailing: chooseStartingTab),
    ])

    // Browsing
    private let sleep = PeekMenuButton("Put inactive tabs to sleep")
    private let clean = PeekMenuButton("Close unpinned tabs")
    private let quickPeekShortcut = PeekMenuButton("Quick Peek shortcut")
    private let quickPeekStatus = Detail()
    private let linksInQuickPeek = PeekSwitch("Open links from other apps in Quick Peek")

    // Privacy
    private let blocker = PeekSwitch("Block ads and trackers")
    private let blockerStatus = Detail()
    private let updateLists = PeekButton("Update Now")
    private let allowlistLabel = Detail()
    private let resetAllowlist = PeekButton("Reset")
    private let permissionStatus = Detail()
    private let resetPermissions = PeekButton("Reset…")
    private let manageData = PeekButton("Manage…")
    private var websiteData: WebsiteDataWindow?

    // Sync
    private let syncStatus = Detail()
    private let syncCode = Detail()
    private let cloudSyncStatus = Detail()
    private let openPhoneTab = PeekMenuButton("Open a tab from iPhone")
    private let syncButton = PeekButton("Connect…", style: .primary)
    private let copySyncCode = PeekButton("Copy Code")
    private let syncCookies = PeekSwitch("Share sign-ins with iPhone")
    private lazy var syncCodeCard = Card([
        Row("Pairing code", detailView: syncCode, trailing: copySyncCode),
        Row("iCloud", detailView: cloudSyncStatus, trailing: NSView()),
        Row("Tabs on iPhone", trailing: openPhoneTab),
        Row("Share sign-ins", detail: "Keeps cookies in step with your iPhone while it’s nearby", trailing: syncCookies),
    ])

    // AI
    private let aiSwitch = PeekSwitch("AI features")
    private let chatgptStatus = Detail()
    private let chatgptButton = PeekButton("Connect…", style: .primary)
    private let model = PeekMenuButton("Model")
    /// ChatGPT, or Apple's on-device model (Apple Intelligence).
    private let engine = PeekSegments(["ChatGPT", "On this Mac"], accessibility: "Answers from")
    private let engineStatus = Detail()
    private let modelStatus = Detail()
    private let modelRefresh = PeekButton("Refresh")
    private let webSearch = PeekSwitch("Search the web when answering")
    private let summarize = PeekSwitch("Summarize pages automatically")
    private let agentsSwitch = PeekSwitch("Show agents in the toolbar")
    private let mcpSwitch = PeekSwitch("Let agents use Peek")
    private let mcpStatus = Detail()
    private let scriptsSwitch = PeekSwitch("Let agents run scripts on pages")
    private let copyCommand = PeekButton("Copy Command")
    /// Everything on the AI page except the master switch: shown only while AI is on.
    private var aiDetails: [NSView] = []
    private var modelTask: Task<Void, Never>?
    private var modelError: String?
    private var didRequestModels = false

    private let sleepOptions = [("Never", 0), ("After 5 minutes", 5), ("After 15 minutes", 15),
                                ("After 30 minutes", 30), ("After 1 hour", 60)]
    private let cleanOptions: [(String, Int)] = [("Never", 0), ("After 1 hour", 1), ("After 6 hours", 6),
                                                 ("After 12 hours", 12), ("After 1 day", 24), ("After 1 week", 168)]
    private let searchOptions: [(String, String)] = [
        ("Google", "https://www.google.com/search?q=%s"),
        ("DuckDuckGo", "https://duckduckgo.com/?q=%s"),
        ("Kagi", "https://kagi.com/search?q=%s"),
        ("Bing", "https://www.bing.com/search?q=%s"),
    ]

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        build()
        updateColors()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(refreshBlocker), name: .blockerListsDidChange, object: nil)
        center.addObserver(self, selector: #selector(refreshBlocker), name: .blockerStatusDidChange, object: nil)
        center.addObserver(self, selector: #selector(refreshDefaultBrowser), name: NSApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(refreshControls), name: .agentsDidChange, object: nil)
        if !Edition.isLegacy {
            center.addObserver(self, selector: #selector(refreshSync), name: .peekSyncDidChange, object: nil)
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Chrome.page.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    /// Fresh account, model and blocker state each time the page is shown.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { didRequestModels = false; return }
        refreshDefaultBrowser()
        refreshChatGPT()
        if !didRequestModels && Prefs.aiEnabled { loadModels() }
        refreshBlocker()
        refreshControls()
    }

    // MARK: Layout

    private func build() {
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 76, left: 0, bottom: 0, right: 0)
        scroll.documentView = content
        content.translatesAutoresizingMaskIntoConstraints = false
        for v in [scroll, nav] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            // The navigation floats at the top, centered; the cards scroll beneath it.
            nav.topAnchor.constraint(equalTo: topAnchor, constant: 20),
            nav.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
        nav.onSelect = { [weak self] index in self?.show(Page.shown.indices.contains(index) ? Page.shown[index] : .general, animated: true) }

        configureControls()
        pages = [.general: generalPage(), .browsing: browsingPage(), .privacy: privacyPage(), .ai: aiPage()]
        if !Edition.isLegacy {
            pages[.profile] = profilePage()
            pages[.sync] = syncPage()
        }
        for (_, view) in pages {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            NSLayoutConstraint.activate([
                view.topAnchor.constraint(equalTo: content.topAnchor, constant: view === pages[.profile] ? 34 : 20),
                view.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                view.widthAnchor.constraint(equalToConstant: view === pages[.profile] ? 760 : 580).withPriority(.preferred),
                view.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -48),
            ])
        }
        show(page, animated: false)
        refreshChatGPT()
        refreshBlocker()
        refreshControls()
    }

    private var pageBottom: NSLayoutConstraint?

    private func show(_ next: Page, animated: Bool) {
        let previous = pages[page]
        page = next
        Self.lastPage = next
        nav.select(Page.shown.firstIndex(of: next) ?? 0, animated: false)
        guard let view = pages[next] else { return }
        pageBottom?.isActive = false
        pageBottom = content.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: 48)
        pageBottom?.isActive = true
        for (key, v) in pages { v.isHidden = key != next }
        scroll.contentView.scroll(to: NSPoint(x: 0, y: -scroll.contentInsets.top))
        scroll.reflectScrolledClipView(scroll.contentView)
        if animated, previous !== view { BrowserMotion.fadeIn(view, from: 0, offset: -6) }
    }

    // MARK: Pages

    private func syncPage() -> NSView {
        syncCode.isSelectable = true
        syncCode.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        syncButton.onPress = {
            let sync = PeekSync.shared
            if sync.pairing == nil { sync.enable() } else { sync.disable() }
        }
        copySyncCode.onPress = {
            guard let code = PeekSync.shared.pairing?.code else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
        }
        openPhoneTab.onSelect = { [weak self] index in
            defer { self?.openPhoneTab.select(0) }
            let tabs = PeekSync.shared.phoneTabs
            guard tabs.indices.contains(index - 1) else { return }
            _ = AppDelegate.shared.browsingWindow.openTab(url: tabs[index - 1].url, activate: true)
        }
        syncCookies.isOn = Prefs.syncCookies
        syncCookies.onChange = { on in
            Prefs.syncCookies = on
            PeekSync.shared.updateCookieSync()
        }
        refreshSync()
        return column([
            section(nil, [Row("Connect to Peek on iPhone", detailView: syncStatus, trailing: syncButton, icon: .phone)],
                    note: "Enter this Mac’s pairing code in Settings › Sync on iPhone. Use the same Apple Account on both devices to sync over iCloud."),
            syncCodeCard,
        ])
    }

    @objc private func refreshSync() {
        let sync = PeekSync.shared
        syncStatus.show(sync.status)
        syncCode.show(sync.pairing?.code)
        cloudSyncStatus.show(CloudTabExchange.available ? sync.cloudStatus : "Requires a build signed for iCloud")
        openPhoneTab.options = [PeekMenuButton.Option(title: "Open Tab…", enabled: false)] +
            sync.phoneTabs.map { PeekMenuButton.Option(title: String($0.title.prefix(65))) }
        openPhoneTab.isEnabled = !sync.phoneTabs.isEmpty
        syncButton.text = sync.pairing == nil ? "Connect…" : "Disconnect"
        syncCodeCard.isHidden = sync.pairing == nil
    }

    private func generalPage() -> NSView {
        column([
            section("Look", [
                Row("Appearance", trailing: theme),
                Row("New tab button", detail: "Where the + sits in the tab bar", trailing: newTabButton),
            ]),
            section("Defaults", [
                Row("Default browser", detailView: defaultStatus, trailing: defaultButton),
                Row("Search engine", trailing: search),
            ]),
            section("Startup", card: startupCard),
        ])
    }

    private func profilePage() -> NSView {
        ticketName.stringValue = Prefs.ticketName
        ticketName.placeholderString = NSFullUserName()
        ticketName.font = .systemFont(ofSize: 13)
        ticketName.bezelStyle = .roundedBezel
        ticketName.translatesAutoresizingMaskIntoConstraints = false
        ticketName.widthAnchor.constraint(equalToConstant: 190).isActive = true
        ticketName.target = self
        ticketName.action = #selector(ticketNameChanged)
        NotificationCenter.default.addObserver(self, selector: #selector(ticketNameChanged), name: NSControl.textDidChangeNotification, object: ticketName)
        ticketStats.isOn = Prefs.ticketStats
        ticketStats.onChange = { [weak self] on in Prefs.ticketStats = on; self?.ticket.reload() }
        ticketTilt.isOn = Prefs.ticketTilt
        ticketTilt.onChange = { on in Prefs.ticketTilt = on }
        saveTicket.onPress = { [weak self] in self?.saveTicketImage() }

        // The ticket on the left, its options beside it, both starting at the card's top edge.
        let options = column([
            section("Ticket", [
                Row("Name on ticket", detail: "Only shown here", trailing: ticketName),
                Row("Print stats on ticket", detail: "Counted on this Mac. Nothing leaves Peek.", trailing: ticketStats),
                Row("Tilt with pointer", trailing: ticketTilt),
                Row("Ticket image", detail: "PNG, for sharing", trailing: saveTicket),
            ]),
        ])
        let page = NSView()
        for v in [ticket, options] { v.translatesAutoresizingMaskIntoConstraints = false; page.addSubview(v) }
        NSLayoutConstraint.activate([
            // The ticket view keeps a margin for its tilt: pull it out so the card itself meets the column's edge.
            ticket.leadingAnchor.constraint(equalTo: page.leadingAnchor, constant: -TicketView.margin),
            ticket.topAnchor.constraint(equalTo: page.topAnchor, constant: -TicketView.margin),
            ticket.bottomAnchor.constraint(equalTo: page.bottomAnchor, constant: TicketView.margin),
            options.leadingAnchor.constraint(equalTo: ticket.trailingAnchor, constant: 12),
            options.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            options.topAnchor.constraint(equalTo: page.topAnchor),
            options.bottomAnchor.constraint(lessThanOrEqualTo: page.bottomAnchor),
        ])
        return page
    }

    @objc private func ticketNameChanged() {
        Prefs.ticketName = ticketName.stringValue.trimmingCharacters(in: .whitespaces)
        ticket.reload()
    }

    private func saveTicketImage() {
        guard let data = ticket.pngData(), let window else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Peek pass.png"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            try? data.write(to: url)
        }
    }

    private func browsingPage() -> NSView {
        column([
            section("Tabs", [
                Row("Put inactive tabs to sleep", trailing: sleep),
                Row("Close unpinned tabs", trailing: clean),
            ], note: "Sleeping tabs reload when selected and restore their scroll position. Their back and forward history is cleared."),
            section("Quick Peek and Little Peek", [
                Row("Quick Peek shortcut", detailView: quickPeekStatus, trailing: quickPeekShortcut),
                Row("Open links from other apps in Quick Peek", detail: "⌘O moves the page into a tab", trailing: linksInQuickPeek),
            ], note: "Little Peek: hold Space and click a link to look at it in a floating card. ⌘↩ keeps it in a new tab, ⇧⌘↩ opens it here."),
        ])
    }

    private func privacyPage() -> NSView {
        column([
            section("Blocker", [
                Row("Block ads and trackers", trailing: blocker),
                Row("Filter lists", detailView: blockerStatus, trailing: updateLists),
                Row("Sites without blocking", detailView: allowlistLabel, trailing: resetAllowlist),
            ], note: "Uses uBlock Origin's lists: uBlock filters, EasyList, EasyPrivacy and Peter Lowe's list. Turn the blocker off for one site with the shield in the toolbar."),
            section("Site data", [
                Row("Camera and microphone", detailView: permissionStatus, trailing: resetPermissions),
                Row("Website data", detail: "Cookies and storage, by site", trailing: manageData),
            ]),
        ])
    }

    private func aiPage() -> NSView {
        let master = section(nil, [
            Row("AI features", detail: "Chat, Ask, Write with Chat, Peek MCP and agents", trailing: aiSwitch, icon: .sparkles),
        ], note: "Off, Peek is a plain browser: AI controls, menus and shortcuts disappear, and nothing AI-related runs or listens in the background.")

        let chat = section("Ask & Chat", [
            Row("Answers from", detailView: engineStatus, trailing: engine),
            Row("ChatGPT account", detailView: chatgptStatus, trailing: chatgptButton),
            Row("Model", detailView: modelStatus, trailing: Self.pair(model, modelRefresh)),
            Row("Search the web when answering", trailing: webSearch),
            Row("Summarize pages automatically", detail: "When the Chat panel is open", trailing: summarize),
        ], note: "Ask and Chat run on your ChatGPT plan, or on Apple's on-device model, which keeps questions and pages on this Mac but reads less of a long page and can't search the web. Auto-summary sends page text when the Chat panel is open.")
        let agents = section("Agents", [
            Row("Show agents in the toolbar", detail: "Claude Code and Codex sessions on this Mac", trailing: agentsSwitch),
            Row("Let agents use Peek (MCP)", detailView: mcpStatus, trailing: mcpSwitch),
            Row("Let agents run scripts on pages", detail: "Lets them click and fill in forms for you", trailing: scriptsSwitch),
            Row("Add Peek to Claude Code", detail: "Other agents: run Peek with --mcp", trailing: copyCommand),
        ], note: "Agents see your open tabs and can read, open and close them. Private windows are never shared. Peek listens only on this Mac and asks for a key that only your account can read.")
        aiDetails = [chat, agents]
        return column([master, chat, agents])
    }

    private func column(_ sections: [NSView]) -> NSView {
        let stack = NSStackView(views: sections)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 28
        for v in sections { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    /// A section: an optional small header, a rounded card of rows, an optional note under it.
    private func section(_ title: String?, _ rows: [Row], note: String? = nil) -> NSView {
        section(title, card: Card(rows), note: note)
    }

    private func section(_ title: String?, card: Card, note: String? = nil) -> NSView {
        var views: [NSView] = []
        if let title {
            let header = NSTextField(labelWithString: title)
            header.font = .systemFont(ofSize: 12, weight: .semibold)
            header.textColor = .secondaryLabelColor
            // A small brutalist touch: mono uppercase section labels (not in Peek Legacy).
            if !Edition.isLegacy { header.attributedStringValue = Look.label(title, size: 10, color: .secondaryLabelColor, weight: .semibold) }
            views.append(Self.indented(header))
        }
        views.append(card)
        if let note {
            let text = NSTextField(wrappingLabelWithString: note)
            text.font = .systemFont(ofSize: 11.5)
            text.textColor = .secondaryLabelColor
            text.preferredMaxLayoutWidth = 540
            views.append(Self.indented(text))
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(9, after: card)
        for v in views { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        return stack
    }

    private static func indented(_ view: NSView) -> NSView {
        let box = NSView()
        view.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(view)
        NSLayoutConstraint.activate([
            view.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14),
            view.trailingAnchor.constraint(lessThanOrEqualTo: box.trailingAnchor, constant: -14),
            view.topAnchor.constraint(equalTo: box.topAnchor), view.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        return box
    }

    private static func pair(_ a: NSView, _ b: NSView) -> NSView {
        let s = NSStackView(views: [a, b])
        s.spacing = 6
        return s
    }

    // MARK: Controls

    private func configureControls() {
        theme.onSelect = { [weak self] i in guard let self else { return }; Prefs.theme = self.themeValues[i] }
        newTabButton.onSelect = { i in
            Prefs.newTabButtonAfterTabs = i == 1
            for window in AppDelegate.shared.windows { window.strip.needsLayout = true }
        }
        defaultButton.onPress = { [weak self] in self?.makeDefault() }
        search.options = searchOptions.map { .init(title: $0.0) }
        search.onSelect = { [weak self] i in guard let self else { return }; Prefs.searchTemplate = self.searchOptions[i].1 }
        startingTab.onSelect = { [weak self] index in
            Prefs.startingTab = Prefs.StartingTab.allCases[index]
            self?.refreshStartingTab()
        }
        chooseStartingTab.onPress = { [weak self] in self?.showStartingTabChoices() }

        sleep.options = sleepOptions.map { .init(title: $0.0) }
        sleep.onSelect = { [weak self] i in guard let self else { return }; Prefs.sleepMinutes = self.sleepOptions[i].1 }
        clean.options = cleanOptions.map { .init(title: $0.0) }
        clean.onSelect = { [weak self] i in guard let self else { return }; Prefs.autoCleanHours = self.cleanOptions[i].1 }
        quickPeekShortcut.options = QuickPeek.shortcuts.map { .init(title: $0.title) }
        quickPeekShortcut.onSelect = { [weak self] i in
            Prefs.quickPeekShortcut = QuickPeek.shortcuts[i].id
            QuickPeek.shared.registerHotKey()
            self?.refreshControls()
        }
        linksInQuickPeek.onChange = { Prefs.linksInQuickPeek = $0 }

        blocker.onChange = { on in
            Prefs.blockerEnabled = on
            ContentBlocker.shared.start()
            ContentBlocker.shared.reapplyAll()
            NotificationCenter.default.post(name: .blockerStatusDidChange, object: nil)
        }
        updateLists.onPress = { [weak self] in
            ContentBlocker.shared.update(force: true)
            self?.refreshBlocker()
        }
        resetAllowlist.onPress = {
            Prefs.blockerAllowlist = []
            ContentBlocker.shared.reapplyAll()
            NotificationCenter.default.post(name: .blockerStatusDidChange, object: nil)
        }
        resetPermissions.onPress = { [weak self] in self?.resetSitePermissions() }
        manageData.onPress = { [weak self] in self?.manageWebsiteData() }

        aiSwitch.onChange = { [weak self] on in
            Prefs.aiEnabled = on
            guard let self else { return }
            if on && !self.didRequestModels { self.loadModels() }
            self.refreshControls()
        }
        chatgptButton.onPress = { [weak self] in self?.toggleChatGPT() }
        engine.onSelect = { [weak self] i in
            Prefs.aiModel = i == 1 ? .onDevice : .chatGPT
            self?.refreshChatGPT()
        }
        model.onSelect = { i in
            let models = ChatGPTAccount.shared.cachedModels
            if models.indices.contains(i) { ChatGPTAccount.shared.model = models[i].slug }
        }
        modelRefresh.onPress = { [weak self] in self?.loadModels() }
        webSearch.onChange = { Prefs.webSearchEnabled = $0 }
        summarize.onChange = { Prefs.summarizeOnOpen = $0 }
        agentsSwitch.onChange = { [weak self] in Prefs.showAgents = $0; self?.refreshControls() }
        mcpSwitch.onChange = { [weak self] on in
            Prefs.mcpEnabled = on
            self?.refreshControls()
            // The listener comes up a moment later.
            Task { [weak self] in try? await Task.sleep(for: .milliseconds(400)); self?.refreshControls() }
        }
        scriptsSwitch.onChange = { [weak self] in Prefs.mcpAllowScripts = $0; self?.refreshControls() }
        copyCommand.onPress = { [weak self] in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(PeekMCP.setupCommand, forType: .string)
            self?.copyCommand.text = "Copied"
            Task { [weak self] in try? await Task.sleep(for: .seconds(1.6)); self?.copyCommand.text = "Copy Command" }
        }
    }

    @objc private func refreshControls() {
        theme.select(themeValues.firstIndex(of: Prefs.theme) ?? 0)
        newTabButton.select(Prefs.newTabButtonAfterTabs ? 1 : 0)
        search.select(searchOptions.firstIndex { $0.1 == Prefs.searchTemplate } ?? 0)
        refreshStartingTab()
        sleep.select(sleepOptions.firstIndex { $0.1 == Prefs.sleepMinutes } ?? 2)
        clean.select(cleanOptions.firstIndex { $0.1 == Prefs.autoCleanHours } ?? 3)
        quickPeekShortcut.select(QuickPeek.shortcuts.firstIndex { $0.id == Prefs.quickPeekShortcut } ?? 0)
        quickPeekStatus.show(QuickPeek.shared.registrationFailed ? "This shortcut is unavailable. Choose another." : nil)
        linksInQuickPeek.isOn = Prefs.linksInQuickPeek
        blocker.isOn = Prefs.blockerEnabled
        let count = SitePermissions.siteCount
        permissionStatus.show(count == 0 ? "No saved answers" : "Saved answers for \(count) \(count == 1 ? "site" : "sites")")
        resetPermissions.isEnabled = count > 0

        aiSwitch.isOn = Prefs.aiEnabled
        aiDetails.forEach { $0.isHidden = !Prefs.aiEnabled }
        webSearch.isOn = Prefs.webSearchEnabled
        summarize.isOn = Prefs.summarizeOnOpen
        agentsSwitch.isOn = Prefs.showAgents
        mcpSwitch.isOn = Prefs.mcpEnabled
        scriptsSwitch.isOn = Prefs.mcpAllowScripts
        scriptsSwitch.isEnabled = Prefs.mcpEnabled
        copyCommand.isEnabled = Prefs.mcpEnabled
        let clients = PeekMCP.shared.clientNames
        mcpStatus.show(!Prefs.mcpEnabled ? "Off"
            : PeekMCP.shared.port.map { port in
                clients.isEmpty ? "Listening on this Mac (port \(port))" : "Connected: " + clients.joined(separator: ", ")
            } ?? "Starting…")
    }

    private func refreshStartingTab() {
        startingTab.select(Prefs.StartingTab.allCases.firstIndex(of: Prefs.startingTab) ?? 0)
        startupCard.setLastRowVisible(Prefs.startingTab == .custom)
        startingTabPage.show(Prefs.startingTabURL?.absoluteString ?? "Choose a page from your open tabs.")
    }

    private func showStartingTabChoices() {
        let menu = NSMenu()
        var seen: Set<URL> = []
        for tab in AppDelegate.shared.tabsForSuggestions(from: nil) where !tab.isPeekPage && !tab.isBlank {
            guard let url = tab.url, seen.insert(url).inserted else { continue }
            let title = tab.title.isEmpty ? url.absoluteString : tab.title
            let item = menu.addItem(withTitle: String(title.prefix(80)), action: #selector(saveStartingTab(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            item.toolTip = url.absoluteString
            item.state = url == Prefs.startingTabURL ? .on : .off
        }
        if menu.items.isEmpty {
            menu.autoenablesItems = false
            menu.addItem(withTitle: "No open web pages", action: nil, keyEquivalent: "").isEnabled = false
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: chooseStartingTab.bounds.height + 4), in: chooseStartingTab)
    }

    @objc private func saveStartingTab(_ item: NSMenuItem) {
        guard let url = item.representedObject as? URL else { return }
        Prefs.startingTabURL = url
        Prefs.startingTab = .custom
        refreshStartingTab()
    }

    // MARK: ChatGPT

    private func refreshChatGPT() {
        engine.select(Prefs.aiModel == .onDevice ? 1 : 0)
        engineStatus.show(Prefs.aiModel == .onDevice
                          ? (OnDeviceModel.unavailableReason ?? "Apple Intelligence, on this Mac")
                          : "Your ChatGPT plan")
        let acct = ChatGPTAccount.shared
        let connected = acct.isConnected
        chatgptButton.text = connected ? "Disconnect" : "Connect…"
        chatgptStatus.show(connected ? (acct.email.map { "Connected as \($0)" } ?? "Connected") : "Sign in to use Ask and Chat")
        let models = connected ? acct.cachedModels : []
        modelStatus.show(modelError ?? (modelTask == nil ? nil : "Loading models…"))
        if models.isEmpty {
            let placeholder = !connected ? "Connect first" : modelTask != nil ? "Loading…"
                : modelError != nil ? "Unavailable" : "No models available"
            model.options = [.init(title: placeholder, enabled: false)]
            model.select(0)
        } else {
            model.options = models.map { .init(title: $0.displayName) }
            model.select(models.firstIndex { $0.slug == acct.model } ?? 0)
        }
        model.isEnabled = !models.isEmpty
        modelRefresh.text = modelError == nil ? "Refresh" : "Retry"
        modelRefresh.isEnabled = connected && modelTask == nil
    }

    private func loadModels() {
        let acct = ChatGPTAccount.shared
        guard acct.isConnected, modelTask == nil else { return }
        didRequestModels = true
        modelError = nil
        modelTask = Task {
            do { _ = try await acct.availableModels() }
            catch { if !Task.isCancelled { modelError = error.localizedDescription } }
            guard !Task.isCancelled else { return }
            modelTask = nil
            refreshChatGPT()
        }
        refreshChatGPT()
    }

    private func toggleChatGPT() {
        let acct = ChatGPTAccount.shared
        if acct.isConnected {
            modelTask?.cancel()
            modelTask = nil
            modelError = nil
            acct.disconnect()
            refreshChatGPT()
            return
        }
        chatgptButton.isEnabled = false
        chatgptStatus.show("Finish signing in in the new tab…")
        Task { @MainActor in
            do {
                try await acct.connect()
            } catch {
                chatgptStatus.show(error.localizedDescription)
            }
            chatgptButton.isEnabled = true
            // Sign-in happens in another tab; come back here once it's done.
            if acct.isConnected { loadModels(); AppDelegate.shared.showSettings(nil) }
        }
    }

    // MARK: Default browser

    private static var isDefaultBrowser: Bool {
        guard let probe = URL(string: "https://example.com"),
              let handler = NSWorkspace.shared.urlForApplication(toOpen: probe) else { return false }
        return handler.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
            || Bundle(url: handler)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    @objc private func refreshDefaultBrowser() {
        let isDefault = Self.isDefaultBrowser
        defaultStatus.show(isDefault ? "Peek opens your links" : "Links open in another browser")
        defaultButton.text = isDefault ? "Default" : "Make Default"
        defaultButton.isEnabled = !isDefault
    }

    /// Asks macOS to make Peek the handler for web links and pages; macOS confirms with the user.
    private func makeDefault() {
        let app = Bundle.main.bundleURL
        Task { @MainActor in
            for scheme in ["http", "https"] {
                try? await NSWorkspace.shared.setDefaultApplication(at: app, toOpenURLsWithScheme: scheme)
            }
            for type in [UTType.html, UTType("public.xhtml")].compactMap({ $0 }) {
                try? await NSWorkspace.shared.setDefaultApplication(at: app, toOpen: type)
            }
            refreshDefaultBrowser()
        }
    }

    // MARK: Privacy

    @objc private func refreshBlocker() {
        blockerStatus.show(ContentBlocker.shared.statusText)
        updateLists.isEnabled = !ContentBlocker.shared.isUpdating
        let n = Prefs.blockerAllowlist.count
        allowlistLabel.show(n == 0 ? "None: the blocker is on everywhere" : "Off on \(n) site\(n == 1 ? "" : "s")")
        resetAllowlist.isEnabled = n > 0
        blocker.isOn = Prefs.blockerEnabled
    }

    private func resetSitePermissions() {
        guard let window else { return }
        let alert = NSAlert()
        alert.messageText = "Reset camera and microphone answers?"
        alert.informativeText = "Sites will ask again the next time they request access."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Reset").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            Task { @MainActor in
                guard response == .alertSecondButtonReturn else { return }
                SitePermissions.reset()
                self?.refreshControls()
            }
        }
    }

    private func manageWebsiteData() {
        guard let window, websiteData == nil else { return }
        let manager = WebsiteDataWindow()
        websiteData = manager
        manager.present(in: window) { [weak self] in self?.websiteData = nil }
    }
}

// MARK: - Building blocks

/// A row's small second line, hidden when empty.
private final class Detail: NSTextField {
    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBordered = false
        drawsBackground = false
        font = .systemFont(ofSize: 11.5)
        textColor = .secondaryLabelColor
        // Long statuses (filter list counts, errors) take a second line rather than being cut off.
        cell?.wraps = true
        cell?.truncatesLastVisibleLine = true
        lineBreakMode = .byWordWrapping
        maximumNumberOfLines = 2
        preferredMaxLayoutWidth = 360
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ text: String?) {
        stringValue = text ?? ""
        toolTip = text
        isHidden = (text ?? "").isEmpty
    }
}

/// One setting: a title (and an optional line under it) on the left, its control on the right.
private final class Row: NSView {
    init(_ title: String, detail: String? = nil, detailView: NSView? = nil, trailing: NSView, icon: HugeIcon? = nil) {
        super.init(frame: .zero)
        let titleLabel = NSTextField(labelWithString: title)
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        var lines: [NSView] = [titleLabel]
        if let detail {
            let d = Detail()
            d.show(detail)
            lines.append(d)
        }
        if let detailView { lines.append(detailView) }
        let text = NSStackView(views: lines)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.detachesHiddenViews = true
        text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var leading: NSView = text
        if let icon {
            // A small metal tile, for the switch that rules a whole page.
            let tile = IconTile(icon)
            let s = NSStackView(views: [tile, text])
            s.spacing = 11
            s.alignment = .centerY
            leading = s
        }
        for v in [leading, trailing] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 50),
            leading.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            leading.centerYAnchor.constraint(equalTo: centerYAnchor),
            leading.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 10),
            leading.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -10),
            trailing.leadingAnchor.constraint(greaterThanOrEqualTo: leading.trailingAnchor, constant: 16),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// A 30pt rounded tile: the dark face, a still liquid-metal ring and a white icon.
private final class IconTile: NSView {
    private let face = CAGradientLayer()
    private let rim = MetallicRim()

    init(_ icon: HugeIcon) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        PeekControlStyle.applyFace(face)
        layer?.addSublayer(face)
        rim.cornerRadius = 8
        rim.rimWidth = 1.5
        rim.speed = 0
        rim.time = 2.6
        let image = NSImageView(image: icon.image(size: 16, stroke: 1.7))
        image.contentTintColor = .white
        for v in [rim, image] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 30), heightAnchor.constraint(equalToConstant: 30),
            rim.topAnchor.constraint(equalTo: topAnchor), rim.bottomAnchor.constraint(equalTo: bottomAnchor),
            rim.leadingAnchor.constraint(equalTo: leadingAnchor), rim.trailingAnchor.constraint(equalTo: trailingAnchor),
            image.centerXAnchor.constraint(equalTo: centerXAnchor), image.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        face.frame = bounds
        CATransaction.commit()
    }
}

/// A rounded card holding rows, with hairlines between them that stop short of the left edge.
private final class Card: NSView {
    private var separators: [NSView] = []
    private weak var lastRow: NSView?

    init(_ rows: [NSView]) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .trailing
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        lastRow = rows.last
        for (i, row) in rows.enumerated() {
            if i > 0 {
                let line = NSView()
                line.wantsLayer = true
                line.translatesAutoresizingMaskIntoConstraints = false
                line.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                separators.append(line)
                stack.addArrangedSubview(line)
                line.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -16).isActive = true
            }
            stack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    func setLastRowVisible(_ visible: Bool) {
        lastRow?.isHidden = !visible
        separators.last?.isHidden = !visible
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = PeekControlStyle.isDark(self)
            layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.055) : NSColor.white).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = dark ? 0 : 0.04
            layer?.shadowRadius = 3
            layer?.shadowOffset = CGSize(width: 0, height: -1)
            for line in separators { line.layer?.backgroundColor = NSColor.separatorColor.cgColor }
        }
    }
}
