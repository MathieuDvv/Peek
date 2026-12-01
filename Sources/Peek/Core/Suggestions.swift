import AppKit

/// What the new tab box and the address bar offer while typing: the typed text as a search, a question
/// or an address, pages from open tabs, bookmarks and history, earlier searches, and the engine's
/// suggestions. Local pages are ranked by how well they match and how often and recently they were visited.
enum Suggestions {
    /// A page the typed text could mean.
    struct Page {
        enum Source { case tab(Tab), bookmark, history }
        let url: URL
        let title: String
        let source: Source
        let score: Double
    }

    /// An address completed inline in the field: what was typed plus the rest of a known address.
    struct Completion {
        let text: String
        let url: URL
        let title: String
    }

    // MARK: Building rows

    /// The rows for `typed`. `completion` is the inline-completed address, `engine` the search engine's
    /// suggestions (they arrive a moment later), `current` the tab being typed in (never offered).
    static func rows(typed raw: String, completion: Completion?, engine: [String], current: Tab?,
                     limit: Int = 8) -> [SuggestionRow.Spec] {
        let q = raw.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        let search = SuggestionRow.Spec(id: "search", icon: .search, title: q, detail: engineName,
                                        shortcut: "⇧⌘↩", action: .search(q))
        let chat = SuggestionRow.Spec(id: "chat", icon: .chat, title: q, detail: "Chat", shortcut: "⌃⌘↩", action: .chat(q))

        var primary: [SuggestionRow.Spec]
        var openURL: URL?
        if let completion {
            openURL = completion.url
            primary = [.page(id: "open", url: completion.url, title: completion.title, address: completion.text,
                             detail: nil, typed: q, action: .open(completion.url)), search, chat]
        } else if let url = looksLikeAddress(q) {
            openURL = url
            primary = [SuggestionRow.Spec(id: "open", icon: .globe, title: url.host ?? q, detail: "Open",
                                          shortcut: nil, action: .open(url)), search, chat]
        } else if OmniboxView.looksLikeQuestion(q) {
            primary = [chat, search]
        } else {
            primary = [search, chat]
        }

        let pageLimit = engine.isEmpty ? 4 : 3
        let skip = openURL.map { History.key($0) }
        let pages = Self.pages(matching: q, current: current, limit: pageLimit + 1)
            .filter { History.key($0.url) != skip }
            .prefix(pageLimit)
        let pageRows: [SuggestionRow.Spec] = pages.map { page in
            switch page.source {
            case .tab(let tab):
                return .page(id: "t:\(ObjectIdentifier(tab).hashValue)", url: page.url, title: page.title,
                             address: trimmed(page.url), detail: "Switch to Tab", typed: q, action: .switchTo(tab))
            case .bookmark, .history:
                return .page(id: "p:" + History.key(page.url).absoluteString, url: page.url, title: page.title,
                             address: trimmed(page.url), detail: nil, typed: q, action: .open(page.url))
            }
        }

        if !Prefs.aiEnabled { primary.removeAll { $0.id == "chat" } }
        // The best guess, then the pages people usually want, then the other ways to send the text.
        var specs = [primary[0]] + pageRows + primary.dropFirst()
        var seen = Set([q.lowercased()])
        let past = pastSearches(matching: q, limit: 2)
        for s in past where seen.insert(s.lowercased()).inserted {
            specs.append(.suggestion(s, typed: q, past: true))
        }
        for s in engine where seen.insert(s.lowercased()).inserted {
            specs.append(.suggestion(s, typed: q, past: false))
        }
        return Array(specs.prefix(limit))
    }

    static var engineName: String { WebSearch("").engineName }

    static func looksLikeAddress(_ q: String) -> URL? {
        guard !q.contains(" "), q.contains(".") || q.contains("://") || q.hasPrefix("localhost") else { return nil }
        return Browser.url(fromInput: q)
    }

    // MARK: Index

    /// History pages (not search results) with their lowercased title and address, prepared once per change
    /// instead of on every keystroke.
    private struct Indexed {
        let entry: History.Entry
        let title: String
        let address: String
    }
    private static var index: [Indexed] = []
    private static var indexRevision = -1

