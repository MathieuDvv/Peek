import WebKit

/// Hears from pages when they start or stop playing sound, for the speaker on their tab.
final class AudioMonitor: NSObject, WKScriptMessageHandler {
    static let shared = AudioMonitor()

    func install(in controller: WKUserContentController) {
        controller.add(self, contentWorld: .defaultClient, name: "peekAudio")
        controller.addUserScript(WKUserScript(source: PageScripts.audio, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: .defaultClient))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let tab = (message.webView as? PeekWebView)?.tab, let playing = message.body as? Bool else { return }
        // A frame stopping doesn't mean the page is silent: ask the whole page when one stops.
        if playing || message.frameInfo.isMainFrame { tab.audioChanged(playing) }
        else { tab.audioChanged(false) }
    }
}
