import AppKit
import WebKit

/// Runs Chrome-format (WebExtension, Manifest V2/V3) extensions through WebKit's extension support,
/// and installs them straight from the Chrome Web Store.
final class ExtensionManager: NSObject {
    static let shared = ExtensionManager()

    let controller = WKWebExtensionController(configuration: .default())

    struct Installed: Codable {
        var id: String
        var name: String
        var path: String
        var enabled: Bool
        var fromStore: Bool
        var toolbarPinned: Bool?
    }

    private(set) var installed: [Installed] = []
    private(set) var loadErrors: [String: String] = [:]
    private var contexts: [String: WKWebExtensionContext] = [:]

    private var listURL: URL { Prefs.supportDirectory.appendingPathComponent("extensions.json") }
    private var extensionsDir: URL {
        let u = Prefs.supportDirectory.appendingPathComponent("Extensions", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    override init() {
        super.init()
        controller.delegate = self
        if let data = try? Data(contentsOf: listURL),
           let list = try? JSONDecoder().decode([Installed].self, from: data) {
            installed = list
        }
    }

    var sortedContexts: [WKWebExtensionContext] {
        installed.compactMap { contexts[$0.id] }
    }

    func isPinned(_ id: String) -> Bool {
        installed.first(where: { $0.id == id })?.toolbarPinned ?? true
    }

    func togglePin(_ id: String) {
        guard let index = installed.firstIndex(where: { $0.id == id }) else { return }
        installed[index].toolbarPinned = !isPinned(id)
        save()
    }

    /// Extensions Peek installs by default, once. (Apple's iCloud Passwords can't be one: macOS launch
    /// constraints only let approved browsers start its helper, and kill it when Peek does.)
    static let defaultExtensions: [String] = []

    func installDefaults() {
        let done = Set(UserDefaults.standard.stringArray(forKey: "defaultExtensionsInstalled") ?? [])
        for id in Self.defaultExtensions where !done.contains(id) && !installed.contains(where: { $0.id == id }) {
            Task { @MainActor in
                do {
                    try await self.installFromStore(id, confirm: false)
                    UserDefaults.standard.set(Array(done.union([id])), forKey: "defaultExtensionsInstalled")
                } catch {
                    self.loadErrors[id] = error.localizedDescription
                }
            }
        }
    }

    func loadInstalled() {
        for ext in installed where ext.enabled {
            Task { @MainActor in
                do { try await self.load(ext) }
                catch { self.loadErrors[ext.id] = error.localizedDescription }
            }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(installed) { try? data.write(to: listURL, options: .atomic) }
        NotificationCenter.default.post(name: .extensionsDidChange, object: nil)
    }

    @MainActor
    private func load(_ ext: Installed) async throws {
        CRX.applyCompatibilityShims(in: URL(fileURLWithPath: ext.path, isDirectory: true))
        let webExtension = try await WKWebExtension(resourceBaseURL: URL(fileURLWithPath: ext.path, isDirectory: true))
        let ctx = WKWebExtensionContext(for: webExtension)
        ctx.uniqueIdentifier = ext.id
        ctx.isInspectable = true
        // The user approved these when installing.
        var perms: [WKWebExtension.Permission: Date] = [:]
        for p in webExtension.requestedPermissions { perms[p] = .distantFuture }
        ctx.grantedPermissions = perms
        var patterns: [WKWebExtension.MatchPattern: Date] = [:]
        for p in webExtension.allRequestedMatchPatterns { patterns[p] = .distantFuture }
        ctx.grantedPermissionMatchPatterns = patterns
        try controller.load(ctx)
        contexts[ext.id] = ctx
        // Start background workers right away (Chrome does), so extensions like iCloud Passwords connect.
        if webExtension.hasBackgroundContent {
            try? await ctx.loadBackgroundContent()
        }
        if !webExtension.errors.isEmpty {
            loadErrors[ext.id] = webExtension.errors.map(\.localizedDescription).joined(separator: "\n")
        }
        NotificationCenter.default.post(name: .extensionsDidChange, object: nil)
    }

    private func unload(_ id: String) {
        if let ctx = contexts.removeValue(forKey: id) { try? controller.unload(ctx) }
        NotificationCenter.default.post(name: .extensionsDidChange, object: nil)
    }

    // MARK: Installing

    /// Finds the 32-letter extension ID in a Chrome Web Store link (or a bare ID).
    static func storeID(from input: String) -> String? {
        let s = input.lowercased()
        guard let r = s.range(of: "(^|[^a-p])([a-p]{32})([^a-p]|$)", options: .regularExpression) else { return nil }
        return String(s[r]).filter { ("a"..."p").contains($0) }.suffix(32).description
    }

    @MainActor
    func installFromStore(_ input: String, confirm: Bool = true) async throws {
        guard let id = Self.storeID(from: input) else {
            throw NSError(domain: "Peek", code: 1, userInfo: [NSLocalizedDescriptionKey: "That doesn't look like a Chrome Web Store link or extension ID."])
        }
        let chromeVersion = "136.0.0.0"
        let url = URL(string: "https://clients2.google.com/service/update2/crx?response=redirect&prodversion=\(chromeVersion)&acceptformat=crx2,crx3&x=id%3D\(id)%26uc")!
        let (data, resp) = try await URLSession.shared.data(from: url)
        guard (resp as? HTTPURLResponse)?.statusCode == 200, !data.isEmpty else {
            throw NSError(domain: "Peek", code: 2, userInfo: [NSLocalizedDescriptionKey: "The Chrome Web Store didn't return this extension."])
        }
        let zip = try CRX.zipPayload(of: data)
        let dest = extensionsDir.appendingPathComponent(id, isDirectory: true)
        let staging = extensionsDir.appendingPathComponent(id + ".new", isDirectory: true)
        try? FileManager.default.removeItem(at: staging)
        try CRX.unzip(zip, to: staging)
        CRX.adjustManifest(in: staging)
        try await confirmAndInstall(id: id, folder: staging, finalFolder: dest, fromStore: true, confirm: confirm)
    }

    @MainActor
    func installUnpacked(_ folder: URL) async throws {
        let id = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        let dest = extensionsDir.appendingPathComponent(id, isDirectory: true)
        let staging = extensionsDir.appendingPathComponent(id + ".new", isDirectory: true)
        try FileManager.default.copyItem(at: folder, to: staging)
        CRX.adjustManifest(in: staging)
        try await confirmAndInstall(id: id, folder: staging, finalFolder: dest, fromStore: false)
    }

    @MainActor
    private func confirmAndInstall(id: String, folder: URL, finalFolder: URL, fromStore: Bool, confirm: Bool = true) async throws {
        let ext: WKWebExtension
        do { ext = try await WKWebExtension(resourceBaseURL: folder) }
        catch { try? FileManager.default.removeItem(at: folder); throw error }

        let name = ext.displayName ?? "Extension"
        let a = NSAlert()
        a.messageText = "Add “\(name)”?"
        var lines: [String] = []
        let perms = ext.requestedPermissions.map(\.rawValue).sorted()
        if !perms.isEmpty { lines.append("Permissions: " + perms.joined(separator: ", ")) }
        let sites = ext.allRequestedMatchPatterns.map(\.description).sorted()
        if sites.contains(where: { $0.contains("<all_urls>") || $0.hasPrefix("*://*/") }) {
            lines.append("It can read and change data on all websites.")
        } else if !sites.isEmpty {
            lines.append("Sites: " + sites.prefix(6).joined(separator: ", ") + (sites.count > 6 ? "…" : ""))
        }
        if !ext.errors.isEmpty {
            lines.append("Warnings: " + ext.errors.map(\.localizedDescription).joined(separator: "; "))
        }
        a.informativeText = lines.joined(separator: "\n\n")
        a.addButton(withTitle: "Add Extension")
        a.addButton(withTitle: "Cancel")
        guard !confirm || a.runModal() == .alertFirstButtonReturn else {
            try? FileManager.default.removeItem(at: folder)
            return
        }

        // Replace an older version of the same extension.
        unload(id)
        try? FileManager.default.removeItem(at: finalFolder)
        try FileManager.default.moveItem(at: folder, to: finalFolder)
        let entry = Installed(id: id, name: name, path: finalFolder.path, enabled: true, fromStore: fromStore,
                              toolbarPinned: installed.first(where: { $0.id == id })?.toolbarPinned)
        installed.removeAll { $0.id == id }
        installed.append(entry)
        save()
        try await load(entry)
    }

    @MainActor
    func setEnabled(_ id: String, _ enabled: Bool) async throws {
        guard let i = installed.firstIndex(where: { $0.id == id }) else { return }
        installed[i].enabled = enabled
        save()
        if enabled { try await load(installed[i]) } else { unload(id) }
    }

    func remove(_ id: String) {
        guard let i = installed.firstIndex(where: { $0.id == id }) else { return }
        let ext = installed.remove(at: i)
        if let ctx = contexts[id] {
            controller.fetchDataRecord(ofTypes: WKWebExtensionController.allExtensionDataTypes, for: ctx) { record in
                if let record {
                    self.controller.removeData(ofTypes: WKWebExtensionController.allExtensionDataTypes, from: [record]) {}
                }
            }
        }
        unload(id)
        try? FileManager.default.removeItem(atPath: ext.path)
        save()
    }

    func hasOptions(_ id: String) -> Bool { contexts[id]?.optionsPageURL != nil }

    func openOptions(_ id: String) {
        guard let url = contexts[id]?.optionsPageURL else { return }
        AppDelegate.shared.current?.openTab(url: url)
    }

    func contextMenuItems(for tab: Tab) -> [NSMenuItem] {
        sortedContexts.flatMap { $0.menuItems(for: tab) }
    }
}

// MARK: - Controller delegate

extension ExtensionManager: WKWebExtensionControllerDelegate {
    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor extensionContext: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        let all = AppDelegate.shared.windows.filter { !$0.isPrivateWindow }
        guard let key = AppDelegate.shared.current, let i = all.firstIndex(of: key) else { return all }
        var ordered = all
        ordered.remove(at: i)
        return [key] + ordered
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                focusedWindowFor extensionContext: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        let app = AppDelegate.shared
        return app.current.flatMap { $0.isPrivateWindow ? nil : $0 }
            ?? app.windows.last(where: { !$0.isPrivateWindow })
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        let w = (configuration.window as? BrowserWindowController)
            ?? webExtensionController(controller, focusedWindowFor: extensionContext) as? BrowserWindowController
        guard let w, !w.isPrivateWindow else { completionHandler(nil, nil); return }
        let tab = w.openTab(url: configuration.url, activate: configuration.shouldBeActive)
        if configuration.shouldBePinned { w.togglePin(tab) }
        completionHandler(tab, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewWindowUsing configuration: WKWebExtension.WindowConfiguration,
                                for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionWindow)?, (any Error)?) -> Void) {
        let tabs = configuration.tabURLs.map { SavedTab(url: $0.absoluteString, title: nil, pinned: false) }
        let w = BrowserWindowController(saved: SavedWindow(tabs: tabs, active: 0, frame: nil, askOpen: false))
        AppDelegate.shared.adopt(w)
        completionHandler(w, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openOptionsPageFor extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping ((any Error)?) -> Void) {
        if let url = extensionContext.optionsPageURL { AppDelegate.shared.current?.openTab(url: url) }
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        let ok = ask("“\(extensionContext.webExtension.displayName ?? "An extension")” wants more permissions",
                     permissions.map(\.rawValue).sorted().joined(separator: ", "))
        completionHandler(ok ? permissions : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        let ok = ask("Allow “\(extensionContext.webExtension.displayName ?? "An extension")” to access these sites?",
                     urls.compactMap(\.host).sorted().joined(separator: ", "))
        completionHandler(ok ? urls : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController,
                                promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for extensionContext: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        let ok = ask("Allow “\(extensionContext.webExtension.displayName ?? "An extension")” to access these sites?",
                     matchPatterns.map(\.description).sorted().joined(separator: ", "))
        completionHandler(ok ? matchPatterns : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, didUpdate action: WKWebExtension.Action,
                                forExtensionContext context: WKWebExtensionContext) {
        NotificationCenter.default.post(name: .extensionsDidChange, object: nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard let popover = action.popupPopover, let w = AppDelegate.shared.current,
              let button = w.button(for: context) else { completionHandler(nil); return }
        popover.behavior = .transient
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, connectUsing port: WKWebExtension.MessagePort,
                                for extensionContext: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        do {
            try NativeMessaging.shared.connect(port, for: extensionContext)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }

    func webExtensionController(_ controller: WKWebExtensionController, sendMessage message: Any,
                                toApplicationWithIdentifier applicationIdentifier: String?,
                                for extensionContext: WKWebExtensionContext, replyHandler: @escaping (Any?, (any Error)?) -> Void) {
        NativeMessaging.shared.sendOnce(message, to: applicationIdentifier ?? "", for: extensionContext, reply: replyHandler)
    }

    private func ask(_ title: String, _ detail: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail
        a.addButton(withTitle: "Allow")
        a.addButton(withTitle: "Don't Allow")
        return a.runModal() == .alertFirstButtonReturn
    }
}

// MARK: - Tabs as seen by extensions

extension Tab: WKWebExtensionTab {
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { window }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { window?.tabs.firstIndex(of: self) ?? NSNotFound }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    func title(for context: WKWebExtensionContext) -> String? { title }
    func isPinned(for context: WKWebExtensionContext) -> Bool { isPinned }
    func url(for context: WKWebExtensionContext) -> URL? { webView.url }
    func pendingURL(for context: WKWebExtensionContext) -> URL? { pendingURL }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !webView.isLoading }
    func isSelected(for context: WKWebExtensionContext) -> Bool { window?.activeTab === self }

    func setPinned(_ pinned: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if pinned != isPinned { window?.togglePin(self) }
        completionHandler(nil)
    }
    func activate(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        window?.select(self)
        completionHandler(nil)
    }
    func setSelected(_ selected: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if selected { window?.select(self) }
        completionHandler(nil)
    }
    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        load(url)
        completionHandler(nil)
    }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        if fromOrigin { webView.reloadFromOrigin() } else { webView.reload() }
        completionHandler(nil)
    }
    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        webView.goBack(); completionHandler(nil)
    }
    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        webView.goForward(); completionHandler(nil)
    }
    func close(for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        window?.closeTab(self)
        completionHandler(nil)
    }
    func duplicate(using configuration: WKWebExtension.TabConfiguration, for context: WKWebExtensionContext,
                   completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let window, let url else { completionHandler(nil, nil); return }
        completionHandler(window.openTab(url: url, activate: configuration.shouldBeActive, after: self), nil)
    }
    func zoomFactor(for context: WKWebExtensionContext) -> Double { webView.pageZoom }
    func setZoomFactor(_ zoomFactor: Double, for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        webView.pageZoom = zoomFactor; completionHandler(nil)
    }
}
