import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createHash } from 'node:crypto';
import { mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { configureSourceStore, SourceStore } from '../desktop/source-store';
import { configureSourceAccess } from '../desktop/source-access';
import { configureRenditionCache } from '../desktop/rendition-cache';
import { configureProxyStore } from '../desktop/proxy-store';
import { AssetFacts } from '../desktop/asset-facts';
import { acquireProjectLock } from '../desktop/persistence';
import { importIntoProject, loadProject } from '../desktop/project';
import type { OpenProject } from '../desktop/project';
import { relinkFolder } from '../desktop/source-actions';
import { captureBookStateRevision } from '../desktop/revisions';
import { cloneFromRemote, describeSync, syncBook, uploadOriginals } from '../desktop/sync-engine';
import { memoryRemote, remoteTips } from '../desktop/sync-remote';
import type { StoreRemote } from '../desktop/sync-remote';
import { updateSyncState } from '../desktop/sync-pull';
import { contentBlobKey, newerStateBlob, stateBlobSchema } from '../src/sync-snapshot';
import type { StateBlob } from '../src/sync-snapshot';
import { mirrorAhead, mirrorWinner, snapshotMirror } from '../src/mirror';
import { printProblem, sourceEntries, sourceLinked } from '../src/source-locations';
import { copySample } from '../desktop/sample-book.mjs';
import './persistence-root';

// The mirror of linked texts and parameter files in sync (ADR 0015, section 1): on two Macs over a memory remote.

const sha = (bytes: Uint8Array | string) => createHash('sha256').update(bytes).digest('hex');
type Mac = { base: string; folder: string; cache: string; external: string };
async function world(t: { after: (fn: () => Promise<void>) => void }) {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'if-sync-mirror-')));
  t.after(async () => { await SourceStore.drain(); configureProxyStore(undefined); await rm(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 50 }); });
  const mac = async (name: string): Promise<Mac> => {
    const base = join(root, name);
    await mkdir(join(base, 'cache'), { recursive: true });
    await mkdir(join(base, 'external'), { recursive: true });
    return { base, folder: join(base, 'Book.imageflow'), cache: join(base, 'cache'), external: join(base, 'external') };
  };
  const a = await mac('desktop'), b = await mac('laptop');
  await copySample(resolve('sample/starter'), a.folder);
  return { root, a, b, remote: memoryRemote() as StoreRemote };
}
async function use(mac: Mac) {
  await SourceStore.drain();
  configureSourceStore(join(mac.base, 'source-cache'));
  configureSourceAccess(join(mac.base, 'source-access'));
  await configureRenditionCache(mac.cache, join(mac.base, 'renditions'));
  await configureProxyStore(join(mac.base, 'proxies'));
}
async function on<T>(mac: Mac, step: (book: OpenProject) => Promise<T>) {
  await use(mac);
  const release = await acquireProjectLock(mac.folder);
  try { return await step(await loadProject(mac.folder, mac.cache)); }
  finally { await AssetFacts.release(mac.folder); await SourceStore.drain(); await release(); }
}
const sync = async (mac: Mac, remote: StoreRemote) => {
  const outcome = await on(mac, (book) => syncBook({ remote, book }));
  const remoteId = await remote.remoteId();
  await updateSyncState(mac.folder, (state) => (state.remoteId || !state.lastSynced ? state : { ...state, remoteId }));
  await uploadOriginals({ folder: mac.folder, connect: async () => ({ remote, remoteId }) });
  return outcome;
};
const bookId = async (mac: Mac) => JSON.parse(await readFile(join(mac.folder, 'project.json'), 'utf8')).bookId as string;
const tip = async (remote: StoreRemote, mac: Mac) => (await remoteTips(remote, await bookId(mac)))[0];
const stateOf = async (remote: StoreRemote, mac: Mac): Promise<StateBlob> => {
  const header = await tip(remote, mac);
  return stateBlobSchema.parse(JSON.parse(Buffer.from((await remote.store.get(contentBlobKey(header.bookId, header.stateDigest)))!).toString('utf8')));
};
const commits = async (remote: StoreRemote) => (await remote.store.list('books/')).filter(({ key }) => key.includes('/snapshots/')).length;

