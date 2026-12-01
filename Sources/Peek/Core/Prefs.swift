import AppKit
import Security

extension Notification.Name {
    static let blockerListsDidChange = Notification.Name("PeekBlockerListsDidChange")
    static let blockerStatusDidChange = Notification.Name("PeekBlockerStatusDidChange")
    static let extensionsDidChange = Notification.Name("PeekExtensionsDidChange")
    /// AI features were switched on or off (`Prefs.aiEnabled`), or one of their settings changed.
    static let aiSettingsDidChange = Notification.Name("PeekAISettingsDidChange")
}

/// User settings, stored in UserDefaults. The API key lives in the Keychain instead.
enum Prefs {
    private static let d = UserDefaults.standard

    enum StartingTab: String, CaseIterable {
        case lastOpened, newTab, custom

        var title: String {
            switch self {
            case .lastOpened: "Last Opened Tab"
            case .newTab: "New Tab"
            case .custom: "Custom Tab"
            }
        }
    }

    static var startingTab: StartingTab {
        get { d.string(forKey: "startingTab").flatMap(StartingTab.init(rawValue:)) ?? .lastOpened }
        set { d.set(newValue.rawValue, forKey: "startingTab") }
    }

    static var startingTabURL: URL? {
        get { d.string(forKey: "startingTabURL").flatMap(URL.init(string:)) }
        set { d.set(newValue?.absoluteString, forKey: "startingTabURL") }
    }

    /// Reads a switch, accepting both stored booleans and text such as a `-key NO` launch argument,
    /// which arrives as the string "NO" and would otherwise read as unset.
    private static func flag(_ key: String, default value: Bool) -> Bool {
        d.object(forKey: key) == nil ? value : d.bool(forKey: key)
    }

    /// Reads a number the same way, so `-key 0` works as a launch argument.
    private static func number(_ key: String, default value: Int) -> Int {
        d.object(forKey: key) == nil ? value : d.integer(forKey: key)
    }

    /// Unpinned tabs not used for this many hours are closed. 0 turns auto-clean off.
    static var autoCleanHours: Int {
        get { number("autoCleanHours", default: 12) }
        set { d.set(newValue, forKey: "autoCleanHours") }
    }

    /// Tabs not looked at for this many minutes are put to sleep (unloaded until shown). 0 turns it off.
    static var sleepMinutes: Int {
        get { number("sleepMinutes", default: 15) }
        set { d.set(newValue, forKey: "sleepMinutes") }
    }

    /// New windows start with the tab strip hidden (the last choice made in any window).
    static var hideTabStrip: Bool {
        get { flag("hideTabStrip", default: false) }
        set { d.set(newValue, forKey: "hideTabStrip") }
    }

    /// New windows start with the address bar hidden (the last choice made in any window).
    static var hideAddressBar: Bool {
        get { flag("hideAddressBar", default: false) }
        set { d.set(newValue, forKey: "hideAddressBar") }
    }

    /// The new tab button follows the last tab instead of sitting at the tab strip's right edge.
    static var newTabButtonAfterTabs: Bool {
        get { flag("newTabButtonAfterTabs", default: false) }
        set { d.set(newValue, forKey: "newTabButtonAfterTabs") }
    }

    /// The master switch for everything AI: Ask and Chat, Write with Chat, the Peek MCP server and the
    /// agents menu. Off, Peek is a plain browser: none of it shows, runs or listens.
    static var aiEnabled: Bool {
        get { flag("aiEnabled", default: true) }
        set {
            d.set(newValue, forKey: "aiEnabled")
            NotificationCenter.default.post(name: .aiSettingsDidChange, object: nil)
        }
    }

    /// Agents on this Mac (Claude Code, Codex…) can see and drive Peek's tabs over MCP.
    static var mcpEnabled: Bool {
        get { flag("mcpEnabled", default: false) }
        set {
            d.set(newValue, forKey: "mcpEnabled")
            NotificationCenter.default.post(name: .aiSettingsDidChange, object: nil)
        }
    }

    /// Agents connected over MCP may run scripts in pages (click, fill in, read anything the page can).
    static var mcpAllowScripts: Bool {
        get { flag("mcpAllowScripts", default: false) }
        set {
            d.set(newValue, forKey: "mcpAllowScripts")
            NotificationCenter.default.post(name: .aiSettingsDidChange, object: nil)
        }
    }

    /// The toolbar shows coding agents running on this Mac.
    static var showAgents: Bool {
        get { flag("showAgents", default: true) }
        set {
            d.set(newValue, forKey: "showAgents")
            NotificationCenter.default.post(name: .aiSettingsDidChange, object: nil)
        }
    }

    /// Chat floats over the page instead of docking beside it.
    static var floatingChat: Bool {
        get { flag("floatingChat", default: false) }
        set { d.set(newValue, forKey: "floatingChat") }
    }

    /// A link from another app opens in the Quick Peek panel instead of a tab.
    /// (Stored under the old Little Peek key, so an earlier choice carries over.)
    static var linksInQuickPeek: Bool {
        get { flag("littlePeek", default: true) }
        set { d.set(newValue, forKey: "littlePeek") }
    }

    /// Quick Peek's shortcut, one of QuickPeek.shortcuts' ids ("off" turns it off).
    static var quickPeekShortcut: String {
        get { d.string(forKey: "quickPeekShortcut") ?? "optionShiftSpace" }
        set { d.set(newValue, forKey: "quickPeekShortcut") }
    }

    /// With the Chat panel open on a page, summarize each newly opened page automatically.
    static var summarizeOnOpen: Bool {
        get { flag("summarizeOnOpen", default: false) }
        set { d.set(newValue, forKey: "summarizeOnOpen") }
    }

    static var blockerEnabled: Bool {
        get { flag("blockerEnabled", default: true) }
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
        get { flag("webSearchEnabled", default: true) }
        set { d.set(newValue, forKey: "webSearchEnabled") }
    }

    static var searchTemplate: String {
        get { d.string(forKey: "searchTemplate") ?? "https://www.google.com/search?q=%s" }
        set { d.set(newValue, forKey: "searchTemplate") }
    }


    /// Named after the app ("Peek", "Peek Legacy"), so each build keeps its own tabs and data.
    static var supportDirectory: URL {
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Peek"
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(name.isEmpty ? "Peek" : name, isDirectory: true)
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
