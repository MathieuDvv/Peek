import ActivityKit
import Observation
import UIKit
import WebKit

/// Files the web hands over instead of showing (PDF links marked as downloads, archives, calendar files…).
/// They land in Peek's Downloads folder, which the Files app shows under On My iPhone › Peek. While any are
/// coming in, a Live Activity shows their progress on the Lock Screen and in the Dynamic Island.
@Observable
final class Downloads: NSObject, WKDownloadDelegate {
    static let shared = Downloads()

    struct Finished: Identifiable {
        let id = UUID()
        let file: URL
        var name: String { file.lastPathComponent }
    }

    /// A download on its way in.
    struct Active: Identifiable {
        let id: ObjectIdentifier
        var name: String
        var fraction: Double?
        var received: Int64 = 0
        var expected: Int64 = 0
        @ObservationIgnored weak var download: WKDownload?
    }

    /// A file in the Downloads folder.
    struct File: Identifiable, Hashable {
        let url: URL
        let size: Int64
        let date: Date
        var id: URL { url }
        var name: String { url.lastPathComponent }
    }

    /// The last download that finished, until it's dismissed.
    var finished: Finished?
    /// What went wrong with the last one, if anything.
    var failure: String?
    private(set) var active: [Active] = []
    private(set) var files: [File] = []
    @ObservationIgnored private var destinations: [ObjectIdentifier: URL] = [:]
    @ObservationIgnored private var observers: [ObjectIdentifier: NSKeyValueObservation] = [:]
    @ObservationIgnored private var activity: Activity<DownloadActivityAttributes>?
    @ObservationIgnored private var lastActivityUpdate = Date.distantPast
    @ObservationIgnored private var finishedSinceStart = 0

    override init() {
        super.init()
        refresh()
    }

    static var folder: URL {
        let dir = URL.documentsDirectory.appending(path: "Downloads", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: Files

    /// Reads the folder again (files can also be added or removed in the Files app).
    func refresh() {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: keys,
                                                                 options: [.skipsHiddenFiles])) ?? []
        files = urls.compactMap { url in
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { return nil }
            return File(url: url, size: Int64(values?.fileSize ?? 0), date: values?.contentModificationDate ?? .distantPast)
        }
        .filter { file in !destinations.values.contains(file.url) }
        .sorted { $0.date > $1.date }
    }

    func delete(_ file: File) {
        try? FileManager.default.removeItem(at: file.url)
        if finished?.file == file.url { finished = nil }
        refresh()
    }

    func cancel(_ item: Active) {
        item.download?.cancel { _ in }
    }

    // MARK: WKDownloadDelegate

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        let clean = suggestedFilename.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        let name = clean.isEmpty ? "Download" : clean
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var target = Self.folder.appending(path: name)
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) || destinations.values.contains(target) {
            target = Self.folder.appending(path: ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        let id = ObjectIdentifier(download)
        destinations[id] = target
        var item = Active(id: id, name: target.lastPathComponent, fraction: nil,
                          expected: max(0, response.expectedContentLength))
        item.download = download
        active.append(item)
        observers[id] = download.progress.observe(\.completedUnitCount) { [weak self] progress, _ in
            let done = progress.completedUnitCount, total = progress.totalUnitCount
            Task { @MainActor in self?.progressed(id, received: done, expected: total) }
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        updateActivity(force: true)
        return target
    }

    func downloadDidFinish(_ download: WKDownload) {
        let id = ObjectIdentifier(download)
        guard let file = destinations[id] else { return }
        let name = file.lastPathComponent
        end(id)
        finishedSinceStart += 1
        finished = Finished(file: file)
        refresh()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        finishActivity(name: name, failed: false)
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        let id = ObjectIdentifier(download)
        let name = destinations[id]?.lastPathComponent ?? "Download"
        end(id)
        refresh()
        if (error as NSError).code != NSURLErrorCancelled { failure = error.localizedDescription }
        finishActivity(name: name, failed: true)
    }

    private func progressed(_ id: ObjectIdentifier, received: Int64, expected: Int64) {
        guard let i = active.firstIndex(where: { $0.id == id }) else { return }
        active[i].received = received
        if expected > 0 { active[i].expected = expected }
        let total = active[i].expected
        active[i].fraction = total > 0 ? min(1, Double(received) / Double(total)) : nil
        updateActivity(force: false)
    }

    private func end(_ id: ObjectIdentifier) {
        destinations[id] = nil
        observers.removeValue(forKey: id)?.invalidate()
        active.removeAll { $0.id == id }
    }

    // MARK: Live Activity

    private var activityState: DownloadActivityAttributes.ContentState {
        let fractions = active.compactMap(\.fraction)
        let overall = fractions.isEmpty ? nil : fractions.reduce(0, +) / Double(fractions.count)
        let received = active.reduce(Int64(0)) { $0 + $1.received }
        let expected = active.reduce(Int64(0)) { $0 + $1.expected }
        return .init(name: active.last?.name ?? "", fraction: overall, received: received, expected: expected,
                     count: active.count, phase: .downloading)
    }

    private func updateActivity(force: Bool) {
        guard !active.isEmpty, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        // A few updates a second at most: ActivityKit throttles anything faster.
        guard force || Date().timeIntervalSince(lastActivityUpdate) > 0.5 else { return }
        lastActivityUpdate = Date()
        let content = ActivityContent(state: activityState, staleDate: nil)
        if let activity, activity.activityState == .active {
            // Activity isn't Sendable, but ActivityKit allows updating it from any task.
            nonisolated(unsafe) let current = activity
            Task { await current.update(content) }
        } else {
            finishedSinceStart = 0
            activity = try? Activity.request(attributes: DownloadActivityAttributes(), content: content)
        }
    }

    /// The last one in: show it's done (or failed) for a moment, then let the activity go.
    private func finishActivity(name: String, failed: Bool) {
        guard let activity else { return }
        if !active.isEmpty { updateActivity(force: true); return }
        let state = DownloadActivityAttributes.ContentState(
            name: finishedSinceStart > 1 ? "\(finishedSinceStart) files" : name, fraction: 1, received: 0, expected: 0,
            count: 0, phase: failed ? .failed : .done)
        self.activity = nil
        nonisolated(unsafe) let ending = activity
        Task {
            await ending.end(ActivityContent(state: state, staleDate: nil),
                               dismissalPolicy: .after(Date().addingTimeInterval(4)))
        }
    }
}
