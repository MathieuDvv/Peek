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
    private let modeChip = HoverButton()
    private let icon = NSImageView()
    private let surface = QuickPeekBarSurface()
    private var openingPoint = NSPoint.zero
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

        icon.image = .newTabMark ?? HugeIcon.search.image(size: 16)
        icon.contentTintColor = NSColor(white: 0.83, alpha: 1)
        icon.imageScaling = .scaleNone
        field.font = .systemFont(ofSize: 15, weight: .medium)
        field.textColor = .white
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.placeholderAttributedString = NSAttributedString(string: "Search or ask anything", attributes: [
            .foregroundColor: NSColor(white: 0.68, alpha: 1), .font: NSFont.systemFont(ofSize: 15, weight: .medium),
        ])
        field.setAccessibilityLabel("Quick Peek")
        modeChip.imagePosition = .imageLeading
        modeChip.imageHugsTitle = true
        modeChip.cornerRadius = 10
        modeChip.horizontalPadding = 9
        modeChip.baseColor = NSColor.white.withAlphaComponent(0.10)
        modeChip.hoverColor = NSColor.white.withAlphaComponent(0.17)
        modeChip.contentTintColor = NSColor(white: 0.90, alpha: 1)
        modeChip.target = self
        modeChip.action = #selector(toggleMode)
        modeChip.toolTip = "Switch between Search and Ask (Tab)"

        let controls = surface.controls
        for view in [icon, field, modeChip] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            controls.addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: controls.leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            field.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9),
            field.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            field.trailingAnchor.constraint(equalTo: modeChip.leadingAnchor, constant: -8),
            modeChip.trailingAnchor.constraint(equalTo: controls.trailingAnchor, constant: -9),
            modeChip.centerYAnchor.constraint(equalTo: controls.centerYAnchor),
            modeChip.heightAnchor.constraint(equalToConstant: 27),
            modeChip.widthAnchor.constraint(greaterThanOrEqualToConstant: 76),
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
        let width = min(392, visible.width - 32)
        let top = min(visible.maxY, screen.frame.maxY - screen.safeAreaInsets.top)
        let right = visible.maxX - 16
        let notchEdge = screen.auxiliaryTopRightArea?.minX
        // Open just under the right edge of the camera housing, with a corner placement on other displays.
        let x = notchEdge.map { max(visible.minX + 16, min(right - width, $0 - 24)) } ?? right - width
        let height = QuickPeekBarSurface.height
        openingPoint = NSPoint(x: notchEdge.map { min(width - 22, max(22, $0 - x)) } ?? width - 30, y: height - 4)
        bar.setFrame(NSRect(x: x, y: top - height, width: width, height: height), display: true)
        field.stringValue = ""
        forcedAsk = nil
        updateMode()
        bar.makeKeyAndOrderFront(nil)
        bar.makeFirstResponder(field)
        surface.layoutSubtreeIfNeeded()
        surface.morph(from: openingPoint, opening: true)
    }

    func hide(animated: Bool = true) {
        guard isOpen else { return }
        isOpen = false
        if animated && BrowserMotion.enabled(for: surface) {
            surface.morph(from: openingPoint, opening: false)
            dismissal = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(160))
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
        guard previousMode != ask else { return }
        previousMode = ask
        let name = ask ? "Ask" : "Search"
        modeChip.image = (ask ? HugeIcon.sparkles : .search).image(size: 13, stroke: 1.7)
        modeChip.attributedTitle = NSAttributedString(string: name, attributes: [
            .foregroundColor: NSColor(white: 0.90, alpha: 1), .font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
        ])
        modeChip.setAccessibilityLabel("\(name) mode")
        BrowserMotion.fadeIn(modeChip, from: 0.5)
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
            let source = bar.frame
            hide(animated: false)
            present(q, ask: ask, from: source)
            return true
        default:
            return false
        }
    }

    // MARK: Result

    private func present(_ query: String, ask: Bool, from source: NSRect) {
        result?.close()
        let window = QuickPeekResult(query: query, ask: ask)
        window.onClose = { [weak self, weak window] in if self?.result === window { self?.result = nil } }
        result = window
        window.show(below: source)
    }
}