/** Mac A links a text and a parameter file and syncs; Mac B downloads the book. */
async function linkedOnTwoMacs(t: { after: (fn: () => Promise<void>) => void }) {
  const w = await world(t);
  const text = join(w.a.external, 'story.md'), file = join(w.a.external, 'route.gpx');
  await writeFile(text, '# Story\n\nFirst edition.');
  await writeFile(file, '<gpx><trk/></gpx>');
  const keys = await on(w.a, async (book) => {
    let next = (await importIntoProject(book, { kind: 'markdown', mode: 'link' }, [text])).book;
    next = (await importIntoProject(next, { kind: 'file', mode: 'link', accept: ['.gpx'] }, [file])).book;
    const linked = sourceEntries(next).filter((entry) => entry.kind !== 'photo' && entry.linked);
    return { text: linked.find(({ kind }) => kind === 'markdown')!.key, file: linked.find(({ kind }) => kind === 'file')!.key };
  });
  assert.equal((await sync(w.a, w.remote)).action, 'initial-push');
  await use(w.b);
  await cloneFromRemote({ remote: w.remote, tip: await tip(w.remote, w.a), destination: w.b.folder, remoteId: await w.remote.remoteId() });
  return { ...w, text, file, keys, textId: keys.text.slice('markdown:'.length), fileId: keys.file.slice('file:'.length) };
}

test('a snapshot carries the mirror of linked texts and files, and a Mac that downloads the book shows and prints them', async (t) => {
  const w = await linkedOnTwoMacs(t);
  const blob = await stateOf(w.remote, w.a);
  assert.deepEqual(Object.keys(blob.mirror!).sort(), [w.keys.file, w.keys.text].sort());
  assert.deepEqual({ digest: blob.mirror![w.keys.text].digest, ext: blob.mirror![w.keys.text].ext }, { digest: sha('# Story\n\nFirst edition.'), ext: '.md' });
  // The mirrored bytes are content blobs of the book.
  for (const { digest } of Object.values(blob.mirror!)) assert.equal(sha((await w.remote.store.get(contentBlobKey(await bookId(w.a), digest)))!), digest);
  // A build from before the mirror takes such a snapshot for one a newer version wrote, and refuses it.
  const { mirror: _mirror, ...before } = stateBlobSchema.shape;
  assert.ok(!stateBlobSchema.omit({ mirror: true }).strict().safeParse(blob).success && Object.keys(before).length && newerStateBlob({ ...blob, later: 1 }));
  await on(w.b, async (book) => {
    assert.equal(book.texts[w.textId], '# Story\n\nFirst edition.');
    assert.equal(book.files[w.fileId].text, '<gpx><trk/></gpx>');
    assert.equal(book.files[w.fileId].problem, undefined);
    for (const key of [w.keys.text, w.keys.file]) {
      assert.deepEqual({ away: book.sources![key].away, state: book.sources![key].state }, { away: 'mirror', state: 'unapproved' });
      assert.equal(printProblem(book.sources![key]), undefined);
    }
    assert.equal(book.sources![w.keys.text].mirrored, blob.mirror![w.keys.text].observed);
  });
  // The mirror is no part of the book state: a Mac that only took it has nothing to send.
  const count = await commits(w.remote);
  assert.deepEqual([(await sync(w.b, w.remote)).action, (await sync(w.a, w.remote)).action], ['in-sync', 'in-sync']);
  assert.equal(await commits(w.remote), count);
});

test('an edit of a linked original goes up by itself and reaches a Mac without it, with no commit after', async (t) => {
  const w = await linkedOnTwoMacs(t);
  const revision = await captureBookStateRevision(w.a.folder);
  await writeFile(w.text, '# Story\n\nSecond edition.');
  // The book is loaded again when its linked text changes, which mirrors it; the status then counts it as ahead, so
  // the book pushes by itself.
  await on(w.a, async () => {});
  await use(w.a);
  assert.equal((await describeSync(w.a.folder, w.remote)).state, 'ahead');
  const pushed = await sync(w.a, w.remote);
  assert.deepEqual([pushed.action, pushed.pushed.length], ['push', 1]);
  assert.equal((await describeSync(w.a.folder, w.remote)).state, 'in-sync');
  // The book state did not change: only the mirror did.
  assert.equal(await captureBookStateRevision(w.a.folder), revision);
  assert.equal((await tip(w.remote, w.a)).bookStateRevision, revision);
  assert.equal((await stateOf(w.remote, w.a)).mirror![w.keys.text].digest, sha('# Story\n\nSecond edition.'));
  const pulled = await sync(w.b, w.remote);
  assert.equal(pulled.changed, true);
  assert.deepEqual(pulled.pushed, []);
  await on(w.b, async (book) => { assert.equal(book.texts[w.textId], '# Story\n\nSecond edition.'); });
  const count = await commits(w.remote);
  for (const mac of [w.a, w.b, w.a]) assert.deepEqual((await sync(mac, w.remote)).pushed, []);
  assert.equal(await commits(w.remote), count);
});

