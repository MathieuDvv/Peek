import Foundation

#if os(iOS)
typealias BlockerTab = PageTab
private typealias BlockerPreferences = MobileBlockerPreferences
#else
typealias BlockerTab = Tab
private typealias BlockerPreferences = Prefs
#endif
import WebKit

/// The built-in ad and tracker blocker. Downloads uBlock Origin's default filter lists, converts them
/// with `FilterConverter`, and compiles them into WebKit content rule lists, which WebKit applies natively
/// before any request leaves the page.
final class ContentBlocker {
    static let shared = ContentBlocker()

    /// uBlock Origin's default lists. They are downloaded at runtime and used as data only.
    nonisolated static let sources: [(name: String, url: String)] = [
        ("uBlock filters – Ads", "https://ublockorigin.github.io/uAssets/filters/filters.min.txt"),
        ("uBlock filters – Privacy", "https://ublockorigin.github.io/uAssets/filters/privacy.min.txt"),
        ("uBlock filters – Badware risks", "https://ublockorigin.github.io/uAssets/filters/badware.min.txt"),
        ("uBlock filters – Quick fixes", "https://ublockorigin.github.io/uAssets/filters/quick-fixes.min.txt"),
        ("uBlock filters – Unbreak", "https://ublockorigin.github.io/uAssets/filters/unbreak.min.txt"),
        ("EasyList", "https://ublockorigin.github.io/uAssets/thirdparties/easylist.txt"),
        ("EasyPrivacy", "https://ublockorigin.github.io/uAssets/thirdparties/easyprivacy.txt"),
        ("Peter Lowe's Ad and tracking server list",
         "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=hosts&showintro=0&mimetype=plaintext"),
    ]

    /// Bump when the converter changes so stored lists are rebuilt.
    private static let converterVersion = 2
    private static let refreshInterval: TimeInterval = 24 * 3600

