import AppKit

/// The banner over a page that keeps crashing or has stopped responding, with a way out: Reload (and,
/// for a frozen page, Wait).
final class PageTroubleBanner: NSVisualEffectView {
    var onReload: (() -> Void)?
    var onWait: (() -> Void)?
    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let wait = NSButton(title: "Wait", target: nil, action: nil)
    private let reload = NSButton(title: "Reload", target: nil, action: nil)

    init() {
        super.init(frame: .zero)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5

        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 15, weight: .semibold)
        icon.contentTintColor = .systemOrange
        title.font = .systemFont(ofSize: 13, weight: .semibold)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        for label in [title, detail] { label.lineBreakMode = .byTruncatingTail }
        let text = NSStackView(views: [title, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 1

        for button in [wait, reload] {
            button.bezelStyle = .push
            button.controlSize = .regular
            button.target = self
        }
        wait.action = #selector(waitPressed)
        reload.action = #selector(reloadPressed)
        reload.toolTip = "Reload (⌘R)"

        let row = NSStackView(views: [icon, text, NSView(), wait, reload])
        row.spacing = 10
        row.setCustomSpacing(6, after: wait)
        row.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            widthAnchor.constraint(greaterThanOrEqualToConstant: 360),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ trouble: Tab.Trouble, host: String?) {
        let site = host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 } ?? "This page"
        switch trouble {
        case .crashed:
            title.stringValue = "\(site) keeps crashing"
            detail.stringValue = "Peek stopped reloading it automatically."
            wait.isHidden = true
        case .unresponsive:
            title.stringValue = "\(site) isn’t responding"
            detail.stringValue = "Wait for it, or reload to start the page over."
            wait.isHidden = false
        }
        setAccessibilityLabel("\(title.stringValue). \(detail.stringValue)")
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: title.stringValue, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    @objc private func waitPressed() { onWait?() }
    @objc private func reloadPressed() { onReload?() }
}
