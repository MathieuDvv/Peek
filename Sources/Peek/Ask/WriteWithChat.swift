import AppKit
import WebKit

/// "Write with Chat…" from a text field's context menu: you say what the text should say, Chat drafts it
/// from the page and the field's label, and Peek types it into the field (replacing what was there, which
/// ⌘Z can undo in most fields).
enum WriteWithChat {
    private static let system = """
    You write text for a field on a web page. Reply with only the text to put in the field: no quotes, no \
    preamble, no explanation, no Markdown unless the field clearly expects it. Match the language of the page \
    unless told otherwise. Keep it as short as the request allows.
    """

    static func start(in tab: Tab) {
        let source = tab.webView
        let url = source.url
        let window = source.window
        source.evaluateJavaScript(PageScripts.focusedField, in: nil, in: .defaultClient) { result in
            guard tab.webView === source, source.url == url else { return }
            guard let field = (try? result.get()) as? [String: Any], let token = field["token"] as? String else {
                alert("Click into a text field first", "Write with Chat fills in the field you're typing in.", in: window)
                return
            }
            let label = field["label"] as? String ?? ""
            let current = field["text"] as? String ?? ""
            let ask = NSAlert()
            ask.messageText = "Write with Chat"
            ask.informativeText = label.isEmpty ? "What should this field say?" : "What should “\(label)” say?"
            let input = NSTextField(frame: NSRect(x: 0, y: 0, width: 340, height: 24))
            input.placeholderString = current.isEmpty ? "e.g. a polite reply declining the invitation" : "e.g. make it shorter and friendlier"
            ask.accessoryView = input
            ask.addButton(withTitle: "Write")
            ask.addButton(withTitle: "Cancel")
            ask.window.initialFirstResponder = input
            let respond = { (response: NSApplication.ModalResponse) in
                guard response == .alertFirstButtonReturn else { return }
                let request = input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !request.isEmpty else { return }
                Task {
                    guard tab.webView === source, source.url == url, source.window === window else { return }
                    await write(request, label: label, current: current, token: token, in: tab)
                }
            }
            if let window { ask.beginSheetModal(for: window, completionHandler: respond) } else { respond(ask.runModal()) }
        }
    }

    private static func write(_ request: String, label: String, current: String, token: String, in tab: Tab) async {
        let source = tab.webView
        let url = source.url
        var prompt = ""
        if let page = await ChatSession.pageContext(of: tab, limit: 60_000) { prompt += page.prompt + "\n\n" }
        guard tab.webView === source, source.url == url else { return }
        if !label.isEmpty { prompt += "The field is labeled: \(label)\n" }
        if !current.isEmpty { prompt += "It currently says:\n<current>\n\(current)\n</current>\n" }
        prompt += "Write the field's text. Request: \(request)"
        var text = ""
        do {
            _ = try await AIClient.stream(system: system, messages: [.init(role: "user", text: prompt)], webSearch: false) { event in
                if case .text(let piece) = event { text += piece }
            }
        } catch {
            alert("Chat couldn't write this", error.localizedDescription, in: tab.webView.window)
            return
        }
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, tab.webView === source, source.url == url, let window = source.window else { return }
        let inserted = try? await source.evaluateJavaScript(PageScripts.insertIntoField(clean, token: token), contentWorld: .defaultClient)
        if inserted as? Bool != true {
            alert("The original field changed", "Your draft:\n\n\(clean)", in: window)
        }
    }

    private static func alert(_ title: String, _ text: String, in window: NSWindow?) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        if let window { a.beginSheetModal(for: window) } else { a.runModal() }
    }
}
