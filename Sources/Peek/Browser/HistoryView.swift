import AppKit

/// The History page, shown in a tab: a search field, then visited pages grouped by day, newest first.
/// Click a page to open it here (⌘-click for a new tab); Delete removes the selected pages.
final class HistoryView: NSView, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    /// Width of the readable column the page is laid out in, like Settings.
    static let column: CGFloat = 680

    weak var tab: Tab?

    private enum Row {
        case day(String)
        case page(History.Entry)
    }

    private let search = NSSearchField()
    private let clearButton = NSButton(title: "Clear History…", target: nil, action: nil)
    private let scroll = NSScrollView()
    private let table = HistoryTable()
    private let empty = NSTextField(labelWithString: "")
    private var rows: [Row] = []
    private var needsReload = false

    private static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f
    }()
    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEEMMMMd")
        return f
    }()
    private static let dayWithYear: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEEMMMMdy")
        return f
    }()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        build()
        updateColors()
        reload()
        NotificationCenter.default.addObserver(self, selector: #selector(historyChanged), name: .historyDidChange, object: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = Chrome.page.cgColor }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, needsReload { reload() }
    }

    func focus() { window?.makeFirstResponder(search) }

    // MARK: Layout

    private func build() {
        let title = NSTextField(labelWithString: "History")
        title.font = .systemFont(ofSize: 26, weight: .semibold)

        search.placeholderString = "Search History"
        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)
        search.setAccessibilityLabel("Search History")

        clearButton.bezelStyle = .push
        clearButton.target = self
        clearButton.action = #selector(clearHistory)

        let header = NSStackView(views: [title, NSView(), search, clearButton])
        header.alignment = .centerY
        header.spacing = 10
        search.widthAnchor.constraint(equalToConstant: 220).isActive = true

        let column = NSTableColumn(identifier: .init("page"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.selectionHighlightStyle = .regular
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.onOpen = { [weak self] in self?.openSelected() }
        table.onDelete = { [weak self] in self?.deleteSelected() }
        table.setAccessibilityLabel("Visited pages")
        let menu = NSMenu()
        menu.delegate = self
        table.menu = menu

        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 24, right: 0)

        empty.font = .systemFont(ofSize: 13)
        empty.textColor = .secondaryLabelColor
        empty.alignment = .center

        for v in [header, scroll, empty] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: topAnchor, constant: 40),
            header.centerXAnchor.constraint(equalTo: centerXAnchor),
            header.widthAnchor.constraint(equalToConstant: Self.column - 8).withPriority(.preferred),
            header.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -56),
            scroll.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 16),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
            empty.centerXAnchor.constraint(equalTo: centerXAnchor),
            empty.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 80),
        ])
    }

    // MARK: Data

    @objc private func historyChanged() {
        if window == nil { needsReload = true } else { reload() }
    }

    @objc private func searchChanged() { reload() }
    func controlTextDidChange(_ obj: Notification) { reload() }

    private func reload() {
        needsReload = false
        let selected = Set(table.selectedRowIndexes.compactMap { entry(at: $0)?.url })
        let tokens = search.stringValue.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var out: [Row] = []
        var currentDay: Date?
        for e in History.entries {
            if !tokens.isEmpty {
                let text = (e.title + " " + e.url.absoluteString).lowercased()
                guard tokens.allSatisfy({ text.contains($0) }) else { continue }
            }
            let day = calendar.startOfDay(for: e.lastVisit)
            if day != currentDay {
                currentDay = day
                out.append(.day(Self.dayTitle(day, today: today, calendar: calendar)))
            }
            out.append(.page(e))
        }
        rows = out
        table.reloadData()
        let keep = IndexSet(rows.indices.filter { entry(at: $0).map { selected.contains($0.url) } ?? false })
        table.selectRowIndexes(keep, byExtendingSelection: false)
        empty.stringValue = tokens.isEmpty ? "Pages you visit will show up here." : "No pages match “\(search.stringValue)”."
        empty.isHidden = !rows.isEmpty
        clearButton.isEnabled = !History.entries.isEmpty
    }

    private static func dayTitle(_ day: Date, today: Date, calendar: Calendar) -> String {
        let date = (calendar.isDate(day, equalTo: today, toGranularity: .year) ? Self.day : Self.dayWithYear).string(from: day)
        if day == today { return "Today — " + date }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: today), day == yesterday { return "Yesterday — " + date }
        return date
    }

    private func entry(at row: Int) -> History.Entry? {
        guard rows.indices.contains(row), case .page(let e) = rows[row] else { return nil }
        return e
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .day = rows[row] { return row == 0 ? 30 : 46 }
        return 38
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { entry(at: row) != nil }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = tableView.makeView(withIdentifier: HistoryRowView.id, owner: nil) as? HistoryRowView ?? HistoryRowView()
        view.identifier = HistoryRowView.id
        view.isPage = entry(at: row) != nil
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .day(let title):
            let cell = tableView.makeView(withIdentifier: DayCell.id, owner: nil) as? DayCell ?? DayCell()
            cell.identifier = DayCell.id
            cell.label.stringValue = title
            return cell
        case .page(let e):
            let cell = tableView.makeView(withIdentifier: PageCell.id, owner: nil) as? PageCell ?? PageCell()
            cell.identifier = PageCell.id
            cell.show(e, time: Self.time.string(from: e.lastVisit))
            cell.onDelete = { [weak self] in self?.delete([e.url]) }
            return cell
        }
    }

    // MARK: Actions

    @objc private func rowClicked() {
        let row = table.clickedRow
        guard let e = entry(at: row) else { return }
        let mods = NSApp.currentEvent?.modifierFlags ?? []
        // Shift and ⌘ extend the selection like any list; ⌥ or a middle click opens in a new tab.
        if mods.contains(.shift) || mods.contains(.command) { return }
        open(e.url, newTab: mods.contains(.option))
    }

    private func openSelected() {
        let urls = table.selectedRowIndexes.compactMap { entry(at: $0)?.url }
        guard let first = urls.first else { return }
        if urls.count == 1 { open(first, newTab: false) } else { urls.forEach { open($0, newTab: true) } }
    }

    private func open(_ url: URL, newTab: Bool) {
        guard let tab, let controller = tab.window else { return }
        if newTab { controller.openTab(url: url, activate: false, after: tab, groupWithSource: true) } else { controller.load(url, in: tab) }
    }

    private func deleteSelected() {
        delete(Set(table.selectedRowIndexes.compactMap { entry(at: $0)?.url }))
    }

    private func delete(_ urls: Set<URL>) {
        guard !urls.isEmpty else { return }
        let first = table.selectedRowIndexes.first ?? 0
        History.remove(urls)
        // Keep the place in the list: select what moved up into the removed row's spot.
        DispatchQueue.main.async { [self] in
            reload()
            if let next = (first..<rows.count).first(where: { entry(at: $0) != nil }) ?? rows.indices.last(where: { entry(at: $0) != nil }) {
                table.selectRowIndexes([next], byExtendingSelection: false)
            }
        }
    }

    @objc private func clearHistory() {
        let a = NSAlert()
        a.messageText = "Clear History"
        a.informativeText = "Removes the pages you visited from Peek's history. Cookies and website data stay."
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 220, height: 26), pullsDown: false)
        popup.addItems(withTitles: ["The last hour", "Today", "Today and yesterday", "All history"])
        popup.selectItem(at: 0) // the least destructive choice first, like other browsers
        a.accessoryView = popup
        a.addButton(withTitle: "Clear History")
        a.addButton(withTitle: "Cancel")
        let apply = { (response: NSApplication.ModalResponse) in
            guard response == .alertFirstButtonReturn else { return }
            let today = Calendar.current.startOfDay(for: Date())
            switch popup.indexOfSelectedItem {
            case 0: History.clear(since: Date().addingTimeInterval(-3600))
            case 1: History.clear(since: today)
            case 2: History.clear(since: today.addingTimeInterval(-86_400))
            default: History.clear(since: nil)
            }
        }
        if let window { a.beginSheetModal(for: window, completionHandler: apply) } else { apply(a.runModal()) }
    }

    private final class MenuAction: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
    }

    @objc private func runMenuItem(_ sender: NSMenuItem) { (sender.representedObject as? MenuAction)?.run() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = table.clickedRow
        guard let e = entry(at: row) else { return }
        if !table.selectedRowIndexes.contains(row) { table.selectRowIndexes([row], byExtendingSelection: false) }
        let count = table.selectedRowIndexes.count
        func add(_ title: String, _ handler: @escaping () -> Void) {
            let item = NSMenuItem(title: title, action: #selector(runMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = MenuAction(handler)
            menu.addItem(item)
        }
        add("Open") { [weak self] in self?.open(e.url, newTab: false) }
        add("Open in New Tab") { [weak self] in self?.open(e.url, newTab: true) }
        add("Copy Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(e.url.absoluteString, forType: .string)
        }
        menu.addItem(.separator())
        add(count > 1 ? "Delete \(count) Pages" : "Delete") { [weak self] in self?.deleteSelected() }
        if let host = e.url.host {
            add("Delete All from \(History.displayHost(host))") { History.removeSite(host) }
        }
    }
}

