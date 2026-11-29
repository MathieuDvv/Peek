import Foundation
import WebKit

/// Chrome-compatible native messaging: lets extensions talk to helper apps registered for Chrome
/// (for example Apple's iCloud Passwords helper). Peek reads the host's manifest from Chrome's
/// NativeMessagingHosts folders, checks the extension is in `allowed_origins`, starts the helper,
/// and relays length-prefixed JSON over its stdin and stdout, exactly as Chrome does.
final class NativeHost {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    var onMessage: ((Any) -> Void)?
    var onExit: (() -> Void)?

    private static var searchDirectories: [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent("Library/Application Support/Google/Chrome/NativeMessagingHosts"),
            URL(fileURLWithPath: "/Library/Google/Chrome/NativeMessagingHosts"),
            home.appendingPathComponent("Library/Application Support/Chromium/NativeMessagingHosts"),
            URL(fileURLWithPath: "/Library/Application Support/Chromium/NativeMessagingHosts"),
        ]
    }

    /// Starts the host `name` for the extension with `extensionID`, or returns nil if it isn't
    /// installed or doesn't allow this extension.
    init?(name: String, extensionID: String) {
        guard name.range(of: "^[a-z0-9_.]+$", options: .regularExpression) != nil else { return nil }
        let origin = "chrome-extension://\(extensionID)/"
        var found: (path: String, allowed: [String])?
        for dir in Self.searchDirectories {
            let file = dir.appendingPathComponent("\(name).json")
            guard let data = try? Data(contentsOf: file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  json["type"] as? String == "stdio", let path = json["path"] as? String else { continue }
            found = (path, json["allowed_origins"] as? [String] ?? [])
            break
        }
        guard let found, found.allowed.contains(origin), FileManager.default.isExecutableFile(atPath: found.path) else { return nil }

        process.executableURL = URL(fileURLWithPath: found.path)
        process.arguments = [origin]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in self?.onExit?() }
        }
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            Task { @MainActor in self?.ingest(data) }
        }
        do { try process.run() } catch { return nil }
    }

    /// Sends one JSON message: 4-byte native-endian length, then UTF-8 JSON.
    func send(_ message: Any) {
        guard process.isRunning,
              let json = try? JSONSerialization.data(withJSONObject: message, options: [.fragmentsAllowed]) else { return }
        var length = UInt32(json.count).littleEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(json)
        try? input.fileHandleForWriting.write(contentsOf: frame)
    }

    func stop() {
        output.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }

    private func ingest(_ data: Data) {
        guard !data.isEmpty else { return }
        buffer.append(data)
        while buffer.count >= 4 {
            let length = buffer.prefix(4).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            guard buffer.count >= 4 + length else { break }
            let body = buffer.subdata(in: buffer.startIndex + 4 ..< buffer.startIndex + 4 + length)
            buffer.removeSubrange(buffer.startIndex ..< buffer.startIndex + 4 + length)
            if let message = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) {
                onMessage?(message)
            }
        }
    }
}

/// Keeps each extension port connected to its helper process.
final class NativeMessaging {
    static let shared = NativeMessaging()
    private var connections: [ObjectIdentifier: (port: WKWebExtension.MessagePort, host: NativeHost)] = [:]

    enum Failure: LocalizedError {
        case hostNotFound(String)
        var errorDescription: String? {
            switch self { case .hostNotFound(let n): return "Native messaging host not found or not allowed: \(n)" }
        }
    }

    /// `runtime.connectNative`: a long-lived port.
    func connect(_ port: WKWebExtension.MessagePort, for context: WKWebExtensionContext) throws {
        let name = port.applicationIdentifier ?? ""
        guard let host = NativeHost(name: name, extensionID: context.uniqueIdentifier) else { throw Failure.hostNotFound(name) }
        let id = ObjectIdentifier(port)
        connections[id] = (port, host)
        host.onMessage = { [weak port] message in port?.sendMessage(message, completionHandler: nil) }
        host.onExit = { [weak self, weak port] in
            port?.disconnect()
            self?.connections[id] = nil
        }
        port.messageHandler = { [weak host] message, _ in
            if let message { host?.send(message) }
        }
        port.disconnectHandler = { [weak self] _ in
            self?.connections[id]?.host.stop()
            self?.connections[id] = nil
        }
    }

    /// `runtime.sendNativeMessage`: one message, one reply.
    func sendOnce(_ message: Any, to name: String, for context: WKWebExtensionContext, reply: @escaping (Any?, Error?) -> Void) {
        guard let host = NativeHost(name: name, extensionID: context.uniqueIdentifier) else {
            reply(nil, Failure.hostNotFound(name))
            return
        }
        var done = false
        let finish: (Any?, Error?) -> Void = { value, error in
            guard !done else { return }
            done = true
            host.stop()
            reply(value, error)
        }
        host.onMessage = { finish($0, nil) }
        host.onExit = { finish(nil, nil) }
        host.send(message)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { finish(nil, nil) }
    }
}
