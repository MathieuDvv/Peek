import AppKit
import Carbon.HIToolbox

/// Quick Peek: a global shortcut (any Space, even over full-screen apps) brings up an OLED-black pill to
/// search the web or ask Chat. The result opens in a floating window you can keep beside your work, or
/// move into Peek with "Open in Peek". Tab switches between Search and Ask; Escape dismisses.
final class QuickPeek: NSObject, NSTextFieldDelegate, NSWindowDelegate {
    static let shared = QuickPeek()

    /// The shortcuts offered in Settings: id, label, key code, Carbon modifiers.
    static let shortcuts: [(id: String, title: String, key: UInt32, modifiers: UInt32)] = [
        ("optionShiftSpace", "⌥⇧Space", UInt32(kVK_Space), UInt32(optionKey | shiftKey)),
        ("optionSpace", "⌥Space", UInt32(kVK_Space), UInt32(optionKey)),
        ("controlOptionSpace", "⌃⌥Space", UInt32(kVK_Space), UInt32(controlKey | optionKey)),
        ("commandShiftSpace", "⇧⌘Space", UInt32(kVK_Space), UInt32(cmdKey | shiftKey)),
        ("off", "Off", 0, 0),
    ]

    private var hotKey: EventHotKeyRef?
    private var handlerInstalled = false
    private(set) var registrationFailed = false

    private let bar = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 680, height: 60),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let field = NSTextField()
    private let modeChip = NSButton(title: "Search", target: nil, action: nil)
    private let icon = NSImageView()
    /// nil: decided from what was typed (questions go to Ask).
    private var forcedAsk: Bool?
    private var result: QuickPeekResult?

    override init() {
        super.init()
        buildBar()
    }

    // MARK: Shortcut

    /// (Re)registers the shortcut chosen in Settings.
    func registerHotKey() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        registrationFailed = false
        guard let choice = Self.shortcuts.first(where: { $0.id == Prefs.quickPeekShortcut }), choice.id != "off" else { return }
        if !handlerInstalled {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var id = EventHotKeyID()
                let status = GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                               nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard status == noErr, id.signature == OSType(0x5045454B), id.id == 1 else {
                    return OSStatus(eventNotHandledErr)
                }
                Task { @MainActor in QuickPeek.shared.toggle() }
                return noErr
            }, 1, &spec, nil, nil)
            guard status == noErr else { registrationFailed = true; return }
            handlerInstalled = true
        }
        let id = EventHotKeyID(signature: OSType(0x5045454B), id: 1) // 'PEEK'
        let status = RegisterEventHotKey(choice.key, choice.modifiers, id, GetApplicationEventTarget(), 0, &hotKey)
        registrationFailed = status != noErr
    }

    var shortcutTitle: String {
        Self.shortcuts.first(where: { $0.id == Prefs.quickPeekShortcut })?.title ?? "Off"
    }

    // MARK: Bar

    private func buildBar() {
        bar.isOpaque = false
        bar.backgroundColor = .clear
        bar.hasShadow = true
        bar.level = .statusBar
        bar.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        bar.isReleasedWhenClosed = false
        bar.hidesOnDeactivate = false
        bar.delegate = self
        bar.appearance = NSAppearance(named: .darkAqua)
        bar.animationBehavior = .utilityWindow

        let pill = NSView()
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor.black.cgColor
        pill.layer?.cornerRadius = 30
        pill.layer?.cornerCurve = .continuous
        pill.layer?.borderWidth = 1
        pill.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor

        icon.contentTintColor = NSColor.white.withAlphaComponent(0.7)
        field.font = .systemFont(ofSize: 20)
        field.textColor = .white
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderAttributedString = NSAttributedString(string: "Search or ask anything", attributes: [
            .foregroundColor: NSColor.white.withAlphaComponent(0.38), .font: NSFont.systemFont(ofSize: 20),
        ])
        field.setAccessibilityLabel("Quick Peek")
        modeChip.isBordered = false
        modeChip.wantsLayer = true
        modeChip.layer?.cornerRadius = 12
        modeChip.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.1).cgColor
        modeChip.target = self
        modeChip.action = #selector(toggleMode)
        modeChip.toolTip = "Tab switches between Search and Ask"

        for v in [icon, field, modeChip] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            pill.addSubview(v)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 22),
            icon.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 14),
            field.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            field.trailingAnchor.constraint(equalTo: modeChip.leadingAnchor, constant: -12),
            modeChip.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -16),
            modeChip.centerYAnchor.constraint(equalTo: pill.centerYAnchor),
            modeChip.heightAnchor.constraint(equalToConstant: 24),
            modeChip.widthAnchor.constraint(greaterThanOrEqualToConstant: 64),
        ])
        bar.contentView = pill
        updateMode()
    }

    func toggle() {
        if bar.isVisible { hide() } else { show() }
    }

    func show() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let width = min(680, visible.width - 80)
        bar.setFrame(NSRect(x: visible.midX - width / 2, y: visible.minY + visible.height * 0.68, width: width, height: 60), display: true)
        field.stringValue = ""
        forcedAsk = nil
        updateMode()
        bar.makeKeyAndOrderFront(nil)
        bar.makeFirstResponder(field)
    }

    func hide() { bar.orderOut(nil) }

    func windowDidResignKey(_ notification: Notification) {
        if (notification.object as? NSWindow) === bar { hide() }
    }

    private var asksChat: Bool {
        forcedAsk ?? OmniboxView.looksLikeQuestion(field.stringValue)
    }

    @objc private func toggleMode() {
        forcedAsk = !asksChat
        updateMode()
        bar.makeFirstResponder(field)
    }

    private func updateMode() {
        let ask = asksChat
        icon.image = (ask ? HugeIcon.sparkles : .search).image(size: 20, stroke: 1.7)
        modeChip.attributedTitle = NSAttributedString(string: ask ? "Ask" : "Search", attributes: [
            .foregroundColor: NSColor.white.withAlphaComponent(0.85), .font: NSFont.systemFont(ofSize: 12.5, weight: .medium),
        ])
    }

    func controlTextDidChange(_ obj: Notification) { updateMode() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            toggleMode(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide(); return true
        case #selector(NSResponder.insertNewline(_:)):
            let q = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return true }
            let mods = NSApp.currentEvent?.modifierFlags ?? []
            let ask = mods.contains(.command) ? true : mods.contains(.shift) ? false : asksChat
            hide()
            present(q, ask: ask)
            return true
        default:
            return false
        }
    }

    // MARK: Result

    private func present(_ query: String, ask: Bool) {
        result?.close()
        let window = QuickPeekResult(query: query, ask: ask)
        window.onClose = { [weak self, weak window] in if self?.result === window { self?.result = nil } }
        result = window
        window.show(below: bar.frame)
    }
}

