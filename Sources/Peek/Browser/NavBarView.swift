import AppKit

/// Address field that selects everything on the first click, like every browser does.
final class AddressField: NSTextField {
    var onFocus: (() -> Void)?

    override func becomeFirstResponder() -> Bool {
        onFocus?()
        let ok = super.becomeFirstResponder()
        if ok {
            DispatchQueue.main.async { self.currentEditor()?.selectAll(nil) }
        }
        return ok
    }
}

/// The toolbar under the tabs. It shares the active tab's color, so tab, toolbar and page header read as one.
final class NavBarView: NSView {
    static let height: CGFloat = 40
    /// Every control in the row is this tall.
    static let controlHeight: CGFloat = 28
    /// The gap from the row's ends to the first and last controls: the same as above and below them, so
    /// the corner controls sit evenly in the card's corners.
    static let edge: CGFloat = (height - controlHeight) / 2

    let back = NavBarView.button(.back, "Back (⌘[)")
    let forward = NavBarView.button(.forward, "Forward (⌘])")
    let reload = NavBarView.button(.reload, "Reload (⌘R)")
    let address = AddressField()
    private let resultMode = ModeSwitch()
    var onResultMode: ((Bool, String) -> Void)?
    let addressPill = NSView()
    /// 10pt for plain text; 2pt when the engine menu leads, so it sits evenly inside the bar.
    private var locationLeading: NSLayoutConstraint!
    let shield = NavBarView.button(.shieldOn, "Ad and tracker blocker")
    let pictureInPicture = NavBarView.button(.pipEnter, "Enter Picture in Picture")
    let extensions = NSStackView()
    let unpinnedExtensions = NavBarView.button(.puzzle, "Unpinned Extensions")
    /// Dia's "Chat" pill at the right end of the URL row.
    let chat = HoverButton()
    /// Coding agents running on this Mac: a pill with their count, a dot that glows while one works.
    let agents = HoverButton()
    private var agentSessions: [AgentSession] = []
    private var foreground: NSColor = .labelColor
    private var shieldOn = true
    /// The URL field's rounded background shows only while hovered or being edited.
    private var addressHovered = false { didSet { updateAddressPresentation() } }
    private var addressEditing = false { didSet { updateAddressPresentation() } }
    private var pageURL: URL?
    private var pageTitle = ""
    private var resultQuery: String?
    private var resultDraft: String?
    private var showingChatResult = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true

        address.placeholderString = "Search or enter address"
        address.setAccessibilityLabel("Address and search")
        address.font = .systemFont(ofSize: 13)
        address.isBordered = false
        address.drawsBackground = false
        address.focusRingType = .none
        address.lineBreakMode = .byTruncatingTail
        address.cell?.isScrollable = true
        address.cell?.wraps = false
        resultMode.isHidden = true
        resultMode.onChange = { [weak self] _ in self?.changeResultMode() }
        resultMode.setContentHuggingPriority(.required, for: .horizontal)
        resultMode.setContentCompressionResistancePriority(.required, for: .horizontal)
        let location = NSStackView(views: [resultMode, address])
        location.orientation = .horizontal
        location.alignment = .centerY
        location.spacing = 8
        location.detachesHiddenViews = true
        addressPill.wantsLayer = true
        addressPill.layer?.cornerRadius = 8
        extensions.orientation = .horizontal
        extensions.spacing = 0

