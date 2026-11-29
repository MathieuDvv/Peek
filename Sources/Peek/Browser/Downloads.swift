import AppKit
import WebKit

extension Notification.Name {
    static let downloadsDidChange = Notification.Name("PeekDownloadsDidChange")
}

/// Tracks this session's downloads so the toolbar's downloads button can show their progress.
final class Downloads: NSObject, WKDownloadDelegate {
    static let shared = Downloads()

    final class Item {
        enum State { case running, finished, failed }
        let download: WKDownload
        var name: String
        var destination: URL?
        var state: State = .running
        var fraction: Double = 0
        var totalBytes: Int64 = 0
        var observer: NSKeyValueObservation?
        init(download: WKDownload, name: String) { self.download = download; self.name = name }
    }

    private(set) var items: [Item] = []
    var hasRunning: Bool { items.contains { $0.state == .running } }
    /// Overall progress of running downloads, 0…1.
    var overallFraction: Double {
        let running = items.filter { $0.state == .running }
        guard !running.isEmpty else { return 1 }
        return running.map(\.fraction).reduce(0, +) / Double(running.count)
    }

    private func item(for download: WKDownload) -> Item? { items.first { $0.download === download } }

    private func changed() { NotificationCenter.default.post(name: .downloadsDidChange, object: nil) }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let name = suggestedFilename as NSString
        var dest = dir.appendingPathComponent(suggestedFilename)
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            let ext = name.pathExtension, stem = name.deletingPathExtension
            dest = dir.appendingPathComponent(ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)")
            n += 1
        }
        let entry = Item(download: download, name: dest.lastPathComponent)
        entry.destination = dest
        entry.totalBytes = response.expectedContentLength
        entry.observer = download.progress.observe(\.fractionCompleted) { [weak self, weak entry] progress, _ in
            let value = progress.fractionCompleted
            Task { @MainActor in
                entry?.fraction = value
                self?.changed()
            }
        }
        items.insert(entry, at: 0)
        changed()
        return dest
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let entry = item(for: download) else { return }
        entry.state = .finished
        entry.fraction = 1
        entry.observer = nil
        changed()
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        guard let entry = item(for: download) else { return }
        entry.state = .failed
        entry.observer = nil
        changed()
    }

    func cancel(_ entry: Item) { entry.download.cancel { _ in } }
    func clearFinished() { items.removeAll { $0.state != .running }; changed() }
}

/// The downloads button: a down arrow with a progress ring while something is downloading.
final class DownloadsButton: NSView {
    private let button = HoverButton()
    private let ring = CAShapeLayer()
    private var popover: NSPopover?
    var tint: NSColor = .labelColor { didSet { update() } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        button.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "Downloads")?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
        button.toolTip = "Downloads"
        button.target = self
        button.action = #selector(toggle)
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        ring.fillColor = nil
        ring.lineWidth = 2
        ring.lineCap = .round
        ring.strokeEnd = 0
        layer?.addSublayer(ring)
        NSLayoutConstraint.activate([
            button.topAnchor.constraint(equalTo: topAnchor), button.bottomAnchor.constraint(equalTo: bottomAnchor),
            button.leadingAnchor.constraint(equalTo: leadingAnchor), button.trailingAnchor.constraint(equalTo: trailingAnchor),
            widthAnchor.constraint(equalToConstant: 28), heightAnchor.constraint(equalToConstant: 28),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: .downloadsDidChange, object: nil)
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    var hoverColor: NSColor {
        get { button.hoverColor }
        set { button.hoverColor = newValue }
    }

    override func layout() {
        super.layout()
        let r = bounds.insetBy(dx: 5, dy: 5)
        // Start at 12 o'clock and go clockwise.
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: r.midX, y: r.midY), radius: r.width / 2,
                    startAngle: .pi / 2, endAngle: .pi / 2 - 2 * .pi, clockwise: true)
        ring.path = path
        ring.frame = bounds
    }

    @objc private func update() {
        let d = Downloads.shared
        isHidden = d.items.isEmpty
        button.contentTintColor = tint.withAlphaComponent(0.7)
        if d.hasRunning {
            button.image = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: "Downloads")?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
            ring.isHidden = false
            effectiveAppearance.performAsCurrentDrawingAppearance {
                ring.strokeColor = NSColor.controlAccentColor.cgColor
            }
            ring.strokeEnd = max(0.03, d.overallFraction)
        } else {
            button.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "Downloads")?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .regular))
            ring.isHidden = true
        }
        (popover?.contentViewController as? DownloadsListController)?.reload()
    }

    @objc private func toggle() {
        if let popover, popover.isShown { popover.close(); return }
        let p = NSPopover()
        p.behavior = .transient
        p.contentViewController = DownloadsListController()
        p.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        popover = p
    }
}

