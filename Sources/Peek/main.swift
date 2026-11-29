import AppKit

final class PeekApplication: NSApplication {
    override func noResponder(for eventSelector: Selector) {
        // AppKit normally beeps when a key reaches the end of the responder chain.
        guard eventSelector != #selector(NSResponder.keyDown(with:)) else { return }
        super.noResponder(for: eventSelector)
    }
}

let app = PeekApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
