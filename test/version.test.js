// One version for every package of the designer: npm's, the Python wheel's (python/sync-app.sh checks
// it) and the Zig executable's.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

test('the Zig executable has the version of package.json', () => {
  const pkg = JSON.parse(readFileSync(new URL('../package.json', import.meta.url), 'utf8'));
  const zon = readFileSync(new URL('../zig/build.zig.zon', import.meta.url), 'utf8');
  assert.equal(zon.match(/\.version = "([^"]+)"/)[1], pkg.version);
});
