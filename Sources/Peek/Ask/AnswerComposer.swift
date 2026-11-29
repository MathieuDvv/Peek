import AppKit

/// The follow-up composer beneath a full-page Chat conversation.
final class AnswerComposer: NSView, NSTextViewDelegate {
    private let editor = NSTextView()
    private let scroll = NSScrollView()
    private let placeholder = NSTextField(labelWithString: "Ask a follow-up…")
    private let send = HoverButton()
    private var editorHeight: NSLayoutConstraint!
    private var measuredWidth: CGFloat = 0
    var onSubmit: ((String) -> Void)?
    var onStop: (() -> Void)?
    var isResponding = false { didSet { updateControls() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 18
        layer?.borderWidth = 0.5
        editor.font = .systemFont(ofSize: 14)
        editor.isRichText = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.drawsBackground = false
        editor.textContainerInset = NSSize(width: 0, height: 3)
        editor.textContainer?.lineFragmentPadding = 0
        editor.textContainer?.widthTracksTextView = true
        editor.delegate = self
        editor.setAccessibilityLabel("Ask a follow-up")
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = editor
        placeholder.font = editor.font
        placeholder.textColor = .placeholderTextColor
        send.cornerRadius = 16
        send.target = self
        send.action = #selector(submitOrStop)
        for view in [placeholder, scroll, send] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        editorHeight = scroll.heightAnchor.constraint(equalToConstant: 24)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -12),
            scroll.trailingAnchor.constraint(equalTo: send.leadingAnchor, constant: -10),
            editorHeight,
            placeholder.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            placeholder.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 3),
            placeholder.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor),
            send.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            send.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            send.widthAnchor.constraint(equalToConstant: 32),
            send.heightAnchor.constraint(equalTo: send.widthAnchor),
        ])
        updateControls()
    }

    required init?(coder: NSCoder) { fatalError() }

    func focus() { window?.makeFirstResponder(editor) }

    override func layout() {
        super.layout()
        if abs(measuredWidth - scroll.contentSize.width) > 0.5 {
            measuredWidth = scroll.contentSize.width
            measureEditor()
        }
    }

    private func measureEditor() {
        guard let layout = editor.layoutManager, let container = editor.textContainer, measuredWidth > 0 else { return }
        layout.ensureLayout(for: container)
        let used = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
        let height = max(24, ceil(used + 2 * editor.textContainerInset.height))
        editorHeight.constant = min(128, height)
        scroll.hasVerticalScroller = height > 128
    }

    func textDidChange(_ notification: Notification) {
        measureEditor()
        updateControls()
    }

    func textView(_ textView: NSTextView, doCommandBy command: Selector) -> Bool {
        guard command == #selector(NSResponder.insertNewline(_:)),
              NSApp.currentEvent?.modifierFlags.contains(.shift) != true else { return false }
        if !isResponding { submitOrStop() }
        return true
    }

    private var prompt: String { editor.string.trimmingCharacters(in: .whitespacesAndNewlines) }

    @objc private func submitOrStop() {
        if isResponding { onStop?(); return }
        let question = prompt
        guard !question.isEmpty else { return }
        editor.string = ""
        measureEditor()
        updateControls()
        onSubmit?(question)
        focus()
    }

    private func updateControls() {
        let enabled = !prompt.isEmpty || isResponding
        placeholder.isHidden = !editor.string.isEmpty
        send.isEnabled = enabled
        let title = isResponding ? "Stop responding" : "Send"
        send.image = NSImage(systemSymbolName: isResponding ? "stop.fill" : "arrow.up", accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        send.toolTip = title
        send.setAccessibilityLabel(title)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            BrowserMotion.setBackground((dark ? NSColor(white: 0.2, alpha: 1) : .white).cgColor, of: self)
            layer?.borderColor = NSColor.separatorColor.cgColor
            send.baseColor = NSColor.labelColor.withAlphaComponent(enabled ? 0.9 : 0.07)
            send.hoverColor = NSColor.labelColor.withAlphaComponent(0.73)
            send.contentTintColor = enabled ? (dark ? .black : .white) : .tertiaryLabelColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { updateControls() }
}