        let left = NSStackView(views: [back, forward, reload])
        left.spacing = 4
        unpinnedExtensions.isHidden = true
        pictureInPicture.isHidden = true
        agents.isHidden = true
        let right = NSStackView(views: [extensions, unpinnedExtensions, pictureInPicture, shield, agents, chat])
        right.spacing = 4
        for v in [left, addressPill, location, right] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        locationLeading = location.leadingAnchor.constraint(equalTo: addressPill.leadingAnchor, constant: 10)
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.edge),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            addressPill.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 6),
            addressPill.trailingAnchor.constraint(equalTo: right.leadingAnchor, constant: -6),
            addressPill.centerYAnchor.constraint(equalTo: centerYAnchor),
            addressPill.heightAnchor.constraint(equalToConstant: 28),
            locationLeading,
            location.trailingAnchor.constraint(equalTo: addressPill.trailingAnchor, constant: -10),
            location.centerYAnchor.constraint(equalTo: addressPill.centerYAnchor),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.edge),
            right.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        address.setContentHuggingPriority(.defaultLow, for: .horizontal)
        // A long URL is truncated; it must never push the window wider.
        address.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addressPill.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                                   owner: self, userInfo: ["address": true]))
        address.onFocus = { [weak self] in self?.addressEditing = true }
        NotificationCenter.default.addObserver(forName: NSControl.textDidChangeNotification, object: address, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.resultQuery != nil else { return }
                self.resultDraft = self.address.currentEditor()?.string ?? self.address.stringValue
            }
        }
        NotificationCenter.default.addObserver(forName: NSControl.textDidEndEditingNotification, object: address, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.address.currentEditor() == nil else { return }
                self.addressEditing = false
            }
        }

        agents.imagePosition = .imageLeading
        agents.imageHugsTitle = true
        agents.cornerRadius = 10
        agents.horizontalPadding = 8
        agents.translatesAutoresizingMaskIntoConstraints = false
        agents.heightAnchor.constraint(equalToConstant: Self.controlHeight).isActive = true
        chat.imagePosition = .imageLeading
        chat.imageHugsTitle = true
        chat.cornerRadius = 10
        chat.horizontalPadding = 12
        chat.toolTip = "Ask about this page (⌘E)"
        chat.translatesAutoresizingMaskIntoConstraints = false
        // As tall as the icon buttons, so whichever control ends the row sits `edge` from the side and top.
        chat.heightAnchor.constraint(equalToConstant: Self.controlHeight).isActive = true
        apply(color: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseEntered(with event: NSEvent) {
        if event.trackingArea?.userInfo?["address"] != nil { addressHovered = true }
    }

    override func mouseExited(with event: NSEvent) {
        if event.trackingArea?.userInfo?["address"] != nil { addressHovered = false }
    }

    private func updateAddressPill() {
        let alpha: CGFloat = addressEditing ? 0.08 : (addressHovered ? 0.06 : 0)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            BrowserMotion.setBackground(foreground.withAlphaComponent(alpha).cgColor, of: addressPill, duration: 0.15)
        }
    }

    func showAddress(_ url: URL?, title: String, result: WebSearch?, isChat: Bool) {
        pageURL = url
        pageTitle = title
        if resultQuery != result?.query || showingChatResult != isChat { resultDraft = nil }
        resultQuery = result?.query
        showingChatResult = isChat
        // Without AI there's nothing to switch to: results pages show just the query.
        let showsMode = result != nil && Prefs.aiEnabled
        BrowserMotion.setHidden(!showsMode, resultMode, pop: true)
        // The menu is 4pt shorter than the bar: an equal 2pt inset on the left keeps it concentric.
        locationLeading.constant = showsMode ? 2 : 10
        if let engine = result?.engineName {
            resultMode.titles = [engine, "Chat"]
            resultMode.setSelected(isChat ? 1 : 0, animated: !resultMode.isHidden)
        }
        updateAddressPresentation()
    }

    var addressInput: String { address.currentEditor()?.string ?? resultDraft ?? address.stringValue }

    func clearResultDraft() { resultDraft = nil }

    private func changeResultMode() {
        let text = addressInput
        resultDraft = nil
        onResultMode?(resultMode.selected == 1, text)
    }

    private func updateAddressPresentation() {
        updateAddressPill()
        guard address.currentEditor() == nil else { return }
        let reveal = addressHovered || addressEditing
        address.cell?.isScrollable = reveal
        if let resultQuery { address.stringValue = (addressEditing ? resultDraft : nil) ?? resultQuery; return }
        guard let pageURL else { address.stringValue = ""; return }
        if reveal || !["http", "https"].contains(pageURL.scheme?.lowercased() ?? "") {
            address.stringValue = Browser.display(pageURL)
            return
        }
        guard let host = pageURL.host else { address.stringValue = Browser.display(pageURL); return }
        let domain = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        var title = pageTitle.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if (domain == "youtube.com" || domain.hasSuffix(".youtube.com")), title.hasSuffix(" - YouTube") {
            title.removeLast(" - YouTube".count)
        }
        if title == domain || title == host || title == Browser.newTabTitle { title = "" }
        let text = NSMutableAttributedString(string: domain + "/", attributes: [.foregroundColor: foreground])
        if !title.isEmpty {
            text.append(NSAttributedString(string: "  " + title, attributes: [
                .foregroundColor: foreground.withAlphaComponent(0.64),
            ]))
        }
        text.addAttribute(.font, value: NSFont.systemFont(ofSize: 13), range: NSRange(location: 0, length: text.length))
        address.attributedStringValue = text
    }

    static func button(_ icon: HugeIcon, _ tip: String) -> HoverButton {
        let b = HoverButton()
        b.image = icon.image(size: 17, label: tip)
        b.toolTip = tip
        b.setAccessibilityLabel(tip.components(separatedBy: " (").first)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 28).isActive = true
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return b
    }

    /// Takes on the page's header color (nil: the neutral card color).
    func apply(color: NSColor?) {
        foreground = resolve(color?.contrastingText ?? .labelColor)
        resultMode.tint = foreground
        address.textColor = foreground
        updateAddressPresentation()
        address.placeholderAttributedString = NSAttributedString(string: "Search or enter address", attributes: [
            .foregroundColor: foreground.withAlphaComponent(0.55), .font: NSFont.systemFont(ofSize: 13),
        ])
        // 0.78 keeps toolbar icons above 4.5:1 against both the light and dark page colors.
        for b in [back, forward, reload] { b.contentTintColor = foreground.withAlphaComponent(0.78) }
        for case let b as NSButton in extensions.arrangedSubviews { b.contentTintColor = foreground.withAlphaComponent(0.78) }
        unpinnedExtensions.contentTintColor = foreground.withAlphaComponent(0.78)
        pictureInPicture.contentTintColor = foreground.withAlphaComponent(0.78)
        tintShield()
        chat.image = HugeIcon.chat.image(size: 16, stroke: 1.7)
        chat.contentTintColor = foreground
        chat.attributedTitle = NSAttributedString(string: "\u{2009}Chat", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: foreground,
        ])
        styleAgents()
        chat.baseColor = foreground.withAlphaComponent(0.08)
        chat.hoverColor = foreground.withAlphaComponent(0.14)
        for case let b as HoverButton in [back, forward, reload, shield, pictureInPicture, unpinnedExtensions] + extensions.arrangedSubviews {
            b.hoverColor = foreground.withAlphaComponent(0.08)
        }
    }

    /// Layer colors don't follow light/dark mode by themselves, so the window re-applies them.
    var onAppearanceChange: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    /// Shows the agents pill for these sessions (hidden when there are none).
    func showAgents(_ sessions: [AgentSession]) {
        let changed = sessions != agentSessions
        agentSessions = sessions
        if agents.isHidden != sessions.isEmpty { BrowserMotion.setHidden(sessions.isEmpty, agents, pop: true) }
        if changed { styleAgents() }
    }

    private func styleAgents() {
        let working = agentSessions.filter { $0.status == .working }.count
        let waiting = agentSessions.filter { $0.status == .waiting }.count
        let title = NSMutableAttributedString()
        // The dot: green while an agent works, amber when one waits for you, gray when all are idle.
        let dot: NSColor = working > 0 ? .systemGreen : (waiting > 0 ? .systemOrange : foreground.withAlphaComponent(0.35))
        title.append(NSAttributedString(string: "\u{25CF}\u{2009}", attributes: [
            .font: NSFont.systemFont(ofSize: 8), .foregroundColor: dot, .baselineOffset: 1.5,
        ]))
        title.append(NSAttributedString(string: "\(agentSessions.count)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium), .foregroundColor: foreground,
        ]))
        agents.attributedTitle = title
        agents.image = HugeIcon.agents.image(size: 16, stroke: 1.6)
        agents.contentTintColor = foreground.withAlphaComponent(0.78)
        agents.hoverColor = foreground.withAlphaComponent(0.08)
        let summary = [working > 0 ? "\(working) working" : nil, waiting > 0 ? "\(waiting) waiting for you" : nil]
            .compactMap { $0 }.joined(separator: ", ")
        let tip = agentSessions.count == 1 ? "1 agent" : "\(agentSessions.count) agents"
        agents.toolTip = summary.isEmpty ? "\(tip) on this Mac" : "\(tip): \(summary)"
        agents.setAccessibilityLabel(agents.toolTip)
    }

    func setShield(on: Bool, available: Bool) {
        shieldOn = on
        shield.isEnabled = true // stays hoverable; clicking does nothing on pages without a site
        shield.image = (on ? HugeIcon.shieldOn : .shieldOff).image(size: 17)
        shield.setAccessibilityLabel(on ? "Blocker on for this site" : "Blocker off for this site")
        shield.toolTip = on ? "Blocking ads and trackers on this site. Click to turn off for this site."
                            : "Blocker is off for this site. Click to turn on."
        tintShield()
    }

    private func tintShield() {
        shield.contentTintColor = foreground.withAlphaComponent(shieldOn ? 0.85 : 0.55)
    }

}

