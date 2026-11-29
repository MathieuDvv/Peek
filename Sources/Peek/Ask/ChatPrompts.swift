import Foundation

/// Slash commands for Chat: short words that stand for a full request.
/// "/translate" takes a language ("/translate french"), the others take optional extra words.
enum ChatPrompts {
    struct Command {
        let name: String
        let summary: String
        let prompt: (_ argument: String, _ pages: Int) -> String
    }

    static let commands: [Command] = [
        Command(name: "summarize", summary: "Summarize the page") { arg, pages in
            "Summarize \(pages > 1 ? "these pages" : pages == 1 ? "this page" : "our conversation") in a short paragraph followed by the key points as a list." + extra(arg)
        },
        Command(name: "tldr", summary: "One-sentence summary") { arg, pages in
            "Give a one or two sentence TL;DR of \(pages > 1 ? "these pages" : "this page")." + extra(arg)
        },
        Command(name: "keypoints", summary: "Key points as a list") { arg, pages in
            "List the key points of \(pages > 1 ? "these pages" : "this page") as concise bullets." + extra(arg)
        },
        Command(name: "explain", summary: "Explain simply") { arg, _ in
            arg.isEmpty ? "Explain this page simply, as if to a smart friend who is new to the topic."
                        : "Explain simply: \(arg)"
        },
        Command(name: "translate", summary: "Translate (e.g. /translate french)") { arg, _ in
            "Translate the page's main text (or my selection, if there is one) into \(arg.isEmpty ? "English" : arg). Keep formatting."
        },
        Command(name: "compare", summary: "Compare the attached pages") { arg, _ in
            "Compare the attached pages: what they agree on, where they differ, and which is more useful for what." + extra(arg)
        },
        Command(name: "reply", summary: "Draft a reply") { arg, _ in
            "Draft a reply to this page or message." + (arg.isEmpty ? " Keep it short and friendly." : " It should say: \(arg)")
        },
    ]

    private static func extra(_ arg: String) -> String { arg.isEmpty ? "" : " Also: \(arg)" }

    /// "/summarize focus on pricing" → the full request; anything else is returned unchanged.
    static func expand(_ text: String, pageCount: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("/") else { return text }
        let word = trimmed.dropFirst().prefix { !$0.isWhitespace }.lowercased()
        let argument = trimmed.dropFirst(word.count + 1).trimmingCharacters(in: .whitespaces)
        guard let command = commands.first(where: { $0.name == word }) else { return text }
        return command.prompt(argument, pageCount)
    }
}
