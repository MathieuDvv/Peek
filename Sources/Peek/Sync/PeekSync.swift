import AppKit
import Network
import WebKit

extension Notification.Name {
    static let peekSyncDidChange = Notification.Name("PeekSyncDidChange")
}

/// Shares everyday tabs and live scroll position with paired copies of Peek on iPhone.
final class PeekSync {
    static let shared = PeekSync()

    private(set) var pairing = Keychain.get(SyncPairing.account).flatMap(SyncPairing.init(code:))
    private(set) var isListening = false
    private(set) var error: String?
    private var listener: NWListener?
    private let cloud = CloudTabExchange()
    private(set) var cloudStatus = ""
    private(set) var phoneTabs: [(title: String, url: URL)] = []
    private var lastPhoneState: Data?
    private let syncIcons = NSCache<NSImage, NSString>()
    private var historyRevision = -1
    private var recentHistory: [[String: String]] = []
    private var clients: [ObjectIdentifier: SyncSocket] = [:]
    private var names: [ObjectIdentifier: String] = [:]
    private var siteApprovals: Set<ObjectIdentifier> = []
    private var cookieSyncs: [ObjectIdentifier: CookieSync] = [:]
    private var timer: Timer?
    private var lastState: Data?
    private var lastScroll: (id: String, y: Double, anchor: String)?
    /// Scroll the phone set here, so it isn't echoed straight back as the Mac's own.
    private var remoteScroll: (id: String, y: Double, at: Date)?
    private var polling = false
    /// Questions stream back only to the iPhone that asked them.
    private var asks: [ObjectIdentifier: [String: Task<Void, Never>]] = [:]

    var status: String {
        if let error { return error }
        if pairing == nil { return "Off" }
        if !isListening { return "Starting…" }
        if names.isEmpty { return "Waiting for Peek on iPhone" }
        return "Connected to " + names.values.sorted().joined(separator: ", ")
    }

    func enable() {
        let pairing = SyncPairing()
        guard Keychain.set(pairing.code, account: SyncPairing.account) else {
            error = "Couldn’t save the pairing code."
            notify()
            return
        }
        self.pairing = pairing
        updateRunning()
    }

    func disable() {
        guard Keychain.set(nil, account: SyncPairing.account) else {
            error = "Couldn’t remove the pairing code."
            notify()
            return
        }
        pairing = nil
        error = nil
        cloud.stop()
        cloudStatus = ""
        phoneTabs = []
        lastPhoneState = nil
        stop()
        notify()
    }

