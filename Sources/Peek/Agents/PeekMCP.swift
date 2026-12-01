import AppKit
import Network
import WebKit

/// Peek MCP: lets agents on this Mac (Claude Code, Codex, Cursor…) see and use Peek's tabs through the
/// Model Context Protocol. Peek listens on the loopback interface only, and every request must carry a
/// token kept in a file only this user can read. Agents start it with `Peek --mcp`, which relays their
/// stdio messages here (see `PeekMCPBridge`). Private windows are never shared.
final class PeekMCP {
    static let shared = PeekMCP()
    static let preferredPort: UInt16 = 47823
    static let protocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    private var listener: NWListener?
    private(set) var port: UInt16?
    /// Agents that talked to Peek in the last few minutes, by the name they gave.
    private var clients: [String: Date] = [:]
    var clientNames: [String] {
        clients.filter { Date().timeIntervalSince($0.value) < 300 }.keys.sorted()
    }

    /// Where the bridge finds the port and token. Removed whenever the server stops.
    static var configURL: URL { Prefs.supportDirectory.appendingPathComponent("mcp.json") }

    /// The command that adds Peek to Claude Code.
    static var setupCommand: String {
        "claude mcp add peek -- \"\(Bundle.main.executablePath ?? "/Applications/Peek.app/Contents/MacOS/Peek")\" --mcp"
    }

    private init() {
        NotificationCenter.default.addObserver(forName: .aiSettingsDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PeekMCP.shared.updateRunning() }
        }
    }

    // MARK: Running

    func updateRunning() {
        let wanted = Prefs.aiEnabled && Prefs.mcpEnabled
        if wanted && listener == nil { start(port: Self.preferredPort) }
        if !wanted {
            if listener != nil { stop() }
            // A file left by a Peek that didn't quit cleanly would send agents to a port nobody serves.
            else { try? FileManager.default.removeItem(at: Self.configURL) }
        }
    }

    private func start(port wanted: UInt16) {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters, on: NWEndpoint.Port(rawValue: wanted) ?? .any) else {
            if wanted != 0 { start(port: 0) }
            return
        }
        self.listener = listener
        listener.newConnectionHandler = { connection in
            MainActor.assumeIsolated { HTTPConnection(connection).start() }
        }
        listener.stateUpdateHandler = { [weak listener] state in
            MainActor.assumeIsolated {
                guard let listener, PeekMCP.shared.listener === listener else { return }
                switch state {
                case .ready:
                    PeekMCP.shared.port = listener.port?.rawValue
                    PeekMCP.shared.writeConfig()
                    NotificationCenter.default.post(name: .agentsDidChange, object: nil)
                case .failed:
                    // Someone else has the usual port: take any free one (the bridge reads it from the file).
                    PeekMCP.shared.stop()
                    if wanted != 0 { PeekMCP.shared.start(port: 0) }
                default: break
                }
            }
        }
        listener.start(queue: .main)
    }

    private func stop() {
        listener?.cancel()
        listener = nil
        port = nil
        clients.removeAll()
        try? FileManager.default.removeItem(at: Self.configURL)
        NotificationCenter.default.post(name: .agentsDidChange, object: nil)
    }

    /// A long random secret, kept across launches so connected agents keep working.
    private lazy var token: String = {
        if let saved = Keychain.get("mcpToken") { return saved }
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        let token = bytes.map { String(format: "%02x", $0) }.joined()
        Keychain.set(token, account: "mcpToken")
        return token
    }()

    private func writeConfig() {
        guard let port else { return }
        let config: [String: Any] = ["url": "http://127.0.0.1:\(port)/mcp", "token": token]
        guard let data = try? JSONSerialization.data(withJSONObject: config) else { return }
        let url = Self.configURL
        FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
    }

    // MARK: Requests

    fileprivate func authorized(_ headers: [String: String]) -> Bool {
        // Web pages can reach localhost too: refuse anything a browser sent from a site.
        if let origin = headers["origin"], !origin.hasPrefix("http://127.0.0.1"), !origin.hasPrefix("http://localhost") {
            return false
        }
        return headers["authorization"] == "Bearer \(token)"
    }

    /// Answers one JSON-RPC message; nil for notifications.
    fileprivate func handle(_ message: [String: Any]) async -> [String: Any]? {
        guard let method = message["method"] as? String else { return nil }
        let id = message["id"]
        guard id != nil else { return nil } // notifications/initialized and friends need no answer
        let params = message["params"] as? [String: Any] ?? [:]
        func reply(_ result: [String: Any]) -> [String: Any] { ["jsonrpc": "2.0", "id": id!, "result": result] }
        func failure(_ code: Int, _ text: String) -> [String: Any] {
            ["jsonrpc": "2.0", "id": id!, "error": ["code": code, "message": text]]
        }
        switch method {
        case "initialize":
            let asked = params["protocolVersion"] as? String ?? ""
            let name = (params["clientInfo"] as? [String: Any])?["name"] as? String
            if let name { clients[Self.friendlyName(name)] = Date() }
            return reply([
                "protocolVersion": Self.protocolVersions.contains(asked) ? asked : Self.protocolVersions[1],
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "peek", "title": "Peek", "version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"],
                "instructions": """
                Peek is the user's web browser. Use these tools to see their open tabs, read pages, open \
                links for them and look at what they see. Tabs are named by `id` from list_tabs. Prefer \
                opening a new tab over navigating a tab the user is using.
                """,
            ])
        case "ping":
            return reply([:])
        case "tools/list":
            return reply(["tools": PeekTools.definitions])
        case "tools/call":
            guard let name = params["name"] as? String else { return failure(-32602, "Missing tool name") }
            touch(from: message)
            let result = await PeekTools.call(name, arguments: params["arguments"] as? [String: Any] ?? [:],
                                              client: clientNames.first ?? "An agent")
            return reply(result)
        default:
            return failure(-32601, "Peek doesn't support \(method)")
        }
    }

    private func touch(from message: [String: Any]) {
        for key in clients.keys { clients[key] = Date() }
    }

    static func friendlyName(_ raw: String) -> String {
        switch raw.lowercased() {
        case let n where n.contains("claude-code") || n == "claude code": return "Claude Code"
        case let n where n.contains("claude"): return "Claude"
        case let n where n.contains("codex"): return "Codex"
        case let n where n.contains("cursor"): return "Cursor"
        default: return raw
        }
    }
}

