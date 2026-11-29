import AppKit

/// The new tab page's box: no card, no outline, just a caret blinking in the middle of the page.
/// Text is typed centered; search, Chat and suggestion rows appear in gray underneath, and a round send
/// button appears beside the text as soon as there is something to send.
/// Questions put Chat first, addresses put Open first.
final class OmniboxView: NSView, NSTextFieldDelegate {
    enum Action { case open(URL), search(String), chat(String) }

    let field = CenteredField()
    let chips = NSStackView()
    var onAction: ((Action) -> Void)?

    private let list = NSStackView()
    private let send = HoverButton()
    private var rows: [SuggestionRow] = []
    private var selected = 0
    private var suggestTask: Task<Void, Never>?
    /// Context chips ("Add tabs") stay out of the way until there's text or a page is attached.
    var showsChips = false { didSet { updateChips() } }
    private static let fieldHeight: CGFloat = 40
    private static let sendSize: CGFloat = 34

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.font = .systemFont(ofSize: 24, weight: .regular)
        field.alignment = .center
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.placeholderString = ""
        field.lineBreakMode = .byTruncatingHead
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setAccessibilityLabel("Search, enter an address, or ask anything")
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        list.orientation = .vertical
        list.spacing = 2
        list.alignment = .centerX
        list.setAccessibilityRole(.list)
        list.setAccessibilityLabel("Suggestions")

        send.image = HugeIcon.arrowUp.image(size: 18, stroke: 2, label: "Go")
        send.cornerRadius = Self.sendSize / 2
        send.target = self
        send.action = #selector(runSelected)
        send.toolTip = "Go (↩)"
        send.setAccessibilityLabel("Go")
        send.isHidden = true

        chips.orientation = .horizontal
        chips.spacing = 6
        chips.isHidden = true

