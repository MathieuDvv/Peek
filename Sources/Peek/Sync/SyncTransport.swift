import CryptoKit
import Foundation
import Network
import Security

/// The pairing code is a random TLS pre-shared key. Bonjour advertises only a hash of the code.
nonisolated struct SyncPairing {
    static let serviceType = "_peek-sync._tcp"
    static let account = "peek-sync-pairing"

    let code: String

    init() { code = UUID().uuidString.lowercased() }

    init?(code: String) {
        guard let key = UUID(uuidString: code.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        self.code = key.uuidString.lowercased()
    }

    var serviceName: String {
        SHA256.hash(data: Data(code.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    func parameters(listening: Bool = false) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        let cipher = tls_ciphersuite_t(rawValue: UInt16(TLS_PSK_WITH_AES_128_GCM_SHA256))!
        sec_protocol_options_append_tls_ciphersuite(options, cipher)
        sec_protocol_options_set_peer_authentication_required(options, false)
        let key = Data(code.utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("Peek Sync".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, key as __DispatchData, identity as __DispatchData)

        let websocket = NWProtocolWebSocket.Options()
        websocket.autoReplyPing = true
        // A cookie jar can run to a few megabytes.
        websocket.maximumMessageSize = 16 * 1024 * 1024
        if listening {
            websocket.setClientRequestHandler(.main) { _, headers in
                let fromPage = headers.contains { $0.name.lowercased() == "origin" }
                return NWProtocolWebSocket.Response(status: fromPage ? .reject : .accept, subprotocol: nil)
            }
        }
        let parameters = NWParameters(tls: tls)
        parameters.includePeerToPeer = true
        parameters.defaultProtocolStack.applicationProtocols.insert(websocket, at: 0)
        return parameters
    }
}

/// A TLS WebSocket sending one JSON object per message.
final class SyncSocket {
    private let connection: NWConnection
    var onReady: (() -> Void)?
    var onMessage: (([String: Any]) -> Void)?
    var onWaiting: ((NWError) -> Void)?
    var onClose: (() -> Void)?
    private(set) var isReady = false
    private var closed = false

    init(_ connection: NWConnection) { self.connection = connection }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                switch state {
                case .ready:
                    self.isReady = true
                    self.onReady?()
                    self.receive()
                case .waiting(let error):
                    self.onWaiting?(error)
                case .failed, .cancelled:
                    self.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    func send(_ data: Data) {
        guard isReady else { return }
        let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
        let context = NWConnection.ContentContext(identifier: "peek-sync", metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
    }

    func close() {
        guard !closed else { return }
        closed = true
        isReady = false
        connection.cancel()
        onClose?()
    }

    private func receive() {
        guard isReady else { return }
        connection.receiveMessage { [weak self] content, context, _, error in
            MainActor.assumeIsolated {
                guard let self, self.isReady else { return }
                let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
                    as? NWProtocolWebSocket.Metadata
                guard error == nil, metadata?.opcode != .close else { self.close(); return }
                if let content, let message = (try? JSONSerialization.jsonObject(with: content)) as? [String: Any] {
                    self.onMessage?(message)
                }
                self.receive()
            }
        }
    }
}
