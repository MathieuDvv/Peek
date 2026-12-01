import AppKit
import WebKit

/// Where Peek Inspect sits in the pane, and how big it was last time.
enum InspectPrefs {
    private static let d = UserDefaults.standard

    enum Dock: String { case bottom, right }

    static var dock: Dock {
        get { d.string(forKey: "inspectDock").flatMap(Dock.init(rawValue:)) ?? .bottom }
        set { d.set(newValue.rawValue, forKey: "inspectDock") }
    }
    static var height: CGFloat {
        get { d.object(forKey: "inspectHeight") == nil ? 300 : CGFloat(d.double(forKey: "inspectHeight")) }
        set { d.set(Double(newValue), forKey: "inspectHeight") }
    }
    static var width: CGFloat {
        get { d.object(forKey: "inspectWidth") == nil ? 460 : CGFloat(d.double(forKey: "inspectWidth")) }
        set { d.set(Double(newValue), forKey: "inspectWidth") }
    }
    static var lastPanel: String {
        get { d.string(forKey: "inspectPanel") ?? "console" }
        set { d.set(newValue, forKey: "inspectPanel") }
    }
    /// What was typed into the console, newest last, shared by every tab.
    static var history: [String] {
        get { d.stringArray(forKey: "inspectHistory") ?? [] }
        set { d.set(Array(newValue.suffix(100)), forKey: "inspectHistory") }
    }
}

/// Peek Inspect for one tab: the panel's web view, the bridge between it and the page, and device mode.
///
/// The probe (`DevToolsProbe`) is added to the tab's content controller the first time Inspect opens in
/// that tab, so pages nobody inspects never run it. While Inspect is closed the probe stays quiet and only
/// keeps the latest console lines.
final class DevToolsSession: NSObject {
    private(set) weak var tab: Tab?
    let view: DevToolsView
    private(set) var isOpen = false
    /// Device mode: the page is shown at a device's size in the pane. Independent of the panel.
    private(set) var device: DeviceProfile?
    var deviceSize: CGSize = .zero
    var deviceLandscape = false
    /// Light or dark forced on the page (prefers-color-scheme); nil follows Peek.
    var colorScheme: NSAppearance.Name? { didSet { applyAppearance() } }

    private var panelReady = false
    private var pendingScripts: [(String, [String: Any])] = []
    private weak var boundWebView: WKWebView?
    private var lastConnection: (web: Bool, url: URL?)?
    private var userZoom: CGFloat = 1

    var dock: InspectPrefs.Dock { InspectPrefs.dock }

    init(tab: Tab) {
        self.tab = tab
        view = DevToolsView()
        super.init()
        view.session = self
    }

    var panelWebView: WKWebView { view.webView }

    // MARK: Opening and closing

    func open(panel: String? = nil) {
        guard !isOpen else { if let panel { send("DT.show(p)", ["p": panel]) }; return }
        isOpen = true
        view.loadIfNeeded(handler: PanelHandler(self))
        bind()
        if let panel { send("DT.show(p)", ["p": panel]) }
        refreshConnection(force: true)
        tab?.window?.inspectDidChange(for: tab)
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        runInPage("window.__peekInspect && window.__peekInspect.detach()")
        send("DT.disconnected()")
        lastConnection = nil
        if let tab, let window = tab.window {
            window.inspectDidChange(for: tab)
            window.focusActivePane()
        }
    }

    func toggle() { isOpen ? close() : open() }

    func setDock(_ dock: InspectPrefs.Dock) {
        InspectPrefs.dock = dock
        send("DT.state(s)", ["s": ["dock": dock.rawValue]])
        tab?.window?.inspectDockDidChange()
    }

    // MARK: Device mode

    func setDevice(_ profile: DeviceProfile?) {
        if device == nil, profile != nil { userZoom = tab?.webView.pageZoom ?? 1 }
        device = profile
        if let profile {
            deviceSize = profile.size
            if deviceLandscape, profile.kind != .desktop { deviceSize = CGSize(width: profile.size.height, height: profile.size.width) }
            if profile.kind == .desktop { deviceLandscape = false }
        } else {
            tab?.webView.pageZoom = userZoom
            colorScheme = nil
        }
        applyUserAgent(reloadIfChanged: true)
        send("DT.state(s)", ["s": ["device": profile != nil]])
        if let tab { tab.window?.inspectDidChange(for: tab) }
    }