/// Return opens, Delete removes.
private final class HistoryTable: NSTableView {
    var onOpen: (() -> Void)?
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onOpen?()
        case 51, 117: onDelete?()
        default: super.keyDown(with: event)
        }
    }
}

/// The centered column every row draws in.
private func columnRect(in bounds: NSRect) -> NSRect {
    let width = min(HistoryView.column, bounds.width - 32)
    return NSRect(x: (bounds.width - width) / 2, y: bounds.minY, width: width, height: bounds.height)
}

/// Rounded highlight inside the centered column, for hover and selection.
private final class HistoryRowView: NSTableRowView {
    static let id = NSUserInterfaceItemIdentifier("HistoryRow")
    var isPage = true
    private var hovered = false { didSet { if hovered != oldValue { needsDisplay = true } } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { hovered = isPage; cell?.hovered = hovered }
    override func mouseExited(with event: NSEvent) { hovered = false; cell?.hovered = false }

    private var cell: PageCell? { subviews.lazy.compactMap { $0 as? PageCell }.first }

    override func prepareForReuse() {
        super.prepareForReuse()
        hovered = false
    }

    override func drawBackground(in dirtyRect: NSRect) {
        guard hovered, !isSelected else { return }
        NSColor.labelColor.withAlphaComponent(0.05).setFill()
        NSBezierPath(roundedRect: columnRect(in: bounds), xRadius: 8, yRadius: 8).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        let color = isEmphasized ? NSColor.controlAccentColor.withAlphaComponent(0.18) : NSColor.labelColor.withAlphaComponent(0.08)
        color.setFill()
        NSBezierPath(roundedRect: columnRect(in: bounds), xRadius: 8, yRadius: 8).fill()
    }

    // Keep text colors normal on the soft selection.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}

private final class DayCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("HistoryDay")
    let label = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setAccessibilityRole(.staticText)
        addSubview(label)
        label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        label.frame.origin.x = columnRect(in: bounds).minX + 10
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        needsLayout = true
    }
}

