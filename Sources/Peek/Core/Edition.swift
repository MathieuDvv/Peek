import Foundation

/// Which Peek this is. Peek is the current design: the Profile tab and its ticket, the dotted globe, Peek's
/// own icon set, favicon tiles. Peek Legacy is the previous design, built by scripts/build-legacy.sh: its
/// bundle identifier ends in ".legacy" (or PEEK_LEGACY=1 is set), and every check below falls back to the
/// old drawing.
enum Edition {
    static let isLegacy: Bool = {
        if ProcessInfo.processInfo.environment["PEEK_LEGACY"] == "1" { return true }
        return Bundle.main.bundleIdentifier?.hasSuffix(".legacy") == true
    }()

    // MARK: Peek Legacy's data

    /// Peek Legacy keeps its own support folder ("Peek Legacy") and defaults, so it never fights Peek over
    /// open tabs. Everything else it borrows from Peek on first launch (and once more when this import
    /// grows): settings, the ChatGPT account, bookmarks, recent sites, extensions and history. Not copied:
    /// Peek's open tabs and its agent connection (mcp.json), which agents started with --mcp always look for
    /// in Peek's own folder.
    private static let importVersion = 1

    static func seedLegacyOnce() {
        guard isLegacy, UserDefaults.standard.integer(forKey: "legacy.importVersion") < importVersion else { return }
        importFromPeek()
    }

    /// Copies Peek's settings and data into Peek Legacy. Settings already changed there are overwritten.
    @discardableResult
    static func importFromPeek() -> Bool {
        guard isLegacy, let peekDefaults = UserDefaults.standard.persistentDomain(forName: "app.peek.Peek") else { return false }
        let d = UserDefaults.standard
        for (key, value) in peekDefaults where !key.hasPrefix("legacy.") {
            d.set(value, forKey: key)
        }
        d.set(importVersion, forKey: "legacy.importVersion")

        let fm = FileManager.default
        let peek = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Peek")
        let here = Prefs.supportDirectory
        // Replaced with Peek's copy: extensions and their list. Kept if already here: history, filter lists, favicons.
        for name in ["Extensions", "extensions.json"] {
            let from = peek.appendingPathComponent(name), to = here.appendingPathComponent(name)
            guard fm.fileExists(atPath: from.path) else { continue }
            try? fm.removeItem(at: to)
            try? fm.copyItem(at: from, to: to)
        }
        for name in ["history.json", "Filters", "Favicons"] {
            let from = peek.appendingPathComponent(name), to = here.appendingPathComponent(name)
            if fm.fileExists(atPath: from.path), !fm.fileExists(atPath: to.path) { try? fm.copyItem(at: from, to: to) }
        }
        return true
    }
}