    func rotate() {
        guard let device, device.kind != .desktop else { return }
        deviceLandscape.toggle()
        deviceSize = CGSize(width: deviceSize.height, height: deviceSize.width)
        if let tab { tab.window?.inspectDidChange(for: tab) }
    }

    /// The device bar's drag handles: any size, keeping the device's name only while it matches.
    func resizeDevice(to size: CGSize) {
        deviceSize = CGSize(width: max(220, size.width.rounded()), height: max(240, size.height.rounded()))
        if device?.size != deviceSize && device.map({ CGSize(width: $0.size.height, height: $0.size.width) }) != deviceSize {
            device = .responsive(mobile: device?.mobile ?? false)
        }
    }

    /// Phones and tablets get their own user agent, so sites send their mobile layout. Changing it reloads.
    private func applyUserAgent(reloadIfChanged: Bool) {
        guard let webView = tab?.webView else { return }
        let agent = device?.userAgent
        guard (webView.customUserAgent ?? "") != (agent ?? "") else { return }
        webView.customUserAgent = agent
        if reloadIfChanged, webView.url != nil { webView.reload() }
    }

    private func applyAppearance() {
        tab?.webView.appearance = colorScheme.flatMap(NSAppearance.init(named:))
    }

    // MARK: Binding to the page

    /// Makes sure the tab's current web view carries the probe (a sleeping tab gets a fresh one).
    func bind() {
        guard let webView = tab?.webView else { return }
        let fresh = boundWebView !== webView
        boundWebView = webView
        ProbeHandler.shared.install(in: webView.configuration.userContentController)
        if fresh {
            if device != nil { applyUserAgent(reloadIfChanged: false) }
            applyAppearance()
            if webView.url != nil { webView.evaluateJavaScript(DevToolsProbe.source, in: nil, in: .page, completionHandler: nil) }
        }
    }

    /// Tells the panel which page it is looking at, when that changes: a web page, or nothing to inspect.
    func refreshConnection(force: Bool = false) {
        guard isOpen, let tab else { return }
        bind()
        let web = tab.isWebPage
        let url = tab.webView.url
        if !force, let last = lastConnection, last.web == web, last.url == url || web { return }
        let late = lastConnection == nil || lastConnection?.url != url
        lastConnection = (web, url)
        send("DT.connected(info)", ["info": ["web": web, "late": late && tab.webView.url != nil && !tab.webView.isLoading]])
    }

    // MARK: Page → panel

    func pageEvents(_ events: [Any]) {
        guard isOpen else {
            // The page booted while Inspect is closed: tell it to stay quiet.
            runInPage("window.__peekInspect && window.__peekInspect.detach()")
            return
        }
        if events.contains(where: { ($0 as? [String: Any])?["k"] as? String == "boot" }) {
            lastConnection = (true, tab?.webView.url)
        }
        send("DT.receive(events)", ["events": events])
    }

    /// Runs a call on the panel once it has loaded.
    func send(_ script: String, _ args: [String: Any] = [:]) {
        guard panelReady else { pendingScripts.append((script, args)); return }
        panelWebView.callAsyncJavaScript(script, arguments: args, in: nil, in: .page, completionHandler: nil)
    }

    private func runInPage(_ script: String) {
        tab?.webView.evaluateJavaScript(script, in: nil, in: .page, completionHandler: nil)
    }

    // MARK: Panel → Peek

