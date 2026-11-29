import AppKit

/// Settings, laid out like System Settings: rounded groups of rows, a label on the left and a control on
/// the right, with an explanation under the group when one helps.
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private let chatgptStatus = NSTextField(labelWithString: "")
    private let chatgptButton = NSButton(title: "Connect…", target: nil, action: nil)
    private let modelPopup = NSPopUpButton()
    private let modelStatus = NSTextField(labelWithString: "")
    private let modelRefreshButton = NSButton(title: "Refresh", target: nil, action: nil)
    private var modelTask: Task<Void, Never>?
    private var modelError: String?
    private var didRequestModels = false
    private let cleanPopup = NSPopUpButton()
    private let searchPopup = NSPopUpButton()
    private let blockerSwitch = NSSwitch()
    private let blockerStatus = NSTextField(wrappingLabelWithString: "")
    private let updateButton = NSButton(title: "Update Now", target: nil, action: nil)
    private let allowlistLabel = NSTextField(labelWithString: "")
    private let clearAllowlist = NSButton(title: "Reset", target: nil, action: nil)

    private let cleanOptions: [(String, Int)] = [("Never", 0), ("After 1 hour", 1), ("After 6 hours", 6),
                                                 ("After 12 hours", 12), ("After 1 day", 24), ("After 1 week", 168)]
    private let searchOptions: [(String, String)] = [
        ("Google", "https://www.google.com/search?q=%s"),
        ("DuckDuckGo", "https://duckduckgo.com/?q=%s"),
        ("Kagi", "https://kagi.com/search?q=%s"),
        ("Bing", "https://www.bing.com/search?q=%s"),
    ]

    init() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 560),
                         styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Settings"
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        build()
        w.center()
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBlocker), name: .blockerListsDidChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refreshBlocker), name: .blockerStatusDidChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: Layout

    private func build() {
        guard let content = window?.contentView else { return }
        let background = NSVisualEffectView()
        background.material = .windowBackground
        background.blendingMode = .behindWindow
        background.state = .active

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
        let logo = NSImageView(image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)!
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))!)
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
        let ai = Self.group([Self.row(leading: account, trailing: chatgptButton),
                             Self.row(leading: modelText, trailing: modelControls)])
        let aiNote = Self.note("Ask and Chat run on your ChatGPT plan. To cap how much Peek can use, open ChatGPT ▸ Settings ▸ Usage.")

        // Browsing
        searchPopup.addItems(withTitles: searchOptions.map(\.0))
        searchPopup.selectItem(at: searchOptions.firstIndex { $0.1 == Prefs.searchTemplate } ?? 0)
        searchPopup.target = self
        searchPopup.action = #selector(searchChanged)
        cleanPopup.addItems(withTitles: cleanOptions.map(\.0))
        cleanPopup.selectItem(at: cleanOptions.firstIndex { $0.1 == Prefs.autoCleanHours } ?? 3)
        cleanPopup.target = self
        cleanPopup.action = #selector(cleanChanged)
        let browsing = Self.group([Self.row("Search engine", searchPopup), Self.row("Close unpinned tabs", cleanPopup)])
        let browsingNote = Self.note("Unpinned tabs you haven't looked at for this long are closed automatically. Pinned tabs always stay.")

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
        let privacy = Self.group([
            Self.row("Block ads and trackers", blockerSwitch),
            Self.row(leading: filtersText, trailing: updateButton),
            Self.row(leading: allowlistLabel, trailing: clearAllowlist),
        ])
        let privacyNote = Self.note("Uses uBlock Origin's lists: uBlock filters, EasyList, EasyPrivacy and Peter Lowe's list. Turn the blocker off for one site with the shield in the toolbar.")

        let stack = NSStackView(views: [
            Self.header("Ask & Chat"), ai, aiNote,
            Self.header("Browsing"), browsing, browsingNote,
            Self.header("Privacy"), privacy, privacyNote,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        for n in [aiNote, browsingNote] { stack.setCustomSpacing(24, after: n) }

        for v in [background, stack] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            background.topAnchor.constraint(equalTo: content.topAnchor), background.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            background.leadingAnchor.constraint(equalTo: content.leadingAnchor), background.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 44),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -24),
            content.widthAnchor.constraint(equalToConstant: 560),
        ])
        for v in stack.arrangedSubviews { v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
        refreshChatGPT()
        refreshBlocker()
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
        l.preferredMaxLayoutWidth = 500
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
            if acct.isConnected { loadModels(); window?.makeKeyAndOrderFront(nil) }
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

    @objc private func blockerChanged() {
        Prefs.blockerEnabled = blockerSwitch.state == .on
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

    func windowDidBecomeKey(_ notification: Notification) {
        refreshChatGPT()
        if !didRequestModels { loadModels() }
        refreshBlocker()
    }

    func windowWillClose(_ notification: Notification) {
        didRequestModels = false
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
            layer?.backgroundColor = (dark ? NSColor.white.withAlphaComponent(0.05) : NSColor.white.withAlphaComponent(0.7)).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }
}
