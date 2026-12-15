// The page's network, answered by the Python program (an ASGI app) with no
// socket: fetch, XMLHttpRequest and WebSocket aimed at the app's own origin
// go through the host bridge to `App(..., asgi=app)`. Files of the app still
// come from the app itself (a GET whose file exists is that file); every
// other request, and every non-GET, goes to the ASGI app. Other origins are
// left to the browser.
(() => {
  if (window.__trebol_shim) return;
  window.__trebol_shim = true;
  const host = (name, args) => window.__trebol_host(name, args);
  const origFetch = window.fetch.bind(window);
  const streams = new Map();
  let ids = 0, listening = false;

  const toB64 = bytes => {
    let s = '';
    for (let i = 0; i < bytes.length; i += 0x8000) s += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
    return btoa(s);
  };
  const fromB64 = text => {
    const s = atob(text), out = new Uint8Array(s.length);
    for (let i = 0; i < s.length; i++) out[i] = s.charCodeAt(i);
    return out;
  };
  window.__trebol_b64 = { encode: toB64, decode: fromB64 };

  const listen = () => {
    if (listening) return;
    listening = true;
    window.__trebol_on('__asgi', e => {
      const s = streams.get(e.id);
      if (!s) return;
      if (e.data) s.controller.enqueue(fromB64(e.data));
      if (e.end) {
        streams.delete(e.id);
        if (e.error) s.controller.error(new TypeError('network error')); else s.controller.close();
      }
    });
  };

  const aborted = () => new DOMException('The operation was aborted.', 'AbortError');
  const noBody = status => status === 204 || status === 205 || status === 304 || (status >= 100 && status < 200);

  // One request to the ASGI app. Gives a Response whose body is read as the app sends it.
  async function viaAsgi(req, bytes) {
    listen();
    if (req.signal.aborted) throw aborted();
    const id = ++ids, url = new URL(req.url);
    let controller;
    const body = new ReadableStream({
      start: c => { controller = c; },
      cancel: () => { streams.delete(id); host('__asgi-cancel', [id]).catch(() => {}); },
    });
    streams.set(id, { controller });
    const headers = [['host', location.host]];
    req.headers.forEach((v, k) => headers.push([k, v]));
    const onAbort = () => {
      if (!streams.delete(id)) return;
      host('__asgi-cancel', [id]).catch(() => {});
      try { controller.error(aborted()); } catch {}
    };
    req.signal.addEventListener('abort', onAbort, { once: true });
    let head;
    try {
      head = await host('__asgi', [{
        id, method: req.method, path: url.pathname, query: url.search.slice(1), headers,
        body: bytes && bytes.length ? toB64(bytes) : '',
      }]);
    } catch (e) {
      streams.delete(id);
      throw new TypeError('network error: ' + (e && e.message || e));
    }
    if (req.signal.aborted) throw aborted();
    const res = new Response(noBody(head.status) || req.method === 'HEAD' ? null : body, {
      status: head.status, headers: new Headers(head.headers),
    });
    Object.defineProperty(res, 'url', { value: req.url });
    return res;
  }

  window.fetch = async function (input, init) {
    const req = new Request(input, init);
    if (new URL(req.url).origin !== location.origin) return origFetch(req);
    const get = req.method === 'GET' || req.method === 'HEAD';
    if (get) {
      const file = await origFetch(req.clone());
      if (file.status !== 404) return file;
    }
    const bytes = get ? null : new Uint8Array(await req.clone().arrayBuffer());
    const res = await viaAsgi(req, bytes);
    const where = res.headers.get('location');
    if (req.redirect === 'follow' && where && [301, 302, 303, 307, 308].includes(res.status)) {
      const next = new URL(where, req.url).href;
      const plain = res.status === 303 || ((res.status === 301 || res.status === 302) && !get);
      return window.fetch(plain
        ? new Request(next, { method: 'GET', headers: req.headers, signal: req.signal })
        : new Request(next, req));
    }
    return res;
  };

  // ---- Pictures, videos, backdrops ---------------------------------------
  // The browser loads these by itself, so the requests never reach fetch. Trebol
  // gives each address to this function first: a file of the app is used as it
  // is; anything else is fetched through the app and shown from a blob: URL
  // (kept until the window closes). Whole body first: no Range requests.
  const inflight = new Map();
  window.__trebol_asset = url => {
    let abs;
    try { abs = new URL(url, location.href); } catch { return url; }
    if (abs.origin !== location.origin) return url;
    if (!inflight.has(abs.href)) {
      const job = (async () => {
        const file = await origFetch(abs.href, { method: 'HEAD' }).catch(() => null);
        if (file && file.status !== 404) return url;
        const res = await window.fetch(abs.href);
        if (!res.ok) return url;
        return URL.createObjectURL(await res.blob());
      })();
      inflight.set(abs.href, job);
      job.then(() => inflight.delete(abs.href), () => inflight.delete(abs.href));
    }
    return inflight.get(abs.href);
  };

  // ---- XMLHttpRequest ---------------------------------------------------
  // Same-origin requests run through the patched fetch above; a request to
  // another origin is a real XMLHttpRequest. Upload progress is reported once,
  // when the body has been handed to the app (there is no socket to measure).
  const RealXHR = window.XMLHttpRequest;
  const EVENTS = ['readystatechange', 'loadstart', 'progress', 'load', 'error', 'abort', 'timeout', 'loadend'];
  const PASS = ['withCredentials', 'timeout', 'responseType'];

  class ShimXHR {
    constructor() {
      this._real = null;
      this._listeners = {};
      this._headers = [];
      this._reply = null;
      this._ctl = null;
      this.readyState = 0;
      this.status = 0;
      this.statusText = '';
      this.response = null;
      this.responseURL = '';
      this.withCredentials = false;
      this.timeout = 0;
      this.responseType = '';
      this.upload = new EventTarget();
      for (const n of EVENTS) { this['on' + n] = null; this.upload['on' + n] = null; }
    }
    get responseText() {
      if (this._real) return this._real.responseText;
      if (this.responseType !== '' && this.responseType !== 'text') {
        throw new DOMException('responseText is only available for text responses.', 'InvalidStateError');
      }
      return this.response === null ? '' : this.response;
    }
    get responseXML() { return this._real ? this._real.responseXML : null; }
    addEventListener(type, fn) { (this._listeners[type] ||= new Set()).add(fn); }
    removeEventListener(type, fn) { this._listeners[type]?.delete(fn); }
    _fire(type, init, target) {
      const on = target || this;
      const e = new ProgressEvent(type, init);
      try { on['on' + type]?.call(this, e); } catch (x) { setTimeout(() => { throw x; }); }
      if (on === this) for (const fn of this._listeners[type] || []) {
        try { fn.call(this, e); } catch (x) { setTimeout(() => { throw x; }); }
      }
      else on.dispatchEvent(e);
    }
    _state(n) { this.readyState = n; this._fire('readystatechange'); }
    open(method, url, async = true, user, pass) {
      const abs = new URL(url, location.href);
      if (abs.origin !== location.origin) {
        this._real = new RealXHR();
        for (const n of EVENTS) {
          this._real['on' + n] = e => this._relay(n, e);
          this._real.upload['on' + n] = e => this._fire(n, e, this.upload);
        }
        this._real.open(method, url, async, user, pass);
        return;
      }
      this._method = method.toUpperCase();
      this._url = abs.href;
      this._headers = [];
      this._state(1);
    }
    _relay(type, e) {
      const r = this._real;
      this.readyState = r.readyState;
      this.status = r.status;
      this.statusText = r.statusText;
      this.responseURL = r.responseURL;
      try { this.response = r.response; } catch { this.response = null; }
      this._fire(type, e);
    }
    setRequestHeader(k, v) {
      if (this._real) return this._real.setRequestHeader(k, v);
      this._headers.push([k, v]);
    }
    getAllResponseHeaders() {
      if (this._real) return this._real.getAllResponseHeaders();
      return this._reply ? this._reply.headers.map(([k, v]) => k + ': ' + v + '\r\n').join('') : '';
    }
    getResponseHeader(k) {
      if (this._real) return this._real.getResponseHeader(k);
      if (!this._reply) return null;
      const got = this._reply.headers.filter(([n]) => n.toLowerCase() === k.toLowerCase()).map(([, v]) => v);
      return got.length ? got.join(', ') : null;
    }
    overrideMimeType(t) { if (this._real) this._real.overrideMimeType(t); }
    abort() {
      if (this._real) return this._real.abort();
      if (this._ctl) this._ctl.abort();
    }
    send(body = null) {
      if (this._real) {
        for (const k of PASS) this._real[k] = this[k];
        this._real.send(body);
        return;
      }
      this._ctl = new AbortController();
      this._run(body, this._ctl.signal);
    }
    async _run(body, signal) {
      const total = body === null ? 0 : new Blob([body]).size;
      let timer = null, timedOut = false;
      if (this.timeout > 0) timer = setTimeout(() => { timedOut = true; this._ctl.abort(); }, this.timeout);
      const end = type => {
        clearTimeout(timer);
        this._state(4);
        this._fire(type);
        this._fire('loadend');
      };
      this._fire('loadstart');
      try {
        const init = { method: this._method, headers: this._headers, signal, credentials: this.withCredentials ? 'include' : 'same-origin' };
        if (body !== null && this._method !== 'GET' && this._method !== 'HEAD') init.body = body;
        const res = await window.fetch(this._url, init);
        this.status = res.status;
        this.statusText = res.statusText || '';
        this.responseURL = res.url;
        this._reply = { headers: [...res.headers] };
        if (total) {
          this._fire('loadstart', { loaded: 0, total, lengthComputable: true }, this.upload);
          this._fire('progress', { loaded: total, total, lengthComputable: true }, this.upload);
          this._fire('load', { loaded: total, total, lengthComputable: true }, this.upload);
          this._fire('loadend', { loaded: total, total, lengthComputable: true }, this.upload);
        }
        this._state(2);
        const len = Number(res.headers.get('content-length')) || 0;
        const chunks = [];
        let loaded = 0;
        if (res.body) {
          const reader = res.body.getReader();
          for (;;) {
            const { done, value } = await reader.read();
            if (done) break;
            chunks.push(value);
            loaded += value.length;
            if (this.readyState < 3) this._state(3);
            this._fire('progress', { loaded, total: len, lengthComputable: len > 0 });
          }
        }
        const all = new Uint8Array(loaded);
        let at = 0;
        for (const c of chunks) { all.set(c, at); at += c.length; }
        const type = res.headers.get('content-type') || '';
        switch (this.responseType) {
          case 'arraybuffer': this.response = all.buffer; break;
          case 'blob': this.response = new Blob([all], { type }); break;
          case 'json': try { this.response = JSON.parse(new TextDecoder().decode(all)); } catch { this.response = null; } break;
          default: this.response = new TextDecoder().decode(all);
        }
        end('load');
      } catch (e) {
        if (timedOut) end('timeout');
        else if (signal.aborted) end('abort');
        else end('error');
      }
    }
  }
  for (const [i, n] of ['UNSENT', 'OPENED', 'HEADERS_RECEIVED', 'LOADING', 'DONE'].entries()) {
    ShimXHR[n] = i;
    ShimXHR.prototype[n] = i;
  }
  window.XMLHttpRequest = ShimXHR;

  // ---- WebSocket --------------------------------------------------------
  // A socket to the app's own origin is a websocket scope of the ASGI app.
  const RealWebSocket = window.WebSocket;
  const sockets = new Map();
  let socketIds = 0, hearing = false;

  const hear = () => {
    if (hearing) return;
    hearing = true;
    window.__trebol_on('__ws', e => {
      const s = sockets.get(e.id);
      if (s) s._heard(e);
    });
  };

  class ShimWebSocket extends EventTarget {
    constructor(url, protocols) {
      super();
      const abs = new URL(url, location.href);
      // the page's own origin may be a custom scheme (trebol://app/): the host decides
      const same = ['ws:', 'wss:', location.protocol].includes(abs.protocol) && abs.host === location.host;
      if (!same) return new RealWebSocket(url, protocols);
      this._id = ++socketIds;
      this.url = abs.href;
      this.readyState = 0;
      this.bufferedAmount = 0;
      this.extensions = '';
      this.protocol = '';
      this.binaryType = 'blob';
      this.onopen = this.onmessage = this.onerror = this.onclose = null;
      this._early = [];
      this._opened = false;
      hear();
      sockets.set(this._id, this);
      const wanted = protocols === undefined ? [] : Array.isArray(protocols) ? protocols : [protocols];
      host('__ws-open', [{ id: this._id, path: abs.pathname, query: abs.search.slice(1), protocols: wanted, headers: [['host', location.host]] }])
        .then(r => {
          if (this.readyState !== 0) return;
          if (!r.accepted) return this._finish(r.code || 1006, false);
          this.readyState = 1;
          this.protocol = r.protocol || '';
          this._emit(new Event('open'));
          this._opened = true;
          for (const e of this._early.splice(0)) this._heard(e);
        }, () => this._finish(1006, false));
    }
    _emit(e) {
      const fn = this['on' + e.type];
      try { if (fn) fn.call(this, e); } catch (x) { setTimeout(() => { throw x; }); }
      this.dispatchEvent(e);
    }
    _heard(e) {
      if (!this._opened && e.type !== 'close') { this._early.push(e); return; }
      if (e.type === 'message') {
        let data;
        if (e.data === undefined || e.data === null) data = '';
        else if (e.binary) {
          const bytes = fromB64(e.data);
          data = this.binaryType === 'arraybuffer' ? bytes.buffer : new Blob([bytes]);
        } else data = e.data;
        if (this.readyState === 1) this._emit(new MessageEvent('message', { data, origin: location.origin }));
      } else if (e.type === 'close') {
        this._finish(e.code || 1005, true, e.reason || '');
      }
    }
    _finish(code, clean, reason = '') {
      if (this.readyState === 3) return;
      const failed = !this._opened && this.readyState !== 2;
      this.readyState = 3;
      sockets.delete(this._id);
      if (failed) this._emit(new Event('error'));
      this._emit(new CloseEvent('close', { code, reason, wasClean: clean && !failed }));
    }
    send(data) {
      if (this.readyState === 0) throw new DOMException('Still in CONNECTING state.', 'InvalidStateError');
      if (this.readyState !== 1) return;
      if (typeof data === 'string') {
        this._out(() => host('__ws-send', [this._id, data, false]));
      } else if (data instanceof Blob) {
        this._out(async () => host('__ws-send', [this._id, toB64(new Uint8Array(await data.arrayBuffer())), true]));
      } else {
        const bytes = ArrayBuffer.isView(data) ? new Uint8Array(data.buffer, data.byteOffset, data.byteLength) : new Uint8Array(data);
        const b64 = toB64(bytes);
        this._out(() => host('__ws-send', [this._id, b64, true]));
      }
    }
    // The host runs every call in a thread of its own, so two calls in flight
    // may arrive in either order: each message leaves once the one before it
    // has arrived, and the close after the last of them.
    _out(job) {
      this._sent = (this._sent || Promise.resolve()).then(job).catch(() => {});
    }
    close(code, reason) {
      if (code !== undefined && code !== 1000 && !(code >= 3000 && code <= 4999)) {
        throw new DOMException('The close code must be either 1000, or between 3000 and 4999.', 'InvalidAccessError');
      }
      if (this.readyState >= 2) return;
      const was = this.readyState;
      this.readyState = 2;
      this._out(() => host('__ws-close', [this._id, code === undefined ? 1000 : code, reason || '']));
      if (was === 0) setTimeout(() => this._finish(1006, false));
      else setTimeout(() => this._finish(code === undefined ? 1005 : code, true, reason || ''), 0);
    }
  }
  for (const [i, n] of ['CONNECTING', 'OPEN', 'CLOSING', 'CLOSED'].entries()) {
    ShimWebSocket[n] = i;
    ShimWebSocket.prototype[n] = i;
  }
  window.WebSocket = ShimWebSocket;
})();