    fileprivate func handle(_ body: [String: Any], reply: @escaping (Any?, String?) -> Void) {
        guard let cmd = body["cmd"] as? String else { reply(nil, nil); return }
        switch cmd {
        case "ready":
            panelReady = true
            send("DT.state(s)", ["s": ["dock": dock.rawValue, "device": device != nil, "history": InspectPrefs.history, "tab": InspectPrefs.lastPanel]])
            let queued = pendingScripts
            pendingScripts = []
            for (script, args) in queued {
                panelWebView.callAsyncJavaScript(script, arguments: args, in: nil, in: .page, completionHandler: nil)
            }
            reply(nil, nil)
        case "call":
            callProbe(body["fn"] as? String ?? "", args: body["args"] as? [Any] ?? [], retry: true, reply: reply)
        case "eval":
            evaluate(body["code"] as? String ?? "", reply: reply)
        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(body["text"] as? String ?? "", forType: .string)
            reply(true, nil)
        case "open":
            if let s = body["url"] as? String, let url = URL(string: s), let tab, let window = tab.window {
                _ = window.openTab(url: url, activate: true, after: tab, groupWithSource: true)
            }
            reply(nil, nil)
        case "reload":
            tab?.webView.reload()
            reply(nil, nil)
        case "dock":
            setDock(dock == .bottom ? .right : .bottom)
            reply(nil, nil)
        case "close":
            close()
            reply(nil, nil)
        case "device":
            tab?.window?.toggleDeviceMode()
            reply(nil, nil)
        case "memory":
            reply(["bytes": tab?.memoryFootprint ?? 0], nil)
        case "cookies":
            cookies(reply: reply)
        case "deleteCookie":
            deleteCookie(body, reply: reply)
        case "history":
            if let code = body["code"] as? String {
                var h = InspectPrefs.history.filter { $0 != code }
                h.append(code)
                InspectPrefs.history = h
            }
            reply(nil, nil)
        case "tab":
            if let t = body["tab"] as? String { InspectPrefs.lastPanel = t }
            reply(nil, nil)
        case "focusPage":
            if let tab { tab.webView.window?.makeFirstResponder(tab.webView) }
            reply(nil, nil)
        case "focusPanel":
            panelWebView.window?.makeFirstResponder(panelWebView)
            reply(nil, nil)
        default:
            reply(nil, nil)
        }
    }

    /// Calls `window.__peekInspect[fn](...args)` in the page. If the page has no probe (it loaded before
    /// Inspect was installed, or Peek's script couldn't run yet), it is added and the call tried again.
    private func callProbe(_ fn: String, args: [Any], retry: Bool, reply: @escaping (Any?, String?) -> Void) {
        guard let webView = tab?.webView, tab?.isWebPage == true else { reply(nil, nil); return }
        let body = """
            const api = window.__peekInspect;
            if (!api) return { __missing: true };
            const f = api[fn];
            return typeof f === 'function' ? await f.apply(api, args) : null;
            """
        webView.callAsyncJavaScript(body, arguments: ["fn": fn, "args": args], in: nil, in: .page) { [weak self] result in
            switch result {
            case .success(let value):
                if (value as? [String: Any])?["__missing"] as? Bool == true {
                    guard retry else { reply(nil, nil); return }
                    webView.evaluateJavaScript(DevToolsProbe.source, in: nil, in: .page) { _ in
                        self?.callProbe(fn, args: args, retry: false, reply: reply)
                    }
                    return
                }
                reply(Self.plist(value), nil)
            case .failure:
                reply(nil, nil)
            }
        }
    }

