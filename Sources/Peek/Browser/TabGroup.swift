import AppKit

struct TabGroup: Codable {
    var id = UUID()
    var name: String
    // Older sessions only stored the name. Keep those names until the user chooses a suggestion.
    var automaticallyNamed: Bool?

    var color: NSColor {
        let palette: [NSColor] = [.systemBlue, .systemPurple, .systemTeal, .systemOrange, .systemPink, .systemGreen]
        return palette[Int(id.uuid.0) % palette.count]
    }

    static func suggestedName(for tabs: [Tab]) -> String {
        let sites = tabs.compactMap { tab in
            tab.host?.replacingOccurrences(of: #"^(www\d*|m)\."#, with: "", options: .regularExpression)
        }
        // A shared site is a reliable label even while the pages are still loading.
        if let site = sites.first, sites.allSatisfy({ $0 == site }) { return site }

        let titles = tabs.compactMap { tab -> [String]? in
            guard !tab.isBlank, tab.title != Browser.newTabTitle else { return nil }
            return tab.title.components(separatedBy: .newlines).joined(separator: " ")
                .replacingOccurrences(of: #"\s+[|—–·-]\s+"#, with: "|", options: .regularExpression)
                .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { $0.count >= 3 }
        }.filter { !$0.isEmpty }
        if titles.count > 1, let shared = titles.first?.first(where: { part in
            titles.dropFirst().allSatisfy { $0.contains { $0.caseInsensitiveCompare(part) == .orderedSame } }
        }) {
            return shared
        }
        let bySite = Dictionary(grouping: sites, by: { $0 })
        if let site = bySite.keys.sorted().max(by: { bySite[$0, default: []].count < bySite[$1, default: []].count }) {
            return "\(site) + \(bySite.count - 1)"
        }
        if titles.count == 1, let title = titles.first?.first { return title }
        return "Related Tabs"
    }
}