/// The floating result: a search page or a Chat answer that stays above other apps on every Space.
final class QuickPeekResult: NSObject, NSWindowDelegate {
    private let panel: ResultPanel
    private var tab: Tab?
    private var answer: AnswerView?
    private let titleLabel = NSTextField(labelWithString: "")
    private let query: String
    var onClose: (() -> Void)?
    private var titleObserver: NSKeyValueObservation?

    init(query: String, ask: Bool) {
        self.query = query
        panel = ResultPanel(contentRect: NSRect(x: 0, y: 0, width: 780, height: 600),
                            styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        super.init()
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.minSize = NSSize(width: 420, height: 300)
        panel.delegate = self
        panel.title = query

        let content = NSView()
        content.wantsLayer = true
        let header = NSView()
        titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.stringValue = query
        let open = NSButton(title: "Open in Peek", target: self, action: #selector(openInPeek))
        open.bezelStyle = .push
        open.controlSize = .small
        open.keyEquivalent = "o"
        open.keyEquivalentModifierMask = .command
        open.toolTip = "Keep this in a Peek tab (⌘O)"
        let body: NSView
        if ask {
            let view = AnswerView(search: WebSearch(query), openLink: { url in
                AppDelegate.shared.browsingWindow.openTab(url: url)
                NSApp.activate()
            })
            answer = view
            body = view
        } else {
            let t = Tab()
            tab = t
            if let url = Suggestions.looksLikeAddress(query) ?? WebSearch(query).url { t.load(url) }
            titleObserver = t.webView.observe(\.title) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    if let title = web.title, !title.isEmpty { self?.titleLabel.stringValue = title }
                }
            }
            body = t.webView
        }
        for v in [header, titleLabel, open, body] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false }
        content.addSubview(header)
        header.addSubview(titleLabel)
        header.addSubview(open)
        content.addSubview(body)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: content.topAnchor),
            header.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 34),
            titleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 84), // clear of the traffic lights
            titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: open.leadingAnchor, constant: -10),
            open.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -10),
            open.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            body.topAnchor.constraint(equalTo: header.bottomAnchor),
            body.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        panel.contentView = content
    }

    func show(below barFrame: NSRect) {
        let screen = NSScreen.screens.first { $0.frame.intersects(barFrame) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? barFrame
        let size = NSSize(width: min(780, visible.width - 60), height: min(600, visible.height - 60))
        let origin = NSPoint(x: visible.midX - size.width / 2, y: max(visible.minY + 20, barFrame.maxY - size.height))
        panel.setFrame(NSRect(origin: origin, size: size), display: true)
        panel.makeKeyAndOrderFront(nil)
        if let answer {
            answer.ask(query, about: [])
            answer.focus()
        }
    }

    func close() { panel.close() }

    /// Moves the page (or answer) into a tab in Peek, as it is, and brings Peek forward.
    @objc private func openInPeek() {
        let browser = AppDelegate.shared.browsingWindow
        if let tab {
            titleObserver = nil
            self.tab = nil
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
        titleObserver = nil
        tab?.close()
        answer?.session.stop()
        onClose?()
    }
}

/// Escape closes the floating result.
final class ResultPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { close() }
}