/// Favicon, title, address and time; a delete button shows on hover.
private final class PageCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("HistoryPage")
    var onDelete: (() -> Void)?
    var hovered = false { didSet { delete.isHidden = !hovered; time.isHidden = hovered } }

    private let icon = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let address = NSTextField(labelWithString: "")
    private let time = NSTextField(labelWithString: "")
    private let delete = HoverButton()
    private let content = NSView()
    private var leading: NSLayoutConstraint!
    private var width: NSLayoutConstraint!
    private var shownHost: String?

    init() {
        super.init(frame: .zero)
        title.font = .systemFont(ofSize: 13)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        address.font = .systemFont(ofSize: 12)
        address.textColor = .secondaryLabelColor
        address.lineBreakMode = .byTruncatingTail
        address.setContentCompressionResistancePriority(.init(200), for: .horizontal)
        time.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        time.textColor = .secondaryLabelColor
        time.alignment = .right
        time.setContentCompressionResistancePriority(.required, for: .horizontal)
        delete.image = HugeIcon.close.image(size: 13, stroke: 1.8, label: "Delete from History")
        delete.toolTip = "Delete from History"
        delete.setAccessibilityLabel("Delete from History")
        delete.contentTintColor = .secondaryLabelColor
        delete.cornerRadius = 6
        delete.hoverColor = NSColor.labelColor.withAlphaComponent(0.08)
        delete.target = self
        delete.action = #selector(deleteClicked)
        delete.isHidden = true
        imageView = icon
        textField = title

        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        for v in [icon, title, address, time, delete] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        leading = content.leadingAnchor.constraint(equalTo: leadingAnchor)
        width = content.widthAnchor.constraint(equalToConstant: HistoryView.column)
        NSLayoutConstraint.activate([
            leading, width,
            content.topAnchor.constraint(equalTo: topAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            icon.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            icon.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            address.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8),
            address.firstBaselineAnchor.constraint(equalTo: title.firstBaselineAnchor),
            address.trailingAnchor.constraint(lessThanOrEqualTo: time.leadingAnchor, constant: -12),
            time.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            time.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            delete.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -6),
            delete.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            delete.widthAnchor.constraint(equalToConstant: 24),
            delete.heightAnchor.constraint(equalToConstant: 24),
            delete.leadingAnchor.constraint(greaterThanOrEqualTo: address.trailingAnchor, constant: 8),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        let rect = columnRect(in: bounds)
        leading.constant = rect.minX
        width.constant = rect.width
        super.layout()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        super.resizeSubviews(withOldSize: oldSize)
        needsLayout = true
    }

    func show(_ e: History.Entry, time: String) {
        hovered = false
        let host = e.url.host
        let addressText = Suggestions.trimmed(e.url)
        title.stringValue = e.title.isEmpty ? addressText : e.title
        address.stringValue = e.title.isEmpty ? "" : addressText
        self.time.stringValue = time
        toolTip = e.url.absoluteString
        setAccessibilityLabel("\(title.stringValue), \(addressText), \(time)")
        guard shownHost != host || icon.image == nil else { return }
        shownHost = host
        icon.image = host.flatMap { Tab.cachedFavicon(for: $0) }.map(Self.sized) ?? HugeIcon.globe.image(size: 16)
        icon.contentTintColor = .secondaryLabelColor
        guard host.flatMap({ Tab.cachedFavicon(for: $0) }) == nil else { return }
        let url = e.url
        Task { [weak self] in
            guard let image = await Tab.favicon(for: url), let self, self.shownHost == host else { return }
            self.icon.image = Self.sized(image)
        }
    }

    private static func sized(_ image: NSImage) -> NSImage {
        let copy = image.copy() as! NSImage
        copy.size = NSSize(width: 16, height: 16)
        return copy
    }

    @objc private func deleteClicked() { onDelete?() }
}
