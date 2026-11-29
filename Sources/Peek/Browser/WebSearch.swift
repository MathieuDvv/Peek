import Foundation

/// A query and the engine that produced it, shared by search and Chat results.
struct WebSearch {
    let query: String
    let template: String

    init(_ query: String, template: String = Prefs.searchTemplate) {
        self.query = query
        self.template = template
    }

    var url: URL? {
        let allowed = CharacterSet.urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: template.replacingOccurrences(of: "%s", with: encoded))
    }

    var engineName: String {
        let host = url?.host?.lowercased() ?? ""
        if host == "duckduckgo.com" || host.hasSuffix(".duckduckgo.com") { return "DuckDuckGo" }
        if host == "kagi.com" || host.hasSuffix(".kagi.com") { return "Kagi" }
        if host == "bing.com" || host.hasSuffix(".bing.com") { return "Bing" }
        if Self.isGoogle(host) { return "Google" }
        return host.isEmpty ? "Search" : host
    }

    static func result(at url: URL?) -> WebSearch? {
        guard let url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = parts.host?.lowercased(), ["http", "https"].contains(parts.scheme ?? "") else { return nil }
        let template: String
        let parameter: String
        if isGoogle(host), parts.path == "/search" {
            parameter = "q"
            parts.query = nil
            parts.fragment = nil
            guard let base = parts.string else { return nil }
            template = base + "?q=%s"
            parts = URLComponents(url: url, resolvingAgainstBaseURL: false) ?? parts
        } else {
            template = Prefs.searchTemplate
            let marker = "peek-query-marker"
            guard let expected = URLComponents(string: template.replacingOccurrences(of: "%s", with: marker)),
                  expected.host?.lowercased() == host, expected.path == parts.path,
                  let name = expected.queryItems?.first(where: { $0.value == marker })?.name else { return nil }
            parameter = name
        }
        guard let value = parts.percentEncodedQueryItems?.first(where: { $0.name == parameter })?.value,
              let query = value.replacingOccurrences(of: "+", with: " ").removingPercentEncoding,
              !query.isEmpty else { return nil }
        return WebSearch(query, template: template)
    }

    private static func isGoogle(_ host: String) -> Bool {
        host.range(of: #"^(www\.)?google\.(com|[a-z]{2}|(co|com)\.[a-z]{2})$"#,
                   options: .regularExpression) != nil
    }
}
