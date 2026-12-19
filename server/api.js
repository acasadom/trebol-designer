// The three requests the designer's page makes, answered for the project folder:
//
//   GET /api/files.json        the project's .trb files: {name, files}
//   GET /api/file?path=        one file, its version as the ETag; PUT writes it back (?base= the version read)
//   GET /api/package?name=     where a package's Trebol module is: {path}
//
// answer() is the whole of it, free of any server: a request as plain data in, a response as plain data
// out. Two adapters put it behind a server: handleApi for `trebol dev --api` (Node's http, the designer
// in the browser) and fetchHandler for a standard (Request) => Response (trebol-desktop, the designer in
// a window). trebol-designer's Python and Zig backends answer the same requests the same way; the
// cases of test/conformance/ hold all of them to it.
//
// Only a page of the designer may ask: requests carry the X-Trebol-Dev header, which a page of another
// site cannot send without the server agreeing, and an Origin, when there is one, must be the page's own.
// Behind a port (`server`), the Host must also be a local name, so no DNS rebinding reaches the files.

import { basename, resolve } from 'node:path';
import { readFile } from 'node:fs/promises';
import { MOST, fileOf, listFiles, moduleOf, packageOf, versionOf, writeWhole } from './files.js';

/** The paths answered here. */
export const PATHS = ['/api/files.json', '/api/file', '/api/package'];

const LOCAL = /^(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$/;

/** The project folder `trebol dev --api` serves: TREBOL_DESIGNER_PROJECT, or the current one. */
export function projectRoot() {
  return resolve(process.env.TREBOL_DESIGNER_PROJECT ?? '.');
}

/**
 * Whether a request comes from a page of the designer. headers: lowercase names. server: behind a port,
 * where the page is http://<host> and the host must be this machine.
 */
export function trusted(headers, { server = false } = {}) {
  if (headers['x-trebol-dev'] !== '1') return false;
  const host = headers.host ?? '';
  const origin = headers.origin;
  if (server) return LOCAL.test(host) && (origin === undefined || origin === `http://${host}`);
  return origin === undefined || origin.endsWith(`://${host}`);
}

const text = (status, body, more = {}) => ({ status, headers: { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store', ...more }, body });
const json = value => ({ status: 200, headers: { 'content-type': 'application/json', 'cache-control': 'no-store' }, body: JSON.stringify(value) });
const etag = t => ({ etag: `"${versionOf(t)}"` });

// a byte order mark is dropped, on reading and on saving: the page never sees one (fetch text() drops it)
const fatal = new TextDecoder('utf-8', { fatal: true });

/** A file's text; null when it is not there, false when it is not UTF-8. */
async function readText(file) {
  const bytes = await readFile(file).catch(() => null);
  if (bytes === null) return null;
  try { return fatal.decode(bytes); } catch { return false; }
}

/**
 * The answer to one request of the designer, or null when it is not one (another path).
 * request: { method, path, query (URLSearchParams), headers (lowercase names), body() }, where body()
 * gives the bytes of the body as a Uint8Array, or null when they are more than MOST.
 * The answer: { status, headers, body } with a string body.
 */
export async function answer(root, request, { server = false } = {}) {
  const { method, path, query, headers } = request;
  if (!PATHS.includes(path)) return null;
  if (!trusted(headers, { server })) return text(403, 'Only the designer may ask for the files of the project.');
  if (path === '/api/files.json') {
    if (method !== 'GET') return text(405, 'GET only');
    return json({ name: basename(root), files: await listFiles(root) });
  }
  if (path === '/api/package') {
    if (method !== 'GET') return text(405, 'GET only');
    return json({ path: (await packageOf(root, query.get('name'))) ?? '' });
  }
  // a package's files are read, never written
  const file = await (method === 'GET' ? moduleOf : fileOf)(root, query.get('path'));
  if (file === null) return text(400, 'Not a .trb file of the project.');
  if (method === 'GET') {
    const now = await readText(file);
    if (now === false) return text(400, 'Not UTF-8 text.');
    return now === null ? text(404, 'No such file.') : text(200, now, etag(now));
  }
  if (method !== 'PUT') return text(405, 'GET or PUT only');
  const bytes = await request.body();
  if (bytes === null) return text(413, 'Too big.');
  let body;
  try { body = fatal.decode(bytes); } catch { return text(400, 'Not UTF-8 text.'); }
  // base names the version the designer read: when the file changed since, the edit made
  // outside is not lost, the designer is told and asks the person
  const base = query.get('base')?.trim().toLowerCase() || null;
  if (base !== null) {
    const now = await readText(file);
    if (now === null) return text(412, 'The file is gone.');
    if (now === false) return text(412, 'The file changed since it was read.');
    if (versionOf(now) !== base) return text(412, 'The file changed since it was read.', etag(now));
  }
  // a folder or file the server may not write (or a full disk) is said, the server goes on
  const failed = await writeWhole(file, body).then(() => null, e => e);
  if (failed !== null) return text(500, `Cannot write the file: ${failed.code ?? failed.message}.`);
  return text(200, 'Saved.', etag(body));
}

/** The bytes of a stream of chunks, or null past MOST (the rest is not read). */
async function upTo(chunks) {
  const out = [];
  let size = 0;
  for await (const c of chunks) {
    size += c.length;
    if (size > MOST) return null;
    out.push(c);
  }
  return Buffer.concat(out);
}

/** `trebol dev --api`: answers the designer's requests on Node's http, false for every other one. */
export async function handleApi(req, res, url) {
  const got = await answer(projectRoot(), { method: req.method, path: url.pathname, query: url.searchParams, headers: req.headers, body: () => upTo(req) }, { server: true });
  if (got === null) return false;
  res.writeHead(got.status, got.headers);
  res.end(got.body);
  return true;
}

/**
 * A standard fetch handler, (Request) => Response, for the project folder root: the designer's
 * requests, and 404 for any other. trebol-desktop's App takes it as its fetch option.
 */
export function fetchHandler(root) {
  return async request => {
    const url = new URL(request.url);
    const headers = Object.fromEntries(request.headers);
    // the page's own host, when the webview leaves it out
    headers.host ??= url.host;
    const body = async () => (request.body === null ? new Uint8Array() : upTo(request.body));
    const got = await answer(root, { method: request.method, path: url.pathname, query: url.searchParams, headers, body });
    return got === null ? new Response('Not found.', { status: 404 }) : new Response(got.body, { status: got.status, headers: got.headers });
  };
}
