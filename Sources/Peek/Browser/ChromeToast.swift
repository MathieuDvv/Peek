import AppKit

/// A small pill at the top of the page that says what just happened when there's no chrome to show it:
/// the tab switched to with the tab strip hidden, or how to bring hidden bars back.
final class ChromeToast: NSVisualEffectView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var hideWork: DispatchWorkItem?

    init() {
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 15
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        alphaValue = 0
        isHidden = true
        label.font = .systemFont(ofSize: 12, weight: .medium)
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        icon.imageScaling = .scaleProportionallyUpOrDown
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 7
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 13)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            heightAnchor.constraint(equalToConstant: 30),
            widthAnchor.constraint(lessThanOrEqualToConstant: 420),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
        ])
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ text: String, image: NSImage?) {
        label.stringValue = text
        icon.image = image
        icon.isHidden = image == nil
        NSAccessibility.post(element: self, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        hideWork?.cancel()
        isHidden = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = BrowserMotion.enabled(for: self) ? 0.12 : 0
            animator().alphaValue = 1
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = BrowserMotion.enabled(for: self) ? 0.25 : 0
                self.animator().alphaValue = 0
            } completionHandler: { [weak self] in
                Task { @MainActor in if self?.alphaValue == 0 { self?.isHidden = true } }
            }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: work)
    }
}
