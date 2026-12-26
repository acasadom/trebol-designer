// The code editors of the shipped bundle (app/trebol-code.js) in a real browser, with the keyboard only:
// Tab reaches the code, Tab in the code indents, Esc then Tab leaves it, and axe finds no region that
// scrolls out of the keyboard's reach. Skipped when Playwright's browsers are not installed.

import { test, before, after } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const { chromium, webkit } = await import('playwright');
const bundle = readFileSync(new URL('../app/trebol-code.js', import.meta.url), 'utf8');
const axe = readFileSync(require.resolve('axe-core/axe.min.js'), 'utf8');

const PAGE = `<!DOCTYPE html><html lang="en"><head><title>Editors</title></head><body><main>
<input id="before" aria-label="before">
<trebol-code aria-label="Code" style="display:block;height:120px"></trebol-code>
<input id="middle" aria-label="middle">
<trebol-code-small aria-label="Value" style="display:block;height:60px"></trebol-code-small>
<input id="after" aria-label="after">
<script type="module" src="/trebol-code.js"></script>
</main></body></html>`;

const LONG = Array.from({ length: 40 }, (_, i) => `view [text "line ${i} ${'x'.repeat(120)}"]`).join('\n');

for (const [name, type] of [['Chromium', chromium], ['WebKit', webkit]]) {
  let browser = null;
  try { browser = await type.launch(); } catch { browser = null; }
  const it = (title, fn) => test(`${name}: ${title}`, { skip: browser ? false : `${name} is not installed` }, fn);
  let page;

  before(async () => {
    if (!browser) return;
    page = await browser.newPage();
    await page.route('http://designer.test/**', route => {
      const path = new URL(route.request().url()).pathname;
      if (path === '/trebol-code.js') return route.fulfill({ contentType: 'text/javascript', body: bundle });
      return route.fulfill({ contentType: 'text/html', body: PAGE });
    });
    await page.goto('http://designer.test/');
    await page.waitForSelector('trebol-code .cm-content');
    await page.waitForSelector('trebol-code-small .cm-content');
    await page.evaluate(long => {
      document.querySelector('trebol-code').value = long;
      document.querySelector('trebol-code-small').value = long;
    }, LONG);
  });
  after(async () => { await browser?.close(); });

  const focused = () => page.evaluate(() => {
    const a = document.activeElement;
    return a.id || a.closest('trebol-code, trebol-code-small')?.localName || a.localName;
  });

  it('axe finds every editor that scrolls reachable with the keyboard', async () => {
    await page.addScriptTag({ content: axe });
    const found = await page.evaluate(async () => {
      const r = await axe.run(document, { runOnly: ['scrollable-region-focusable'] });
      return r.violations.flatMap(v => v.nodes.map(n => n.target.join(' ')));
    });
    assert.deepEqual(found, []);
  });

  it('Tab goes into each editor in turn, and Esc then Tab leaves it forwards', async () => {
    await page.focus('#before');
    const seen = [];
    for (let i = 0; i < 4; i++) {
      await page.keyboard.press('Tab');
      seen.push(await focused());
      if (seen.at(-1).startsWith('trebol-code')) await page.keyboard.press('Escape');
    }
    assert.deepEqual(seen, ['trebol-code', 'middle', 'trebol-code-small', 'after']);
  });

  it('Esc then Shift+Tab leaves an editor backwards', async () => {
    await page.focus('#middle');
    await page.keyboard.press('Shift+Tab');
    assert.equal(await focused(), 'trebol-code');
    await page.keyboard.press('Escape');
    await page.keyboard.press('Shift+Tab');
    assert.equal(await focused(), 'before');
  });

  it('Tab in an editor indents the line and keeps the focus there', async () => {
    await page.evaluate(() => { document.querySelector('trebol-code').value = 'view []'; });
    await page.focus('#before');
    await page.keyboard.press('Tab');
    await page.keyboard.press('Home');
    await page.keyboard.press('Tab');
    assert.equal(await focused(), 'trebol-code');
    assert.equal(await page.evaluate(() => document.querySelector('trebol-code').value), '    view []');
  });
}
