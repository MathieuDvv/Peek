import Observation
import UIKit
import WebKit

/// One tab on the phone. It can be linked to a tab on the Mac (`macID`), which is what following and
/// leading move together.
@Observable
final class PageTab: NSObject, Identifiable {
    let id: UUID
    @ObservationIgnored let webView: WKWebView
    @ObservationIgnored var appliedRuleLists: [WKContentRuleList] = []
    private var privateBlockerExceptions: Set<String> = []

    func bypassesBlocker(for host: String) -> Bool {
        isPrivate ? privateBlockerExceptions.contains(host) : MobileBlockerPreferences.blockerAllowlist.contains(host)
    }

    func toggleBlocker(for url: URL) {
        guard let host = url.host?.lowercased(), self.url?.host?.lowercased() == host else { return }
        let wasBypassed = bypassesBlocker(for: host)
        if isPrivate {
            if wasBypassed { privateBlockerExceptions.remove(host) }
            else { privateBlockerExceptions.insert(host) }
        } else {
            if wasBypassed { MobileBlockerPreferences.blockerAllowlist.remove(host) }
            else { MobileBlockerPreferences.blockerAllowlist.insert(host) }
            ContentBlocker.shared.reapplyAll()
        }
        ContentBlocker.shared.prepare(self, for: url)
        if webView.reload() == nil { load(url) }
    }
    /// Private: its cookies and storage live in memory only, it leaves no history, and it never syncs.
    let isPrivate: Bool

    private(set) var title = "New Tab" { didSet { if oldValue != title { onStateChanged?() } } }
    private(set) var url: URL? { didSet { if oldValue != url { onStateChanged?() } } }
    @ObservationIgnored var onStateChanged: (() -> Void)?
    @ObservationIgnored private var restoredURL: URL?
    private(set) var color: UIColor?
    private(set) var progress: Double = 0
    private(set) var isLoading = false
    private(set) var canGoBack = false
    /// The bar shrinks to a sliver while you read down the page, and comes back when you scroll up.
    var barCollapsed = false
    @ObservationIgnored private var lastOffset: CGFloat = 0
    /// A picture of the page for the tab switcher, taken when you leave it.
    private(set) var snapshot: UIImage?

    /// The Mac tab this one mirrors, if any.
    var macID: String?
    /// The Mac address this tab last loaded to follow, so a redirect to a mobile site doesn't reload it again.
    @ObservationIgnored var followedURL: URL?

    /// The person scrolled the page (not the Mac).
    @ObservationIgnored var onUserScroll: (() -> Void)?
    /// The person tapped a link, leaving the page the Mac has.
    @ObservationIgnored var onUserNavigated: (() -> Void)?

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var pendingScroll: ScrollSpot?

    /// Private tabs share one store that only lives in memory, and is gone when the app quits.
    private static let privateStore = WKWebsiteDataStore.nonPersistent()

