import CryptoKit
import Foundation
import WebKit

/// Keeps the everyday cookie stores of the Mac and the iPhone in step over the paired, encrypted nearby
/// connection: a sign-in on one device is a sign-in on the other, and signing out goes across too.
///
/// One instance per connection. Each side sends its whole eligible cookie jar when the exchange starts and
/// again shortly after its jar changes. Both remember (as hashes, across launches) the values the two
/// last agreed on, which tells a change made here apart from one made on the other device:
/// - changed only there → take it; changed only here → keep it, it goes across next;
/// - changed on both → the Mac's wins, so the two always settle on one value;
/// - gone there but unchanged here → signed out there, so remove it here too.
@MainActor
final class CookieSync: NSObject, WKHTTPCookieStoreObserver {
    static let messageType = "cookies"
    /// Asks the other side to send its jar (sharing was just switched on).
    static let requestType = "cookiesRequest"

    /// Bot-check cookies are bound to the device, address and browser that solved the check. Copied to
    /// the other device they fail verification and the site shows its check again, so they stay put.
    private static let deviceBoundPrefixes: [String] = [
        "cf_clearance", "__cf_bm", "_cfuvid", "__cflb", "cf_chl", "datadome", "_px", "ak_bmsc", "bm_sv", "bm_sz",
        "bm_mi", "_abck", "incap_ses", "visid_incap", "reese84", "aws-waf-token", "__ddg", "_dd_s", "akavpau",
    ]
    private static let maxCookies = 5000
    private static let baseKey = "cookieSyncBase"

    private let store: WKHTTPCookieStore
    private let send: ([String: Any]) -> Void
    /// On a value changed on both devices since they last agreed, this side's stands (the Mac).
    private let winsConflicts: Bool
    /// Cookie key → hash of the value both devices last agreed on.
    private var base: [String: String]
    private var lastSent: [String: String]?
    private var pending: Task<Void, Never>?
    private var applying = false
    private(set) var isActive = false

    init(store: WKHTTPCookieStore, winsConflicts: Bool, send: @escaping ([String: Any]) -> Void) {
        self.store = store
        self.winsConflicts = winsConflicts
        self.send = send
        base = UserDefaults.standard.dictionary(forKey: Self.baseKey) as? [String: String] ?? [:]
        super.init()
    }

    /// Starts listening for local changes. `share` sends the local jar now (the side that opens the exchange).
    func start(share: Bool) {
        if !isActive {
            isActive = true
            store.add(self)
        }
        if share { shareAgain() }
    }

    /// Sends the whole jar even if it hasn't changed (the other side just joined in).
    func shareAgain() {
        lastSent = nil
        schedule(after: 0)
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        pending?.cancel()
        pending = nil
        store.remove(self)
    }

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor [weak self] in
            guard let self, self.isActive, !self.applying else { return }
            self.schedule(after: 1.5)
        }
    }

    private func schedule(after seconds: Double) {
        pending?.cancel()
        pending = Task { [weak self] in
            if seconds > 0 { try? await Task.sleep(for: .seconds(seconds)) }
            guard !Task.isCancelled, let self, self.isActive else { return }
            await self.share()
        }
    }

    private func share() async {
        let cookies = await store.allCookies()
        var values: [String: String] = [:]
        var records: [[String: Any]] = []
        for cookie in cookies where Self.eligible(cookie) {
            guard records.count < Self.maxCookies, let record = Self.encode(cookie) else { continue }
            values[Self.key(cookie)] = Self.hash(cookie.value)
            records.append(record)
        }
        guard isActive, values != lastSent else { return }
        lastSent = values
        send(["type": Self.messageType, "cookies": records])
    }

    /// The other device's jar arrived.
    func receive(_ message: [String: Any]) {
        guard isActive, let records = message["cookies"] as? [[String: Any]] else { return }
        let incoming = records.prefix(Self.maxCookies).compactMap(Self.decode)
        let answer = lastSent == nil
        Task {
            let local = await store.allCookies().filter(Self.eligible)
            let mine = Dictionary(local.map { (Self.key($0), $0) }, uniquingKeysWith: { a, _ in a })
            var theirs = Set<String>()
            var toSet: [HTTPCookie] = []
            var toDelete: [HTTPCookie] = []
            for cookie in incoming {
                let key = Self.key(cookie)
                theirs.insert(key)
                let their = Self.hash(cookie.value)
                let own = mine[key].map { Self.hash($0.value) }
                if own == their { base[key] = their; continue }
                let changedHere = own != base[key]
                let changedThere = their != base[key]
                if changedHere && (!changedThere || winsConflicts) { continue }
                toSet.append(cookie)
                base[key] = their
            }
            // Agreed on before, gone there now: signed out there. Remove it here unless it changed here since.
            for key in base.keys where !theirs.contains(key) {
                guard let own = mine[key] else { base[key] = nil; continue }
                if Self.hash(own.value) == base[key] {
                    toDelete.append(own)
                    base[key] = nil
                }
            }
            UserDefaults.standard.set(base, forKey: Self.baseKey)
            guard isActive else { return }
            applying = true
            for cookie in toSet { await store.setCookie(cookie) }
            for cookie in toDelete { await store.deleteCookie(cookie) }
            applying = false
            // The side that answers sends its own jar once it has the other's; a merge goes back across.
            if answer { schedule(after: 0) } else if !toSet.isEmpty || !toDelete.isEmpty { schedule(after: 1) }
        }
    }

    // MARK: Cookies

    private static func key(_ cookie: HTTPCookie) -> String {
        "\(cookie.name)|\(cookie.domain.lowercased())|\(cookie.path)"
    }

    private static func hash(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    private static func eligible(_ cookie: HTTPCookie) -> Bool {
        let name = cookie.name.lowercased()
        guard !cookie.domain.isEmpty, cookie.value.utf8.count <= 4096,
              !name.contains("captcha"), !deviceBoundPrefixes.contains(where: { name.hasPrefix($0) }),
              (cookie.expiresDate ?? .distantFuture) > Date(),
              cookie.properties?.keys.contains(where: { $0.rawValue.localizedCaseInsensitiveContains("partition") }) != true
        else { return false }
        let host = cookie.domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return host.contains(".") && !host.hasSuffix(".localhost") && !host.hasSuffix(".local")
    }

    private static func encode(_ cookie: HTTPCookie) -> [String: Any]? {
        guard let properties = cookie.properties else { return nil }
        let fields = Dictionary(uniqueKeysWithValues: properties.map { key, value in
            (key.rawValue, (value as? URL)?.absoluteString as Any? ?? value)
        })
        guard let data = try? PropertyListSerialization.data(fromPropertyList: fields, format: .binary, options: 0),
              data.count <= 8_192 else { return nil }
        return ["data": data.base64EncodedString()]
    }

    private static func decode(_ record: [String: Any]) -> HTTPCookie? {
        guard let encoded = record["data"] as? String, encoded.utf8.count <= 11_000,
              let data = Data(base64Encoded: encoded),
              let fields = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
        else { return nil }
        let properties = Dictionary(uniqueKeysWithValues: fields.map { (HTTPCookiePropertyKey($0.key), $0.value) })
        guard let cookie = HTTPCookie(properties: properties), eligible(cookie) else { return nil }
        return cookie
    }
}
