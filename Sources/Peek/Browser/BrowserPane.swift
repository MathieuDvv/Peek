import AppKit

/// Holds the web view and, when needed, the new-tab or answer view for one visible tab.
final class BrowserPane: NSView {
    let tab: Tab
    private weak var controller: BrowserWindowController?
    private lazy var newTabPage: NewTabView? = controller.map { NewTabView(controller: $0, tab: tab) }
    private weak var overlay: NSView?

    init(tab: Tab, controller: BrowserWindowController) {
        self.tab = tab
        self.controller = controller
        super.init(frame: .zero)
        fill(with: tab.webView)
        updateOverlay()
    }

    required init?(coder: NSCoder) { fatalError() }

    func updateOverlay() {
        let wanted: NSView? = tab.answer ?? tab.settingsPage ?? (tab.isBlank ? newTabPage : nil)
        guard overlay !== wanted else { return }
        overlay?.removeFromSuperview()
        if let wanted {
            fill(with: wanted)
            (wanted as? NewTabView)?.refresh()
            BrowserMotion.fadeIn(wanted, from: 0.25, offset: -4)
        }
        tab.webView.isHidden = wanted != nil
        overlay = wanted
    }

    func focus() {
        if let answer = overlay as? AnswerView { answer.focus() }
        else if let newTab = overlay as? NewTabView { newTab.focus() }
        else { window?.makeFirstResponder(tab.webView) }
    }

    func detach() {
        overlay?.removeFromSuperview()
        tab.webView.removeFromSuperview()
        tab.webView.isHidden = false
    }

    private func fill(with view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor),
            view.bottomAnchor.constraint(equalTo: bottomAnchor),
            view.leadingAnchor.constraint(equalTo: leadingAnchor),
            view.trailingAnchor.constraint(equalTo: trailingAnchor),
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
