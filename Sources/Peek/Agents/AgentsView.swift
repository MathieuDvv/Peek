import AppKit

/// The agents popover: each coding agent running on this Mac, what it's doing now and its last few steps.
/// Updates live while open. Clicking a session shows its project folder in Finder.
final class AgentsViewController: NSViewController {
    private let list = NSStackView()
    private let empty = NSTextField(labelWithString: "No agents running")
    private let footer = NSTextField(labelWithString: "")
    private var ticker: Timer?

    override func loadView() {
        let root = NSView()
        let title = NSTextField(labelWithString: "Agents")
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        let subtitle = NSTextField(labelWithString: "Running on this Mac")
        subtitle.font = .systemFont(ofSize: 11)
        subtitle.textColor = .secondaryLabelColor
        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 2
        empty.font = .systemFont(ofSize: 12)
        empty.textColor = .secondaryLabelColor
        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .tertiaryLabelColor
        footer.lineBreakMode = .byTruncatingTail

        let stack = NSStackView(views: [title, subtitle, list, footer])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.setCustomSpacing(10, after: subtitle)
        stack.setCustomSpacing(10, after: list)
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 12, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: 360),
            list.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28),
        ])
        view = root
        reload()
        NotificationCenter.default.addObserver(self, selector: #selector(reload), name: .agentsDidChange, object: nil)
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        AgentMonitor.shared.scan()
        // "2 min ago" keeps counting while the popover is open.
        ticker = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        ticker?.invalidate()
        ticker = nil
    }

    @objc private func reload() {
        let sessions = AgentMonitor.shared.sessions
        list.arrangedSubviews.forEach { $0.removeFromSuperview() }
        if sessions.isEmpty { list.addArrangedSubview(empty) }
        for session in sessions {
            let row = AgentRow(session: session)
            list.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: list.widthAnchor).isActive = true
        }
        let clients = PeekMCP.shared.clientNames
        footer.stringValue = !Prefs.mcpEnabled ? "Peek MCP is off · turn it on in Settings › AI to share tabs"
            : clients.isEmpty ? "Peek MCP is on · no agent connected yet"
            : "Using your tabs: " + clients.joined(separator: ", ")
        preferredContentSize = view.fittingSize
    }
}

private final class AgentRow: NSView {
    private let session: AgentSession
    private var hovering = false { didSet { updateBackground() } }

    init(session: AgentSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.layer?.backgroundColor = Self.color(for: session.status).cgColor
        let title = NSTextField(labelWithString: session.title)
        title.font = .systemFont(ofSize: 12.5, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let folder = URL(fileURLWithPath: session.folder).lastPathComponent
        let when = Self.relative.localizedString(for: session.updated, relativeTo: Date())
        let state = switch session.status {
        case .working: "Working"
        case .waiting: "Waiting for you"
        case .idle: "Idle"
        }
        let meta = NSTextField(labelWithString: "\(session.kind.rawValue) · \(folder) · \(state) · \(when)")
        meta.font = .systemFont(ofSize: 11)
        meta.textColor = .secondaryLabelColor
        meta.lineBreakMode = .byTruncatingTail
        meta.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let text = NSStackView(views: [title, meta])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1
        for (i, step) in session.steps.prefix(3).enumerated() {
            let line = NSTextField(labelWithString: step)
            line.font = .systemFont(ofSize: 11.5)
            line.textColor = i == 0 ? .labelColor : .tertiaryLabelColor
            line.lineBreakMode = .byTruncatingTail
            line.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            text.addArrangedSubview(line)
            if i == 0 { text.setCustomSpacing(3, after: meta) }
        }

        for v in [dot, text] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; addSubview(v) }
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            dot.centerYAnchor.constraint(equalTo: title.centerYAnchor),
            text.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 9),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            text.topAnchor.constraint(equalTo: topAnchor, constant: 7),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
        ])
        if session.status == .working, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.35
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            dot.layer?.add(pulse, forKey: "pulse")
        }
        toolTip = "Show \(folder) in Finder"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("\(session.title), \(session.kind.rawValue), \(state). \(session.activity)")
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .short
        return f
    }()

    static func color(for status: AgentSession.Status) -> NSColor {
        switch status {
        case .working: .systemGreen
        case .waiting: .systemOrange
        case .idle: .tertiaryLabelColor
        }
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidChangeEffectiveAppearance() { updateBackground() }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = hovering ? NSColor.labelColor.withAlphaComponent(0.06).cgColor : NSColor.clear.cgColor
        }
    }

    override func mouseUp(with event: NSEvent) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.folder)])
    }

    override func accessibilityPerformPress() -> Bool {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.folder)])
        return true
    }
}
