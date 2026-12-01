import Foundation
import FoundationModels

/// Ask and Chat on Apple's on-device model (Apple Intelligence), for people who'd rather keep everything on
/// this Mac than use their ChatGPT plan. Chosen in Settings › AI › Model. It has a small context window, so
/// page text is cut much shorter than for ChatGPT, and it can't search the web.
enum OnDeviceModel {
    /// Why the model can't be used right now, or nil when it can.
    static var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return "This Mac doesn't support Apple Intelligence"
        case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings"
        case .unavailable(.modelNotReady): return "The model is still downloading"
        case .unavailable: return "Apple Intelligence isn't available"
        }
    }

    static var isAvailable: Bool { unavailableReason == nil }

    /// About 3,000 tokens of page text: the window is a few thousand tokens in all, and the answer needs room.
    private static let pageBudget = 12_000

    /// The same contract as AIClient.stream: pieces of the reply as they arrive; "end_turn" when done.
    static func stream(system: String, messages: [AIClient.Message],
                       onEvent: @escaping @MainActor (AIClient.Event) -> Void) async throws -> String? {
        if let reason = unavailableReason { throw AIClient.Failure.api(reason + ".") }
        let session = LanguageModelSession(instructions: system)
        var previous = ""
        do {
            for try await snapshot in session.streamResponse(to: prompt(from: messages)) {
                let text = snapshot.content
                // Snapshots carry the whole reply so far: pass on only what's new.
                if text.hasPrefix(previous) {
                    let piece = String(text.dropFirst(previous.count))
                    if !piece.isEmpty { await onEvent(.text(piece)) }
                } else {
                    await onEvent(.text(text))
                }
                previous = text
            }
        } catch let error as LanguageModelSession.GenerationError {
            switch error {
            case .exceededContextWindowSize:
                throw AIClient.Failure.api("That's too long for the on-device model. Try a shorter page or question.")
            case .guardrailViolation, .refusal:
                throw AIClient.Failure.api("The on-device model wouldn't answer that.")
            default:
                throw AIClient.Failure.api(error.localizedDescription)
            }
        }
        return "end_turn"
    }

    /// One prompt from the conversation: the last few turns, then the new message with its page text cut to fit.
    private static func prompt(from messages: [AIClient.Message]) -> String {
        guard let last = messages.last else { return "" }
        var parts: [String] = []
        let earlier = messages.dropLast().suffix(4)
        if !earlier.isEmpty {
            parts.append("Conversation so far:")
            for m in earlier {
                let text = m.text.count > 1_500 ? String(m.text.prefix(1_500)) + "…" : m.text
                parts.append("\(m.role == "user" ? "User" : "You"): \(text)")
            }
            parts.append("")
        }
        parts.append(fit(last.text))
        return parts.joined(separator: "\n")
    }

    /// Cuts the text inside <page> tags to the budget, keeping the question that follows.
    private static func fit(_ text: String) -> String {
        guard let open = text.range(of: "<page"), let close = text.range(of: "</page>"),
              let bodyStart = text[open.upperBound...].firstIndex(of: ">") else {
            return text.count > pageBudget ? String(text.prefix(pageBudget)) : text
        }
        let body = text[text.index(after: bodyStart)..<close.lowerBound]
        guard body.count > pageBudget else { return text }
        return String(text[..<text.index(after: bodyStart)]) + body.prefix(pageBudget)
            + "\n[The page goes on; only its beginning fits.]\n" + text[close.lowerBound...]
    }
}