    /// Drops the prepared index (rebuilt on the next keystroke), when memory runs low.
    static func trimCaches() {
        index = []
        indexRevision = -1
    }

    private static var indexed: [Indexed] {
        if indexRevision != History.revision {
            indexRevision = History.revision
            index = History.entries.lazy.filter { $0.query == nil }
                .map { Indexed(entry: $0, title: $0.title.lowercased(), address: trimmed($0.url).lowercased()) }
        }
        return index
    }

    // MARK: Pages

    /// Open tabs (in every window), bookmarks and history matching `q`, best first, one per address.
    static func pages(matching raw: String, current: Tab?, limit: Int) -> [Page] {
        let q = raw.lowercased().trimmingCharacters(in: .whitespaces)
        let tokens = q.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !tokens.isEmpty else { return [] }
        let now = Date()
        var best: [URL: Page] = [:]
        func offer(_ page: Page) {
            let key = History.key(page.url)
            if let old = best[key], old.score >= page.score { return }
            best[key] = page
        }

        var visits: [URL: History.Entry] = [:]
        for item in indexed {
            let e = item.entry
            visits[e.url] = e
            guard let text = match(tokens, q: q, lowerTitle: item.title, address: item.address) else { continue }
            offer(Page(url: e.url, title: e.title, source: .history, score: text + frecency(e, now: now)))
        }
        for b in Bookmarks.entries {
            guard let text = match(tokens, q: q, lowerTitle: b.title.lowercased(), address: trimmed(b.url).lowercased()) else { continue }
            let usage = visits[History.key(b.url)].map { frecency($0, now: now) } ?? 0
            offer(Page(url: b.url, title: b.title, source: .bookmark, score: text + usage + 25))
        }
        for tab in AppDelegate.shared.tabsForSuggestions(from: current) where tab !== current && tab.isWebPage {
            guard let url = tab.webView.url, WebSearch.result(at: url) == nil,
                  let text = match(tokens, q: q, lowerTitle: tab.title.lowercased(), address: trimmed(url).lowercased()) else { continue }
            let usage = visits[History.key(url)].map { frecency($0, now: now) } ?? 0
            // An open tab beats reopening the same page.
            offer(Page(url: url, title: tab.title, source: .tab(tab), score: text + usage + 30))
        }
        return best.values.sorted { $0.score > $1.score }.prefix(limit).map { $0 }
    }

    /// How well the text matches: an address that starts with it is best, then words in the site name or
    /// title that start with each typed word, then anywhere. nil when a typed word is missing.
    private static func match(_ tokens: [String], q: String, lowerTitle: String, address: String) -> Double? {
        if address.hasPrefix(q) {
            let isRoot = !address.contains("/")
            return 120 + (isRoot ? 20 : 0) - Double(min(address.count - q.count, 40)) * 0.5
        }
        let titleWords = lowerTitle.split { !$0.isLetter && !$0.isNumber }
        let host = address.prefix { $0 != "/" }
        let hostWords = host.split { $0 == "." || $0 == "-" || $0 == ":" }
        var total = 0.0
        for t in tokens {
            if hostWords.contains(where: { $0.hasPrefix(t) }) { total += 60 }
            else if titleWords.contains(where: { $0.hasPrefix(t) }) { total += 45 }
            else if t.count >= 3, lowerTitle.contains(t) || address.contains(t) { total += 15 }
            else { return nil }
        }
        return total / Double(tokens.count)
    }

    /// Often and recently visited pages rank higher; a page from today counts much more than one from last month.
    private static func frecency(_ e: History.Entry, now: Date) -> Double {
        let days = max(0, now.timeIntervalSince(e.lastVisit) / 86_400)
        return log2(Double(e.visits) + 1) * 14 + 40 * exp(-days / 10)
    }

    /// The address as people say it: no scheme, no `www.`, no trailing slash.
    static func trimmed(_ url: URL) -> String {
        guard let host = url.host else { return url.absoluteString }
        var s = History.displayHost(host)
        if let port = url.port { s += ":\(port)" }
        let path = url.path(percentEncoded: false)
        if path != "/" { s += path }
        if let query = url.query(percentEncoded: false), !query.isEmpty { s += "?" + query }
        return s
    }

