import AppKit
import WebKit

/// Lists persistent WebKit data by site and removes only the selected records.
final class WebsiteDataWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let store: WKWebsiteDataStore
    private let table = NSTableView()
    private let status = NSTextField(labelWithString: "")
    private let remove = NSButton(title: "Remove Selected…", target: nil, action: nil)
    private var records: [WKWebsiteDataRecord] = []
    private var busy = false

    init(store: WKWebsiteDataStore = .default()) {
        self.store = store
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Website Data"
        let content = window.contentView!
        let message = NSTextField(wrappingLabelWithString: "Sites can store cookies and other data in Peek. Removing data may sign you out.")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("site"))
        column.title = "Website"
        table.addTableColumn(column)
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        status.textColor = .secondaryLabelColor
        remove.target = self
        remove.action = #selector(confirmRemoval)
        remove.bezelStyle = .push
        let done = NSButton(title: "Done", target: self, action: #selector(closeSheet))
        done.bezelStyle = .push
        done.keyEquivalent = "\r"
        let controls = NSStackView(views: [remove, NSView(), done])
        controls.spacing = 8
        let stack = NSStackView(views: [message, scroll, status, controls])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 18),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -18),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 200),
            message.widthAnchor.constraint(equalTo: stack.widthAnchor),
            scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
            controls.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func present(in parent: NSWindow, onClose: @escaping @MainActor () -> Void) {
        guard let window else { return }
        parent.beginSheet(window) { _ in Task { @MainActor in onClose() } }
        Task { await refresh() }
    }

    private func refresh() async {
        busy = true
        status.stringValue = "Loading website data…"
        updateSelection()
        records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
            .sorted { $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending }
        busy = false
        table.reloadData()
        status.stringValue = records.isEmpty ? "No stored website data" : "\(records.count) \(records.count == 1 ? "site" : "sites")"
        updateSelection()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { records.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let name = records[row].displayName
        let label = NSTextField(labelWithString: name)
        label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = name
        return label
    }

    func tableViewSelectionDidChange(_ notification: Notification) { updateSelection() }

    private func updateSelection() { remove.isEnabled = !busy && !table.selectedRowIndexes.isEmpty }

    @objc private func closeSheet() {
        guard let window else { return }
        window.sheetParent?.endSheet(window)
    }

    @objc private func confirmRemoval() {
        guard !busy, let window else { return }
        let selected = table.selectedRowIndexes.compactMap { records.indices.contains($0) ? records[$0] : nil }
        guard !selected.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = selected.count == 1
            ? "Remove data for \(selected[0].displayName)?" : "Remove data for \(selected.count) sites?"
        alert.informativeText = "Cookies and other stored website data for the selected sites will be deleted."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.beginSheetModal(for: window) { [weak self] response in
            Task { @MainActor in
                guard let self, response == .alertSecondButtonReturn else { return }
                self.busy = true
                self.updateSelection()
                await self.store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: selected)
                await self.refresh()
            }
        }
    }
}
