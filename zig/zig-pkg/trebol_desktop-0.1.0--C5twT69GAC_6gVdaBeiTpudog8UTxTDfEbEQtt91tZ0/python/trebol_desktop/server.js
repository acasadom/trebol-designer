// The page's network, sent to a remote server: fetch, XMLHttpRequest and
// WebSocket aimed at the app's own origin go to the server whose address
// window.__trebol_server holds (set before this runs). A GET or HEAD whose
// file exists in the app is that file; every other request goes to the
// server, which must allow the app's origin (CORS). Other origins are left
// alone. Pictures, videos and backdrops take the server's address directly.
(() => {
  if (window.__trebol_remote) return;
  window.__trebol_remote = true;
  const base = new URL(window.__trebol_server);
  const prefix = base.pathname.replace(/\/+$/, '');
  const origFetch = window.fetch.bind(window);
  const known = new Map();

  const own = url => url.origin === location.origin;
  const remote = (url, ws) => {
    const out = new URL(prefix + url.pathname + url.search + url.hash, base);
    if (ws) out.protocol = base.protocol === 'https:' ? 'wss:' : 'ws:';
    return out;
  };
  // whether the app has a file at this address (asked once per address)
  const isFile = url => {
    const key = url.pathname + url.search;
    if (!known.has(key)) {
      known.set(key, origFetch(url.href, { method: 'HEAD' }).then(r => r.status !== 404, () => false));
    }
    return known.get(key);
  };
  const fileFirst = method => method === 'GET' || method === 'HEAD';

  window.fetch = async (input, init) => {
    const req = input instanceof Request;
    const url = new URL(req ? input.url : String(input), location.href);
    const method = String((init && init.method) || (req && input.method) || 'GET').toUpperCase();
    if (!own(url) || (fileFirst(method) && await isFile(url))) return origFetch(input, init);
    const target = remote(url).href;
    return origFetch(req ? new Request(target, input) : target, init);
  };

  window.__trebol_asset = url => {
    let abs;
    try { abs = new URL(url, location.href); } catch { return url; }
    if (!own(abs)) return url;
    return isFile(abs).then(file => (file ? url : remote(abs).href));
  };

  // A GET of the app's own origin goes to the server unless its file is
  // already known to exist: open cannot wait for the answer.
  const open = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, url, ...rest) {
    const abs = new URL(String(url), location.href);
    const verb = String(method).toUpperCase();
    if (own(abs) && !(fileFirst(verb) && known.get(abs.pathname + abs.search))) url = remote(abs).href;
    return open.call(this, method, url, ...rest);
  };

  const RealWS = window.WebSocket;
  function RemoteWS(url, protocols) {
    const abs = new URL(String(url), location.href);
    // a socket's address is ws://<the app's host>/...: its origin is not the page's
    const target = abs.host === location.host ? remote(abs, true).href : url;
    return protocols === undefined ? new RealWS(target) : new RealWS(target, protocols);
  }
  RemoteWS.prototype = RealWS.prototype;
  for (const k of ['CONNECTING', 'OPEN', 'CLOSING', 'CLOSED']) RemoteWS[k] = RealWS[k];
  window.WebSocket = RemoteWS;
})();
