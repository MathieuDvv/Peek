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

    let back = NavBarView.button("chevron.left", "Back (⌘[)")
    let forward = NavBarView.button("chevron.right", "Forward (⌘])")
    let reload = NavBarView.button("arrow.clockwise", "Reload (⌘R)")
    let address = AddressField()
    private let resultMode = NSPopUpButton()
    var onResultMode: ((Bool, String) -> Void)?
    private let addressPill = NSView()
    let shield = NavBarView.button("shield.lefthalf.filled", "Ad and tracker blocker")
    let pictureInPicture = NavBarView.button("pip.enter", "Enter Picture in Picture")
    let extensions = NSStackView()
    let unpinnedExtensions = NavBarView.button("puzzlepiece.extension", "Unpinned Extensions")
    let downloads = DownloadsButton()
    /// Dia's "Chat" pill at the right end of the URL row.
    let chat = HoverButton()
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
        address.font = .systemFont(ofSize: 13)
        address.isBordered = false
        address.drawsBackground = false
        address.focusRingType = .none
        address.lineBreakMode = .byTruncatingTail
        address.cell?.isScrollable = true
        address.cell?.wraps = false
        resultMode.controlSize = .small
        resultMode.bezelStyle = .recessed
        resultMode.wantsLayer = true
        resultMode.layer?.cornerRadius = 7
        resultMode.isHidden = true
        resultMode.target = self
        resultMode.action = #selector(changeResultMode)
        resultMode.setAccessibilityLabel("Result mode")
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
        let right = NSStackView(views: [extensions, unpinnedExtensions, pictureInPicture, downloads, shield, chat])
        right.spacing = 4
        for v in [left, addressPill, location, right] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            left.centerYAnchor.constraint(equalTo: centerYAnchor),
            addressPill.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 6),
            addressPill.trailingAnchor.constraint(equalTo: right.leadingAnchor, constant: -6),
            addressPill.centerYAnchor.constraint(equalTo: centerYAnchor),
            addressPill.heightAnchor.constraint(equalToConstant: 28),
            location.leadingAnchor.constraint(equalTo: addressPill.leadingAnchor, constant: 10),
            location.trailingAnchor.constraint(equalTo: addressPill.trailingAnchor, constant: -10),
            location.centerYAnchor.constraint(equalTo: addressPill.centerYAnchor),
            right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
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

        chat.imagePosition = .imageLeading
        chat.imageHugsTitle = true
        chat.cornerRadius = 10
        chat.horizontalPadding = 12
        chat.toolTip = "Ask about this page (⌘E)"
        chat.translatesAutoresizingMaskIntoConstraints = false
        chat.heightAnchor.constraint(equalToConstant: 30).isActive = true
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
        resultMode.isHidden = result == nil
        if let engine = result?.engineName {
            if resultMode.itemArray.first?.title != engine {
                resultMode.removeAllItems()
                resultMode.addItems(withTitles: [engine, "Chat"])
            }
            resultMode.selectItem(at: isChat ? 1 : 0)
        }
        updateAddressPresentation()
    }

    var addressInput: String { address.currentEditor()?.string ?? resultDraft ?? address.stringValue }

    func clearResultDraft() { resultDraft = nil }

    @objc private func changeResultMode() {
        let text = addressInput
        resultDraft = nil
        onResultMode?(resultMode.indexOfSelectedItem == 1, text)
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
                .foregroundColor: foreground.withAlphaComponent(0.58),
            ]))
        }
        text.addAttribute(.font, value: NSFont.systemFont(ofSize: 13), range: NSRange(location: 0, length: text.length))
        address.attributedStringValue = text
    }

    static func button(_ symbol: String, _ tip: String) -> HoverButton {
        let b = HoverButton()
        b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        b.toolTip = tip
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 28).isActive = true
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return b
    }

    /// Takes on the page's header color (nil: the neutral card color).
    func apply(color: NSColor?) {
        foreground = color?.contrastingText ?? .labelColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            BrowserMotion.setBackground(foreground.withAlphaComponent(0.08).cgColor, of: resultMode)
        }
        address.textColor = foreground
        updateAddressPresentation()
        address.placeholderAttributedString = NSAttributedString(string: "Search or enter address", attributes: [
            .foregroundColor: foreground.withAlphaComponent(0.45), .font: NSFont.systemFont(ofSize: 13),
        ])
        for b in [back, forward, reload] { b.contentTintColor = foreground.withAlphaComponent(0.7) }
        for case let b as NSButton in extensions.arrangedSubviews { b.contentTintColor = foreground.withAlphaComponent(0.7) }
        unpinnedExtensions.contentTintColor = foreground.withAlphaComponent(0.7)
        pictureInPicture.contentTintColor = foreground.withAlphaComponent(0.7)
        tintShield()
        chat.image = NSImage(systemSymbolName: "bubble.left.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        chat.contentTintColor = foreground
        chat.attributedTitle = NSAttributedString(string: "\u{2009}Chat", attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: foreground,
        ])
        chat.baseColor = foreground.withAlphaComponent(0.06)
        chat.hoverColor = foreground.withAlphaComponent(0.1)
        downloads.tint = foreground
        downloads.hoverColor = foreground.withAlphaComponent(0.08)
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

    func setShield(on: Bool, available: Bool) {
        shieldOn = on
        shield.isEnabled = true // stays hoverable; clicking does nothing on pages without a site
        shield.image = NSImage(systemSymbolName: on ? "shield.lefthalf.filled" : "shield.slash",
                               accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        shield.toolTip = on ? "Blocking ads and trackers on this site. Click to turn off for this site."
                            : "Blocker is off for this site. Click to turn on."
        tintShield()
    }

    private func tintShield() {
        shield.contentTintColor = foreground.withAlphaComponent(shieldOn ? 0.85 : 0.4)
    }

}
