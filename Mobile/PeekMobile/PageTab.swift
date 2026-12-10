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
    /// What paints the foot of the page (its footer, or the background there): the strip under the notch.
    private(set) var bottomColor: UIColor?
    private(set) var hasBottomOverlay = false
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
    /// The page opened a window (target=_blank, window.open, a sign-in popup): a tab built on WebKit's configuration.
    @ObservationIgnored var onOpenWindow: ((WKWebViewConfiguration, URL?) -> PageTab?)?
    /// The page closed its own window (window.close(), as sign-in popups do when they're done).
    @ObservationIgnored var onCloseRequested: (() -> Void)?
    /// A page was visited (for History).
    @ObservationIgnored var onVisited: ((URL, String) -> Void)?
    /// The tab that opened this one, to go back to when it closes itself.
    @ObservationIgnored var openerID: UUID?
    /// Served over HTTPS with nothing on it loaded insecurely.
    private(set) var isSecure = true

    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var pendingScroll: ScrollSpot?

    /// Private tabs share one store that only lives in memory, and is gone when the app quits.
    private static let privateStore = WKWebsiteDataStore.nonPersistent()

    // Some mobile sites need Safari's browser tokens in addition to the WebKit engine token.
    private static let mobileBrowserUserAgentSuffix: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return "Version/\(version.majorVersion).\(version.minorVersion) Mobile/15E148 Safari/604.1"
    }()

    /// `popup`: the configuration WebKit hands over for a window the page opens; the new tab must use it
    /// as is, so the page and its popup can talk to each other (sign-in windows, payment flows, captchas).
    init(url: URL? = nil, isPrivate: Bool = false, id: UUID = UUID(),
         restoredURL: URL? = nil, restoredTitle: String? = nil, popup: WKWebViewConfiguration? = nil, opening: URL? = nil) {
        self.id = id
        self.isPrivate = isPrivate
        webView = WKWebView(frame: .zero, configuration: popup ?? Self.configuration(isPrivate: isPrivate))
        super.init()
        Self.tabs.setObject(self, forKey: webView)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.allowsLinkPreview = true
        webView.isFindInteractionEnabled = true
        webView.isInspectable = true
        // Full screen: the page scrolls under the status bar and the bar; insets keep its ends reachable.
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        webView.isOpaque = false
        let refresh = UIRefreshControl()
        refresh.addTarget(self, action: #selector(pullToRefresh), for: .valueChanged)
        webView.scrollView.refreshControl = refresh
        observe()
        if let opening, opening.scheme != "about" { self.url = opening; title = opening.displayHost }
        if let restoredTitle { title = restoredTitle }
        self.restoredURL = restoredURL
        self.url = restoredURL
        if let url { load(url) }
    }

    /// Everything a page expects from a browser on iPhone, set up the way Safari does.
    private static func configuration(isPrivate: Bool) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        if !isPrivate { config.webExtensionController = MobileExtensions.shared.controller }
        config.websiteDataStore = isPrivate ? privateStore : .default()
        config.allowsInlineMediaPlayback = true
        config.allowsPictureInPictureMediaPlayback = true
        config.allowsAirPlayForMediaPlayback = true
        // Like Safari: muted video may play on its own, sound waits for a tap.
        config.mediaTypesRequiringUserActionForPlayback = .audio
        config.upgradeKnownHostsToHTTPS = true
        config.applicationNameForUserAgent = mobileBrowserUserAgentSuffix
        config.preferences.isElementFullscreenEnabled = true
        config.preferences.isFraudulentWebsiteWarningEnabled = true
        config.preferences.isTextInteractionEnabled = true
        config.defaultWebpagePreferences.preferredContentMode = .mobile
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let controller = WKUserContentController()
        // Peek's own scripts and their message handler live in Peek's own script world. A handler in the
        // page's world shows up as window.webkit.messageHandlers, which sites read as "embedded web view,
        // not a real browser" and answer with captchas or "this browser may not be secure".
        controller.addUserScript(WKUserScript(source: colorScript, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: .defaultClient))
        controller.addUserScript(WKUserScript(source: ScrollSpot.helpers, injectionTime: .atDocumentEnd,
                                              forMainFrameOnly: true, in: .defaultClient))
        controller.add(ColorHandler.shared, contentWorld: .defaultClient, name: "peekColor")
        config.userContentController = controller
        return config
    }

    /// Web view → its tab, for the shared message handler. Weak both ways.
    fileprivate static let tabs = NSMapTable<WKWebView, PageTab>.weakToWeakObjects()

    @objc private func pullToRefresh() {
        if webView.url == nil, let url { load(url) } else { webView.reload() }
        Task {
            try? await Task.sleep(for: .milliseconds(450))
            webView.scrollView.refreshControl?.endRefreshing()
        }
    }

    private func observe() {
        observations = [
            webView.observe(\.hasOnlySecureContent) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateSecurity() }
            },
            webView.observe(\.title) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    guard let self, let t = web.title, !t.isEmpty else { return }
                    self.title = t
                    if let u = web.url, !web.isLoading { self.onVisited?(u, t) }
                }
            },
            webView.observe(\.url) { [weak self] web, _ in
                MainActor.assumeIsolated {
                    guard let self, let u = web.url else { return }
                    self.url = u
                    self.updateSecurity()
                    // Pages that change address without loading (pushState) are visits too.
                    if !web.isLoading { self.onVisited?(u, web.title ?? "") }
                }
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
            webView.scrollView.observe(\.contentSize) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateUnderPage() }
            },
            webView.scrollView.observe(\.contentOffset) { [weak self] scrollView, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let y = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
                    defer { self.lastOffset = y }
                    self.updateUnderPage()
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

    fileprivate func updateSecurity() {
        // Judged on what the page actually shows (a link that became a download leaves nothing to judge).
        guard let url = webView.url else { if !isSecure { isSecure = true }; return }
        let scheme = url.scheme?.lowercased()
        let secure = scheme != "http" && (scheme != "https" || webView.isLoading || webView.hasOnlySecureContent)
        if secure != isSecure { isSecure = secure }
    }

    /// Opens the find bar over the page (Find on Page).
    func findOnPage() {
        webView.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    func resumeRestoredPage() {
        if let restoredURL { load(restoredURL) }
    }

    func load(_ url: URL) {
        restoredURL = nil
        self.url = url
        if title == "New Tab" { title = url.displayHost }
        color = nil
        bottomColor = nil
        hasBottomOverlay = false
        updateUnderPage()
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

    fileprivate func colorChanged(_ raw: String, bottom: String?, hasOverlay: Bool, for pageURL: String) {
        guard pageURL == webView.url?.absoluteString else { return }
        let top = UIColor.css(raw) ?? webView.themeColor
        if top != color { color = top }
        let foot = bottom.flatMap(UIColor.css) ?? top
        if foot != bottomColor { bottomColor = foot }
        if hasOverlay != hasBottomOverlay { hasBottomOverlay = hasOverlay }
        updateUnderPage()
    }

    /// Pulling past either end of the page shows the color of that end, not a gray void.
    private func updateUnderPage() {
        let scroll = webView.scrollView
        let end = scroll.contentSize.height - scroll.bounds.height
        let atBottom = scroll.contentSize.height > 0 &&
            scroll.contentOffset.y >= max(-scroll.adjustedContentInset.top, end) - 1
        let want = atBottom ? (bottomColor ?? color) : color
        guard webView.underPageBackgroundColor != want else { return }
        webView.underPageBackgroundColor = want
    }

    /// Sample the visible edges and detect bottom UI that can be covered by the notch.
    private static let colorScript = """
    (() => {
      const solid = c => c && c !== 'transparent' && !/rgba\\([^)]*,\\s*0(\\.0+)?\\)$/.test(c);
      const at = y => {
        let e = document.elementFromPoint(innerWidth / 2, y);
        while (e) { const b = getComputedStyle(e).backgroundColor; if (solid(b)) return b; e = e.parentElement; }
        return '';
      };
      const page = () => {
        for (const e of [document.body, document.documentElement]) {
          if (!e) continue;
          const b = getComputedStyle(e).backgroundColor; if (solid(b)) return b;
        }
        return '';
      };
      const bottomOverlay = () => {
        const viewport = window.visualViewport;
        const left = viewport?.offsetLeft ?? 0;
        const width = viewport?.width ?? innerWidth;
        const top = viewport?.offsetTop ?? 0;
        const bottom = top + (viewport?.height ?? innerHeight);
        for (const fraction of [0.25, 0.5, 0.75]) {
          for (const distance of [2, 20, 45]) {
            if (bottom - distance <= top) continue;
            let e = document.elementFromPoint(left + width * fraction, bottom - distance);
            while (e && e !== document.body && e !== document.documentElement) {
              const style = getComputedStyle(e);
              if ((style.position === 'fixed' || style.position === 'sticky') && style.bottom !== 'auto') {
                const rect = e.getBoundingClientRect();
                if (rect.top > top && rect.width >= width / 2 && rect.height >= 16 &&
                    style.opacity !== '0' && style.visibility === 'visible') return true;
              }
              e = e.parentElement;
            }
          }
        }
        return false;
      };
      let last = '';
      function pick() {
        const c = at(4) || page();
        const b = at(innerHeight - 3) || page();
        const overlay = bottomOverlay();
        const key = c + '|' + b + '|' + overlay + '|' + location.href;
        if (key === last) return;
        last = key;
        webkit.messageHandlers.peekColor.postMessage({ color: c, bottom: b, overlay, url: location.href });
      }
      pick(); addEventListener('load', pick); setTimeout(pick, 700); setTimeout(pick, 2000);
      let pending = 0;
      const schedule = () => {
        if (!pending) pending = setTimeout(() => { pending = 0; pick(); }, 120);
      };
      addEventListener('scroll', schedule, { passive: true, capture: true });
      addEventListener('resize', schedule);
      addEventListener('pageshow', () => { last = ''; schedule(); });
      document.addEventListener('transitionend', schedule);
      document.addEventListener('animationend', schedule);
      new MutationObserver(schedule).observe(document.documentElement, {
        subtree: true, childList: true, attributes: true,
        attributeFilter: ['class', 'style', 'hidden', 'open']
      });
    })();
    """
}

extension PageTab: WKNavigationDelegate {
    /// Schemes the page itself shows. Anything else (tel:, mailto:, maps:, app links) goes to iOS.
    private static let pageSchemes: Set<String> = ["http", "https", "about", "data", "blob", "file", "javascript", "webkit-extension"]

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        guard let target = action.request.url else { return (.allow, preferences) }
        if let scheme = target.scheme?.lowercased(), !Self.pageSchemes.contains(scheme) {
            // Only on a tap or a top-level redirect: a frame can't open apps on its own.
            if action.navigationType == .linkActivated || action.targetFrame?.isMainFrame != false {
                await UIApplication.shared.open(target)
            }
            return (.cancel, preferences)
        }
        if action.shouldPerformDownload { return (.download, preferences) }
        if action.targetFrame?.isMainFrame ?? true {
            ContentBlocker.shared.prepare(self, for: target)
            if action.navigationType == .linkActivated { onUserNavigated?() }
        }
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame else { return .allow }
        let disposition = (response.response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Disposition") ?? ""
        if !response.canShowMIMEType || disposition.lowercased().hasPrefix("attachment") { return .download }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = Downloads.shared
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = Downloads.shared
        // The link became a file, not a page: the tab stays on the page it had (or goes back to empty).
        if let shown = webView.url {
            url = shown
            title = webView.title.flatMap { $0.isEmpty ? nil : $0 } ?? shown.displayHost
        } else {
            url = nil
            title = "New Tab"
        }
        updateSecurity()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        hasBottomOverlay = false
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        updateSecurity()
        if let url = webView.url { onVisited?(url, webView.title ?? "") }
        guard let spot = pendingScroll else { return }
        // Pages keep growing a little after load (images, fonts): place it now and again shortly.
        apply(spot)
        Task { try? await Task.sleep(for: .milliseconds(600)); self.apply(spot) }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        showError(error, in: webView)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        let e = error as NSError
        // A page that started showing keeps what it has; only a failure to load at all gets the error page.
        guard e.code == NSURLErrorNotConnectedToInternet || e.code == NSURLErrorTimedOut else { return }
        showError(error, in: webView)
    }

    /// The tab's web content crashed or was evicted for memory: bring the page back, as Safari does.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if webView.url != nil { webView.reload() } else if let url { load(url) }
    }

    /// Sites behind a username and password (HTTP authentication) ask for it, like Safari's sign-in sheet.
    func webView(_ webView: WKWebView, respondTo challenge: URLAuthenticationChallenge)
        async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let method = challenge.protectionSpace.authenticationMethod
        guard [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest,
               NSURLAuthenticationMethodNTLM].contains(method), challenge.previousFailureCount < 3,
              let presenter = Self.presenter(for: webView) else { return (.performDefaultHandling, nil) }
        let host = challenge.protectionSpace.host
        let insecure = challenge.protectionSpace.receivesCredentialSecurely ? "" : "\nYour password will be sent unencrypted."
        return await withCheckedContinuation { done in
            let alert = UIAlertController(title: "Sign in to \(host)", message: "This site requires a username and password.\(insecure)",
                                          preferredStyle: .alert)
            alert.addTextField { $0.placeholder = "Username"; $0.textContentType = .username; $0.autocapitalizationType = .none }
            alert.addTextField { $0.placeholder = "Password"; $0.textContentType = .password; $0.isSecureTextEntry = true }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: (.cancelAuthenticationChallenge, nil)) })
            alert.addAction(UIAlertAction(title: "Sign In", style: .default) { _ in
                let user = alert.textFields?[0].text ?? "", password = alert.textFields?[1].text ?? ""
                done.resume(returning: (.useCredential, URLCredential(user: user, password: password, persistence: .forSession)))
            })
            presenter.present(alert, animated: true)
        }
    }

    private func showError(_ error: Error, in webView: WKWebView) {
        let e = error as NSError
        // Cancelled (another load took over), or handed to a download or another app: nothing went wrong.
        guard e.code != NSURLErrorCancelled, !(e.domain == "WebKitErrorDomain" && [102, 204].contains(e.code)) else { return }
        guard let failing = (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL) ?? webView.url ?? url else { return }
        let title: String
        switch e.code {
        case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost: title = "You’re offline"
        case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed: title = "Can’t find this site"
        case NSURLErrorTimedOut: title = "The site took too long to answer"
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateNotYetValid, NSURLErrorServerCertificateHasUnknownRoot,
             NSURLErrorClientCertificateRejected: title = "This connection isn’t private"
        default: title = "Can’t open this page"
        }
        func escape(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <meta name="theme-color" content="#1c1c1f"><title>\(escape(failing.displayHost))</title>
        <style>
        :root{color-scheme:dark}body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;
        background:#1c1c1f;color:#fff;font:16px -apple-system,system-ui;text-align:center}
        main{padding:32px;max-width:420px}h1{font:800 30px/1.1 -apple-system;font-stretch:condensed;text-transform:uppercase;margin:0 0 14px}
        p{color:rgba(255,255,255,.6);margin:0 0 6px;line-height:1.4}code{color:rgba(255,255,255,.4);font-size:12px}
        a{display:inline-block;margin-top:22px;padding:11px 22px;border-radius:99px;background:#000;color:#fff;
        text-decoration:none;font-weight:600;box-shadow:0 0 0 1.5px rgba(255,255,255,.5)}
        </style></head><body><main><h1>\(escape(title))</h1><p>\(escape(e.localizedDescription))</p>
        <code>\(escape(failing.displayHost))</code><br><a href="\(escape(failing.absoluteString))">Try again</a></main></body></html>
        """
        webView.loadSimulatedRequest(URLRequest(url: failing), responseHTML: html)
    }

    fileprivate static func presenter(for webView: WKWebView) -> UIViewController? {
        guard var top = webView.window?.rootViewController else { return nil }
        while let shown = top.presentedViewController, !shown.isBeingDismissed { top = shown }
        return top
    }
}

extension PageTab: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        // A link meant for a new window, or a popup the page opened: a new tab, connected to this page.
        guard let tab = onOpenWindow?(configuration, action.request.url) else {
            if let url = action.request.url, url.scheme != "about" { load(url) }
            return nil
        }
        tab.openerID = id
        return tab.webView
    }

    func webViewDidClose(_ webView: WKWebView) { onCloseRequested?() }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async {
        guard let presenter = Self.presenter(for: webView) else { return }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            let alert = UIAlertController(title: frame.securityOrigin.host, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume() })
            presenter.present(alert, animated: true)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo) async -> Bool {
        guard let presenter = Self.presenter(for: webView) else { return false }
        return await withCheckedContinuation { done in
            let alert = UIAlertController(title: frame.securityOrigin.host, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume(returning: true) })
            presenter.present(alert, animated: true)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo) async -> String? {
        guard let presenter = Self.presenter(for: webView) else { return nil }
        return await withCheckedContinuation { done in
            let alert = UIAlertController(title: frame.securityOrigin.host, message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in done.resume(returning: nil) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in done.resume(returning: alert.textFields?.first?.text ?? "") })
            presenter.present(alert, animated: true)
        }
    }

    /// Camera and microphone: iOS asks (with Peek's usage text), then the site's own prompt, like Safari.
    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .prompt
    }
}

/// One message handler for every tab, in Peek's script world; it finds the tab by its web view.
private final class ColorHandler: NSObject, WKScriptMessageHandler {
    static let shared = ColorHandler()

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let webView = message.webView,
              let tab = PageTab.tabs.object(forKey: webView) else { return }
        tab.colorChanged(body["color"] as? String ?? "", bottom: body["bottom"] as? String,
                         hasOverlay: body["overlay"] as? Bool ?? false, for: body["url"] as? String ?? "")
    }
}