/// The list in the downloads popover.
final class DownloadsListController: NSViewController {
    private let stack = NSStackView()

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 60))
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor), stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor), stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            root.widthAnchor.constraint(equalToConstant: 340),
        ])
        view = root
        reload()
    }

    func reload() {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let header = NSTextField(labelWithString: "Downloads")
        header.font = .systemFont(ofSize: 13, weight: .semibold)
        let clear = HoverButton()
        clear.imagePosition = .noImage
        clear.attributedTitle = NSAttributedString(string: "Clear", attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        clear.horizontalPadding = 6
        clear.target = self
        clear.action = #selector(clearFinished)
        let head = NSStackView(views: [header, NSView(), clear])
        head.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 4, right: 0)
        add(head)
        for item in Downloads.shared.items.prefix(12) { add(DownloadRow(item: item)) }
        if Downloads.shared.items.isEmpty {
            let none = NSTextField(labelWithString: "No downloads yet")
            none.textColor = .secondaryLabelColor
            add(none)
        }
    }

    private func add(_ v: NSView) {
        stack.addArrangedSubview(v)
        v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true
    }

    @objc private func clearFinished() { Downloads.shared.clearFinished() }
}

/// One download: file icon, name, progress or size, and a button to show it in Finder (or cancel).
final class DownloadRow: NSView {
    private let item: Downloads.Item
    private var hovering = false { didSet { needsDisplay = true } }

    init(item: Downloads.Item) {
        self.item = item
        super.init(frame: .zero)
        let icon = NSImageView()
        if let dest = item.destination, item.state == .finished {
            icon.image = NSWorkspace.shared.icon(forFile: dest.path)
        } else {
            icon.image = NSWorkspace.shared.icon(for: .data)
        }
        let name = NSTextField(labelWithString: item.name)
        name.font = .systemFont(ofSize: 12.5, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let detail = NSTextField(labelWithString: detailText)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = item.state == .failed ? .systemRed : .secondaryLabelColor
        let bar = NSProgressIndicator()
        bar.isIndeterminate = false
        bar.controlSize = .small
        bar.style = .bar
        bar.doubleValue = item.fraction * 100
        bar.isHidden = item.state != .running
        let text = NSStackView(views: [name, bar, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        let action = HoverButton()
        action.image = NSImage(systemSymbolName: item.state == .running ? "xmark.circle" : "magnifyingglass",
                               accessibilityDescription: item.state == .running ? "Cancel" : "Show in Finder")?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        action.contentTintColor = .secondaryLabelColor
        action.toolTip = item.state == .running ? "Cancel" : "Show in Finder"
        action.target = self
        action.action = #selector(secondary)
        let row = NSStackView(views: [icon, text, action])
        row.spacing = 10
        row.edgeInsets = NSEdgeInsets(top: 6, left: 6, bottom: 6, right: 4)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: topAnchor), row.bottomAnchor.constraint(equalTo: bottomAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor), row.trailingAnchor.constraint(equalTo: trailingAnchor),
            icon.widthAnchor.constraint(equalToConstant: 32), icon.heightAnchor.constraint(equalToConstant: 32),
            bar.widthAnchor.constraint(equalTo: text.widthAnchor),
            action.widthAnchor.constraint(equalToConstant: 26), action.heightAnchor.constraint(equalToConstant: 26),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    private var detailText: String {
        switch item.state {
        case .running:
            let pct = Int(item.fraction * 100)
            if item.totalBytes > 0 {
                let f = ByteCountFormatter()
                return "\(pct)% of \(f.string(fromByteCount: item.totalBytes))"
            }
            return "\(pct)%"
        case .finished:
            if let dest = item.destination,
               let size = (try? FileManager.default.attributesOfItem(atPath: dest.path))?[.size] as? Int64 {
                return ByteCountFormatter().string(fromByteCount: size)
            }
            return "Done"
        case .failed:
            return "Failed"
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    /// Clicking a finished download opens it.
    override func mouseUp(with event: NSEvent) {
        guard item.state == .finished, let dest = item.destination else { return }
        NSWorkspace.shared.open(dest)
    }

    @objc private func secondary() {
        if item.state == .running { Downloads.shared.cancel(item); return }
        if let dest = item.destination { NSWorkspace.shared.activateFileViewerSelecting([dest]) }
    }
}
