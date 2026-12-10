import Foundation

/// Chrome extension packages (.crx): a small header followed by a ZIP archive.
enum CRX {
    enum Failure: LocalizedError {
        case notCRX, unzip(String)
        var errorDescription: String? {
            switch self {
            case .notCRX: return "The download isn't a Chrome extension package."
            case .unzip(let s): return "Couldn't unpack the extension: \(s)"
            }
        }
    }

    /// Strips the CRX2/CRX3 header and returns the ZIP data.
    static func zipPayload(of data: Data) throws -> Data {
        let bytes = [UInt8](data)
        func u32(_ o: Int) -> Int { Int(bytes[o]) | Int(bytes[o + 1]) << 8 | Int(bytes[o + 2]) << 16 | Int(bytes[o + 3]) << 24 }
        if bytes.starts(with: [0x50, 0x4B, 0x03, 0x04]) { return data } // already a ZIP
        guard bytes.count > 16, bytes.starts(with: Array("Cr24".utf8)) else { throw Failure.notCRX }
        let version = u32(4)
        let start: Int
        switch version {
        case 3: start = 12 + u32(8)
        case 2: start = 16 + u32(8) + u32(12)
        default: throw Failure.notCRX
        }
        guard start < bytes.count else { throw Failure.notCRX }
        return data.subdata(in: start..<data.count)
    }

    static func unzip(_ zip: Data, to folder: URL) throws {
        #if os(iOS)
        try ZipReader.extract(zip, to: folder)
        #else
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        try zip.write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", tmp.path, folder.path]
        let err = Pipe()
        p.standardError = err
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            let msg = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            throw Failure.unzip(msg)
        }
        #endif
    }

    /// The Chrome Web Store's download address for an extension ID (what Chrome itself fetches).
    static func storeURL(for id: String) -> URL {
        let chromeVersion = "136.0.0.0"
        return URL(string: "https://clients2.google.com/service/update2/crx?response=redirect&prodversion=\(chromeVersion)&acceptformat=crx2,crx3&x=id%3D\(id)%26uc")!
    }

    /// Finds the 32-letter extension ID in a Chrome Web Store link (or a bare ID).
    static func storeID(from input: String) -> String? {
        let s = input.lowercased()
        guard let r = s.range(of: "(^|[^a-p])([a-p]{32})([^a-p]|$)", options: .regularExpression) else { return nil }
        return String(s[r]).filter { ("a"..."p").contains($0) }.suffix(32).description
    }

    /// The compatibility layer's manifest fixes: drops Chrome-only keys WebKit doesn't understand.
    static func adjustManifest(in folder: URL) {
        let url = folder.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: url),
              var manifest = try? JSONSerialization.jsonObject(with: stripComments(data)) as? [String: Any] else { return }
        for key in ["update_url", "key", "minimum_chrome_version", "differential_fingerprint", "browser_specific_settings"] {
            manifest[key] = nil
        }
        if let out = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted]) {
            try? out.write(to: url, options: .atomic)
        }
    }

    /// Stand-ins for Chrome APIs WebKit doesn't provide, so background scripts that touch them don't crash
    /// before doing their real work. They accept calls and report neutral results.
    private static let shimPrefix = "/* peek-compat-shims"
    private static let shimMarker = "/* peek-compat-shims v2 */"
    private static let shims = """
    \(shimMarker)
    (() => {
      const g = globalThis;
      const c = g.chrome || (g.chrome = {});
      const done = (cb, v) => { if (typeof cb === 'function') cb(v); return Promise.resolve(v); };
      const lastArg = (args) => args.length && typeof args[args.length - 1] === 'function' ? args[args.length - 1] : null;
      const event = () => ({ addListener() {}, removeListener() {}, hasListener() { return false; } });
      // Chrome events WebKit doesn't fire: present but silent, so addListener calls don't throw.
      const events = {
        runtime: ['onUpdateAvailable', 'onSuspend', 'onSuspendCanceled', 'onStartup', 'onInstalled', 'onRestartRequired',
                  'onConnectExternal', 'onMessageExternal'],
        webNavigation: ['onHistoryStateUpdated', 'onTabReplaced', 'onCreatedNavigationTarget', 'onReferenceFragmentUpdated',
                        'onCommitted', 'onDOMContentLoaded', 'onErrorOccurred', 'onBeforeNavigate', 'onCompleted'],
        tabs: ['onReplaced', 'onHighlighted', 'onAttached', 'onDetached', 'onMoved', 'onZoomChange'],
        windows: ['onBoundsChanged'],
        contextMenus: ['onClicked'],
      };
      for (const [ns, names] of Object.entries(events)) {
        const o = c[ns];
        if (!o) continue;
        for (const n of names) { try { if (!o[n]) o[n] = event(); } catch (_) {} }
      }
      if (!c.privacy) {
        const setting = {
          get(details, cb) { return done(cb, { value: false, levelOfControl: 'controlled_by_this_extension' }); },
          set(details, cb) { return done(cb); },
          clear(details, cb) { return done(cb); },
          onChange: event(),
        };
        const group = new Proxy({}, { get: () => setting });
        c.privacy = { services: group, network: group, websites: group };
      }
      if (!c.declarativeContent) {
        c.declarativeContent = {
          onPageChanged: {
            addRules(...a) { return done(lastArg(a), []); },
            removeRules(...a) { return done(lastArg(a)); },
            getRules(...a) { return done(lastArg(a), []); },
          },
          PageStateMatcher: function (o) { Object.assign(this, o || {}); },
          ShowPageAction: function () {},
          ShowAction: function () {},
          SetIcon: function () {},
          RequestContentScript: function () {},
        };
      }
    })();

    """

    /// Prepends the shims to the extension's background script (once).
    static func applyCompatibilityShims(in folder: URL) {
        let manifestURL = folder.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let manifest = try? JSONSerialization.jsonObject(with: stripComments(data)) as? [String: Any],
              let background = manifest["background"] as? [String: Any] else { return }
        let scripts = [background["service_worker"] as? String].compactMap { $0 } + (background["scripts"] as? [String] ?? []).prefix(1)
        for script in scripts {
            let url = folder.appendingPathComponent(script)
            guard var text = try? String(contentsOf: url, encoding: .utf8), !text.hasPrefix(shimMarker) else { continue }
            // Replace shims from an older Peek version.
            if text.hasPrefix(shimPrefix), let end = text.range(of: "})();\n") {
                text = String(text[end.upperBound...]).trimmingPrefix("\n").description
            }
            try? (shims + text).write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Chrome tolerates // comments in manifest.json; JSONSerialization does not.
    private static func stripComments(_ data: Data) -> Data {
        guard let s = String(data: data, encoding: .utf8), s.contains("//") else { return data }
        var out = "", inString = false, escaped = false
        var it = Array(s), i = 0
        while i < it.count {
            let c = it[i]
            if inString {
                out.append(c)
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true; out.append(c)
            } else if c == "/" && i + 1 < it.count && it[i + 1] == "/" {
                while i < it.count && it[i] != "\n" { i += 1 }
                continue
            } else {
                out.append(c)
            }
            i += 1
        }
        it.removeAll()
        return Data(out.utf8)
    }
}
