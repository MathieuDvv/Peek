import AppKit
import WebKit

/// Reader: the page's article alone, in clean, comfortable type, without ads or clutter. Links open in
/// the tab. Shown over the page (which stays loaded behind it), toggled with ⇧⌘R.
final class ReaderView: NSView, WKNavigationDelegate {
    private let web: WKWebView
    private weak var tab: Tab?

    init(article: [String: Any], tab: Tab) {
        self.tab = tab
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        web = WKWebView(frame: .zero, configuration: config)
        super.init(frame: .zero)
        web.navigationDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        web.translatesAutoresizingMaskIntoConstraints = false
        addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: topAnchor), web.bottomAnchor.constraint(equalTo: bottomAnchor),
            web.leadingAnchor.constraint(equalTo: leadingAnchor), web.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
        wantsLayer = true
        updateColors()
        let base = (article["url"] as? String).flatMap(URL.init(string:))
        web.loadHTMLString(Self.page(article), baseURL: base)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() { updateColors() }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.backgroundColor = Chrome.page.cgColor }
    }

    func focus() { window?.makeFirstResponder(web) }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.navigationType == .linkActivated, let url = action.request.url else { return .allow }
        if let tab {
            if action.modifierFlags.contains(.command) {
                tab.window?.openTab(url: url, activate: false, after: tab, groupWithSource: true)
            } else {
                tab.window?.load(url, in: tab)
            }
        }
        return .cancel
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    private static func page(_ a: [String: Any]) -> String {
        let title = escape(a["title"] as? String ?? "")
        let site = escape(a["site"] as? String ?? "")
        let byline = escape(a["byline"] as? String ?? "")
        let html = a["html"] as? String ?? ""
        let words = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace).count
        let minutes = max(1, Int((Double(words) / 230).rounded()))
        let meta = [site, byline, "\(minutes) min read"].filter { !$0.isEmpty }.joined(separator: " · ")
        return """
        <!doctype html><html><head><meta charset="utf-8">
        <meta name="color-scheme" content="light dark">
        <meta http-equiv="Content-Security-Policy" content="script-src 'none'">
        <style>
          :root { color-scheme: light dark; --text: #1d1d1f; --muted: #6e6e73; --link: #0a5ad8; --rule: #0000001a; }
          @media (prefers-color-scheme: dark) { :root { --text: #e8e8ed; --muted: #98989d; --link: #6aa9ff; --rule: #ffffff1f; } }
          html { background: transparent; }
          body { margin: 0; padding: 56px 24px 96px; color: var(--text);
                 font: 19px/1.62 "New York", ui-serif, Georgia, serif; -webkit-font-smoothing: antialiased; }
          main { max-width: 680px; margin: 0 auto; }
          .meta { font: 13px -apple-system, system-ui; color: var(--muted); margin-bottom: 10px; }
          h1 { font: 700 34px/1.18 -apple-system, system-ui; letter-spacing: -0.02em; margin: 0 0 28px; }
          h2, h3, h4 { font-family: -apple-system, system-ui; line-height: 1.3; margin: 1.8em 0 .5em; }
          p, ul, ol, blockquote, figure, pre { margin: 0 0 1.05em; }
          a { color: var(--link); text-decoration: none; }
          a:hover { text-decoration: underline; }
          img, video { max-width: 100%; height: auto; border-radius: 10px; display: block; margin: 1.4em auto; }
          figcaption { font: 13px -apple-system, system-ui; color: var(--muted); text-align: center; }
          blockquote { border-left: 3px solid var(--rule); padding-left: 18px; color: var(--muted); }
          pre, code { font: 14px ui-monospace, Menlo, monospace; }
          pre { overflow-x: auto; padding: 14px; border-radius: 10px; background: var(--rule); }
          table { border-collapse: collapse; max-width: 100%; display: block; overflow-x: auto; font-size: 15px; }
          td, th { border: 1px solid var(--rule); padding: 6px 10px; }
          hr { border: 0; border-top: 1px solid var(--rule); margin: 2em 0; }
        </style></head>
        <body><main><div class="meta">\(meta)</div><h1>\(title)</h1>\(html)</main></body></html>
        """
    }
}
