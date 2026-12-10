import Foundation
import Network
import Observation
import UIKit
import WebKit

/// A tab open in Peek on the Mac, as the Mac last described it.
struct MacTab: Identifiable, Equatable {
    let id: String
    let title: String
    let url: URL?
    let color: UIColor?
    let icon: Data?
    let pinned: Bool
    let active: Bool
    let front: Bool

    var host: String { url?.displayHost ?? "" }

    /// The site's letter for its tile: "en.wikipedia.org" → W, not E.
    var initial: String {
        let parts = (url?.host ?? "").lowercased().split(separator: ".").filter { !["www", "m", "en", "mobile"].contains($0) }
        let name = parts.count > 1 ? parts[parts.count - 2] : parts.first ?? ""
        return String(name.prefix(1)).uppercased()
    }
}

struct SyncedPage: Identifiable {
    let url: URL
    let title: String
    var id: URL { url }
    var name: String { title.isEmpty ? url.displayHost : title }

    init?(_ fields: [String: String]) {
        guard let raw = fields["url"], let url = URL(string: raw), url.host != nil,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        self.url = url
        self.title = fields["title"] ?? ""
    }

    func matches(_ query: String) -> Bool {
        name.localizedCaseInsensitiveContains(query) || url.displayHost.localizedCaseInsensitiveContains(query)
    }
}

/// Reconnects to the paired Mac while Peek is running.
@Observable
final class SyncLink {
    private var pairing = Keychain.get(SyncPairing.account).flatMap(SyncPairing.init(code:))
    private(set) var connected = false
    private(set) var cloudStatus = ""
    private(set) var hasCloudTabs = false
    var siteTransferMessage: String?
    @ObservationIgnored private var siteRequest: (id: UUID, host: String, expires: Date)?
    @ObservationIgnored private var siteTimeout: Task<Void, Never>?
    @ObservationIgnored var onSiteTransfer: ((String) -> Void)?
    @ObservationIgnored private var cookieSync: CookieSync?
    private(set) var history: [SyncedPage] = []
    /// Extensions installed in Peek on the Mac, as it last listed them.
    private(set) var macExtensions: [MacExtension] = []
    @ObservationIgnored private var packageRequests: [String: CheckedContinuation<Data, Error>] = [:]
    private(set) var bookmarks: [SyncedPage] = []
    @ObservationIgnored var phoneSnapshot: (() -> [[String: Any]])?
    @ObservationIgnored private let cloud = CloudTabExchange()
    @ObservationIgnored private var cloudSnapshot: [String: Any]?
    private(set) var status = ""
    private(set) var device = "Mac"
    /// The Mac can answer Ask: its AI features are on and it's signed in to ChatGPT.
    private(set) var askReady = false
    /// Which model the Mac answers with ("ChatGPT" or "Apple Intelligence").
    private(set) var askModel = "ChatGPT"
    private(set) var tabs: [MacTab] = []
    /// Where each Mac tab is, as the Mac last said.
    private(set) var scroll: [String: ScrollSpot] = [:]

    var front: MacTab? { tabs.first(where: \.front) }
    var pins: [MacTab] { tabs.filter(\.pinned) }

    @ObservationIgnored var onState: (() -> Void)?
    @ObservationIgnored var onScroll: ((_ id: String, _ spot: ScrollSpot) -> Void)?
    @ObservationIgnored var onAnswer: ((_ message: [String: Any]) -> Void)?
    @ObservationIgnored private var socket: SyncSocket?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var endpoints: Set<NWEndpoint> = []
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var libraryRefresh: Task<Void, Never>?
    @ObservationIgnored private var retry: Task<Void, Never>?

    var hasPairing: Bool { pairing != nil }

    func pair(with code: String) {
        guard let pairing = SyncPairing(code: code) else {
            status = "Check the pairing code from Peek on your Mac."
            return
        }
        guard Keychain.set(pairing.code, account: SyncPairing.account) else {
            status = "Couldn’t save the pairing code."
            return
        }
        self.pairing = pairing
        connect()
    }

