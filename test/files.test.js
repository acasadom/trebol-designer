import { test } from 'node:test';
import assert from 'node:assert/strict';
import { chmodSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Readable } from 'node:stream';
import { fileOf, listFiles, versionOf } from '../server/files.js';
import { handleApi, trusted } from '../server/api.js';
import { readdirSync } from 'node:fs';

function project() {
  const root = realpathSync(mkdtempSync(join(tmpdir(), 'trebol-designer-')));
  mkdirSync(join(root, 'screens'));
  mkdirSync(join(root, 'node_modules', 'x'), { recursive: true });
  mkdirSync(join(root, '.git'));
  writeFileSync(join(root, 'app.trb'), 'Trebol []\nview [text "a"]\n');
  writeFileSync(join(root, 'screens', 'home.trb'), 'Trebol []\n');
  writeFileSync(join(root, 'notes.txt'), 'x');
  writeFileSync(join(root, 'node_modules', 'x', 'x.trb'), 'x');
  writeFileSync(join(root, '.git', 'y.trb'), 'y');
  const outside = realpathSync(mkdtempSync(join(tmpdir(), 'trebol-out-')));
  writeFileSync(join(outside, 'secret.trb'), 'secret');
  symlinkSync(join(outside, 'secret.trb'), join(root, 'link.trb'));
  symlinkSync(outside, join(root, 'away'));
  return root;
}

const local = { host: 'localhost:5180', 'x-trebol-dev': '1' };

/** A request and a response good enough for handleApi. */
async function ask(root, method, path, { headers = local, body = '' } = {}) {
  process.env.TREBOL_DESIGNER_PROJECT = root;
  const req = Object.assign(Readable.from(body === '' ? [] : [Buffer.from(body)]), { method, headers });
  const res = { status: 0, body: '', headers: {}, writeHead(s, h) { this.status = s; this.headers = h ?? {}; }, end(b) { this.body = String(b ?? ''); } };
  const answered = await handleApi(req, res, new URL(path, 'http://localhost:5180'));
  return { answered, ...res };
}

test('lists the .trb files of the project, never hidden, skipped or outside ones', async () => {
  const root = project();
  assert.deepEqual(await listFiles(root), ['app.trb', 'screens/home.trb']);
  const r = await ask(root, 'GET', '/api/files.json');
  assert.equal(r.status, 200);
  assert.deepEqual(JSON.parse(r.body).files, ['app.trb', 'screens/home.trb']);
});

test('names outside the project or not .trb are refused', async () => {
  const root = project();
  for (const n of ['../x.trb', 'notes.txt', '/etc/x.trb', 'node_modules/x/x.trb', '.git/y.trb', 'link.trb', 'away/secret.trb', 'screens//home.trb', '']) {
    assert.equal(await fileOf(root, n), null, n);
  }
  assert.equal(await fileOf(root, 'screens/home.trb'), join(root, 'screens', 'home.trb'));
  assert.equal(await fileOf(root, 'new.trb'), join(root, 'new.trb'));
});

test('reads and writes a file', async () => {
  const root = project();
  assert.equal((await ask(root, 'GET', '/api/file?path=app.trb')).body, 'Trebol []\nview [text "a"]\n');
  assert.equal((await ask(root, 'PUT', '/api/file?path=screens/home.trb', { body: 'Trebol [] ; é\n' })).status, 200);
  assert.equal(readFileSync(join(root, 'screens', 'home.trb'), 'utf8'), 'Trebol [] ; é\n');
  assert.equal((await ask(root, 'GET', '/api/file?path=gone.trb')).status, 404);
  assert.equal((await ask(root, 'PUT', '/api/file?path=../x.trb', { body: 'x' })).status, 400);
});

test('only a page of the designer may ask', async () => {
  const root = project();
  assert.ok(trusted(local, { server: true }));
  assert.ok(trusted({ ...local, origin: 'http://localhost:5180' }, { server: true }));
  for (const headers of [
    { host: 'localhost:5180' },
    { host: 'evil.example:5180', 'x-trebol-dev': '1' },
    { ...local, origin: 'http://evil.example' },
  ]) {
    assert.ok(!trusted(headers, { server: true }), JSON.stringify(headers));
    assert.equal((await ask(root, 'PUT', '/api/file?path=app.trb', { headers, body: 'x' })).status, 403);
  }
  assert.equal(readFileSync(join(root, 'app.trb'), 'utf8'), 'Trebol []\nview [text "a"]\n');
  assert.equal((await ask(root, 'GET', '/other')).answered, false);
});

