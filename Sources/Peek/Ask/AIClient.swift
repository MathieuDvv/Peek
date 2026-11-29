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

    /// Sends the conversation and calls `onText` with each piece of the reply as it arrives.
    /// Returns "end_turn", "max_tokens" or nil.
    static func stream(system: String, messages: [Message], onText: @escaping @MainActor (String) -> Void) async throws -> String? {
        let account = ChatGPTAccount.shared
        guard account.isConnected else { throw ChatGPTAccount.Failure.notConnected }
        if account.model == nil { _ = try await account.availableModels() }
        guard let model = account.model else { throw Failure.api("No ChatGPT model is available to this account.") }
        let token = try await account.accessToken()

        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": model,
            "instructions": system,
            "input": messages.map { m in
                ["role": m.role, "content": [["type": m.role == "user" ? "input_text" : "output_text", "text": m.text]]]
            },
            "stream": true,
            "store": false,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            var text = ""
            for try await line in bytes.lines { text += line }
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
                if let delta = event["delta"] as? String { onText(delta) }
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
