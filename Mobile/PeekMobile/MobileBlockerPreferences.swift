import Foundation

extension Notification.Name {
    static let blockerListsDidChange = Notification.Name("PeekBlockerListsDidChange")
}

enum MobileBlockerPreferences {
    static let enabledKey = "blockerEnabled"
    static var blockerEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
    static var blockerAllowlist: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: "blockerAllowlist") ?? []) }
        set { UserDefaults.standard.set(newValue.sorted(), forKey: "blockerAllowlist") }
    }
    static var supportDirectory: URL { URL.applicationSupportDirectory }

    static var filtersVersion: Int {
        get { UserDefaults.standard.integer(forKey: "filtersVersion") }
        set { UserDefaults.standard.set(newValue, forKey: "filtersVersion") }
    }

    static var filtersUpdated: Date? {
        get { UserDefaults.standard.object(forKey: "filtersUpdated") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "filtersUpdated") }
    }
}