test('a save names the version it read: a file changed outside since is not written over', async () => {
  const root = project();
  const read = await ask(root, 'GET', '/api/file?path=app.trb');
  const v = versionOf(read.body);
  assert.equal(read.headers.etag, `"${v}"`);
  // someone edits the file in another editor
  writeFileSync(join(root, 'app.trb'), 'Trebol []\nview [text "b"]\n');
  const late = await ask(root, 'PUT', `/api/file?path=app.trb&base=${v}`, { body: 'mine' });
  assert.equal(late.status, 412);
  assert.equal(late.headers.etag, `"${versionOf('Trebol []\nview [text "b"]\n')}"`);
  assert.equal(readFileSync(join(root, 'app.trb'), 'utf8'), 'Trebol []\nview [text "b"]\n');
  // the version on disk now, in any case, lets the save through
  const now = versionOf('Trebol []\nview [text "b"]\n').toUpperCase();
  const ok = await ask(root, 'PUT', `/api/file?path=app.trb&base=${now}`, { body: 'mine' });
  assert.equal(ok.status, 200);
  assert.equal(ok.headers.etag, `"${versionOf('mine')}"`);
  assert.equal(readFileSync(join(root, 'app.trb'), 'utf8'), 'mine');
  // a file gone since it was read is a conflict too; with no base the save writes as before
  const gone = await ask(root, 'PUT', `/api/file?path=new.trb&base=${v}`, { body: 'x' });
  assert.equal(gone.status, 412);
  assert.equal((await ask(root, 'PUT', '/api/file?path=new.trb', { body: 'x' })).status, 200);
  // the write is whole: no file is left beside the ones saved
  assert.deepEqual(readdirSync(root).filter(n => n.endsWith('.tmp')), []);
});

test('reads, never writes, the .trb files of a package, and says where its Trebol module is', async () => {
  const root = project();
  writeFileSync(join(root, 'node_modules', 'x', 'package.json'), JSON.stringify({ name: 'x', trebol: './x.trb' }));
  mkdirSync(join(root, 'node_modules', 'plain'));
  writeFileSync(join(root, 'node_modules', 'plain', 'package.json'), JSON.stringify({ name: 'plain' }));
  const got = await ask(root, 'GET', '/api/file?path=node_modules/x/x.trb');
  assert.equal(got.status, 200);
  assert.equal(got.body, 'x');
  const put = await ask(root, 'PUT', '/api/file?path=node_modules/x/x.trb', { body: 'changed' });
  assert.equal(put.status, 400);
  assert.equal(readFileSync(join(root, 'node_modules', 'x', 'x.trb'), 'utf8'), 'x');
  for (const bad of ['node_modules/x/../../away/secret.trb', 'node_modules/x/.hidden/a.trb', 'node_modules/x.trb'])
    assert.equal((await ask(root, 'GET', `/api/file?path=${encodeURIComponent(bad)}`)).status, 400, bad);
  assert.deepEqual(JSON.parse((await ask(root, 'GET', '/api/package?name=x')).body), { path: 'node_modules/x/x.trb' });
  for (const none of ['plain', 'missing', '../x', 'a b'])
    assert.deepEqual(JSON.parse((await ask(root, 'GET', `/api/package?name=${encodeURIComponent(none)}`)).body), { path: '' }, none);
  assert.equal((await ask(root, 'GET', '/api/package?name=x', { headers: { host: 'localhost:5180' } })).status, 403);
});

test('a file the server cannot write is answered, the old file kept and nothing left beside it', async () => {
  const root = project();
  chmodSync(join(root, 'screens'), 0o555);
  try {
    const r = await ask(root, 'PUT', '/api/file?path=screens/home.trb', { body: 'new' });
    assert.equal(r.status, 500);
    assert.match(r.body, /^Cannot write the file: EACCES/);
    assert.equal(readFileSync(join(root, 'screens', 'home.trb'), 'utf8'), 'Trebol []\n');
    assert.deepEqual(readdirSync(join(root, 'screens')), ['home.trb']);
  } finally {
    chmodSync(join(root, 'screens'), 0o755);
  }
});
