import Foundation

/// The pages pinned in every browser window, in toolbar order.
enum PinnedTabs {
    struct Entry: Codable {
        let id: UUID
        let url: URL
        let title: String?
    }

    private static let key = "pinnedPages"

    static var entries: [Entry] {
        get {
            guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
            return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { UserDefaults.standard.set(data, forKey: key) }
        }
    }

    static func migrate(_ windows: inout [SavedWindow]) {
        var pins = entries
        for w in windows.indices {
            var seen = Set<UUID>()
            for t in windows[w].tabs.indices {
                let tab = windows[w].tabs[t]
                guard tab.pinned, let url = URL(string: tab.url) else { continue }
                let id: UUID
                if let saved = tab.pinID {
                    id = saved
                } else if let existing = pins.first(where: { $0.url == url }) {
                    id = existing.id
                } else {
                    id = UUID()
                    pins.append(Entry(id: id, url: url, title: tab.title))
                }
                if seen.insert(id).inserted {
                    windows[w].tabs[t].pinID = id
                } else {
                    windows[w].tabs[t].pinID = nil
                    windows[w].tabs[t].pinned = false
                }
            }
        }
        entries = pins
    }
}
