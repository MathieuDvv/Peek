import AppKit

extension Notification.Name {
    static let spacesDidChange = Notification.Name("PeekSpacesDidChange")
}

/// Named sets of tabs, such as Work and Personal. A window shows one Space: its unpinned tabs. Pinned tabs
/// are shared by all Spaces. Switching saves the open tabs into the Space being left and brings the other
/// Space's tabs back asleep, so a Space you aren't using costs no memory.
struct Space: Codable, Equatable {
    var id: UUID
    var name: String
    var tabs: [SavedTab]
    var active: Int?

    static func == (a: Space, b: Space) -> Bool { a.id == b.id }
}

enum Spaces {
    private static let key = "spaces"

    /// Always at least one Space.
    static var all: [Space] {
        get {
            if let data = UserDefaults.standard.data(forKey: key),
               let list = try? JSONDecoder().decode([Space].self, from: data), !list.isEmpty { return list }
            return [Space(id: UUID(), name: "Personal", tabs: [], active: nil)]
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults.standard.set(data, forKey: key)
            NotificationCenter.default.post(name: .spacesDidChange, object: nil)
        }
    }

    static func space(_ id: UUID?) -> Space? {
        let list = all
        return list.first { $0.id == id } ?? list.first
    }

    static func update(_ space: Space) {
        var list = all
        if let i = list.firstIndex(of: space) { list[i] = space } else { list.append(space) }
        all = list
    }
}

extension BrowserWindowController {
    /// The Space this window shows.
    var currentSpace: Space? { Spaces.space(space) }

    /// Saves this window's unpinned tabs into its Space, then shows `id`'s tabs (they load when opened).
    func switchSpace(to id: UUID) {
        guard !isPrivateWindow, let target = Spaces.space(id), target.id != currentSpace?.id else { return }
        // Remember what was open here.
        if var leaving = currentSpace {
            let unpinned = tabs.filter { !$0.isPinned }
            leaving.tabs = unpinned.compactMap { t in
                if t.isBlank { return SavedTab(url: "", title: nil, pinned: false, pinID: nil) }
                return t.url.map { SavedTab(url: $0.absoluteString, title: t.title, pinned: false, pinID: nil) }
            }
            leaving.active = activeTab.flatMap { unpinned.firstIndex(of: $0) }
            Spaces.update(leaving)
        }
        let old = tabs.filter { !$0.isPinned }
        space = target.id
        // Open the arriving tabs first, so the window never runs out of tabs (which would close it).
        var arriving: [Tab] = []
        for saved in target.tabs {
            if saved.url.isEmpty {
                arriving.append(openTab(url: nil, activate: false))
            } else if let url = URL(string: saved.url) {
                let tab = openTab(url: nil, activate: false)
                tab.restore(url: url, title: saved.title)
                arriving.append(tab)
            }
        }
        if arriving.isEmpty { arriving.append(openTab(url: nil, activate: false)) }
        let focus = target.active.flatMap { arriving.indices.contains($0) ? arriving[$0] : nil } ?? arriving[0]
        select(focus)
        for tab in old { closeTab(tab, fromPinSync: true) }
        strip.reload()
        strip.refreshSpace()
        AppDelegate.shared.saveSession()
    }

    func promptNewSpace() {
        guard let name = askName(title: "New Space", message: "Tabs you open in it stay with it.", value: "") else { return }
        let new = Space(id: UUID(), name: name, tabs: [], active: nil)
        Spaces.all = Spaces.all + [new]
        switchSpace(to: new.id)
    }

    func renameCurrentSpace() {
        guard var current = currentSpace,
              let name = askName(title: "Rename Space", message: "", value: current.name) else { return }
        current.name = name
        Spaces.update(current)
        strip.refreshSpace()
    }

    /// Deletes this window's Space; its tabs move to the next Space.
    func deleteCurrentSpace() {
        let list = Spaces.all
        guard list.count > 1, let current = currentSpace,
              let next = list.first(where: { $0.id != current.id }) else { return }
        let a = NSAlert()
        a.messageText = "Delete the Space “\(current.name)”?"
        a.informativeText = "Its open tabs move to “\(next.name)”."
        a.addButton(withTitle: "Delete Space")
        a.addButton(withTitle: "Cancel")
        guard a.runModal() == .alertFirstButtonReturn else { return }
        // Keep the open tabs: fold them into the next Space's saved tabs, and show that Space.
        var merged = next
        merged.tabs = tabs.filter { !$0.isPinned }.compactMap { t in
            t.url.map { SavedTab(url: t.isBlank ? "" : $0.absoluteString, title: t.title, pinned: false, pinID: nil) }
        } + next.tabs
        Spaces.all = list.filter { $0.id != current.id }.map { $0.id == merged.id ? merged : $0 }
        space = nil
        let old = tabs.filter { !$0.isPinned }
        space = merged.id
        var arriving: [Tab] = []
        for saved in merged.tabs {
            let tab = openTab(url: nil, activate: false)
            if let url = URL(string: saved.url), !saved.url.isEmpty { tab.restore(url: url, title: saved.title) }
            arriving.append(tab)
        }
        if let first = arriving.first { select(first) }
        for tab in old { closeTab(tab, fromPinSync: true) }
        strip.refreshSpace()
        AppDelegate.shared.saveSession()
    }

    private func askName(title: String, message: String, value: String) -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = value
        field.placeholderString = "Name"
        a.accessoryView = field
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    /// The Spaces menu: one row per Space (⌃1…⌃9), then New, Rename and Delete.
    func spacesMenu() -> NSMenu {
        let menu = NSMenu(title: "Spaces")
        let current = currentSpace?.id
        for (i, sp) in Spaces.all.enumerated() {
            let item = NSMenuItem(title: sp.name, action: #selector(spaceMenuPick(_:)), keyEquivalent: i < 9 ? "\(i + 1)" : "")
            item.keyEquivalentModifierMask = .control
            item.target = self
            item.representedObject = sp.id
            item.state = sp.id == current ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        for (title, action) in [("New Space…", #selector(spaceMenuNew)), ("Rename Space…", #selector(spaceMenuRename)),
                                ("Delete Space…", #selector(spaceMenuDelete))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            if action == #selector(spaceMenuDelete) { item.isEnabled = Spaces.all.count > 1 }
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        return menu
    }

    @objc func spaceMenuPick(_ item: NSMenuItem) { if let id = item.representedObject as? UUID { switchSpace(to: id) } }
    @objc func spaceMenuNew() { promptNewSpace() }
    @objc func spaceMenuRename() { renameCurrentSpace() }
    @objc func spaceMenuDelete() { deleteCurrentSpace() }
}
