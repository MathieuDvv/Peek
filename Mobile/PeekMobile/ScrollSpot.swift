import Foundation

/// Where someone is on a page, in a form that survives a different layout. The Mac and the phone often get
/// different versions of a page (desktop and mobile), so a pixel offset, or even a fraction of the height,
/// lands somewhere else. The anchor is the block of text at the top of the screen, and how far into it.
/// The fraction is the fallback when that text can't be found on the other side.
struct ScrollSpot: Equatable {
    struct Anchor: Equatable {
        var tag: String
        var text: String
        /// How far the top of the screen is into the block, 0…1.
        var offset: Double
        /// When the block starts below the top of the screen: by how many CSS pixels.
        var pad: Double
    }

    var y: Double
    var anchor: Anchor?

    init(y: Double, anchor: Anchor? = nil) {
        self.y = y
        self.anchor = anchor
    }

    init?(json: Any?) {
        guard let d = json as? [String: Any], let y = (d["y"] as? NSNumber)?.doubleValue else { return nil }
        self.y = min(1, max(0, y))
        if let a = d["anchor"] as? [String: Any], let tag = a["tag"] as? String, let text = a["text"] as? String {
            anchor = Anchor(tag: tag, text: text, offset: (a["offset"] as? NSNumber)?.doubleValue ?? 0,
                            pad: (a["pad"] as? NSNumber)?.doubleValue ?? 0)
        }
    }

    var json: [String: Any] {
        var d: [String: Any] = ["y": y]
        if let anchor {
            d["anchor"] = ["tag": anchor.tag, "text": anchor.text, "offset": anchor.offset, "pad": anchor.pad]
        }
        return d
    }

    var anchorJSON: String {
        guard let anchor, let data = try? JSONSerialization.data(withJSONObject: json["anchor"] as Any) else { return "null" }
        _ = anchor
        return String(decoding: data, as: UTF8.self)
    }

    /// Defines `window.__peekSync` (once per page, in Peek's own script world): `read()` gives where the
    /// screen is; `target(anchor, y)` gives where the page should scroll to, in CSS pixels.
    /// The Mac carries the same script in PeekSync.swift: keep the two in step.
    static let helpers = """
    window.__peekSync = window.__peekSync || (() => {
      const SEL = 'h1,h2,h3,h4,h5,h6,p,li,pre,blockquote,figcaption,dt,dd,td,th';
      const norm = e => (e.innerText || '').trim().replace(/\\s+/g, ' ').slice(0, 80);
      let cache = null;
      function read() {
        const h = document.documentElement.scrollHeight - innerHeight;
        const y = h > 0 ? Math.min(1, Math.max(0, scrollY / h)) : 0;
        for (const py of [8, 40, 90, 160, 240]) {
          for (const px of [0.3, 0.55]) {
            const hit = document.elementFromPoint(innerWidth * px, py);
            const e = hit && hit.closest(SEL);
            if (!e) continue;
            const text = norm(e);
            if (text.length < 12) continue;
            const r = e.getBoundingClientRect();
            return { y, anchor: { tag: e.tagName, text,
              offset: Math.max(0, Math.min(1, -r.top / Math.max(1, r.height))), pad: Math.max(0, r.top) } };
          }
        }
        return { y, anchor: null };
      }
      function find(a) {
        if (cache && cache.text === a.text && cache.el.isConnected) return cache.el;
        const head = a.text.slice(0, 40);
        for (const e of document.getElementsByTagName(a.tag)) {
          const t = norm(e);
          if (t === a.text || (t.length >= 12 && t.startsWith(head))) { cache = { text: a.text, el: e }; return e; }
        }
        return null;
      }
      function target(a, y) {
        const e = a && find(a);
        if (e) {
          const r = e.getBoundingClientRect();
          return { top: Math.max(0, scrollY + r.top + r.height * a.offset - a.pad), anchored: true };
        }
        return { top: Math.max(0, (document.documentElement.scrollHeight - innerHeight) * y), anchored: false };
      }
      return { read, target };
    })();
    """
}
