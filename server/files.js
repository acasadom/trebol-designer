// The project's files as the designer sees them: which .trb files there are, which names it may
// read or write, the version of a text, and a write that never leaves half a file. server/api.js
// answers the designer's requests with them.

import { createHash } from 'node:crypto';
import { readFile, writeFile, readdir, realpath, rename, rm } from 'node:fs/promises';
import { dirname, extname, relative, resolve, sep } from 'node:path';

/** Folders never listed nor read: tools' output and other people's code. */
const SKIP = new Set(['node_modules', 'dist', '_site', '_build']);
/** The largest file the designer writes, in bytes. */
export const MOST = 4 * 1024 * 1024;

const hidden = part => part.startsWith('.') || SKIP.has(part);

/**
 * The path of the project file `name` names, or null when it is not a .trb file inside the
 * project, outside hidden and skipped folders, links included. `name` uses / between folders.
 */
export async function fileOf(root, name) {
  if (typeof name !== 'string' || name === '' || extname(name) !== '.trb') return null;
  const parts = name.split('/');
  if (parts.some(p => p === '' || p === '..' || hidden(p))) return null;
  const path = resolve(root, ...parts);
  const realRoot = await realpath(root);
  const realDir = await realpath(dirname(path)).catch(() => null);
  if (realDir === null || !(realDir === realRoot || realDir.startsWith(realRoot + sep))) return null;
  const realFile = await realpath(path).catch(() => null);
  if (realFile !== null && !realFile.startsWith(realRoot + sep)) return null;
  return path;
}

/**
 * The path of a module file the designer may read, not write: a project file, or a .trb file of a
 * package under the project's node_modules (a linked package may live outside the project).
 */
export async function moduleOf(root, name) {
  const own = await fileOf(root, name);
  if (own !== null) return own;
  if (typeof name !== 'string' || extname(name) !== '.trb') return null;
  const parts = name.split('/');
  if (parts[0] !== 'node_modules' || parts.length < 3) return null;
  if (parts.slice(1).some(p => p === '' || p.startsWith('.') || p === 'node_modules')) return null;
  return resolve(root, ...parts);
}

/** The path from the project's folder of a package's Trebol module (the "trebol" of its package.json), or null. */
export async function packageOf(root, name) {
  if (typeof name !== 'string' || !/^(@[a-z0-9][\w.-]*\/)?[a-z0-9][\w.-]*$/i.test(name)) return null;
  const json = await readFile(resolve(root, 'node_modules', ...name.split('/'), 'package.json'), 'utf8').catch(() => null);
  if (json === null) return null;
  let main;
  try { main = JSON.parse(json).trebol; } catch { return null; }
  if (typeof main !== 'string') return null;
  const path = ['node_modules', ...name.split('/'), ...main.split('/').filter(p => p !== '' && p !== '.')].join('/');
  return (await moduleOf(root, path)) === null ? null : path;
}

/** Every .trb file of the project, as paths with / from its folder, in order. */
export async function listFiles(root) {
  const out = [];
  const walk = async dir => {
    const entries = await readdir(dir, { withFileTypes: true }).catch(() => []);
    for (const e of entries) {
      if (hidden(e.name)) continue;
      const path = resolve(dir, e.name);
      if (e.isDirectory()) await walk(path);
      else if (e.isFile() && extname(e.name) === '.trb') out.push(relative(root, path).split(sep).join('/'));
    }
  };
  await walk(root);
  return out.sort();
}

/** The version of a file's text: the SHA-256 of its UTF-8 bytes, in lowercase hex. */
export function versionOf(text) {
  return createHash('sha256').update(text, 'utf8').digest('hex');
}

/**
 * Writes text to path all at once: into a file beside it, then renamed over it, so a reader
 * never sees half of it and a failed write leaves the old file whole.
 */
export async function writeWhole(path, text) {
  const tmp = `${path}.${process.pid}.${Date.now()}.tmp`;
  try {
    await writeFile(tmp, text, 'utf8');
    await rename(tmp, path);
  } catch (e) {
    await rm(tmp, { force: true });
    throw e;
  }
}
