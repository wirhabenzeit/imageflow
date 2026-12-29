import assert from 'node:assert/strict';
import { fork, spawnSync } from 'node:child_process';
import type { ChildProcess } from 'node:child_process';
import fs, { lstat, mkdir, mkdtemp, readdir, readFile, realpath, rm, stat, symlink, utimes, writeFile } from 'node:fs/promises';
import { syncBuiltinESMExports } from 'node:module';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { randomUUID } from 'node:crypto';
import { test } from 'node:test';
import { build } from 'esbuild';
import sharp from 'sharp';
import { acquireProjectLock, acquireRecordedLockAlone, beginImport, CommittedProjectSaveError, configurePersistence } from '../desktop/persistence';
import { createLockOwner } from '../desktop/lock-owner';
import { sourceBookKey } from '../desktop/source-identity';
import { importIntoProject, loadProject } from '../desktop/project';
import { persistenceRoot } from './persistence-root';

// Two crashes: a kill while the writer lock is being taken left its gate
// behind for good, and a kill during an import left copies in photos/ that nothing refers to.
const nightly = { skip: process.env.IMAGEFLOW_TEST_FULL === '1' ? false : 'runs in the nightly suite' };

const project = {
  schemaVersion: 1, title: 'Before', template: { id: 'test', version: '1' }, params: {}, texts: {}, files: {},
  spreads: [{ id: 'one', definition: 'photo', params: {}, boxes: {}, elements: {} }],
};

async function fixture() {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-crash-safe-')));
  const folder = join(root, 'Book');
  await mkdir(join(folder, 'template'), { recursive: true });
  await writeFile(join(folder, 'template/index.tsx'), 'export default {};\n');
  await writeFile(join(folder, 'project.json'), JSON.stringify(project));
  await writeFile(join(folder, 'photos.json'), '{}');
  return { root, folder, cache: join(root, 'cache') };
}

const state = async (folder: string) => join(persistenceRoot, await sourceBookKey(folder));
const gatePath = async (folder: string) => join(await state(folder), 'writer-lock-acquire');
const deadGates = async (folder: string) => (await readdir(await state(folder))).filter((name) => name.startsWith('writer-lock-acquire-dead-'));
type Lock = Awaited<ReturnType<typeof acquireProjectLock>>;
const fulfilled = (claims: PromiseSettledResult<Lock>[]) => claims.filter((claim): claim is PromiseFulfilledResult<Lock> => claim.status === 'fulfilled');

async function exited(child: ChildProcess) {
  if (child.exitCode !== null || child.signalCode !== null) return child.signalCode;
  return new Promise<NodeJS.Signals | null>((resolve) => child.once('exit', (_code, signal) => resolve(signal)));
}

// Replaces fs.open (which the persistence code reaches through its named import) while `run` goes.
async function withOpen(replacement: (open: typeof fs.open) => typeof fs.open, run: () => Promise<void>) {
  const open = fs.open;
  fs.open = replacement(open);
  syncBuiltinESMExports();
  try { await run(); } finally { fs.open = open; syncBuiltinESMExports(); }
}

// --- Fix 1: the acquisition gate of a dead owner ---------------------------------------------------------------------

async function identityOf(folder: string) {
  const info = await stat(folder, { bigint: true });
  return { device: String(info.dev), inode: String(info.ino) };
}

/** A gate as a killed acquirer leaves it. `record` is what its owner.json holds, if anything; `age` says how long ago. */
async function leaveGate(folder: string, record: string | undefined, age = 0) {
  const gate = await gatePath(folder);
  await mkdir(gate, { recursive: true });
  if (record !== undefined) await writeFile(join(gate, 'owner.json'), record);
  const then = new Date(Date.now() - age);
  if (record !== undefined) await utimes(join(gate, 'owner.json'), then, then);
  await utimes(gate, then, then);
  return gate;
}

// The endpoint of an owner that is gone: where a live one's socket would be, with nothing there.
async function goneOwner(folder: string) {
  const root = await realpath(process.platform === 'darwin' ? '/tmp' : tmpdir());
  return JSON.stringify({ version: 2, pid: 2147483000, token: randomUUID(), endpoint: join(root, 'if-owner-' + randomUUID().replaceAll('-', ''), 's'),
    directory: await identityOf(folder) });
}

const minute = 60_000;
const inProgress = /acquisition is in progress or was interrupted/;

test('a gate left by a dead owner is taken over and the book opens', async () => {
  const { root, folder } = await fixture();
  try {
    const gate = await leaveGate(folder, await goneOwner(folder));
    const release = await acquireProjectLock(folder);
    await assert.rejects(lstat(gate), { code: 'ENOENT' });
    // What it was is kept, as `writer-stale-*.json` keeps a retired lock.
    const [dead] = await deadGates(folder);
    assert.ok(dead);
    assert.ok(JSON.parse(await readFile(join(await state(folder), dead, 'owner.json'), 'utf8')).token);
    await assert.rejects(acquireProjectLock(folder), /already open for editing/);
    await release();
    await (await acquireProjectLock(folder))();
  } finally { await rm(root, { recursive: true }); }
});

