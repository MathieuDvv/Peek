import Foundation

extension Notification.Name {
    static let historyDidChange = Notification.Name("PeekHistoryDidChange")
}

/// Pages the user has visited, one entry per address (fragments ignored), newest first.
/// Kept in Application Support as JSON; writes are coalesced so browsing never waits on the disk.
enum History {
    nonisolated struct Entry: Codable, Equatable, Sendable {
        var url: URL
        var title: String
        var lastVisit: Date
        var visits: Int
        /// Set when the page is a search results page: the query, for "searched before" suggestions.
        var query: String?

        init(url: URL, title: String, lastVisit: Date, visits: Int, query: String?) {
            self.url = url; self.title = title; self.lastVisit = lastVisit; self.visits = visits; self.query = query
        }

        private enum CodingKeys: String, CodingKey { case url, title, lastVisit, visits, query }

        // The address is stored as plain text and read back leniently: Foundation's own URL decoding
        // rejects some addresses web pages produce, and one such entry must never cost the whole history.
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(url.absoluteString, forKey: .url)
            try c.encode(title, forKey: .title)
            try c.encode(lastVisit.timeIntervalSinceReferenceDate, forKey: .lastVisit)
            try c.encode(visits, forKey: .visits)
            try c.encodeIfPresent(query, forKey: .query)
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let raw = try c.decode(String.self, forKey: .url)
            guard let url = URL(string: raw) ?? URL(string: raw, encodingInvalidCharacters: true) else {
                throw DecodingError.dataCorruptedError(forKey: .url, in: c, debugDescription: "Unreadable address")
            }
            self.url = url
            title = (try? c.decode(String.self, forKey: .title)) ?? ""
            lastVisit = Date(timeIntervalSinceReferenceDate: (try? c.decode(Double.self, forKey: .lastVisit)) ?? 0)
            visits = max(1, (try? c.decode(Int.self, forKey: .visits)) ?? 1)
            query = try? c.decodeIfPresent(String.self, forKey: .query)
        }
    }

    /// Decodes each entry on its own, so a damaged one is skipped instead of failing the whole file.
    private nonisolated struct Lossy: Decodable {
        let entry: Entry?
        init(from decoder: Decoder) throws { entry = try? Entry(from: decoder) }
    }

    /// Enough for months of browsing while keeping a keystroke's scan well under a millisecond or two.
    private static let limit = 10_000
    private static let fileURL = Prefs.supportDirectory.appendingPathComponent("history.json")

    private static var store: [Entry] = load() { didSet { revision += 1 } }
    /// Bumped on every change, so derived data (the suggestion index) knows when to rebuild.
    private(set) static var revision = 0
    private static var saveScheduled = false
    private static var notifyScheduled = false

    /// Newest first.
    static var entries: [Entry] { store }

    static func supports(_ url: URL) -> Bool {
        ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "")
    }

    /// The address without its fragment: `page#a` and `page#b` are one entry.
    static func key(_ url: URL) -> URL {
        guard url.fragment != nil, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        parts.fragment = nil
        return parts.url ?? url
    }

    /// Records a visit. Repeats within a few seconds (reloads, redirects settling, title updates) count once.
    static func record(_ url: URL, title: String?) {
        guard supports(url) else { return }
        let url = key(url)
        let now = Date()
        let name = clean(title)
        if let i = store.firstIndex(where: { $0.url == url }) {
            var e = store.remove(at: i)
            if now.timeIntervalSince(e.lastVisit) > 5 { e.visits += 1 }
            e.lastVisit = now
            if let name { e.title = name }
            store.insert(e, at: 0)
        } else {
            store.insert(Entry(url: url, title: name ?? "", lastVisit: now, visits: 1,
                               query: WebSearch.result(at: url)?.query), at: 0)
            if store.count > limit { store.removeLast(store.count - limit) }
        }
        changed()
    }

    /// Pages often set their title after the address commits.
    static func updateTitle(_ url: URL, title: String?) {
        guard let name = clean(title), let i = store.firstIndex(where: { $0.url == key(url) }),
              store[i].title != name else { return }
        store[i].title = name
        changed()
    }

    static func remove(_ urls: Set<URL>) {
        let before = store.count
        store.removeAll { urls.contains($0.url) }
        if store.count != before { changed() }
    }

    /// Removes every page on `host` (and its `www.` twin).
    static func removeSite(_ host: String) {
        let site = displayHost(host)
        let before = store.count
        store.removeAll { $0.url.host.map(displayHost) == site }
        if store.count != before { changed() }
    }

    /// Removes visits since `date`, or everything when nil.
    static func clear(since date: Date?) {
        if let date { store.removeAll { $0.lastVisit >= date } } else { store.removeAll() }
        changed()
    }

    /// Writes any pending change now and waits for it (on quit and when Peek goes to the background).
    static func flush() {
        guard saveScheduled else { return }
        saveScheduled = false
        if let data = try? JSONEncoder().encode(store) { try? data.write(to: fileURL, options: .atomic) }
    }

    static func displayHost(_ host: String) -> String {
        let h = host.lowercased()
        return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
    }

    // MARK: Storage

    private static func clean(_ title: String?) -> String? {
        let t = (title ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return t.isEmpty ? nil : t
    }

    private static func changed() {
        if !notifyScheduled {
            notifyScheduled = true
            DispatchQueue.main.async {
                notifyScheduled = false
                NotificationCenter.default.post(name: .historyDidChange, object: nil)
            }
        }
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            guard saveScheduled else { return }
            saveScheduled = false
            write()
        }
    }

    private static func write() {
        let snapshot = store
        let url = fileURL
        DispatchQueue.global(qos: .utility).async {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    private static func load() -> [Entry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        if let list = try? JSONDecoder().decode([Lossy].self, from: data) {
            return list.compactMap(\.entry).sorted { $0.lastVisit > $1.lastVisit }
        }
        // Unreadable as a whole: keep it aside rather than letting the next save overwrite it.
        let stamp = Int(Date().timeIntervalSince1970)
        try? FileManager.default.moveItem(at: fileURL, to: fileURL.deletingLastPathComponent()
            .appendingPathComponent("history-unreadable-\(stamp).json"))
        return []
    }
}
