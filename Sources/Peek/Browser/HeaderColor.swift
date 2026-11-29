import WebKit

final class HeaderColor: NSObject, WKScriptMessageHandler {
    static let shared = HeaderColor()

    func install(in controller: WKUserContentController) {
        controller.add(self, contentWorld: .defaultClient, name: "peekHeaderColor")
        controller.addUserScript(WKUserScript(source: PageScripts.headerColorObserver, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: true, in: .defaultClient))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.frameInfo.isMainFrame, let tab = (message.webView as? PeekWebView)?.tab,
              let update = message.body as? [String: String],
              let observedURL = update["url"], observedURL == tab.webView.url?.absoluteString else { return }
        tab.headerColorChanged(update["color"])
    }
}
