import AppKit

/// The new tab page's box: no card, no outline, just a caret blinking in the middle of the page.
/// Text is typed centered; search, Chat and suggestion rows appear in gray underneath, and a round send
/// button appears beside the text as soon as there is something to send.
/// Questions put Chat first, addresses put Open first.
final class OmniboxView: NSView, NSTextFieldDelegate {
    enum Action { case open(URL), search(String), chat(String), switchTo(Tab), command(Int) }

    let field = CenteredField()
    let chips = NSStackView()
    var onAction: ((Action) -> Void)?

    private let list = NSStackView()
    private let send = MetallicButton()
    private var rows: [SuggestionRow] = []
    private var selected = 0
    private var suggestTask: Task<Void, Never>?
    /// What the user typed, without any inline-completed address after it.
    private var typed = ""
    private var completion: Suggestions.Completion?
    private var engineSuggestions: [String] = []
    /// Set by delete keys so the address isn't completed again right after the user removed it.
    private var deleting = false
    /// The tab this box belongs to: never offered as "Switch to Tab".
    weak var hostTab: Tab?
    /// Context chips ("Add tabs") stay out of the way until there's text or a page is attached.
    var showsChips = false { didSet { updateChips() } }
    private static let fieldHeight: CGFloat = 40
    private static let sendSize: CGFloat = 36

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

        send.icon = HugeIcon.arrowUp.image(size: 17, stroke: 2, label: "Go")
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
        rebuild()
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Lets clicks anywhere on the empty page land in the field, so the caret is never lost.
    override func mouseDown(with event: NSEvent) { focus() }

    func focus() { window?.makeFirstResponder(field) }

