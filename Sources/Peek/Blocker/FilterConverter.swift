import Foundation

/// Converts uBlock Origin filter lists (uBO syntax, a superset of Adblock Plus) into WebKit content rules.
///
/// Handled natively by WebKit's content blocker:
/// - network filters with `$third-party`, `$1p`, resource types, `$domain=`/`$from=`, `$important`, `$all`,
///   `$document` exceptions, `$badfilter`, `$redirect=` (treated as a block), hosts-file lines
/// - plain element hiding (`##`, `example.com##`) and generic hiding exceptions (`#@#`)
///
/// Skipped in this version (they need a JavaScript engine): procedural cosmetic filters (`:has-text`,
/// `:upward`, `:remove()` …), scriptlets (`##+js`), HTML filters (`##^`), `$removeparam`, `$csp`,
/// `$redirect-rule`, `$replace`, and regex filters WebKit's regex subset can't express.
nonisolated struct FilterConverter {
    struct Stats { var network = 0, exceptions = 0, cosmetic = 0, skipped = 0 }
    private(set) var stats = Stats()

    private var blocks: [[String: Any]] = []
    private var importantBlocks: [[String: Any]] = []
    private var exceptions: [[String: Any]] = []
    private var genericHide: [String] = []                 // selectors without domains
    private var genericExceptions: [String: Set<String>] = [:]   // selector -> domains where it is not applied
    private var specificHide: [String: [String]] = [:]     // "if:dom1,dom2" or "unless:dom" -> selectors
    private var badFilters: Set<String> = []
    private var lines: [String] = []

    /// Rules per compiled list. WebKit's hard limit is 150,000; smaller lists compile faster.
    static let chunkSize = 45_000

    mutating func add(list text: String) {
        var out: [String] = []
        text.enumerateLines { line, _ in out.append(line) }
        lines.append(contentsOf: out)
    }

    /// Converts everything added so far into JSON-encoded rule lists, each under `chunkSize` rules.
    mutating func build() -> [String] {
        // $badfilter cancels the same filter without the option, so collect those first.
        for raw in lines {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.contains("badfilter") {
                badFilters.insert(Self.stripOption("badfilter", from: line))
            }
        }
        for raw in lines { parse(raw) }
        lines.removeAll()

        var cosmetic: [[String: Any]] = []
        // Generic hiding: selectors without exceptions are grouped; the rest carry unless-domain.
        var plain: [String] = []
        for sel in genericHide {
            if let ex = genericExceptions[sel] {
                cosmetic.append(rule(action: ["type": "css-display-none", "selector": sel],
                                     trigger: ["url-filter": ".*", "unless-domain": ex.sorted().map { "*" + $0 }]))
            } else {
                plain.append(sel)
            }
        }
        for group in stride(from: 0, to: plain.count, by: 200).map({ Array(plain[$0..<min($0 + 200, plain.count)]) }) {
            cosmetic.append(rule(action: ["type": "css-display-none", "selector": group.joined(separator: ", ")],
                                 trigger: ["url-filter": ".*"]))
        }
        for (key, sels) in specificHide.sorted(by: { $0.key < $1.key }) {
            let kind = key.hasPrefix("if:") ? "if-domain" : "unless-domain"
            let domains = key.dropFirst(kind == "if-domain" ? 3 : 7).split(separator: ",").map { "*" + $0 }
            for group in stride(from: 0, to: sels.count, by: 100).map({ Array(sels[$0..<min($0 + 100, sels.count)]) }) {
                cosmetic.append(rule(action: ["type": "css-display-none", "selector": group.joined(separator: ", ")],
                                     trigger: ["url-filter": ".*", kind: domains]))
            }
        }

        // Exceptions only apply to rules earlier in the same list, so every list ends with all of them,
        // and `$important` blocks come after the exceptions so nothing can undo them.
        let room = Self.chunkSize - exceptions.count - importantBlocks.count
        var lists: [[[String: Any]]] = []
        let all = blocks + cosmetic
        var start = 0
        repeat {
            let end = min(start + max(room, 1000), all.count)
            lists.append(Array(all[start..<end]) + exceptions + (start == 0 ? importantBlocks : []))
            start = end
        } while start < all.count

        blocks.removeAll(); cosmetic.removeAll(); exceptions.removeAll(); importantBlocks.removeAll()
        return lists.compactMap { list in
            guard let data = try? JSONSerialization.data(withJSONObject: list) else { return nil }
            return String(data: data, encoding: .utf8)
        }
    }

    // MARK: Parsing

    private mutating func parse(_ raw: String) {
        var line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") || line.hasPrefix("#") && !line.hasPrefix("##") && !line.hasPrefix("#@#") {
            return
        }
        if line.hasPrefix("127.0.0.1 ") || line.hasPrefix("0.0.0.0 ") {
            let host = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            guard host.contains("."), host != "0.0.0.0", host != "localhost" else { return }
            line = "||\(host)^"
        }
        if badFilters.contains(line) || line.contains("$badfilter") || line.contains(",badfilter") { return }

        if let r = line.range(of: "#@#") { parseCosmetic(domains: String(line[..<r.lowerBound]), selector: String(line[r.upperBound...]), exception: true); return }
        if let r = line.range(of: "##") { parseCosmetic(domains: String(line[..<r.lowerBound]), selector: String(line[r.upperBound...]), exception: false); return }
        // Other cosmetic flavours (#?#, #$#, #%#, ##^, #@$# …) need scripts.
        if line.contains("#?#") || line.contains("#$#") || line.contains("#%#") || line.contains("#@?#") || line.contains("#@$#") {
            stats.skipped += 1; return
        }
        parseNetwork(line)
    }

    private static let proceduralMarkers = [":has-text(", ":upward(", ":matches-css", ":xpath(", ":remove(", ":style(",
                                             ":matches-path(", ":min-text-length(", ":others(", ":watch-attr(",
                                             ":-abp-", ":matches-attr(", ":matches-prop(", ":remove-attr(",
                                             ":remove-class(", ":shadow(", ":spath(", "+js(", ":matches-media("]

    private mutating func parseCosmetic(domains: String, selector: String, exception: Bool) {
        let sel = selector.trimmingCharacters(in: .whitespaces)
        guard !sel.isEmpty, !sel.hasPrefix("+js"), !sel.hasPrefix("^"),
              !Self.proceduralMarkers.contains(where: sel.contains), sel.allSatisfy(\.isASCII) else {
            stats.skipped += 1; return
        }
        let (include, exclude, droppedInclude) = Self.parseDomains(domains, separator: ",")
        if droppedInclude && include.isEmpty { stats.skipped += 1; return }
        if exception {
            // Only generic exceptions on specific sites are supported (the common case in uBO lists).
            guard !include.isEmpty else { stats.skipped += 1; return }
            genericExceptions[sel, default: []].formUnion(include)
            return
        }
        stats.cosmetic += 1
        if include.isEmpty && exclude.isEmpty && domains.isEmpty {
            genericHide.append(sel)
        } else if !include.isEmpty {
            specificHide["if:" + include.sorted().joined(separator: ","), default: []].append(sel)
        } else if !exclude.isEmpty {
            specificHide["unless:" + exclude.sorted().joined(separator: ","), default: []].append(sel)
        } else {
            stats.cosmetic -= 1; stats.skipped += 1
        }
    }

    private static let unsupportedOptions: Set<String> = [
        "removeparam", "csp", "header", "permissions", "replace", "urlskip", "uritransform", "redirect-rule",
        "popup", "popunder", "elemhide", "ehide", "generichide", "ghide", "specifichide", "shide", "genericblock",
        "to", "denyallow", "method", "cname", "webrtc", "inline-script", "inline-font", "strict1p", "strict3p",
        "ipaddress", "responseheader", "urltransform", "empty", "mp4", "object", "object-subrequest",
    ]

    private mutating func parseNetwork(_ input: String) {
        var line = input
        let isException = line.hasPrefix("@@")
        if isException { line.removeFirst(2) }

        var pattern = line
        var options: [String] = []
        // Options start at the last `$` followed by an option name (a `$` can also appear inside a regex,
        // in the pattern or in an option value).
        var idx = line.endIndex
        while let dollar = line[..<idx].lastIndex(of: "$") {
            let rest = line[line.index(after: dollar)...]
            let first = rest.prefix { $0 != "," && $0 != "=" }
            let name = first.hasPrefix("~") ? first.dropFirst() : first
            if !name.isEmpty, name.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) {
                pattern = String(line[..<dollar])
                options = Self.splitOptions(String(rest))
                break
            }
            idx = dollar
        }

        var trigger: [String: Any] = [:]
        var types: [String] = []
        var excludedTypes: Set<String> = []
        var important = false
        var isDocumentException = false

        for opt in options {
            let negated = opt.hasPrefix("~")
            let body = negated ? String(opt.dropFirst()) : opt
            let name = body.split(separator: "=", maxSplits: 1).first.map(String.init)?.lowercased() ?? body
            let value = body.split(separator: "=", maxSplits: 1).dropFirst().first.map(String.init)
            if Self.unsupportedOptions.contains(name) { stats.skipped += 1; return }
            switch name {
            case "third-party", "3p":
                trigger["load-type"] = [negated ? "first-party" : "third-party"]
            case "first-party", "1p":
                trigger["load-type"] = [negated ? "third-party" : "first-party"]
            case "domain", "from":
                guard let value else { stats.skipped += 1; return }
                let (inc, exc, droppedInclude) = Self.parseDomains(value, separator: "|")
                if inc.isEmpty && (exc.isEmpty || droppedInclude) { stats.skipped += 1; return }
                if !inc.isEmpty { trigger["if-domain"] = inc.sorted().map { "*" + $0 } }
                else { trigger["unless-domain"] = exc.sorted().map { "*" + $0 } }
            case "important":
                important = true
            case "match-case":
                trigger["url-filter-is-case-sensitive"] = true
            case "redirect":
                break // block instead of serving a stub resource
            case "document", "doc":
                if isException { isDocumentException = true } else { types.append("document") }
            case "all":
                types.append(contentsOf: Self.allTypes + ["document"])
            default:
                guard let mapped = Self.typeMap[name] else { stats.skipped += 1; return }
                if negated { excludedTypes.formUnion(mapped) } else { types.append(contentsOf: mapped) }
            }
        }

        if !excludedTypes.isEmpty && types.isEmpty {
            types = Self.allTypes.filter { !excludedTypes.contains($0) }
        }
        if types.isEmpty && !isDocumentException {
            // Like uBO without strict blocking: don't block whole pages a user navigated to.
            types = Self.allTypes
        }
        if !types.isEmpty && !isDocumentException { trigger["resource-type"] = Array(Set(types)).sorted() }

        guard let filter = Self.regex(from: pattern) else { stats.skipped += 1; return }
        trigger["url-filter"] = filter

        if isDocumentException {
            // "@@||site^$document" turns everything off on that site.
            guard let host = Self.hostOnly(pattern) else { stats.skipped += 1; return }
            exceptions.append(rule(action: ["type": "ignore-previous-rules"],
                                   trigger: ["url-filter": ".*", "if-domain": ["*" + host]]))
            stats.exceptions += 1
            return
        }
        if isException {
            exceptions.append(rule(action: ["type": "ignore-previous-rules"], trigger: trigger))
            stats.exceptions += 1
        } else if important {
            importantBlocks.append(rule(action: ["type": "block"], trigger: trigger))
            stats.network += 1
        } else {
            blocks.append(rule(action: ["type": "block"], trigger: trigger))
            stats.network += 1
        }
    }

    // MARK: Helpers

    private static let allTypes = ["image", "style-sheet", "script", "font", "raw", "svg-document", "media", "ping"]
    private static let typeMap: [String: [String]] = [
        "script": ["script"], "image": ["image"], "stylesheet": ["style-sheet"], "css": ["style-sheet"],
        "xmlhttprequest": ["raw"], "xhr": ["raw"], "websocket": ["raw"], "other": ["raw"], "font": ["font"],
        "media": ["media"], "ping": ["ping"], "beacon": ["ping"], "subdocument": ["document"], "frame": ["document"],
    ]

    /// Splits options on commas, keeping commas inside a /regex/ value together.
    private static func splitOptions(_ s: String) -> [String] {
        var out: [String] = [], cur = "", inRegex = false, prev: Character = " "
        for ch in s {
            if ch == "/" && prev != "\\" && (cur.hasSuffix("=") || inRegex) { inRegex.toggle() }
            if ch == "," && !inRegex { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = "" } else { cur.append(ch) }
            prev = ch
        }
        if !cur.isEmpty { out.append(cur.trimmingCharacters(in: .whitespaces)) }
        return out
    }

    private func rule(action: [String: Any], trigger: [String: Any]) -> [String: Any] {
        ["action": action, "trigger": trigger]
    }

    /// Splits "a.com,~b.com" into included and excluded hosts. Entity domains ("google.*") and regex
    /// domains can't be expressed in WebKit, so they are dropped; `droppedInclude` says if any included one was.
    /// A rule that only had such includes must be skipped, or it would apply everywhere.
    private static func parseDomains(_ s: String, separator: Character) -> (Set<String>, Set<String>, droppedInclude: Bool) {
        var inc = Set<String>(), exc = Set<String>()
        var dropped = false
        for part in s.split(separator: separator) {
            var d = part.trimmingCharacters(in: .whitespaces).lowercased()
            let neg = d.hasPrefix("~")
            if neg { d.removeFirst() }
            let ok = !d.isEmpty && !d.hasSuffix(".*") && !d.hasPrefix("/") && d.allSatisfy({ $0.isASCII && !$0.isWhitespace })
            if !ok { if !neg { dropped = true }; continue }
            if neg { exc.insert(d) } else { inc.insert(d) }
        }
        return (inc, exc, dropped)
    }

    private static func hostOnly(_ pattern: String) -> String? {
        guard pattern.hasPrefix("||") else { return nil }
        var h = String(pattern.dropFirst(2))
        while let last = h.last, last == "^" || last == "/" || last == "|" { h.removeLast() }
        guard !h.isEmpty, h.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "." || $0 == "-" }) else { return nil }
        return h.lowercased()
    }

    private static func stripOption(_ name: String, from line: String) -> String {
        guard let dollar = line.lastIndex(of: "$") else { return line }
        let opts = line[line.index(after: dollar)...].split(separator: ",").filter { $0 != Substring(name) }
        let head = String(line[..<dollar])
        return opts.isEmpty ? head : head + "$" + opts.joined(separator: ",")
    }

    /// Converts an ABP/uBO pattern into WebKit's regex subset (no alternation, no {n}, no \d \w \s \b).
    static func regex(from pattern: String) -> String? {
        if pattern.hasPrefix("/") && pattern.hasSuffix("/") && pattern.count > 2 {
            let body = String(pattern.dropFirst().dropLast())
            let unsupported = ["|", "{", "\\d", "\\w", "\\s", "\\b", "(?", "\\D", "\\W", "\\S"]
            guard !unsupported.contains(where: body.contains), body.allSatisfy(\.isASCII) else { return nil }
            return body
        }
        guard pattern.allSatisfy(\.isASCII) else { return nil }
        var p = Substring(pattern)
        var out = ""
        if p.hasPrefix("||") {
            out = "^[^:]+://+([^:/]+\\.)?"
            p = p.dropFirst(2)
        } else if p.hasPrefix("|") {
            out = "^"
            p = p.dropFirst()
        }
        var anchoredEnd = false
        if p.hasSuffix("|") { anchoredEnd = true; p = p.dropLast() }
        while p.hasPrefix("*") { p = p.dropFirst() }
        while p.hasSuffix("*") { p = p.dropLast() }
        if p.isEmpty && out.isEmpty { return ".*" }

        for ch in p {
            switch ch {
            case "*": out += ".*"
            case "^": out += "[/:?=&]"
            case ".", "+", "?", "(", ")", "[", "]", "{", "}", "\\", "$", "|": out += "\\" + String(ch)
            default: out.append(ch)
            }
        }
        if anchoredEnd { out += "$" }
        return out
    }
}
