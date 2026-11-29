import AppKit
import WebKit

/// Find in page: a small floating bar at the top right of the page with a search field, the number of
/// matches, previous/next and Done. ⌘F opens it, ⌘G / ⇧⌘G or Return / ⇧Return move between matches,
/// Escape closes it.
final class FindBar: NSView, NSSearchFieldDelegate {
    let field = NSSearchField()
    private let count = NSTextField(labelWithString: "")
    private let previous = HoverButton()
    private let next = HoverButton()
    private let done = HoverButton()
    private weak var webView: WKWebView?
    var onClose: (() -> Void)?
    private var countTask: Task<Void, Never>?
    private var searchID = 0

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        shadow = {
            let s = NSShadow()
            s.shadowColor = NSColor.black.withAlphaComponent(0.18)
            s.shadowBlurRadius = 10
            s.shadowOffset = NSSize(width: 0, height: -3)
            return s
        }()
        field.placeholderString = "Find on Page"
        field.delegate = self
        field.sendsSearchStringImmediately = true
        field.focusRingType = .none
        field.setAccessibilityLabel("Find on page")
        count.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        count.textColor = .secondaryLabelColor
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        for (button, icon, tip, action) in [(previous, HugeIcon.chevronUp, "Previous (⇧⌘G)", #selector(findPrevious)),
                                            (next, .chevronDown, "Next (⌘G)", #selector(findNext)),
                                            (done, .close, "Done (Esc)", #selector(close))] {
            button.image = icon.image(size: 14, stroke: 1.8, label: tip)
            button.toolTip = tip
            button.contentTintColor = .secondaryLabelColor
            button.target = self
            button.action = action
            button.cornerRadius = 6
            button.translatesAutoresizingMaskIntoConstraints = false
            button.widthAnchor.constraint(equalToConstant: 24).isActive = true
            button.heightAnchor.constraint(equalToConstant: 24).isActive = true
        }
        let stack = NSStackView(views: [field, count, previous, next, done])
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            field.widthAnchor.constraint(equalToConstant: 200),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Chrome.card.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    func attach(to webView: WKWebView) { self.webView = webView }

    func focus() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    // MARK: Searching

    func controlTextDidChange(_ obj: Notification) { search(backwards: false, fromStart: true) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            search(backwards: NSApp.currentEvent?.modifierFlags.contains(.shift) == true, fromStart: false); return true
        case #selector(NSResponder.cancelOperation(_:)):
            close(); return true
        default:
            return false
        }
    }

    @objc func findNext() { search(backwards: false, fromStart: false) }
    @objc func findPrevious() { search(backwards: true, fromStart: false) }

    @objc func close() {
        searchID += 1
        countTask?.cancel()
        // Clear the highlight by searching for nothing.
        webView?.evaluateJavaScript("getSelection().removeAllRanges()", completionHandler: nil)
        onClose?()
    }

    private func search(backwards: Bool, fromStart: Bool) {
        guard let webView else { return }
        searchID += 1
        let id = searchID
        countTask?.cancel()
        let q = field.stringValue
        if fromStart { webView.evaluateJavaScript("getSelection().removeAllRanges()", completionHandler: nil) }
        guard !q.isEmpty else { count.stringValue = ""; return }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true
        webView.find(q, configuration: config) { [weak self] result in
            guard let self, self.searchID == id else { return }
            if !result.matchFound { self.count.stringValue = "Not found"; return }
            self.updateCount(q)
        }
    }

    private func updateCount(_ q: String) {
        countTask?.cancel()
        countTask = Task { [weak self] in
            guard let webView = self?.webView,
                  let n = try? await webView.evaluateJavaScript(PageScripts.findCount(q), contentWorld: .defaultClient) as? Int,
                  !Task.isCancelled, self?.field.stringValue == q else { return }
            self?.count.stringValue = n == 1 ? "1 match" : "\(n) matches"
        }
    }
}
