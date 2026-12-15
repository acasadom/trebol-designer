// The bridge between a Trebol app and the native host that shows it.
//
//   host: import %desktop.js
//   reply: host/call "greet" ["Ada"]
//
// `call` sends a name and a block of arguments to the host, which answers
// with a JSON value (a Python callback, when Python embeds the host). The
// answer comes back as a promise, which Trebol awaits while other tasks run.
//
// `next` waits for the next event the host sends (app.emit in Python) and
// gives it as #(name: .. data: ..). Events wait in the page until asked for,
// in order; with several tasks waiting, each event goes to one of them:
//
//   spawn [forever [e: host/next  if e/name = "tick" [clock/text: e/data]]]
//
// `on` is the other way to listen: it registers a function for the events of
// one name, and every handler of that name gets every such event (the data,
// not the map). It gives a number for `off`. An event no handler wants yet
// waits, and goes to the first one that registers:
//
//   id: host/on "tick" func [data] [clock/text: data]
//   host/off id

export function call(name, args) {
  if (!window.__trebol_desktop) throw new Error('this app is not running inside the desktop host');
  if (typeof window.__trebol_host !== 'function') throw new Error('this host has no functions to call');
  return window.__trebol_host(name, args ?? []);
}
call.spec = '["Calls a function of the native host." name [string! word!] args [block!]]';

export function desktop() {
  return window.__trebol_desktop === true;
}
desktop.spec = '["True when the app runs inside the desktop host."]';

export function next() {
  if (!window.__trebol_desktop) throw new Error('this app is not running inside the desktop host');
  return window.__trebol_next();
}
next.spec = '["Waits for the next event the host sends; gives it as #(name: .. data: ..)."]';

export function on(name, handler) {
  if (!window.__trebol_desktop) throw new Error('this app is not running inside the desktop host');
  if (typeof handler !== 'function') throw new Error('on needs a function to call with the event data');
  return window.__trebol_on(String(name), handler);
}
on.spec = '["Calls a function with the data of every event of this name; gives a number for off." name [string! word!] handler [function!]]';

export function off(id) {
  if (!window.__trebol_desktop) throw new Error('this app is not running inside the desktop host');
  return window.__trebol_off(id);
}
off.spec = '["Stops a handler registered with on; true if it was registered." id [integer!]]';
