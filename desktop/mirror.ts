import { createHash, randomUUID } from 'node:crypto';
import { constants } from 'node:fs';
import { copyFile, lstat, mkdir, open, rename, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { canonicalJsonIndented } from '../src/canonical-json';
import { mirrorFile, mirrorFolder, mirrorPath, mirrorSchema, mirrorVersion } from '../src/mirror';
import type { MirrorEntry } from '../src/mirror';
import { holdsProjectLock } from './persistence';

/**
 * The mirror of a book's linked texts and parameter files, in its package (ADR 0015, section 1). Written here, as
 * `assets-meta.json` is: each file to a `.imageflow-write-<uuid>.tmp` beside it and renamed into place, outside the save
 * journal and `ledger.jsonl`, and only while this process holds the book's writer lock. Revision tracking and the folder
 * watcher look at the manifests and the content folders only, so they see neither `mirror/` nor `mirror.json`.
 *
 * A mirror file is used only when its bytes have the digest `mirror.json` records. An unreadable or invalid
 * `mirror.json` counts as empty: it is rebuilt from the originals and never blocks opening.
 */
const maximumIndexBytes = 4 * 1024 * 1024;
// The largest source that is mirrored: a parameter file's limit, which is above a text's (desktop/providers/files.ts).
const maximumFileBytes = 20 * 1024 * 1024;

/**
 * What a book's `mirror.json` holds. `entries` is `{}` for a missing, oversized or invalid file. `newer` is set for a
 * file of another version than this build's: it reads as empty too, and is never written over. `rest` are the file's
 * keys this version does not know, which a write keeps.
 */
export type Mirror = { entries: Record<string, MirrorEntry>; newer?: true; rest: Record<string, unknown> };
export async function readMirror(folder: string): Promise<Mirror> {
  try {
    const handle = await open(join(folder, mirrorFile), constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    try {
      const info = await handle.stat();
      if (!info.isFile() || info.size > maximumIndexBytes) return { entries: {}, rest: {} };
      const value: unknown = JSON.parse(await handle.readFile('utf8'));
      const version = value && typeof value === 'object' ? (value as { version?: unknown }).version : undefined;
      if (typeof version === 'number' && version !== mirrorVersion) return { entries: {}, newer: true, rest: {} };
      const parsed = mirrorSchema.safeParse(value);
      if (!parsed.success) return { entries: {}, rest: {} };
      const { version: _version, sources, ...rest } = parsed.data as typeof parsed.data & Record<string, unknown>;
      return { entries: sources, rest };
    } finally { await handle.close(); }
  } catch { return { entries: {}, rest: {} }; }
}

// The bytes of a mirror file, never through a link and never more than a source may have.
async function readBytes(path: string): Promise<Buffer | undefined> {
  try {
    const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    try {
      const info = await handle.stat();
      return info.isFile() && info.size <= maximumFileBytes ? await handle.readFile() : undefined;
    } finally { await handle.close(); }
  } catch { return undefined; }
}
const digestOf = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex');
// `mirror/` and its two folders are the book's own directories: one replaced by a link leads out of the package.
async function ownFolder(folder: string, relative: string, create: boolean) {
  const parts = dirname(relative).split('/');
  for (let i = 1; i <= parts.length; i++) {
    const directory = join(folder, ...parts.slice(0, i));
    if (create) await mkdir(directory, { recursive: true });
    const info = await lstat(directory).catch(() => undefined);
    if (!info?.isDirectory()) return false;
  }
  return true;
}

/** A source's mirrored content, checked against its digest; undefined when there is none or its file does not match. */
export async function mirrored(folder: string, mirror: Mirror, key: string): Promise<{ bytes: Buffer; file: string; entry: MirrorEntry } | undefined> {
  const entry = mirror.entries[key];
  const relative = entry && mirrorPath(key, entry.ext);
  if (!relative || !await ownFolder(folder, relative, false)) return undefined;
  const file = join(folder, relative);
  const bytes = await readBytes(file);
  return bytes && digestOf(bytes) === entry.digest ? { bytes, file, entry } : undefined;
}

/** What was read of a linked source: the file that holds its bytes (a snapshot in the source cache) and their digest. */
export type MirrorSource = { key: string; ext: string; digest: string; snapshot: string;
  /** When these bytes were read from the original, where that was not now: of what the source cache kept. */
  observed?: string };

const writes = new Map<string, Promise<void>>();
/**
 * Brings a book's mirror up to date with what was just read of its linked texts and files (`read`), and drops the
 * mirror of every source that is not among `linked`, the keys of the book's linked texts and files now. A source that
 * is linked and was not read keeps its mirror: that is what stands in for it. Writes nothing unless this process holds
 * the book's writer lock, and nothing that is already as it should be, so opening a book whose originals did not
 * change leaves the package untouched.
 */
export function updateMirror(folder: string, read: readonly MirrorSource[], linked: ReadonlySet<string>): Promise<void> {
  const task = (writes.get(folder) ?? Promise.resolve()).then(async () => {
    if (!await holdsProjectLock(folder)) return;
    const mirror = await readMirror(folder);
    if (mirror.newer) return;
    const entries = { ...mirror.entries };
    let changed = false;
    for (const [key, entry] of Object.entries(entries)) if (!linked.has(key)) {
      const relative = mirrorPath(key, entry.ext);
      if (relative && await ownFolder(folder, relative, false)) await rm(join(folder, relative), { force: true });
      delete entries[key]; changed = true;
    }
    for (const { key, ext, digest, snapshot, observed } of read) {
      const relative = linked.has(key) ? mirrorPath(key, ext) : undefined;
      if (!relative) continue;
      const previous = entries[key];
      const target = join(folder, relative);
      // Unchanged since it was mirrored: the file is checked when it is read, not at every open.
      if (previous?.digest === digest && previous.ext === ext && await ownFolder(folder, relative, false) && await lstat(target).then((info) => info.isFile(), () => false)) continue;
      if (!await ownFolder(folder, relative, true)) continue;
      const staging = join(dirname(target), '.imageflow-write-' + randomUUID() + '.tmp');
      try {
        await copyFile(snapshot, staging, constants.COPYFILE_EXCL);
        const bytes = await readBytes(staging);
        // The snapshot is no longer what was read: the next read mirrors it.
        if (!bytes || digestOf(bytes) !== digest) continue;
        await rename(staging, target);
      } catch { continue; }
      finally { await rm(staging, { force: true }); }
      const old = previous && previous.ext !== ext ? mirrorPath(key, previous.ext) : undefined;
      if (old) await rm(join(folder, old), { force: true });
      // Keys of the entry this version does not know describe the bytes that were there before.
      entries[key] = { digest, ext, observed: observed ?? new Date().toISOString() };
      changed = true;
    }
    if (!changed) return;
    const staging = join(folder, '.imageflow-write-' + randomUUID() + '.tmp');
    try {
      await writeFile(staging, canonicalJsonIndented({ ...mirror.rest, version: mirrorVersion, sources: entries }) + '\n', { flag: 'wx', mode: 0o644 });
      await rename(staging, join(folder, mirrorFile));
    } finally { await rm(staging, { force: true }); }
  }).catch((error) => console.warn('ImageFlow could not write the mirror of linked texts and files', error));
  writes.set(folder, task);
  void task.finally(() => { if (writes.get(folder) === task) writes.delete(folder); });
  return task;
}

/**
 * Writes the mirrors a sync took from a snapshot (`bytes` checked against each entry's digest by the caller), with
 * the snapshot's own entries, keys this version does not know included. The sync holds the book, so this writes
 * whoever asks, as `AssetFacts.adoptSynced` does. Returns the keys written.
 */
export function adoptMirrorEntries(folder: string, adopted: readonly { key: string; entry: MirrorEntry; bytes: Uint8Array }[]): Promise<string[]> {
  const written: string[] = [];
  const task = (writes.get(folder) ?? Promise.resolve()).then(async () => {
    const mirror = await readMirror(folder);
    if (mirror.newer || !adopted.length) return;
    const entries = { ...mirror.entries };
    for (const { key, entry, bytes } of adopted) {
      const relative = mirrorPath(key, entry.ext);
      // More than a mirror file may hold would never be read back (`readBytes`), and so be taken at every sync.
      if (!relative || bytes.byteLength > maximumFileBytes || digestOf(bytes) !== entry.digest || !await ownFolder(folder, relative, true)) continue;
      const target = join(folder, relative);
      const staging = join(dirname(target), '.imageflow-write-' + randomUUID() + '.tmp');
      try { await writeFile(staging, bytes, { flag: 'wx', mode: 0o644 }); await rename(staging, target); }
      finally { await rm(staging, { force: true }); }
      const old = entries[key] && entries[key].ext !== entry.ext ? mirrorPath(key, entries[key].ext) : undefined;
      if (old) await rm(join(folder, old), { force: true });
      entries[key] = entry; written.push(key);
    }
    if (!written.length) return;
    const staging = join(folder, '.imageflow-write-' + randomUUID() + '.tmp');
    try {
      await writeFile(staging, canonicalJsonIndented({ ...mirror.rest, version: mirrorVersion, sources: entries }) + '\n', { flag: 'wx', mode: 0o644 });
      await rename(staging, join(folder, mirrorFile));
    } finally { await rm(staging, { force: true }); }
  });
  const settled = task.catch(() => {});
  writes.set(folder, settled);
  void settled.finally(() => { if (writes.get(folder) === settled) writes.delete(folder); });
  return task.then(() => written);
}
export { mirrorFolder };
