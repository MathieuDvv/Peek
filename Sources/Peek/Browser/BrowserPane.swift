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
        NSLayoutConstraint.activate([
            pageTopToContent,
            page.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        page.addSubview(tab.webView)
        Self.pin(tab.webView, to: page)
        updateOverlay()
    }

    /// Islands: the pane is its own rounded card (Chat open, or side by side). Side by side, it also
    /// carries its own toolbar, and the pane being worked in is outlined in metal.
    func setIsland(_ island: Bool, split: Bool, active: Bool) {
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
        if split != showsBar {
            if split {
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
        let wanted: NSView? = tab.answer ?? tab.settingsPage ?? tab.historyPage ?? (tab.isBlank ? newTabPage : nil)
        guard overlay !== wanted else { return }
        overlay?.removeFromSuperview()
        if let wanted {
            page.addSubview(wanted)
            Self.pin(wanted, to: page)
            (wanted as? NewTabView)?.refresh()
            BrowserMotion.fadeIn(wanted, from: 0.25, offset: -4)
        }
        tab.webView.isHidden = wanted != nil
        overlay = wanted
    }

    func focus() {
        if let answer = overlay as? AnswerView { answer.focus() }
        else if let newTab = overlay as? NewTabView { newTab.focus() }
        else if let history = overlay as? HistoryView { history.focus() }
        else { window?.makeFirstResponder(tab.webView) }
    }

    func detach() {
        overlay?.removeFromSuperview()
        tab.webView.removeFromSuperview()
        tab.webView.isHidden = false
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
    weak var tabStrip: TabStripView?
    private weak var pressedTab: TabItemView?
    private var windowDrag: (mouse: NSPoint, origin: NSPoint)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            if let tab = tabStrip?.tabItem(at: event.locationInWindow) {
                if !isKeyWindow { makeKeyAndOrderFront(nil) }
                pressedTab = tab
                tab.mouseDown(with: event)
                return
            }
            if event.clickCount == 1, !styleMask.contains(.fullScreen),
               tabStrip?.canMoveWindow(at: event.locationInWindow) == true {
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
        if let pressedTab {
            if event.type == .leftMouseDragged {
                pressedTab.mouseDragged(with: event)
                return
            }
            if event.type == .leftMouseUp {
                self.pressedTab = nil
                pressedTab.mouseUp(with: event)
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
