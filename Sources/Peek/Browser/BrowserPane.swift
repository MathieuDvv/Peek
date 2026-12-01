import AppKit

/// Holds the web view and, when needed, the new-tab or answer view for one visible tab.
final class BrowserPane: NSView {
    let tab: Tab
    private weak var controller: BrowserWindowController?
    private lazy var newTabPage: NewTabView? = controller.map { NewTabView(controller: $0, tab: tab) }
    private weak var overlay: NSView?
    /// The island's rounded clip: the pane's own toolbar (side by side) above the page. Side by side it is
    /// inset by the rim's width, leaving a band for the metal outline around the focused pane.
    private let content = NSView()
    /// Holds the web view and any overlay (new tab page, answer, Settings, History).
    private let page = NSView()
    private var contentInsets: [NSLayoutConstraint] = []
    private var pageTopToBar: NSLayoutConstraint?
    private var pageTopToContent: NSLayoutConstraint!
    /// The liquid-metal outline the active side-by-side pane gets.
    private let rim = MetallicRim()
    private static let rimWidth: CGFloat = 1.5

    /// This pane's own toolbar, shown when side by side. Made on first use.
    private(set) lazy var bar: NavBarView = {
        let bar = NavBarView()
        bar.translatesAutoresizingMaskIntoConstraints = false
        bar.isHidden = true
        content.addSubview(bar)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: NavBarView.height),
        ])
        pageTopToBar = page.topAnchor.constraint(equalTo: bar.bottomAnchor)
        controller?.wire(bar)
        return bar
    }()
    var showsBar: Bool { pageTopToBar?.isActive == true }

    init(tab: Tab, controller: BrowserWindowController) {
        self.tab = tab
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        content.wantsLayer = true
        content.layer?.masksToBounds = true
        content.layer?.cornerCurve = .continuous
        rim.rimWidth = Self.rimWidth + 0.5 // reaches just under the page's smoothed edge
        rim.patternSize = 220
        rim.isHidden = true
        addSubview(rim)
        Self.pin(rim, to: self)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        contentInsets = [
            content.topAnchor.constraint(equalTo: topAnchor),
            bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ]
        NSLayoutConstraint.activate(contentInsets)
        page.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(page)
        pageTopToContent = page.topAnchor.constraint(equalTo: content.topAnchor)
        pageBottom = page.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        pageTrailing = page.trailingAnchor.constraint(equalTo: content.trailingAnchor)
        NSLayoutConstraint.activate([
            pageTopToContent, pageBottom, pageTrailing,
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
        ])
        page.addSubview(tab.webView)
        Self.pin(tab.webView, to: page)
        updateOverlay()
        updateInspect()
    }

    // MARK: Inspect and device mode

    private var pageBottom: NSLayoutConstraint!
    private var pageTrailing: NSLayoutConstraint!
    private var inspectConstraints: [NSLayoutConstraint] = []
    private weak var inspectView: DevToolsView?
    private var inspectDock: InspectPrefs.Dock?
    private var stage: DeviceStage?

    /// Lays out Peek Inspect for this tab: the panel docked below or beside the page, and the page on a
    /// device stage while device mode is on.
    func updateInspect() {
        let session = tab.inspect
        // Device mode
        if let session, session.device != nil {
            if stage == nil {
                let stage = DeviceStage(session: session)
                page.addSubview(stage, positioned: .below, relativeTo: nil)
                Self.pin(stage, to: page)
                stage.host(tab.webView)
                BrowserMotion.fadeIn(stage, from: 0.4)
                self.stage = stage
            } else if tab.webView.superview == nil || tab.webView.superview === page {
                stage?.host(tab.webView)
            }
            stage?.refresh()
        } else if let stage {
            stage.release()
            stage.removeFromSuperview()
            self.stage = nil
            if tab.webView.superview !== page {
                tab.webView.removeFromSuperview()
                page.addSubview(tab.webView, positioned: .below, relativeTo: nil)
                Self.pin(tab.webView, to: page)
            }
            tab.webView.isHidden = overlay != nil
        }
        // The panel
        let open = session?.isOpen == true
        let dock = InspectPrefs.dock
        if !open {
            if let inspectView {
                NSLayoutConstraint.deactivate(inspectConstraints)
                inspectConstraints = []
                inspectView.removeFromSuperview()
                self.inspectView = nil
                inspectDock = nil
                pageBottom.isActive = true
                pageTrailing.isActive = true
            }
            return
        }
        guard let session else { return }
        let view = session.view
        if inspectView === view, inspectDock == dock { session.refreshConnection(); return }
        NSLayoutConstraint.deactivate(inspectConstraints)
        if view.superview !== content {
            view.removeFromSuperview()
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
            if inspectView == nil { BrowserMotion.fadeIn(view, offset: dock == .bottom ? 6 : 0) }
        }
        view.setDock(dock)
        let size: NSLayoutConstraint
        if dock == .bottom {
            pageTrailing.isActive = true
            pageBottom.isActive = false
            size = view.heightAnchor.constraint(equalToConstant: InspectPrefs.height).withPriority(.defaultHigh)
            inspectConstraints = [
                view.topAnchor.constraint(equalTo: page.bottomAnchor),
                view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                size,
                view.heightAnchor.constraint(greaterThanOrEqualToConstant: 120),
                page.heightAnchor.constraint(greaterThanOrEqualToConstant: 80),
            ]
            view.onResize = { InspectPrefs.height = $0 }
        } else {
            pageBottom.isActive = true
            pageTrailing.isActive = false
            size = view.widthAnchor.constraint(equalToConstant: InspectPrefs.width).withPriority(.defaultHigh)
            inspectConstraints = [
                view.leadingAnchor.constraint(equalTo: page.trailingAnchor),
                view.topAnchor.constraint(equalTo: page.topAnchor),
                view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
                view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
                size,
                view.widthAnchor.constraint(greaterThanOrEqualToConstant: 280),
                page.widthAnchor.constraint(greaterThanOrEqualToConstant: 160),
            ]
            view.onResize = { InspectPrefs.width = $0 }
        }
        view.sizeConstraint = size
        NSLayoutConstraint.activate(inspectConstraints)
        inspectView = view
        inspectDock = dock
        session.refreshConnection()
    }

    /// Islands: the pane is its own rounded card (Chat open, or side by side). Side by side, it also
    /// carries its own toolbar, and the pane being worked in is outlined in metal.
    func setIsland(_ island: Bool, split: Bool, active: Bool, showsBar wantsBar: Bool) {
        let radius = island ? Chrome.containerRadius - Chrome.inset : 0
        let outlined = split && active
        // Side by side, both panes keep the rim's band whether or not they are focused, so switching
        // focus only lights the rim and never resizes a page.
        let inset = split ? Self.rimWidth : 0
        contentInsets.forEach { $0.constant = inset }
        content.layer?.cornerRadius = max(0, radius - inset)
        rim.cornerRadius = radius
        if rim.isHidden == outlined {
            rim.isHidden = !outlined
            if outlined { BrowserMotion.fadeIn(rim) }
        }
        if wantsBar != showsBar {
            if wantsBar {
                bar.isHidden = false
                pageTopToContent.isActive = false
                pageTopToBar?.isActive = true
            } else {
                pageTopToBar?.isActive = false
                pageTopToContent.isActive = true
                bar.address.abortEditing()
                bar.isHidden = true
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateOverlay() {
        defer { updateTroubleBanner() }
        let wanted: NSView? = tab.answer ?? tab.settingsPage ?? tab.historyPage ?? tab.readerPage
            ?? (tab.isBlank ? newTabPage : nil)
        guard overlay !== wanted else { return }
        overlay?.removeFromSuperview()
        if let wanted {
            page.addSubview(wanted)
            Self.pin(wanted, to: page)
            (wanted as? NewTabView)?.refresh()
            BrowserMotion.fadeIn(wanted, from: 0.25, offset: -4)
        }
        tab.webView.isHidden = wanted != nil
        stage?.isHidden = wanted != nil
        overlay = wanted
    }

    // MARK: Crashed or frozen page

    private var troubleBanner: PageTroubleBanner?

    /// Shows the banner while the page keeps crashing or has stopped responding.
    private func updateTroubleBanner() {
        guard let trouble = tab.trouble, overlay == nil else {
            if let banner = troubleBanner {
                troubleBanner = nil
                BrowserMotion.setHidden(true, banner)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { banner.removeFromSuperview() }
            }
            return
        }
        let banner = troubleBanner ?? {
            let banner = PageTroubleBanner()
            banner.onReload = { [weak self] in self?.tab.recoverPage(); self?.focus() }
            banner.onWait = { [weak self] in self?.tab.waitForPage() }
            banner.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(banner, positioned: .above, relativeTo: nil)
            NSLayoutConstraint.activate([
                banner.centerXAnchor.constraint(equalTo: page.centerXAnchor),
                banner.topAnchor.constraint(equalTo: page.topAnchor, constant: 12),
                banner.widthAnchor.constraint(lessThanOrEqualTo: page.widthAnchor, constant: -24),
            ])
            BrowserMotion.fadeIn(banner)
            troubleBanner = banner
            return banner
        }()
        banner.show(trouble, host: tab.host)
    }

    func focus() {
        if let answer = overlay as? AnswerView { answer.focus() }
        else if let newTab = overlay as? NewTabView { newTab.focus() }
        else if let history = overlay as? HistoryView { history.focus() }
        else if let reader = overlay as? ReaderView { reader.focus() }
        else { window?.makeFirstResponder(tab.webView) }
    }

    /// The panel has keyboard focus (so ⌥⌘I from there closes it, and focus returns to the page).
    var inspectHasFocus: Bool {
        guard let inspectView, let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: inspectView)
    }

    // MARK: Find

    private var findBar: FindBar?

    /// Shows the find bar over the top right of the page and puts the caret in it.
    func showFind() {
        guard tab.isWebPage else { NSSound.beep(); return }
        if findBar == nil {
            let bar = FindBar()
            bar.onClose = { [weak self] in self?.hideFind() }
            bar.translatesAutoresizingMaskIntoConstraints = false
            page.addSubview(bar)
            NSLayoutConstraint.activate([
                bar.topAnchor.constraint(equalTo: page.topAnchor, constant: 10),
                bar.trailingAnchor.constraint(equalTo: page.trailingAnchor, constant: -14),
            ])
            BrowserMotion.fadeIn(bar, offset: -4)
            findBar = bar
        }
        findBar?.attach(to: tab.webView)
        findBar?.focus()
    }

    func hideFind() {
        findBar?.removeFromSuperview()
        findBar = nil
        window?.makeFirstResponder(tab.webView)
    }

    func findNext(backwards: Bool) {
        guard let findBar else { showFind(); return }
        if backwards { findBar.findPrevious() } else { findBar.findNext() }
    }

    // MARK: Drop to split

    private var dropHint: NSView?

    /// While a tab is dragged down from the strip over this pane: a soft highlight on the right half,
    /// where the dragged tab will open side by side.
    func setDropHint(_ on: Bool) {
        if on, dropHint == nil {
            let hint = NSView()
            hint.wantsLayer = true
            hint.layer?.cornerRadius = 12
            hint.layer?.cornerCurve = .continuous
            hint.layer?.borderWidth = 2
            hint.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.8).cgColor
            hint.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
            hint.translatesAutoresizingMaskIntoConstraints = false
            addSubview(hint)
            NSLayoutConstraint.activate([
                hint.topAnchor.constraint(equalTo: topAnchor, constant: 8),
                hint.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
                hint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
                hint.widthAnchor.constraint(equalTo: widthAnchor, multiplier: 0.5, constant: -12),
            ])
            BrowserMotion.fadeIn(hint)
            dropHint = hint
        } else if !on {
            dropHint?.removeFromSuperview()
            dropHint = nil
        }
    }

    func detach() {
        hideFindQuietly()
        overlay?.removeFromSuperview()
        stage?.release()
        stage?.removeFromSuperview()
        stage = nil
        if let inspectView, inspectView.superview === content { inspectView.removeFromSuperview() }
        tab.webView.removeFromSuperview()
        tab.webView.isHidden = false
    }

    private func hideFindQuietly() {
        findBar?.removeFromSuperview()
        findBar = nil
    }

    private static func pin(_ view: NSView, to parent: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: parent.topAnchor),
            view.bottomAnchor.constraint(equalTo: parent.bottomAnchor),
            view.leadingAnchor.constraint(equalTo: parent.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: parent.trailingAnchor),
        ])
    }
}

