import AppKit
import Darwin

extension Notification.Name {
    /// The list of agents running on this Mac, or what one of them is doing, changed.
    static let agentsDidChange = Notification.Name("PeekAgentsDidChange")
}

/// One coding agent session running on this Mac.
nonisolated struct AgentSession: Equatable, Sendable, Identifiable {
    enum Kind: String, Sendable { case claudeCode = "Claude Code", codex = "Codex" }
    enum Status: Sendable { case working, waiting, idle }

    /// The transcript file: stable for the life of the session.
    var id: String
    var kind: Kind
    var title: String
    /// The project folder the agent works in.
    var folder: String
    var status: Status
    /// What it did last, in a few words ("Edit Tab.swift").
    var activity: String
    /// Its last few steps, newest first.
    var steps: [String]
    var updated: Date
}

/// Watches for coding agents (Claude Code, Codex) running on this Mac and follows what each is doing by
/// reading the end of its transcript. Runs only while AI is on and the agents pill is wanted, checks every
/// few seconds, and re-reads a transcript only when it has changed.
final class AgentMonitor {
    static let shared = AgentMonitor()

    private(set) var sessions: [AgentSession] = []
    private var timer: Timer?
    private var scanning = false
    private let cache = TranscriptCache()

    private init() {
        NotificationCenter.default.addObserver(forName: .aiSettingsDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AgentMonitor.shared.updateRunning() }
        }
    }

    /// Starts or stops watching to match Settings.
    func updateRunning() {
        let wanted = Prefs.aiEnabled && Prefs.showAgents
        if wanted, timer == nil {
            let t = Timer.scheduledTimer(withTimeInterval: 4, repeats: true) { _ in
                MainActor.assumeIsolated { AgentMonitor.shared.scan() }
            }
            t.tolerance = 1.5
            timer = t
            scan()
        } else if !wanted, let t = timer {
            t.invalidate()
            timer = nil
            publish([])
        }
    }

    func scan() {
        guard !scanning else { return }
        scanning = true
        let cache = cache
        Task.detached(priority: .utility) {
            let found = AgentScanner.scan(cache: cache)
            await MainActor.run {
                AgentMonitor.shared.scanning = false
                guard AgentMonitor.shared.timer != nil else { return }
                AgentMonitor.shared.publish(found)
            }
        }
    }

    private func publish(_ found: [AgentSession]) {
        guard found != sessions else { return }
        sessions = found
        NotificationCenter.default.post(name: .agentsDidChange, object: nil)
    }
}

/// Parsed transcripts, kept until the file changes. Only touched from the scanning task, one at a time.
nonisolated final class TranscriptCache: @unchecked Sendable {
    struct Entry { var modified: Date; var size: UInt64; var session: AgentSession }
    var entries: [String: Entry] = [:]
    /// Session titles found earlier: Claude Code writes them once, so they may scroll out of the tail.
    var titles: [String: String] = [:]
}

