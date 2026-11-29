import AppKit

/// The list under the address bar while typing: the same suggestions as the new tab box (open tabs,
/// bookmarks, history, earlier searches, the engine's), in a panel that floats over the page, plus an
/// address completed inline in the field. Up and Down pick a row, Return opens it, Escape closes the list.
final class AddressSuggestions: NSObject, NSTextFieldDelegate {
    private weak var controller: BrowserWindowController?
    private let field: AddressField
    private weak var anchor: NSView?

    private let panel: NSPanel
    private let background = NSVisualEffectView()
    private let tint = NSView()
    private let list = NSStackView()
    private var rows: [SuggestionRow] = []
    private var selected = 0
    private var typed = ""
    private var completion: Suggestions.Completion?
    private var engineSuggestions: [String] = []
    private var deleting = false
    private var task: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private static let inset: CGFloat = 5

    var isVisible: Bool { panel.isVisible }

    init(controller: BrowserWindowController, field: AddressField, anchor: NSView) {
        self.controller = controller
        self.field = field
        self.anchor = anchor
        panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        super.init()
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none

        background.material = .menu
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 10
        background.layer?.masksToBounds = true
        background.layer?.borderWidth = 0.5
        list.orientation = .vertical
        list.spacing = 0
        list.alignment = .leading
        list.setAccessibilityRole(.list)
        list.setAccessibilityLabel("Suggestions")
        list.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(list)
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: background.topAnchor, constant: Self.inset),
            list.leadingAnchor.constraint(equalTo: background.leadingAnchor, constant: Self.inset),
            list.trailingAnchor.constraint(equalTo: background.trailingAnchor, constant: -Self.inset),
        ])
        // Mostly opaque, so the rows stay readable over a white page as well as a dark one.
        tint.wantsLayer = true
        tint.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(tint, positioned: .below, relativeTo: list)
        NSLayoutConstraint.activate([
            tint.topAnchor.constraint(equalTo: background.topAnchor),
            tint.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            tint.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: background.trailingAnchor),
        ])
        panel.contentView = background
        field.delegate = self

        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: controller.window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hide() }
            },
            center.addObserver(forName: NSWindow.didResizeNotification, object: controller.window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.position() }
            },
            center.addObserver(forName: NSWindow.didMoveNotification, object: controller.window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.position() }
            },
        ]
    }

    func hide() {
        task?.cancel()
        engineSuggestions = []
        completion = nil
        guard panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    // MARK: Typing

    func controlTextDidChange(_ obj: Notification) {
        guard let editor = field.currentEditor() as? NSTextView else { return }
        let previous = typed.trimmingCharacters(in: .whitespaces)
        typed = editor.string
        // On a results page the field holds the query: completing an address there would get in the way.
        let editingQuery = controller?.activeTab?.resultSearch != nil
        completion = Suggestions.applyCompletion(to: editor, typed: typed, allowed: !deleting && !editingQuery)
        deleting = false
        let q = typed.trimmingCharacters(in: .whitespaces)
        if previous.isEmpty || !q.lowercased().hasPrefix(previous.lowercased()) { engineSuggestions = [] }
        engineSuggestions = engineSuggestions.filter { $0.lowercased().hasPrefix(q.lowercased()) }
        rebuild()
        task?.cancel()
        guard !q.isEmpty, Suggestions.looksLikeAddress(q) == nil else { return }
        task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let list = await Suggestions.fetchEngineSuggestions(q)
            guard !Task.isCancelled, let self, self.typed.trimmingCharacters(in: .whitespaces) == q,
                  self.field.currentEditor() != nil else { return }
            let keep = self.selected
            self.engineSuggestions = list
            self.rebuild()
            self.select(keep)
        }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        typed = ""
        hide()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)):
            guard isVisible else { return false }
            select(selected + 1); return true
        case #selector(NSResponder.moveUp(_:)):
            guard isVisible else { return false }
            select(selected - 1); return true
        case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)),
             #selector(NSResponder.deleteWordBackward(_:)), #selector(NSResponder.deleteToBeginningOfLine(_:)):
            deleting = true
            return false
        case #selector(NSResponder.insertNewline(_:)):
            // On a results page the first row is the page's own mode: the address bar's Return handles it.
            let resultPage = controller?.activeTab?.resultSearch != nil
            guard isVisible, rows.indices.contains(selected), !(selected == 0 && completion == nil && resultPage) else {
                hide(); return false
            }
            let action = rows[selected].action
            hide()
            run(action)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            guard isVisible else { return false }
            if completion != nil {
                textView.string = typed
                textView.selectedRange = NSRange(location: (typed as NSString).length, length: 0)
                completion = nil
                rebuild()
            } else {
                hide()
            }
            return true
        default:
            return false
        }
    }

    // MARK: Rows

    private func rebuild() {
        guard let controller else { return }
        var specs = Suggestions.rows(typed: typed, completion: completion, engine: engineSuggestions,
                                     current: controller.activeTab, limit: 8)
        // On a results page, Return keeps the page's mode: put that mode first.
        if completion == nil, let tab = controller.activeTab, tab.resultSearch != nil {
            let first = tab.answer != nil ? "chat" : "search"
            if let i = specs.firstIndex(where: { $0.id == first }), i != 0 { specs.insert(specs.remove(at: i), at: 0) }
        }
        guard !specs.isEmpty, field.currentEditor() != nil else { hide(); return }

        var old = Dictionary(rows.map { ($0.identity, $0) }, uniquingKeysWith: { a, _ in a })
        var next: [SuggestionRow] = []
        for spec in specs {
            var spec = spec
            spec.shortcut = nil
            let row = old.removeValue(forKey: spec.id) ?? SuggestionRow(identity: spec.id, compact: true)
            row.apply(spec)
            next.append(row)
        }
        old.values.forEach { $0.removeFromSuperview() }
        for (i, row) in next.enumerated() {
            row.onHover = { [weak self] in self?.select(i) }
            row.onClick = { [weak self] in self?.click(i) }
            if row.superview !== list {
                list.insertArrangedSubview(row, at: i)
                row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
            } else if list.arrangedSubviews.firstIndex(of: row) != i {
                list.removeArrangedSubview(row)
                list.insertArrangedSubview(row, at: i)
            }
        }
        rows = next
        select(0)
        show()
    }

    private func select(_ i: Int) {
        selected = rows.isEmpty ? 0 : max(0, min(i, rows.count - 1))
        for (j, row) in rows.enumerated() { row.isSelected = j == selected }
    }

    private func click(_ i: Int) {
        guard rows.indices.contains(i) else { return }
        let action = rows[i].action
        // The typed row on a results page goes through the address bar, which keeps the engine or Chat.
        if i == 0, completion == nil, controller?.activeTab?.resultSearch != nil {
            hide()
            field.sendAction(field.action, to: field.target)
            return
        }
        hide()
        run(action)
    }

    private func run(_ action: OmniboxView.Action) {
        guard let controller else { return }
        let tab = controller.activeTab ?? controller.openTab(url: nil)
        field.abortEditing()
        switch action {
        case .open(let url):
            controller.load(url, in: tab)
        case .search(let q):
            if let url = WebSearch(q).url { controller.load(url, in: tab) }
        case .chat(let q):
            controller.answer(q, about: nil, in: tab)
        case .switchTo(let target):
            guard let owner = target.window else { return }
            owner.select(target)
            owner.showWindow(nil)
        case .command:
            break
        }
    }

    // MARK: Panel

    private func show() {
        guard let parent = controller?.window else { return }
        panel.appearance = parent.effectiveAppearance
        background.effectiveAppearance.performAsCurrentDrawingAppearance {
            background.layer?.borderColor = NSColor.separatorColor.cgColor
            tint.layer?.backgroundColor = Chrome.card.withAlphaComponent(0.86).cgColor
        }
        if !panel.isVisible {
            parent.addChildWindow(panel, ordered: .above)
            panel.orderFront(nil)
        }
        position()
    }

    private func position() {
        guard panel.isVisible, let anchor, let window = anchor.window else { return }
        let rect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let width = max(rect.width, 420)
        list.layoutSubtreeIfNeeded()
        let height = CGFloat(rows.count) * 30 + Self.inset * 2
        panel.setFrame(NSRect(x: rect.minX - 4, y: rect.minY - 6 - height, width: width + 8, height: height), display: true)
    }
}