    /// The console: runs what was typed in the page's own world, as an expression first (so `1 + 1` and
    /// `await fetch(...)` show their value), then as statements. Top-level `let x = …` becomes a global,
    /// so later lines can use it, as in other consoles. `$0`, `$`, `$$` and `copy()` exist only in here.
    private func evaluate(_ code: String, reply: @escaping (Any?, String?) -> Void) {
        guard let webView = tab?.webView, tab?.isWebPage == true else { reply(nil, nil); return }
        let source = Self.globalize(code)
        let helpers = """
            const __api = window.__peekInspect;
            const $0 = __api ? __api.selected() : undefined;
            const $ = typeof window.$ === 'function' ? window.$ : ((s, r) => (r || document).querySelector(s));
            const $$ = (s, r) => [...(r || document).querySelectorAll(s)];
            const copy = (v) => { __api && __api.copyValue(v); };
            const __done = (v) => __api ? __api.result(v) : { t: 'string', v: String(v) };
            const __fail = (e) => __api ? __api.error(e) : { thrown: true, v: { t: 'string', v: String(e) } };
            """
        var bodies = ["\(helpers)\ntry { return __done(await (async () => (\n\(source)\n))()); } catch (__e) { return __fail(__e); }"]
        if let split = Self.lastExpression(source) {
            bodies.append("\(helpers)\ntry { return __done(await (async () => {\n\(split.statements)\nreturn (\n\(split.expression)\n);\n})()); } catch (__e) { return __fail(__e); }")
        }
        bodies.append("\(helpers)\ntry { return __done(await (async () => {\n\(source)\n})()); } catch (__e) { return __fail(__e); }")

        func attempt(_ i: Int) {
            webView.callAsyncJavaScript(bodies[i], arguments: [:], in: nil, in: .page) { result in
                switch result {
                case .success(let value):
                    reply(Self.plist(value) ?? ["t": "undefined"], nil)
                case .failure(let error):
                    if i + 1 < bodies.count { attempt(i + 1); return }
                    let message = (error as NSError).userInfo["WKJavaScriptExceptionMessage"] as? String ?? error.localizedDescription
                    reply(["syntax": message.replacingOccurrences(of: "SyntaxError: ", with: "")], nil)
                }
            }
        }
        attempt(0)
    }