    // MARK: Inline completion

    /// The known address that `typed` is the start of: a site's home first (typing "git" finishes
    /// "github.com"), a full address once a "/" is typed. Picks the most used one.
    static func completion(for raw: String) -> Completion? {
        let typed = raw.lowercased()
        guard !typed.isEmpty, !typed.contains(" "), !typed.contains("://") else { return nil }
        let core = typed.hasPrefix("www.") ? String(typed.dropFirst(4)) : typed
        guard !core.isEmpty else { return nil }
        let now = Date()

        struct Candidate { var text: String; var url: URL; var title: String; var score: Double }
        var sites: [String: Candidate] = [:]
        var full: Candidate?
        func consider(url: URL, title: String, address: String, score: Double) {
            // Cheap reject first: most pages don't start with what was typed.
            guard address.hasPrefix(core) else { return }
            guard let host = url.host, let scheme = url.scheme, ["http", "https"].contains(scheme.lowercased()) else { return }
            var site = History.displayHost(host)
            if let port = url.port { site += ":\(port)" }
            if !core.contains("/"), site.hasPrefix(core) {
                var c = sites[site] ?? Candidate(text: site, url: URL(string: "\(scheme)://\(host)\(url.port.map { ":\($0)" } ?? "")/") ?? url,
                                                 title: "", score: 0)
                c.score += score
                if url.path == "/" || url.path.isEmpty { c.title = title; c.url = url }
                sites[site] = c
            } else if core.contains("/") {
                if address.hasPrefix(core), score > (full?.score ?? 0) {
                    full = Candidate(text: trimmed(url), url: url, title: title, score: score)
                }
            }
        }
        for item in indexed {
            consider(url: item.entry.url, title: item.entry.title, address: item.address, score: frecency(item.entry, now: now))
        }
        for b in Bookmarks.entries { consider(url: b.url, title: b.title, address: trimmed(b.url).lowercased(), score: 30) }

        guard let pick = full ?? sites.values.max(by: { $0.score < $1.score }) else { return nil }
        let rest = pick.text.dropFirst(core.count)
        guard !rest.isEmpty else { return nil }
        return Completion(text: raw + rest, url: pick.url, title: pick.title)
    }

    /// Fills in the rest of a known address after the caret, selected, so the next keystroke replaces it.
    /// Only while typing forward at the end of the text, never while deleting or composing (IME).
    static func applyCompletion(to editor: NSTextView, typed: String, allowed: Bool) -> Completion? {
        let length = (typed as NSString).length
        guard allowed, !editor.hasMarkedText(), editor.selectedRange() == NSRange(location: length, length: 0),
              let completion = completion(for: typed) else { return nil }
        editor.string = completion.text
        editor.setSelectedRange(NSRange(location: length, length: (completion.text as NSString).length - length))
        return completion
    }

    // MARK: Searches

    /// Earlier searches that start with `q`, most recent first.
    static func pastSearches(matching raw: String, limit: Int) -> [String] {
        let q = raw.lowercased().trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var out: [String] = []
        var seen: Set<String> = []
        for e in History.entries {
            guard let query = e.query, query.lowercased().hasPrefix(q), query.lowercased() != q,
                  seen.insert(query.lowercased()).inserted else { continue }
            out.append(query)
            if out.count == limit { break }
        }
        return out
    }

    /// The selected engine's suggestion endpoint (OpenSearch JSON: [query, [suggestions]]).
    static func fetchEngineSuggestions(_ q: String) async -> [String] {
        let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))) ?? q
        let t = Prefs.searchTemplate
        let endpoint: String
        if t.contains("duckduckgo") { endpoint = "https://duckduckgo.com/ac/?type=list&q=\(enc)" }
        else if t.contains("bing") { endpoint = "https://api.bing.com/osjson.aspx?query=\(enc)" }
        else if t.contains("google") { endpoint = "https://suggestqueries.google.com/complete/search?client=firefox&q=\(enc)" }
        else { return [] }
        guard let url = URL(string: endpoint),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
              json.count > 1, let list = json[1] as? [String] else { return [] }
        return list
    }
}
