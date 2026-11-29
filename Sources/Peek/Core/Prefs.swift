import AppKit
import Security

extension Notification.Name {
    static let blockerListsDidChange = Notification.Name("PeekBlockerListsDidChange")
    static let blockerStatusDidChange = Notification.Name("PeekBlockerStatusDidChange")
    static let extensionsDidChange = Notification.Name("PeekExtensionsDidChange")
}

/// User settings, stored in UserDefaults. The API key lives in the Keychain instead.
enum Prefs {
    private static let d = UserDefaults.standard

    /// Unpinned tabs not used for this many hours are closed. 0 turns auto-clean off.
    static var autoCleanHours: Int {
        get { d.object(forKey: "autoCleanHours") as? Int ?? 12 }
        set { d.set(newValue, forKey: "autoCleanHours") }
    }

    /// Tabs not looked at for this many minutes are put to sleep (unloaded until shown). 0 turns it off.
    static var sleepMinutes: Int {
        get { d.object(forKey: "sleepMinutes") as? Int ?? 15 }
        set { d.set(newValue, forKey: "sleepMinutes") }
    }

    /// Links from other apps open in a small Little Peek window instead of a tab.
    static var littlePeek: Bool {
        get { d.object(forKey: "littlePeek") as? Bool ?? true }
        set { d.set(newValue, forKey: "littlePeek") }
    }

    /// Quick Peek's shortcut, one of QuickPeek.shortcuts' ids ("off" turns it off).
    static var quickPeekShortcut: String {
        get { d.string(forKey: "quickPeekShortcut") ?? "optionShiftSpace" }
        set { d.set(newValue, forKey: "quickPeekShortcut") }
    }

    /// With the Chat panel open on a page, summarize each newly opened page automatically.
    static var summarizeOnOpen: Bool {
        get { d.object(forKey: "summarizeOnOpen") as? Bool ?? false }
        set { d.set(newValue, forKey: "summarizeOnOpen") }
    }

    static var blockerEnabled: Bool {
        get { d.object(forKey: "blockerEnabled") as? Bool ?? true }
        set { d.set(newValue, forKey: "blockerEnabled") }
    }

    /// Hosts where the blocker is switched off.
    static var blockerAllowlist: Set<String> {
        get { Set(d.stringArray(forKey: "blockerAllowlist") ?? []) }
        set { d.set(newValue.sorted(), forKey: "blockerAllowlist") }
    }

    static var filtersUpdated: Date? {
        get { d.object(forKey: "filtersUpdated") as? Date }
        set { d.set(newValue, forKey: "filtersUpdated") }
    }

    static var filtersVersion: Int {
        get { d.integer(forKey: "filtersVersion") }
        set { d.set(newValue, forKey: "filtersVersion") }
    }

    /// "system", "light" or "dark".
    static var theme: String {
        get { d.string(forKey: "theme") ?? "system" }
        set { d.set(newValue, forKey: "theme"); applyTheme() }
    }

    /// Applies `theme` to the whole app (nil follows macOS).
    static func applyTheme() {
        switch theme {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
        syncCurrentAppearance()
    }

    /// Colors resolved outside of drawing use the thread's current appearance, which otherwise stays on
    /// macOS's setting even when Peek has its own theme. Keep it in step with the app.
    static func syncCurrentAppearance() {
        NSAppearance.current = NSApp.effectiveAppearance
    }

    /// Lets Ask and Chat search the web and cite their sources.
    static var webSearchEnabled: Bool {
        get { d.object(forKey: "webSearchEnabled") as? Bool ?? true }
        set { d.set(newValue, forKey: "webSearchEnabled") }
    }

    static var searchTemplate: String {
        get { d.string(forKey: "searchTemplate") ?? "https://www.google.com/search?q=%s" }
        set { d.set(newValue, forKey: "searchTemplate") }
    }


    static var supportDirectory: URL {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Peek", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

enum Keychain {
    private static let service = "app.peek.Peek"

    static func get(_ account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let s = String(data: data, encoding: .utf8), !s.isEmpty else { return nil }
        return s
    }

    static func set(_ value: String?, account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        SecItemAdd(add as CFDictionary, nil)
    }
}