    /// `let x = 1` / `const f = …` / `function f() {}` / `class C {}` at the start of a line → globals.
    static func globalize(_ code: String) -> String {
        var out = code
        let patterns: [(String, String)] = [
            (#"(?m)^(\s*)(?:let|const|var)\s+([A-Za-z_$][\w$]*)\s*="#, "$1globalThis.$2 ="),
            (#"(?m)^(\s*)(async\s+)?function\s*(\*?)\s*([A-Za-z_$][\w$]*)\s*\("#, "$1globalThis.$4 = $2function$3 $4("),
            (#"(?m)^(\s*)class\s+([A-Za-z_$][\w$]*)"#, "$1globalThis.$2 = class $2"),
        ]
        // Only at the top level: an indented declaration is inside a block, leave it alone.
        for (pattern, template) in patterns {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(out.startIndex..., in: out)
            var result = ""
            var last = out.startIndex
            for match in re.matches(in: out, range: range) {
                guard let r = Range(match.range, in: out),
                      let indent = Range(match.range(at: 1), in: out), out[indent].isEmpty else { continue }
                result += out[last..<r.lowerBound]
                result += re.replacementString(for: match, in: out, offset: 0, template: template)
                last = r.upperBound
            }
            result += out[last...]
            out = result
        }
        return out
    }

    /// Splits "a; b; c" into statements and a final expression, so the console can show the last value.
    static func lastExpression(_ code: String) -> (statements: String, expression: String)? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: #";\s*$"#, with: "", options: .regularExpression)
        var depth = 0, inString: Character?, escaped = false, cut: String.Index?
        for i in trimmed.indices {
            let c = trimmed[i]
            if let q = inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == q { inString = nil }
                continue
            }
            switch c {
            case "\"", "'", "`": inString = c
            case "(", "[", "{": depth += 1
            case ")", "]", "}": depth -= 1
            case ";", "\n": if depth == 0 { cut = i }
            default: break
            }
        }
        guard let cut else { return nil }
        let expression = trimmed[trimmed.index(after: cut)...].trimmingCharacters(in: .whitespacesAndNewlines)
        let keywords = ["if", "for", "while", "do", "return", "let", "const", "var", "function", "class", "try", "switch", "}", "throw", "import", "export"]
        guard !expression.isEmpty, !keywords.contains(where: { expression.hasPrefix($0 + " ") || expression.hasPrefix($0 + "(") || expression == $0 || expression.hasPrefix("}") }) else { return nil }
        return (String(trimmed[...cut]), expression)
    }

    /// WebKit hands JavaScript objects back as Foundation values; anything else is dropped.
    private static func plist(_ value: Any?) -> Any? {
        switch value {
        case nil, is NSNull: return nil
        default: return value
        }
    }

    // MARK: Cookies

    private func cookieStore() -> WKHTTPCookieStore? { tab?.webView.configuration.websiteDataStore.httpCookieStore }

    private func matches(_ cookie: HTTPCookie, host: String) -> Bool {
        let domain = cookie.domain.hasPrefix(".") ? String(cookie.domain.dropFirst()) : cookie.domain
        return host == domain || host.hasSuffix("." + domain)
    }

    private func cookies(reply: @escaping (Any?, String?) -> Void) {
        guard let host = tab?.host, let store = cookieStore() else { reply(["cookies": []], nil); return }
        let formatter = ISO8601DateFormatter()
        store.getAllCookies { [weak self] all in
            guard let self else { return }
            let list: [[String: Any]] = all.filter { self.matches($0, host: host) }.sorted { $0.name < $1.name }.map { c in
                [
                    "name": c.name, "value": c.value, "domain": c.domain, "path": c.path,
                    "expires": c.expiresDate.map { formatter.string(from: $0) } ?? "",
                    "secure": c.isSecure, "httpOnly": c.isHTTPOnly, "session": c.isSessionOnly,
                    "sameSite": c.sameSitePolicy?.rawValue ?? "",
                ]
            }
            reply(["cookies": list], nil)
        }
    }

    private func deleteCookie(_ body: [String: Any], reply: @escaping (Any?, String?) -> Void) {
        guard let store = cookieStore(), let name = body["name"] as? String else { reply(false, nil); return }
        let domain = body["domain"] as? String, path = body["path"] as? String
        store.getAllCookies { all in
            let targets = all.filter { $0.name == name && $0.domain == domain && $0.path == path }
            guard !targets.isEmpty else { reply(false, nil); return }
            var left = targets.count
            for cookie in targets {
                store.delete(cookie) { left -= 1; if left == 0 { reply(true, nil) } }
            }
        }
    }

    // MARK: Elements from the page's context menu

    /// "Inspect Element": opens Inspect on the element under `point` (in CSS pixels).
    func inspectElement(at point: CGPoint) {
        open(panel: "elements")
        send("DT.inspectAt(x, y)", ["x": point.x, "y": point.y])
        panelWebView.window?.makeFirstResponder(panelWebView)
    }

    func startPicking() {
        open(panel: "elements")
        send("document.getElementById('b-pick').classList.contains('on') || document.getElementById('b-pick').click()")
    }

    func focusConsole() {
        open(panel: "console")
        send("DT.focusConsole()")
        panelWebView.window?.makeFirstResponder(panelWebView)
    }

    /// Takes the page as the device shows it, at its full size, onto the clipboard and into Downloads.
    func screenshot(completion: @escaping (URL?) -> Void) {
        guard let webView = tab?.webView else { completion(nil); return }
        let config = WKSnapshotConfiguration()
        if device != nil { config.snapshotWidth = NSNumber(value: Double(deviceSize.width)) }
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { completion(nil); return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let name = [self?.device?.name ?? "Page", self?.tab?.host ?? "", stamp.string(from: Date())]
                .filter { !$0.isEmpty }.joined(separator: " – ")
            let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
            let url = dir.appendingPathComponent(name.replacingOccurrences(of: "/", with: "-") + ".png")
            completion((try? png.write(to: url)) != nil ? url : nil)
        }
    }

    // MARK: Message handlers

    /// The panel's bridge. Weak, so the panel's content controller doesn't keep the session alive.
    final class PanelHandler: NSObject, WKScriptMessageHandlerWithReply {
        weak var session: DevToolsSession?
        init(_ session: DevToolsSession) { self.session = session }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage,
                                   replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void) {
            guard let session, let body = message.body as? [String: Any] else { replyHandler(nil, nil); return }
            session.handle(body) { value, error in replyHandler(value, error) }
        }
    }

    /// Receives the probe's batches from every inspected page and hands them to that tab's session.
    final class ProbeHandler: NSObject, WKScriptMessageHandler {
        static let shared = ProbeHandler()
        private let installed = NSHashTable<WKUserContentController>.weakObjects()