nonisolated enum AgentScanner {
    /// A transcript untouched for this long belongs to a session that's open but not doing anything.
    static let workingWindow: TimeInterval = 12

    static func scan(cache: TranscriptCache) -> [AgentSession] {
        let processes = agentProcesses()
        var result: [AgentSession] = []
        var live = Set<String>()

        // Claude Code: one process per session, working in its project folder. Its transcripts live in
        // ~/.claude/projects/<the folder, with every other character turned into "-">.
        let home = FileManager.default.homeDirectoryForCurrentUser
        let byFolder = Dictionary(grouping: processes.filter { $0.kind == .claudeCode }, by: \.cwd)
        for (folder, group) in byFolder {
            guard let folder else { continue }
            let encoded = String(folder.map { $0.isLetter || $0.isNumber ? $0 : "-" })
            let dir = home.appendingPathComponent(".claude/projects/\(encoded)", isDirectory: true)
            for file in newestFiles(in: dir, ext: "jsonl", count: group.count) {
                live.insert(file.path)
                if let s = session(at: file, cache: cache, parse: { parseClaude($0, path: file.path, folder: folder, cache: cache) }) {
                    result.append(s)
                }
            }
        }

        // Codex: the app's background servers don't say which folder they're in. Recent rollouts do.
        if processes.contains(where: { $0.kind == .codex }) {
            let root = home.appendingPathComponent(".codex/sessions", isDirectory: true)
            let calendar = Calendar.current
            var days: [URL] = []
            for offset in [0, -1] {
                guard let day = calendar.date(byAdding: .day, value: offset, to: Date()) else { continue }
                let c = calendar.dateComponents([.year, .month, .day], from: day)
                days.append(root.appendingPathComponent(String(format: "%04d/%02d/%02d", c.year!, c.month!, c.day!)))
            }
            let recent = days.flatMap { files(in: $0, ext: "jsonl") }
                .filter { Date().timeIntervalSince($0.modified) < 30 * 60 }
                .sorted { $0.modified > $1.modified }
                .prefix(6)
            for file in recent {
                live.insert(file.url.path)
                if let s = session(at: file.url, cache: cache, parse: { parseCodex($0, path: file.url.path) }) {
                    result.append(s)
                }
            }
        }
        cache.entries = cache.entries.filter { live.contains($0.key) }
        return result.sorted { ($0.status == .working ? 0 : 1, -$0.updated.timeIntervalSince1970)
            < ($1.status == .working ? 0 : 1, -$1.updated.timeIntervalSince1970) }
    }

    // MARK: Transcripts

    private static func session(at url: URL, cache: TranscriptCache,
                                parse: (Data) -> AgentSession?) -> AgentSession? {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let modified = values.contentModificationDate else { return nil }
        let size = UInt64(values.fileSize ?? 0)
        var session: AgentSession
        if let cached = cache.entries[url.path], cached.modified == modified, cached.size == size {
            session = cached.session
        } else {
            guard let tail = readTail(of: url, bytes: 768 * 1024), var parsed = parse(tail) else { return nil }
            parsed.updated = modified
            session = parsed
            cache.entries[url.path] = .init(modified: modified, size: size, session: parsed)
        }
        // "Working" decays on its own when the transcript goes quiet.
        if session.status == .working, Date().timeIntervalSince(modified) > workingWindow { session.status = .idle }
        return session
    }

    /// Claude Code: `custom-title`/`ai-title` lines name the session; assistant lines hold its tool calls.
    private static func parseClaude(_ data: Data, path: String, folder: String, cache: TranscriptCache) -> AgentSession? {
        var steps: [String] = []
        var title = cache.titles[path]
        var lastWasReply = false
        var sawLast = false
        for line in lines(data).reversed() {
            if title == nil, line.contains("-title\""), let obj = json(line) {
                title = (obj["customTitle"] as? String) ?? (obj["aiTitle"] as? String) ?? (obj["title"] as? String)
            }
            guard steps.count < 5, line.contains("\"type\":\"assistant\""), let obj = json(line),
                  let message = obj["message"] as? [String: Any],
                  let content = message["content"] as? [[String: Any]] else { continue }
            for block in content.reversed() {
                switch block["type"] as? String {
                case "tool_use":
                    let name = block["name"] as? String ?? "Tool"
                    steps.append(describe(tool: name, input: block["input"] as? [String: Any] ?? [:]))
                    if !sawLast { sawLast = true }
                case "text":
                    if !sawLast { sawLast = true; lastWasReply = true }
                    if let text = block["text"] as? String, steps.isEmpty {
                        steps.append(firstLine(text))
                    }
                default: break
                }
            }
        }
        if let title { cache.titles[path] = title }
        let name = URL(fileURLWithPath: folder).lastPathComponent
        return AgentSession(id: path, kind: .claudeCode, title: title ?? name, folder: folder,
                            status: lastWasReply ? .waiting : .working, activity: steps.first ?? "Starting",
                            steps: steps, updated: Date())
    }

    /// Codex rollouts: `session_meta` holds the folder, `response_item`s the tool calls, and a
    /// `task_complete` event means it's done and waiting.
    private static func parseCodex(_ data: Data, path: String) -> AgentSession? {
        var folder: String?
        var title: String?
        var steps: [String] = []
        var finished: Bool?
        // The folder and first request are at the top of the file.
        if let head = FileHandle(forReadingAtPath: path).flatMap({ h -> Data? in defer { try? h.close() }; return try? h.read(upToCount: 96 * 1024) }) {
            for line in lines(head) {
                if folder == nil, line.contains("\"session_meta\""), let obj = json(line),
                   let payload = obj["payload"] as? [String: Any] { folder = payload["cwd"] as? String }
                if title == nil, line.contains("\"user_message\""), let obj = json(line),
                   let payload = obj["payload"] as? [String: Any], let text = payload["message"] as? String {
                    title = firstLine(text)
                }
                if folder != nil, title != nil { break }
            }
        }
        for line in lines(data).reversed() {
            guard steps.count < 5 else { break }
            guard line.contains("\"payload\""), let obj = json(line), let payload = obj["payload"] as? [String: Any] else { continue }
            switch payload["type"] as? String {
            case "task_complete":
                if finished == nil { finished = true }
                if steps.isEmpty, let text = payload["last_agent_message"] as? String { steps.append(firstLine(text)) }
            case "task_started", "user_message":
                if finished == nil { finished = false }
            case "function_call", "custom_tool_call":
                if finished == nil { finished = false }
                let name = payload["name"] as? String ?? "Tool"
                var input: [String: Any] = [:]
                if let args = payload["arguments"] as? String, let parsed = json(args) { input = parsed }
                steps.append(describe(tool: name, input: input))
            default: break
            }
        }
        guard let folder else { return nil }
        return AgentSession(id: path, kind: .codex, title: title ?? URL(fileURLWithPath: folder).lastPathComponent,
                            folder: folder, status: finished == true ? .waiting : .working,
                            activity: steps.first ?? "Starting", steps: steps, updated: Date())
    }

    /// "Edit Tab.swift", "Run swift build", "Search for LittlePeek"…
    private static func describe(tool: String, input: [String: Any]) -> String {
        let file = (input["file_path"] as? String ?? input["path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent }
        if let description = input["description"] as? String, !description.isEmpty { return firstLine(description) }
        switch tool {
        case "Read": return "Read \(file ?? "a file")"
        case "Edit", "MultiEdit", "apply_patch": return "Edit \(file ?? "files")"
        case "Write": return "Write \(file ?? "a file")"
        case "Bash", "shell", "exec_command":
            let command = input["command"] as? String ?? (input["cmd"] as? String) ?? (input["command"] as? [String])?.joined(separator: " ")
            return "Run " + firstLine(command ?? "a command")
        case "Grep", "Glob": return "Search for " + firstLine(input["pattern"] as? String ?? "files")
        case "WebFetch", "WebSearch": return "Look up " + firstLine(input["url"] as? String ?? input["query"] as? String ?? "the web")
        case "Agent", "Task": return "Hand off a task"
        default:
            if tool.hasPrefix("mcp__") {
                return "Use " + tool.split(separator: "_", omittingEmptySubsequences: true).last.map(String.init)!
            }
            return file.map { "\(tool) \($0)" } ?? tool
        }
    }

    private static func firstLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        let trimmed = line.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "**", with: "")
        return trimmed.count > 90 ? String(trimmed.prefix(89)) + "…" : trimmed
    }

    private static func json(_ line: Substring) -> [String: Any]? { json(String(line)) }
    private static func json(_ text: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
    }

    private static func lines(_ data: Data) -> [Substring] {
        String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true)
    }

    private static func readTail(of url: URL, bytes: UInt64) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return nil }
        let start = end > bytes ? end - bytes : 0
        try? handle.seek(toOffset: start)
        guard var data = try? handle.readToEnd() else { return nil }
        // Drop the partial first line.
        if start > 0, let newline = data.firstIndex(of: 0x0A) { data = data[(newline + 1)...] }
        return data
    }

    private static func files(in dir: URL, ext: String) -> [(url: URL, modified: Date)] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.filter { $0.pathExtension == ext }.compactMap { url in
            (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { (url, $0) }
        }
    }

    private static func newestFiles(in dir: URL, ext: String, count: Int) -> [URL] {
        files(in: dir, ext: ext).sorted { $0.modified > $1.modified }.prefix(count).map(\.url)
    }

    // MARK: Processes

    struct AgentProcess { var pid: pid_t; var kind: AgentSession.Kind; var cwd: String? }

    /// Running `claude` and `codex` executables, with the folder each works in.
    private static func agentProcesses() -> [AgentProcess] {
        var pids = [pid_t](repeating: 0, count: 4096)
        let n = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard n > 0 else { return [] }
        var found: [AgentProcess] = []
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        for pid in pids.prefix(Int(n)) where pid > 0 {
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            let name = String(cString: path).split(separator: "/").last ?? ""
            let kind: AgentSession.Kind
            switch name {
            case "claude": kind = .claudeCode
            case "codex": kind = .codex
            default: continue
            }
            found.append(AgentProcess(pid: pid, kind: kind, cwd: workingDirectory(of: pid)))
        }
        return found
    }

    private static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return path.isEmpty || path == "/" ? nil : path
    }
}