test('the gate of a live owner is never taken over, however old, and a record that cannot be judged is never taken over either', async () => {
  const { root, folder } = await fixture();
  const token = randomUUID();
  const proof = await createLockOwner(token);
  try {
    const live = JSON.stringify({ version: 2, pid: process.pid, token, endpoint: proof.endpoint, directory: await identityOf(folder) });
    const gate = await leaveGate(folder, live, 10 * minute);
    await assert.rejects(acquireProjectLock(folder), inProgress);
    await lstat(join(gate, 'owner.json'));
    // A record that exists and cannot be read (a permission error, say) is not a missing one: the owner may be alive.
    await withOpen((open) => (async (...args: Parameters<typeof fs.open>) => {
      if (args[0] === join(gate, 'owner.json')) throw Object.assign(new Error('Permission denied'), { code: 'EACCES' });
      return open(...args);
    }) as typeof fs.open, async () => {
      await assert.rejects(acquireProjectLock(folder), /Permission denied/);
    });
    assert.deepEqual(await deadGates(folder), []);
    await lstat(join(gate, 'owner.json'));
    // A record of a newer version is not this build's to judge.
    await rm(gate, { recursive: true });
    await leaveGate(folder, JSON.stringify({ version: 3, pid: 1, token: randomUUID(), endpoint: '/tmp/if-owner-x/s' }), 10 * minute);
    await assert.rejects(acquireProjectLock(folder), inProgress);
    assert.deepEqual(await deadGates(folder), []);
    // An owner that cannot be verified fails closed, as it does for writer.lock: the gate stays.
    await rm(gate, { recursive: true });
    await leaveGate(folder, JSON.stringify({ version: 2, pid: process.pid, token: randomUUID(), endpoint: proof.endpoint, directory: await identityOf(folder) }), 10 * minute);
    await assert.rejects(acquireProjectLock(folder), /could not verify the book writer/);
    await lstat(gate);
  } finally { await proof.close(); await rm(root, { recursive: true }); }
});

test('a gate whose owner never recorded itself is left alone while it is young and taken over once it is old or dated in the future', async () => {
  const { root, folder } = await fixture();
  try {
    const gate = await gatePath(folder);
    let taken = 0;
    for (const record of [undefined, '{"version":2,"pid":123,"tok']) {
      await leaveGate(folder, record);
      await assert.rejects(acquireProjectLock(folder), inProgress);
      await lstat(gate);
      await rm(gate, { recursive: true });
      // Old, and ahead of the clock (it was set back since): both are abandoned.
      for (const age of [5 * minute, -5 * minute]) {
        await leaveGate(folder, record, age);
        await (await acquireProjectLock(folder))();
        await assert.rejects(lstat(gate), { code: 'ENOENT' });
        taken++;
      }
    }
    assert.equal((await deadGates(folder)).length, taken);
  } finally { await rm(root, { recursive: true }); }
});

test('two acquirers of one process racing to take over a dead gate do not both win', async () => {
  const { root, folder } = await fixture();
  try {
    await leaveGate(folder, await goneOwner(folder));
    const winners = fulfilled(await Promise.allSettled([acquireRecordedLockAlone(folder), acquireRecordedLockAlone(folder)]));
    assert.equal(winners.length, 1);
    assert.equal((await deadGates(folder)).length, 1);
    await winners[0].value();
  } finally { await rm(root, { recursive: true }); }
});

test('an acquirer that stalls over its gate and resumes after a takeover does not end with a second lock', async () => {
  const { root, folder } = await fixture();
  const waiting: (() => void)[] = [];
  const until = async (count: number) => { while (waiting.length < count) await new Promise((r) => setTimeout(r, 5)); };
  try {
    await withOpen((open) => (async (...args: Parameters<typeof fs.open>) => {
      // The acquirer's own record is the first thing it writes after making its gate; each one waits to be let go.
      if (waiting.length < 2 && /\/writer-[0-9a-f-]{36}\.json$/.test(String(args[0]))) await new Promise<void>((resume) => waiting.push(resume));
      return open(...args);
    }) as typeof fs.open, async () => {
      const gate = await gatePath(folder);
      const stalled = acquireRecordedLockAlone(folder);
      await until(1);
      // It stalled for longer than the grace: the gate has no record and is old.
      const old = new Date(Date.now() - 5 * minute);
      await utimes(gate, old, old);
      const taker = acquireRecordedLockAlone(folder);
      await until(2);
      const takersGate = await lstat(gate, { bigint: true });
      // The stalled one wakes up first: it is no longer at the gate, so it is refused, and it leaves the taker's gate
      // where it is and without a record of its own in it. The taker finishes and holds the lock.
      waiting[0]();
      await assert.rejects(stalled, inProgress);
      const left = await lstat(gate, { bigint: true });
      assert.equal(left.ino, takersGate.ino);
      await assert.rejects(lstat(join(gate, 'owner.json')), { code: 'ENOENT' });
      waiting[1]();
      const lock = await taker;
      // A third open is refused, as the one lock is held.
      await assert.rejects(acquireProjectLock(folder), /already open for editing/);
      const record = JSON.parse(await readFile(join(await state(folder), 'writer.lock'), 'utf8'));
      assert.equal(typeof record.token, 'string');
      await assert.rejects(lstat(gate), { code: 'ENOENT' });
      await lock();
      await (await acquireProjectLock(folder))();
    });
  } finally { for (const resume of waiting) resume(); await rm(root, { recursive: true }); }
});

test('the gate of an acquirer that was taken over before it recorded itself cannot take the lock from a holder', async () => {
  const { root, folder } = await fixture();
  const waiting: (() => void)[] = [];
  const until = async (count: number) => { while (waiting.length < count) await new Promise((r) => setTimeout(r, 5)); };
  try {
    await withOpen((open) => (async (...args: Parameters<typeof fs.open>) => {
      if (waiting.length < 2 && /\/writer-[0-9a-f-]{36}\.json$/.test(String(args[0]))) await new Promise<void>((resume) => waiting.push(resume));
      return open(...args);
    }) as typeof fs.open, async () => {
      const gate = await gatePath(folder);
      const stalled = acquireRecordedLockAlone(folder);
      await until(1);
      const old = new Date(Date.now() - 5 * minute);
      await utimes(gate, old, old);
      // The taker goes all the way and holds the lock, then the stalled acquirer wakes up: its link to writer.lock fails.
      const taker = acquireRecordedLockAlone(folder);
      await until(2);
      waiting[1]();
      const lock = await taker;
      waiting[0]();
      await assert.rejects(stalled, /already open for editing|acquisition is in progress/);
      await assert.rejects(acquireProjectLock(folder), /already open for editing/);
      await lock();
    });
  } finally { for (const resume of waiting) resume(); await rm(root, { recursive: true }); }
});