    // Some mobile sites need Safari's browser tokens in addition to the WebKit engine token.
    private static let mobileBrowserUserAgentSuffix: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "Version/\(version.majorVersion).\(version.minorVersion) Mobile/15E148 Safari/604.1"
    }()

    init(url: URL? = nil, isPrivate: Bool = false, id: UUID = UUID(),
         restoredURL: URL? = nil, restoredTitle: String? = nil) {
        self.id = id
        self.isPrivate = isPrivate
        let config = WKWebViewConfiguration()
        if !isPrivate { config.webExtensionController = MobileExtensions.shared.controller }
        config.websiteDataStore = isPrivate ? Self.privateStore : .default()
        config.allowsInlineMediaPlayback = true
        config.applicationNameForUserAgent = Self.mobileBrowserUserAgentSuffix
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: Self.colorScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        controller.addUserScript(WKUserScript(source: ScrollSpot.helpers, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: .defaultClient))
        config.userContentController = controller
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        controller.add(WeakHandler(self), name: "peekColor")
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.isInspectable = true
        // Full screen: the page scrolls under the status bar and the bar; insets keep its ends reachable.
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        webView.isOpaque = false
        observe()
        if let restoredTitle { title = restoredTitle }
        self.restoredURL = restoredURL
        self.url = restoredURL
        if let url { load(url) }
    }

    private func observe() {
        observations = [
            webView.observe(\.title) { [weak self] web, _ in
                MainActor.assumeIsolated { if let t = web.title, !t.isEmpty { self?.title = t } }
            },
            webView.observe(\.url) { [weak self] web, _ in
                MainActor.assumeIsolated { if let u = web.url { self?.url = u } }
            },
            webView.observe(\.estimatedProgress) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.progress = web.estimatedProgress }
            },
            webView.observe(\.canGoBack) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.canGoBack = web.canGoBack }
            },
            webView.observe(\.isLoading) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.isLoading = web.isLoading }
            },
            webView.scrollView.observe(\.contentOffset) { [weak self] scrollView, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let y = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
                    defer { self.lastOffset = y }
                    if y < 20 { if self.barCollapsed { self.barCollapsed = false }; return }
                    guard scrollView.isTracking || scrollView.isDecelerating else { return }
                    let delta = y - self.lastOffset
                    if delta > 6, !self.barCollapsed, Settings.shrinkNotch { self.barCollapsed = true }
                    if delta < -10, self.barCollapsed { self.barCollapsed = false }
                    self.onUserScroll?()
                }
            },
        ]
    }

    func resumeRestoredPage() {
        if let restoredURL { load(restoredURL) }
    }

    func load(_ url: URL) {
        restoredURL = nil
        self.url = url
        if title == "New Tab" { title = url.displayHost }
        color = nil
        ContentBlocker.shared.prepare(self, for: url)
        webView.load(URLRequest(url: url))
    }

    func takeSnapshot() async {
        guard url != nil, webView.bounds.width > 10 else { return }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 360
        if let image = try? await webView.takeSnapshot(configuration: config) { snapshot = image }
    }

    // MARK: Scroll

    private var scrollRange: (top: CGFloat, length: CGFloat) {
        let sv = webView.scrollView
        let inset = sv.adjustedContentInset
        return (-inset.top, max(0, sv.contentSize.height + inset.top + inset.bottom - sv.bounds.height))
    }

    var scrollFraction: Double {
        let range = scrollRange
        guard range.length > 1 else { return 0 }
        return min(1, max(0, Double((webView.scrollView.contentOffset.y - range.top) / range.length)))
    }

    /// Where the screen is on the page, anchored to the text at its top.
    func readSpot() async -> ScrollSpot? {
        let value = try? await webView.evaluateJavaScript("\(ScrollSpot.helpers)\nwindow.__peekSync.read()",
                                                           in: nil, contentWorld: .defaultClient)
        return ScrollSpot(json: value) ?? ScrollSpot(y: scrollFraction)
    }

    /// Moves the page to where the Mac is, gliding so a stream of updates reads as one smooth scroll.
    func apply(_ spot: ScrollSpot) {
        let sv = webView.scrollView
        guard !sv.isTracking, !sv.isDecelerating else { return }
        guard !isLoading || scrollRange.length > 1, scrollRange.length > 1 else { pendingScroll = spot; return }
        pendingScroll = nil
        let js = "\(ScrollSpot.helpers)\nwindow.__peekSync.target(\(spot.anchorJSON), \(spot.y))"
        Task {
            let result = try? await webView.evaluateJavaScript(js, in: nil, contentWorld: .defaultClient)
            let range = scrollRange
            let target: CGFloat
            if let d = result as? [String: Any], let top = (d["top"] as? NSNumber)?.doubleValue {
                target = min(range.top + range.length, range.top + CGFloat(top) * sv.zoomScale)
            } else {
                target = range.top + CGFloat(spot.y) * range.length
            }
            guard !sv.isTracking, abs(sv.contentOffset.y - target) > 0.5 else { return }
            UIView.animate(withDuration: 0.16, delay: 0, options: [.curveLinear, .beginFromCurrentState, .allowUserInteraction]) {
                sv.contentOffset.y = target
            }
        }
    }

    /// The page's text for Ask: what you'd read, plus anything you selected.
    func pageForAsk() async -> [String: Any]? {
        let js = """
        (() => {
          // The whole article, collapsed sections included (mobile sites fold them away, and innerText
          // skips what's hidden), without scripts, styles or navigation.
          const root = (document.querySelector('main, article, [role=main]') || document.body);
          if (!root) return { title: document.title, url: location.href, text: '' };
          const copy = root.cloneNode(true);
          copy.querySelectorAll('script, style, noscript, template, svg, nav, footer').forEach(e => e.remove());
          const text = copy.textContent.replace(/[ \\t]+/g, ' ').replace(/\\s*\\n\\s*/g, '\\n').trim();
          return { title: document.title, url: location.href, selection: String(getSelection() || ''),
                   text: text.slice(0, 200000) };
        })()
        """
        return try? await webView.evaluateJavaScript(js, in: nil, contentWorld: .defaultClient) as? [String: Any]
    }

    // MARK: Page color

    fileprivate func colorChanged(_ raw: String, for pageURL: String) {
        guard pageURL == webView.url?.absoluteString else { return }
        color = UIColor.css(raw)
    }

    /// The color for the bars: the page's theme-color, or whatever paints the top of the page.
    private static let colorScript = """
    (() => {
      const solid = c => c && c !== 'transparent' && !/rgba\\([^)]*,\\s*0(\\.0+)?\\)$/.test(c);
      function pick() {
        let c = '';
        const metas = [...document.querySelectorAll('meta[name="theme-color"]')]
          .filter(m => !m.media || matchMedia(m.media).matches);
        if (metas.length) c = metas[0].content;
        if (!c) {
          let e = document.elementFromPoint(innerWidth / 2, 4);
          while (e && !c) { const b = getComputedStyle(e).backgroundColor; if (solid(b)) c = b; e = e.parentElement; }
        }
        if (!c && document.body) { const b = getComputedStyle(document.body).backgroundColor; if (solid(b)) c = b; }
        webkit.messageHandlers.peekColor.postMessage({ color: c || '#ffffff', url: location.href });
      }
      pick(); addEventListener('load', pick); setTimeout(pick, 700); setTimeout(pick, 2000);
    })();
    """
}

extension PageTab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        if action.targetFrame?.isMainFrame ?? true {
            ContentBlocker.shared.prepare(self, for: action.request.url)
            if action.navigationType == .linkActivated { onUserNavigated?() }
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let spot = pendingScroll else { return }
        // Pages keep growing a little after load (images, fonts): place it now and again shortly.
        apply(spot)
        Task { try? await Task.sleep(for: .milliseconds(600)); self.apply(spot) }
    }
}

/// WKUserContentController keeps its handlers: this keeps the tab out of that cycle.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var tab: PageTab?
    init(_ tab: PageTab) { self.tab = tab }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: String] else { return }
        tab?.colorChanged(body["color"] ?? "", for: body["url"] ?? "")
    }
}
