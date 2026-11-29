import Foundation

/// JavaScript run in pages (in Peek's own isolated content world, so pages can't see or tamper with it).
enum PageScripts {
    /// Report painted header changes in the isolated world, without polling page snapshots.
    static let headerColorObserver = """
    (() => {
      const canvas = document.createElement("canvas");
      canvas.width = canvas.height = 1;
      const context = canvas.getContext("2d", { willReadFrequently: true });
      const pixels = new Map();
      const targets = new Set();
      const rgba = (value) => {
        if (!context || !value || value === "transparent") return [0, 0, 0, 0];
        if (pixels.has(value)) return pixels.get(value);
        context.clearRect(0, 0, 1, 1);
        context.fillStyle = "transparent";
        context.fillStyle = value;
        context.fillRect(0, 0, 1, 1);
        const color = Array.from(context.getImageData(0, 0, 1, 1).data);
        if (pixels.size > 128) pixels.clear();
        pixels.set(value, color);
        return color;
      };
      const hex = (channels) => "#" + channels.slice(0, 3)
        .map(v => Math.round(v).toString(16).padStart(2, "0")).join("");
      const sample = () => {
        if (innerWidth < 10 || !document.body) return "";
        targets.clear();
        const counts = new Map();
        const styles = new Map();
        let uncertain = 0;
        for (const y of [4, 16, 30]) {
          for (const x of [0.12, 0.33, 0.54, 0.75, 0.90]) {
            const elements = document.elementsFromPoint(innerWidth * x, y);
            for (let element = elements[0]; element && !targets.has(element); element = element.parentElement) {
              targets.add(element);
            }
            const channels = [0, 0, 0];
            let remaining = 1;
            for (const element of elements) {
              targets.add(element);
              let style = styles.get(element);
              if (!style) {
                style = getComputedStyle(element);
                styles.set(element, style);
              }
              const opacity = Number(style.opacity);
              if (opacity === 0) continue;
              if ((style.backgroundImage !== "none" || style.backdropFilter !== "none") && remaining > 0.1) {
                uncertain++;
                break;
              }
              const color = rgba(style.backgroundColor);
              const alpha = remaining * opacity * color[3] / 255;
              for (let i = 0; i < 3; i++) channels[i] += color[i] * alpha;
              remaining -= alpha;
              if (remaining < 0.02) break;
            }
            if (remaining > 0.07) continue;
            const color = hex(channels.map(channel => channel / (1 - remaining)));
            counts.set(color, (counts.get(color) || 0) + 1);
          }
        }
        if (uncertain >= 6) return ""; // Ask WebKit for actual pixels for gradients and images.
        const dominant = [...counts].sort((a, b) => b[1] - a[1])[0];
        if (dominant && dominant[1] >= 5) return dominant[0];
        for (const meta of document.querySelectorAll('meta[name="theme-color"]')) {
          if (meta.media && !matchMedia(meta.media).matches) continue;
          const color = rgba(meta.content);
          if (color[3] >= 240) return hex(color);
        }
        return "";
      };
      globalThis.peekHeaderColor = sample;
      let last;
      let timer;
      let revision = 0;
      const report = () => {
        timer = undefined;
        if (document.visibilityState === "hidden") return;
        const color = sample();
        if (color && last === color) return;
        last = color;
        window.webkit.messageHandlers.peekHeaderColor.postMessage({color, url: location.href});
      };
      const queue = () => {
        if (timer === undefined) timer = setTimeout(report, 55);
      };
      const settle = () => {
        queue();
        const current = ++revision;
        setTimeout(() => { if (current === revision) queue(); }, 280);
      };
      const stateAttributes = ["dark", "theme", "theater", "theater-requested", "fullscreen", "data-theme", "color-scheme"];
      const observer = new MutationObserver(records => {
        if (records.some(record => targets.has(record.target) || record.target === document.body ||
            record.target === document.documentElement || stateAttributes.includes(record.attributeName) ||
            document.head?.contains(record.target))) queue();
      });
      observer.observe(document, { subtree: true, childList: true, attributes: true,
        attributeFilter: ["class", "style", "hidden", "content", "media", ...stateAttributes] });
      for (const event of ["click", "fullscreenchange", "pageshow", "visibilitychange"]) {
        document.addEventListener(event, settle, true);
      }
      document.addEventListener("transitionend", queue, true);
      document.addEventListener("DOMContentLoaded", settle, { once: true });
      window.addEventListener("load", queue, { once: true });
      window.addEventListener("pageshow", settle);
      window.addEventListener("resize", queue);
      window.addEventListener("scroll", queue, { passive: true });
      matchMedia("(prefers-color-scheme: dark)").addEventListener("change", settle);
    })()
    """

    /// Candidate favicon URLs, best first.
    static let favicons = """
    (() => {
      const links = [...document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]')];
      const size = (l) => { const s = (l.sizes && l.sizes.value) || ''; const n = parseInt(s, 10); return isNaN(n) ? 0 : n; };
      links.sort((a, b) => {
        const sa = size(a), sb = size(b);
        const score = (s) => s === 0 ? 50 : Math.abs(s - 32);
        return score(sa) - score(sb);
      });
      return links.map(l => l.href).filter(Boolean);
    })()
    """

    /// The readable text of the page, for "Ask on this page".
    static let pageText = """
    (() => {
      const main = document.querySelector('article, main, [role="main"]');
      let text = (main && main.innerText) || '';
      if (text.length < 500) text = document.body ? document.body.innerText : '';
      text = text.replace(/[ \\t]+\\n/g, '\\n').replace(/\\n{3,}/g, '\\n\\n').trim();
      return { title: document.title, url: location.href, text, selection: String(getSelection() || '') };
    })()
    """

    /// Without the passkey entitlement WebKit advertises WebAuthn, then fails every request, so sites like
    /// GitHub start a passkey prompt on load and show "Authentication failed". This keeps WebAuthn present
    /// (sites still show their other sign-in options) but reports no platform authenticator and no autofill
    /// passkeys, and leaves the background (conditional) passkey request waiting quietly instead of failing.
    static let hideWebAuthn = """
    (() => {
      const P = window.PublicKeyCredential;
      if (P) {
        try { P.isUserVerifyingPlatformAuthenticatorAvailable = () => Promise.resolve(false); } catch (_) {}
        try { P.isConditionalMediationAvailable = () => Promise.resolve(false); } catch (_) {}
        try { P.getClientCapabilities = () => Promise.resolve({ conditionalGet: false, conditionalCreate: false,
          passkeyPlatformAuthenticator: false, userVerifyingPlatformAuthenticator: false, hybridTransport: false }); } catch (_) {}
      }
      if (navigator.credentials) {
        const get = navigator.credentials.get.bind(navigator.credentials);
        navigator.credentials.get = (o) => {
          if (o && o.publicKey && o.mediation === 'conditional') {
            return new Promise((resolve, reject) => {
              if (o.signal) o.signal.addEventListener('abort', () => reject(o.signal.reason || new DOMException('Aborted', 'AbortError')));
            });
          }
          return get(o);
        };
      }
    })();
    """
}
