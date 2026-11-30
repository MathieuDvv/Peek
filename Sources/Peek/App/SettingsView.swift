import AppKit
import UniformTypeIdentifiers

/// The Settings page, shown in a tab: rounded groups of rows, a label on the left and a control on
/// the right, with an explanation under the group when one helps.
final class SettingsView: NSView {
    private let scroll = NSScrollView()
    private let chatgptStatus = NSTextField(labelWithString: "")
    private let chatgptButton = NSButton(title: "Connect…", target: nil, action: nil)
    private let modelPopup = NSPopUpButton()
    private let modelStatus = NSTextField(labelWithString: "")
    private let modelRefreshButton = NSButton(title: "Refresh", target: nil, action: nil)
    private var modelTask: Task<Void, Never>?
    private var modelError: String?
    private var didRequestModels = false
    private let cleanPopup = NSPopUpButton()
    private let sleepPopup = NSPopUpButton()
    private let littlePeekSwitch = NSSwitch()
    private let quickPeekPopup = NSPopUpButton()
    private let quickPeekStatus = NSTextField(wrappingLabelWithString: "")
    private let summarizeSwitch = NSSwitch()
    private let newTabButtonPopup = NSPopUpButton()
    private let searchPopup = NSPopUpButton()
    private let themeControl = NSSegmentedControl(labels: ["System", "Light", "Dark"], trackingMode: .selectOne,
                                                  target: nil, action: nil)
    private let themeValues = ["system", "light", "dark"]
    private let defaultStatus = NSTextField(labelWithString: "")
    private let defaultButton = NSButton(title: "Make Default", target: nil, action: nil)
    private let blockerSwitch = NSSwitch()
    private let webSearchSwitch = NSSwitch()
    private let blockerStatus = NSTextField(wrappingLabelWithString: "")
    private let updateButton = NSButton(title: "Update Now", target: nil, action: nil)
    private let allowlistLabel = NSTextField(labelWithString: "")
    private let clearAllowlist = NSButton(title: "Reset", target: nil, action: nil)
    private let permissionStatus = NSTextField(labelWithString: "")
    private let resetPermissions = NSButton(title: "Reset…", target: nil, action: nil)
    private var websiteData: WebsiteDataWindow?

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
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBlocker), name: .blockerListsDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBlocker), name: .blockerStatusDidChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = Chrome.page.cgColor }
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    /// Fresh account, model and blocker state each time the page is shown.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { didRequestModels = false; return }
        refreshDefaultBrowser()
        refreshChatGPT()
        if !didRequestModels { loadModels() }
        refreshBlocker()
        refreshControls()
    }

    private func build() {
        let content = FlippedView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = content
        content.translatesAutoresizingMaskIntoConstraints = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            content.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            content.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
        ])
        let title = NSTextField(labelWithString: "Settings")
        title.font = .systemFont(ofSize: 26, weight: .semibold)
        title.setAccessibilityRole(.staticText)

        // Ask & Chat
        chatgptButton.target = self
        chatgptButton.action = #selector(toggleChatGPT)
        chatgptButton.bezelStyle = .push
        chatgptStatus.font = .systemFont(ofSize: 12)
        chatgptStatus.textColor = .secondaryLabelColor
        chatgptStatus.lineBreakMode = .byTruncatingTail
        chatgptStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        modelPopup.target = self
        modelPopup.action = #selector(modelChanged(_:))
        modelPopup.autoenablesItems = false
        modelRefreshButton.target = self
        modelRefreshButton.action = #selector(loadModels)
        modelRefreshButton.bezelStyle = .push
        let modelControls = NSStackView(views: [modelPopup, modelRefreshButton])
        let modelTitle = NSTextField(labelWithString: "Model")
        modelStatus.font = .systemFont(ofSize: 11.5)
        modelStatus.textColor = .secondaryLabelColor
        modelStatus.lineBreakMode = .byTruncatingTail
        modelStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let modelText = NSStackView(views: [modelTitle, modelStatus])
        modelText.orientation = .vertical
        modelText.alignment = .leading
        modelText.spacing = 2
        let accountTitle = NSTextField(labelWithString: "ChatGPT account")
        accountTitle.font = .systemFont(ofSize: 13)
        let accountText = NSStackView(views: [accountTitle, chatgptStatus])
        accountText.orientation = .vertical
        accountText.alignment = .leading
        accountText.spacing = 2
        let logo = NSImageView(image: HugeIcon.sparkles.image(size: 18, stroke: 1.7))
        logo.contentTintColor = .white
        let logoTile = NSView()
        logoTile.wantsLayer = true
        logoTile.layer?.cornerRadius = 8
        logoTile.layer?.backgroundColor = NSColor.black.cgColor
        logo.translatesAutoresizingMaskIntoConstraints = false
        logoTile.addSubview(logo)
        NSLayoutConstraint.activate([
            logoTile.widthAnchor.constraint(equalToConstant: 32), logoTile.heightAnchor.constraint(equalToConstant: 32),
            logo.centerXAnchor.constraint(equalTo: logoTile.centerXAnchor), logo.centerYAnchor.constraint(equalTo: logoTile.centerYAnchor),
        ])
        let account = NSStackView(views: [logoTile, accountText])
        account.spacing = 10
        webSearchSwitch.state = Prefs.webSearchEnabled ? .on : .off
        webSearchSwitch.target = self
        webSearchSwitch.action = #selector(webSearchChanged)
        webSearchSwitch.setAccessibilityLabel("Search the web when answering")
        summarizeSwitch.target = self
        summarizeSwitch.action = #selector(summarizeChanged)
        summarizeSwitch.setAccessibilityLabel("Summarize pages automatically")
        let ai = Self.group([Self.row(leading: account, trailing: chatgptButton),
                             Self.row(leading: modelText, trailing: modelControls),
                             Self.row("Search the web when answering", webSearchSwitch),
                             Self.row("Summarize pages automatically", summarizeSwitch)])
        let aiNote = Self.note("Ask and Chat run on your ChatGPT plan. Auto-summary sends page text when the Chat panel is open.")

        // Browsing
        searchPopup.addItems(withTitles: searchOptions.map(\.0))
        searchPopup.selectItem(at: searchOptions.firstIndex { $0.1 == Prefs.searchTemplate } ?? 0)
        searchPopup.target = self
        searchPopup.action = #selector(searchChanged)
        cleanPopup.addItems(withTitles: cleanOptions.map(\.0))
        cleanPopup.selectItem(at: cleanOptions.firstIndex { $0.1 == Prefs.autoCleanHours } ?? 3)
        cleanPopup.target = self
        cleanPopup.action = #selector(cleanChanged)
        sleepPopup.addItems(withTitles: sleepOptions.map(\.0))
        sleepPopup.target = self
        sleepPopup.action = #selector(sleepChanged)
        sleepPopup.setAccessibilityLabel("Put inactive tabs to sleep")
        littlePeekSwitch.target = self
        littlePeekSwitch.action = #selector(littlePeekChanged)
        littlePeekSwitch.setAccessibilityLabel("Open external links in Little Peek")
        quickPeekPopup.addItems(withTitles: QuickPeek.shortcuts.map(\.title))
        quickPeekPopup.target = self
        quickPeekPopup.action = #selector(quickPeekChanged)
        quickPeekPopup.setAccessibilityLabel("Quick Peek shortcut")
        quickPeekStatus.font = .systemFont(ofSize: 11.5)
        quickPeekStatus.textColor = .secondaryLabelColor
        let quickPeekText = NSStackView(views: [NSTextField(labelWithString: "Quick Peek shortcut"), quickPeekStatus])
        quickPeekText.orientation = .vertical
        quickPeekText.alignment = .leading
        quickPeekText.spacing = 2
        newTabButtonPopup.addItems(withTitles: ["At the right edge", "After the tabs"])
        newTabButtonPopup.selectItem(at: Prefs.newTabButtonAfterTabs ? 1 : 0)
        newTabButtonPopup.target = self
        newTabButtonPopup.action = #selector(newTabButtonChanged)
        newTabButtonPopup.setAccessibilityLabel("New tab button")
        themeControl.selectedSegment = themeValues.firstIndex(of: Prefs.theme) ?? 0
        themeControl.target = self
        themeControl.action = #selector(themeChanged)
        themeControl.setAccessibilityLabel("Appearance")
        defaultButton.target = self
        defaultButton.action = #selector(makeDefault)
        defaultButton.bezelStyle = .push
        defaultStatus.font = .systemFont(ofSize: 12)
        defaultStatus.textColor = .secondaryLabelColor
        let defaultTitle = NSTextField(labelWithString: "Default browser")
        defaultTitle.font = .systemFont(ofSize: 13)
        let defaultText = NSStackView(views: [defaultTitle, defaultStatus])
        defaultText.orientation = .vertical
        defaultText.alignment = .leading
        defaultText.spacing = 2
        let appearance = Self.group([Self.row("Appearance", themeControl),
                                     Self.row("New tab button", newTabButtonPopup),
                                     Self.row(leading: defaultText, trailing: defaultButton),
                                     Self.row("Open external links in Little Peek", littlePeekSwitch),
                                     Self.row(leading: quickPeekText, trailing: quickPeekPopup)])
        NotificationCenter.default.addObserver(self, selector: #selector(refreshDefaultBrowser),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        let browsing = Self.group([Self.row("Search engine", searchPopup),
                                   Self.row("Put inactive tabs to sleep", sleepPopup),
                                   Self.row("Close unpinned tabs", cleanPopup)])
        let browsingNote = Self.note("Sleeping tabs reload when selected and restore their scroll position. Their back and forward history is cleared.")

        // Privacy
        blockerSwitch.state = Prefs.blockerEnabled ? .on : .off
        blockerSwitch.target = self
        blockerSwitch.action = #selector(blockerChanged)
        updateButton.target = self
        updateButton.action = #selector(updateLists)
        updateButton.bezelStyle = .push
        clearAllowlist.target = self
        clearAllowlist.action = #selector(resetAllowlist)
        clearAllowlist.bezelStyle = .push
        blockerStatus.font = .systemFont(ofSize: 12)
        blockerStatus.textColor = .secondaryLabelColor
        blockerStatus.preferredMaxLayoutWidth = 320
        allowlistLabel.font = .systemFont(ofSize: 13)
        let filtersTitle = NSTextField(labelWithString: "Filter lists")
        filtersTitle.font = .systemFont(ofSize: 13)
        let filtersText = NSStackView(views: [filtersTitle, blockerStatus])
        filtersText.orientation = .vertical
        filtersText.alignment = .leading
        filtersText.spacing = 2
        resetPermissions.target = self
        resetPermissions.action = #selector(resetSitePermissions)
        resetPermissions.bezelStyle = .push
        permissionStatus.font = .systemFont(ofSize: 12)
        permissionStatus.textColor = .secondaryLabelColor
        let permissionsText = NSStackView(views: [NSTextField(labelWithString: "Camera and microphone"), permissionStatus])
        permissionsText.orientation = .vertical
        permissionsText.alignment = .leading
        permissionsText.spacing = 2
        let manageData = NSButton(title: "Manage…", target: self, action: #selector(manageWebsiteData))
        manageData.bezelStyle = .push
        let privacy = Self.group([
            Self.row("Block ads and trackers", blockerSwitch),
            Self.row(leading: filtersText, trailing: updateButton),
            Self.row(leading: allowlistLabel, trailing: clearAllowlist),
            Self.row(leading: permissionsText, trailing: resetPermissions),
            Self.row("Website data", manageData),
        ])
        let privacyNote = Self.note("Uses uBlock Origin's lists: uBlock filters, EasyList, EasyPrivacy and Peter Lowe's list. Turn the blocker off for one site with the shield in the toolbar.")

        let stack = NSStackView(views: [
            Self.padded(title),
            Self.header("General"), appearance,
            Self.header("Ask & Chat"), ai, aiNote,
            Self.header("Browsing"), browsing, browsingNote,
            Self.header("Privacy"), privacy, privacyNote,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for n in [aiNote, browsingNote] { stack.setCustomSpacing(24, after: n) }
        stack.setCustomSpacing(20, after: stack.arrangedSubviews[0])
        stack.setCustomSpacing(24, after: appearance)

        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            // A centered, readable column, like the answer pages.
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 40),
            stack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            stack.widthAnchor.constraint(equalToConstant: 600).withPriority(.preferred),
            stack.widthAnchor.constraint(lessThanOrEqualTo: content.widthAnchor, constant: -48),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -40),
        ])
        for v in stack.arrangedSubviews { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        refreshChatGPT()
        refreshBlocker()
        refreshControls()
    }

    private func refreshControls() {
        sleepPopup.selectItem(at: sleepOptions.firstIndex { $0.1 == Prefs.sleepMinutes } ?? 2)
        littlePeekSwitch.state = Prefs.littlePeek ? .on : .off
        summarizeSwitch.state = Prefs.summarizeOnOpen ? .on : .off
        quickPeekPopup.selectItem(at: QuickPeek.shortcuts.firstIndex { $0.id == Prefs.quickPeekShortcut } ?? 0)
        quickPeekStatus.stringValue = QuickPeek.shared.registrationFailed ? "This shortcut is unavailable. Choose another." : ""
        quickPeekStatus.isHidden = quickPeekStatus.stringValue.isEmpty
        let count = SitePermissions.siteCount
        permissionStatus.stringValue = count == 0 ? "No saved answers" : "Saved answers for \(count) \(count == 1 ? "site" : "sites")"
        resetPermissions.isEnabled = count > 0
    }

    @objc private func sleepChanged() {
        guard sleepOptions.indices.contains(sleepPopup.indexOfSelectedItem) else { return }
        Prefs.sleepMinutes = sleepOptions[sleepPopup.indexOfSelectedItem].1
    }

    @objc private func littlePeekChanged() { Prefs.littlePeek = littlePeekSwitch.state == .on }
    @objc private func newTabButtonChanged() {
        Prefs.newTabButtonAfterTabs = newTabButtonPopup.indexOfSelectedItem == 1
        for window in AppDelegate.shared.windows { window.strip.needsLayout = true }
    }
    @objc private func summarizeChanged() { Prefs.summarizeOnOpen = summarizeSwitch.state == .on }

    @objc private func quickPeekChanged() {
        guard QuickPeek.shortcuts.indices.contains(quickPeekPopup.indexOfSelectedItem) else { return }
        Prefs.quickPeekShortcut = QuickPeek.shortcuts[quickPeekPopup.indexOfSelectedItem].id
        QuickPeek.shared.registerHotKey()
        refreshControls()
    }

    @objc private func resetSitePermissions() {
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

    @objc private func manageWebsiteData() {
        guard let window, websiteData == nil else { return }
        let manager = WebsiteDataWindow()
        websiteData = manager
        manager.present(in: window) { [weak self] in self?.websiteData = nil }
    }

    private static func header(_ text: String) -> NSView {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 13, weight: .semibold)
        return padded(l)
    }

    private static func note(_ text: String) -> NSView {
        let l = NSTextField(wrappingLabelWithString: text)
        l.font = .systemFont(ofSize: 11.5)
        l.textColor = .secondaryLabelColor
        l.preferredMaxLayoutWidth = 560
        return padded(l)
    }

    private static func padded(_ l: NSView) -> NSView {
        let v = NSView()
        l.translatesAutoresizingMaskIntoConstraints = false
        v.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 4),
            l.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -4),
            l.topAnchor.constraint(equalTo: v.topAnchor), l.bottomAnchor.constraint(equalTo: v.bottomAnchor),
        ])
        return v
    }

    private static func row(_ title: String, _ control: NSView) -> NSView {
        let l = NSTextField(labelWithString: title)
        l.font = .systemFont(ofSize: 13)
        return row(leading: l, trailing: control)
    }

    private static func row(leading: NSView, trailing: NSView) -> NSView {
        let r = NSStackView(views: [leading, NSView(), trailing])
        r.alignment = .centerY
        r.spacing = 10
        r.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 12)
        r.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        return r
    }

    /// A rounded group with hairline separators between rows.
    private static func group(_ rows: [NSView]) -> NSView {
        let box = GroupView()
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.translatesAutoresizingMaskIntoConstraints = false
        for (i, r) in rows.enumerated() {
            if i > 0 {
                let sep = NSBox()
                sep.boxType = .separator
                stack.addArrangedSubview(sep)
                sep.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28).isActive = true
            }
            stack.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        box.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: box.topAnchor), stack.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: box.leadingAnchor), stack.trailingAnchor.constraint(equalTo: box.trailingAnchor),
        ])
        return box
    }

    // MARK: ChatGPT

    private func refreshChatGPT() {
        let acct = ChatGPTAccount.shared
        let connected = acct.isConnected
        if connected {
            chatgptButton.title = "Disconnect"
            chatgptStatus.stringValue = acct.email.map { "Connected as \($0)" } ?? "Connected"
        } else {
            chatgptButton.title = "Connect…"
            chatgptStatus.stringValue = "Sign in to use Ask and Chat"
        }
        let models = connected ? acct.cachedModels : []
        modelStatus.stringValue = modelError ?? (modelTask == nil ? "" : "Loading models…")
        modelStatus.toolTip = modelError
        modelStatus.isHidden = modelStatus.stringValue.isEmpty
        modelPopup.removeAllItems()
        for model in models {
            let item = NSMenuItem(title: model.displayName, action: #selector(modelChanged(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = model.slug
            modelPopup.menu?.addItem(item)
        }
        if models.isEmpty {
            let placeholder: String
            if !connected { placeholder = "Connect first" }
            else if modelTask != nil { placeholder = "Loading…" }
            else if modelError != nil { placeholder = "Unavailable" }
            else { placeholder = "No models available" }
            modelPopup.addItem(withTitle: placeholder)
        } else if let index = models.firstIndex(where: { $0.slug == acct.model }) {
            modelPopup.selectItem(at: index)
        } else {
            modelPopup.selectItem(at: 0)
        }
        modelPopup.isEnabled = !models.isEmpty
        modelRefreshButton.title = modelError == nil ? "Refresh" : "Retry"
        modelRefreshButton.isEnabled = connected && modelTask == nil
    }

    @objc private func loadModels() {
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

    @objc private func toggleChatGPT() {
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
        chatgptStatus.stringValue = "Finish signing in in the new tab…"
        Task { @MainActor in
            do {
                try await acct.connect()
            } catch {
                chatgptStatus.stringValue = error.localizedDescription
            }
            chatgptButton.isEnabled = true
            // Sign-in happens in another tab; come back here once it's done.
            if acct.isConnected { loadModels(); AppDelegate.shared.showSettings(nil) }
        }
    }

    @objc private func modelChanged(_ sender: Any) {
        guard let item = (sender as? NSMenuItem) ?? modelPopup.selectedItem,
              let slug = item.representedObject as? String else { return }
        modelPopup.select(item)
        ChatGPTAccount.shared.model = slug
    }

    // MARK: Browsing

    @objc private func cleanChanged() { Prefs.autoCleanHours = cleanOptions[cleanPopup.indexOfSelectedItem].1 }
    @objc private func searchChanged() { Prefs.searchTemplate = searchOptions[searchPopup.indexOfSelectedItem].1 }

    // MARK: Privacy

    // MARK: Default browser

    private static var isDefaultBrowser: Bool {
        guard let probe = URL(string: "https://example.com"),
              let handler = NSWorkspace.shared.urlForApplication(toOpen: probe) else { return false }
        return handler.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
            || Bundle(url: handler)?.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    @objc private func refreshDefaultBrowser() {
        let isDefault = Self.isDefaultBrowser
        defaultStatus.stringValue = isDefault ? "Peek opens your links" : "Links open in another browser"
        defaultButton.title = isDefault ? "Default" : "Make Default"
        defaultButton.isEnabled = !isDefault
    }

    /// Asks macOS to make Peek the handler for web links and pages; macOS confirms with the user.
    @objc private func makeDefault() {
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

    @objc private func themeChanged() { Prefs.theme = themeValues[max(0, themeControl.selectedSegment)] }

    @objc private func webSearchChanged() { Prefs.webSearchEnabled = webSearchSwitch.state == .on }

    @objc private func blockerChanged() {
        Prefs.blockerEnabled = blockerSwitch.state == .on
        ContentBlocker.shared.start()
        ContentBlocker.shared.reapplyAll()
        NotificationCenter.default.post(name: .blockerStatusDidChange, object: nil)
    }

    @objc private func updateLists() {
        ContentBlocker.shared.update(force: true)
        refreshBlocker()
    }

    @objc private func resetAllowlist() {
        Prefs.blockerAllowlist = []
        ContentBlocker.shared.reapplyAll()
        NotificationCenter.default.post(name: .blockerStatusDidChange, object: nil)
    }

    @objc private func refreshBlocker() {
        blockerStatus.stringValue = ContentBlocker.shared.statusText
        updateButton.isEnabled = !ContentBlocker.shared.isUpdating
        let n = Prefs.blockerAllowlist.count
        allowlistLabel.stringValue = n == 0 ? "No sites with the blocker turned off"
                                            : "Blocker off on \(n) site\(n == 1 ? "" : "s")"
        clearAllowlist.isEnabled = n > 0
    }

}

/// The rounded background of a settings group.
private final class GroupView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 0.5
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            // Visibly set off from the page in both modes.
            layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.06) : NSColor.black.withAlphaComponent(0.035)).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}
