import AppKit

/// The new tab page's box, Dia-style: it behaves like an address bar with suggestions shown inside the card.
/// The first rows are "query — Google" and "query — Chat"; questions put Chat first, addresses put Open first.
final class OmniboxView: NSView, NSTextFieldDelegate {
    enum Action { case open(URL), search(String), chat(String) }

    let field = NSTextField()
    let chips = NSStackView()
    var onAction: ((Action) -> Void)?

    private let searchIcon = NSImageView()
    private let list = NSStackView()
    private let actionButton = NSButton()
    private var rows: [SuggestionRow] = []
    private var selected = 0
    private var suggestTask: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.borderWidth = 0.5
        shadow = NSShadow()
        layer?.shadowOpacity = 1
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -2)

        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
        searchIcon.contentTintColor = .labelColor

        field.placeholderString = "Search, enter an address, or ask anything…"
        field.font = .systemFont(ofSize: 17)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        list.orientation = .vertical
        list.spacing = 0
        list.alignment = .leading

        actionButton.isBordered = false
        actionButton.wantsLayer = true
        actionButton.layer?.cornerRadius = 15
        actionButton.target = self
        actionButton.action = #selector(runSelected)

        chips.orientation = .horizontal
        chips.spacing = 6

        let top = NSStackView(views: [searchIcon, field])
        top.spacing = 12
        let bottom = NSStackView(views: [chips, NSView(), actionButton])
        bottom.spacing = 6
        for v in [top, list, bottom] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: topAnchor, constant: 18),
            top.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 22),
            top.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            list.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12),
            list.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            list.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            bottom.topAnchor.constraint(equalTo: list.bottomAnchor, constant: 8),
            bottom.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            bottom.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            bottom.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14),
            actionButton.heightAnchor.constraint(equalToConstant: 30),
            actionButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 30),
        ])
        rebuild(query: "", suggestions: [])
    }

    required init?(coder: NSCoder) { fatalError() }

    func focus() { window?.makeFirstResponder(field) }

    func clear() {
        field.stringValue = ""
        rebuild(query: "", suggestions: [])
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = (dark ? NSColor(white: 0.2, alpha: 1) : NSColor.white).cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
            layer?.shadowColor = NSColor.black.withAlphaComponent(dark ? 0.4 : 0.07).cgColor
            let empty = rows.isEmpty
            actionButton.layer?.backgroundColor = empty ? NSColor.labelColor.withAlphaComponent(0.06).cgColor
                                                        : NSColor.labelColor.withAlphaComponent(0.78).cgColor
        }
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

    private func rebuild(query q: String, suggestions: [String]) {
        rows.forEach { $0.removeFromSuperview() }
        rows.removeAll()
        if !q.isEmpty {
            let search = SuggestionRow(icon: "magnifyingglass", title: q, detail: Self.engineName, shortcut: "⇧⌘↩", action: .search(q))
            let chat = SuggestionRow(icon: "bubble.left", title: q, detail: "Chat", shortcut: "⌃⌘↩", action: .chat(q))
            if let url = Self.looksLikeAddress(q) {
                let host = url.host ?? q
                rows = [SuggestionRow(icon: "globe", title: host, detail: "Open", shortcut: nil, action: .open(url)), search, chat]
            } else if Self.looksLikeQuestion(q) {
                rows = [chat, search]
            } else {
                rows = [search, chat]
            }
            for s in suggestions.prefix(4) where s.lowercased() != q.lowercased() {
                rows.append(SuggestionRow(suggestion: s, typed: q))
            }
        }
        for (i, row) in rows.enumerated() {
            row.onHover = { [weak self] in self?.select(i) }
            row.onClick = { [weak self] in self?.select(i); self?.runSelected() }
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        list.isHidden = rows.isEmpty
        select(0)
    }

    private func select(_ i: Int) {
        selected = rows.isEmpty ? 0 : max(0, min(i, rows.count - 1))
        for (j, row) in rows.enumerated() { row.isSelected = j == selected }
        updateActionButton()
    }

    private func updateActionButton() {
        let label: String
        switch rows.indices.contains(selected) ? rows[selected].action : nil {
        case .open?: label = "Open"
        case .chat?: label = "Chat"
        case .search?: label = Self.engineName
        case nil: label = ""
        }
        if label.isEmpty {
            actionButton.attributedTitle = NSAttributedString()
            actionButton.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: "Go")?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
            actionButton.contentTintColor = .tertiaryLabelColor
        } else {
            actionButton.image = nil
            let t = NSMutableAttributedString(string: "  \(label)  ", attributes: [
                .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.white,
            ])
            t.append(NSAttributedString(string: "↩  ", attributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.white.withAlphaComponent(0.6),
            ]))
            actionButton.attributedTitle = t
        }
        updateColors()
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

/// One row in the omnibox: icon, text, an optional "— Google" detail and a shortcut hint.
final class SuggestionRow: NSView {
    let action: OmniboxView.Action
    var onHover: (() -> Void)?
    var onClick: (() -> Void)?
    var isSelected = false { didSet { needsDisplay = true } }
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let shortcutLabel = NSTextField(labelWithString: "")

    init(icon symbol: String, title: String, detail: String, shortcut: String?, action: OmniboxView.Action) {
        self.action = action
        super.init(frame: .zero)
        let s = NSMutableAttributedString(string: title, attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.labelColor])
        s.append(NSAttributedString(string: " — \(detail)", attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.secondaryLabelColor]))
        setUp(symbol: symbol, text: s, shortcut: shortcut, strongIcon: true)
    }

    /// A search suggestion; the part beyond what was typed is bold.
    init(suggestion: String, typed: String) {
        action = .search(suggestion)
        super.init(frame: .zero)
        let s = NSMutableAttributedString()
        if suggestion.lowercased().hasPrefix(typed.lowercased()) {
            s.append(NSAttributedString(string: String(suggestion.prefix(typed.count)), attributes: [.font: NSFont.systemFont(ofSize: 15)]))
            s.append(NSAttributedString(string: String(suggestion.dropFirst(typed.count)), attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .bold)]))
        } else {
            s.append(NSAttributedString(string: suggestion, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .bold)]))
        }
        s.addAttribute(.foregroundColor, value: NSColor.labelColor, range: NSRange(location: 0, length: s.length))
        setUp(symbol: "magnifyingglass", text: s, shortcut: nil, strongIcon: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setUp(symbol: String, text: NSAttributedString, shortcut: String?, strongIcon: Bool) {
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
        icon.contentTintColor = strongIcon ? .labelColor : .secondaryLabelColor
        label.attributedStringValue = text
        label.lineBreakMode = .byTruncatingTail
        shortcutLabel.stringValue = shortcut ?? ""
        shortcutLabel.font = .systemFont(ofSize: 13)
        shortcutLabel.textColor = .tertiaryLabelColor
        for v in [icon, label, shortcutLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 40),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 14),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.trailingAnchor.constraint(lessThanOrEqualTo: shortcutLabel.leadingAnchor, constant: -10),
            shortcutLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            shortcutLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func draw(_ dirtyRect: NSRect) {
        guard isSelected else { return }
        NSColor.labelColor.withAlphaComponent(0.09).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill()
    }

    override func mouseEntered(with event: NSEvent) { onHover?() }
    override func mouseUp(with event: NSEvent) { onClick?() }
}
