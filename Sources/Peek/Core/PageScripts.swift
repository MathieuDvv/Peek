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

    /// Before a tab sleeps: where it was scrolled, and whether any field holds text that wasn't sent.
    static let sleepState = """
    (() => {
      const fields = [...document.querySelectorAll('input:not([type=hidden]):not([type=checkbox]):not([type=radio]), textarea')];
      const dirty = fields.some(f => f.value && f.value !== f.defaultValue)
        || [...document.querySelectorAll('[contenteditable=""], [contenteditable="true"], [contenteditable="plaintext-only"]')]
             .some(e => e.innerText.trim().length > 0);
      return { y: window.scrollY, dirty };
    })()
    """

    /// Little Peek: Space held while clicking a link sends the link to Peek instead of following it.
    /// Space over a link is held back from scrolling; a quick tap still scrolls, as Space does elsewhere.
    static let littlePeek = """
    (() => {
      if (window.__peekLittle) return;
      window.__peekLittle = true;
      let held = false, used = false, downAt = 0, hovered = null;
      const link = (t) => (t && t.closest) ? t.closest('a[href]') : null;
      const editable = (el) => !!el && (el.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(el.tagName));
      document.addEventListener('mouseover', (e) => { hovered = link(e.target); }, true);
      addEventListener('keydown', (e) => {
        if (e.key !== ' ' || e.metaKey || e.ctrlKey || e.altKey || editable(document.activeElement)) return;
        if (!held && !hovered) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        if (!held) { held = true; used = false; downAt = Date.now(); }
      }, true);
      addEventListener('keyup', (e) => {
        if (e.key !== ' ' || !held) return;
        held = false;
        e.preventDefault();
        e.stopImmediatePropagation();
        if (!used && Date.now() - downAt < 250) {
          scrollBy({ top: (e.shiftKey ? -1 : 1) * innerHeight * 0.85, behavior: 'smooth' });
        }
      }, true);
      addEventListener('blur', () => { held = false; });
      const intercept = (e) => {
        if (!held || e.button !== 0) return;
        const a = link(e.target);
        if (!a || !/^https?:/i.test(a.href)) return;
        e.preventDefault();
        e.stopImmediatePropagation();
        if (e.type !== 'click') return;
        used = true;
        try { webkit.messageHandlers.peekLittle.postMessage(a.href); } catch (_) {}
      };
      for (const t of ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click']) addEventListener(t, intercept, true);
    })()
    """

    /// Reports whether the page plays sound, and mutes or unmutes its audio and video on request.
    static let audio = """
    (() => {
      if (window.__peekAudio) return;
      window.__peekAudio = true;
      let muted = false, last = null;
      const media = () => [...document.querySelectorAll('video, audio')];
      const audible = (m) => !m.paused && !m.ended && m.volume > 0 && (!m.muted || m.__peekMuted) && m.readyState > 1;
      const report = () => {
        const now = media().some(audible);
        if (now === last) return;
        last = now;
        try { webkit.messageHandlers.peekAudio.postMessage(now); } catch (_) {}
      };
      for (const t of ['play', 'playing', 'pause', 'ended', 'volumechange', 'emptied']) {
        document.addEventListener(t, (e) => {
          const m = e.target;
          if (muted && (t === 'play' || t === 'playing') && m && !m.muted) { m.__peekMuted = true; m.muted = true; }
          setTimeout(report, 60);
        }, true);
      }
      window.__peekSetMuted = (on) => {
        muted = on;
        for (const m of media()) {
          if (on && !m.muted) { m.__peekMuted = true; m.muted = true; }
          if (!on && m.__peekMuted) { m.__peekMuted = false; m.muted = false; }
        }
        report();
      };
    })();
    """

    /// The article on the page for Reader: the element holding most of the paragraph text, cleaned up.
    static let readerArticle = """
    (() => {
      const candidates = [...document.querySelectorAll('article, main, [role="main"], .post, .entry-content, .article, #content, section, div')];
      let best = document.querySelector('article') || null, bestScore = 0;
      for (const el of candidates) {
        const ps = el.querySelectorAll(':scope > p, :scope > div > p, :scope > section > p');
        let score = 0;
        for (const p of ps) score += Math.min(p.innerText.length, 600);
        if (el.tagName === 'ARTICLE') score *= 1.3;
        if (score > bestScore) { bestScore = score; best = el; }
      }
      if (!best || bestScore < 400) return null;
      const clone = best.cloneNode(true);
      clone.querySelectorAll('script, style, noscript, iframe, form, nav, aside, footer, header button, button, input, select, svg, [aria-hidden="true"], [role="navigation"], .share, .social, .advert, .ad, .ads, .newsletter, .related').forEach(e => e.remove());
      clone.querySelectorAll('img').forEach(i => {
        const src = i.currentSrc || i.src || i.dataset.src;
        if (src) i.setAttribute('src', new URL(src, location.href).href); else i.remove();
        i.removeAttribute('srcset'); i.removeAttribute('width'); i.removeAttribute('height'); i.removeAttribute('style');
      });
      clone.querySelectorAll('a[href]').forEach(a => a.setAttribute('href', new URL(a.getAttribute('href'), location.href).href));
      clone.querySelectorAll('*').forEach(e => { e.removeAttribute('style'); e.removeAttribute('class'); e.removeAttribute('id'); });
      const h1 = document.querySelector('h1');
      const byline = document.querySelector('[rel=author], .author, .byline, [itemprop=author]');
      return { title: (h1 && h1.innerText.trim()) || document.title, site: location.hostname.replace(/^www\\./, ''),
               byline: byline ? byline.innerText.trim().slice(0, 120) : '', html: clone.innerHTML, url: location.href };
    })()
    """

    /// How many times `q` appears in the page's visible text (case-insensitive), for the find bar.
    static func findCount(_ q: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [q])) ?? Data("[\"\"]".utf8)
        let arg = String(decoding: data, as: UTF8.self)
        return """
        (() => {
          const q = \(arg)[0].toLowerCase();
          if (!q) return 0;
          const t = (document.body ? document.body.innerText : '').toLowerCase();
          let n = 0, i = 0;
          while ((i = t.indexOf(q, i)) !== -1 && n < 9999) { n++; i += q.length; }
          return n;
        })()
        """
    }

    /// The field being typed in: its label or placeholder and current text, for "Write with Chat".
    static let focusedField = """
    (() => {
      const e = document.activeElement;
      if (!e) return null;
      const editable = e.isContentEditable || e.tagName === 'TEXTAREA'
        || (e.tagName === 'INPUT' && /^(text|search|email|url|)$/i.test(e.type || ''));
      if (!editable || e.disabled || e.readOnly) return null;
      const token = crypto.randomUUID?.() || String(Math.random());
      const value = e.isContentEditable ? e.innerText : e.value;
      globalThis.peekWritingField = { element: e, token, value };
      const label = (e.labels && e.labels[0] && e.labels[0].innerText) || e.getAttribute('aria-label') || e.placeholder || e.name || '';
      return { token, label: label.trim().slice(0, 200), text: value.slice(0, 4000) };
    })()
    """

    /// Replaces the focused field's text, so the page sees it as typed (input events fire).
    static func insertIntoField(_ text: String, token: String) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: [text, token])) ?? Data("[]".utf8)
        let arg = String(decoding: data, as: UTF8.self)
        return """
        (() => {
          const e = document.activeElement;
          const [value, token] = \(arg);
          const target = globalThis.peekWritingField;
          if (!target || target.token !== token || target.element !== e || !e.isConnected
              || e.disabled || e.readOnly || (e.tagName === 'INPUT' && !/^(text|search|email|url)$/i.test(e.type))
              || (e.isContentEditable ? e.innerText : e.value) !== target.value) return false;
          delete globalThis.peekWritingField;
          e.focus();
          if (e.isContentEditable) {
            const range = document.createRange();
            range.selectNodeContents(e);
            const selection = getSelection();
            selection.removeAllRanges();
            selection.addRange(range);
            return document.execCommand('insertText', false, value);
          }
          const proto = e.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
          Object.getOwnPropertyDescriptor(proto, 'value').set.call(e, value);
          e.dispatchEvent(new Event('input', { bubbles: true }));
          e.dispatchEvent(new Event('change', { bubbles: true }));
          return true;
        })()
        """
    }
}
