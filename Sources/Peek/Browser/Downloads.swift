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

    /// Cancels a download. WebKit doesn't always report cancellation as a failure, so mark it here.
    func cancel(_ entry: Item) {
        entry.download.cancel { _ in }
        entry.state = .failed
        entry.observer = nil
        changed()
    }
    func clearFinished() { items.removeAll { $0.state != .running }; changed() }
}

/// The downloads button, always beside the new tab button and the same size. While something downloads,
/// a thin horizontal bar under the icon fills with the overall progress.
final class DownloadsButton: NSView {
    private let button = HoverButton()
    private let track = CALayer()
    private let fill = CALayer()
    private var popover: NSPopover?
    var tint: NSColor = .labelColor { didSet { update() } }
    private static let barHeight: CGFloat = 2

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        button.image = HugeIcon.download.image(size: 17, label: "Downloads")
        button.toolTip = "Downloads"
        button.setAccessibilityLabel("Downloads")
        button.target = self
        button.action = #selector(toggle)
        button.autoresizingMask = [.width, .height]
        button.frame = bounds
        addSubview(button)
        for l in [track, fill] {
            l.cornerRadius = Self.barHeight / 2
            l.actions = ["position": NSNull(), "bounds": NSNull()]
            l.isHidden = true
        }
        // The bar sits in its own layer above the button so it is never covered by the hover fill.
        layer?.addSublayer(track)
        layer?.addSublayer(fill)
        NotificationCenter.default.addObserver(self, selector: #selector(update), name: .downloadsDidChange, object: nil)
        update()
    }

    required init?(coder: NSCoder) { fatalError() }

    var hoverColor: NSColor? {
        get { button.hoverColor }
        set { button.hoverColor = newValue }
    }

    private var trackFrame: NSRect {
        // The full width of the button, along its bottom edge.
        NSRect(x: 2, y: 1, width: bounds.width - 4, height: Self.barHeight)
    }

    override func layout() {
        super.layout()
        button.frame = bounds
        track.frame = trackFrame
        setFill(Downloads.shared.overallFraction, animated: false)
    }

    private func setFill(_ fraction: Double, animated: Bool) {
        var r = trackFrame
        r.size.width = max(Self.barHeight, r.width * CGFloat(min(1, max(0, fraction))))
        let from = fill.presentation()?.bounds ?? fill.bounds
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.frame = r
        CATransaction.commit()
        if animated, BrowserMotion.enabled(for: self), from.width != r.width {
            BrowserMotion.animate(fill, keyPath: "bounds", from: NSValue(rect: from), to: NSValue(rect: fill.bounds), duration: 0.25)
            BrowserMotion.animate(fill, keyPath: "position",
                                  from: NSValue(point: NSPoint(x: r.minX + from.width / 2, y: r.midY)),
                                  to: NSValue(point: fill.position), duration: 0.25)
        }
    }

    @objc private func update() {
        let d = Downloads.shared
        button.contentTintColor = tint
        effectiveAppearance.performAsCurrentDrawingAppearance {
            track.backgroundColor = tint.withAlphaComponent(0.2).cgColor
            fill.backgroundColor = NSColor.controlAccentColor.cgColor
        }
        let running = d.hasRunning
        if running && track.isHidden { BrowserMotion.animate(track, keyPath: "opacity", from: 0, to: 1, duration: 0.2) }
        track.isHidden = !running
        fill.isHidden = !running
        if running {
            setFill(d.overallFraction, animated: true)
            button.setAccessibilityValue("\(Int(d.overallFraction * 100)) percent")
        } else {
            button.setAccessibilityValue(nil)
        }
        (popover?.contentViewController as? DownloadsListController)?.reload()
    }

    @objc private func toggle() {
        if let popover, popover.isShown { popover.close(); return }
        let p = NSPopover()
        p.behavior = .transient
        p.animates = true
        p.contentViewController = DownloadsListController()
        p.show(relativeTo: bounds, of: self, preferredEdge: .minY)
        popover = p
    }
}

