import AppKit

final class PeekApplication: NSApplication {
    override func noResponder(for eventSelector: Selector) {
        // AppKit normally beeps when a key reaches the end of the responder chain.
        guard eventSelector != #selector(NSResponder.keyDown(with:)) else { return }
        super.noResponder(for: eventSelector)
    }
}

// `Peek --mcp`: an agent started Peek as its MCP server. Relay to the running app; no windows.
if CommandLine.arguments.contains("--mcp") { PeekMCPBridge.run() }

Edition.seedLegacyOnce()
let app = PeekApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
