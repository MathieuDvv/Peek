// The smallest WKWebView browser: one window, one web view, default configuration. The harness runs
// it beside Peek to tell costs that come with WKWebView itself from costs Peek adds.
import AppKit
import WebKit

final class Host: NSObject, NSApplicationDelegate {
    var window: NSWindow!
    var webView: WKWebView!

    func applicationWillFinishLaunching(_ notification: Notification) {
        webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Minimal Host"
        window.contentView = webView
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if let url = urls.last { webView.load(URLRequest(url: url)) }
        NSApp.activate()
    }
}

let app = NSApplication.shared
let delegate = Host()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
