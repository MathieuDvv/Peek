import AppKit
import WebKit

/// A floating Search or Ask result that can move into the browser without reloading.
final class QuickPeekResult: NSObject, NSWindowDelegate {
    private let panel: ResultPanel
    private let chrome = QuickPeekResultChrome()
    private var tab: Tab?
    private var answer: AnswerView?
    private let query: String
    var onClose: (() -> Void)?
    private var observers: [NSKeyValueObservation] = []
    private lazy var dockHandle = QuickPeekDockHandle(target: self, action: #selector(toggleDock))
    private var edge: QuickPeekEdge?
    private var tucked = false
    private var transitioning = false
    private var closed = false
    private var slide: Task<Void, Never>?

    init(query: String, ask: Bool) {
        self.query = query
        panel = ResultPanel(contentRect: NSRect(x: 0, y: 0, width: 525, height: 742),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: true)
        super.init()
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.animationBehavior = .none
        panel.isMovableByWindowBackground = true
        panel.acceptsMouseMovedEvents = true
        panel.minSize = NSSize(width: 360, height: 300)
        panel.delegate = self
        panel.title = query
        panel.contentView = chrome

        let body: NSView
        if ask {
            let view = AnswerView(search: WebSearch(query), openLink: { url in
                AppDelegate.shared.browsingWindow.openTab(url: url)
                NSApp.activate()
            })
            answer = view
            body = view
        } else {
            let tab = Tab()
            self.tab = tab
            body = tab.webView
            if let url = Suggestions.looksLikeAddress(query) ?? WebSearch(query).url { tab.load(url) }
            observe(tab.webView)
        }
        chrome.install(body, showsNavigation: !ask)
        chrome.prepareHeader()
        for (button, action) in [(chrome.back, #selector(goBack)), (chrome.forward, #selector(goForward)),
                                 (chrome.reload, #selector(reload)), (chrome.open, #selector(openInPeek))] {
            button.target = self
            button.action = action
        }
        panel.onCommand = { [weak self] key in self?.runCommand(key) ?? false }
        refreshToolbar()
    }

    // MARK: Navigation

    private func observe(_ web: WKWebView) {
        let changed: @Sendable () -> Void = { [weak self] in
            MainActor.assumeIsolated { self?.refreshToolbar() }
        }
        observers = [
            web.observe(\.title) { _, _ in changed() },
            web.observe(\.url) { _, _ in changed() },
            web.observe(\.canGoBack) { _, _ in changed() },
            web.observe(\.canGoForward) { _, _ in changed() },
            web.observe(\.isLoading) { _, _ in changed() },
        ]
    }

    private func refreshToolbar() {
        let web = tab?.webView
        let title = web?.title.flatMap { $0.isEmpty ? nil : $0 } ?? query
        panel.title = title
        chrome.setTitle(title, subtitle: web?.url?.host.map(History.displayHost) ?? (answer == nil ? nil : "Chat"),
                        icon: answer == nil ? .globe : .sparkles)
        chrome.back.isEnabled = web?.canGoBack == true
        chrome.forward.isEnabled = web?.canGoForward == true
        chrome.reload.isEnabled = web?.url != nil || web?.isLoading == true
        let loading = web?.isLoading == true
        let label = loading ? "Stop loading" : "Reload"
        chrome.reload.image = (loading ? HugeIcon.close : .reload).image(size: 17, label: label)
        chrome.reload.setAccessibilityLabel(label)
        chrome.reload.toolTip = "\(label) (⌘R)"
    }

    @objc private func goBack() {
        guard let web = tab?.webView, web.canGoBack else { return }
        web.goBack()
    }

    @objc private func goForward() {
        guard let web = tab?.webView, web.canGoForward else { return }
        web.goForward()
    }

    @objc private func reload() {
        guard let web = tab?.webView else { return }
        if web.isLoading { web.stopLoading() } else { web.reload() }
    }

    private func runCommand(_ key: String) -> Bool {
        switch key {
        case "o": openInPeek()
        case "[" where tab != nil: goBack()
        case "]" where tab != nil: goForward()
        case "r" where tab != nil: reload()
        case "w": close()
        default: return false
        }
        return true
    }

    // MARK: Presentation

    func show(below barFrame: NSRect) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(barFrame) }) ?? NSScreen.main else { return }
        let visible = screen.visibleFrame
        let height = min(760, visible.height - 32, (visible.width - 48) * sqrt(2))
        let width = height / sqrt(2)
        let frame = NSRect(x: QuickPeekEdge.right.windowX(width: width, in: visible),
                           y: visible.midY - height / 2, width: width, height: height)
        edge = .right
        chrome.resetHeader()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            panel.setFrame(frame, display: true)
            panel.makeKeyAndOrderFront(nil)
            refreshDock()
        } else {
            transitioning = true
            panel.setFrame(frame.offsetBy(dx: min(130, width * 0.27), dy: 0), display: true)
            panel.alphaValue = 0
            panel.makeKeyAndOrderFront(nil)
            animatePanel(to: frame, alpha: 1, duration: 0.40, completion: finishShowing)
            BrowserMotion.fadeIn(chrome.island, from: 0.24, offset: 8)
        }
        if let answer {
            answer.ask(query, about: [])
            answer.focus()
        } else if let web = tab?.webView {
            panel.makeFirstResponder(web)
        }
    }

    func windowDidMove(_ notification: Notification) { refreshDock() }
    func windowDidResize(_ notification: Notification) { refreshDock() }
    func windowDidChangeScreen(_ notification: Notification) { refreshDock() }

    private func refreshDock() {
        guard panel.isVisible, !transitioning, !tucked, !closed, let screen = panel.screen else { return }
        let visible = screen.visibleFrame
        edge = QuickPeekEdge(near: panel.frame, in: visible)
        if let edge { dockHandle.place(at: edge, of: panel.frame, in: visible, tucked: false) }
        else { dockHandle.hide() }
    }

    @objc private func toggleDock() {
        guard let edge, !closed, !transitioning, let screen = dockHandle.screen ?? panel.screen else { return }
        let visible = screen.visibleFrame
        let width = min(panel.frame.width, visible.width - 32)
        let height = min(panel.frame.height, visible.height - 16)
        let frame = NSRect(x: edge.windowX(width: width, in: visible),
                           y: max(visible.minY + 8, min(visible.maxY - height - 8, panel.frame.minY)),
                           width: width, height: height)
        let travel = edge.outward * (width + 8)

        if tucked {
            tucked = false
            transitioning = true
            chrome.resetHeader()
            panel.setFrame(frame.offsetBy(dx: travel, dy: 0), display: true)
            panel.alphaValue = 0
            panel.makeKeyAndOrderFront(nil)
            animatePanel(to: frame, alpha: 1, duration: 0.48, follow: (edge, visible), completion: finishShowing)
        } else {
            tucked = true
            transitioning = true
            chrome.resetHeader()
            let initial = panel.frame
            animatePanel(to: initial.offsetBy(dx: travel, dy: 0), alpha: 0, duration: 0.36, follow: (edge, visible)) { [weak self] in
                guard let self, !self.closed else { return }
                self.panel.orderOut(nil)
                self.panel.setFrame(frame, display: false)
                self.dockHandle.place(at: edge, of: frame, in: visible, tucked: true)
                self.transitioning = false
            }
        }
    }

    private func finishShowing() {
        guard !closed else { return }
        transitioning = false
        refreshDock()
    }

    private func animatePanel(to frame: NSRect, alpha: CGFloat, duration: TimeInterval,
                              follow: (edge: QuickPeekEdge, screen: NSRect)? = nil,
                              completion: @escaping @MainActor () -> Void) {
        slide?.cancel()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.setFrame(frame, display: true)
            panel.alphaValue = alpha
            completion()
            return
        }
        let start = panel.frame
        let startAlpha = panel.alphaValue
        let clock = ContinuousClock()
        let began = clock.now
        slide = Task { [weak self] in
            guard let self else { return }
            let finish = began.advanced(by: .seconds(duration))
            while !Task.isCancelled {
                let now = clock.now
                if now >= finish { break }
                let elapsed = began.duration(to: now).components
                let progress = max(0, min(1, (Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18) / duration))
                let distance = alpha == 0
                    ? progress * progress * (2 - progress)
                    : 1 - pow(1 - progress, 3)
                let position = NSPoint(x: start.minX + (frame.minX - start.minX) * distance,
                                       y: start.minY + (frame.minY - start.minY) * distance)
                self.panel.setFrameOrigin(position)
                let fade = alpha == 0 ? max(0, 1 - distance / 0.82) : min(1, distance * 1.5)
                self.panel.alphaValue = abs(alpha - startAlpha) * fade + min(alpha, startAlpha)
                if let follow {
                    let movingFrame = NSRect(origin: position, size: start.size)
                    self.dockHandle.place(at: follow.edge, of: movingFrame, in: follow.screen, tucked: false, inMotion: true)
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard !Task.isCancelled, !self.closed else { return }
            self.panel.setFrame(frame, display: true)
            self.panel.alphaValue = alpha
            self.slide = nil
            completion()
        }
    }

    func close() { panel.close() }

    @objc private func openInPeek() {
        let browser = AppDelegate.shared.browsingWindow
        if let tab {
            observers.removeAll()
            self.tab = nil
            tab.webView.removeFromSuperview()
            browser.insert(tab, after: nil, activate: true)
        } else if let answer {
            self.answer = nil
            answer.removeFromSuperview()
            let target = browser.openTab(url: nil)
            target.showAnswer(answer)
            browser.select(target)
        }
        panel.close()
        browser.showWindow(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        closed = true
        slide?.cancel()
        slide = nil
        dockHandle.hide()
        observers.removeAll()
        tab?.close()
        answer?.session.stop()
        onClose?()
    }
}

final class ResultPanel: NSPanel {
    fileprivate var onCommand: ((String) -> Bool)?
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { close() }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if isKeyWindow, modifiers == .command, let key = event.charactersIgnoringModifiers,
           onCommand?(key) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    func navigate(_ key: String) { _ = onCommand?(key) }
}

private final class QuickPeekResultChrome: NSView {
    let back = NavBarView.button(.back, "Back (⌘[)")
    let forward = NavBarView.button(.forward, "Forward (⌘])")
    let reload = NavBarView.button(.reload, "Reload (⌘R)")
    let open = HoverButton()
    let island = NSView()
    private let header = NSView()
    private let toolbar = NSView()
    private let address = NSView()
    private let title = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    private let symbol = NSImageView()
    private static let inset: CGFloat = 8
    private static let headerHeight: CGFloat = 45
    private var tracking: NSTrackingArea?
    private var headerVisible = false
    private var pendingHeader: Bool?
    private var hoverTask: Task<Void, Never>?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        header.wantsLayer = true
        header.layer?.cornerRadius = 15
        header.layer?.cornerCurve = .continuous
        header.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        header.layer?.borderWidth = 0.5
        setUpSurface(address, radius: 10)
        setUpSurface(island, radius: 14)
        island.layer?.masksToBounds = true

        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitle.font = .systemFont(ofSize: 10, weight: .medium)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        symbol.imageScaling = .scaleNone
        symbol.contentTintColor = .secondaryLabelColor

        open.title = "Open in Peek"
        open.image = HugeIcon.arrowUpRight.image(size: 14)
        open.imagePosition = .imageTrailing
        open.imageHugsTitle = true
        open.font = .systemFont(ofSize: 12, weight: .semibold)
        open.cornerRadius = 12
        open.horizontalPadding = 11
        open.toolTip = "Open in Peek (⌘O)"
        open.setAccessibilityLabel("Open in Peek")
        open.layer?.cornerRadius = open.cornerRadius
        open.layer?.cornerCurve = .continuous
        open.layer?.borderWidth = 1

        let rim = MetallicRim()
        rim.cornerRadius = open.cornerRadius
        rim.rimWidth = 1.5
        rim.intensity = 0.85
        rim.patternSize = 48
        rim.translatesAutoresizingMaskIntoConstraints = false
        open.addSubview(rim)
        NSLayoutConstraint.activate([
            rim.topAnchor.constraint(equalTo: open.topAnchor),
            rim.bottomAnchor.constraint(equalTo: open.bottomAnchor),
            rim.leadingAnchor.constraint(equalTo: open.leadingAnchor),
            rim.trailingAnchor.constraint(equalTo: open.trailingAnchor),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    func install(_ body: NSView, showsNavigation: Bool) {
        let nav = NSStackView(views: showsNavigation ? [back, forward, reload] : [])
        nav.spacing = 2
        nav.setHuggingPriority(.required, for: .horizontal)

        let labels = NSStackView(views: [title, subtitle])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 0
        labels.detachesHiddenViews = true
        let addressContents = NSStackView(views: [symbol, labels])
        addressContents.spacing = 7
        addressContents.alignment = .centerY
        addressContents.translatesAutoresizingMaskIntoConstraints = false
        address.addSubview(addressContents)

        for view in [island, header] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(toolbar)
        for view in (showsNavigation ? [nav, address, open] : [address, open]) as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            toolbar.addSubview(view)
        }
        body.translatesAutoresizingMaskIntoConstraints = false
        island.addSubview(body)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor),
            header.leadingAnchor.constraint(equalTo: leadingAnchor),
            header.trailingAnchor.constraint(equalTo: trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: Self.headerHeight),
            toolbar.topAnchor.constraint(equalTo: header.topAnchor, constant: 5),
            toolbar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 80),
            toolbar.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            toolbar.heightAnchor.constraint(equalToConstant: 32),
            address.heightAnchor.constraint(equalTo: toolbar.heightAnchor),
            address.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            address.trailingAnchor.constraint(equalTo: open.leadingAnchor, constant: -8),
            addressContents.leadingAnchor.constraint(equalTo: address.leadingAnchor, constant: 9),
            addressContents.trailingAnchor.constraint(equalTo: address.trailingAnchor, constant: -9),
            addressContents.centerYAnchor.constraint(equalTo: address.centerYAnchor),
            symbol.widthAnchor.constraint(equalToConstant: 14),
            open.heightAnchor.constraint(equalToConstant: 30),
            open.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
            open.trailingAnchor.constraint(equalTo: toolbar.trailingAnchor),
            island.topAnchor.constraint(equalTo: topAnchor, constant: Self.inset),
            island.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.inset),
            island.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.inset),
            island.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.inset),
            body.topAnchor.constraint(equalTo: island.topAnchor),
            body.leadingAnchor.constraint(equalTo: island.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: island.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: island.bottomAnchor),
        ])
        if showsNavigation {
            NSLayoutConstraint.activate([
                nav.centerYAnchor.constraint(equalTo: toolbar.centerYAnchor),
                nav.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor),
                address.leadingAnchor.constraint(equalTo: nav.trailingAnchor, constant: 8),
            ])
        } else {
            address.leadingAnchor.constraint(equalTo: toolbar.leadingAnchor).isActive = true
        }
        open.setContentHuggingPriority(.required, for: .horizontal)
        open.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    func resetHeader() {
        hoverTask?.cancel()
        pendingHeader = nil
        setHeaderVisible(false, animated: false)
    }

    func prepareHeader() { resetHeader() }

    override func layout() {
        super.layout()
        layoutWindowControls()
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) { updateHeader(at: event.locationInWindow) }
    override func mouseMoved(with event: NSEvent) { updateHeader(at: event.locationInWindow) }
    override func mouseExited(with event: NSEvent) { requestHeader(false) }

    private func updateHeader(at point: NSPoint) {
        let location = convert(point, from: nil)
        let depth: CGFloat = headerVisible ? Self.headerHeight + 15 : 13
        requestHeader(bounds.contains(location) && bounds.maxY - location.y <= depth)
    }

    private func requestHeader(_ visible: Bool) {
        guard pendingHeader != visible else { return }
        hoverTask?.cancel()
        pendingHeader = nil
        guard visible != headerVisible else { return }
        pendingHeader = visible
        hoverTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(visible ? 90 : 150))
            guard let self, !Task.isCancelled else { return }
            self.pendingHeader = nil
            self.setHeaderVisible(visible)
        }
    }

    private var windowControls: [NSButton] {
        [.closeButton, .miniaturizeButton, .zoomButton].compactMap { window?.standardWindowButton($0) }
    }

    private func setHeaderVisible(_ visible: Bool, animated: Bool = true) {
        if animated && visible == headerVisible { return }
        headerVisible = visible
        let controls = windowControls
        let oldOpacity = header.layer?.presentation()?.opacity ?? header.layer?.opacity ?? 0
        header.layer?.removeAllAnimations()
        header.alphaValue = visible ? 1 : 0

        guard animated, BrowserMotion.enabled(for: self) else {
            header.isHidden = !visible
            for control in controls {
                control.alphaValue = header.alphaValue
                control.isHidden = !visible
            }
            layoutWindowControls()
            return
        }
        if visible {
            header.isHidden = false
            for control in controls { control.isHidden = false }
            layoutSubtreeIfNeeded()
            layoutWindowControls()
        }
        let duration: TimeInterval = visible ? 0.24 : 0.19
        if let layer = header.layer {
            BrowserMotion.animate(layer, keyPath: "opacity", from: oldOpacity, to: visible ? 1 : 0, duration: duration)
            BrowserMotion.animate(layer, keyPath: "transform.translation.y", from: visible ? 8 : 0,
                                  to: visible ? 0 : 8, duration: duration)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = BrowserMotion.timing
            for control in controls { control.animator().alphaValue = visible ? 1 : 0 }
        } completionHandler: { [weak self] in
            Task { @MainActor in
                guard let self, self.headerVisible == visible else { return }
                if visible {
                    self.layoutWindowControls()
                    return
                }
                self.header.isHidden = true
                self.windowControls.forEach { $0.isHidden = true }
            }
        }
    }

    private func layoutWindowControls() {
        guard headerVisible else { return }
        let center = toolbar.convert(NSPoint(x: toolbar.bounds.midX, y: toolbar.bounds.midY), to: nil)
        for button in windowControls {
            guard let container = button.superview else { continue }
            let y = container.convert(center, from: nil).y - button.frame.height / 2
            if abs(button.frame.minY - y) > 0.1 {
                button.setFrameOrigin(NSPoint(x: button.frame.minX, y: y))
            }
        }
    }

    func setTitle(_ text: String, subtitle detail: String?, icon: HugeIcon) {
        title.stringValue = text
        title.toolTip = text
        subtitle.stringValue = detail ?? ""
        subtitle.isHidden = detail == nil
        symbol.image = icon.image(size: 14, stroke: 1.65)
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func setUpSurface(_ view: NSView, radius: CGFloat) {
        view.wantsLayer = true
        view.layer?.cornerRadius = radius
        view.layer?.cornerCurve = .continuous
        view.layer?.borderWidth = 0.5
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Chrome.frame.cgColor
            header.layer?.backgroundColor = Chrome.frame.cgColor
            header.layer?.borderColor = NSColor.separatorColor.cgColor
            address.layer?.backgroundColor = Chrome.card.cgColor
            address.layer?.borderColor = NSColor.separatorColor.cgColor
            island.layer?.backgroundColor = Chrome.page.cgColor
            island.layer?.borderColor = NSColor.separatorColor.cgColor
            open.layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.20).cgColor
        }
        open.baseColor = Chrome.card
        open.contentTintColor = .labelColor
        for button in [back, forward, reload] { button.contentTintColor = .secondaryLabelColor }
    }
}
