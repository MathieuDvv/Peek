import AppKit
import WebKit

/// Little Peek: hold Space and click a link to look at it in a card floating over the page, without
/// leaving the page you're on. Keep it with "Open in New Tab" (⌘↩) or "Open Here" (⇧⌘↩); Escape or a
/// click outside lets it go.
enum LittlePeek {
    /// Hears Space-clicks on links from pages (see `PageScripts.littlePeek`).
    final class Handler: NSObject, WKScriptMessageHandler {
        static let shared = Handler()

        func install(in controller: WKUserContentController) {
            controller.add(self, contentWorld: .defaultClient, name: "peekLittle")
            controller.addUserScript(WKUserScript(source: PageScripts.littlePeek, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: false, in: .defaultClient))
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let tab = (message.webView as? PeekWebView)?.tab, let text = message.body as? String,
                  let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
            // A Space-click inside Little Peek (or Quick Peek) just follows the link there.
            guard let window = tab.window else { tab.load(url); return }
            window.showLittlePeek(url, from: tab)
        }
    }
}

/// The floating card: a dimmed backdrop over the window and the page on a rounded card in the middle.
final class LittlePeekView: NSView {
    let tab: Tab
    private weak var source: Tab?
    private weak var controller: BrowserWindowController?
    var onDismiss: (() -> Void)?

    private let scrim = NSView()
    private let shadowHost = NSView()
    private let card = NSView()
    private let header = NSView()
    private let icon = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let hostLabel = NSTextField(labelWithString: "")
    private let openHere = HoverButton()
    private let openNew = HoverButton()
    private let close = NavBarView.button(.close, "Close (Esc)")
    private var observers: [NSKeyValueObservation] = []
    private var dismissed = false

    init(url: URL, source: Tab, controller: BrowserWindowController) {
        tab = Tab(dataStore: controller.dataStore)
        self.source = source
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        build()
        observe()
        tab.load(url)
        hostLabel.stringValue = url.host.map(History.displayHost) ?? url.absoluteString
        titleLabel.stringValue = hostLabel.stringValue
    }

    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        scrim.wantsLayer = true
        shadowHost.wantsLayer = true
        shadowHost.shadow = {
            let s = NSShadow()
            s.shadowBlurRadius = 34
            s.shadowOffset = NSSize(width: 0, height: -10)
            s.shadowColor = NSColor.black.withAlphaComponent(0.32)
            return s
        }()
        card.wantsLayer = true
        card.layer?.cornerRadius = 14
        card.layer?.cornerCurve = .continuous
        card.layer?.masksToBounds = true
        card.layer?.borderWidth = 0.5

        icon.imageScaling = .scaleProportionallyDown
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        hostLabel.font = .systemFont(ofSize: 11, weight: .medium)
        hostLabel.textColor = .secondaryLabelColor
        hostLabel.lineBreakMode = .byTruncatingMiddle
        hostLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let labels = NSStackView(views: [titleLabel, hostLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 0

        pill(openHere, "Open Here", tip: "Open in the current tab (⇧⌘↩)", primary: false)
        pill(openNew, "Open in New Tab", tip: "Keep it in a new tab (⌘↩)", primary: true)
        openHere.target = self; openHere.action = #selector(openInPlace)
        openNew.target = self; openNew.action = #selector(openInNewTab)
        close.target = self; close.action = #selector(dismissFromButton)

        let leading = NSStackView(views: [icon, labels])
        leading.spacing = 8
        leading.alignment = .centerY
        let actions = NSStackView(views: [openHere, openNew, close])
        actions.spacing = 6
        actions.setHuggingPriority(.required, for: .horizontal)

        let web = tab.webView
        for v in [scrim, shadowHost] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        card.translatesAutoresizingMaskIntoConstraints = false
        shadowHost.addSubview(card)
        for v in [header, web] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; card.addSubview(v) }
        for v in [leading, actions] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; header.addSubview(v) }