// MARK: - Tools

enum PeekTools {
    private static func tool(_ name: String, _ description: String, _ properties: [String: Any] = [:],
                             required: [String] = [], readOnly: Bool = false) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "required": required],
            "annotations": ["readOnlyHint": readOnly],
        ]
    }

    private static let tabID: [String: Any] = ["type": "string", "description": "A tab id from list_tabs. Omit for the tab the user is looking at."]

    static var definitions: [[String: Any]] {
        var list = [
            tool("list_tabs", "Lists the open tabs in Peek's windows (private windows excluded): id, title, URL, and whether each is active or pinned.", readOnly: true),
            tool("read_page", "Returns the readable text of a tab's page, with its title and URL.",
                 ["tab_id": tabID, "max_chars": ["type": "integer", "description": "Longest text to return (default 20000)."]], readOnly: true),
            tool("screenshot", "Captures what a tab shows on screen as a PNG. Works for tabs on screen (the active tab, or either side of a split).",
                 ["tab_id": tabID], readOnly: true),
            tool("open_tab", "Opens a URL in a new tab and returns its id.",
                 ["url": ["type": "string"], "background": ["type": "boolean", "description": "Open without switching to it (default false)."]],
                 required: ["url"]),
            tool("navigate", "Loads a URL in an existing tab.", ["tab_id": tabID, "url": ["type": "string"]], required: ["url"]),
            tool("activate_tab", "Brings a tab to the front.", ["tab_id": ["type": "string"]], required: ["tab_id"]),
            tool("close_tab", "Closes a tab.", ["tab_id": ["type": "string"]], required: ["tab_id"]),
            tool("search_history", "Searches the user's browsing history by words in the title or URL.",
                 ["query": ["type": "string"], "limit": ["type": "integer", "description": "Default 20."]],
                 required: ["query"], readOnly: true),
        ]
        if Prefs.mcpAllowScripts {
            list.append(tool("run_javascript",
                             "Runs JavaScript in a tab's page as the body of an async function and returns its result as JSON. Use `return`.",
                             ["tab_id": tabID, "code": ["type": "string"]], required: ["code"]))
        }
        return list
    }

    static func call(_ name: String, arguments a: [String: Any], client: String) async -> [String: Any] {
        do {
            return try await run(name, a, client: client)
        } catch let error as ToolError {
            return ["content": [["type": "text", "text": error.message]], "isError": true]
        } catch {
            return ["content": [["type": "text", "text": error.localizedDescription]], "isError": true]
        }
    }

    struct ToolError: Error { var message: String }

    private static func text(_ s: String) -> [String: Any] { ["content": [["type": "text", "text": s]]] }

    private static func json(_ value: Any) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return String(describing: value) }
        return String(decoding: data, as: UTF8.self)
    }

    private static var windows: [BrowserWindowController] { AppDelegate.shared.windows.filter { !$0.isPrivateWindow } }

    private static func find(_ id: Any?) throws -> (tab: Tab, window: BrowserWindowController) {
        if let id = id as? String, !id.isEmpty {
            for w in windows { if let t = w.tabs.first(where: { $0.agentID == id }) { return (t, w) } }
            throw ToolError(message: "No tab with id \(id). Call list_tabs for the current ids.")
        }
        let current = AppDelegate.shared.current.flatMap { $0.isPrivateWindow ? nil : $0 } ?? windows.last
        guard let current, let tab = current.activeTab else { throw ToolError(message: "Peek has no open tab.") }
        return (tab, current)
    }

    private static func url(_ value: Any?) throws -> URL {
        guard let raw = value as? String, let url = Browser.url(fromInput: raw),
              ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "") else {
            throw ToolError(message: "Give a web address, such as https://example.com.")
        }
        return url
    }

    private static func run(_ name: String, _ a: [String: Any], client: String) async throws -> [String: Any] {
        switch name {
        case "list_tabs":
            let active = AppDelegate.shared.current
            let list: [[String: Any]] = windows.enumerated().flatMap { index, w in
                w.tabs.map { t in
                    var entry: [String: Any] = ["id": t.agentID, "title": t.title, "url": t.url?.absoluteString ?? "",
                                                "window": index + 1]
                    if t === w.activeTab { entry["active"] = w === active ? true : "in its window" }
                    if t.isPinned { entry["pinned"] = true }
                    if t.isAsleep { entry["asleep"] = true }
                    return entry
                }
            }
            return text(json(list))

        case "read_page":
            let (tab, _) = try find(a["tab_id"])
            guard !tab.isPeekPage else { throw ToolError(message: "That tab shows one of Peek's own pages, not a web page.") }
            await load(tab)
            guard let result = try? await tab.webView.evaluateJavaScript(PageScripts.pageText, contentWorld: .defaultClient),
                  let page = result as? [String: Any] else { throw ToolError(message: "Couldn't read that page.") }
            let limit = max(500, a["max_chars"] as? Int ?? 20_000)
            var body = page["text"] as? String ?? ""
            if body.count > limit { body = String(body.prefix(limit)) + "\n\n[Cut at \(limit) characters.]" }
            return text("# \(page["title"] as? String ?? tab.title)\n\(page["url"] as? String ?? "")\n\n\(body)")

        case "screenshot":
            let (tab, _) = try find(a["tab_id"])
            guard tab.webView.window != nil, tab.webView.bounds.width > 10 else {
                throw ToolError(message: "That tab isn't on screen. Call activate_tab first.")
            }
            guard let image = try? await tab.webView.takeSnapshot(configuration: nil),
                  let png = pngData(image, maxWidth: 1400) else { throw ToolError(message: "Couldn't capture the page.") }
            return ["content": [["type": "image", "data": png.base64EncodedString(), "mimeType": "image/png"]]]

        case "open_tab":
            let target = try url(a["url"])
            let w = AppDelegate.shared.browsingWindow
            guard !w.isPrivateWindow else { throw ToolError(message: "Peek's front window is private.") }
            let background = a["background"] as? Bool ?? false
            let tab = w.openTab(url: target, activate: !background)
            w.announce("\(client) opened \(target.host.map(History.displayHost) ?? "a page")")
            return text(json(["id": tab.agentID, "url": target.absoluteString]))

        case "navigate":
            let target = try url(a["url"])
            let (tab, w) = try find(a["tab_id"])
            w.load(target, in: tab)
            w.announce("\(client) opened \(target.host.map(History.displayHost) ?? "a page")")
            return text(json(["id": tab.agentID, "url": target.absoluteString]))

        case "activate_tab":
            let (tab, w) = try find(a["tab_id"])
            w.select(tab)
            w.showWindow(nil)
            return text("Showing \(tab.title).")

        case "close_tab":
            let (tab, w) = try find(a["tab_id"])
            let title = tab.title
            w.closeTab(tab)
            w.announce("\(client) closed \(title)")
            return text("Closed \(title).")

        case "search_history":
            let words = (a["query"] as? String ?? "").lowercased().split(separator: " ")
            let limit = min(100, max(1, a["limit"] as? Int ?? 20))
            let matches = History.entries.filter { e in
                let hay = (e.title + " " + e.url.absoluteString).lowercased()
                return words.allSatisfy { hay.contains($0) }
            }.prefix(limit).map { e -> [String: Any] in
                ["title": e.title, "url": e.url.absoluteString, "visits": e.visits,
                 "last_visit": ISO8601DateFormatter().string(from: e.lastVisit)]
            }
            return text(json(Array(matches)))

        case "run_javascript" where Prefs.mcpAllowScripts:
            let (tab, w) = try find(a["tab_id"])
            guard let code = a["code"] as? String else { throw ToolError(message: "Missing code.") }
            await load(tab)
            do {
                let value = try await tab.webView.callAsyncJavaScript(code, arguments: [:], in: nil, contentWorld: .defaultClient)
                w.announce("\(client) ran a script on \(tab.host.map(History.displayHost) ?? "this page")")
                return text(value.map { json($0) } ?? "null")
            } catch {
                throw ToolError(message: "The script failed: \((error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription)")
            }

        default:
            throw ToolError(message: "Peek has no tool named \(name).")
        }
    }

    /// Wakes a sleeping or not-yet-loaded tab and waits (up to 15 seconds) for its page to load.
    private static func load(_ tab: Tab) async {
        if tab.webView.url == nil { tab.wake() }
        for _ in 0..<150 {
            if !tab.webView.isLoading && tab.webView.url != nil { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private static func pngData(_ image: NSImage, maxWidth: CGFloat) -> Data? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, maxWidth / CGFloat(cg.width))
        let width = Int(CGFloat(cg.width) * scale), height = Int(CGFloat(cg.height) * scale)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .png, properties: [:])
    }
}

