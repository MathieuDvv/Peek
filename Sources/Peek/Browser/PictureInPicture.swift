import WebKit

/// Tracks video across web frames while WebKit owns the system Picture in Picture window.
final class PictureInPicture: NSObject, WKScriptMessageHandler {
    static let shared = PictureInPicture()
    private static let messageName = "peekPictureInPicture"

    struct Frame {
        let info: WKFrameInfo
        let score: Double
        let isFloating: Bool
    }

    func install(in configuration: WKWebViewConfiguration) {
        // macOS does not expose the iOS configuration property. Enable WebKit's native preference
        // when the installed version provides it, leaving other versions on their normal default.
        let preferences = configuration.preferences
        let selector = NSSelectorFromString("_setAllowsPictureInPictureMediaPlayback:")
        if preferences.responds(to: selector), let implementation = preferences.method(for: selector) {
            typealias Setter = @convention(c) (AnyObject, Selector, ObjCBool) -> Void
            unsafeBitCast(implementation, to: Setter.self)(preferences, selector, true)
        }
        let controller = configuration.userContentController
        controller.add(self, contentWorld: .defaultClient, name: Self.messageName)
        controller.addUserScript(WKUserScript(source: Self.videoScript, injectionTime: .atDocumentStart,
                                              forMainFrameOnly: false, in: .defaultClient))
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let tab = (message.webView as? PeekWebView)?.tab,
              let update = message.body as? [String: Any], let id = update["id"] as? String else { return }
        if let score = update["score"] as? Double, score > 0 {
            tab.pictureInPictureFrames[id] = Frame(info: message.frameInfo, score: score,
                                                    isFloating: update["floating"] as? Bool == true)
        } else {
            tab.pictureInPictureFrames[id] = nil
        }
        tab.window?.updatePictureInPictureButton(for: tab)
    }

    /// A floating video wins so the same command can put it back. Otherwise prefer active playback.
    func toggle(in tab: Tab) async -> Bool {
        let ordered = tab.pictureInPictureFrames.sorted {
            if $0.value.isFloating != $1.value.isFloating { return $0.value.isFloating }
            return $0.value.score > $1.value.score
        }
        for (id, frame) in ordered {
            if await toggle(in: tab.webView, frame: frame.info, expectedID: id) { return true }
        }
        if ordered.contains(where: { $0.value.info.isMainFrame }) { return false }
        return await toggle(in: tab.webView, frame: nil, expectedID: nil)
    }

    private func toggle(in view: WKWebView, frame: WKFrameInfo?, expectedID: String?) async -> Bool {
        let result = try? await view.callAsyncJavaScript(
            "return await globalThis.peekTogglePictureInPicture?.(frameID);",
            arguments: ["frameID": expectedID ?? ""], in: frame, contentWorld: .defaultClient)
        return result as? Bool == true
    }

    private static let videoScript = """
    (() => {
        const id = Date.now().toString(36) + Math.random().toString(36).slice(2);
        const mode = "picture-in-picture";
        const floating = video => video.webkitPresentationMode === mode || document.pictureInPictureElement === video;
        const eligible = video => video instanceof HTMLVideoElement && video.videoWidth > 0 &&
            (video.webkitSupportsPresentationMode?.(mode) ??
             (document.pictureInPictureEnabled && video.requestPictureInPicture && !video.disablePictureInPicture));
        const score = video => {
            const bounds = video.getBoundingClientRect();
            const width = Math.max(0, Math.min(innerWidth, bounds.right) - Math.max(0, bounds.left));
            const height = Math.max(0, Math.min(innerHeight, bounds.bottom) - Math.max(0, bounds.top));
            return (video.paused || video.ended ? 0 : 10_000_000) + (width * height || 1);
        };
        const candidates = () => Array.from(document.querySelectorAll("video")).filter(video => floating(video) || eligible(video));
        const best = () => {
            const videos = candidates();
            return videos.find(floating) ?? videos.sort((a, b) => score(b) - score(a))[0];
        };
        let last = "";
        const report = (clear = false) => {
            const video = clear ? null : best();
            const state = { id, score: video ? score(video) : 0, floating: !!video && floating(video) };
            const key = JSON.stringify(state);
            if (last === key) return;
            last = key;
            window.webkit.messageHandlers.peekPictureInPicture.postMessage(state);
        };
        for (const event of ["loadedmetadata", "play", "pause", "ended", "emptied",
                             "webkitpresentationmodechanged", "enterpictureinpicture", "leavepictureinpicture"]) {
            document.addEventListener(event, () => report(), true);
        }
        window.addEventListener("pageshow", () => report());
        window.addEventListener("pagehide", () => report(true));
        globalThis.peekTogglePictureInPicture = async (expectedID) => {
            if (expectedID && expectedID !== id) return false;
            const video = best();
            if (!video) return false;
            const enter = !floating(video);
            try {
                if (video.webkitSupportsPresentationMode?.(mode)) {
                    const changed = new Promise(resolve => {
                        video.addEventListener("webkitpresentationmodechanged", resolve, {once: true});
                        setTimeout(resolve, 900);
                    });
                    video.webkitSetPresentationMode(enter ? mode : "inline");
                    if (floating(video) !== enter) await changed;
                } else if (enter) {
                    await video.requestPictureInPicture();
                } else {
                    await document.exitPictureInPicture();
                }
                report();
                return floating(video) === enter;
            } catch {
                return false;
            }
        };
    })();
    """
}
