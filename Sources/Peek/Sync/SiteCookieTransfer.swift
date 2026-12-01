import Foundation

/// A one-time copy of persistent Secure cookies for one HTTPS host over the authenticated nearby connection.
nonisolated enum SiteCookieTransfer {
    static func host(for url: URL) -> String? {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil else { return nil }
        return url.host?.lowercased()
    }

    private static func canCopy(_ cookie: HTTPCookie, host: String) -> Bool {
        let domain = cookie.domain.lowercased()
        return (domain == host || domain == "." + host) && cookie.isSecure && !cookie.isSessionOnly
            && (cookie.expiresDate ?? .distantPast) > Date()
            && cookie.properties?.keys.contains(where: { $0.rawValue.localizedCaseInsensitiveContains("partition") }) == false
    }

    static func encode(_ cookie: HTTPCookie, host: String) -> [String: Any]? {
        guard canCopy(cookie, host: host), let properties = cookie.properties else { return nil }
        let fields = Dictionary(uniqueKeysWithValues: properties.map { key, value in
            (key.rawValue, (value as? URL)?.absoluteString as Any? ?? value)
        })
        guard let data = try? PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0),
              data.count <= 8_192 else { return nil }
        return ["data": data.base64EncodedString(), "httpOnly": cookie.isHTTPOnly,
                "sameSite": cookie.sameSitePolicy?.rawValue ?? ""]
    }

    static func decode(_ record: [String: Any], host: String) -> HTTPCookie? {
        guard let encoded = record["data"] as? String, encoded.utf8.count <= 11_000,
              let data = Data(base64Encoded: encoded),
              let fields = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
        else { return nil }
        let properties = Dictionary(uniqueKeysWithValues: fields.map { (HTTPCookiePropertyKey($0.key), $0.value) })
        guard let cookie = HTTPCookie(properties: properties), canCopy(cookie, host: host),
              cookie.isHTTPOnly == record["httpOnly"] as? Bool,
              (cookie.sameSitePolicy?.rawValue ?? "") == record["sameSite"] as? String else { return nil }
        return cookie
    }
}