/// The engine/Chat menu shown in the address bar on result pages: a compact rounded button with the
/// current choice and a chevron. Taller and narrower than a standard pop-up, in the toolbar's own colors.
final class ModeSwitch: HoverButton {
    var titles: [String] = [] { didSet { if titles != oldValue { updateTitle() } } }
    private(set) var selected = 0
    var onChange: ((Int) -> Void)?
    var tint: NSColor = .labelColor { didSet { updateTitle() } }

    override init() {
        super.init()
        imagePosition = .imageTrailing
        imageHugsTitle = true
        cornerRadius = 6 // the address bar's 8pt radius minus the 2pt inset
        horizontalPadding = 5
        target = self
        action = #selector(showMenu)
        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel("Show results from")
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 24).isActive = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError() }

    func setSelected(_ index: Int, animated: Bool) {
        guard titles.indices.contains(index) else { return }
        selected = index
        updateTitle()
    }

    private func updateTitle() {
        let name = titles.indices.contains(selected) ? titles[selected] : ""
        attributedTitle = NSAttributedString(string: name + "\u{2009}", attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium), .foregroundColor: tint,
        ])
        image = HugeIcon.chevronDown.image(size: 11, stroke: 2)
        contentTintColor = tint.withAlphaComponent(0.75)
        baseColor = tint.withAlphaComponent(0.1)
        hoverColor = tint.withAlphaComponent(0.17)
        setAccessibilityValue(name)
        invalidateIntrinsicContentSize()
    }

    @objc private func showMenu() {
        let menu = NSMenu()
        for (i, t) in titles.enumerated() {
            let item = NSMenuItem(title: t, action: #selector(pick(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            item.state = i == selected ? .on : .off
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: isFlipped ? bounds.height + 4 : -4), in: self)
    }

    @objc private func pick(_ item: NSMenuItem) {
        guard item.tag != selected else { return }
        setSelected(item.tag, animated: true)
        onChange?(item.tag)
    }
}