    func updateRunning() {
        guard let pairing, listener == nil else { return }
        cloud.start(pairing: pairing, side: "mac", peer: "phone", snapshot: { [weak self] in
            guard let self else { return nil }
            var snapshot = self.tabState()
            snapshot["library"] = self.libraryState()
            if let tab = self.frontWindow?.activeTab, tab.isWebPage,
               let value = try? await tab.webView.evaluateJavaScript(Self.readScript, contentWorld: .defaultClient),
               let spot = value as? [String: Any] {
                snapshot["reading"] = ["id": tab.agentID, "spot": spot]
            }
            return snapshot
        }, receive: { [weak self] state in
            guard let self, self.names.isEmpty else { return }
            self.receivePhoneTabs(state ?? ["tabs": [[String: Any]]()])
        }, status: { [weak self] status in
            guard let self, self.cloudStatus != status else { return }
            self.cloudStatus = status
            self.notify()
        })
        error = nil
        do {
            let listener = try NWListener(using: pairing.parameters(listening: true))
            listener.service = .init(name: pairing.serviceName, type: SyncPairing.serviceType)
            self.listener = listener
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.listener === listener else { return }
                    switch state {
                    case .ready:
                        self.isListening = true
                        self.error = nil
                    case .waiting:
                        self.isListening = false
                        self.error = "Waiting for access to the local network"
                    case .failed(let error):
                        self.stop()
                        self.error = error.localizedDescription
                    default: return
                    }
                    self.notify()
                }
            }
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.listener === listener else { connection.cancel(); return }
                    self.accept(connection)
                }
            }
            listener.start(queue: .main)
        } catch {
            self.error = error.localizedDescription
        }
        notify()
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        isListening = false
        Array(clients.values).forEach { $0.close() }
        timer?.invalidate()
        timer = nil
        lastState = nil
        lastScroll = nil
        remoteScroll = nil
    }

    private func notify() {
        NotificationCenter.default.post(name: .peekSyncDidChange, object: nil)
    }

    private func accept(_ connection: NWConnection) {
        let client = SyncSocket(connection)
        let id = ObjectIdentifier(client)
        clients[id] = client
        client.onMessage = { [weak self, weak client] message in
            guard let client else { return }
            self?.handle(message, from: client)
        }
        client.onClose = { [weak self] in
            guard let self else { return }
            self.clients[id] = nil
            self.cookieSyncs.removeValue(forKey: id)?.stop()
            self.asks.removeValue(forKey: id)?.values.forEach { $0.cancel() }
            if self.names.removeValue(forKey: id) != nil { self.notify() }
            if !self.clients.values.contains(where: \.isReady) {
                self.timer?.invalidate()
                self.timer = nil
            }
        }
        client.onReady = { [weak self] in
            guard let self else { return }
            self.lastState = nil
            self.lastScroll = nil
            if self.timer == nil {
                self.timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.tick() }
                }
            }
            self.tick()
        }
        client.start()
    }

    // MARK: Mac → phone

    private var windows: [BrowserWindowController] { AppDelegate.shared.windows.filter { !$0.isPrivateWindow } }

    private var frontWindow: BrowserWindowController? {
        AppDelegate.shared.current.flatMap { $0.isPrivateWindow ? nil : $0 } ?? windows.last
    }

    private func tabState() -> [String: Any] {
        let front = frontWindow
        let tabs: [[String: Any]] = windows.enumerated().flatMap { index, w in
            w.tabs.compactMap { t -> [String: Any]? in
                guard let url = t.url, t.isWebPage || t.isAsleep, url.host != nil,
                      ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
                var entry: [String: Any] = ["id": t.agentID, "title": t.title, "url": url.absoluteString, "window": index]
                if let hex = t.themeColor?.syncHex { entry["color"] = hex }
                if t.isPinned {
                    entry["pinned"] = true
                    if let image = t.favicon, let icon = syncIcon(image) { entry["icon"] = icon }
                }
                if t === w.activeTab { entry["active"] = true }
                if t === front?.activeTab { entry["front"] = true }
                return entry
            }
        }
        return ["type": "state", "tabs": tabs,
                                    "device": Host.current().localizedName ?? "Mac",
                                    // Ask on the phone runs here, on this Mac's ChatGPT sign-in.
                                    "ask": Prefs.aiEnabled && Prefs.aiReady,
                "askModel": Prefs.aiModel == .onDevice ? "Apple Intelligence" : "ChatGPT"]
    }

    private func syncIcon(_ image: NSImage) -> String? {
        if let cached = syncIcons.object(forKey: image) { return cached as String }
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let canvas = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let scale = 32 / CGFloat(max(source.width, source.height))
        let width = CGFloat(source.width) * scale, height = CGFloat(source.height) * scale
        canvas.interpolationQuality = .high
        canvas.draw(source, in: CGRect(x: (32 - width) / 2, y: (32 - height) / 2, width: width, height: height))
        guard let thumbnail = canvas.makeImage(),
              let data = NSBitmapImageRep(cgImage: thumbnail).representation(using: .png, properties: [:]) else { return nil }
        let encoded = data.base64EncodedString()
        syncIcons.countLimit = 128
        syncIcons.setObject(encoded as NSString, forKey: image)
        return encoded
    }

    private func libraryState() -> [String: Any] {
        func entry(_ url: URL, _ title: String) -> [String: String]? {
            guard url.host != nil, url.user == nil, url.password == nil, url.absoluteString.utf8.count <= 512,
                  ["https", "http"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return ["url": url.absoluteString, "title": String(title.prefix(80))]
        }
        if historyRevision != History.revision {
            recentHistory = Array(History.entries.lazy.compactMap { entry($0.url, $0.title) }.prefix(400))
            historyRevision = History.revision
        }
        let bookmarks = Array(Bookmarks.entries.lazy.compactMap { entry($0.url, $0.title) }.prefix(150))
        return ["history": recentHistory, "bookmarks": bookmarks]
    }

    private func tick() {
        guard clients.values.contains(where: \.isReady) else { return }
        if let data = try? JSONSerialization.data(withJSONObject: tabState(), options: .sortedKeys), data != lastState {
            lastState = data
            broadcast(data)
        }
        readScroll(frontWindow?.activeTab)
    }

    private func readScroll(_ tab: Tab?) {
        guard !polling, let tab, tab.isWebPage else { return }
        polling = true
        let id = tab.agentID
        Task { @MainActor in
            defer { self.polling = false }
            guard let value = try? await tab.webView.evaluateJavaScript(Self.readScript, contentWorld: .defaultClient),
                  let spot = value as? [String: Any], let y = (spot["y"] as? NSNumber)?.doubleValue else { return }
            let anchor = (spot["anchor"] as? [String: Any]).flatMap { a -> String? in
                guard let text = a["text"] as? String else { return nil }
                return "\(text)|\(Int(((a["offset"] as? NSNumber)?.doubleValue ?? 0) * 200))"
            } ?? ""
            if let last = self.lastScroll, last.id == id, abs(last.y - y) < 0.002, last.anchor == anchor { return }
            self.lastScroll = (id, y, anchor)
            // The phone just put the page here: don't hand its own scroll back as if the Mac moved.
            if let r = self.remoteScroll, r.id == id, abs(r.y - y) < 0.01 || Date().timeIntervalSince(r.at) < 0.4 { return }
            var message = spot
            message["type"] = "scroll"
            message["id"] = id
            self.send(message)
        }
    }

    private func send(_ message: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        broadcast(data)
    }

    private func broadcast(_ data: Data) { clients.values.forEach { $0.send(data) } }

    // MARK: Phone → Mac

    private func handle(_ message: [String: Any], from client: SyncSocket) {
        switch message["type"] as? String {
        case "hello":
            let name = message["name"] as? String ?? "iPhone"
            let id = ObjectIdentifier(client)
            if names[id] == nil { frontWindow?.announce("\(name) is in sync") }
            names[id] = String(name.prefix(80))
            startCookieSync(for: client)
            notify()
        case "siteSignIn":
            approveSiteTransfer(message, from: client)
        case CookieSync.messageType:
            cookieSyncs[ObjectIdentifier(client)]?.receive(message)
        case "extensions":
            sendExtensionList(to: client)
        case "extensionPackage":
            sendExtensionPackage(message, to: client)
        case CookieSync.requestType:
            if let sync = cookieSyncs[ObjectIdentifier(client)] { sync.shareAgain() } else { startCookieSync(for: client) }
        case "library":
            if let data = try? JSONSerialization.data(withJSONObject: ["type": "library", "library": libraryState()]) {
                client.send(data)
            }
        case "phoneState":
            receivePhoneTabs(message)
        case "open":
            guard let raw = message["url"] as? String, let url = URL(string: raw),
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return }
            let w = AppDelegate.shared.browsingWindow
            guard !w.isPrivateWindow else { return }
            _ = w.openTab(url: url, activate: true)
            w.showWindow(nil)
        case "activate":
            guard let (tab, w) = find(message["id"]) else { return }
            w.select(tab)
        case "scroll":
            guard let (tab, _) = find(message["id"]), let y = (message["y"] as? NSNumber)?.doubleValue,
                  tab.isWebPage else { return }
            let clamped = min(1, max(0, y))
            remoteScroll = (tab.agentID, clamped, Date())
            let anchor = message["anchor"].flatMap { try? JSONSerialization.data(withJSONObject: $0) }
                .map { String(decoding: $0, as: UTF8.self) } ?? "null"
            tab.webView.evaluateJavaScript(Self.applyScript(anchor: anchor, y: clamped), in: nil, in: .defaultClient) { _ in }
        case "ask":
            ask(message, from: client)
        case "cancelAsk":
            if let id = message["id"] as? String {
                asks[ObjectIdentifier(client)]?.removeValue(forKey: id)?.cancel()
            }
        default: break
        }
    }

    // MARK: Extensions

    /// What's installed here, so the phone can offer to bring it over.
    private func sendExtensionList(to client: SyncSocket) {
        let items: [[String: Any]] = ExtensionManager.shared.installed.map {
            ["id": $0.id, "name": $0.name, "fromStore": $0.fromStore, "enabled": $0.enabled]
        }
        if let data = try? JSONSerialization.data(withJSONObject: ["type": "extensions", "items": items]) { client.send(data) }
    }

    /// One extension's files, zipped, for the phone to install (it asks the person first).
    private func sendExtensionPackage(_ message: [String: Any], to client: SyncSocket) {
        guard let id = message["id"] as? String,
              let ext = ExtensionManager.shared.installed.first(where: { $0.id == id }) else { return }
        let folder = URL(fileURLWithPath: ext.path, isDirectory: true)
        Task { @MainActor in
            var reply: [String: Any] = ["type": "extensionPackage", "id": id]
            if let zip = await Self.zip(folder), zip.count <= 12_000_000 {
                reply["zip"] = zip.base64EncodedString()
            } else {
                reply["error"] = "Couldn’t pack “\(ext.name)” on the Mac."
            }
            if let data = try? JSONSerialization.data(withJSONObject: reply) { client.send(data) }
        }
    }

    private nonisolated static func zip(_ folder: URL) async -> Data? {
        await Task.detached {
            let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
            defer { try? FileManager.default.removeItem(at: out) }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--noqtn", folder.path, out.path]
            guard (try? p.run()) != nil else { return nil }
            p.waitUntilExit()
            return p.terminationStatus == 0 ? try? Data(contentsOf: out) : nil
        }.value
    }

    // MARK: Cookies

    /// Turns cookie sharing on or off for every connected iPhone, following the setting.
    func updateCookieSync() {
        if Prefs.syncCookies {
            for (id, client) in clients where names[id] != nil { startCookieSync(for: client) }
        } else {
            cookieSyncs.values.forEach { $0.stop() }
            cookieSyncs = [:]
        }
    }

    private func startCookieSync(for client: SyncSocket) {
        let id = ObjectIdentifier(client)
        guard Prefs.syncCookies, cookieSyncs[id] == nil else { return }
        let sync = CookieSync(store: WKWebsiteDataStore.default().httpCookieStore, winsConflicts: true) { [weak client] message in
            guard let client, let data = try? JSONSerialization.data(withJSONObject: message) else { return }
            client.send(data)
        }
        cookieSyncs[id] = sync
        sync.start(share: true)
    }

    private func approveSiteTransfer(_ message: [String: Any], from client: SyncSocket) {
        let clientID = ObjectIdentifier(client)
        guard let id = (message["id"] as? String).flatMap(UUID.init(uuidString:)),
              let raw = message["url"] as? String, raw.utf8.count <= 512,
              let url = URL(string: raw), let host = SiteCookieTransfer.host(for: url),
              let name = names[clientID] else { return }

        func reply(cookies: [[String: Any]] = [], error: String? = nil) {
            var result: [String: Any] = ["type": "siteSignIn", "id": id.uuidString,
                                         "host": host, "cookies": cookies]
            if let error { result["error"] = error }
            if let data = try? JSONSerialization.data(withJSONObject: result) { client.send(data) }
        }

        guard !siteApprovals.contains(clientID), let window = frontWindow?.window,
              window.attachedSheet == nil else {
            reply(error: "Open an everyday Peek window on your Mac and try again.")
            return
        }
        siteApprovals.insert(clientID)
        let alert = NSAlert()
        alert.messageText = "Copy the sign-in for \(host)?"
        alert.informativeText = "\(name) requested the saved sign-in cookies for this site. Only allow this for your own iPhone."
        alert.addButton(withTitle: "Copy Sign-in")
        alert.addButton(withTitle: "Cancel")
        NSApp.requestUserAttention(.informationalRequest)
        alert.beginSheetModal(for: window) { response in
            Task { @MainActor in
                defer { self.siteApprovals.remove(clientID) }
                guard client.isReady, self.clients[clientID] === client else { return }
                guard response == .alertFirstButtonReturn else { reply(error: "The Mac declined the request."); return }
                let cookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
                guard client.isReady, self.clients[clientID] === client else { return }
                let selected = Array(cookies.lazy.compactMap { SiteCookieTransfer.encode($0, host: host) }.prefix(50))
                if selected.isEmpty {
                    reply(error: "The Mac has no saved sign-in cookies for this exact site.")
                } else {
                    reply(cookies: selected)
                }
            }
        }
    }

    private func receivePhoneTabs(_ state: [String: Any]) {
        guard let tabs = state["tabs"] as? [[String: Any]],
              let data = try? JSONSerialization.data(withJSONObject: tabs, options: .sortedKeys),
              data != lastPhoneState else { return }
        lastPhoneState = data
        phoneTabs = tabs.compactMap { item in
            guard let raw = item["url"] as? String, let url = URL(string: raw), url.host != nil,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return (item["title"] as? String ?? url.host ?? raw, url)
        }
        notify()
    }

    // MARK: Ask

    /// Answers a question from the phone with Chat's own client and prompt, streaming the reply back to it.
    /// The phone sends the page it's on; the conversation so far comes along for follow-ups.
    private func ask(_ message: [String: Any], from client: SyncSocket) {
        guard let id = message["id"] as? String, let question = message["question"] as? String else { return }
        func reply(_ fields: [String: Any]) {
            var m = fields
            m["type"] = "answer"
            m["id"] = id
            if let data = try? JSONSerialization.data(withJSONObject: m) { client.send(data) }
        }
        guard Prefs.aiEnabled else { reply(["done": true, "error": "AI is off in Peek on your Mac (Settings › AI)."]); return }
        guard Prefs.aiReady else {
            let why = Prefs.aiModel == .onDevice
                ? "Apple Intelligence isn't available on your Mac (\(OnDeviceModel.unavailableReason ?? "unknown")). Choose ChatGPT in Peek's Settings › AI."
                : "Sign in to ChatGPT in Peek on your Mac (Settings › AI) to use Ask."
            reply(["done": true, "error": why]); return
        }
        var history: [AIClient.Message] = (message["history"] as? [[String: Any]] ?? []).compactMap { m in
            guard let role = m["role"] as? String, let text = m["text"] as? String, ["user", "assistant"].contains(role)
            else { return nil }
            return AIClient.Message(role: role, text: text)
        }
        let page = message["page"] as? [String: Any]
        var content = ChatPrompts.expand(question, pageCount: page == nil ? 0 : 1)
        if let page {
            let title = (page["title"] as? String ?? "").replacingOccurrences(of: "\"", with: "'")
            let url = page["url"] as? String ?? ""
            let text = String((page["text"] as? String ?? "").prefix(400_000))
            var prompt = "<page title=\"\(title)\" url=\"\(url)\">\n\(text)\n</page>"
            let selection = (page["selection"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if !selection.isEmpty {
                prompt += "\n<selection>\n\(selection)\n</selection>\nThe user selected the text above on the page."
            }
            content = prompt + "\n\n" + content
        }
        history.append(.init(role: "user", text: content))
        let clientID = ObjectIdentifier(client)
        guard asks[clientID]?[id] == nil else { return }
        asks[clientID, default: [:]][id] = Task { @MainActor [weak self] in
            var sources: [[String: String]] = []
            func add(_ s: AIClient.Source) {
                guard !sources.contains(where: { $0["url"] == s.url.absoluteString }) else { return }
                sources.append(["url": s.url.absoluteString, "title": s.title])
            }
            do {
                let stop = try await AIClient.stream(system: ChatSession.system, messages: history,
                                                     webSearch: Prefs.webSearchEnabled) { event in
                    switch event {
                    case .text(let piece): reply(["delta": piece])
                    case .searching(let query): reply(["searching": query ?? ""])
                    case .cited(let source): add(source)
                    case .consulted: break
                    }
                }
                guard !Task.isCancelled else { return }
                reply(["done": true, "cut": stop == "max_tokens", "sources": sources])
            } catch {
                guard !Task.isCancelled else { return }
                if !(error is CancellationError) { reply(["done": true, "error": error.localizedDescription]) }
            }
            self?.asks[clientID]?[id] = nil
        }
    }

    private func find(_ id: Any?) -> (Tab, BrowserWindowController)? {
        guard let id = id as? String else { return nil }
        for w in windows { if let t = w.tabs.first(where: { $0.agentID == id }) { return (t, w) } }
        return nil
    }

    // MARK: Scripts

    /// Where the screen is: the block of text at its top and how far into it, plus a 0…1 fraction as the
    /// fallback. Not pixels: the phone often gets another layout of the page (or another page, m.site),
    /// so the same offset would land somewhere else. Shared with the phone (Mobile/…/ScrollSpot.swift).
    private static let helpers = """
    window.__peekSync = window.__peekSync || (() => {
      const SEL = 'h1,h2,h3,h4,h5,h6,p,li,pre,blockquote,figcaption,dt,dd,td,th';
      const norm = e => (e.innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 80);
      let cache = null;
      function read() {
        const h = document.documentElement.scrollHeight - innerHeight;
        const y = h > 0 ? Math.min(1, Math.max(0, scrollY / h)) : 0;
        for (const py of [8, 40, 90, 160, 240]) {
          for (const px of [0.3, 0.55]) {
            const hit = document.elementFromPoint(innerWidth * px, py);
            const e = hit && hit.closest(SEL);
            if (!e) continue;
            const text = norm(e);
            if (text.length < 12) continue;
            const r = e.getBoundingClientRect();
            return { y, anchor: { tag: e.tagName, text,
              offset: Math.max(0, Math.min(1, -r.top / Math.max(1, r.height))), pad: Math.max(0, r.top) } };
          }
        }
        return { y, anchor: null };
      }
      function find(a) {
        if (cache && cache.text === a.text && cache.el.isConnected) return cache.el;
        const head = a.text.slice(0, 40);
        for (const e of document.getElementsByTagName(a.tag)) {
          const t = norm(e);
          if (t === a.text || (t.length >= 12 && t.startsWith(head))) { cache = { text: a.text, el: e }; return e; }
        }
        return null;
      }
      function target(a, y) {
        const e = a && find(a);
        if (e) {
          const r = e.getBoundingClientRect();
          return { top: Math.max(0, scrollY + r.top + r.height * a.offset - a.pad), anchored: true };
        }
        return { top: Math.max(0, (document.documentElement.scrollHeight - innerHeight) * y), anchored: false };
      }
      return { read, target };
    })();
    """

    private static let readScript = "\(helpers)\nwindow.__peekSync.read()"

    private static func applyScript(anchor: String, y: Double) -> String {
        "\(helpers)\n(() => { const t = window.__peekSync.target(\(anchor), \(y)); "
            + "window.scrollTo({top: t.top, behavior: 'instant'}); return t.anchored })()"
    }
}

private extension NSColor {
    var syncHex: String? {
        guard let c = usingColorSpace(.sRGB) else { return nil }
        func byte(_ v: CGFloat) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
    }
}
