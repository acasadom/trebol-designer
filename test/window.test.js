// The designer in a real window of trebol-desktop, on a small project: the page lists the project's
// files through fetchHandler, opens the first, shows its screen, and saves a file back. Skipped when
// trebol-desktop is not installed (it is optional) or there is no display.

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, realpathSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { fetchHandler } from '../server/api.js';

const desktop = await import('trebol-desktop').catch(() => null);
const noDisplay = process.platform === 'linux' && !process.env.DISPLAY && !process.env.WAYLAND_DISPLAY;
const app = fileURLToPath(new URL('../app', import.meta.url));

const PROBE = `
addEventListener('load', async () => {
  const want = ${'%WANT%'};
  const t0 = Date.now();
  while (Date.now() - t0 < 30000) {
    const text = document.body.innerText;
    if (want.every(w => text.includes(w))) {
      const put = await fetch('/api/file?path=screen.trb', { method: 'PUT', headers: { 'x-trebol-dev': '1' }, body: 'saved é' });
      const refused = await fetch('/api/files.json');
      window.__trebol_host('done', [true, put.status, refused.status]);
      return;
    }
    await new Promise(r => setTimeout(r, 200));
  }
  window.__trebol_host('done', [false, document.body.innerText.slice(0, 600)]);
});
`;

test('the designer in a window designs the project', { skip: desktop === null ? 'trebol-desktop is not installed' : noDisplay && 'no display', timeout: 90000 }, async () => {
  const project = realpathSync(mkdtempSync(join(tmpdir(), 'designer-probe-')));
  writeFileSync(join(project, 'screen.trb'), 'Trebol [title: "probe"]\n\nview [text "Hello from the probe"]\n');
  const win = new desktop.App(app, { fetch: fetchHandler(project) });
  win.init(PROBE.replace('%WANT%', JSON.stringify([basename(project), 'Hello from the probe'])));
  let result;
  win.expose('done', (...r) => { result = r; win.quit(); });
  const timer = setTimeout(() => win.quit(), 60000);
  await win.run();
  clearTimeout(timer);
  assert.deepEqual(result, [true, 200, 403]);
  assert.equal(readFileSync(join(project, 'screen.trb'), 'utf8'), 'saved é');
});
