import Foundation

extension Notification.Name {
    static let bookmarksDidChange = Notification.Name("PeekBookmarksDidChange")
}

enum Bookmarks {
    struct Entry: Codable {
        let url: URL
        let title: String
    }

    private static let key = "bookmarks"

    static var entries: [Entry] {
        guard let data = UserDefaults.standard.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
    }

    static func supports(_ url: URL) -> Bool {
        ["http", "https", "file"].contains(url.scheme?.lowercased() ?? "")
    }

    static func toggle(_ url: URL, title: String) {
        guard supports(url) else { return }
        var list = entries
        if let index = list.firstIndex(where: { $0.url == url }) {
            list.remove(at: index)
        } else {
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            list.append(Entry(url: url, title: name.isEmpty ? (url.host ?? url.lastPathComponent) : name))
        }
        save(list)
    }

    static func remove(_ url: URL) {
        save(entries.filter { $0.url != url })
    }

    private static func save(_ list: [Entry]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: key)
        NotificationCenter.default.post(name: .bookmarksDidChange, object: nil)
    }
}
