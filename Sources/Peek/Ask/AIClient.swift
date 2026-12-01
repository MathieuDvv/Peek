import Foundation

/// Streams answers from the user's ChatGPT plan through OpenAI's Responses API, using the token from
/// "Sign in with ChatGPT". https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference
enum AIClient {
    struct Message { var role: String; var text: String }

    enum Failure: LocalizedError {
        case http(Int, String)
        case api(String)
        var errorDescription: String? {
            switch self {
            case .http(_, let msg): return msg
            case .api(let msg): return msg
            }
        }
    }

    /// A web page the answer drew on.
    struct Source: Hashable {
        var url: URL
        var title: String
        var host: String {
            let h = url.host ?? url.absoluteString
            return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
        }
    }

    enum Event {
        case text(String)
        /// A web search started (`query` is nil until the model reports it).
        case searching(query: String?)
        /// A page cited in the answer.
        case cited(Source)
        /// Pages the search looked at (cited or not).
        case consulted([Source])
    }

    /// Set once the account rejects the web search tool, so later requests skip it.
    private static var webSearchUnavailable = false

    /// Sends the conversation and calls `onEvent` with each piece of the reply as it arrives.
    /// With `webSearch`, the model may search the web; its citations arrive as `.cited` events.
    /// Returns "end_turn", "max_tokens" or nil.
    static func stream(system: String, messages: [Message], webSearch: Bool,
                       onEvent: @escaping @MainActor (Event) -> Void) async throws -> String? {
        // Settings › AI › Model: Apple's on-device model keeps the conversation on this Mac.
        if Prefs.aiModel == .onDevice {
            return try await OnDeviceModel.stream(system: system, messages: messages, onEvent: onEvent)
        }
        let account = ChatGPTAccount.shared
        guard account.isConnected else { throw ChatGPTAccount.Failure.notConnected }
        if account.model == nil { _ = try await account.availableModels() }
        guard let model = account.model else { throw Failure.api("No ChatGPT model is available to this account.") }
        let token = try await account.accessToken()
        let useTools = webSearch && !webSearchUnavailable

        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "model": model,
            "instructions": system + (useTools ? "\n\n" + searchInstructions : ""),
            "input": messages.map { m in
                ["role": m.role, "content": [["type": m.role == "user" ? "input_text" : "output_text", "text": m.text]]]
            },
            "stream": true,
            "store": false,
        ]
        if useTools {
            body["tools"] = [["type": "web_search"]]
            body["include"] = ["web_search_call.action.sources"]
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            var text = ""
            for try await line in bytes.lines { text += line }
            // Some plans or models don't offer web search: answer without it instead of failing.
            if useTools, status == 400, ["tool", "web_search", "include"].contains(where: text.contains) {
                webSearchUnavailable = true
                return try await stream(system: system, messages: messages, webSearch: false, onEvent: onEvent)
            }
            throw Failure.http(status, friendly(status: status, body: text))
        }

        var stop: String?
        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard json != "[DONE]", let data = json.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = event["type"] as? String else { continue }
            switch type {
            case "response.output_text.delta":
                if let delta = event["delta"] as? String { onEvent(.text(delta)) }
            case "response.web_search_call.in_progress", "response.web_search_call.searching":
                onEvent(.searching(query: nil))
            case "response.output_item.added", "response.output_item.done":
                guard let item = event["item"] as? [String: Any] else { break }
                if item["type"] as? String == "web_search_call" {
                    let action = item["action"] as? [String: Any]
                    let query = action?["query"] as? String ?? (action?["queries"] as? [String])?.first
                    onEvent(.searching(query: query))
                    let consulted = (action?["sources"] as? [[String: Any]] ?? []).compactMap { source(from: $0) }
                    if !consulted.isEmpty { onEvent(.consulted(consulted)) }
                } else if type == "response.output_item.done", item["type"] as? String == "message" {
                    for part in item["content"] as? [[String: Any]] ?? [] {
                        for a in part["annotations"] as? [[String: Any]] ?? [] {
                            if let s = citation(from: a) { onEvent(.cited(s)) }
                        }
                    }
                }
            case "response.output_text.annotation.added":
                if let a = event["annotation"] as? [String: Any], let s = citation(from: a) { onEvent(.cited(s)) }
            case "response.completed":
                stop = "end_turn"
            case "response.incomplete":
                stop = "max_tokens"
            case "response.failed":
                let err = (event["response"] as? [String: Any])?["error"] as? [String: Any]
                throw Failure.api(friendly(code: err?["code"] as? String, message: err?["message"] as? String))
            case "error":
                throw Failure.api(friendly(code: event["code"] as? String, message: event["message"] as? String))
            default:
                break
            }
        }
        return stop
    }

    private static let searchInstructions = """
    You can search the web. Search when the question needs current, local, or specific facts you might not \
    know reliably; otherwise answer directly. When you use search results, cite them inline.
    """

    private static func citation(from annotation: [String: Any]) -> Source? {
        guard annotation["type"] as? String == "url_citation" else { return nil }
        return source(from: annotation)
    }

    private static func source(from dict: [String: Any]) -> Source? {
        guard let raw = dict["url"] as? String, var components = URLComponents(string: raw),
              ["http", "https"].contains(components.scheme?.lowercased() ?? "") else { return nil }
        // OpenAI tags links it returns; the tag isn't part of the page's address.
        components.queryItems = components.queryItems?.filter { $0.name != "utm_source" }
        if components.queryItems?.isEmpty == true { components.queryItems = nil }
        guard let url = components.url else { return nil }
        let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return Source(url: url, title: title)
    }

    private static func friendly(status: Int, body: String) -> String {
        let obj = (try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any])?["error"] as? [String: Any]
        let code = obj?["code"] as? String
        if status == 401 { return "Your ChatGPT session expired. Reconnect in Peek ▸ Settings." }
        return friendly(code: code, message: obj?["message"] as? String ?? "ChatGPT returned an error (\(status)).")
    }

    private static func friendly(code: String?, message: String?) -> String {
        switch code {
        case "subscription_sharing_usage_limit_exceeded":
            return "You've reached the ChatGPT usage limit set for Peek. Raise it in ChatGPT ▸ Settings ▸ Usage, or wait for it to reset."
        case "subscription_sharing_user_not_eligible":
            return "Your ChatGPT plan can't be used in other apps."
        case "subscription_sharing_usage_unavailable":
            return "ChatGPT plan usage is unavailable right now. Try again shortly."
        default:
            return message ?? "ChatGPT returned an error."
        }
    }
}
