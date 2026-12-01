import WebKit

/// The page side of Peek Inspect. It is added to a tab's content controller only once Inspect has been
/// opened in that tab, so pages nobody inspects never run it.
///
/// It runs in the page's own world (it has to see the page's `console`, `fetch` and objects), keeps
/// what it reports small (previews, not whole objects), and sends events in batches at most every 40 ms.
/// Everything else is pulled on demand by the panel through `window.__peekInspect`.
enum DevToolsProbe {
    static let messageName = "peekInspect"

    static let source = #"""
(() => {
  if (window.__peekInspect) return;
  const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.peekInspect;
  if (!handler) return;
  const W = window, D = document;
  const _setTimeout = W.setTimeout.bind(W), _raf = W.requestAnimationFrame.bind(W);
  const _now = performance.now.bind(performance);
  const _fetch = W.fetch && W.fetch.bind(W);
  const _ObjectKeys = Object.keys, _getOwn = Object.getOwnPropertyNames, _getDesc = Object.getOwnPropertyDescriptor;
  const _getProto = Object.getPrototypeOf, _toStr = Object.prototype.toString;

  // ---- Batching -------------------------------------------------------------------------------
  let queue = [], timer = 0, attached = true, ring = [];
  const flush = () => {
    timer = 0;
    if (!queue.length) return;
    const batch = queue; queue = [];
    try { handler.postMessage({ events: batch }); } catch (e) {}
  };
  const emit = (e) => {
    if (!attached) {
      // Closed: keep the latest console lines so reopening shows what just happened.
      if (e.k === 'console' || e.k === 'exception') { ring.push(e); if (ring.length > 200) ring.shift(); }
      return;
    }
    queue.push(e);
    if (queue.length > 400) flush();
    else if (!timer) timer = _setTimeout(flush, 40);
  };

  // ---- Object previews ------------------------------------------------------------------------
  const objects = new Map();
  let nextObject = 1;
  const keep = (o) => {
    const id = nextObject++;
    objects.set(id, o);
    if (objects.size > 6000) { const first = objects.keys().next().value; objects.delete(first); }
    return id;
  };

  const nodeIds = new WeakMap(), nodes = new Map();
  let nextNode = 1;
  const nodeId = (n) => {
    if (!n) return 0;
    let id = nodeIds.get(n);
    if (!id) { id = nextNode++; nodeIds.set(n, id); nodes.set(id, new WeakRef(n)); }
    return id;
  };
  const nodeFor = (id) => { const r = nodes.get(id); return r && r.deref(); };

  const className = (o) => {
    try {
      const p = _getProto(o);
      if (p === null) return 'Object';
      const c = p.constructor;
      return (c && typeof c.name === 'string' && c.name) || _toStr.call(o).slice(8, -1);
    } catch (e) { return 'Object'; }
  };

  const nodeSummary = (n) => {
    if (n.nodeType === 1) {
      return { t: 'node', node: nodeId(n), tag: n.localName, id: n.id || '',
               cls: (typeof n.className === 'string' ? n.className : '').trim().split(/\s+/).filter(Boolean).slice(0, 4) };
    }
    if (n.nodeType === 3) return { t: 'node', node: nodeId(n), text: (n.data || '').slice(0, 120) };
    if (n.nodeType === 9) return { t: 'node', node: nodeId(n), tag: '#document' };
    return { t: 'node', node: nodeId(n), tag: n.nodeName };
  };

  const preview = (v, depth) => {
    const type = typeof v;
    if (v === null) return { t: 'null' };
    if (type === 'undefined') return { t: 'undefined' };
    if (type === 'string') return { t: 'string', v: v.length > 10000 ? v.slice(0, 10000) + '…' : v };
    if (type === 'number') return { t: 'number', v: Object.is(v, -0) ? '-0' : String(v) };
    if (type === 'boolean') return { t: 'boolean', v: String(v) };
    if (type === 'bigint') return { t: 'bigint', v: String(v) + 'n' };
    if (type === 'symbol') return { t: 'symbol', v: String(v) };
    if (type === 'function') {
      let src = '';
      try { src = Function.prototype.toString.call(v); } catch (e) {}
      return { t: 'function', id: keep(v), name: v.name || '', async: src.startsWith('async'),
               cls: src.startsWith('class'), src: src.slice(0, 300) };
    }
    try {
      if (typeof Node !== 'undefined' && v instanceof Node) return nodeSummary(v);
      if (v instanceof Error) return { t: 'error', id: keep(v), name: v.name || 'Error', v: String(v.message || ''), stack: String(v.stack || '') };
      if (v instanceof Date) return { t: 'date', v: isNaN(v) ? 'Invalid Date' : v.toISOString() };
      if (v instanceof RegExp) return { t: 'regexp', v: String(v) };
      if (v instanceof Promise) return { t: 'object', id: keep(v), cls: 'Promise', props: [] };
    } catch (e) {}
    const id = keep(v);
    const cls = className(v);
    if (Array.isArray(v) || ArrayBuffer.isView(v) && !(v instanceof DataView)) {
      const out = { t: 'array', id, cls, len: v.length };
      if (depth > 0) {
        out.items = [];
        const n = Math.min(v.length, 100);
        for (let i = 0; i < n; i++) out.items.push(preview(v[i], depth - 1));
      }
      return out;
    }
    if (v instanceof Map || v instanceof Set) {
      const out = { t: v instanceof Map ? 'map' : 'set', id, cls, len: v.size };
      if (depth > 0) {
        out.items = [];
        let i = 0;
        for (const e of v) {
          if (i++ >= 50) break;
          out.items.push(v instanceof Map ? { k: preview(e[0], 0), v: preview(e[1], depth - 1) } : preview(e, depth - 1));
        }
      }
      return out;
    }
    const out = { t: 'object', id, cls };
    if (depth > 0) {
      out.props = [];
      let keys = [];
      try { keys = _ObjectKeys(v); } catch (e) {}
      out.more = keys.length > 60;
      for (const k of keys.slice(0, 60)) {
        let d;
        try { d = _getDesc(v, k); } catch (e) {}
        if (d && d.get && !('value' in d)) out.props.push({ k, v: { t: 'getter' } });
        else { let val; try { val = v[k]; } catch (e) { val = e; } out.props.push({ k, v: preview(val, depth - 1) }); }
      }
    }
    return out;
  };

  // ---- Console ------------------------------------------------------------------------------
  const source = (skip) => {
    const stack = String(new Error().stack || '').split('\n');
    for (let i = skip; i < stack.length; i++) {
      const line = stack[i];
      if (!line || line.includes('__peekInspect') || line.includes('[native code]')) continue;
      const m = line.match(/@?((?:https?|file|blob|webkit-extension):[^\s]+?):(\d+):(\d+)$/);
      if (m) return { url: m[1], line: +m[2], col: +m[3] };
    }
    return null;
  };

  const counters = new Map(), timers = new Map();
  let groupDepth = 0;
  const methods = ['log', 'info', 'warn', 'error', 'debug', 'trace', 'dir', 'dirxml', 'table', 'assert', 'clear',
                   'group', 'groupCollapsed', 'groupEnd', 'count', 'countReset', 'time', 'timeLog', 'timeEnd'];
  const original = {};
  for (const m of methods) {
    const fn = W.console[m];
    if (typeof fn !== 'function') continue;
    original[m] = fn;
    const wrapped = function (...args) {
      try { record(m, args); } catch (e) {}
      return fn.apply(this, args);
    };
    try { Object.defineProperty(wrapped, 'name', { value: m }); } catch (e) {}
    W.console[m] = wrapped;
  }

  const record = (m, args) => {
    let level = m, list = args, extra = {};
    switch (m) {
      case 'assert':
        if (args[0]) return;
        level = 'error'; list = ['Assertion failed' + (args.length > 1 ? ':' : ''), ...args.slice(1)]; break;
      case 'clear': emit({ k: 'clear' }); return;
      case 'count': case 'countReset': {
        const label = args.length ? String(args[0]) : 'default';
        if (m === 'countReset') { counters.delete(label); return; }
        const n = (counters.get(label) || 0) + 1; counters.set(label, n);
        level = 'log'; list = [label + ': ' + n]; break;
      }
      case 'time': timers.set(args.length ? String(args[0]) : 'default', _now()); return;
      case 'timeLog': case 'timeEnd': {
        const label = args.length ? String(args[0]) : 'default';
        const start = timers.get(label);
        if (start === undefined) return;
        if (m === 'timeEnd') timers.delete(label);
        level = 'log'; list = [label + ': ' + (_now() - start).toFixed(2) + ' ms', ...args.slice(1)]; extra.timer = true; break;
      }
      case 'group': case 'groupCollapsed':
        emit({ k: 'console', level: m, args: (args.length ? args : ['console.group']).map(a => preview(a, 1)), depth: groupDepth, ts: Date.now() });
        groupDepth++; return;
      case 'groupEnd': groupDepth = Math.max(0, groupDepth - 1); emit({ k: 'console', level: 'groupEnd', args: [], depth: groupDepth }); return;
      case 'dir': case 'dirxml': level = 'log'; break;
      case 'trace': level = 'trace'; extra.stack = String(new Error().stack || '').split('\n').slice(2).join('\n'); break;
      case 'table': level = 'table'; break;
    }
    emit({ k: 'console', level, args: list.map(a => preview(a, level === 'table' ? 2 : 1)), src: source(3),
           depth: groupDepth, ts: Date.now(), ...extra });
  };

  W.addEventListener('error', (e) => {
    if (e instanceof ErrorEvent) {
      emit({ k: 'console', level: 'error', exception: true, ts: Date.now(),
             args: [e.error !== undefined && e.error !== null ? preview(e.error, 1) : { t: 'string', v: String(e.message) }],
             src: e.filename ? { url: e.filename, line: e.lineno, col: e.colno } : null });
    } else if (e.target && e.target !== W && e.target.nodeType === 1) {
      const t = e.target, url = t.currentSrc || t.src || t.href || '';
      emit({ k: 'console', level: 'error', ts: Date.now(), args: [{ t: 'string', v: 'Failed to load resource: ' + url }],
             netFail: url, src: null });
    }
  }, true);
  W.addEventListener('unhandledrejection', (e) => {
    emit({ k: 'console', level: 'error', exception: true, ts: Date.now(),
           args: [{ t: 'string', v: 'Unhandled promise rejection:' }, preview(e.reason, 1)], src: null });
  });

  // ---- Network ------------------------------------------------------------------------------
  let nextRequest = 1;
  const MAX_BODY = 200000;
  const headerList = (h) => { const out = []; try { h.forEach((v, k) => out.push([k, v])); } catch (e) {} return out; };
  const bodyPreview = (b) => {
    if (b == null) return null;
    if (typeof b === 'string') return b.slice(0, MAX_BODY);
    if (b instanceof URLSearchParams) return b.toString();
    if (typeof FormData !== 'undefined' && b instanceof FormData) {
      const parts = []; for (const [k, v] of b) parts.push(k + '=' + (typeof v === 'string' ? v : '[File ' + (v.name || '') + ']'));
      return parts.join('&');
    }
    if (b instanceof Blob) return '[Blob ' + b.size + ' bytes]';
    if (b instanceof ArrayBuffer || ArrayBuffer.isView(b)) return '[Binary ' + b.byteLength + ' bytes]';
    return String(b);
  };
  const textual = (type) => !type || /json|text|javascript|xml|html|css|graphql|x-www-form-urlencoded/i.test(type);
  const absolute = (u) => { try { return new URL(u, location.href).href; } catch (e) { return String(u); } };

  if (_fetch) {
    W.fetch = function (input, init) {
      const id = nextRequest++;
      let url = '', method = 'GET', headers = [];
      try {
        const req = input instanceof Request ? input : null;
        url = absolute(req ? req.url : input);
        method = ((init && init.method) || (req && req.method) || 'GET').toUpperCase();
        headers = headerList(new Headers((init && init.headers) || (req && req.headers) || undefined));
        emit({ k: 'api', phase: 'start', id, kind: 'fetch', url, method, reqHeaders: headers,
               reqBody: bodyPreview(init && init.body), t: _now(), initiator: source(2) });
      } catch (e) {}
      const p = _fetch(input, init);
      p.then((res) => {
        const type = res.headers.get('content-type') || '';
        emit({ k: 'api', phase: 'response', id, status: res.status, statusText: res.statusText,
               resHeaders: headerList(res.headers), mime: type, redirected: res.redirected, t: _now() });
        if (textual(type) && res.type !== 'opaque') {
          res.clone().text().then((text) => {
            emit({ k: 'api', phase: 'body', id, body: text.length > MAX_BODY ? text.slice(0, MAX_BODY) : text,
                   truncated: text.length > MAX_BODY, size: text.length, t: _now() });
          }, () => {});
        }
      }, (err) => {
        emit({ k: 'api', phase: 'fail', id, error: String(err && err.message || err), t: _now() });
      });
      return p;
    };
  }

  const XHR = W.XMLHttpRequest && W.XMLHttpRequest.prototype;
  if (XHR) {
    const open = XHR.open, send = XHR.send, setHeader = XHR.setRequestHeader;
    XHR.open = function (method, url) {
      this.__peek = { id: nextRequest++, method: String(method || 'GET').toUpperCase(), url: absolute(url), headers: [] };
      return open.apply(this, arguments);
    };
    XHR.setRequestHeader = function (k, v) {
      try { this.__peek && this.__peek.headers.push([k, v]); } catch (e) {}
      return setHeader.apply(this, arguments);
    };
    XHR.send = function (body) {
      const info = this.__peek;
      if (info) {
        emit({ k: 'api', phase: 'start', id: info.id, kind: 'xhr', url: info.url, method: info.method,
               reqHeaders: info.headers, reqBody: bodyPreview(body), t: _now(), initiator: source(2) });
        this.addEventListener('loadend', () => {
          try {
            const raw = this.getAllResponseHeaders() || '';
            const resHeaders = raw.trim().split(/[\r\n]+/).filter(Boolean).map(l => { const i = l.indexOf(':'); return [l.slice(0, i).trim(), l.slice(i + 1).trim()]; });
            const type = this.getResponseHeader('content-type') || '';
            if (this.status === 0) { emit({ k: 'api', phase: 'fail', id: info.id, error: 'Network error', t: _now() }); return; }
            emit({ k: 'api', phase: 'response', id: info.id, status: this.status, statusText: this.statusText, resHeaders, mime: type, t: _now() });
            let text = null;
            if (this.responseType === '' || this.responseType === 'text') text = this.responseText;
            else if (this.responseType === 'json') text = JSON.stringify(this.response);
            if (text != null && textual(type)) emit({ k: 'api', phase: 'body', id: info.id, body: text.slice(0, MAX_BODY), truncated: text.length > MAX_BODY, size: text.length, t: _now() });
          } catch (e) {}
        });
      }
      return send.apply(this, arguments);
    };
  }

  const timing = (e) => ({
    name: e.name, type: e.initiatorType || 'navigation', start: e.startTime, dur: e.duration,
    transfer: e.transferSize || 0, encoded: e.encodedBodySize || 0, decoded: e.decodedBodySize || 0,
    status: e.responseStatus || 0, proto: e.nextHopProtocol || '', cached: e.transferSize === 0 && e.decodedBodySize > 0,
    dns: [e.domainLookupStart, e.domainLookupEnd], connect: [e.connectStart, e.connectEnd],
    tls: e.secureConnectionStart || 0, req: e.requestStart, res: [e.responseStart, e.responseEnd],
    redirect: [e.redirectStart, e.redirectEnd], mime: e.contentType || '',
  });
  try {
    new PerformanceObserver((list) => {
      for (const e of list.getEntries()) emit({ k: 'res', ...timing(e) });
    }).observe({ type: 'resource', buffered: true });
  } catch (e) {}
  const sendNavigation = () => {
    const nav = performance.getEntriesByType('navigation')[0];
    if (nav) emit({ k: 'res', ...timing(nav), type: 'document', dcl: nav.domContentLoadedEventEnd, load: nav.loadEventEnd });
  };
  if (D.readyState === 'complete') _setTimeout(sendNavigation, 0);
  else W.addEventListener('load', () => _setTimeout(sendNavigation, 0), { once: true });

  // ---- Vitals ---------------------------------------------------------------------------------
  const vitals = { lcp: null, cls: 0, inp: null, fcp: null };
  const observe = (type, fn) => { try { new PerformanceObserver(l => l.getEntries().forEach(fn)).observe({ type, buffered: true }); return true; } catch (e) { return false; } };
  const support = {
    lcp: observe('largest-contentful-paint', e => { vitals.lcp = e.startTime; }),
    cls: observe('layout-shift', e => { if (!e.hadRecentInput) vitals.cls += e.value; }),
    inp: observe('event', e => { if (e.interactionId) vitals.inp = Math.max(vitals.inp || 0, e.duration); }),
    fcp: observe('paint', e => { if (e.name === 'first-contentful-paint') vitals.fcp = e.startTime; }),
  };

  // ---- Highlight overlay ------------------------------------------------------------------------
  let overlay = null;
  const overlayRoot = () => {
    if (overlay && overlay.host.isConnected) return overlay;
    const host = D.createElement('peek-inspect');
    host.style.cssText = 'all:initial;position:fixed;inset:0;z-index:2147483647;pointer-events:none;';
    const root = host.attachShadow({ mode: 'closed' });
    root.innerHTML = `<style>
      :host{all:initial}
      .b{position:fixed;box-sizing:border-box;pointer-events:none}
      .m{background:rgba(255,166,92,.26)} .bd{background:rgba(255,216,110,.38)} .p{background:rgba(126,214,150,.32)}
      .c{background:rgba(104,160,255,.36);outline:1px solid rgba(104,160,255,.9);outline-offset:-1px}
      .g{position:fixed;pointer-events:none;border:0 dashed rgba(104,160,255,.55)}
      .gx{height:0;left:0;right:0;border-top-width:1px} .gy{width:0;top:0;bottom:0;border-left-width:1px}
      .tag{position:fixed;display:flex;gap:8px;align-items:center;padding:5px 9px;border-radius:8px;white-space:nowrap;
        font:600 11px/1.2 ui-monospace,SFMono-Regular,Menlo,monospace;color:#f3f3f5;background:rgba(18,18,20,.94);
        box-shadow:0 6px 24px rgba(0,0,0,.28),0 0 0 .5px rgba(255,255,255,.18) inset;max-width:70vw;overflow:hidden;text-overflow:ellipsis;
        -webkit-backdrop-filter:blur(12px)}
      .tag .n{color:#ffb86b}.tag .i{color:#ffd88a}.tag .k{color:#a9c7ff}.tag .d{color:#9a9aa3;font-weight:500}
      .tag .s{width:1px;height:11px;background:rgba(255,255,255,.18)}
    </style><div class="g gx"></div><div class="g gx"></div><div class="g gy"></div><div class="g gy"></div>
    <div class="b m"></div><div class="b bd"></div><div class="b p"></div><div class="b c"></div><div class="tag"></div>`;
    (D.body || D.documentElement).appendChild(host);
    const q = (s) => root.querySelectorAll(s);
    overlay = { host, root, boxes: q('.b'), guides: q('.g'), tag: root.querySelector('.tag') };
    return overlay;
  };
  const place = (el, r) => { el.style.left = r.left + 'px'; el.style.top = r.top + 'px'; el.style.width = Math.max(0, r.width) + 'px'; el.style.height = Math.max(0, r.height) + 'px'; el.style.display = 'block'; };
  const inset = (r, t, ri, b, l) => ({ left: r.left + l, top: r.top + t, width: r.width - l - ri, height: r.height - t - b });
  let highlighted = null, selected = null;
  const highlight = (el) => {
    if (!el || el.nodeType !== 1 || !el.isConnected) { unhighlight(); return; }
    highlighted = el;
    const o = overlayRoot();
    o.host.style.display = 'block';
    const r = el.getBoundingClientRect(), cs = getComputedStyle(el);
    const px = (p) => parseFloat(cs[p]) || 0;
    const m = [px('marginTop'), px('marginRight'), px('marginBottom'), px('marginLeft')];
    const b = [px('borderTopWidth'), px('borderRightWidth'), px('borderBottomWidth'), px('borderLeftWidth')];
    const p = [px('paddingTop'), px('paddingRight'), px('paddingBottom'), px('paddingLeft')];
    const margin = { left: r.left - m[3], top: r.top - m[0], width: r.width + m[1] + m[3], height: r.height + m[0] + m[2] };
    const border = { left: r.left, top: r.top, width: r.width, height: r.height };
    const padding = inset(border, b[0], b[1], b[2], b[3]);
    const content = inset(padding, p[0], p[1], p[2], p[3]);
    place(o.boxes[0], margin); place(o.boxes[1], border); place(o.boxes[2], padding); place(o.boxes[3], content);
    // Masks so each band only colors its own ring.
    o.boxes[0].style.clipPath = ringPath(margin, border);
    o.boxes[1].style.clipPath = ringPath(border, padding);
    o.boxes[2].style.clipPath = ringPath(padding, content);
    o.guides[0].style.top = r.top + 'px'; o.guides[1].style.top = (r.bottom - 1) + 'px';
    o.guides[2].style.left = r.left + 'px'; o.guides[3].style.left = (r.right - 1) + 'px';
    o.guides.forEach(g => g.style.display = 'block');
    const cls = (typeof el.className === 'string' ? el.className : '').trim().split(/\s+/).filter(Boolean).slice(0, 3);
    const esc = (s) => String(s).replace(/[&<>]/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;' }[c]));
    o.tag.innerHTML = `<span><span class="n">${esc(el.localName)}</span>${el.id ? `<span class="i">#${esc(el.id)}</span>` : ''}${cls.map(c => `<span class="k">.${esc(c)}</span>`).join('')}</span>`
      + `<span class="s"></span><span class="d">${round(r.width)} × ${round(r.height)}</span>`
      + (cs.display !== 'block' && cs.display !== 'inline' ? `<span class="s"></span><span class="d">${esc(cs.display)}</span>` : '');
    o.tag.style.display = 'flex';
    const tw = o.tag.offsetWidth, th = o.tag.offsetHeight;
    let top = margin.top - th - 8;
    if (top < 6) top = Math.min(innerHeight - th - 6, margin.top + margin.height + 8);
    if (top < 6) top = 6;
    o.tag.style.top = top + 'px';
    o.tag.style.left = Math.max(6, Math.min(innerWidth - tw - 6, r.left)) + 'px';
  };
  const ringPath = (outer, inner) => {
    const x = (v) => (v - outer.left) + 'px', y = (v) => (v - outer.top) + 'px';
    const il = inner.left, it = inner.top, ir = inner.left + inner.width, ib = inner.top + inner.height;
    return `polygon(evenodd, 0 0, 100% 0, 100% 100%, 0 100%, 0 0, ${x(il)} ${y(it)}, ${x(il)} ${y(ib)}, ${x(ir)} ${y(ib)}, ${x(ir)} ${y(it)}, ${x(il)} ${y(it)})`;
  };
  const round = (v) => Math.round(v * 10) / 10;
  const unhighlight = () => { highlighted = null; if (overlay) overlay.host.style.display = 'none'; };
  W.addEventListener('scroll', () => { if (highlighted) highlight(highlighted); }, { capture: true, passive: true });

  // ---- Picker -------------------------------------------------------------------------------
  let picking = false, priorStyle = null;
  const ownTarget = (e) => { const p = e.composedPath ? e.composedPath()[0] : e.target; return p && p.nodeType === 1 ? p : e.target; };
  const onMove = (e) => { const t = ownTarget(e); if (t && t !== highlighted && t.localName !== 'peek-inspect') highlight(t); };
  const block = (e) => { e.preventDefault(); e.stopImmediatePropagation(); };
  const onClick = (e) => {
    block(e);
    const t = ownTarget(e);
    stopPicking();
    if (t) emit({ k: 'picked', node: nodeId(t) });
  };
  const onKey = (e) => { if (e.key === 'Escape') { block(e); stopPicking(); emit({ k: 'picked', node: 0 }); } };
  const startPicking = () => {
    if (picking) return; picking = true;
    W.addEventListener('mousemove', onMove, true);
    for (const t of ['mousedown', 'mouseup', 'pointerdown', 'pointerup', 'touchstart']) W.addEventListener(t, block, true);
    W.addEventListener('click', onClick, true);
    W.addEventListener('keydown', onKey, true);
    priorStyle = D.documentElement.getAttribute('style');
    D.documentElement.style.setProperty('cursor', 'crosshair', 'important');
  };
  const stopPicking = () => {
    if (!picking) return; picking = false;
    W.removeEventListener('mousemove', onMove, true);
    for (const t of ['mousedown', 'mouseup', 'pointerdown', 'pointerup', 'touchstart']) W.removeEventListener(t, block, true);
    W.removeEventListener('click', onClick, true);
    W.removeEventListener('keydown', onKey, true);
    // Put the page's own style attribute back exactly as it was (or gone, if it had none).
    if (priorStyle === null) D.documentElement.removeAttribute('style');
    else D.documentElement.setAttribute('style', priorStyle);
    unhighlight();
  };

  // ---- DOM tree -------------------------------------------------------------------------------
  const meaningful = (n) => n.nodeType === 1 || n.nodeType === 8 || (n.nodeType === 3 && n.data.trim()) || n.nodeType === 10;
  const kids = (n) => {
    const out = [];
    if (n.shadowRoot) out.push(n.shadowRoot);
    const list = n.localName === 'template' && n.content ? n.content.childNodes : n.childNodes;
    for (const c of list) if (meaningful(c) && c.localName !== 'peek-inspect') out.push(c);
    return out;
  };
  const describe = (n) => {
    const id = nodeId(n);
    switch (n.nodeType) {
      case 1: {
        const attrs = [];
        for (const a of n.attributes) attrs.push([a.name, a.value.length > 400 ? a.value.slice(0, 400) + '…' : a.value]);
        const c = kids(n);
        const d = { id, type: 1, tag: n.localName, attrs, count: c.length };
        if (c.length === 1 && c[0].nodeType === 3 && c[0].data.length <= 80) { d.inline = c[0].data.trim(); d.count = 0; }
        if (/^(script|style)$/.test(n.localName) && c.length === 1 && c[0].nodeType === 3) d.count = 1;
        return d;
      }
      case 3: return { id, type: 3, text: n.data.trim().slice(0, 2000) };
      case 8: return { id, type: 8, text: n.data.trim().slice(0, 300) };
      case 10: return { id, type: 10, text: '<!DOCTYPE ' + n.name + '>' };
      case 11: return { id, type: 11, tag: '#shadow-root', mode: n.mode, count: kids(n).length };
      default: return { id, type: n.nodeType, text: n.nodeName };
    }
  };

  let mutationTimer = 0, changed = new Set(), mo = null;
  const watchDOM = (on) => {
    if (on && !mo) {
      mo = new MutationObserver((records) => {
        for (const r of records) {
          if (r.target.nodeType === 1 && r.target.localName === 'peek-inspect') continue;
          const t = r.type === 'characterData' ? r.target.parentNode : r.target;
          if (t && nodeIds.has(t)) changed.add(nodeIds.get(t));
        }
        if (changed.size && !mutationTimer) mutationTimer = _setTimeout(() => {
          mutationTimer = 0;
          const ids = [...changed]; changed = new Set();
          emit({ k: 'dom', nodes: ids.map(id => { const n = nodeFor(id); return n ? { ...describe(n), children: kids(n).map(describe) } : { id, gone: true }; }) });
        }, 200);
      });
      mo.observe(D, { childList: true, subtree: true, attributes: true, characterData: true });
    } else if (!on && mo) { mo.disconnect(); mo = null; }
  };

  const STYLE_GROUPS = {
    Layout: ['display', 'position', 'top', 'right', 'bottom', 'left', 'z-index', 'width', 'height', 'min-width', 'max-width', 'min-height', 'max-height', 'box-sizing', 'overflow', 'float'],
    Flex: ['flex-direction', 'flex-wrap', 'justify-content', 'align-items', 'align-content', 'gap', 'flex', 'flex-grow', 'flex-shrink', 'flex-basis', 'align-self', 'order'],
    Grid: ['grid-template-columns', 'grid-template-rows', 'grid-auto-flow', 'grid-column', 'grid-row', 'gap', 'justify-items', 'place-items'],
    Type: ['font-family', 'font-size', 'font-weight', 'line-height', 'letter-spacing', 'color', 'text-align', 'text-transform', 'text-decoration', 'white-space'],
    Surface: ['background-color', 'background-image', 'border', 'border-radius', 'box-shadow', 'opacity', 'filter', 'backdrop-filter', 'outline'],
    Motion: ['transform', 'transition', 'animation', 'will-change', 'cursor', 'pointer-events'],
  };
  const DEFAULTS = new Set(['none', 'auto', 'normal', '0px', 'static', 'visible', 'rgba(0, 0, 0, 0)', 'initial', 'start', 'stretch', 'row', 'nowrap', '0px none rgb(0, 0, 0)', '1', '0', 'all', 'content-box']);

  // ---- API used by the panel ----------------------------------------------------------------------
  const api = {
    version: 1,
    attach() {
      attached = true;
      const backlog = ring; ring = [];
      backlog.forEach(emit);
      return { url: location.href, title: D.title, ready: D.readyState, support };
    },
    detach() { attached = false; stopPicking(); unhighlight(); watchDOM(false); perfOn = false; queue = []; },
    props(id) {
      const o = objects.get(id);
      if (o === undefined) return null;
      const out = [];
      if (typeof Node !== 'undefined' && o instanceof Node && o.nodeType === 1) {
        // Elements: the handy fields first.
        for (const k of ['tagName', 'id', 'className', 'textContent', 'children', 'parentElement', 'style', 'dataset']) {
          try { out.push({ k, v: preview(o[k], 0) }); } catch (e) {}
        }
      }
      let names = [];
      try { names = _getOwn(o); } catch (e) {}
      const isArr = Array.isArray(o) || ArrayBuffer.isView(o);
      for (const k of names.slice(0, isArr ? 1001 : 400)) {
        let d; try { d = _getDesc(o, k); } catch (e) {}
        if (!d) continue;
        if (d.get && !('value' in d)) { out.push({ k, v: { t: 'getter', id: keep({ o, k }) }, e: !!d.enumerable }); continue; }
        out.push({ k, v: preview(d.value, 0), e: !!d.enumerable });
      }
      if (o instanceof Map) { let i = 0; for (const [k, v] of o) { if (i >= 500) break; out.push({ k: '[[Entry ' + i++ + ']]', v: preview(k, 0), v2: preview(v, 0) }); } }
      if (o instanceof Set) { let i = 0; for (const v of o) { if (i >= 500) break; out.push({ k: '[[' + i++ + ']]', v: preview(v, 0) }); } }
      try { const p = _getProto(o); if (p && p !== Object.prototype) out.push({ k: '[[Prototype]]', v: preview(p, 0), e: false }); } catch (e) {}
      return out;
    },
    getter(id) {
      const ref = objects.get(id);
      if (!ref) return null;
      try { return preview(ref.o[ref.k], 1); } catch (e) { return preview(e, 0); }
    },
    nodeObject(id) { const n = nodeFor(id); return n ? preview(n, 0) : null; },
    keepNode(id) { const n = nodeFor(id); if (n) selected = n; return !!n; },
    selected() { return selected && selected.isConnected ? selected : undefined; },
    copyValue(v) { emit({ k: 'copy', text: typeof v === 'string' ? v : (() => { try { return JSON.stringify(v, null, 2); } catch (e) { return String(v); } })() }); },
    result(v) { return preview(v, 2); },
    error(e) { return { thrown: true, v: preview(e, 1) }; },
    complete(prefix) {
      // Property names for the console's completions: `foo.ba` → keys of foo starting with "ba".
      const m = String(prefix).match(/([\w$.\[\]'"]*?)\.?([\w$]*)$/);
      let base = W, partial = prefix;
      if (m && prefix.includes('.')) {
        const path = prefix.slice(0, prefix.lastIndexOf('.'));
        partial = prefix.slice(prefix.lastIndexOf('.') + 1);
        if (!/^[\w$.]+$/.test(path)) return [];
        try { base = path.split('.').reduce((o, k) => o == null ? o : o[k], W); } catch (e) { return []; }
      }
      if (base == null) return [];
      // The page's own names (enumerable, like `store` or `app`) before built-ins (like `stop`).
      const rank = new Map();
      for (let o = Object(base), depth = 0; o && depth < 4; o = _getProto(o), depth++) {
        let names = [];
        try { names = _getOwn(o); } catch (e) {}
        for (const k of names) {
          if (rank.has(k) || !k.startsWith(partial) || !/^[A-Za-z_$][\w$]*$/.test(k)) continue;
          let own = false;
          try { const d = _getDesc(o, k); own = depth === 0 && d && d.enumerable; } catch (e) {}
          rank.set(k, own ? 0 : depth + 1);
        }
        if (rank.size > 400) break;
      }
      return [...rank.keys()].sort((a, b) => rank.get(a) - rank.get(b) || a.length - b.length || a.localeCompare(b)).slice(0, 40);
    },

    // Elements
    root() {
      const out = [];
      for (const c of D.childNodes) if (meaningful(c)) out.push(describe(c));
      return { doc: nodeId(D), children: out };
    },
    children(id) { const n = nodeFor(id); return n ? kids(n).map(describe) : null; },
    path(id) {
      const ids = []; let n = nodeFor(id);
      while (n && n !== D) {
        ids.unshift(nodeId(n));
        n = n.parentNode || (n.host ? n.host.shadowRoot : null) || n.host || null;
        if (n && n.nodeType === 11 && n.host) { ids.unshift(nodeId(n)); n = n.host; }
      }
      return ids;
    },
    highlight(id) { highlight(nodeFor(id)); return true; },
    unhighlight() { unhighlight(); return true; },
    pick(on) { on ? startPicking() : stopPicking(); return true; },
    watch(on) { watchDOM(on); return true; },
    at(x, y) { const n = D.elementFromPoint(x, y); return n ? nodeId(n) : 0; },
    scrollTo(id) { const n = nodeFor(id); if (n && n.scrollIntoView) n.scrollIntoView({ block: 'center', behavior: 'smooth' }); return true; },
    inspect(id) {
      const el = nodeFor(id);
      if (!el || el.nodeType !== 1) return null;
      selected = el;
      const cs = getComputedStyle(el), r = el.getBoundingClientRect();
      const px = (p) => cs.getPropertyValue(p);
      const box = {
        x: r.left, y: r.top, w: r.width, h: r.height,
        margin: ['top', 'right', 'bottom', 'left'].map(s => px('margin-' + s)),
        border: ['top', 'right', 'bottom', 'left'].map(s => px('border-' + s + '-width')),
        padding: ['top', 'right', 'bottom', 'left'].map(s => px('padding-' + s)),
        position: cs.position,
      };
      const pad = box.padding.map(parseFloat), brd = box.border.map(parseFloat);
      box.cw = Math.max(0, r.width - pad[1] - pad[3] - brd[1] - brd[3]);
      box.ch = Math.max(0, r.height - pad[0] - pad[2] - brd[0] - brd[2]);
      const groups = [];
      const display = cs.display;
      for (const [name, propsList] of Object.entries(STYLE_GROUPS)) {
        if (name === 'Flex' && !/flex/.test(display) && !/flex/.test(getComputedStyle(el.parentElement || el).display)) continue;
        if (name === 'Grid' && !/grid/.test(display)) continue;
        const rows = [];
        for (const p of propsList) {
          const v = px(p);
          if (!v) continue;
          const important = name === 'Layout' && ['display', 'position', 'width', 'height'].includes(p) || name === 'Type' && ['font-size', 'color', 'font-family'].includes(p);
          if (!important && DEFAULTS.has(v)) continue;
          rows.push([p, v]);
        }
        if (rows.length) groups.push([name, rows]);
      }
      const all = [];
      for (let i = 0; i < cs.length; i++) { const p = cs[i]; if (!p.startsWith('-webkit-')) all.push([p, cs.getPropertyValue(p)]); }
      all.sort((a, b) => a[0].localeCompare(b[0]));
      const vars = [];
      try {
        for (const sheet of D.styleSheets) {
          let rules; try { rules = sheet.cssRules; } catch (e) { continue; }
          for (const rule of rules) {
            if (!rule.style || !rule.selectorText) continue;
            let matches = false; try { matches = el.matches(rule.selectorText); } catch (e) {}
            if (!matches) continue;
            for (let i = 0; i < rule.style.length; i++) {
              const p = rule.style[i];
              if (p.startsWith('--') && !vars.some(v => v[0] === p)) vars.push([p, cs.getPropertyValue(p).trim()]);
            }
          }
          if (vars.length > 80) break;
        }
      } catch (e) {}
      const rules = [];
      try {
        outer: for (const sheet of D.styleSheets) {
          let list; try { list = sheet.cssRules; } catch (e) { continue; }
          const href = sheet.href ? sheet.href.split('/').pop().split('?')[0] : 'inline';
          const walk = (list, media) => {
            for (const rule of list) {
              if (rules.length >= 30) return;
              if (rule.cssRules && !rule.selectorText) { walk(rule.cssRules, rule.conditionText || rule.media && rule.media.mediaText || media); continue; }
              if (!rule.selectorText || !rule.style) continue;
              let ok = false; try { ok = el.matches(rule.selectorText); } catch (e) {}
              if (!ok) continue;
              const decls = declarations(rule.style.cssText);
              if (decls.length) rules.unshift({ sel: rule.selectorText, decls, src: href, media });
            }
          };
          walk(list, '');
          if (rules.length >= 30) break outer;
        }
      } catch (e) {}
      const text = (el.innerText || '').trim();
      return {
        tag: el.localName, id: el.id, cls: [...el.classList], box, groups, all, vars, rules,
        inline: el.getAttribute('style') || '',
        a11y: { role: el.getAttribute('role') || implicitRole(el), name: el.getAttribute('aria-label') || el.getAttribute('alt') || el.getAttribute('title') || text.slice(0, 80),
                focusable: el.tabIndex >= 0, hidden: el.getAttribute('aria-hidden') === 'true' },
        font: { family: cs.fontFamily.split(',')[0].replace(/["']/g, ''), size: cs.fontSize, weight: cs.fontWeight, lh: cs.lineHeight, color: cs.color, bg: effectiveBackground(el) },
      };
    },
    setInline(id, text) { const el = nodeFor(id); if (!el) return false; if (text.trim()) el.setAttribute('style', text); else el.removeAttribute('style'); if (highlighted === el) highlight(el); return true; },
    setAttr(id, name, value) { const el = nodeFor(id); if (!el) return false; try { if (value === null) el.removeAttribute(name); else el.setAttribute(name, value); } catch (e) { return false; } return true; },
    renameAttr(id, oldName, newName, value) { const el = nodeFor(id); if (!el) return false; try { el.removeAttribute(oldName); if (newName) el.setAttribute(newName, value); } catch (e) { return false; } return true; },
    setText(id, value) { const n = nodeFor(id); if (!n) return false; if (n.nodeType === 3) n.data = value; else n.textContent = value; return true; },
    remove(id) { const n = nodeFor(id); if (!n || !n.parentNode) return false; n.parentNode.removeChild(n); unhighlight(); return true; },
    outerHTML(id) { const n = nodeFor(id); return n ? (n.outerHTML || n.textContent || '') : ''; },
    selector(id) {
      let el = nodeFor(id); const parts = [];
      while (el && el.nodeType === 1 && parts.length < 8) {
        if (el.id) { parts.unshift('#' + CSS.escape(el.id)); break; }
        let s = el.localName;
        const parent = el.parentElement;
        if (parent) { const same = [...parent.children].filter(c => c.localName === el.localName); if (same.length > 1) s += ':nth-of-type(' + (same.indexOf(el) + 1) + ')'; }
        parts.unshift(s); el = parent;
      }
      return parts.join(' > ');
    },
    toggleClass(id, cls, on) { const el = nodeFor(id); if (!el) return false; el.classList.toggle(cls, on); return true; },
    setForced(id, state) {
      // :hover and friends can't be forced from script; approximate with a data attribute for selectors that opt in.
      return false;
    },

    // Performance
    perf(on) {
      if (on && !perfOn) { perfOn = true; frames = 0; last = _now(); worst = 0; prevFrame = last; _raf(tick); }
      if (!on) perfOn = false;
      return true;
    },
    vitals() {
      const nav = performance.getEntriesByType('navigation')[0];
      const res = performance.getEntriesByType('resource');
      let bytes = 0; for (const r of res) bytes += r.transferSize || 0;
      if (nav) bytes += nav.transferSize || 0;
      return {
        ttfb: nav ? nav.responseStart : null, fcp: vitals.fcp, lcp: vitals.lcp, cls: support.cls ? vitals.cls : null,
        inp: vitals.inp, dcl: nav ? nav.domContentLoadedEventEnd : null, load: nav && nav.loadEventEnd ? nav.loadEventEnd : null,
        requests: res.length + (nav ? 1 : 0), bytes, nodes: D.getElementsByTagName('*').length,
        scripts: D.scripts.length, sheets: D.styleSheets.length, images: D.images.length,
        viewport: [innerWidth, innerHeight], dpr: devicePixelRatio, support,
      };
    },

    // Storage
    storage(kind) {
      const s = kind === 'session' ? W.sessionStorage : W.localStorage;
      const out = [];
      try { for (let i = 0; i < s.length; i++) { const k = s.key(i); out.push([k, s.getItem(k)]); } } catch (e) { return { error: String(e.message || e) }; }
      out.sort((a, b) => a[0].localeCompare(b[0]));
      return { items: out };
    },
    setStorage(kind, k, v) { const s = kind === 'session' ? W.sessionStorage : W.localStorage; try { s.setItem(k, v); return true; } catch (e) { return false; } },
    removeStorage(kind, k) { const s = kind === 'session' ? W.sessionStorage : W.localStorage; try { k === null ? s.clear() : s.removeItem(k); return true; } catch (e) { return false; } },
  };

  // "a: b; c: url(x;y) !important" → [[a, b, ''], [c, url(x;y), 'important']], keeping shorthands as written.
  const declarations = (text) => {
    const out = []; let depth = 0, quote = '', start = 0;
    const push = (part) => {
      const i = part.indexOf(':'); if (i < 0) return;
      let v = part.slice(i + 1).trim(), imp = '';
      if (/!important$/i.test(v)) { v = v.replace(/\s*!important$/i, ''); imp = 'important'; }
      out.push([part.slice(0, i).trim(), v, imp]);
    };
    for (let i = 0; i < text.length; i++) {
      const c = text[i];
      if (quote) { if (c === quote && text[i - 1] !== '\\') quote = ''; continue; }
      if (c === '"' || c === "'") quote = c;
      else if (c === '(') depth++;
      else if (c === ')') depth--;
      else if (c === ';' && depth === 0) { push(text.slice(start, i)); start = i + 1; }
    }
    push(text.slice(start));
    return out;
  };
  const implicitRole = (el) => ({ a: el.hasAttribute('href') ? 'link' : '', button: 'button', nav: 'navigation', main: 'main', header: 'banner', footer: 'contentinfo',
    h1: 'heading', h2: 'heading', h3: 'heading', h4: 'heading', h5: 'heading', h6: 'heading', img: 'img', input: el.type === 'checkbox' ? 'checkbox' : el.type === 'radio' ? 'radio' : 'textbox',
    textarea: 'textbox', select: 'combobox', ul: 'list', ol: 'list', li: 'listitem', table: 'table', form: 'form', dialog: 'dialog', section: 'region', aside: 'complementary' }[el.localName] || 'generic');
  const effectiveBackground = (el) => {
    for (let n = el; n && n.nodeType === 1; n = n.parentElement) {
      const c = getComputedStyle(n).backgroundColor;
      if (c && c !== 'rgba(0, 0, 0, 0)' && c !== 'transparent') return c;
    }
    return 'rgb(255, 255, 255)';
  };

  let perfOn = false, frames = 0, last = 0, worst = 0, prevFrame = 0;
  const tick = (t) => {
    if (!perfOn) return;
    frames++;
    worst = Math.max(worst, t - prevFrame); prevFrame = t;
    if (t - last >= 500) {
      emit({ k: 'perf', fps: Math.round(frames * 1000 / (t - last)), worst: Math.round(worst), nodes: D.getElementsByTagName('*').length,
             cls: support.cls ? vitals.cls : null, lcp: vitals.lcp, inp: vitals.inp, t: Date.now() });
      frames = 0; last = t; worst = 0;
    }
    _raf(tick);
  };

  Object.defineProperty(W, '__peekInspect', { value: api, enumerable: false, configurable: false, writable: false });
  emit({ k: 'boot', url: location.href, title: D.title, t: Date.now() });
})();
"""#
}
