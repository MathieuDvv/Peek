import Observation
import UIKit
import WebKit

/// Hosts imported WebExtensions in the ordinary browser window. Private web views have no extension controller.
@Observable
final class MobileExtensions: NSObject {
    static let shared = MobileExtensions()

    struct Installed: Codable, Identifiable {
        let id: String
        let name: String
        let archive: Bool
        var enabled: Bool
    }

    struct Import: Identifiable {
        let id: String
        let archive: Bool
        let webExtension: WKWebExtension

        var name: String { webExtension.displayName ?? "Web Extension" }
        var permissions: String {
            let permissions = webExtension.requestedPermissions.map(\.rawValue).sorted()
            let sites = webExtension.allRequestedMatchPatterns.map(\.string).sorted()
            return (permissions + sites).joined(separator: "\n")
        }
    }

    struct Popup: Identifiable {
        let id = UUID()
        let controller: UIViewController
    }

    let controller = WKWebExtensionController(configuration: .default())
    private(set) var installed: [Installed] = []
    private(set) var issues: [String: String] = [:]
    private(set) var activeExtensions: [String: WKWebExtensionContext] = [:]
    var popup: Popup?
    @ObservationIgnored weak var browser: Browser?
    @ObservationIgnored private var restored = false

    private let storageKey = "installedWebExtensions"
    private var directory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("WebExtensions", isDirectory: true)
    }

    private override init() {
        super.init()
        controller.delegate = self
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let entries = try? JSONDecoder().decode([Installed].self, from: data) {
            installed = entries
        }
    }

    func restore() {
        guard !restored else { return }
        restored = true
        for item in installed where item.enabled {
            Task { await load(item) }
        }
    }

    func prepareImport(from source: URL) async throws -> Import {
        let id = UUID().uuidString.lowercased()
        let (archive, destination) = try stage(source, id: id)
        do {
            let webExtension = try await WKWebExtension(resourceBaseURL: destination)
            return Import(id: id, archive: archive, webExtension: webExtension)
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private func stage(_ source: URL, id: String) throws -> (archive: Bool, destination: URL) {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let files = FileManager.default
        let archive = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory != true
        if !archive {
            guard let entries = files.enumerator(at: source, includingPropertiesForKeys: [.isSymbolicLinkKey]) else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            for case let file as URL in entries {
                guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
            }
        }
        let destination = package(id, archive: archive)
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            try files.copyItem(at: source, to: destination)
            return (archive, destination)
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
    }

    func install(_ pending: Import) {
        let item = Installed(id: pending.id, name: pending.name, archive: pending.archive, enabled: true)
        installed.append(item)
        save()
        load(pending.webExtension, for: item)
    }

    func discard(_ pending: Import) {
        try? FileManager.default.removeItem(at: package(pending.id, archive: pending.archive))
    }

    func setEnabled(_ enabled: Bool, for id: String) {
        guard let index = installed.firstIndex(where: { $0.id == id }) else { return }
        installed[index].enabled = enabled
        let item = installed[index]
        save()
        if enabled {
            Task { await load(item) }
        } else {
            unload(id)
        }
    }

    func remove(_ id: String) throws {
        guard let item = installed.first(where: { $0.id == id }) else { return }
        let url = package(item.id, archive: item.archive)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        unload(id)
        installed.removeAll { $0.id == id }
        issues[id] = nil
        save()
    }

    func actions(for tab: PageTab) -> [(String, WKWebExtensionContext)] {
        guard !tab.isPrivate else { return [] }
        return installed.compactMap { item in
            guard let context = activeExtensions[item.id], context.action(for: tab)?.isEnabled == true else { return nil }
            return (item.name, context)
        }
    }

    private func package(_ id: String, archive: Bool) -> URL {
        directory.appendingPathComponent(archive ? id + ".zip" : id, isDirectory: !archive)
    }

    private func save() {
        if let data = try? JSONEncoder().encode(installed) { UserDefaults.standard.set(data, forKey: storageKey) }
    }

    private func load(_ item: Installed) async {
        do {
            let webExtension = try await WKWebExtension(resourceBaseURL: package(item.id, archive: item.archive))
            guard installed.contains(where: { $0.id == item.id && $0.enabled }) else { return }
            load(webExtension, for: item)
        } catch {
            if installed.contains(where: { $0.id == item.id && $0.enabled }) { issues[item.id] = error.localizedDescription }
        }
    }

    private func load(_ webExtension: WKWebExtension, for item: Installed) {
        guard activeExtensions[item.id] == nil else { return }
        let context = WKWebExtensionContext(for: webExtension)
        context.uniqueIdentifier = item.id
        context.grantedPermissions = Dictionary(uniqueKeysWithValues: webExtension.requestedPermissions.map { ($0, .distantFuture) })
        context.grantedPermissionMatchPatterns = Dictionary(uniqueKeysWithValues: webExtension.allRequestedMatchPatterns.map { ($0, .distantFuture) })
        do {
            try controller.load(context)
            activeExtensions[item.id] = context
            issues[item.id] = webExtension.errors.first?.localizedDescription
        } catch {
            issues[item.id] = error.localizedDescription
        }
    }

    private func unload(_ id: String) {
        if let context = activeExtensions.removeValue(forKey: id) { try? controller.unload(context) }
    }
}

extension MobileExtensions: WKWebExtensionControllerDelegate, WKWebExtensionWindow {
    func webExtensionController(_ controller: WKWebExtensionController,
                                openWindowsFor context: WKWebExtensionContext) -> [any WKWebExtensionWindow] { [self] }

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { browser?.everydayTabs ?? [] }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { browser?.everydayActive }

    func webExtensionController(_ controller: WKWebExtensionController,
                                openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for context: WKWebExtensionContext,
                                completionHandler: @escaping ((any WKWebExtensionTab)?, (any Error)?) -> Void) {
        guard let browser else { completionHandler(nil, CocoaError(.featureUnsupported)); return }
        completionHandler(browser.openExtensionTab(configuration.url, activate: configuration.shouldBeActive), nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any Error)?) -> Void) {
        guard browser?.isPrivate == false, popup == nil, let view = action.popupViewController else {
            completionHandler(CocoaError(.featureUnsupported))
            return
        }
        popup = Popup(controller: view)
        completionHandler(nil)
    }
}

extension PageTab: WKWebExtensionTab {
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { isPrivate ? nil : MobileExtensions.shared }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { isPrivate ? nil : webView }
    func title(for context: WKWebExtensionContext) -> String? { isPrivate ? nil : title }
    func url(for context: WKWebExtensionContext) -> URL? { isPrivate ? nil : url }
    func isSelected(for context: WKWebExtensionContext) -> Bool { MobileExtensions.shared.browser?.everydayActive === self }
}