    func clear() {
        suggestTask?.cancel()
        field.stringValue = ""
        typed = ""
        completion = nil
        engineSuggestions = []
        rebuild()
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            field.textColor = .labelColor
        }
    }

    private func updateChips() {
        BrowserMotion.setHidden(!showsChips, chips)
    }

    // MARK: Rows

    /// Questions and requests go to Chat by default; everything else is a search.
    static func looksLikeQuestion(_ q: String) -> Bool {
        guard Prefs.aiEnabled else { return false }
        let s = q.lowercased().trimmingCharacters(in: .whitespaces)
        if s.hasSuffix("?") { return true }
        let words = s.split(separator: " ")
        guard words.count >= 3, let first = words.first else { return false }
        let starters: Set<Substring> = ["what", "why", "how", "who", "when", "where", "which", "can", "could", "should",
                                        "would", "is", "are", "do", "does", "did", "explain", "summarize", "summarise",
                                        "write", "compare", "tell", "help", "give", "make", "create", "translate"]
        return starters.contains(first)
    }

    /// Updates the rows in place: rows that stay (Search, Chat, a repeated suggestion) keep their view and
    /// only change text, so nothing blinks while typing; only genuinely new rows fade in.
    private func rebuild() {
        let q = typed.trimmingCharacters(in: .whitespaces)
        let specs = Suggestions.rows(typed: q, completion: completion, engine: engineSuggestions, current: hostTab)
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
        let text = field.currentEditor()?.string ?? field.stringValue
        let previous = typed.trimmingCharacters(in: .whitespaces)
        typed = text
        if let editor = field.currentEditor() as? NSTextView {
            completion = Suggestions.applyCompletion(to: editor, typed: text, allowed: !deleting)
        } else {
            completion = nil
        }
        deleting = false
        let q = text.trimmingCharacters(in: .whitespaces)
        // Keep the engine's list while it still fits what's typed, so rows don't flicker between keystrokes.
        if !q.lowercased().hasPrefix(previous.lowercased()) || previous.isEmpty { engineSuggestions = [] }
        engineSuggestions = engineSuggestions.filter { $0.lowercased().hasPrefix(q.lowercased()) }
        rebuild()
        suggestTask?.cancel()
        guard !q.isEmpty, Suggestions.looksLikeAddress(q) == nil else { return }
        suggestTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let list = await Suggestions.fetchEngineSuggestions(q)
            guard !Task.isCancelled, let self, self.typed.trimmingCharacters(in: .whitespaces) == q else { return }
            let keep = self.rows.indices.contains(self.selected) ? self.selected : 0
            self.engineSuggestions = list
            self.rebuild()
            self.select(keep)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): select(selected + 1); return true
        case #selector(NSResponder.moveUp(_:)): select(selected - 1); return true
        case #selector(NSResponder.deleteBackward(_:)), #selector(NSResponder.deleteForward(_:)),
             #selector(NSResponder.deleteWordBackward(_:)), #selector(NSResponder.deleteToBeginningOfLine(_:)):
            deleting = true
            return false
        case #selector(NSResponder.insertNewline(_:)):
            let q = typed.trimmingCharacters(in: .whitespaces)
            guard !q.isEmpty else { return true }
            let mods = NSApp.currentEvent?.modifierFlags ?? []
            if mods.contains([.command, .shift]) { onAction?(.search(q)) }
            else if mods.contains([.command, .control]), Prefs.aiEnabled { onAction?(.chat(q)) }
            else { runSelected() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            // First Escape drops the completed part, the second clears the box.
            if completion != nil, let editor = field.currentEditor() {
                editor.string = typed
                editor.selectedRange = NSRange(location: (typed as NSString).length, length: 0)
                completion = nil
                rebuild()
            } else {
                clear()
            }
            return true
        default:
            return false
        }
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
        case .switchTo: return "Switch to Tab"
        case .command: return "Run"
        }
    }

    struct Spec {
        var id: String
        var icon: HugeIcon
        /// A site's favicon, shown instead of `icon` when known.
        var image: NSImage?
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

        /// A search suggestion; the part beyond what was typed is bold. Earlier searches get a clock.
        static func suggestion(_ suggestion: String, typed: String, past: Bool = false) -> Spec {
            let s = NSMutableAttributedString()
            if suggestion.lowercased().hasPrefix(typed.lowercased()) {
                s.append(NSAttributedString(string: String(suggestion.prefix(typed.count)), attributes: [.font: NSFont.systemFont(ofSize: 14.5)]))
                s.append(NSAttributedString(string: String(suggestion.dropFirst(typed.count)), attributes: [.font: NSFont.systemFont(ofSize: 14.5, weight: .semibold)]))
            } else {
                s.append(NSAttributedString(string: suggestion, attributes: [.font: NSFont.systemFont(ofSize: 14.5, weight: .semibold)]))
            }
            if past {
                s.append(NSAttributedString(string: "  —  Searched before", attributes: [.font: NSFont.systemFont(ofSize: 14.5), .detail: true]))
            }
            return Spec(id: "s:" + suggestion.lowercased(), icon: past ? .clock : .search, text: s, shortcut: nil,
                        action: .search(suggestion), label: past ? "Search again for \(suggestion)" : "Search for \(suggestion)")
        }

        /// A page: its title (the typed words in bold) and its address in gray, with the site's icon.
        static func page(id: String, url: URL, title: String, address: String, detail: String?, typed: String,
                         action: OmniboxView.Action) -> Spec {
            let name = title.isEmpty ? address : title
            let s = NSMutableAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 14.5)])
            let lower = name.lowercased() as NSString
            for word in typed.lowercased().split(whereSeparator: \.isWhitespace) {
                var range = lower.range(of: String(word))
                // Prefer a match at the start of a word.
                var search = NSRange(location: 0, length: lower.length)
                while range.location != NSNotFound {
                    if range.location == 0 || !CharacterSet.alphanumerics.contains(UnicodeScalar(lower.character(at: range.location - 1)) ?? " ") { break }
                    search = NSRange(location: range.location + 1, length: lower.length - range.location - 1)
                    range = lower.range(of: String(word), range: search)
                }
                if range.location != NSNotFound {
                    s.addAttribute(.font, value: NSFont.systemFont(ofSize: 14.5, weight: .semibold), range: range)
                }
            }
            let trailing = [title.isEmpty ? nil : address, detail].compactMap { $0 }.joined(separator: "  ·  ")
            if !trailing.isEmpty {
                s.append(NSAttributedString(string: "  —  " + trailing, attributes: [.font: NSFont.systemFont(ofSize: 14.5), .detail: true]))
            }
            let image = url.host.flatMap { Tab.cachedFavicon(for: $0) }
            var spec = Spec(id: id, icon: detail == nil ? .globe : .tab, text: s, shortcut: nil, action: action,
                            label: [name, detail ?? address].joined(separator: ", "))
            spec.image = image
            return spec
        }
    }

    /// The address bar's smaller rows: 13pt text in 30pt rows.
    let compact: Bool
    private var currentImage: NSImage?

    init(identity: String, compact: Bool = false) {
        self.identity = identity
        self.compact = compact
        action = .search("")
        super.init(frame: .zero)
        setUp()
    }

    func apply(_ spec: Spec) {
        action = spec.action
        let iconSize: CGFloat = compact ? 15 : 16
        if let image = spec.image {
            if currentImage !== image {
                let copy = image.copy() as! NSImage
                copy.size = NSSize(width: iconSize, height: iconSize)
                icon.image = copy
                currentImage = image
                currentIcon = nil
            }
        } else if icon.image == nil || currentIcon != spec.icon || currentImage != nil {
            icon.image = spec.icon.image(size: iconSize)
            currentIcon = spec.icon
            currentImage = nil
        }
        title = compact ? Self.resized(spec.text, to: 13) : spec.text
        shortcutLabel.stringValue = spec.shortcut ?? ""
        setAccessibilityLabel(spec.label)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private static func resized(_ text: NSAttributedString, to size: CGFloat) -> NSAttributedString {
        let t = NSMutableAttributedString(attributedString: text)
        t.enumerateAttribute(.font, in: NSRange(location: 0, length: t.length)) { value, range, _ in
            guard let font = value as? NSFont else { return }
            t.addAttribute(.font, value: NSFontManager.shared.convert(font, toSize: size), range: range)
        }
        return t
    }

    /// The address bar's list lives in a panel that never becomes key: the first click must count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func setUp() {
        label.lineBreakMode = .byTruncatingTail
        label.usesSingleLineMode = true
        label.maximumNumberOfLines = 1
        label.cell?.wraps = false
        shortcutLabel.font = .systemFont(ofSize: compact ? 11 : 12)
        for v in [icon, label, shortcutLabel] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: compact ? 30 : 36),
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: compact ? 10 : 14),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: compact ? 15 : 16),
            icon.heightAnchor.constraint(equalToConstant: compact ? 15 : 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: compact ? 10 : 12),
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
        let truncating = NSMutableParagraphStyle()
        truncating.lineBreakMode = .byTruncatingTail
        t.addAttribute(.paragraphStyle, value: truncating, range: NSRange(location: 0, length: t.length))
        label.attributedStringValue = t
        icon.contentTintColor = main
        icon.alphaValue = currentImage != nil && !isSelected ? 0.85 : 1
        shortcutLabel.textColor = isSelected ? .secondaryLabelColor : .clear
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    override func draw(_ dirtyRect: NSRect) {
        guard highlight > 0 else { return }
        NSColor.labelColor.withAlphaComponent(0.07 * highlight).setFill()
        let r: CGFloat = compact ? 7 : 10
        NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r).fill()
    }

    override func mouseEntered(with event: NSEvent) { onHover?() }
    override func mouseUp(with event: NSEvent) { onClick?() }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

private extension NSAttributedString.Key {
    static let detail = NSAttributedString.Key("PeekSuggestionDetail")
}