test('racing acquirers of one process never leave two holders, and a late taker cannot move a newer gate away', nightly, async () => {
  const { root, folder } = await fixture();
  try {
    for (let round = 0; round < 25; round++) {
      await leaveGate(folder, round % 2 ? undefined : await goneOwner(folder), round % 2 ? 5 * minute : 0);
      const winners = fulfilled(await Promise.allSettled(Array.from({ length: 4 }, () => acquireRecordedLockAlone(folder))));
      assert.equal(winners.length, 1, 'round ' + round);
      await assert.rejects(lstat(await gatePath(folder)), { code: 'ENOENT' });
      await winners[0].value();
    }
    assert.equal((await deadGates(folder)).length, 25);
  } finally { await rm(root, { recursive: true }); }
});

test('separate processes racing to take over a dead gate do not both win', nightly, async () => {
  const { root, folder } = await fixture();
  await mkdir(resolve('.build'), { recursive: true });
  const output = await mkdtemp(join(resolve('.build'), 'gate-race-'));
  const helper = join(output, 'lock.mjs');
  const children: ChildProcess[] = [];
  try {
    await build({ stdin: { contents: `
      import { acquireRecordedLockAlone, configurePersistence } from './desktop/persistence';
      configurePersistence(process.argv[3]);
      process.on('message', async (message) => {
        if (message === 'go') {
          try { const release = await acquireRecordedLockAlone(process.argv[2]); process.send({ locked: true });
            process.on('message', async (m) => { if (m === 'release') { await release(); process.exit(0); } }); }
          catch (error) { process.send({ error: error.message }); process.exit(0); }
        }
      });
      process.send({ ready: true });
    `, resolveDir: resolve('.') }, outfile: helper, bundle: true, packages: 'external', platform: 'node', format: 'esm' });
    const next = (child: ChildProcess) => new Promise<{ ready?: true; locked?: true; error?: string }>((resolve) => child.once('message', resolve));
    for (let round = 0; round < 4; round++) {
      await leaveGate(folder, await goneOwner(folder));
      const group = Array.from({ length: 3 }, () => fork(helper, [folder, persistenceRoot], { silent: true }));
      children.push(...group);
      await Promise.all(group.map(next));
      const answers = group.map(next);
      for (const child of group) child.send('go');
      const results = await Promise.all(answers);
      assert.equal(results.filter((result) => result.locked).length, 1, JSON.stringify(results));
      for (const child of group) { child.send('release'); child.once('error', () => {}); }
      for (const child of group) await exited(child);
    }
  } finally {
    for (const child of children) { child.kill('SIGKILL'); await exited(child); }
    await rm(root, { recursive: true });
    await rm(output, { recursive: true });
  }
});

// --- Fix 2: an import is staged, then saved with the ordinary journal -------------------------------------------------

const stagingFolders = async (folder: string) => (await readdir(folder)).filter((name) => name.startsWith('.imageflow-write-import-'));
const records = async (folder: string) => (await readdir(await state(folder)).catch(() => [] as string[])).filter((name) => /^import-.*\.json$/.test(name));
const filesIn = async (folder: string, name: string) => (await readdir(join(folder, name)).catch(() => [])).sort();
const journalPath = async (folder: string) => join(await state(folder), 'pending-save.json');

async function pictures(root: string, count: number) {
  const paths: string[] = [];
  for (let i = 0; i < count; i++) {
    const path = join(root, 'picture-' + i + '.png');
    await sharp({ create: { width: 64, height: 64, channels: 3, background: { r: 40 * (i + 1), g: 90, b: 120 } } }).png().toFile(path);
    paths.push(path);
  }
  return paths;
}

