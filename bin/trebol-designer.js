#!/usr/bin/env node
// trebol-designer [folder] [--port n | --window]: the designer for the Trebol project in the folder
// (the current one by default). In the browser, it runs Trebol's own dev server on the designer's
// app, with the file API of server/api.js, and leaves it running until Ctrl+C. With --window, it
// opens the app in a native window of trebol-desktop, which answers the same requests in this
// process, with no port open.

import { spawn } from 'node:child_process';
import { existsSync, readFileSync } from 'node:fs';
import { basename, dirname, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const USAGE = 'usage: trebol-designer [folder] [--port n | --window]';
const here = dirname(dirname(fileURLToPath(import.meta.url)));

let folder;
let port = '5180';
let portGiven = false;
let window = false;
const args = process.argv.slice(2);
for (let i = 0; i < args.length; i++) {
  const a = args[i];
  if (a === '--port' && /^\d+$/.test(args[i + 1] ?? '')) (port = args[++i]), (portGiven = true);
  else if (a === '--window') window = true;
  else if (a === '--version' || a === '-v') {
    console.log(JSON.parse(readFileSync(join(here, 'package.json'), 'utf8')).version);
    process.exit(0);
  } else if (folder === undefined && !a.startsWith('-')) folder = a;
  else {
    console.error(USAGE);
    process.exit(1);
  }
}
const project = resolve(folder ?? '.');
if (!existsSync(project)) {
  console.error(`trebol-designer: no folder ${project}`);
  process.exit(1);
}
if (window && portGiven) {
  console.error(USAGE);
  process.exit(1);
}
if (window) {
  // trebol-desktop is optional: only the window needs it
  const desktop = await import('trebol-desktop').catch(() => null);
  if (desktop === null) {
    console.error('trebol-designer: --window needs trebol-desktop: npm install trebol-desktop');
    process.exit(1);
  }
  const { fetchHandler } = await import('../server/api.js');
  const app = new desktop.App(join(here, 'app'), { title: `Trebol designer - ${basename(project)}`, width: 1400, height: 900, fetch: fetchHandler(project) });
  console.log(`trebol-designer: designing ${project}`);
  await app.run().catch(e => {
    console.error(`trebol-designer: ${e.message}`);
    process.exit(1);
  });
  process.exit(0);
}

/** The folder of the trebol package this one depends on. */
function trebolRoot() {
  let dir = dirname(fileURLToPath(import.meta.resolve('trebol/core')));
  while (!existsSync(join(dir, 'package.json')) || JSON.parse(readFileSync(join(dir, 'package.json'), 'utf8')).name !== 'trebol') {
    const up = dirname(dir);
    if (up === dir) throw new Error('trebol-designer: cannot find the trebol package');
    dir = up;
  }
  return dir;
}

const trebol = trebolRoot();
// A checkout of trebol runs its sources; an installed one, its built command.
const cli = existsSync(join(trebol, 'tools', 'cli.ts')) ? join(trebol, 'tools', 'cli.ts') : join(trebol, 'dist', 'cli.js');
const child = spawn(process.execPath, ['--disable-warning=ExperimentalWarning', cli, 'dev', join(here, 'app'), '--port', port, '--api', join(here, 'server', 'api.js')], {
  stdio: 'inherit',
  env: { ...process.env, TREBOL_DESIGNER_PROJECT: project },
});
console.log(`trebol-designer: designing ${project}`);
child.on('exit', code => process.exit(code ?? 0));
for (const s of ['SIGINT', 'SIGTERM']) process.on(s, () => child.kill(s));