// MARK: - HTTP

/// One HTTP exchange: reads a request, answers it, closes. MCP's Streamable HTTP transport, with plain
/// JSON replies (no event streams: Peek's tools answer in one go).
private final class HTTPConnection {
    private let connection: NWConnection
    private var buffer = Data()
    private static var retained: [ObjectIdentifier: HTTPConnection] = [:]

    init(_ connection: NWConnection) { self.connection = connection }

    func start() {
        Self.retained[ObjectIdentifier(self)] = self
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                if case .failed = state { self?.finish() }
                if case .cancelled = state { self?.finish() }
            }
        }
        connection.start(queue: .main)
        receive()
    }

    private func finish() {
        Self.retained[ObjectIdentifier(self)] = nil
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let data { self.buffer.append(data) }
                if self.tryHandle() { return }
                if complete || error != nil || self.buffer.count > 8 << 20 { self.connection.cancel(); return }
                self.receive()
            }
        }
    }

    /// Handles the request once all of it has arrived; false while more is expected.
    private func tryHandle() -> Bool {
        guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return false }
        let head = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).split(separator: "\r\n")
        guard let requestLine = head.first else { respond(400, nil); return true }
        let parts = requestLine.split(separator: " ")
        let method = parts.first.map(String.init) ?? ""
        let path = parts.count > 1 ? String(parts[1]) : ""
        var headers: [String: String] = [:]
        for line in head.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        let body = buffer[end.upperBound...]
        guard body.count >= length else { return false }

        guard path == "/mcp" || path.hasPrefix("/mcp?") else { respond(404, nil); return true }
        guard PeekMCP.shared.authorized(headers) else { respond(401, nil); return true }
        switch method {
        case "POST": break
        case "DELETE": respond(200, nil); return true
        default: respond(405, nil, extra: ["Allow": "POST, DELETE"]); return true
        }
        let payload = try? JSONSerialization.jsonObject(with: Data(body.prefix(length)))
        let messages: [[String: Any]]
        if let one = payload as? [String: Any] { messages = [one] }
        else if let many = payload as? [[String: Any]] { messages = many }
        else {
            respond(400, ["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
            return true
        }
        let batch = payload is [Any]
        Task { @MainActor in
            var replies: [[String: Any]] = []
            for m in messages { if let r = await PeekMCP.shared.handle(m) { replies.append(r) } }
            if replies.isEmpty { self.respond(202, nil) }
            else { self.respond(200, batch ? replies : replies[0]) }
        }
        return true
    }

    private func respond(_ status: Int, _ json: Any?, extra: [String: String] = [:]) {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found",
                      405: "Method Not Allowed"][status] ?? "Error"
        let body = json.flatMap { try? JSONSerialization.data(withJSONObject: $0) } ?? Data()
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        if !body.isEmpty { head += "Content-Type: application/json\r\n" }
        for (k, v) in extra { head += "\(k): \(v)\r\n" }
        head += "\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { [weak self] _ in
            MainActor.assumeIsolated { self?.connection.cancel() }
        })
    }
}

