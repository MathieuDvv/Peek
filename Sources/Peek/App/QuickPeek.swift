import AppKit
import Carbon.HIToolbox
import QuartzCore

/// Quick Peek: a global shortcut (any Space, even over full-screen apps) brings up a compact bar to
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

    private let bar = KeyPanel(contentRect: .zero,
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
    private let field = NSTextField()
    private let mode = NSButton()
    private let send = MetallicButton()
    private var promptWidth: NSLayoutConstraint?
    private let surface = QuickPeekBarSurface()
    private var dismissal: Task<Void, Never>?
    private var isOpen = false
    private var previousMode: Bool?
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
        bar.animationBehavior = .none
        bar.title = "Quick Peek"
        bar.isRestorable = false

        field.font = .systemFont(ofSize: 15, weight: .medium)
        field.textColor = .white
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderAttributedString = NSAttributedString(string: "Search or ask anything", attributes: [
            .foregroundColor: NSColor(white: 0.64, alpha: 1), .font: field.font!,
        ])
        field.setAccessibilityLabel("Quick Peek")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        mode.isBordered = false
        mode.target = self
        mode.action = #selector(toggleMode)
        mode.toolTip = "Switch between Search and Ask (Tab)"
        mode.setContentCompressionResistancePriority(.required, for: .horizontal)
        send.icon = HugeIcon.arrowUp.image(size: 16, stroke: 1.8)
        send.target = self
        send.action = #selector(submitFromButton)

        let controls = surface.controls
        for view in [field, mode, send] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(view)
        }
        let width = field.widthAnchor.constraint(equalToConstant: 150)
        width.priority = .defaultHigh
        promptWidth = width
        NSLayoutConstraint.activate([
            field.leadingAnchor.constraint(equalTo: controls.leadingAnchor, constant: 19),
            field.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            width,
            mode.leadingAnchor.constraint(equalTo: field.trailingAnchor, constant: 3),
            mode.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            mode.trailingAnchor.constraint(lessThanOrEqualTo: send.leadingAnchor, constant: -8),
            send.trailingAnchor.constraint(equalTo: controls.trailingAnchor, constant: -9),
            send.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            send.widthAnchor.constraint(equalToConstant: 32),
            send.heightAnchor.constraint(equalTo: send.widthAnchor),
        ])
        bar.contentView = surface
        updateMode()
    }

    func toggle() {
        if isOpen { hide() } else { show() }
    }

    func show() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
        dismissal?.cancel()
        dismissal = nil
        isOpen = true
        let visible = screen.visibleFrame
        let width = min(424, visible.width - 32)
        let top = min(visible.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        let x = min(max(screen.frame.midX - width / 2, visible.minX + 16), visible.maxX - width - 16)
        let height = QuickPeekBarSurface.height
        bar.setFrame(NSRect(x: x, y: top - height, width: width, height: height), display: true)
        field.stringValue = ""
        field.placeholderAttributedString = NSAttributedString(
            string: Prefs.aiEnabled ? "Search or ask anything" : "Search or enter address",
            attributes: [.foregroundColor: NSColor(white: 0.64, alpha: 1), .font: field.font!])
        forcedAsk = nil
        updateMode()
        bar.makeKeyAndOrderFront(nil)
        bar.makeFirstResponder(field)
        surface.layoutSubtreeIfNeeded()
        surface.morph(opening: true)
    }

    func hide(animated: Bool = true) {
        guard isOpen else { return }
        isOpen = false
        if animated && BrowserMotion.enabled(for: surface) {
            surface.morph(opening: false)
            dismissal = Task { [weak self] in
                try? await Task.sleep(for: .seconds(QuickPeekBarSurface.dismissalDuration))
                guard let self, !Task.isCancelled else { return }
                self.bar.orderOut(nil)
                self.dismissal = nil
            }
        } else {
            bar.orderOut(nil)
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        if (notification.object as? NSWindow) === bar { hide() }
    }

    private var prompt: String { field.currentEditor()?.string ?? field.stringValue }

    private var asksChat: Bool { Prefs.aiEnabled && (forcedAsk ?? OmniboxView.looksLikeQuestion(prompt)) }

    @objc private func toggleMode() {
        guard Prefs.aiEnabled else { return }
        forcedAsk = !asksChat
        updateMode()
        bar.makeFirstResponder(field)
    }

    private func updateMode() {
        let text = prompt
        let font = field.font ?? .systemFont(ofSize: 15, weight: .medium)
        let visibleText = text.isEmpty ? field.placeholderAttributedString?.string ?? "" : text
        promptWidth?.constant = ceil((visibleText as NSString).size(withAttributes: [.font: font]).width) + 6
        let hasPrompt = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // Without AI there's only Search: no mode to show or switch.
        mode.isHidden = !hasPrompt || !Prefs.aiEnabled
        send.isEnabled = hasPrompt

        let ask = asksChat
        guard previousMode != ask else { return }
        previousMode = ask
        let name = ask ? "Chat" : "Search"
        mode.attributedTitle = NSAttributedString(string: "– " + name, attributes: [
            .foregroundColor: NSColor(white: 0.61, alpha: 1), .font: NSFont.systemFont(ofSize: 13, weight: .medium),
        ])
        mode.setAccessibilityLabel("\(name) mode")
        send.setAccessibilityLabel(ask ? "Ask Chat" : "Search")
    }

    func controlTextDidChange(_ obj: Notification) { updateMode() }

    @objc private func submitFromButton() { submit(ask: asksChat) }

    private func submit(ask: Bool) {
        let q = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        let source = bar.frame
        hide(animated: false)
        present(q, ask: ask, from: source)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            toggleMode(); return true
        case #selector(NSResponder.cancelOperation(_:)):
            hide(); return true
        case #selector(NSResponder.insertNewline(_:)):
            let mods = NSApp.currentEvent?.modifierFlags ?? []
            submit(ask: mods.contains(.command) ? Prefs.aiEnabled : mods.contains(.shift) ? false : asksChat)
            return true
        default:
            return false
        }
    }

    // MARK: Result

    /// A link from another app: it opens in the Quick Peek panel, ready to move into a tab with ⌘O.
    func present(_ url: URL) {
        hide(animated: false)
        result?.close()
        let window = QuickPeekResult(url: url)
        window.onClose = { [weak self, weak window] in if self?.result === window { self?.result = nil } }
        result = window
        window.show()
    }

    private func present(_ query: String, ask: Bool, from source: NSRect) {
        result?.close()
        let window = QuickPeekResult(query: query, ask: ask)
        window.onClose = { [weak self, weak window] in if self?.result === window { self?.result = nil } }
        result = window
        window.show(below: source)
    }
}
