import CloudKit
import CryptoKit
import Foundation
import OSLog

/// Publishes one encrypted tab snapshot per side in the user's private iCloud database.
final class CloudTabExchange {
    static var available: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        // A Bool from scripts/build.sh and the iPhone's plist, "YES" from Xcode's build setting.
        Bundle.main.object(forInfoDictionaryKey: "PeekCloudSync") as? Bool == true
            || Bundle.main.object(forInfoDictionaryKey: "PeekCloudSync") as? String == "YES"
        #endif
    }

    private let logger = Logger(subsystem: "app.peek.sync", category: "iCloud")
    private var task: Task<Void, Never>?
    private var cleanup: Task<Void, Never>?
    private var removeSnapshot: (() async throws -> Void)?

    func start(pairing: SyncPairing, side: String, peer: String,
               snapshot: @escaping () async -> [String: Any]?,
               receive: @escaping ([String: Any]?) -> Void,
               status: @escaping (String) -> Void) {
        guard Self.available, task == nil else { return }
        let container = CKContainer(identifier: "iCloud.app.peek.Peek")
        let database = container.privateCloudDatabase
        let key = SymmetricKey(data: SHA256.hash(data: Data(("Peek Cloud Sync " + pairing.code).utf8)))
        let ownID = CKRecord.ID(recordName: "\(pairing.serviceName)-\(side)")
        let peerID = CKRecord.ID(recordName: "\(pairing.serviceName)-\(peer)")

        removeSnapshot = { _ = try await database.deleteRecord(withID: ownID) }
        let priorCleanup = cleanup
        task = Task {
            await priorCleanup?.value
            var lastWritten: Data?
            var lastReceived: Data?
            var writeRecord: CKRecord?
            while !Task.isCancelled {
                do {
                    guard try await container.accountStatus() == .available else {
                        try Task.checkCancellation()
                        if lastReceived != nil { lastReceived = nil; receive(nil) }
                        lastWritten = nil
                        writeRecord = nil
                        status("Sign in to iCloud on both devices.")
                        try await Task.sleep(for: .seconds(25))
                        continue
                    }
                    var sawPeer = false
                    if let record = try await Self.record(peerID, in: database),
                       let data = record["payload"] as? Data {
                        let box = try AES.GCM.SealedBox(combined: data)
                        let decoded = try AES.GCM.open(box, using: key, authenticating: Data(peerID.recordName.utf8))
                        try Task.checkCancellation()
                        if decoded != lastReceived,
                           let snapshot = try JSONSerialization.jsonObject(with: decoded) as? [String: Any] {
                            lastReceived = decoded
                            receive(snapshot)
                        }
                        sawPeer = true
                    } else if lastReceived != nil {
                        try Task.checkCancellation()
                        lastReceived = nil
                        receive(nil)
                    }

                    if let current = await snapshot() {
                        let data = try JSONSerialization.data(withJSONObject: current, options: .sortedKeys)
                        if data != lastWritten {
                            if writeRecord == nil { writeRecord = try await Self.record(ownID, in: database) }
                            let record = writeRecord ?? CKRecord(recordType: "PeekTabSnapshot", recordID: ownID)
                            let box = try AES.GCM.seal(data, using: key, authenticating: Data(ownID.recordName.utf8))
                            record["payload"] = box.combined
                            try Task.checkCancellation()
                            writeRecord = try await database.save(record)
                            lastWritten = data
                        }
                    }
                    try Task.checkCancellation()
                    status(sawPeer ? "Tabs synced with iCloud" : "Waiting for the other device in iCloud")
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    writeRecord = nil
                    let code = (error as NSError).code
                    logger.error("iCloud sync request failed, code \(code, privacy: .public)")
                    status("iCloud sync is unavailable. Retrying…")
                }
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
            }
        }
    }

    func stop() {
        guard let task else { return }
        task.cancel()
        self.task = nil
        let removeSnapshot = removeSnapshot
        self.removeSnapshot = nil
        cleanup = Task {
            await task.value
            try? await removeSnapshot?()
        }
    }

    private static func record(_ id: CKRecord.ID, in database: CKDatabase) async throws -> CKRecord? {
        do { return try await database.record(for: id) }
        catch let error as CKError where error.code == .unknownItem { return nil }
    }
}
