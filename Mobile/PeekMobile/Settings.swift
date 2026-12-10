import Foundation

/// The phone's preferences, kept in UserDefaults. Views bind to the same keys with @AppStorage.
enum Settings {
    enum Key {
        static let search = "searchEngine"
        static let shrinkNotch = "shrinkNotch"
        static let aiEnabled = "aiEnabled"
        /// "mac" (answered by Peek on the Mac, with its model) or "device" (Apple Intelligence on this iPhone).
        static let askModel = "askModel"
        static let ticketName = "ticketName"
        static let firstLaunch = "firstLaunch"
        static let syncCookies = "syncCookies"
    }

    enum SearchEngine: String, CaseIterable, Identifiable {
        case google = "Google", duckDuckGo = "DuckDuckGo", bing = "Bing", kagi = "Kagi"
        var id: String { rawValue }

        func url(for query: String) -> URL {
            var c: URLComponents
            switch self {
            case .google: c = URLComponents(string: "https://www.google.com/search")!
            case .duckDuckGo: c = URLComponents(string: "https://duckduckgo.com/")!
            case .bing: c = URLComponents(string: "https://www.bing.com/search")!
            case .kagi: c = URLComponents(string: "https://kagi.com/search")!
            }
            c.queryItems = [URLQueryItem(name: "q", value: query)]
            return c.url!
        }

        /// What the engine suggests for what you've typed so far (OpenSearch JSON: [query, [suggestions]]).
        func suggestions(for query: String) async -> [String] {
            var c: URLComponents
            switch self {
            case .google: c = URLComponents(string: "https://suggestqueries.google.com/complete/search?client=firefox")!
            case .duckDuckGo: c = URLComponents(string: "https://duckduckgo.com/ac/?type=list")!
            case .bing: c = URLComponents(string: "https://api.bing.com/osjson.aspx")!
            case .kagi: return []
            }
            c.queryItems = (c.queryItems ?? []) + [URLQueryItem(name: self == .bing ? "query" : "q", value: query)]
            guard let url = c.url, let (data, _) = try? await URLSession.shared.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [Any],
                  json.count > 1, let list = json[1] as? [String] else { return [] }
            return list
        }
    }

    private static func bool(_ key: String, default value: Bool) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? value
    }

    static var shrinkNotch: Bool { bool(Key.shrinkNotch, default: true) }
    /// Sign-ins (everyday cookies) stay in step with the Mac while it's nearby.
    static var syncCookies: Bool { bool(Key.syncCookies, default: true) }
    /// One switch for every AI feature, like Settings › AI on the Mac.
    static var aiEnabled: Bool { bool(Key.aiEnabled, default: true) }
    static var askModel: String { UserDefaults.standard.string(forKey: Key.askModel) ?? "auto" }

    static func canAsk(isPrivate: Bool, aiEnabled: Bool, askModel: String) -> Bool {
        aiEnabled && (!isPrivate || askModel != "mac")
    }

    /// When Peek first ran on this iPhone, for the ticket.
    static var firstLaunch: Date {
        if let d = UserDefaults.standard.object(forKey: Key.firstLaunch) as? Date { return d }
        UserDefaults.standard.set(Date(), forKey: Key.firstLaunch)
        return Date()
    }
    static var searchEngine: SearchEngine {
        SearchEngine(rawValue: UserDefaults.standard.string(forKey: Key.search) ?? "") ?? .google
    }
}