        for v in [field, send, list, chips] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        let side = Self.sendSize + 14
        NSLayoutConstraint.activate([
            // Equal insets on both sides keep the text truly centered; the send button sits in the right one.
            field.topAnchor.constraint(equalTo: topAnchor),
            field.leadingAnchor.constraint(equalTo: leadingAnchor, constant: side),
            field.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -side),
            field.heightAnchor.constraint(equalToConstant: Self.fieldHeight),
            send.centerYAnchor.constraint(equalTo: field.centerYAnchor),
            send.trailingAnchor.constraint(equalTo: trailingAnchor),
            send.widthAnchor.constraint(equalToConstant: Self.sendSize),
            send.heightAnchor.constraint(equalToConstant: Self.sendSize),
            list.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 18),
            list.leadingAnchor.constraint(equalTo: leadingAnchor, constant: side - 14),
            list.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -(side - 14)),
            chips.topAnchor.constraint(equalTo: list.bottomAnchor, constant: 14),
            chips.centerXAnchor.constraint(equalTo: centerXAnchor),
            chips.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
            list.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor),
        ])
        rebuild(query: "", suggestions: [])
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Lets clicks anywhere on the empty page land in the field, so the caret is never lost.
    override func mouseDown(with event: NSEvent) { focus() }

    func focus() { window?.makeFirstResponder(field) }

    func clear() {
        field.stringValue = ""
        rebuild(query: "", suggestions: [])
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            field.textColor = .labelColor
            send.baseColor = NSColor.labelColor.withAlphaComponent(0.92)
            send.hoverColor = NSColor.labelColor.withAlphaComponent(0.75)
            send.contentTintColor = dark ? .black : .white
        }
    }

    private func updateChips() {
        BrowserMotion.setHidden(!showsChips, chips)
    }

    // MARK: Rows

    private static var engineName: String {
        let t = Prefs.searchTemplate
        if t.contains("duckduckgo") { return "DuckDuckGo" }
        if t.contains("kagi") { return "Kagi" }
        if t.contains("bing") { return "Bing" }
        return "Google"
    }

    /// Questions and requests go to Chat by default; everything else is a search.
    static func looksLikeQuestion(_ q: String) -> Bool {
        let s = q.lowercased().trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("?") { return true }
        let words = s.split(separator: " ")
        guard words.count >= 3, let first = words.first else { return false }
        let starters: Set<Substring> = ["what", "why", "how", "who", "when", "where", "which", "can", "could", "should",
                                        "would", "is", "are", "do", "does", "did", "explain", "summarize", "summarise",
                                        "write", "compare", "tell", "help", "give", "make", "create", "translate"]
        return starters.contains(first)
    }

    private static func looksLikeAddress(_ q: String) -> URL? {
        guard !q.contains(" "), q.contains(".") || q.contains("://") || q.hasPrefix("localhost") else { return nil }
        return Browser.url(fromInput: q)
    }

    /// Updates the rows in place: rows that stay (Search, Chat, a repeated suggestion) keep their view and
    /// only change text, so nothing blinks while typing; only genuinely new rows fade in.
    private func rebuild(query q: String, suggestions: [String]) {
        var specs: [SuggestionRow.Spec] = []
        if !q.isEmpty {
            let search = SuggestionRow.Spec(id: "search", icon: .search, title: q, detail: Self.engineName,
                                            shortcut: "⇧⌘↩", action: .search(q))
            let chat = SuggestionRow.Spec(id: "chat", icon: .chat, title: q, detail: "Chat", shortcut: "⌃⌘↩", action: .chat(q))
            if let url = Self.looksLikeAddress(q) {
                specs = [SuggestionRow.Spec(id: "open", icon: .globe, title: url.host ?? q, detail: "Open",
                                            shortcut: nil, action: .open(url)), search, chat]
            } else if Self.looksLikeQuestion(q) {
                specs = [chat, search]
            } else {
                specs = [search, chat]
            }
            for s in suggestions.prefix(4) where s.lowercased() != q.lowercased() {
                specs.append(.suggestion(s, typed: q))
            }
        }
        var old = Dictionary(rows.map { ($0.identity, $0) }, uniquingKeysWith: { a, _ in a })
        var next: [SuggestionRow] = []
        for spec in specs {
            let row = old.removeValue(forKey: spec.id) ?? SuggestionRow(identity: spec.id)
            row.apply(spec)
            next.append(row)
        }
        old.values.forEach { $0.removeFromSuperview() }
        for (i, row) in next.enumerated() {
            row.onHover = { [weak self] in self?.select(i) }
            row.onClick = { [weak self] in self?.select(i); self?.runSelected() }
            if row.superview !== list {
                list.insertArrangedSubview(row, at: i)
                row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
                BrowserMotion.fadeIn(row, offset: -4)
            } else if list.arrangedSubviews.firstIndex(of: row) != i {
                list.removeArrangedSubview(row)
                list.insertArrangedSubview(row, at: i)
            }
        }
        rows = next
        list.isHidden = rows.isEmpty
        BrowserMotion.setHidden(rows.isEmpty, send, pop: true)
        showsChips = !q.isEmpty || chipsPinned
        select(0)
    }

    /// Keeps the chips visible while a page is attached, even with no text.
    var chipsPinned = false { didSet { showsChips = showsChips || chipsPinned } }

    private func select(_ i: Int) {
        selected = rows.isEmpty ? 0 : max(0, min(i, rows.count - 1))
        for (j, row) in rows.enumerated() { row.isSelected = j == selected }
        if rows.indices.contains(selected) {
            let row = rows[selected]
            send.toolTip = "\(row.verb) (↩)"
            send.setAccessibilityLabel(row.verb)
        }
    }

    @objc private func runSelected() {
        guard rows.indices.contains(selected) else { return }
        onAction?(rows[selected].action)
    }

    // MARK: Typing

    func controlTextDidChange(_ obj: Notification) {
        let q = field.stringValue.trimmingCharacters(in: .whitespaces)
        rebuild(query: q, suggestions: [])
        suggestTask?.cancel()
        guard !q.isEmpty, Self.looksLikeAddress(q) == nil else { return }
        suggestTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let list = await Self.fetchSuggestions(q)
            guard !Task.isCancelled, let self, self.field.stringValue.trimmingCharacters(in: .whitespaces) == q else { return }
            let keep = self.rows.indices.contains(self.selected) ? self.selected : 0
            self.rebuild(query: q, suggestions: list)
            self.select(keep)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): select(selected + 1); return true
        case #selector(NSResponder.moveUp(_:)): select(selected - 1); return true
        case #selector(NSResponder.insertNewline(_:)):
            let q = field.stringValue.trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { return true }
            let mods = NSApp.currentEvent?.modifierFlags ?? []
            if mods.contains([.command, .shift]) { onAction?(.search(q)) }
            else if mods.contains([.command, .control]) { onAction?(.chat(q)) }
            else { runSelected() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            clear(); return true
        default:
            return false
        }
    }

    /// Search suggestions from the selected engine's suggestion endpoint (OpenSearch JSON: [query, [suggestions]]).
    private static func fetchSuggestions(_ q: String) async -> [String] {
        let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))) ?? q
        let t = Prefs.searchTemplate
        let endpoint: String
        if t.contains("duckduckgo") { endpoint = "https://duckduckgo.com/ac/?type=list&q=\(enc)" }
        else if t.contains("bing") { endpoint = "https://api.bing.com/osjson.aspx?query=\(enc)" }
        else if t.contains("google") { endpoint = "https://suggestqueries.google.com/complete/search?client=firefox&q=\(enc)" }
        else { return [] }
        guard let url = URL(string: endpoint),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
              json.count > 1, let list = json[1] as? [String] else { return [] }
        return list
    }
}

/// The new tab field: when empty, the caret blinks right in the middle.
final class CenteredField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok, let editor = currentEditor() as? NSTextView {
            editor.insertionPointColor = .labelColor
            editor.alignment = .center
        }
        return ok
    }
}

