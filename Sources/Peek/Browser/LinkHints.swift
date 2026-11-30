import WebKit

/// ⌘J link hints: every link and control on screen gets a short label, and typing it follows the link,
/// so a page can be used without the pointer.
extension PageScripts {
    /// Its own isolated world: the page can't see the labels' listeners or read what was typed.
    static let hintsWorld = WKContentWorld.world(name: "PeekLinkHints")

    /// The body of an async function (for `callAsyncJavaScript`), given `newTab`. It resolves once a label
    /// is chosen or the hints are dismissed: with the link's address when it should open in a background
    /// tab (⇧ on the last letter, or `newTab`), otherwise with null after clicking or focusing the target.
    static let linkHints = """
        if (window.__peekHints) { window.__peekHints(); return null; }
        const selector = 'a[href], button, input:not([type=hidden]), textarea, select, summary, label[for], ' +
          '[role=button], [role=link], [role=tab], [role=checkbox], [role=radio], [role=menuitem], [role=option], ' +
          '[role=switch], [onclick], [contenteditable=""], [contenteditable=true], [tabindex]:not([tabindex="-1"])';
        const vw = innerWidth, vh = innerHeight;
        const targets = [];
        for (const el of document.querySelectorAll(selector)) {
          if (targets.length >= 600) break;
          if (newTab && !el.closest('a[href]')) continue;
          if (el.disabled || el.getAttribute('aria-hidden') === 'true') continue;
          const r = Array.from(el.getClientRects()).find(r => r.width >= 4 && r.height >= 4);
          if (!r || r.bottom <= 0 || r.right <= 0 || r.top >= vh || r.left >= vw) continue;
          const x = Math.min(Math.max(r.left + Math.min(r.width / 2, 12), 1), vw - 1);
          const y = Math.min(Math.max(r.top + r.height / 2, 1), vh - 1);
          const hit = document.elementFromPoint(x, y);
          if (!hit || !(hit === el || el.contains(hit) || hit.contains(el))) continue;
          // A control inside a link already labeled (or the reverse) is one target.
          if (targets.some(t => t.el.contains(el) || el.contains(t.el))) continue;
          targets.push({ el, r });
        }
        if (!targets.length) return null;

        const letters = 'fjdkslaghrueiwoqptyvbcnmxz';
        const width = targets.length <= letters.length ? 1 : 2;
        const labelAt = i => width === 1 ? letters[i] : letters[Math.floor(i / letters.length)] + letters[i % letters.length];

        const host = document.createElement('peek-hints');
        host.style.cssText = 'all: initial; position: fixed; inset: 0; z-index: 2147483647; pointer-events: none;';
        const root = host.attachShadow({ mode: 'closed' });
        const style = document.createElement('style');
        style.textContent = `
          .h { position: fixed; transform: translate(-4px, -4px); padding: 1px 4px; border-radius: 5px;
               font: 700 11px/15px ui-monospace, SFMono-Regular, Menlo, monospace; letter-spacing: .04em;
               text-transform: uppercase; color: #fff; background: rgba(20, 20, 22, .92);
               box-shadow: 0 1px 3px rgba(0, 0, 0, .35), 0 0 0 1px rgba(255, 255, 255, .14); }
          .h b { color: #ffb86b; font-weight: 700; }
          .h.out { display: none; }`;
        root.appendChild(style);
        const hints = targets.map((t, i) => {
          const label = labelAt(i);
          const node = document.createElement('div');
          node.className = 'h';
          node.style.left = Math.max(t.r.left, 4) + 'px';
          node.style.top = Math.max(t.r.top, 4) + 'px';
          node.textContent = label;
          root.appendChild(node);
          return { ...t, label, node };
        });
        (document.body || document.documentElement).appendChild(host);

        return await new Promise(resolve => {
          let typed = '';
          const finish = value => {
            window.__peekHints = null;
            removeEventListener('keydown', onKey, true);
            removeEventListener('scroll', cancel, true);
            removeEventListener('resize', cancel, true);
            removeEventListener('blur', cancel, true);
            removeEventListener('mousedown', cancel, true);
            host.remove();
            resolve(value);
          };
          const cancel = () => finish(null);
          const follow = (el, background) => {
            const link = el.closest('a[href]');
            if (link && (background || newTab)) return finish(link.href);
            finish(null);
            const tag = el.tagName;
            const types = ['checkbox', 'radio', 'button', 'submit', 'reset', 'file', 'image', 'color'];
            if ((tag === 'INPUT' && !types.includes(el.type)) || tag === 'TEXTAREA' || tag === 'SELECT' || el.isContentEditable) {
              el.focus();
              if (el.select && tag !== 'SELECT') el.select();
            } else {
              el.focus({ preventScroll: true });
              el.click();
            }
          };
          const onKey = e => {
            if (e.metaKey || e.ctrlKey) {
              // ⌘J again closes the hints instead of showing them anew.
              if (e.metaKey && e.key.toLowerCase() === 'j') { e.preventDefault(); e.stopImmediatePropagation(); }
              return cancel();
            }
            e.preventDefault();
            e.stopImmediatePropagation();
            if (e.key === 'Escape') return cancel();
            if (e.key === 'Backspace') typed = typed.slice(0, -1);
            else if (e.key.length === 1 && letters.includes(e.key.toLowerCase())) typed += e.key.toLowerCase();
            else return;
            const matches = hints.filter(h => h.label.startsWith(typed));
            if (!matches.length) { typed = typed.slice(0, -1); return; }
            if (matches.length === 1 && matches[0].label === typed) return follow(matches[0].el, e.shiftKey);
            for (const h of hints) {
              const on = h.label.startsWith(typed);
              h.node.classList.toggle('out', !on);
              if (on) {
                const done = document.createElement('b');
                done.textContent = typed;
                h.node.replaceChildren(done, h.label.slice(typed.length));
              }
            }
          };
          window.__peekHints = cancel;
          addEventListener('keydown', onKey, true);
          addEventListener('scroll', cancel, true);
          addEventListener('resize', cancel, true);
          addEventListener('blur', cancel, true);
          addEventListener('mousedown', cancel, true);
        });
        """
}
