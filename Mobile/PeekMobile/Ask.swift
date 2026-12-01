import Observation
import SwiftUI

/// A conversation with Ask. The phone holds no AI account: each question goes to Peek on the Mac, which
/// answers with Chat's own client and streams the reply back over sync.
@Observable
final class AskSession {
    struct Source: Identifiable, Equatable {
        let url: URL
        let title: String
        var id: URL { url }
        var host: String { url.displayHost }
    }

    struct Turn: Identifiable {
        let id = UUID().uuidString
        let question: String
        /// What the sheet shows for it ("Summarize this page" for "/summarize").
        let shown: String
        var answer = ""
        var searching: String?
        var sources: [Source] = []
        var error: String?
        var done = false
        var cut = false
    }

    private(set) var turns: [Turn] = []
    @ObservationIgnored private let sync: SyncLink
    /// The answer being written on this iPhone, when Ask runs on the on-device model.
    @ObservationIgnored private var local: Task<Void, Never>?

    private var isPrivate = false

    init(sync: SyncLink) { self.sync = sync }

    var isAnswering: Bool { turns.last.map { !$0.done } ?? false }

    func send(_ question: String, shown: String? = nil, page: [String: Any]?, isPrivate: Bool? = nil) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isAnswering else { return }
        if turns.isEmpty {
            self.isPrivate = isPrivate ?? false
        }
        // Earlier turns go along, so follow-ups make sense.
        var history: [[String: String]] = []
        for t in turns where t.done && t.error == nil {
            history.append(["role": "user", "text": t.question])
            history.append(["role": "assistant", "text": t.answer])
        }
        var turn = Turn(question: q, shown: shown ?? q)
        let model = Settings.askModel
        if self.isPrivate || model == "device" || (model == "auto" && (!sync.connected || !sync.askReady)) {
            // Apple Intelligence on this iPhone: nothing leaves the phone.
            turns.append(turn)
            let id = turn.id
            local = Task { [weak self] in
                do {
                    try await OnDeviceAsk.answer(q, history: history, page: page) { piece in
                        self?.receive(["id": id, "delta": piece])
                    }
                    self?.receive(["id": id, "done": true])
                } catch {
                    if !Task.isCancelled { self?.receive(["id": id, "done": true, "error": error.localizedDescription]) }
                }
            }
            return
        }
        guard sync.connected else {
            turn.error = "Connect to Peek on your Mac in Settings › Sync to use Ask from your Mac."
            turn.done = true
            turns.append(turn)
            return
        }
        turns.append(turn)
        sync.ask(id: turn.id, question: q, history: history, page: page)
    }

    func stop() {
        guard let last = turns.indices.last, !turns[last].done else { return }
        local?.cancel()
        local = nil
        sync.cancelAsk(turns[last].id)
        turns[last].done = true
    }

    func receive(_ message: [String: Any]) {
        guard let id = message["id"] as? String, let i = turns.firstIndex(where: { $0.id == id }), !turns[i].done else { return }
        if let piece = message["delta"] as? String {
            turns[i].answer += piece
            turns[i].searching = nil
        }
        if let query = message["searching"] as? String { turns[i].searching = query }
        if message["done"] as? Bool == true {
            turns[i].done = true
            turns[i].searching = nil
            turns[i].error = message["error"] as? String
            turns[i].cut = message["cut"] as? Bool ?? false
            turns[i].sources = (message["sources"] as? [[String: String]] ?? []).compactMap { s in
                guard let u = s["url"].flatMap(URL.init) else { return nil }
                return Source(url: u, title: s["title"] ?? u.displayHost)
            }
        }
    }
}

/// The Ask sheet: questions in sans, answers set like Chat's, sources as small chips, and a follow-up bar
/// in Quick Peek's black.
struct AnswerSheet: View {
    @Environment(Browser.self) private var browser
    @Environment(\.dismiss) private var dismiss
    let session: AskSession
    @State private var followUp = ""
    @FocusState private var focused: Bool
    @State private var followLatest = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        ForEach(session.turns) { turn in
                            TurnView(turn: turn, open: { url in
                                browser.newTab(url)
                                dismiss()
                            })
                            .id(turn.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)
                    .padding(.top, 48)
                    .padding(.bottom, 12)
                }
                .onChange(of: session.turns.last?.answer) { _, _ in
                    if followLatest, let id = session.turns.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            .overlay(alignment: .topTrailing) {
                MetalButton(size: 32, action: { dismiss() }) { PeekIcon(.close, size: 15) }
                    .accessibilityLabel("Close")
                    .padding(12)
            }

            bar
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Look.frame.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var bar: some View {
        HStack(spacing: 8) {
            TextField("", text: $followUp, prompt: Text("Ask a follow-up").foregroundStyle(Look.tertiary))
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white)
                .submitLabel(.send)
                .focused($focused)
                .onSubmit(send)
            if session.isAnswering {
                Button(action: { session.stop() }) {
                    PeekIcon(.stop, size: 15).frame(width: 32, height: 32)
                }
                    .buttonStyle(.plain)
                    .foregroundStyle(Look.secondary)
                    .accessibilityLabel("Stop")
            } else {
                Button(action: send) {
                    PeekIcon(.arrowUp, size: 15).foregroundStyle(.black)
                        .frame(width: 30, height: 30)
                        .background(Circle().fill(.white))
                }
                    .buttonStyle(PressStyle())
                    .disabled(followUp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(followUp.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.35 : 1)
                    .accessibilityLabel("Send")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 44)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .overlay(Capsule().strokeBorder(Look.hairline))
    }

    private func send() {
        let q = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !session.isAnswering else { return }
        followLatest = true
        followUp = ""
        browser.ask(q)
    }
}

private struct TurnView: View {
    let turn: AskSession.Turn
    let open: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(turn.shown).font(.system(size: 19, weight: .semibold)).foregroundStyle(.white)

            if let error = turn.error {
                Text(error).font(.system(size: 15)).foregroundStyle(Color(red: 1, green: 0.55, blue: 0.5))
            } else if turn.answer.isEmpty, !turn.done {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small).tint(.white)
                    Text(turn.searching.map { $0.isEmpty ? "Searching the web…" : "Searching for “\($0)”…" } ?? "Thinking…")
                        .font(.system(size: 14)).foregroundStyle(Look.secondary)
                }
            } else {
                Text(rendered)
                    .font(.system(size: 16))
                    .lineSpacing(5)
                    .foregroundStyle(.white.opacity(0.92))
                    .tint(Color(red: 0.45, green: 0.65, blue: 1))
                    .textSelection(.enabled)
                if turn.cut {
                    Text("The answer was cut off.").font(.system(size: 13)).foregroundStyle(Look.tertiary)
                }
            }

            if !turn.sources.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(turn.sources) { s in
                            Button { open(s.url) } label: {
                                HStack(spacing: 5) {
                                    PeekIcon(.link, size: 13)
                                    Text(s.host).font(.system(size: 12, weight: .medium))
                                }
                                .foregroundStyle(Look.secondary)
                                .padding(.horizontal, 10).frame(height: 28)
                                .background(Capsule().fill(Look.card))
                            }
                            .buttonStyle(PressStyle())
                        }
                    }
                }
                .scrollClipDisabled()
            }
        }
    }

    /// Markdown, with links, emphasis and code kept; line breaks preserved.
    private var rendered: AttributedString {
        (try? AttributedString(markdown: turn.answer, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(turn.answer)
    }
}
