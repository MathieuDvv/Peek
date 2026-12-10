import Foundation
import Observation

/// Pages visited in everyday tabs on this iPhone, newest first. Private tabs never add to it.
@Observable
final class MobileHistory {
    static let shared = MobileHistory()

    struct Entry: Codable, Identifiable, Hashable {
        var id: UUID = UUID()
        let url: URL
        var title: String
        var date: Date

        var name: String { title.isEmpty ? url.displayHost : title }

        func matches(_ query: String) -> Bool {
            name.localizedCaseInsensitiveContains(query) || url.absoluteString.localizedCaseInsensitiveContains(query)
        }
    }

    private(set) var entries: [Entry] = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    private static let limit = 5000
    /// Coming back to a page within this long refreshes its visit instead of adding another.
    private static let revisitWindow: TimeInterval = 30 * 60

    private static var file: URL {
        let dir = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "history.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.file),
           let saved = try? JSONDecoder().decode([Entry].self, from: data) {
            entries = saved
        }
    }

    func visit(_ url: URL, title: String) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else { return }
        let now = Date()
        if let i = entries.firstIndex(where: { $0.url.samePage(as: url) }),
           now.timeIntervalSince(entries[i].date) < Self.revisitWindow {
            var entry = entries.remove(at: i)
            if !title.isEmpty, title != "New Tab" { entry.title = title }
            entry.date = now
            entries.insert(entry, at: 0)
        } else {
            entries.insert(Entry(url: url, title: title == "New Tab" ? "" : title, date: now), at: 0)
            if entries.count > Self.limit { entries.removeLast(entries.count - Self.limit) }
        }
        scheduleSave()
    }

    func remove(_ entry: Entry) {
        entries.removeAll { $0.id == entry.id }
        scheduleSave()
    }

    /// Removes visits since `date` (everything when nil).
    func clear(since date: Date? = nil) {
        if let date { entries.removeAll { $0.date >= date } } else { entries = [] }
        scheduleSave()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [entries] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            let data = try? JSONEncoder().encode(entries)
            try? data?.write(to: Self.file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
    }
}
