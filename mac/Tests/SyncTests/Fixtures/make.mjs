// A sync folder written by the Electron app's own code (desktop/sync-remote.ts over desktop/sync-store-folder.ts), and what that code reads in one.
// The tests of mac/Sources/Sync compare it with what Swift reads.
//   node make.mjs                      writes remote/ and golden.json, which are committed; the same each time
//   node make.mjs describe <folder>    prints what the Electron app reads there
//   node make.mjs continue <folder>    adds a commit to each book there, deletes the last book, and prints the same
// It needs the repository's node_modules.
import { createHash } from 'node:crypto';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { build } from 'esbuild';

const here = dirname(fileURLToPath(import.meta.url));
const root = join(here, '../../../..');
await mkdir(join(root, '.build'), { recursive: true });
const out = await mkdtemp(join(root, '.build', 'sync-'));
let app;
try {
  await build({ stdin: { resolveDir: root, contents: `
    export { remoteBooks, remoteCommits } from './desktop/sync-remote';
    export { folderRemote } from './desktop/sync-store-folder';
    export * from './src/sync-snapshot';
    export { canonicalJson } from './src/canonical-json';` },
    bundle: true, platform: 'node', format: 'esm', packages: 'external', outfile: join(out, 'app.mjs'), logLevel: 'error' });
  app = await import(pathToFileURL(join(out, 'app.mjs')));
} finally { await rm(out, { recursive: true, force: true }); }

const bytes = (text) => new TextEncoder().encode(text);
const sha = (value) => createHash('sha256').update(value).digest('hex');
/** Undefined becomes null, so both sides have the same keys. */
const orNewer = (read) => read().then((value) => value ?? null, (error) => { if (error.name === 'NewerSyncFormatError') return 'newer'; throw error; });

async function describe(folder) {
  const remote = app.folderRemote(folder);
  const books = {};
  for (const { bookId, deleted, newer } of await remote.listBooks()) {
    const objects = await remote.listBook(bookId);
    const blobs = {};
    for (const { key } of objects) if (app.blobKeyPattern.test(key)) blobs[key] = sha(await remote.getBlob(key));
    books[bookId] = { state: newer ? 'newer' : deleted ? 'deleted' : 'synced', commits: await orNewer(() => app.remoteCommits(remote, bookId)), blobs, usage: await remote.usage(bookId),
      objects: objects.map(({ key, size }) => key + ' ' + size), tombstone: await orNewer(() => remote.bookTombstone(bookId, { fresh: true })), marker: await orNewer(() => remote.deletionMarker(bookId)) };
  }
  return { remoteId: await remote.remoteId(), books,
    library: (await app.remoteBooks(remote)).map(({ bookId, tips, title, updatedAt }) => ({ bookId, tips: tips.map((tip) => tip.commitId), title, updatedAt })) };
}

const id = (kind, number) => `${kind.repeat(8)}-0000-4000-8000-${String(number).padStart(12, '0')}`;
async function commit(remote, bookId, commitId, parents, { state = 'state of ' + commitId, title = 'Coast', createdAt, ...more }) {
  const snapshot = bytes(state);
  const stateDigest = sha(snapshot);
  await remote.putCommit({ version: app.commitHeaderVersion, commitId, bookId, parents, bookStateRevision: sha('revision of ' + state), createdAt, title, stateDigest, ...more },
    { state: { key: app.contentBlobKey(bookId, stateDigest), bytes: snapshot, sha256: stateDigest } });
}