/// Updates the shared toolbar when the user moves focus between split panes.
final class BrowserWindow: NSWindow {
    var onPaneInteraction: ((Tab) -> Void)?
    /// Whether a press at this point (window coordinates) moves the window, beyond the tab strip's own
    /// empty space: the border around the page when the strip is hidden.
    var canDragWindow: ((NSPoint) -> Bool)?
    weak var tabStrip: TabStripView?
    private var pressedStripItem: NSView?
    private var windowDrag: (mouse: NSPoint, origin: NSPoint)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            if tabStrip?.isHidden == false, let item = tabStrip?.draggableItem(at: event.locationInWindow) {
                if !isKeyWindow { makeKeyAndOrderFront(nil) }
                pressedStripItem = item
                item.mouseDown(with: event)
                return
            }
            if event.clickCount == 1, !styleMask.contains(.fullScreen),
               tabStrip?.isHidden == false && tabStrip?.canMoveWindow(at: event.locationInWindow) == true
                || canDragWindow?(event.locationInWindow) == true {
                if !isKeyWindow { makeKeyAndOrderFront(nil) }
                windowDrag = (NSEvent.mouseLocation, frame.origin)
                return
            }
        }
        if let windowDrag {
            if event.type == .leftMouseDragged {
                let mouse = NSEvent.mouseLocation
                setFrameOrigin(NSPoint(x: windowDrag.origin.x + mouse.x - windowDrag.mouse.x,
                                       y: windowDrag.origin.y + mouse.y - windowDrag.mouse.y))
                return
            }
            if event.type == .leftMouseUp {
                self.windowDrag = nil
                return
            }
        }
        if let pressedStripItem {
            if event.type == .leftMouseDragged {
                pressedStripItem.mouseDragged(with: event)
                return
            }
            if event.type == .leftMouseUp {
                self.pressedStripItem = nil
                pressedStripItem.mouseUp(with: event)
                return
            }
        }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if let contentView {
                let point = contentView.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
                activatePane(containing: contentView.hitTest(point))
            }
        default:
            break
        }
        super.sendEvent(event)
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        guard super.makeFirstResponder(responder) else { return false }
        activatePane(containing: responder as? NSView)
        return true
    }

    private func activatePane(containing hit: NSView?) {
        var view = hit
        while let candidate = view {
            if let pane = candidate as? BrowserPane {
                onPaneInteraction?(pane.tab)
                return
            }
            view = candidate.superview
        }
    }
}