        NSLayoutConstraint.activate([
            scrim.topAnchor.constraint(equalTo: topAnchor),
            scrim.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrim.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrim.trailingAnchor.constraint(equalTo: trailingAnchor),
            shadowHost.centerXAnchor.constraint(equalTo: centerXAnchor),
            shadowHost.topAnchor.constraint(equalTo: topAnchor, constant: 40),
            shadowHost.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -28),
            shadowHost.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.8).withPriority(.defaultHigh),
            shadowHost.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -48),
            shadowHost.widthAnchor.constraint(lessThanOrEqualToConstant: 1180),
            card.topAnchor.constraint(equalTo: shadowHost.topAnchor),
            card.bottomAnchor.constraint(equalTo: shadowHost.bottomAnchor),
            card.leadingAnchor.constraint(equalTo: shadowHost.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: shadowHost.trailingAnchor),
            header.topAnchor.constraint(equalTo: card.topAnchor),
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 46),
            leading.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            leading.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            leading.trailingAnchor.constraint(lessThanOrEqualTo: actions.leadingAnchor, constant: -12),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            actions.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -9),
            actions.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            web.topAnchor.constraint(equalTo: header.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        icon.image = HugeIcon.globe.image(size: 16)
        updateColors()
    }

    private func pill(_ b: HoverButton, _ title: String, tip: String, primary: Bool) {
        b.toolTip = tip
        b.setAccessibilityLabel(title)
        b.cornerRadius = 8
        b.horizontalPadding = 10
        b.translatesAutoresizingMaskIntoConstraints = false
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        b.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: primary ? .semibold : .medium),
        ])
        b.imagePosition = .noImage
    }

    private func observe() {
        let web = tab.webView
        observers = [
            web.observe(\.title) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshTitle() } },
            web.observe(\.url) { [weak self] _, _ in MainActor.assumeIsolated { self?.refreshTitle() } },
        ]
    }

    private func refreshTitle() {
        let web = tab.webView
        if let host = web.url?.host {
            hostLabel.stringValue = History.displayHost(host)
            if let cached = Tab.cachedFavicon(for: host) { icon.image = cached }
        }
        if let title = web.title, !title.isEmpty { titleLabel.stringValue = title }
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            scrim.layer?.backgroundColor = NSColor.black.withAlphaComponent(dark ? 0.42 : 0.2).cgColor
            card.layer?.backgroundColor = Chrome.card.cgColor
            card.layer?.borderColor = NSColor.separatorColor.cgColor
            header.wantsLayer = true
            header.layer?.backgroundColor = Chrome.card.cgColor
            openNew.baseColor = NSColor.labelColor.withAlphaComponent(0.1)
            openNew.hoverColor = NSColor.labelColor.withAlphaComponent(0.16)
            openHere.hoverColor = NSColor.labelColor.withAlphaComponent(0.08)
            close.contentTintColor = .secondaryLabelColor
            icon.contentTintColor = .secondaryLabelColor
        }
    }

    // MARK: Showing and leaving

    func present() {
        window?.makeFirstResponder(tab.webView)
        guard BrowserMotion.enabled(for: self) else { return }
        BrowserMotion.fadeIn(scrim)
        BrowserMotion.popIn(shadowHost, from: 0.96, duration: 0.26)
    }

    func dismiss(animated: Bool = true) {
        guard !dismissed else { return }
        dismissed = true
        observers.removeAll()
        guard animated, BrowserMotion.enabled(for: self) else { finishDismissal(); return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            context.timingFunction = BrowserMotion.timing
            self.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            Task { @MainActor in self?.finishDismissal() }
        }
    }

    private func finishDismissal() {
        removeFromSuperview()
        onDismiss?()
    }

    @objc private func dismissFromButton() { tab.close(); dismiss() }

    /// Keeps the live page: it moves into a new tab beside the one it came from.
    @objc func openInNewTab() {
        guard let controller, !dismissed else { return }
        observers.removeAll()
        tab.webView.removeFromSuperview()
        controller.insert(tab, after: source, activate: true, groupWithSource: true)
        dismiss(animated: false)
    }

    /// Opens where the page was going: the current tab follows the link.
    @objc func openInPlace() {
        guard let controller, let source, let url = tab.webView.url ?? tab.pendingURL, !dismissed else { return }
        tab.close()
        dismiss(animated: false)
        controller.load(url, in: source)
    }

    override func mouseDown(with event: NSEvent) {
        // A click on the backdrop, outside the card, lets the page go.
        let point = convert(event.locationInWindow, from: nil)
        if !shadowHost.frame.contains(point) { dismissFromButton() }
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { dismissFromButton() } else { super.keyDown(with: event) }
    }

    override func cancelOperation(_ sender: Any?) { dismissFromButton() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        switch (mods, isReturn, event.charactersIgnoringModifiers) {
        case ([.command], true, _): openInNewTab(); return true
        case ([.command, .shift], true, _): openInPlace(); return true
        case ([.command], false, "w"): dismissFromButton(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    // Swallow clicks on the backdrop so they don't reach the page underneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        return hit === scrim ? self : hit
    }
}