/// One row under the new tab field: icon, text, an optional "— Google" detail and a shortcut hint.
/// Rows are gray until selected; the selection fades in.
final class SuggestionRow: NSView {
    private(set) var action: OmniboxView.Action
    private var currentIcon: HugeIcon?
    var onHover: (() -> Void)?
    var onClick: (() -> Void)?
    var isSelected = false {
        didSet {
            guard isSelected != oldValue else { return }
            updateColors()
            guard BrowserMotion.enabled(for: self) else { highlight = isSelected ? 1 : 0; return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = BrowserMotion.timing
                animator().highlight = isSelected ? 1 : 0
            }
        }
    }
    @objc dynamic var highlight: CGFloat = 0 { didSet { needsDisplay = true } }
    override static func defaultAnimation(forKey key: NSAnimatablePropertyKey) -> Any? {
        key == "highlight" ? CABasicAnimation() : super.defaultAnimation(forKey: key)
    }
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")
    private var title = NSAttributedString()
    /// Identifies the row across rebuilds while typing.
    let identity: String
    var verb: String {
        switch action {
        case .open: return "Open"
        case .chat: return "Ask Chat"
        case .search: return "Search"
        }
    }

    struct Spec {
        var id: String
        var icon: HugeIcon
        var text: NSAttributedString
        var shortcut: String?
        var action: OmniboxView.Action
        var label: String

        init(id: String, icon: HugeIcon, title: String, detail: String, shortcut: String?, action: OmniboxView.Action) {
            let s = NSMutableAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 14.5)])
            s.append(NSAttributedString(string: "  —  \(detail)", attributes: [.font: NSFont.systemFont(ofSize: 14.5), .detail: true]))
            self.init(id: id, icon: icon, text: s, shortcut: shortcut, action: action, label: "\(title), \(detail)")
        }

        init(id: String, icon: HugeIcon, text: NSAttributedString, shortcut: String?, action: OmniboxView.Action, label: String) {
            self.id = id; self.icon = icon; self.text = text; self.shortcut = shortcut; self.action = action; self.label = label
        }

        /// A search suggestion; the part beyond what was typed is bold.
        static func suggestion(_ suggestion: String, typed: String) -> Spec {
            let s = NSMutableAttributedString()
            if suggestion.lowercased().hasPrefix(typed.lowercased()) {
                s.append(NSAttributedString(string: String(suggestion.prefix(typed.count)), attributes: [.font: NSFont.systemFont(ofSize: 14.5)]))
                s.append(NSAttributedString(string: String(suggestion.dropFirst(typed.count)), attributes: [.font: NSFont.systemFont(ofSize: 14.5, weight: .semibold)]))
            } else {
                s.append(NSAttributedString(string: suggestion, attributes: [.font: NSFont.systemFont(ofSize: 14.5, weight: .semibold)]))
            }
            return Spec(id: "s:" + suggestion.lowercased(), icon: .search, text: s, shortcut: nil,
                        action: .search(suggestion), label: "Search for \(suggestion)")
        }
    }

    init(identity: String) {
        self.identity = identity
        action = .search("")
        super.init(frame: .zero)
        setUp()
    }

    func apply(_ spec: Spec) {
        action = spec.action
        if icon.image == nil || currentIcon != spec.icon { icon.image = spec.icon.image(size: 16); currentIcon = spec.icon }
        title = spec.text
        shortcutLabel.stringValue = spec.shortcut ?? ""
        setAccessibilityLabel(spec.label)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setUp() {
        label.lineBreakMode = .byTruncatingTail
        shortcutLabel.font = .systemFont(ofSize: 12)
        for v in [icon, label, shortcutLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 36),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: shortcutLabel.leadingAnchor, constant: -10),
            shortcutLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    /// Gray at rest; the selected row reads at full strength.
    private func updateColors() {
        let main = resolve(isSelected ? .labelColor : .secondaryLabelColor)
        // Gray in both modes: the detail stays readable on the light and the dark page.
        let detail = resolve(.secondaryLabelColor)
        let t = NSMutableAttributedString(attributedString: title)
        t.addAttribute(.foregroundColor, value: main, range: NSRange(location: 0, length: t.length))
        t.enumerateAttribute(.detail, in: NSRange(location: 0, length: t.length)) { value, range, _ in
            if value != nil { t.addAttribute(.foregroundColor, value: detail, range: range) }
        }
        label.attributedStringValue = t
        icon.contentTintColor = main
        shortcutLabel.textColor = isSelected ? .secondaryLabelColor : .clear
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    override func draw(_ dirtyRect: NSRect) {
        guard highlight > 0 else { return }
        NSColor.labelColor.withAlphaComponent(0.07 * highlight).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }

    override func mouseEntered(with event: NSEvent) { onHover?() }
    override func mouseUp(with event: NSEvent) { onClick?() }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

private extension NSAttributedString.Key {
    static let detail = NSAttributedString.Key("PeekSuggestionDetail")
}