    private(set) var lists: [WKContentRuleList] = []
    private(set) var isUpdating = false
    private var lastError: String?
    private var lastStats: FilterConverter.Stats?
    private let store = WKContentRuleListStore.default()!
    private var cacheDir: URL {
        let u = BlockerPreferences.supportDirectory.appendingPathComponent("Filters", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    private var storedIDs: [String] {
        get { UserDefaults.standard.stringArray(forKey: "filterListIDs") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "filterListIDs") }
    }

    /// Loads the compiled lists, downloading and compiling them first if needed. Does nothing while the
    /// blocker is off, so turning it off also skips the download and the compile.
    func start() {
        guard BlockerPreferences.blockerEnabled, lists.isEmpty, !isUpdating else { return }
        let ids = storedIDs
        guard !ids.isEmpty, BlockerPreferences.filtersVersion == Self.converterVersion else { update(force: true); return }
        var loaded: [WKContentRuleList?] = Array(repeating: nil, count: ids.count)
        let group = DispatchGroup()
        for (i, id) in ids.enumerated() {
            group.enter()
            store.lookUpContentRuleList(forIdentifier: id) { list, _ in
                loaded[i] = list
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let found = loaded.compactMap { $0 }
            if found.count == ids.count {
                self.install(found)
                if Date().timeIntervalSince(BlockerPreferences.filtersUpdated ?? .distantPast) > Self.refreshInterval {
                    self.update(force: false)
                }
            } else {
                self.update(force: true)
            }
        }
    }

    /// Downloads the lists (falling back to the last copy on failure), converts and compiles them.
    func update(force: Bool) {
        guard !isUpdating else { return }
        isUpdating = true
        lastError = nil
        NotificationCenter.default.post(name: .blockerListsDidChange, object: nil)
        let cacheDir = self.cacheDir

        Task.detached(priority: .utility) {
            let texts = await withTaskGroup(of: (Int, String?).self) { group -> [String] in
                for (i, src) in Self.sources.enumerated() {
                    group.addTask {
                        let file = cacheDir.appendingPathComponent("list-\(i).txt")
                        var req = URLRequest(url: URL(string: src.url)!)
                        req.timeoutInterval = 30
                        if let (data, resp) = try? await URLSession.shared.data(for: req),
                           (resp as? HTTPURLResponse)?.statusCode == 200,
                           let text = String(data: data, encoding: .utf8) {
                            try? data.write(to: file, options: .atomic)
                            return (i, text)
                        }
                        return (i, try? String(contentsOf: file, encoding: .utf8))
                    }
                }
                var out = [String?](repeating: nil, count: Self.sources.count)
                for await (i, t) in group { out[i] = t }
                return out.compactMap { $0 }
            }
            guard !texts.isEmpty else {
                await MainActor.run { self.finish(error: "Couldn't download the filter lists.") }
                return
            }
            var converter = FilterConverter()
            texts.forEach { converter.add(list: $0) }
            let encoded = converter.build()
            let stats = converter.stats
            await MainActor.run { self.compile(encoded, stats: stats) }
        }
    }

    private func compile(_ encoded: [String], stats: FilterConverter.Stats) {
        // Alternate between two id sets so the old lists stay usable while the new ones compile.
        let generation = (UserDefaults.standard.integer(forKey: "filterGeneration") + 1) % 2
        let ids = encoded.indices.map { "peek-filters-\(generation)-\($0)" }
        var compiled: [WKContentRuleList?] = Array(repeating: nil, count: encoded.count)
        var errors: [String] = []
        let group = DispatchGroup()
        for (i, json) in encoded.enumerated() {
            group.enter()
            store.compileContentRuleList(forIdentifier: ids[i], encodedContentRuleList: json) { list, error in
                compiled[i] = list
                if let error { errors.append(error.localizedDescription) }
                group.leave()
            }
        }
        group.notify(queue: .main) {
            let lists = compiled.compactMap { $0 }
            guard !lists.isEmpty else {
                self.finish(error: errors.first ?? "Couldn't compile the filter lists.")
                return
            }
            let old = Set(self.storedIDs).subtracting(ids)
            for id in old { self.store.removeContentRuleList(forIdentifier: id) { _ in } }
            UserDefaults.standard.set(generation, forKey: "filterGeneration")
            self.storedIDs = ids.enumerated().filter { compiled[$0.offset] != nil }.map(\.element)
            BlockerPreferences.filtersUpdated = Date()
            BlockerPreferences.filtersVersion = Self.converterVersion
            self.lastStats = stats
            UserDefaults.standard.set([stats.network, stats.exceptions, stats.cosmetic, stats.skipped], forKey: "filterStats")
            self.install(lists)
            self.finish(error: errors.isEmpty ? nil : "Some rules were rejected: \(errors[0])")
        }
    }

    private func finish(error: String?) {
        isUpdating = false
        lastError = error
        NotificationCenter.default.post(name: .blockerListsDidChange, object: nil)
    }

    private func install(_ new: [WKContentRuleList]) {
        lists = new
        reapplyAll()
    }

    // MARK: Tabs

    /// Installs or removes the rule lists in a tab before it loads `url`.
    func prepare(_ tab: BlockerTab, for url: URL?) {
        let host = (url ?? tab.url)?.host?.lowercased()
        #if os(iOS)
        let allowed = host.map { tab.bypassesBlocker(for: $0) } ?? false
        #else
        let allowed = host.map { BlockerPreferences.blockerAllowlist.contains($0) } ?? false
        #endif
        let want = BlockerPreferences.blockerEnabled && !allowed ? lists : []
        let have = tab.appliedRuleLists
        if have.count == want.count && zip(have, want).allSatisfy({ $0 === $1 }) { return }
        let ucc = tab.webView.configuration.userContentController
        have.forEach(ucc.remove)
        want.forEach(ucc.add)
        tab.appliedRuleLists = want
    }

    func reapplyAll() {
        #if os(iOS)
        MobileExtensions.shared.browser?.allTabs.forEach { prepare($0, for: nil) }
        #else
        for w in AppDelegate.shared.windows {
            for t in w.tabs { prepare(t, for: nil) }
            w.refreshShield()
        }
        #endif
    }

    var statusText: String {
        if isUpdating { return "Updating filter lists…" }
        if let lastError { return lastError }
        let s = UserDefaults.standard.array(forKey: "filterStats") as? [Int] ?? []
        guard s.count == 4, let date = BlockerPreferences.filtersUpdated else { return "Filter lists not downloaded yet." }
        let when = RelativeDateTimeFormatter().localizedString(for: date, relativeTo: Date())
        let f = NumberFormatter(); f.numberStyle = .decimal
        let n = { (i: Int) in f.string(from: NSNumber(value: s[i])) ?? "\(s[i])" }
        return "\(n(0)) network rules, \(n(2)) hiding rules, \(n(1)) exceptions. Updated \(when)."
    }
}