    func connect() {
        guard browser == nil, let pairing else { return }
        cloud.start(pairing: pairing, side: "phone", peer: "mac", snapshot: { [weak self] in
            guard let self else { return nil }
            return ["type": "phoneState", "tabs": self.phoneSnapshot?() ?? []]
        }, receive: { [weak self] state in
            guard let self else { return }
            self.cloudSnapshot = state
            self.hasCloudTabs = state != nil
            if let library = state?["library"] as? [String: Any] { self.updateLibrary(library) }
            else if state == nil, !self.connected { self.updateLibrary([:]) }
            if !self.connected {
                if let state { self.updateTabs(from: state) } else { self.clearState() }
            }
        }, status: { [weak self] status in
            self?.cloudStatus = status
        })
        status = "Looking for Peek nearby…"
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        let browser = NWBrowser(for: .bonjour(type: SyncPairing.serviceType, domain: nil), using: parameters)
        self.browser = browser
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                if case .waiting(.dns(let code)) = state, code == kDNSServiceErr_PolicyDenied {
                    self.status = "Allow Local Network access for Peek in iPhone Settings."
                } else if case .failed = state {
                    self.browser = nil
                    browser.cancel()
                    self.status = "Couldn’t discover Peek nearby."
                }
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            MainActor.assumeIsolated {
                guard let self, let browser, self.browser === browser else { return }
                self.endpoints = Set(results.compactMap { result in
                    guard case .service(let name, _, _, _) = result.endpoint,
                          name == pairing.serviceName else { return nil }
                    return result.endpoint
                })
                if self.endpoints.isEmpty, self.socket == nil {
                    self.status = "Keep Peek open on your Mac to connect nearby."
                }
                self.connectToDiscoveredMac()
            }
        }
        browser.start(queue: .main)
    }

    private func connectToDiscoveredMac() {
        guard socket == nil, let pairing, let endpoint = endpoints.first else { return }
        retry?.cancel()
        retry = nil
        status = "Connecting to Peek nearby…"
        let socket = SyncSocket(NWConnection(to: endpoint, using: pairing.parameters()))
        self.socket = socket
        socket.onReady = { [weak self] in
            self?.send(["type": "hello", "name": UIDevice.current.name])
            self?.publishPhoneTabs()
            self?.libraryRefresh?.cancel()
            self?.libraryRefresh = Task { [weak self] in
                while !Task.isCancelled {
                    self?.send(["type": "library"])
                    do { try await Task.sleep(for: .seconds(20)) } catch { return }
                }
            }
        }
        socket.onMessage = { [weak self] in self?.handle($0) }
        socket.onWaiting = { [weak self] error in
            if case .dns(let code) = error, code == kDNSServiceErr_PolicyDenied {
                self?.status = "Allow Local Network access for Peek in iPhone Settings."
            } else {
                self?.status = "Waiting for Peek on your Mac…"
            }
        }
        socket.onClose = { [weak self] in
            guard let self else { return }
            self.socket = nil
            self.libraryRefresh?.cancel()
            self.libraryRefresh = nil
            self.deadline?.cancel()
            self.deadline = nil
            self.endpoints.remove(endpoint)
            self.clearState()
            self.status = "Couldn’t reach Peek. Retrying…"
            self.retry = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard let self else { return }
                if self.endpoints.isEmpty {
                    self.browser?.cancel()
                    self.browser = nil
                    self.connect()
                } else { self.connectToDiscoveredMac() }
            }
        }
        deadline = Task { [weak socket] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            socket?.close()
        }
        socket.start()
    }

    func disconnect() {
        guard Keychain.set(nil, account: SyncPairing.account) else {
            status = "Couldn’t remove the pairing code."
            return
        }
        pairing = nil
        cloud.stop()
        cloudSnapshot = nil
        hasCloudTabs = false
        cloudStatus = ""
        updateLibrary([:])
        libraryRefresh?.cancel()
        libraryRefresh = nil
        browser?.cancel()
        browser = nil
        endpoints = []
        deadline?.cancel()
        deadline = nil
        retry?.cancel()
        retry = nil
        socket?.onClose = nil
        socket?.close()
        socket = nil
        status = ""
        device = "Mac"
        clearState()
    }

    private func clearState() {
        macExtensions = []
        for (_, request) in packageRequests { request.resume(throwing: SyncLinkError.disconnected) }
        packageRequests = [:]
        cookieSync?.stop()
        cookieSync = nil
        if siteRequest != nil {
            siteTransferMessage = "The nearby connection closed before the copy finished."
            siteRequest = nil
        }
        siteTimeout?.cancel()
        siteTimeout = nil
        connected = false
        askReady = false
        tabs = []
        scroll = [:]
        if let cloudSnapshot { updateTabs(from: cloudSnapshot) } else { onState?() }
    }

    private func updateTabs(from json: [String: Any]) {
        device = json["device"] as? String ?? "Mac"
        tabs = (json["tabs"] as? [[String: Any]] ?? []).compactMap { t in
            guard let id = t["id"] as? String, let raw = t["url"] as? String, let url = URL(string: raw),
                  url.host != nil, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
            return MacTab(id: id, title: t["title"] as? String ?? "", url: url,
                          color: (t["color"] as? String).flatMap(UIColor.css),
                          icon: (t["icon"] as? String).flatMap { $0.count <= 10_000 ? Data(base64Encoded: $0) : nil },
                          pinned: t["pinned"] as? Bool ?? false,
                          active: t["active"] as? Bool ?? false, front: t["front"] as? Bool ?? false)
        }
        let ids = Set(tabs.map(\.id))
        scroll = scroll.filter { ids.contains($0.key) }
        if !connected, let reading = json["reading"] as? [String: Any],
           let id = reading["id"] as? String, ids.contains(id), let spot = ScrollSpot(json: reading["spot"]) {
            scroll[id] = spot
        }
        onState?()
    }

    func publishPhoneTabs() {
        guard socket?.isReady == true else { return }
        send(["type": "phoneState", "tabs": phoneSnapshot?() ?? []])
    }

    private func updateLibrary(_ library: [String: Any]) {
        history = (library["history"] as? [[String: String]] ?? []).compactMap(SyncedPage.init)
        bookmarks = (library["bookmarks"] as? [[String: String]] ?? []).compactMap(SyncedPage.init)
    }

    private func handle(_ json: [String: Any]) {
        switch json["type"] as? String {
        case "state":
            deadline?.cancel()
            deadline = nil
            askReady = json["ask"] as? Bool ?? false
            askModel = json["askModel"] as? String ?? "ChatGPT"
            connected = true
            updateTabs(from: json)
            status = "Connected to \(device)"
        case "scroll":
            guard let id = json["id"] as? String, let spot = ScrollSpot(json: json) else { return }
            scroll[id] = spot
            onScroll?(id, spot)
        case "siteSignIn":
            receiveSiteTransfer(json)
        case CookieSync.messageType:
            guard Settings.syncCookies else { return }
            if cookieSync == nil {
                let sync = CookieSync(store: WKWebsiteDataStore.default().httpCookieStore, winsConflicts: false) { [weak self] in
                    self?.send($0)
                }
                sync.start(share: false)
                cookieSync = sync
            }
            cookieSync?.receive(json)
        case "extensions":
            macExtensions = (json["items"] as? [[String: Any]] ?? []).compactMap { item in
                guard let id = item["id"] as? String, let name = item["name"] as? String else { return nil }
                return MacExtension(id: id, name: name, fromStore: item["fromStore"] as? Bool ?? false,
                                    enabled: item["enabled"] as? Bool ?? true)
            }
        case "extensionPackage":
            guard let id = json["id"] as? String, let request = packageRequests.removeValue(forKey: id) else { return }
            if let zip = (json["zip"] as? String).flatMap({ Data(base64Encoded: $0) }) {
                request.resume(returning: zip)
            } else {
                request.resume(throwing: SyncLinkError.message(json["error"] as? String ?? "The Mac couldn’t send it."))
            }
        case "library":
            if let library = json["library"] as? [String: Any] { updateLibrary(library) }
        case "answer":
            onAnswer?(json)
        default: break
        }
    }

    /// Asks the Mac what extensions it has.
    func requestExtensions() {
        if socket?.isReady == true { send(["type": "extensions"]) }
    }

    /// One Mac extension's files, zipped.
    func fetchExtension(_ id: String) async throws -> Data {
        guard socket?.isReady == true else { throw SyncLinkError.disconnected }
        packageRequests.removeValue(forKey: id)?.resume(throwing: CancellationError())
        return try await withCheckedThrowingContinuation { continuation in
            packageRequests[id] = continuation
            send(["type": "extensionPackage", "id": id])
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                self?.packageRequests.removeValue(forKey: id)?.resume(throwing: SyncLinkError.message("The Mac took too long to answer."))
            }
        }
    }

    /// Follows the "Share sign-ins" switch: on asks the Mac for its jar, off stops listening to it.
    func updateCookieSync() {
        if Settings.syncCookies {
            if socket?.isReady == true { send(["type": CookieSync.requestType]) }
        } else {
            cookieSync?.stop()
            cookieSync = nil
        }
    }

    func requestSiteSignIn(_ url: URL) {
        guard connected, siteRequest == nil, let host = SiteCookieTransfer.host(for: url) else { return }
        var origin = URLComponents()
        origin.scheme = "https"
        origin.host = host
        guard let address = origin.url else { return }
        let id = UUID()
        siteRequest = (id, host, Date().addingTimeInterval(60))
        siteTransferMessage = "Approve the request in Peek on your Mac to copy the saved sign-in for \(host)."
        send(["type": "siteSignIn", "id": id.uuidString, "url": address.absoluteString])
        siteTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            guard let self, self.siteRequest?.id == id else { return }
            self.siteRequest = nil
            self.siteTransferMessage = "The Mac did not approve the request in time."
        }
    }

    private func receiveSiteTransfer(_ result: [String: Any]) {
        guard let request = siteRequest, request.expires > Date(), request.id.uuidString == result["id"] as? String,
              request.host == result["host"] as? String else { return }
        if let error = result["error"] as? String {
            siteRequest = nil
            siteTimeout?.cancel()
            siteTransferMessage = error
            return
        }
        let records = result["cookies"] as? [[String: Any]] ?? []
        let cookies = records.prefix(50).compactMap { SiteCookieTransfer.decode($0, host: request.host) }
        Task {
            let store = WKWebsiteDataStore.default().httpCookieStore
            for cookie in cookies {
                guard siteRequest?.id == request.id, connected else { return }
                await store.setCookie(cookie)
            }
            guard siteRequest?.id == request.id, connected else { return }
            siteRequest = nil
            siteTimeout?.cancel()
            if cookies.isEmpty {
                siteTransferMessage = "There were no compatible saved cookies to copy."
            } else {
                onSiteTransfer?(request.host)
                siteTransferMessage = "Copied saved cookies for \(request.host). The site may still ask you to sign in."
            }
        }
    }

    // MARK: Phone → Mac

    /// A question for Ask, answered by the Mac. `page` is the page it's about, if any.
    func ask(id: String, question: String, history: [[String: String]], page: [String: Any]?) {
        var message: [String: Any] = ["type": "ask", "id": id, "question": question, "history": history]
        if let page { message["page"] = page }
        send(message)
    }

    func cancelAsk(_ id: String) { send(["type": "cancelAsk", "id": id]) }

    func open(_ url: URL) { send(["type": "open", "url": url.absoluteString]) }

    func activate(_ id: String) { send(["type": "activate", "id": id]) }

    /// The phone leads: move the Mac's copy of the page.
    func scroll(_ id: String, to spot: ScrollSpot) {
        scroll[id] = spot
        var message = spot.json
        message["type"] = "scroll"
        message["id"] = id
        send(message)
    }

    private func send(_ message: [String: Any]) {
        guard let socket, let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        socket.send(data)
    }
}

struct MacExtension: Identifiable, Hashable {
    let id: String
    let name: String
    let fromStore: Bool
    let enabled: Bool
}

enum SyncLinkError: LocalizedError {
    case disconnected, message(String)
    var errorDescription: String? {
        switch self {
        case .disconnected: "Your Mac isn’t connected nearby."
        case .message(let text): text
        }
    }
}