/// The list in the downloads popover. Rows are built once per download and then updated in place, so
/// progress ticks never rebuild the list (which made it flicker and swallowed clicks on its buttons).
final class DownloadsListController: NSViewController {
    private let stack = NSStackView()
    private let clear = HoverButton()
    private let empty = NSTextField(labelWithString: "No downloads yet")
    private var rows: [ObjectIdentifier: DownloadRow] = [:]
    private var shown: [ObjectIdentifier] = []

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
        let header = NSTextField(labelWithString: "Downloads")
        header.font = .systemFont(ofSize: 13, weight: .semibold)
        clear.imagePosition = .noImage
        clear.attributedTitle = NSAttributedString(string: "Clear", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.secondaryLabelColor,
        ])
        clear.horizontalPadding = 8
        clear.cornerRadius = 6
        clear.toolTip = "Remove finished downloads from the list"
        clear.target = self
        clear.action = #selector(clearFinished)
        clear.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let head = NSStackView(views: [header, NSView(), clear])
        head.edgeInsets = NSEdgeInsets(top: 0, left: 6, bottom: 4, right: 0)
        add(head)
        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        add(empty)
        view = root
        reload()
    }

    func reload() {
        let items = Array(Downloads.shared.items.prefix(12))
        let ids = items.map(ObjectIdentifier.init)
        if ids != shown {
            for (id, row) in rows where !ids.contains(id) { row.removeFromSuperview(); rows[id] = nil }
            for (i, item) in items.enumerated() {
                let id = ObjectIdentifier(item)
                let row = rows[id] ?? DownloadRow(item: item)
                rows[id] = row
                if row.superview !== stack {
                    stack.insertArrangedSubview(row, at: i + 1)
                    row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -20).isActive = true
                } else if stack.arrangedSubviews.firstIndex(of: row) != i + 1 {
                    stack.removeArrangedSubview(row)
                    stack.insertArrangedSubview(row, at: i + 1)
                }
            }
            shown = ids
        }
        rows.values.forEach { $0.refresh() }
        empty.isHidden = !items.isEmpty
        clear.isEnabled = Downloads.shared.items.contains { $0.state != .running }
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
    private let icon = NSImageView()
    private let detail = NSTextField(labelWithString: "")
    private let bar = NSProgressIndicator()
    private let action = HoverButton()
    private var state: Downloads.Item.State?
    private var hovering = false { didSet { needsDisplay = true } }

    init(item: Downloads.Item) {
        self.item = item
        super.init(frame: .zero)
        let name = NSTextField(labelWithString: item.name)
        name.font = .systemFont(ofSize: 12.5, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.font = .systemFont(ofSize: 11)
        bar.isIndeterminate = false
        bar.controlSize = .small
        bar.style = .bar
        let text = NSStackView(views: [name, bar, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        action.contentTintColor = .secondaryLabelColor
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
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Updates progress every time; swaps icon and button only when the state changes.
    func refresh() {
        bar.doubleValue = item.fraction * 100
        detail.stringValue = detailText
        detail.textColor = item.state == .failed ? .systemRed : .secondaryLabelColor
        guard state != item.state else { return }
        state = item.state
        bar.isHidden = item.state != .running
        if let dest = item.destination, item.state == .finished {
            icon.image = NSWorkspace.shared.icon(forFile: dest.path)
        } else {
            icon.image = NSWorkspace.shared.icon(for: .data)
        }
        let running = item.state == .running
        let title = running ? "Cancel" : "Show in Finder"
        action.image = (running ? HugeIcon.cancelCircle : .folder).image(size: 16, label: title)
        action.toolTip = title
        action.setAccessibilityLabel(title)
        action.isHidden = item.state == .failed
    }

    private var detailText: String {
        switch item.state {
        case .running:
            let pct = Int(item.fraction * 100)
            if item.totalBytes > 0 {
                return "\(pct)% of \(ByteCountFormatter().string(fromByteCount: item.totalBytes))"
            }
            return "\(pct)%"
        case .finished:
            if let dest = item.destination,
               let size = (try? FileManager.default.attributesOfItem(atPath: dest.path))?[.size] as? Int64 {
                return ByteCountFormatter().string(fromByteCount: size)
            }
            return "Done"
        case .failed:
            return "Failed or cancelled"
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard hovering else { return }
        NSColor.labelColor.withAlphaComponent(0.06).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "\(item.name), \(detailText)" }
    override func accessibilityPerformPress() -> Bool { open(); return item.state == .finished }

    /// Clicking a finished download opens it.
    override func mouseUp(with event: NSEvent) { open() }

    private func open() {
        guard item.state == .finished, let dest = item.destination else { return }
        NSWorkspace.shared.open(dest)
    }

    @objc private func secondary() {
        if item.state == .running { Downloads.shared.cancel(item); return }
        if let dest = item.destination { NSWorkspace.shared.activateFileViewerSelecting([dest]) }
    }
}
