// The cases of test/conformance/ against the Node.js backend, through fetchHandler: the same
// (Request) => Response trebol-designer --window hands the window.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, realpathSync, symlinkSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { fetchHandler } from '../server/api.js';

const spec = JSON.parse(readFileSync(new URL('./conformance/cases.json', import.meta.url), 'utf8'));

const bytes = content => {
  if (typeof content === 'string') return Buffer.from(content, 'utf8');
  if ('base64' in content) return Buffer.from(content.base64, 'base64');
  return Buffer.from(content.repeat.repeat(content.times), 'utf8');
};

function plant(root, files) {
  for (const [name, content] of Object.entries(files)) {
    mkdirSync(dirname(join(root, name)), { recursive: true });
    writeFileSync(join(root, name), bytes(content));
  }
}

/** A fresh project for one case: its folder, or null when links are needed and cannot be made. */
function project(c) {
  const base = realpathSync(mkdtempSync(join(tmpdir(), 'trebol-conformance-')));
  const root = join(base, spec.folder);
  const outside = join(base, 'outside');
  plant(root, spec.project);
  plant(outside, spec.outside);
  plant(root, c.setup ?? {});
  try {
    for (const [name, to] of Object.entries(spec.links)) symlinkSync(join(outside, to), join(root, name));
  } catch (e) {
    if (c.links) return null;
  }
  return root;
}

const tmpLeft = dir =>
  readdirSync(dir, { recursive: true }).filter(n => String(n).endsWith('.tmp'));

for (const c of spec.cases) {
  test(c.name, async t => {
    const root = project(c);
    if (root === null) return t.skip('this system cannot make links');
    const r = c.request;
    const method = r.method;
    const request = new Request(`http://designer${r.path}${r.query ? `?${r.query}` : ''}`, {
      method,
      headers: r.headers ?? spec.headers,
      body: r.body === undefined ? undefined : bytes(r.body),
    });
    const res = await fetchHandler(root)(request);
    // the body as it is: text() would hide a byte order mark the backend sent
    const body = new TextDecoder('utf-8', { ignoreBOM: true }).decode(await res.arrayBuffer());
    assert.equal(res.status, c.status, body);
    for (const [k, v] of Object.entries(c.headers ?? {})) assert.equal(res.headers.get(k), v, k);
    if ('body' in c) assert.equal(body, c.body);
    if ('json' in c) assert.deepEqual(JSON.parse(body), c.json);
    for (const [name, content] of Object.entries(c.files ?? {})) {
      const path = join(root, name);
      if (content === null) assert.ok(!existsSync(path), `${name} must not be there`);
      else assert.deepEqual(readFileSync(path), bytes(content), name);
    }
    assert.deepEqual(tmpLeft(root), []);
  });
}
