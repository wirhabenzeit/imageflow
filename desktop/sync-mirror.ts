import { mirrorWinner } from '../src/mirror';
import type { MirrorEntry } from '../src/mirror';
import type { Project } from '../src/project';
import { sourceEntries } from '../src/source-locations';
import type { FileSourceEntry } from '../src/source-locations';
import { contentBlobKey } from '../src/sync-snapshot';
import { createHash } from 'node:crypto';
import { adoptMirrorEntries, mirrored, readMirror, updateMirror } from './mirror';
import type { MirrorSource } from './mirror';
import { mirrorExtension } from '../src/mirror';
import { observeFile } from './providers/files';
import { SourceStore } from './source-store';
import type { SyncRemote } from './sync-remote';

/**
 * The mirror of linked texts and parameter files in sync (ADR 0015, section 1). A snapshot carries the mirror map of
 * its time, and the mirrored bytes are content blobs of the book. The mirror resolves per source (`mirrorWinner`) and
 * never makes a book diverge: it is outside the book-state revision, as photo facts are.
 */
const sha = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex');
const linkedSources = (project: Project) => sourceEntries({ project, photoIndex: {} })
  .filter((source): source is FileSourceEntry => source.kind !== 'photo' && source.linked);

/** The keys of the book's linked texts and files. */
export const mirrorKeys = (project: Project) => linkedSources(project).map(({ key }) => key);

/**
 * This Mac's mirror of the book's linked texts and files, brought up to date first with every original it can read
 * now: a push right after an edit of a linked text then carries that edit. Only entries whose file has the recorded
 * bytes are returned.
 */
export async function localMirror(root: string, cache: string, project: Project): Promise<Record<string, MirrorEntry>> {
  const sources = linkedSources(project);
  if (!sources.length) return {};
  const store = await SourceStore.forBook(root, cache);
  const read: MirrorSource[] = [];
  for (const source of sources) {
    const ext = mirrorExtension(source.kind as 'markdown' | 'file', source.path);
    const { status, stored } = await store.resolve(root, source);
    if (ext !== undefined && status.state === 'available' && stored?.digest) read.push({ key: source.key, ext, digest: stored.digest, snapshot: stored.snapshot });
  }
  await store.settled();
  await updateMirror(root, read, new Set(sources.map(({ key }) => key)));
  const mirror = await readMirror(root);
  const entries: Record<string, MirrorEntry> = {};
  for (const { key } of sources) {
    const copy = await mirrored(root, mirror, key);
    if (copy) entries[key] = copy.entry;
  }
  return entries;
}

/**
 * Sends the mirrored bytes a snapshot names that the remote lacks and this Mac has. An entry carried forward from the
 * snapshot before, whose bytes are not here, is on the remote already. Returns the keys of this Mac's own readings
 * (`local`, what `localMirror` returned) whose bytes are neither on the remote nor here any more: the mirror changed
 * during the sync, and a snapshot must not name them.
 */
export async function uploadMirror(remote: SyncRemote, bookId: string, root: string, entries: Readonly<Record<string, MirrorEntry>>,
  local: Readonly<Record<string, MirrorEntry>>, signal?: AbortSignal): Promise<string[]> {
  const mirror = await readMirror(root);
  const lost: string[] = [];
  for (const [key, entry] of Object.entries(entries)) {
    signal?.throwIfAborted();
    const blob = contentBlobKey(bookId, entry.digest);
    if (await remote.listsBlob(blob)) continue;
    const copy = await mirrored(root, mirror, key);
    if (copy && copy.entry.digest === entry.digest) await remote.putBlob(blob, copy.bytes, { sha256: entry.digest });
    else if (local[key]?.digest === entry.digest) lost.push(key);
  }
  return lost;
}

/**
 * Takes from a snapshot the mirror of every linked text and file whose original this Mac cannot read and for which the
 * snapshot's reading wins (`mirrorWinner`), or all of those it cannot read with `always` (a book as it was at that
 * snapshot). A Mac that reads an original keeps its own reading of it, whatever the snapshot has. Returns whether a
 * mirror changed, so the book is loaded again. A mirror whose bytes have not arrived on the remote yet is left for
 * the next sync.
 */
export async function adoptMirror(root: string, remote: SyncRemote, bookId: string, project: Project, snapshot: Readonly<Record<string, MirrorEntry>> | undefined,
  options: { signal?: AbortSignal; always?: boolean } = {}): Promise<boolean> {
  if (!snapshot) return false;
  const mirror = await readMirror(root);
  const adopted: { key: string; entry: MirrorEntry; bytes: Uint8Array }[] = [];
  for (const source of linkedSources(project)) {
    const entry = snapshot[source.key];
    if (!entry) continue;
    const here = (await mirrored(root, mirror, source.key))?.entry;
    if (here?.digest === entry.digest) continue;
    if (!options.always && mirrorWinner(here, entry) !== 'remote') continue;
    if ((await observeFile(root, source)).state === 'available') continue;
    options.signal?.throwIfAborted();
    const bytes = await remote.getBlob(contentBlobKey(bookId, entry.digest), { signal: options.signal });
    if (bytes && sha(bytes) === entry.digest) adopted.push({ key: source.key, entry, bytes });
  }
  return (await adoptMirrorEntries(root, adopted)).length > 0;
}