// MARK: - stdio bridge

/// `Peek --mcp`: what agents launch. Relays MCP messages between the agent's stdin/stdout and the Peek
/// app, opening Peek in the background if it isn't running.
nonisolated enum PeekMCPBridge {
    static func run() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let reply = forward(Data(trimmed.utf8))
            if let reply, !reply.isEmpty {
                FileHandle.standardOutput.write(reply)
                FileHandle.standardOutput.write(Data("\n".utf8))
            }
        }
        exit(0)
    }

    private struct Config { var url: URL; var token: String }

    private static func config() -> Config? {
        let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Peek/mcp.json")
        guard let data = try? Data(contentsOf: file),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let raw = obj["url"] as? String, let url = URL(string: raw), let token = obj["token"] as? String else { return nil }
        return Config(url: url, token: token)
    }

    nonisolated(unsafe) private static var launched = false

    /// Peek's config, opening Peek (without bringing it forward) and waiting a few seconds if needed.
    private static func waitForPeek() -> Config? {
        if let c = config() { return c }
        if !launched {
            launched = true
            let app = Bundle.main.bundleURL
            if app.pathExtension == "app" {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                task.arguments = ["-g", "-j", app.path]
                try? task.run()
            }
        }
        for _ in 0..<40 {
            usleep(250_000)
            if let c = config() { return c }
        }
        return nil
    }

    private static func forward(_ body: Data) -> Data? {
        let message = try? JSONSerialization.jsonObject(with: body)
        guard let config = waitForPeek() else {
            return errorReply(to: message, "Peek MCP is off. Turn it on in Peek › Settings › AI (Let agents use Peek).")
        }
        var request = URLRequest(url: config.url, timeoutInterval: 60)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        let box = ReplyBox()
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: request) { data, response, error in
            box.data = data
            box.status = (response as? HTTPURLResponse)?.statusCode ?? 0
            done.signal()
        }.resume()
        done.wait()
        if box.status == 200 { return box.data }
        if box.status == 202 { return nil }
        return errorReply(to: message, box.status == 0
            ? "Peek isn't answering. Open Peek and check that Settings › AI › Let agents use Peek is on."
            : "Peek refused the request (\(box.status)).")
    }

    private final class ReplyBox: @unchecked Sendable { var data: Data?; var status = 0 }

    private static func errorReply(to message: Any?, _ text: String) -> Data? {
        guard let dict = message as? [String: Any], let id = dict["id"] else { return nil }
        let reply: [String: Any] = ["jsonrpc": "2.0", "id": id, "error": ["code": -32000, "message": text]]
        return try? JSONSerialization.data(withJSONObject: reply)
    }
}
