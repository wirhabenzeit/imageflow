import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createHash } from 'node:crypto';
import { chmod, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { configureSourceStore, SourceStore } from '../desktop/source-store';
import { chosenFolders, configureSourceAccess } from '../desktop/source-access';
import { configureRenditionCache } from '../desktop/rendition-cache';
import { configureProxyStore } from '../desktop/proxy-store';
import { AssetFacts } from '../desktop/asset-facts';
import { acquireProjectLock } from '../desktop/persistence';
import { importIntoProject, loadProject } from '../desktop/project';
import type { OpenProject } from '../desktop/project';
import { collectSources, locateInChosenFolders, relinkFolder } from '../desktop/source-actions';
import { captureBookStateRevision } from '../desktop/revisions';
import { cloneFromRemote, describeLocalChange, describeSync, mirrorEditedSinceSync, syncBook, uploadOriginals } from '../desktop/sync-engine';
import { memoryRemote, remoteTips } from '../desktop/sync-remote';
import type { StoreRemote } from '../desktop/sync-remote';
import { updateSyncState } from '../desktop/sync-pull';
import { contentBlobKey, newerStateBlob, stateBlobSchema } from '../src/sync-snapshot';
import type { StateBlob } from '../src/sync-snapshot';
import { mirrorAhead, mirrorKey, mirrorWinner, snapshotMirror } from '../src/mirror';
import { printProblem, sourceEntries, sourceLinked } from '../src/source-locations';
import { copyLeanStarter } from './lean-starter';
import './persistence-root';
import { nightly } from './nightly';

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
  await copyLeanStarter(a.folder);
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

test('an edit of a linked original goes up by itself and reaches a Mac without it, with no commit after', nightly, async (t) => {
  const w = await linkedOnTwoMacs(t);
  const revision = await captureBookStateRevision(w.a.folder);
  await use(w.a);
  const before = await describeSync(w.a.folder, w.remote);
  assert.deepEqual([before.state, await mirrorEditedSinceSync(w.a.folder)], ['in-sync', false]);
  await writeFile(w.text, '# Story\n\nSecond edition.');
  // The book is loaded again when its linked text changes, which mirrors it. From the book alone that counts as edited
  // since the sync, which is what the push after an idle wait and the one at close ask, and what the status shows
  // without reading the remote; the status read from the remote says the same.
  await on(w.a, async () => {});
  await use(w.a);
  assert.equal(await mirrorEditedSinceSync(w.a.folder), true);
  assert.equal((await describeLocalChange(w.a.folder, before)).state, 'ahead');
  // A remote that moved meanwhile is pulled first: a reading to send never makes the book diverge.
  assert.equal((await describeLocalChange(w.a.folder, { ...before, remote: 'moved' })).state, 'behind');
  assert.equal((await describeSync(w.a.folder, w.remote)).state, 'ahead');
  const pushed = await sync(w.a, w.remote);
  assert.deepEqual([pushed.action, pushed.pushed.length], ['push', 1]);
  assert.equal((await describeSync(w.a.folder, w.remote)).state, 'in-sync');
  assert.equal(await mirrorEditedSinceSync(w.a.folder), false);
  assert.equal((await describeLocalChange(w.a.folder, before)).state, 'in-sync');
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

test('Locate Folder finds a synced text and file by name and mirrored content, and two Macs whose originals differ do not push in turn', nightly, async (t) => {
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

test('a Mac that lost its original takes a later reading and keeps it over what its own cache holds', async (t) => {
  const w = await linkedOnTwoMacs(t);
  // Mac B has the same note in its own folder, reads it, and then loses it: its source cache holds the first edition.
  const own = join(w.b.external, 'story.md');
  await writeFile(own, '# Story\n\nFirst edition.');
  await writeFile(join(w.b.external, 'route.gpx'), '<gpx><trk/></gpx>');
  await on(w.b, async (book) => { assert.equal((await relinkFolder(book, w.b.external)).repaired, 2); });
  await sync(w.b, w.remote);
  await rm(own);
  await writeFile(w.text, '# Story\n\nSecond edition.');
  assert.equal((await sync(w.a, w.remote)).pushed.length, 1);
  assert.equal((await sync(w.b, w.remote)).changed, true);
  // Loading the book again does not put the cached first edition back, so the next syncs find nothing to do.
  await on(w.b, async (book) => { assert.equal(book.texts[w.textId], '# Story\n\nSecond edition.'); });
  const count = await commits(w.remote);
  for (let i = 0; i < 2; i++) {
    const again = await sync(w.b, w.remote);
    assert.deepEqual([again.changed, again.pushed], [false, []]);
    await on(w.b, async (book) => { assert.equal(book.texts[w.textId], '# Story\n\nSecond edition.'); });
  }
  assert.equal(await commits(w.remote), count);
});

test('Locate Folder finds a moved text by the later reading its mirror holds, over an older one this Mac cached', nightly, async (t) => {
  const w = await linkedOnTwoMacs(t);
  // Mac B reads the note in its own folder: its source cache holds the first edition.
  const own = join(w.b.external, 'story.md');
  await writeFile(own, '# Story\n\nFirst edition.');
  await writeFile(join(w.b.external, 'route.gpx'), '<gpx><trk/></gpx>');
  await on(w.b, async (book) => { assert.equal((await relinkFolder(book, w.b.external)).repaired, 2); });
  await sync(w.b, w.remote);
  // The note moves to another folder and is edited there; the edit reaches Mac B's mirror through Mac A.
  const moved = join(w.b.external, 'vault');
  await mkdir(moved);
  await rm(own);
  await writeFile(join(moved, 'story.md'), '# Story\n\nSecond edition.');
  await writeFile(w.text, '# Story\n\nSecond edition.');
  assert.equal((await sync(w.a, w.remote)).pushed.length, 1);
  assert.equal((await sync(w.b, w.remote)).changed, true);
  await on(w.b, async (book) => {
    assert.notEqual(book.sources![w.keys.text].state, 'available');
    const located = await relinkFolder(book, moved);
    assert.deepEqual([located.repaired, located.ambiguous], [1, []]);
    assert.equal(located.book.sources![w.keys.text].state, 'available');
    assert.deepEqual(located.book.project.texts[w.textId], { path: join(moved, 'story.md'), linked: true });
  });
});

test('a pulled book that no longer links a text sends nothing for it', nightly, async (t) => {
  const w = await linkedOnTwoMacs(t);
  // Mac B copies the text into the book, from its mirror, and syncs; Mac A still reads the original.
  await on(w.b, async (book) => { await collectSources(book, [w.keys.text]); });
  assert.equal((await sync(w.b, w.remote)).pushed.length, 1);
  const count = await commits(w.remote);
  const pulled = await sync(w.a, w.remote);
  assert.deepEqual([pulled.action, pulled.pushed], ['fast-forward', []]);
  assert.equal(await commits(w.remote), count);
  assert.deepEqual(Object.keys((await stateOf(w.remote, w.a)).mirror!), [w.keys.file]);
});

test('Locate Folder approves a synced parameter file that is at its recorded place on this Mac', nightly, async (t) => {
  const w = await linkedOnTwoMacs(t);
  // The laptop was never asked about the file, and has it where the book says: the folder is chosen, nothing is searched.
  await on(w.b, async (book) => {
    assert.equal(book.sources![w.keys.file].state, 'unapproved');
    const located = await relinkFolder(book, w.a.external);
    assert.deepEqual([w.keys.text, w.keys.file].map((key) => located.book.sources![key].state), ['available', 'available']);
  });
});

/** Mac A links one more text from its folder, and syncs. */
async function linkMore(w: Awaited<ReturnType<typeof linkedOnTwoMacs>>, name: string, content: string) {
  const path = join(w.a.external, name);
  await writeFile(path, content);
  const key = await on(w.a, async (book) => {
    const before = new Set(sourceEntries(book).map(({ key }) => key));
    const next = (await importIntoProject(book, { kind: 'markdown', mode: 'link' }, [path])).book;
    return sourceEntries(next).find(({ key }) => !before.has(key))!.key;
  });
  assert.equal((await sync(w.a, w.remote)).pushed.length, 1);
  return key;
}

test('a text linked later from a folder chosen with Locate Folder links by itself after sync, and neither Mac pushes for it', nightly, async (t) => {
  const w = await linkedOnTwoMacs(t);
  // Mac B's vault holds the note and file the book links and, already, the second note Mac A links later.
  const vault = join(w.b.external, 'vault');
  await mkdir(join(vault, 'drafts'), { recursive: true });
  await writeFile(join(vault, 'story.md'), '# Story\n\nFirst edition.');
  await writeFile(join(vault, 'route.gpx'), '<gpx><trk/></gpx>');
  await writeFile(join(vault, 'drafts', 'second.md'), '# Second\n\nA later note.');
  await on(w.b, async (book) => { assert.equal((await relinkFolder(book, vault)).repaired, 2); });
  assert.deepEqual(await (async () => { await use(w.b); return chosenFolders(w.b.folder); })(), [vault]);
  assert.deepEqual((await sync(w.b, w.remote)).pushed, []);
  const second = await linkMore(w, 'second.md', '# Second\n\nA later note.');
  const pulled = await sync(w.b, w.remote);
  assert.deepEqual([pulled.changed, pulled.pushed], [true, []]);
  const revision = await captureBookStateRevision(w.b.folder);
  await on(w.b, async (book) => {
    // As the pull left it: shown from the book's copy, and not readable at a path here.
    assert.deepEqual({ away: book.sources![second].away, state: book.sources![second].state }, { away: 'mirror', state: 'unapproved' });
    const found = await locateInChosenFolders(book);
    assert.deepEqual([found.located, found.looked, found.searched], [[second], [], [vault]]);
    assert.equal(found.book.sources![second].state, 'available');
    assert.deepEqual(found.book.project.texts[second.slice('markdown:'.length)], { path: join(vault, 'drafts', 'second.md'), linked: true });
    // Nothing more to look for: a second look searches nothing.
    assert.deepEqual((await locateInChosenFolders(found.book)).searched, []);
  });
  // Locating changed where this Mac reads the text, not the book: no commit and no push, however often both sync.
  assert.equal(await captureBookStateRevision(w.b.folder), revision);
  await use(w.b);
  assert.equal(await mirrorEditedSinceSync(w.b.folder), false);
  const count = await commits(w.remote);
  for (const mac of [w.b, w.a, w.b, w.a]) assert.deepEqual((await sync(mac, w.remote)).pushed, []);
  assert.equal(await commits(w.remote), count);
  // An edit in the vault now reaches Mac A, as the reading of a located text does.
  await writeFile(join(vault, 'drafts', 'second.md'), '# Second\n\nEdited in the vault.');
  assert.equal((await sync(w.b, w.remote)).pushed.length, 1);
  assert.equal((await stateOf(w.remote, w.a)).mirror![second].digest, sha('# Second\n\nEdited in the vault.'));
});

test('a chosen folder links no file of other content, none of two matches, and a folder that is gone is skipped and kept', nightly, async (t) => {
  const w = await linkedOnTwoMacs(t);
  const vault = join(w.b.external, 'vault'), gone = join(w.b.external, 'drive');
  await mkdir(join(vault, 'a'), { recursive: true }); await mkdir(join(vault, 'b')); await mkdir(gone);
  await writeFile(join(vault, 'other.md'), '# Not the same note');
  await writeFile(join(vault, 'a', 'twin.md'), '# Twin'); await writeFile(join(vault, 'b', 'twin.md'), '# Twin');
  // A folder inside that cannot be read is passed over, and does not end the search of the rest.
  await mkdir(join(vault, 'locked'));
  await chmod(join(vault, 'locked'), 0o000);
  t.after(() => chmod(join(vault, 'locked'), 0o700).catch(() => {}));
  await on(w.b, async (book) => {
    assert.equal((await relinkFolder(book, vault)).repaired, 0);
    assert.equal((await relinkFolder(book, gone)).repaired, 0);
  });
  await rm(gone, { recursive: true });
  const other = await linkMore(w, 'other.md', '# Other');
  const twin = await linkMore(w, 'twin.md', '# Twin');
  await sync(w.b, w.remote);
  const looked = await on(w.b, async (book) => {
    const found = await locateInChosenFolders(book);
    assert.deepEqual(found.located, []);
    assert.deepEqual(found.searched, [vault]);
    for (const key of [other, twin]) {
      assert.ok(found.looked.includes(key));
      assert.equal(found.book.sources![key].state, 'unapproved');
    }
    // The caller remembers what it looked for: the same sources again search nothing.
    assert.deepEqual((await locateInChosenFolders(book, new Set(found.looked), found.present)).searched, []);
    // The drive is back with the note on it: every source still away is looked for again, and that one is found.
    await mkdir(gone);
    await writeFile(join(gone, 'other.md'), '# Other');
    const back = await locateInChosenFolders(book, new Set(found.looked), found.present);
    assert.deepEqual([back.located, back.book.sources![other].state], [[other], 'available']);
    assert.ok(back.looked.includes(twin) && !back.looked.includes(other));
    return found.looked;
  });
  assert.ok(looked.length >= 2);
  await use(w.b);
  assert.deepEqual((await chosenFolders(w.b.folder)).sort(), [gone, vault].sort());
  // A folder chosen again counts as chosen now: it is the last to be forgotten.
  await on(w.b, async (book) => { await relinkFolder(book, vault); });
  await use(w.b);
  assert.equal((await chosenFolders(w.b.folder)).at(-1), vault);
});

test('a book whose linked sources are all available searches no chosen folder', nightly, async (t) => {
  const w = await linkedOnTwoMacs(t);
  await on(w.a, async (book) => {
    await relinkFolder(book, w.a.external);
    assert.deepEqual(await chosenFolders(book.folder), [w.a.external]);
    const found = await locateInChosenFolders(book);
    assert.deepEqual([found.located, found.looked, found.searched], [[], [], []]);
    assert.equal(found.book, book);
  });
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
  // A reading of a source the compared book no longer links is not ahead.
  assert.ok(mirrorAhead({ 'markdown:a': later }, undefined, ['markdown:a']) && !mirrorAhead({ 'markdown:a': later }, undefined, ['file:b']));
  // A snapshot names only sources that have a mirror file: the key of an ID that is no file name is refused.
  assert.ok(mirrorKey.test('markdown:tx-1.a') && mirrorKey.test('file:a') && !mirrorKey.test('markdown:a.') && !mirrorKey.test('photo:a') && !mirrorKey.test('file:' + 'a'.repeat(129)));
  // A snapshot keeps the entry of a source this Mac has no reading of, and drops that of one that is no longer linked.
  assert.deepEqual(snapshotMirror(['markdown:a', 'file:b'], { 'markdown:a': later }, { 'markdown:a': older, 'file:b': older, 'file:gone': older }), { 'markdown:a': later, 'file:b': older });
  assert.equal(snapshotMirror([], { 'markdown:a': later }, { 'markdown:a': older }), undefined);
});