async function make(folder) {
  await rm(folder, { recursive: true, force: true });
  const remote = app.folderRemote(folder);
  const raw = (key, text) => remote.store.putIfAbsent(key, bytes(text));
  // As `remoteId` writes it, but for the UUID, which would be another each time.
  await raw(app.remoteIdentityKey, app.canonicalJson(app.remoteIdentitySchema.parse({ version: 1, remoteId: id('a', 1) })) + '\n');

  // A book with a fork, every kind of blob, and what a sync service and a stopped copy leave.
  const coast = id('b', 1);
  const [first, second, mine, theirs] = [1, 2, 3, 4].map((number) => id('c', number));
  const cover = bytes('a cover');
  await remote.putBlob(app.coverBlobKey(coast, sha(cover)), cover);
  await commit(remote, coast, first, [], { createdAt: '2026-11-23T10:00:00.000Z' });
  await commit(remote, coast, second, [first], { createdAt: '2026-11-23T11:00:00Z', title: 'Küste \u{1F30A} "Nord" \\ \u2028\n/', coverDigest: sha(cover) });
  await commit(remote, coast, mine, [second], { createdAt: '2026-11-24T10:00:00.000Z', title: 'Coast, mine' });
  // Cut after 400 code units, which leaves half of the emoji.
  await commit(remote, coast, theirs, [second], { createdAt: '2026-11-24T10:00:00.500Z', title: ('x'.repeat(399) + '\u{1F30A}').slice(0, 400) });
  const original = bytes('an original');
  await remote.putBlob(app.originalBlobKey(coast, sha(original), '.jpg'), original);
  await remote.putBlob(app.proxyBlobKey(coast, sha(original), '.jpg'), bytes('its preview'));
  await remote.putBlob(app.contentBlobKey(coast, sha('')), bytes(''));
  const copy = await remote.store.get(app.commitKey(coast, second));
  await remote.store.putIfAbsent(app.snapshotsPrefix(coast) + second + ' (1).json', copy);
  await remote.store.putIfAbsent(app.commitKey(coast, id('c', 9)), copy.slice(0, 100));
  // The layout before books had a prefix each: no commit to this version.
  await raw(app.commitKey(coast, id('c', 8)), app.canonicalJson({ ...JSON.parse(new TextDecoder().decode(copy)), commitId: id('c', 8), version: 1 }) + '\n');

  // One that was merged, in which the tip has two parents.
  const merged = id('b', 2);
  await commit(remote, merged, id('d', 1), [], { createdAt: '2026-11-20T10:00:00.000Z', title: 'Alps' });
  await commit(remote, merged, id('d', 2), [id('d', 1)], { createdAt: '2026-11-21T10:00:00.000Z', title: 'Alps' });
  await commit(remote, merged, id('d', 3), [id('d', 1)], { createdAt: '2026-11-22T10:00:00.000Z', title: 'Alps' });
  await commit(remote, merged, id('d', 4), [id('d', 2), id('d', 3)], { createdAt: '2026-11-25T10:00:00.000Z', title: 'Alps' });

  // Deleted from sync; and one whose deletion stopped after the marker, which is not deleted.
  await commit(remote, id('b', 3), id('e', 1), [], { createdAt: '2026-11-20T10:00:00.000Z', title: 'Gone' });
  await remote.deleteBook(id('b', 3), new Date('2026-11-26T10:00:00.007Z'));
  await commit(remote, id('b', 4), id('e', 2), [], { createdAt: '2026-11-19T10:00:00.000Z', title: 'Half deleted' });
  await raw(app.deletedMarkerKey(id('b', 4)), app.canonicalJson({ version: 1, bookId: id('b', 4), deletedAt: '2026-11-26T11:00:00.000Z' }) + '\n');

  // Synced, and deleted, by a newer ImageFlow.
  await commit(remote, id('b', 5), id('f', 1), [], { createdAt: '2026-11-20T10:00:00.000Z', title: 'Newer' });
  await raw(app.commitKey(id('b', 5), id('f', 2)), app.canonicalJson({ ...JSON.parse(new TextDecoder().decode(copy)), bookId: id('b', 5), commitId: id('f', 2), mood: 'new' }) + '\n');
  for (const key of [app.tombstoneKey(id('b', 6)), app.deletedMarkerKey(id('b', 6))]) await raw(key, app.canonicalJson({ version: 2, bookId: id('b', 6), deletedAt: '2026-11-26T10:00:00.000Z' }) + '\n');
}

const [mode, folder] = process.argv.slice(2);
if (!mode) {
  await make(join(here, 'remote'));
  await writeFile(join(here, 'golden.json'), JSON.stringify(await describe(join(here, 'remote')), null, 1) + '\n');
} else {
  if (mode === 'continue') {
    const remote = app.folderRemote(folder);
    const books = (await app.remoteBooks(remote)).filter(({ tips }) => tips.length);
    for (const [index, { bookId, tips }] of books.entries())
      await commit(remote, bookId, id('9', index + 1), tips.map((tip) => tip.commitId), { createdAt: '2026-12-01T10:00:0' + index + '.000Z', title: 'From Electron ' + index });
    await remote.deleteBook(books.at(-1).bookId, new Date('2026-12-02T10:00:00.000Z'));
  }
  console.log(JSON.stringify(await describe(folder)));
}