/** The book as the next writable open sees it: valid, and with photos/ holding exactly what photos.json refers to. */
async function reopen(folder: string, cache: string) {
  const release = await acquireProjectLock(folder);
  try {
    const book = await loadProject(folder, cache);
    const referred = Object.values(book.photoIndex).map((entry) => (entry as { path: string }).path.replace(/^photos\//, '')).sort();
    assert.deepEqual(await filesIn(folder, 'photos'), referred);
    assert.deepEqual(await stagingFolders(folder), []);
    assert.deepEqual(await records(folder), []);
    return book;
  } finally { await release(); }
}

test('a kill after the journal leaves the ordinary journal, and the next writable open finishes the save and settles the import', async () => {
  const { root, folder, cache } = await fixture();
  const rename = fs.rename;
  try {
    const book = await loadProject(folder, cache);
    // Failing the publication of photos.json leaves what a kill there leaves: the journal published, the files in place.
    fs.rename = async (source, destination) => {
      if (destination === join(folder, 'photos.json')) throw new Error('Injected kill between manifest publications');
      return rename(source, destination);
    };
    await assert.rejects(importIntoProject(book, { kind: 'photo' }, await pictures(root, 3)), CommittedProjectSaveError);
    fs.rename = rename;
    assert.equal((await filesIn(folder, 'photos')).length, 3);
    assert.equal((await stagingFolders(folder)).length, 1);
    assert.equal((await records(folder)).length, 1);
    // The journal is the one every build reads: no version for imports, nothing about them in it.
    const journal = JSON.parse(await readFile(await journalPath(folder), 'utf8'));
    assert.equal(journal.version, 3);
    assert.deepEqual(Object.keys(journal).sort(), ['checkpoint', 'manifests', 'transaction', 'version']);
    // A read-only open refuses the book as having an interrupted save, and changes nothing.
    await assert.rejects(loadProject(folder, cache, true), /interrupted save/);
    assert.equal((await stagingFolders(folder)).length, 1);
    const recovered = await reopen(folder, cache);
    assert.equal(Object.keys(recovered.photoIndex).length, 3);
    assert.equal((await filesIn(folder, 'photos')).length, 3);
  } finally { fs.rename = rename; await rm(root, { recursive: true }); }
});

test('an import that fails before its save, such as a move that is refused, leaves nothing and the book openable', async () => {
  const { root, folder, cache } = await fixture();
  const link = fs.link;
  try {
    const book = await loadProject(folder, cache);
    let moves = 0;
    fs.link = async (source, destination) => {
      if (String(destination).includes('/photos/') && ++moves === 2) throw Object.assign(new Error('Permission denied'), { code: 'EACCES' });
      return link(source, destination);
    };
    syncBuiltinESMExports();
    await assert.rejects(importIntoProject(book, { kind: 'photo' }, await pictures(root, 3)), /Permission denied/);
    fs.link = link;
    syncBuiltinESMExports();
    assert.equal(moves, 2);
    assert.deepEqual(await stagingFolders(folder), []);
    assert.deepEqual(await records(folder), []);
    await assert.rejects(lstat(join(folder, 'photos')), { code: 'ENOENT' });
    assert.equal(await readFile(join(folder, 'photos.json'), 'utf8'), '{}');
    await assert.rejects(lstat(await journalPath(folder)), { code: 'ENOENT' });
    await reopen(folder, cache);
    // And the book still takes an import.
    assert.equal((await importIntoProject(await loadProject(folder, cache), { kind: 'photo' }, await pictures(root, 2))).imported.length, 2);
    assert.equal((await filesIn(folder, 'photos')).length, 2);
  } finally { fs.link = link; syncBuiltinESMExports(); await rm(root, { recursive: true }); }
});

test('a staged copy that is gone fails the save, a name that is taken is never replaced, and neither leaves anything behind', async () => {
  const { root, folder, cache } = await fixture();
  const rename = fs.rename;
  try {
    const book = await loadProject(folder, cache);
    // The staging folder disappears between the copies and the moves (the record is written again just before them).
    let records = 0;
    fs.rename = async (source, destination) => {
      if (/\/import-[0-9a-f-]{36}\.json$/.test(String(destination)) && ++records === 2) await rm(join(folder, (await readdir(folder)).find((name) => name.startsWith('.imageflow-write-import-'))!), { recursive: true });
      return rename(source, destination);
    };
    await assert.rejects(importIntoProject(book, { kind: 'photo' }, await pictures(root, 2)), /staged copy of .* is missing/);
    fs.rename = rename;
    assert.deepEqual(await filesIn(folder, 'photos'), []);
    await reopen(folder, cache);

    // A final name that exists is an error and what exists is left alone.
    await mkdir(join(folder, 'photos'));
    await writeFile(join(folder, 'photos/ph-aaaaaaaaaaaa-taken.png'), 'someone else');
    const staging = await beginImport(folder);
    await writeFile(staging.path('ph-bbbbbbbbbbbb-first.png'), 'first');
    await writeFile(staging.path('ph-aaaaaaaaaaaa-taken.png'), 'second');
    await assert.rejects(staging.moveIn([{ from: 'ph-bbbbbbbbbbbb-first.png', to: 'photos/ph-bbbbbbbbbbbb-first.png' },
      { from: 'ph-aaaaaaaaaaaa-taken.png', to: 'photos/ph-aaaaaaaaaaaa-taken.png' }]), { code: 'EEXIST' });
    await staging.abort();
    assert.deepEqual(await filesIn(folder, 'photos'), ['ph-aaaaaaaaaaaa-taken.png']);
    assert.equal(await readFile(join(folder, 'photos/ph-aaaaaaaaaaaa-taken.png'), 'utf8'), 'someone else');
    assert.deepEqual(await stagingFolders(folder), []);
  } finally { fs.rename = rename; await rm(root, { recursive: true }); }
});

test('only what this Mac\'s own record names is removed: never staging by pattern, never in a read-only open, never when a manifest cannot be read', async () => {
  const { root, folder, cache } = await fixture();
  try {
    // Staging that no record of this Mac names (another Mac's import in a synced book, say) stays.
    const foreign = join(folder, '.imageflow-write-import-' + randomUUID() + '.tmp');
    await mkdir(foreign);
    await writeFile(join(foreign, 'ph-0123456789ab-picture.png'), 'another Mac copies this');
    // This Mac's import, killed after it gave its files their names: the record lists them.
    const staging = await beginImport(folder);
    await writeFile(staging.path('ph-111111111111-a.png'), 'a');
    await writeFile(staging.path('ph-222222222222-b.png'), 'b');
    await mkdir(join(folder, 'photos'));
    await staging.moveIn([{ from: 'ph-111111111111-a.png', to: 'photos/ph-111111111111-a.png' }]);
    staging.release();
    await loadProject(folder, cache, true);
    assert.equal((await stagingFolders(folder)).length, 2);
    // A manifest that cannot be read: nothing is removed.
    const good = await readFile(join(folder, 'photos.json'));
    await writeFile(join(folder, 'photos.json'), '{ not json');
    const held = await acquireProjectLock(folder);
    await assert.rejects(loadProject(folder, cache));
    assert.equal((await stagingFolders(folder)).length, 2);
    assert.deepEqual(await filesIn(folder, 'photos'), ['ph-111111111111-a.png']);
    await writeFile(join(folder, 'photos.json'), good);
    // The record of a process that is not this one's import: removed once the book opens with its lock, the first time.
    await held();
    await (await acquireProjectLock(folder))();
    await (await acquireProjectLock(folder).then(async (release) => { await loadProject(folder, cache); return release; }))();
    assert.deepEqual(await filesIn(folder, 'photos'), []);
    assert.deepEqual(await stagingFolders(folder), [foreign.slice(folder.length + 1)]);
    assert.deepEqual(await records(folder), []);
  } finally { await rm(root, { recursive: true }); }
});

test('a second Mac opening the book does not touch the first Mac\'s staging or files, nor the first its own import in progress', async () => {
  const { root, folder, cache } = await fixture();
  const other = join(root, 'other-state', 'persistence');
  try {
    const staging = await beginImport(folder);
    await writeFile(staging.path('ph-111111111111-a.png'), 'a');
    await writeFile(staging.path('ph-222222222222-b.png'), 'b');
    await mkdir(join(folder, 'photos'));
    await staging.moveIn([{ from: 'ph-111111111111-a.png', to: 'photos/ph-111111111111-a.png' }]);
    // This process still has the import under way: opening the same book here must not settle it.
    await (await acquireProjectLock(folder).then(async (release) => { await loadProject(folder, cache); return release; }))();
    assert.equal((await records(folder)).length, 1);
    assert.deepEqual(await filesIn(folder, 'photos'), ['ph-111111111111-a.png']);
    // The Mac that made the record is gone (killed), and another Mac, with its own App Support, opens the book.
    staging.release();
    configurePersistence(other);
    try { await (await acquireProjectLock(folder).then(async (release) => { await loadProject(folder, cache); return release; }))(); }
    finally { configurePersistence(persistenceRoot); }
    assert.equal((await stagingFolders(folder)).length, 1);
    assert.deepEqual(await filesIn(folder, 'photos'), ['ph-111111111111-a.png']);
    assert.equal((await records(folder)).length, 1);
    // The first Mac opens it again and settles its own.
    await reopen(folder, cache);
    assert.deepEqual(await filesIn(folder, 'photos'), []);
  } finally { configurePersistence(persistenceRoot); await rm(root, { recursive: true }); }
});

// A real SIGKILL at each step: the child runs the import and kills itself at the named point.
const points = [
  ['copy:2', 'after some copies', false],
  ['partial:2', 'inside a copy, which is cut short', false],
  ['move:2', 'in the middle of the moves', false],
  ['journal-before', 'after the moves, before the journal', false],
  ['journal-after', 'after the journal, before the manifests', true],
  ['manifest-between', 'between the two manifest renames', true],
  ['manifest-after', 'after the manifests, before the journal is removed', true],
] as const;

async function killedImport(root: string, folder: string, cache: string, point: string) {
  await mkdir(resolve('.build'), { recursive: true });
  const output = await mkdtemp(join(resolve('.build'), 'import-kill-'));
  const helper = join(output, 'import.mjs');
  await build({ stdin: { contents: `
    import fs from 'node:fs/promises';
    import { syncBuiltinESMExports } from 'node:module';
    import { configurePersistence } from './desktop/persistence';
    import { importIntoProject, loadProject } from './desktop/project';
    const [folder, state, cache, point, ...sources] = process.argv.slice(2);
    configurePersistence(state);
    const die = () => process.kill(process.pid, 'SIGKILL');
    const [kind, count] = point.split(':');
    const { copyFile, link, rename } = fs;
    let copies = 0, moves = 0;
    fs.copyFile = async (from, to, flags) => {
      if (kind === 'copy' && ++copies === Number(count)) die();
      if (kind === 'partial' && ++copies === Number(count)) {
        await fs.writeFile(to, (await fs.readFile(from)).subarray(0, 20));
        die();
      }
      return copyFile(from, to, flags);
    };
    fs.link = async (from, to) => {
      if (kind === 'move' && String(to).includes('/photos/') && ++moves === Number(count)) die();
      const journal = String(to).endsWith('/pending-save.json');
      if (journal && kind === 'journal-before') die();
      await link(from, to);
      if (journal && kind === 'journal-after') die();
    };
    fs.rename = async (from, to) => {
      const manifest = String(to).endsWith('/photos.json');
      if (manifest && kind === 'manifest-between') die();
      await rename(from, to);
      if (manifest && kind === 'manifest-after') die();
    };
    syncBuiltinESMExports();
    const book = await loadProject(folder, cache);
    await importIntoProject(book, { kind: 'photo' }, sources);
  `, resolveDir: resolve('.') }, outfile: helper, bundle: true, packages: 'external', platform: 'node', format: 'esm' });
  try {
    const child = fork(helper, [folder, persistenceRoot, cache, point, ...await pictures(root, 4)], { silent: true });
    return await exited(child);
  } finally { await rm(output, { recursive: true }); }
}

test('a kill at any step of an import leaves the whole import or only what this Mac removes on the next writable open', nightly, async () => {
  const { root, folder, cache } = await fixture();
  try {
    for (const [point, label, journaled] of points) {
      const book = join(root, 'Book ' + point.replace(':', '-'));
      await fs.cp(folder, book, { recursive: true });
      assert.equal(await killedImport(root, book, cache, point), 'SIGKILL', label);
      // Before the journal the book is as it was; after it the ordinary journal waits.
      if (!journaled) assert.equal(await readFile(join(book, 'photos.json'), 'utf8'), '{}', label);
      else await lstat(await journalPath(book));
      assert.equal((await stagingFolders(book)).length, 1, label);
      assert.equal((await records(book)).length, 1, label);
      if (!journaled) await loadProject(book, cache, true);
      const recovered = await reopen(book, cache);
      assert.equal(Object.keys(recovered.photoIndex).length, journaled ? 4 : 0, label);
      assert.equal((await filesIn(book, 'photos')).length, journaled ? 4 : 0, label);
      // Whatever the kill left, nothing is cut short: every kept file decodes.
      for (const name of await filesIn(book, 'photos')) assert.equal((await sharp(join(book, 'photos', name)).metadata()).width, 64, label);
    }
  } finally { await rm(root, { recursive: true }); }
});

test('a 1.0 build recovers a book whose import was killed after the journal, with all its pictures', nightly, async (t) => {
  if (spawnSync('git', ['rev-parse', '--verify', 'v1.0.0^{commit}']).status !== 0) { t.skip('the v1.0.0 tag is not in this checkout'); return; }
  const { root, folder, cache } = await fixture();
  await mkdir(resolve('.build'), { recursive: true });
  const old = await mkdtemp(join(resolve('.build'), 'v1-'));
  try {
    // v1.0.0's own persistence code, from its tag.
    assert.equal(spawnSync('sh', ['-c', 'git archive v1.0.0 desktop src | tar -x -C "$1"', 'sh', old]).status, 0);
    await symlink(resolve('node_modules'), join(old, 'node_modules'));
    await writeFile(join(old, 'recover.ts'), `
      import { configurePersistence, recoverProjectSave } from './desktop/persistence';
      configurePersistence(process.argv[3]);
      await recoverProjectSave(process.argv[2]);
    `);
    await build({ entryPoints: [join(old, 'recover.ts')], outfile: join(old, 'recover.mjs'), bundle: true, packages: 'external', platform: 'node', format: 'esm' });
    for (const point of ['journal-after', 'manifest-between', 'manifest-after']) {
      const book = join(root, 'Book ' + point);
      await fs.cp(folder, book, { recursive: true });
      assert.equal(await killedImport(root, book, cache, point), 'SIGKILL', point);
      const run = spawnSync(process.execPath, [join(old, 'recover.mjs'), book, persistenceRoot], { encoding: 'utf8' });
      assert.equal(run.status, 0, point + ': ' + run.stderr);
      const index = JSON.parse(await readFile(join(book, 'photos.json'), 'utf8')) as Record<string, { path: string }>;
      assert.equal(Object.keys(index).length, 4, point);
      for (const { path } of Object.values(index)) assert.equal((await sharp(join(book, path)).metadata()).width, 64, point);
      await assert.rejects(lstat(await journalPath(book)), { code: 'ENOENT' });
      // This build then settles what is left of the import and keeps every picture.
      assert.equal(Object.keys((await reopen(book, cache)).photoIndex).length, 4, point);
      assert.equal((await filesIn(book, 'photos')).length, 4, point);
    }
  } finally { await rm(root, { recursive: true }); await rm(old, { recursive: true }); }
});

// --- Replacing the lock of a dead owner ---------------------------------------------------------------------------------

/** A writer.lock left by an owner that is gone (a killed process), as its record. */
async function leaveStaleLock(folder: string) {
  const record = await goneOwner(folder);
  await mkdir(await state(folder), { recursive: true });
  await writeFile(join(await state(folder), 'writer.lock'), record);
  return JSON.parse(record) as { token: string };
}
const stateFiles = async (folder: string) => (await readdir(await state(folder))).sort();

test('a kill between claiming a stale lock and removing it does not block the book, and a live claimant is refused', async () => {
  const { root, folder } = await fixture();
  const unlink = fs.unlink;
  try {
    const dead = await leaveStaleLock(folder);
    // The acquirer dies when it is about to remove the stale lock: its claim stays, its owner is gone.
    fs.unlink = async (path) => {
      if (String(path).endsWith('/writer.lock')) throw new Error('Injected kill after the claim');
      return unlink(path);
    };
    syncBuiltinESMExports();
    await assert.rejects(acquireProjectLock(folder), /Injected kill/);
    fs.unlink = unlink;
    syncBuiltinESMExports();
    // An acquirer that fails takes its claim with it: failures do not add up to a book refused for good.
    assert.deepEqual((await stateFiles(folder)).filter((name) => name.includes('claim')), []);
    // One that was killed leaves it, naming an owner that is gone, and the next acquirer passes it.
    await writeFile(join(await state(folder), 'writer-claim-' + dead.token + '-0.json'), await goneOwner(folder));
    const release = await acquireProjectLock(folder);
    // The evidence of the dead owner is kept, and the claims for it are done with.
    assert.equal(JSON.parse(await readFile(join(await state(folder), 'writer-stale-' + dead.token + '.json'), 'utf8')).token, dead.token);
    assert.deepEqual((await stateFiles(folder)).filter((name) => name.includes('claim') || name.includes('retiring')), []);
    await release();

    // A claim by an acquirer that is alive: this one is refused, and nothing of it is touched.
    const second = await leaveStaleLock(folder);
    const token = randomUUID();
    const proof = await createLockOwner(token);
    try {
      const claim = join(await state(folder), 'writer-claim-' + second.token + '-0.json');
      await writeFile(claim, JSON.stringify({ version: 2, pid: process.pid, token, endpoint: proof.endpoint, directory: await identityOf(folder) }));
      await assert.rejects(acquireProjectLock(folder), /already open for editing/);
      assert.equal(JSON.parse(await readFile(join(await state(folder), 'writer.lock'), 'utf8')).token, second.token);
      // When that claimant is gone, the next one goes ahead.
    } finally { await proof.close(); }
    await (await acquireProjectLock(folder))();
  } finally { fs.unlink = unlink; syncBuiltinESMExports(); await rm(root, { recursive: true }); }
});

test('a stale lock together with a dead gate, or with evidence a 1.0 build kept, still opens', async () => {
  const { root, folder } = await fixture();
  try {
    const dead = await leaveStaleLock(folder);
    await leaveGate(folder, await goneOwner(folder));
    await (await acquireProjectLock(folder))();
    assert.equal(JSON.parse(await readFile(join(await state(folder), 'writer-stale-' + dead.token + '.json'), 'utf8')).token, dead.token);
    assert.equal((await deadGates(folder)).length, 1);
    // A 1.0 build that was killed after keeping the evidence and before removing the lock. It held the gate for that, and
    // this acquirer holds the gate now, so that build is gone.
    const older = await leaveStaleLock(folder);
    await writeFile(join(await state(folder), 'writer-stale-' + older.token + '.json'), 'evidence');
    await (await acquireProjectLock(folder))();
    assert.equal(await readFile(join(await state(folder), 'writer-stale-' + older.token + '.json'), 'utf8'), 'evidence');
  } finally { await rm(root, { recursive: true }); }
});

test('the writer clears what acquirers killed on the way left in the state folder, and nothing of a live one', async () => {
  const { root, folder } = await fixture();
  const token = randomUUID();
  const proof = await createLockOwner(token);
  try {
    await mkdir(await state(folder), { recursive: true });
    const dead = join(await state(folder), 'writer-' + randomUUID() + '.json');
    const live = join(await state(folder), 'writer-' + token + '.json');
    const cut = join(await state(folder), '.import-' + randomUUID() + '.tmp');
    const fresh = join(await state(folder), '.import-' + randomUUID() + '.tmp');
    await writeFile(dead, await goneOwner(folder));
    await writeFile(live, JSON.stringify({ version: 2, pid: process.pid, token, endpoint: proof.endpoint, directory: await identityOf(folder) }));
    await writeFile(cut, '{"version":1,"stag');
    await writeFile(fresh, '{"version":1,"stag');
    const old = new Date(Date.now() - 5 * minute);
    await utimes(cut, old, old);
    await (await acquireProjectLock(folder))();
    const left = await stateFiles(folder);
    assert.ok(!left.includes(dead.split('/').pop()!));
    assert.ok(!left.includes(cut.split('/').pop()!));
    assert.ok(left.includes(live.split('/').pop()!));
    assert.ok(left.includes(fresh.split('/').pop()!));
  } finally { await proof.close(); await rm(root, { recursive: true }); }
});

// --- Imports: volumes without hard links, and records left behind -------------------------------------------------------

test('an import onto a volume that cannot make hard links renames its files into place, and still never replaces one', async () => {
  const { root, folder, cache } = await fixture();
  const link = fs.link;
  try {
    fs.link = async (source, destination) => {
      if (String(destination).includes('/photos/')) throw Object.assign(new Error('ENOTSUP: operation not supported on socket, link'), { code: 'ENOTSUP' });
      return link(source, destination);
    };
    syncBuiltinESMExports();
    const result = await importIntoProject(await loadProject(folder, cache), { kind: 'photo' }, await pictures(root, 3));
    assert.equal(result.imported.length, 3);
    assert.equal((await filesIn(folder, 'photos')).length, 3);
    assert.deepEqual(await stagingFolders(folder), []);
    assert.deepEqual(await records(folder), []);
    // A name that exists is an error here too, and what exists is left alone.
    const staging = await beginImport(folder);
    const [taken] = await filesIn(folder, 'photos');
    await writeFile(staging.path(taken), 'second');
    await assert.rejects(staging.moveIn([{ from: taken, to: 'photos/' + taken }]), { code: 'EEXIST' });
    await staging.abort();
    assert.notEqual(await readFile(join(folder, 'photos', taken), 'utf8').catch(() => ''), 'second');
    assert.equal((await filesIn(folder, 'photos')).length, 3);
    await reopen(folder, cache);
  } finally { fs.link = link; syncBuiltinESMExports(); await rm(root, { recursive: true }); }
});

test('a record that could not be finished stops naming the files, so an Undo and a reload cannot take what Redo needs', async () => {
  const { root, folder, cache } = await fixture();
  const rm_ = fs.rm;
  try {
    const book = await loadProject(folder, cache);
    fs.rm = async (path, options) => {
      if (String(path).includes('.imageflow-write-import-') && options?.recursive) throw Object.assign(new Error('Operation not permitted'), { code: 'EPERM' });
      return rm_(path, options);
    };
    syncBuiltinESMExports();
    const done = await importIntoProject(book, { kind: 'photo' }, await pictures(root, 2));
    fs.rm = rm_;
    syncBuiltinESMExports();
    assert.equal(done.imported.length, 2);
    // The staging folder stayed, and the one record left names nothing.
    assert.equal((await stagingFolders(folder)).length, 1);
    const [record] = await records(folder);
    assert.deepEqual(JSON.parse(await readFile(join(await state(folder), record), 'utf8')).targets, []);
    // Undo: the manifests are as they were, the files stay (Redo). The book is opened again.
    await writeFile(join(folder, 'project.json'), JSON.stringify(project));
    await writeFile(join(folder, 'photos.json'), '{}');
    assert.equal((await filesIn(folder, 'photos')).length, 2);
    await (await acquireProjectLock(folder).then(async (release) => { await loadProject(folder, cache); return release; }))();
    assert.equal((await filesIn(folder, 'photos')).length, 2);
    assert.deepEqual(await stagingFolders(folder), []);
    assert.deepEqual(await records(folder), []);
  } finally { fs.rm = rm_; syncBuiltinESMExports(); await rm(root, { recursive: true }); }
});

test('leftovers are settled once, when the lock is taken, and a reload of the open book leaves its files alone', async () => {
  const { root, folder, cache } = await fixture();
  try {
    const held = await acquireProjectLock(folder);
    await loadProject(folder, cache);
    const staging = await beginImport(folder);
    await writeFile(staging.path('ph-111111111111-a.png'), 'a');
    await mkdir(join(folder, 'photos'));
    await staging.moveIn([{ from: 'ph-111111111111-a.png', to: 'photos/ph-111111111111-a.png' }]);
    staging.release();
    await loadProject(folder, cache);
    assert.deepEqual(await filesIn(folder, 'photos'), ['ph-111111111111-a.png']);
    assert.equal((await records(folder)).length, 1);
    await held();
    await reopen(folder, cache);
    assert.deepEqual(await filesIn(folder, 'photos'), []);
  } finally { await rm(root, { recursive: true }); }
});

test('a record whose interrupted save was finished since is dropped on a reload, so a later open cannot take its files', async () => {
  const { root, folder, cache } = await fixture();
  try {
    const held = await acquireProjectLock(folder);
    await loadProject(folder, cache);
    const staging = await beginImport(folder);
    await writeFile(staging.path('ph-111111111111-a.png'), 'a');
    await mkdir(join(folder, 'photos'));
    await staging.moveIn([{ from: 'ph-111111111111-a.png', to: 'photos/ph-111111111111-a.png' }]);
    staging.release();
    // The save went through after all: the book refers to the file when it is loaded again.
    await writeFile(join(folder, 'project.json'), JSON.stringify({ ...project, params: { picture: 'photos/ph-111111111111-a.png' } }));
    await loadProject(folder, cache);
    assert.equal((await records(folder)).length, 0);
    // The user takes the picture out again, which leaves its file in the book, as ever.
    await writeFile(join(folder, 'project.json'), JSON.stringify(project));
    await held();
    const again = await acquireProjectLock(folder);
    await loadProject(folder, cache);
    assert.deepEqual(await filesIn(folder, 'photos'), ['ph-111111111111-a.png']);
    await again();
  } finally { await rm(root, { recursive: true }); }
});

test('a file the cleanup cannot remove keeps its record and does not stop the book opening', async () => {
  const { root, folder, cache } = await fixture();
  const rm_ = fs.rm;
  try {
    const staging = await beginImport(folder);
    await writeFile(staging.path('ph-111111111111-a.png'), 'a');
    await writeFile(staging.path('ph-222222222222-b.png'), 'b');
    await mkdir(join(folder, 'photos'));
    await staging.moveIn([{ from: 'ph-111111111111-a.png', to: 'photos/ph-111111111111-a.png' }, { from: 'ph-222222222222-b.png', to: 'photos/ph-222222222222-b.png' }]);
    staging.release();
    fs.rm = async (path, options) => {
      if (String(path).endsWith('ph-111111111111-a.png')) throw Object.assign(new Error('Operation not permitted'), { code: 'EPERM' });
      return rm_(path, options);
    };
    syncBuiltinESMExports();
    const release = await acquireProjectLock(folder);
    assert.equal((await loadProject(folder, cache)).project.title, 'Before');
    await release();
    assert.equal((await records(folder)).length, 1);
    assert.deepEqual(await filesIn(folder, 'photos'), ['ph-111111111111-a.png']);
    fs.rm = rm_;
    syncBuiltinESMExports();
    await reopen(folder, cache);
    assert.deepEqual(await filesIn(folder, 'photos'), []);
  } finally { fs.rm = rm_; syncBuiltinESMExports(); await rm(root, { recursive: true }); }
});

// --- Nightly: a real kill before each file operation of acquiring the lock --------------------------------------------------

test('a kill before any file operation of acquiring the lock, with and without a stale lock, never blocks the next open', nightly, async () => {
  const { root, folder } = await fixture();
  await mkdir(resolve('.build'), { recursive: true });
  const output = await mkdtemp(join(resolve('.build'), 'lock-kill-'));
  const helper = join(output, 'lock.mjs');
  try {
    await build({ stdin: { contents: `
      import fs from 'node:fs/promises';
      import { syncBuiltinESMExports } from 'node:module';
      import { acquireProjectLock, configurePersistence } from './desktop/persistence';
      const [folder, state, killAt] = process.argv.slice(2);
      configurePersistence(state);
      let count = 0;
      for (const name of ['mkdir', 'open', 'link', 'unlink', 'rename', 'rm', 'writeFile']) {
        const original = fs[name];
        fs[name] = async (...args) => {
          if (args.some((arg) => typeof arg === 'string' && arg.startsWith(state)) && ++count === Number(killAt)) process.kill(process.pid, 'SIGKILL');
          return original(...args);
        };
      }
      syncBuiltinESMExports();
      await acquireProjectLock(folder);
      process.exit(0);
    `, resolveDir: resolve('.') }, outfile: helper, bundle: true, packages: 'external', platform: 'node', format: 'esm' });
    for (const stale of [false, true]) {
      let killed = 0;
      for (let at = 1; at < 80; at++) {
        const book = join(root, 'Book ' + stale + at);
        await fs.cp(folder, book, { recursive: true });
        if (stale) await leaveStaleLock(book);
        const child = fork(helper, [book, persistenceRoot, String(at)], { silent: true });
        const signal = await exited(child);
        if (!signal) break;
        killed++;
        // A gate no record was written into yet is refused as in progress until it is old: the one wait there is.
        let release: Lock | undefined;
        try { release = await acquireProjectLock(book); }
        catch (error) {
          assert.match(String(error), inProgress, 'before operation ' + at);
          const gate = await gatePath(book);
          const old = new Date(Date.now() - 5 * minute);
          await utimes(gate, old, old);
          release = await acquireProjectLock(book);
        }
        await release();
      }
      assert.ok(killed >= 8, 'kill points ' + killed);
    }
  } finally { await rm(root, { recursive: true }); await rm(output, { recursive: true }); }
});
