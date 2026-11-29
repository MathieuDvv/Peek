import AppKit
import WebKit

/// Little Peek: links opened from other apps (Mail, Slack, Notes…) land in a small window instead of
/// a new tab, so a quick look doesn't clutter your tabs. "Open in Peek" (⌘O) moves the page, as it is,
/// into a tab; closing the window lets it go.
final class LittlePeek: NSObject, NSWindowDelegate {
    private static var open: [LittlePeek] = []

    static func open(_ url: URL) {
        let little = LittlePeek(url: url)
        open.append(little)
        little.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private let window: NSWindow
    private let tab: Tab
    private let titleLabel = NSTextField(labelWithString: "")
    private var observers: [NSKeyValueObservation] = []
    private var promoted = false

    private init(url: URL) {
        tab = Tab()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 920, height: 680),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.minSize = NSSize(width: 420, height: 320)
        window.delegate = self
        window.title = url.host ?? "Little Peek"

        let content = NSView()
        let header = NSView()
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingMiddle
        titleLabel.alignment = .center
        titleLabel.stringValue = url.host ?? url.absoluteString
        let open = NSButton(title: "Open in Peek", target: self, action: #selector(promote))
        open.bezelStyle = .push
        open.controlSize = .small
        open.keyEquivalent = "o"
        open.keyEquivalentModifierMask = .command
        open.toolTip = "Move this page into a Peek tab (⌘O)"
        let web = tab.webView
        for v in [header, titleLabel, open, web] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        content.addSubview(header)
        header.addSubview(titleLabel)
        header.addSubview(open)
        content.addSubview(web)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 34),
            titleLabel.centerXAnchor.constraint(equalTo: header.centerXAnchor),
            titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            titleLabel.leadingAnchor.constraint(greaterThanOrEqualTo: header.leadingAnchor, constant: 84),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: open.leadingAnchor, constant: -10),
            open.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            open.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            web.topAnchor.constraint(equalTo: header.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            web.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content
        // Cascade from the last Little Peek, or center.
        if let last = Self.open.last?.window {
            window.setFrameTopLeftPoint(NSPoint(x: last.frame.minX + 26, y: last.frame.maxY - 26))
        } else {
            window.center()
        }
        observers = [
            web.observe(\.title) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    guard let self, let title = web.title, !title.isEmpty else { return }
                    self.titleLabel.stringValue = title
                    self.window.title = title
                }
            },
        ]
        tab.load(url)
    }

    /// Moves the live page into a tab of the current Peek window.
    @objc private func promote() {
        promoted = true
        observers.removeAll()
        let browser = AppDelegate.shared.browsingWindow
        browser.insert(tab, after: nil, activate: true)
        window.close()
        browser.showWindow(nil)
    }

    func windowWillClose(_ notification: Notification) {
        observers.removeAll()
        if !promoted { tab.close() }
        Self.open.removeAll { $0 === self }
    }
}