        func install(in controller: WKUserContentController) {
            guard !installed.contains(controller) else { return }
            installed.add(controller)
            controller.add(self, contentWorld: .page, name: DevToolsProbe.messageName)
            controller.addUserScript(WKUserScript(source: DevToolsProbe.source, injectionTime: .atDocumentStart,
                                                  forMainFrameOnly: true, in: .page))
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let tab = (message.webView as? PeekWebView)?.tab,
                  let session = tab.inspect, message.webView === tab.webView,
                  let events = (message.body as? [String: Any])?["events"] as? [Any] else { return }
            session.pageEvents(events)
        }
    }
}

/// Hosts the panel's web view with a grabber along its inner edge to resize it.
final class DevToolsView: NSView {
    weak var session: DevToolsSession?
    private(set) lazy var webView: WKWebView = {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.userContentController = WKUserContentController()
        let view = WKWebView(frame: bounds, configuration: config)
        view.setValue(false, forKey: "drawsBackground")
        view.isInspectable = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    private let grip = ResizeGrip()
    private var loaded = false
    /// The constraint the grip changes: the panel's height (docked at the bottom) or width (on the right).
    weak var sizeConstraint: NSLayoutConstraint?
    var onResize: ((CGFloat) -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        grip.owner = self
        grip.translatesAutoresizingMaskIntoConstraints = false
        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (Look.isDark(effectiveAppearance) ? Look.rgb(0x141416) : Look.rgb(0xfcfcfd)).cgColor
        }
        grip.needsDisplay = true
    }

    func loadIfNeeded(handler: WKScriptMessageHandlerWithReply) {
        guard !loaded else { return }
        loaded = true
        webView.configuration.userContentController.addScriptMessageHandler(handler, contentWorld: .page, name: "peek")
        addSubview(webView)
        addSubview(grip)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        webView.loadHTMLString(DevToolsPanelPage.html, baseURL: nil)
    }

    private var gripConstraints: [NSLayoutConstraint] = []

    /// Puts the grip on the edge facing the page.
    func setDock(_ dock: InspectPrefs.Dock) {
        NSLayoutConstraint.deactivate(gripConstraints)
        grip.vertical = dock == .right
        gripConstraints = dock == .bottom ? [
            grip.topAnchor.constraint(equalTo: topAnchor),
            grip.leadingAnchor.constraint(equalTo: leadingAnchor),
            grip.trailingAnchor.constraint(equalTo: trailingAnchor),
            grip.heightAnchor.constraint(equalToConstant: 5),
        ] : [
            grip.topAnchor.constraint(equalTo: topAnchor),
            grip.bottomAnchor.constraint(equalTo: bottomAnchor),
            grip.leadingAnchor.constraint(equalTo: leadingAnchor),
            grip.widthAnchor.constraint(equalToConstant: 5),
        ]
        if grip.superview != nil { NSLayoutConstraint.activate(gripConstraints) }
        grip.needsDisplay = true
    }

    /// The hairline between page and panel, and the area that resizes it.
    final class ResizeGrip: NSView {
        weak var owner: DevToolsView?
        var vertical = false { didSet { window?.invalidateCursorRects(for: self) } }
        private var start: (mouse: CGFloat, size: CGFloat)?

        override func draw(_ dirtyRect: NSRect) {
            NSColor.separatorColor.setFill()
            vertical ? NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
                : NSRect(x: 0, y: isFlipped ? 0 : bounds.height - 1, width: bounds.width, height: 1).fill()
        }

        override func resetCursorRects() { addCursorRect(bounds, cursor: vertical ? .resizeLeftRight : .resizeUpDown) }

        override func mouseDown(with event: NSEvent) {
            guard let size = owner?.sizeConstraint?.constant else { return }
            start = (vertical ? NSEvent.mouseLocation.x : NSEvent.mouseLocation.y, size)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, let owner else { return }
            let now = vertical ? NSEvent.mouseLocation.x : NSEvent.mouseLocation.y
            // Bottom dock: dragging up (larger y) grows it. Right dock: dragging left grows it.
            let delta = vertical ? start.mouse - now : now - start.mouse
            let size = max(vertical ? 280 : 120, start.size + delta)
            owner.sizeConstraint?.constant = size
            owner.onResize?(size)
        }

        override func mouseUp(with event: NSEvent) { start = nil }
    }
}