test('Locate Folder finds a synced text and file by name and mirrored content, and two Macs whose originals differ do not push in turn', async (t) => {
  const w = await linkedOnTwoMacs(t);
  // The same files on Mac B, elsewhere, with a same-named file of other content beside them.
  await mkdir(join(w.b.external, 'notes')); await mkdir(join(w.b.external, 'other'));
  await writeFile(join(w.b.external, 'notes', 'story.md'), '# Story\n\nFirst edition.');
  await writeFile(join(w.b.external, 'notes', 'route.gpx'), '<gpx><trk/></gpx>');
  await writeFile(join(w.b.external, 'other', 'story.md'), '# Another story');
  await on(w.b, async (book) => {
    const located = await relinkFolder(book, w.b.external);
    assert.deepEqual([located.repaired, located.ambiguous], [2, []]);
    assert.ok(sourceLinked(located.book.project.texts[w.textId]));
    assert.deepEqual([w.keys.text, w.keys.file].map((key) => located.book.sources![key].state), ['available', 'available']);
  });
  const count = await commits(w.remote);
  assert.deepEqual((await sync(w.b, w.remote)).pushed, []);
  // Mac B's original changes: its later reading goes up.
  await writeFile(join(w.b.external, 'notes', 'story.md'), '# Story\n\nEdited on the laptop.');
  assert.equal((await sync(w.b, w.remote)).pushed.length, 1);
  assert.equal((await stateOf(w.remote, w.a)).mirror![w.keys.text].digest, sha('# Story\n\nEdited on the laptop.'));
  // Mac A reads its own original, which differs: it keeps its reading and sends nothing back, however often both sync.
  for (const mac of [w.a, w.b, w.a, w.b]) assert.deepEqual((await sync(mac, w.remote)).pushed, []);
  assert.equal(await commits(w.remote), count + 1);
  await on(w.a, async (book) => { assert.equal(book.texts[w.textId], '# Story\n\nFirst edition.'); });
  assert.equal(await readFile(join(w.a.folder, 'mirror/texts', w.textId + '.md'), 'utf8'), '# Story\n\nFirst edition.');
});

test('a book without linked texts or files syncs without a mirror, as a build from before it reads', async (t) => {
  const w = await world(t);
  await sync(w.a, w.remote);
  assert.ok(!('mirror' in await stateOf(w.remote, w.a)));
});

test('the mirror of one source resolves by the later reading, the snapshot’s on a tie', () => {
  const entry = (digest: string, observed: string) => ({ digest: digest.repeat(64), ext: '.md', observed });
  const older = entry('a', '2026-12-01T10:00:00.000Z'), later = entry('b', '2026-12-02T10:00:00.000Z'), tied = entry('c', '2026-12-01T10:00:00.000Z');
  assert.equal(mirrorWinner(later, older), 'local');
  assert.equal(mirrorWinner(older, later), 'remote');
  assert.equal(mirrorWinner(older, tied), 'remote');
  assert.equal(mirrorWinner(older, { ...older, observed: later.observed }), undefined);
  assert.equal(mirrorWinner(older, undefined), 'local');
  assert.equal(mirrorWinner(undefined, older), 'remote');
  assert.ok(mirrorAhead({ 'markdown:a': later }, { 'markdown:a': older }) && mirrorAhead({ 'markdown:a': older }, undefined));
  assert.ok(!mirrorAhead({ 'markdown:a': older }, { 'markdown:a': later }) && !mirrorAhead({}, { 'markdown:a': later }));
  // A snapshot keeps the entry of a source this Mac has no reading of, and drops that of one that is no longer linked.
  assert.deepEqual(snapshotMirror(['markdown:a', 'file:b'], { 'markdown:a': later }, { 'markdown:a': older, 'file:b': older, 'file:gone': older }), { 'markdown:a': later, 'file:b': older });
  assert.equal(snapshotMirror([], { 'markdown:a': later }, { 'markdown:a': older }), undefined);
});
