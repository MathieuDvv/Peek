import AppKit
import WebKit

/// Camera and microphone decisions, asked once per site and remembered (Settings ▸ Privacy can reset them).
enum SitePermissions {
    enum Kind: String {
        case camera, microphone, cameraAndMicrophone

        init(_ type: WKMediaCaptureType) {
            switch type {
            case .camera: self = .camera
            case .microphone: self = .microphone
            default: self = .cameraAndMicrophone
            }
        }

        var phrase: String {
            switch self {
            case .camera: return "your camera"
            case .microphone: return "your microphone"
            case .cameraAndMicrophone: return "your camera and microphone"
            }
        }
    }

    private static let key = "sitePermissions"

    /// "host|kind" → true (allowed) or false (denied).
    static var decisions: [String: Bool] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: Bool] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static var siteCount: Int { Set(decisions.keys.map { $0.components(separatedBy: "|")[0] }).count }

    static func reset() { decisions = [:] }

    static func decide(host: String, kind: Kind, in window: NSWindow?) async -> WKPermissionDecision {
        let id = "\(host)|\(kind.rawValue)"
        if let known = decisions[id] { return known ? .grant : .deny }
        let alert = NSAlert()
        alert.messageText = "Allow \(host) to use \(kind.phrase)?"
        alert.informativeText = "Peek remembers your answer for this site. Change it in Settings ▸ Privacy."
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        let response: NSApplication.ModalResponse
        if let window {
            response = await alert.beginSheetModal(for: window)
        } else {
            response = alert.runModal()
        }
        let allowed = response == .alertFirstButtonReturn
        decisions[id] = allowed
        return allowed ? .grant : .deny
    }
}
