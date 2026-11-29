import AppKit
import CryptoKit
import Network

/// "Sign in with ChatGPT" for open-source local apps: OAuth with PKCE through a loopback redirect,
/// with requests billed to the user's ChatGPT plan (scope `chatgpt.tokens.use.direct`).
/// https://developers.openai.com/siwc/token-sharing-open-source/sign-in
final class ChatGPTAccount {
    static let shared = ChatGPTAccount()

    enum Failure: LocalizedError {
        case notConnected, cancelled, timedOut, missingScope, server(String)
        var errorDescription: String? {
            switch self {
            case .notConnected: return "Connect your ChatGPT account in Peek ▸ Settings to use Ask."
            case .cancelled: return "Sign-in was cancelled."
            case .timedOut: return "Sign-in timed out. Try again."
            case .missingScope: return "ChatGPT didn't grant plan usage to Peek. Try connecting again and allow \"Use your ChatGPT plan\"."
            case .server(let s): return s
            }
        }
    }

    private static let authorizeURL = "https://auth.openai.com/api/accounts/authorize"
    private static let tokenURL = "https://auth.openai.com/api/accounts/oauth/token"
    private static let scope = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    private static let resource = "https://api.openai.com/v1"
    private static let ports: [UInt16] = [1455, 1456, 1457, 1458]
    private let d = UserDefaults.standard
    private static let accountSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 15
        return URLSession(configuration: config)
    }()

    var isConnected: Bool { Keychain.get("chatgpt-refresh") != nil }
    var email: String? { d.string(forKey: "chatgptEmail") }
    var model: String? {
        get { d.string(forKey: "chatgptModel") }
        set { d.set(newValue, forKey: "chatgptModel") }
    }

    /// The client id ChatGPT issued to this install on first sign-in (reused afterwards).
    private var clientID: String? {
        get { d.string(forKey: "chatgptClientID") }
        set { d.set(newValue, forKey: "chatgptClientID") }
    }

    /// Identifies this Mac's copy of Peek to ChatGPT. OpenAI accepts `urn:uuid:<UUIDv4>`, generated once
    /// and reused ("Choose and persist the host ID before its first sign-in").
    private var hostID: String {
        if let id = d.string(forKey: "chatgptHostID"), id.hasPrefix("urn:uuid:") { return id }
        let id = "urn:uuid:" + UUID().uuidString.lowercased()
        d.set(id, forKey: "chatgptHostID")
        return id
    }

    private var listener: NWListener?
    private var pending: CheckedContinuation<[String: String], Error>?
    private var tokenRefresh: Task<String, Error>?

    // MARK: Connect

    func connect() async throws {
        let verifier = Self.randomURLSafe(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncoded
        let state = Self.randomURLSafe(24)
        let nonce = Self.randomURLSafe(24)
        let port = try startListener()
        let redirect = "http://127.0.0.1:\(port)/auth/callback"
        let firstTime = clientID == nil

        var c = URLComponents(string: Self.authorizeURL)!
        var items: [URLQueryItem] = [
            .init(name: "response_type", value: "code"),
            .init(name: "client_id", value: clientID ?? "dynamic_agent_client"),
            .init(name: "redirect_uri", value: redirect),
            .init(name: "scope", value: Self.scope),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
            .init(name: "state", value: state),
            .init(name: "nonce", value: nonce),
            .init(name: "resource", value: Self.resource),
            .init(name: "ext_agent_host_id", value: hostID),
        ]
        if firstTime { items.append(.init(name: "agent_name_hint", value: "Peek")) }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        c.percentEncodedQueryItems = items.map {
            URLQueryItem(name: $0.name, value: $0.value?.addingPercentEncoding(withAllowedCharacters: allowed))
        }
        guard let url = c.url else { return }

        // Sign in inside Peek, in a new tab.
        if let w = AppDelegate.shared.current { w.openTab(url: url) } else { NSWorkspace.shared.open(url) }

        let params: [String: String]
        do { params = try await waitForCallback(timeout: 300) } catch { stopListener(); throw error }
        stopListener()
        guard params["state"] == state else { throw Failure.server("Sign-in response didn't match. Try again.") }
        if let err = params["error"] { throw Failure.server(params["error_description"] ?? err) }
        guard let code = params["code"] else { throw Failure.cancelled }
        if let issued = params["client_id"], issued != "dynamic_agent_client" { clientID = issued }

        let json = try await tokenRequest([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirect,
            "client_id": clientID ?? "dynamic_agent_client",
            "code_verifier": verifier,
            "resource": Self.resource,
        ])
        if let issued = json["client_id"] as? String, issued != "dynamic_agent_client" { clientID = issued }
        try store(json)
        clearModelCache()
    }

    func disconnect() {
        modelLoad?.cancel()
        modelLoad = nil
        tokenRefresh?.cancel()
        tokenRefresh = nil
        Keychain.set(nil, account: "chatgpt-access")
        Keychain.set(nil, account: "chatgpt-refresh")
        d.removeObject(forKey: "chatgptExpiry")
        d.removeObject(forKey: "chatgptEmail")
        clearModelCache()
    }

    private func clearModelCache() {
        d.removeObject(forKey: "chatgptModels")
        d.removeObject(forKey: "chatgptModelCatalog")
        model = nil
    }

    // MARK: Tokens

    /// A valid access token, refreshed when it is about to expire.
    func accessToken() async throws -> String {
        guard let refresh = Keychain.get("chatgpt-refresh") else { throw Failure.notConnected }
        let expiry = d.object(forKey: "chatgptExpiry") as? Date ?? .distantPast
        if let access = Keychain.get("chatgpt-access"), expiry.timeIntervalSinceNow > 60 { return access }
        if let tokenRefresh { return try await tokenRefresh.value }
        let task = Task {
            defer { if !Task.isCancelled { tokenRefresh = nil } }
            return try await refreshAccessToken(using: refresh)
        }
        tokenRefresh = task
        return try await task.value
    }

    private func refreshAccessToken(using refresh: String) async throws -> String {
        do {
            let json = try await tokenRequest([
                "grant_type": "refresh_token",
                "refresh_token": refresh,
                "client_id": clientID ?? "dynamic_agent_client",
                "resource": Self.resource,
            ])
            try Task.checkCancellation()
            try store(json)
        } catch Failure.server(let msg) where Self.isDeadRefresh(msg) {
            try Task.checkCancellation()
            disconnect()
            throw Failure.notConnected
        }
        guard let access = Keychain.get("chatgpt-access") else { throw Failure.notConnected }
        return access
    }

    private static func isDeadRefresh(_ msg: String) -> Bool {
        ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
         "refresh_token_invalidated", "refresh_token_reused"].contains { msg.contains($0) }
    }

    private func store(_ json: [String: Any]) throws {
        if let scope = json["scope"] as? String, !scope.contains("chatgpt.tokens.use.direct") { throw Failure.missingScope }
        guard let access = json["access_token"] as? String else { throw Failure.server("ChatGPT didn't return a token.") }
        Keychain.set(access, account: "chatgpt-access")
        if let refresh = json["refresh_token"] as? String { Keychain.set(refresh, account: "chatgpt-refresh") }
        let ttl = (json["expires_in"] as? Double) ?? 3600
        d.set(Date().addingTimeInterval(ttl), forKey: "chatgptExpiry")
        if let idToken = json["id_token"] as? String, let email = Self.claim("email", in: idToken) {
            d.set(email, forKey: "chatgptEmail")
        }
    }

    private func tokenRequest(_ form: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: Self.tokenURL)!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        req.httpBody = form.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? $0.value)" }
            .joined(separator: "&").data(using: .utf8)
        let (data, resp) = try await Self.accountSession.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            let err = (json["error"] as? String) ?? ((json["error"] as? [String: Any])?["code"] as? String) ?? "error"
            let desc = (json["error_description"] as? String) ?? ((json["error"] as? [String: Any])?["message"] as? String) ?? ""
            throw Failure.server("\(err) \(desc)".trimmingCharacters(in: .whitespaces))
        }
        return json
    }

    // MARK: Models

    struct Model: Codable {
        let slug: String
        let displayName: String

        enum CodingKeys: String, CodingKey {
            case slug
            case displayName = "display_name"
        }
    }

    private var modelLoad: Task<[Model], Error>?

    func availableModels() async throws -> [Model] {
        if let modelLoad { return try await modelLoad.value }
        let task = Task {
            defer { if !Task.isCancelled { modelLoad = nil } }
            return try await fetchModels()
        }
        modelLoad = task
        return try await task.value
    }

    private func fetchModels() async throws -> [Model] {
        let token = try await accessToken()
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await Self.accountSession.data(for: req)
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = status == 401
                ? "ChatGPT rejected your session. Disconnect and reconnect."
                : "Couldn't load ChatGPT models (HTTP \(status))."
            throw Failure.server(message)
        }
        let list = try Self.displayModels(from: data)
        d.set(try JSONEncoder().encode(list), forKey: "chatgptModelCatalog")
        d.removeObject(forKey: "chatgptModels")
        if !list.contains(where: { $0.slug == model }) { model = list.first?.slug }
        return list
    }

    static func displayModels(from data: Data) throws -> [Model] {
        struct Catalog: Decodable {
            struct Entry: Decodable {
                let slug: String?
                let displayName: String?
                let visibility: String?
            }
            let models: [Entry]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let catalog = try? decoder.decode(Catalog.self, from: data) else {
            throw Failure.server("ChatGPT returned an unreadable model list.")
        }
        return catalog.models.compactMap {
            guard $0.visibility == "list", let slug = $0.slug, !slug.isEmpty else { return nil }
            let name = $0.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? slug
            return Model(slug: slug, displayName: name)
        }
    }

    var cachedModels: [Model] {
        if let data = d.data(forKey: "chatgptModelCatalog") {
            return (try? JSONDecoder().decode([Model].self, from: data)) ?? []
        }
        return (d.stringArray(forKey: "chatgptModels") ?? []).map {
            Model(slug: $0, displayName: $0)
        }
    }

    // MARK: Loopback redirect

    private func startListener() throws -> UInt16 {
        for port in Self.ports {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
            params.allowLocalEndpointReuse = true
            guard let l = try? NWListener(using: params) else { continue }
            l.newConnectionHandler = { [weak self] conn in
                MainActor.assumeIsolated { self?.handle(conn) }
            }
            l.start(queue: .main)
            listener = l
            return port
        }
        throw Failure.server("Couldn't open a local port for the ChatGPT sign-in.")
    }

    private func stopListener() {
        listener?.cancel()
        listener = nil
    }

    private func waitForCallback(timeout: TimeInterval) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { k in
            pending = k
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, let k = self.pending else { return }
                self.pending = nil
                k.resume(throwing: Failure.timedOut)
            }
        }
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: .main)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, _, _ in
            MainActor.assumeIsolated {
                let request = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                let firstLine = request.split(separator: "\r\n").first.map(String.init) ?? ""
                let path = firstLine.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                guard path.hasPrefix("/auth/callback") else {
                    conn.send(content: Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8),
                              completion: .contentProcessed { _ in conn.cancel() })
                    return
                }
                var params: [String: String] = [:]
                for item in URLComponents(string: "http://127.0.0.1" + path)?.queryItems ?? [] { params[item.name] = item.value ?? "" }
                let ok = params["code"] != nil
                let body = """
                <html><head><meta name="color-scheme" content="light dark"><title>Peek</title></head>
                <body style="font:16px -apple-system;display:flex;height:90vh;align-items:center;justify-content:center">
                <div style="text-align:center"><h2>\(ok ? "ChatGPT is connected to Peek" : "Sign-in didn't complete")</h2>
                <p style="color:gray">You can close this tab.</p></div></body></html>
                """
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n" + body
                conn.send(content: Data(response.utf8), completion: .contentProcessed { _ in conn.cancel() })
                if let k = self?.pending {
                    self?.pending = nil
                    k.resume(returning: params)
                }
            }
        }
    }

    // MARK: Helpers

    private static func randomURLSafe(_ bytes: Int) -> String {
        var b = [UInt8](repeating: 0, count: bytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes, &b)
        return Data(b).base64URLEncoded
    }

    private static func claim(_ name: String, in jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var s = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let data = Data(base64Encoded: s),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj[name] as? String
    }
}

extension Data {
    var base64URLEncoded: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
