import assert from 'node:assert/strict';
import { fork } from 'node:child_process';
import type { ChildProcess } from 'node:child_process';
import fs, { lstat, mkdir, mkdtemp, readdir, readFile, realpath, rm, stat, utimes, writeFile } from 'node:fs/promises';
import { syncBuiltinESMExports } from 'node:module';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { randomUUID } from 'node:crypto';
import { test } from 'node:test';
import { build } from 'esbuild';
import sharp from 'sharp';
import { acquireProjectLock, CommittedProjectSaveError } from '../desktop/persistence';
import { createLockOwner } from '../desktop/lock-owner';
import { sourceBookKey } from '../desktop/source-identity';
import { importIntoProject, loadProject } from '../desktop/project';
import { persistenceRoot } from './persistence-root';

// Two crashes of the document service (spikes/kill-service): a kill while the writer lock is being taken left its gate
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

test('the gate of a live owner is never taken over, however old', async () => {
  const { root, folder } = await fixture();
  const token = randomUUID();
  const proof = await createLockOwner(token);
  try {
    const gate = await leaveGate(folder, JSON.stringify({ version: 2, pid: process.pid, token, endpoint: proof.endpoint, directory: await identityOf(folder) }), 10 * minute);
    await assert.rejects(acquireProjectLock(folder), /acquisition is in progress or was interrupted/);
    await lstat(join(gate, 'owner.json'));
    assert.deepEqual(await deadGates(folder), []);
    // An owner that cannot be verified fails closed, as it does for writer.lock: the gate stays.
    await rm(gate, { recursive: true });
    await leaveGate(folder, JSON.stringify({ version: 2, pid: process.pid, token: randomUUID(), endpoint: proof.endpoint, directory: await identityOf(folder) }), 10 * minute);
    await assert.rejects(acquireProjectLock(folder), /could not verify the book writer/);
    await lstat(gate);
  } finally { await proof.close(); await rm(root, { recursive: true }); }
});

test('a gate whose owner never recorded itself is left alone while it is young and taken over once it is old', async () => {
  const { root, folder } = await fixture();
  try {
    const gate = await gatePath(folder);
    for (const record of [undefined, '{"version":2,"pid":123,"tok']) {
      await leaveGate(folder, record);
      await assert.rejects(acquireProjectLock(folder), /acquisition is in progress or was interrupted/);
      await lstat(gate);
      await rm(gate, { recursive: true });
      await leaveGate(folder, record, 5 * minute);
      await (await acquireProjectLock(folder))();
      await assert.rejects(lstat(gate), { code: 'ENOENT' });
    }
    assert.equal((await deadGates(folder)).length, 2);
  } finally { await rm(root, { recursive: true }); }
});

test('two processes racing to take over a dead gate do not both win', async () => {
  const { root, folder } = await fixture();
  try {
    await leaveGate(folder, await goneOwner(folder));
    const claims = await Promise.allSettled([acquireProjectLock(folder), acquireProjectLock(folder)]);
    const winners = claims.filter((claim): claim is PromiseFulfilledResult<Awaited<ReturnType<typeof acquireProjectLock>>> => claim.status === 'fulfilled');
    assert.equal(winners.length, 1);
    assert.equal((await deadGates(folder)).length, 1);
    await winners[0].value();
  } finally { await rm(root, { recursive: true }); }
});

test('a taker that read a dead gate late cannot move a newer gate away', nightly, async () => {
  const { root, folder } = await fixture();
  try {
    for (let round = 0; round < 25; round++) {
      await leaveGate(folder, round % 2 ? undefined : await goneOwner(folder), round % 2 ? 5 * minute : 0);
      const claims = await Promise.allSettled(Array.from({ length: 4 }, () => acquireProjectLock(folder)));
      const winners = claims.filter((claim): claim is PromiseFulfilledResult<Awaited<ReturnType<typeof acquireProjectLock>>> => claim.status === 'fulfilled');
      assert.equal(winners.length, 1, 'round ' + round);
      await assert.rejects(lstat(await gatePath(folder)), { code: 'ENOENT' });
      await winners[0].value();
    }
    assert.equal((await deadGates(folder)).length, 25);
  } finally { await rm(root, { recursive: true }); }
});

// --- Fix 2: an import is staged until its save commits ---------------------------------------------------------------

const stagingFolders = async (folder: string) => (await readdir(folder)).filter((name) => name.startsWith('.imageflow-write-import-'));
const filesIn = async (folder: string, name: string) => (await readdir(join(folder, name)).catch(() => [])).sort();

async function pictures(root: string, count: number) {
  const paths: string[] = [];
  for (let i = 0; i < count; i++) {
    const path = join(root, 'picture-' + i + '.png');
    await sharp({ create: { width: 64, height: 64, channels: 3, background: { r: 40 * (i + 1), g: 90, b: 120 } } }).png().toFile(path);
    paths.push(path);
  }
  return paths;
}

/** The book as a later writable open sees it: valid, and with photos/ holding exactly what photos.json refers to. */
async function reopen(folder: string, cache: string) {
  const release = await acquireProjectLock(folder);
  try {
    const book = await loadProject(folder, cache);
    const referred = Object.values(book.photoIndex).map((entry) => (entry as { path: string }).path.replace(/^photos\//, '')).sort();
    assert.deepEqual(await filesIn(folder, 'photos'), referred);
    assert.deepEqual(await stagingFolders(folder), []);
    return book;
  } finally { await release(); }
}

test('a kill after the journal and before the moves is finished by the next writable open', async () => {
  const { root, folder, cache } = await fixture();
  const rename = fs.rename;
  try {
    const book = await loadProject(folder, cache);
    // Failing the first move into photos/ leaves what a kill there leaves: the journal published, nothing moved.
    fs.rename = async (source, destination) => {
      if (String(destination).startsWith(join(folder, 'photos') + '/')) throw new Error('Injected kill before the first move');
      return rename(source, destination);
    };
    await assert.rejects(importIntoProject(book, { kind: 'photo' }, await pictures(root, 3)), CommittedProjectSaveError);
    fs.rename = rename;
    assert.equal((await stagingFolders(folder)).length, 1);
    assert.deepEqual(await filesIn(folder, 'photos'), []);
    assert.equal(await readFile(join(folder, 'photos.json'), 'utf8'), '{}');
    // The journal is of a version only builds that know imports read; one without staged files stays version 3.
    const journal = JSON.parse(await readFile(join(await state(folder), 'pending-save.json'), 'utf8'));
    assert.equal(journal.version, 4);
    assert.equal(journal.moves.length, 3);
    // A read-only open refuses the book as having an interrupted save, and changes nothing.
    await assert.rejects(loadProject(folder, cache, true), /interrupted save/);
    assert.equal((await stagingFolders(folder)).length, 1);
    const recovered = await reopen(folder, cache);
    assert.equal(Object.keys(recovered.photoIndex).length, 3);
    assert.equal((await filesIn(folder, 'photos')).length, 3);
  } finally { fs.rename = rename; await rm(root, { recursive: true }); }
});

test('copies staged by an import that was killed before its save are swept by a writer, not by a read-only open', async () => {
  const { root, folder, cache } = await fixture();
  try {
    const staging = join(folder, '.imageflow-write-import-' + randomUUID() + '.tmp');
    await mkdir(staging);
    await writeFile(join(staging, 'ph-0123456789ab-picture.png'), 'cut sh');
    await mkdir(join(folder, '.imageflow-write-import-notes.tmp'));
    await loadProject(folder, cache, true);
    assert.equal((await stagingFolders(folder)).length, 2);
    await (await acquireProjectLock(folder))();
    assert.deepEqual(await stagingFolders(folder), ['.imageflow-write-import-notes.tmp']);
    assert.deepEqual(await filesIn(folder, 'photos'), []);
    assert.equal(await readFile(join(folder, 'photos.json'), 'utf8'), '{}');
  } finally { await rm(root, { recursive: true }); }
});

test('a failed import leaves nothing behind, and a finished one nothing but its files', async () => {
  const { root, folder, cache } = await fixture();
  try {
    const book = await loadProject(folder, cache);
    await writeFile(join(folder, 'project.json'), JSON.stringify({ ...project, title: 'An external edit' }));
    await assert.rejects(importIntoProject(book, { kind: 'photo' }, await pictures(root, 2)), /changed on disk/);
    assert.deepEqual(await stagingFolders(folder), []);
    await assert.rejects(lstat(join(folder, 'photos')), { code: 'ENOENT' });
    await writeFile(join(folder, 'project.json'), JSON.stringify(project));
    const result = await importIntoProject(await loadProject(folder, cache), { kind: 'photo' }, await pictures(root, 2));
    assert.equal(result.imported.length, 2);
    assert.deepEqual(await stagingFolders(folder), []);
    assert.equal((await filesIn(folder, 'photos')).length, 2);
    for (const path of result.copied) await lstat(path);
  } finally { await rm(root, { recursive: true }); }
});

// A real SIGKILL at each step: the child runs the import and kills itself at the named point.
const points = [
  ['copy:2', 'after some copies', false],
  ['partial:2', 'inside a copy, which is cut short', false],
  ['journal-before', 'after all copies, before the journal', false],
  ['journal-after', 'after the journal, before the moves', true],
  ['move:2', 'in the middle of the moves', true],
  ['manifest', 'after the moves, before the manifests', true],
] as const;

async function exited(child: ChildProcess) {
  if (child.exitCode !== null || child.signalCode !== null) return child.signalCode;
  return new Promise<NodeJS.Signals | null>((resolve) => child.once('exit', (_code, signal) => resolve(signal)));
}

test('a kill at any step of an import leaves the whole import or nothing a later open cannot clean up', nightly, async () => {
  const { root, folder, cache } = await fixture();
  await mkdir(resolve('.build'), { recursive: true });
  const output = await mkdtemp(join(resolve('.build'), 'import-kill-'));
  const helper = join(output, 'import.mjs');
  try {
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
        if (kind === 'journal-before') die();
        await link(from, to);
        if (kind === 'journal-after') die();
      };
      fs.rename = async (from, to) => {
        if (kind === 'move' && String(to).includes('/photos/') && ++moves === Number(count)) die();
        if (kind === 'manifest' && String(to).endsWith('/photos.json')) die();
        return rename(from, to);
      };
      syncBuiltinESMExports();
      const book = await loadProject(folder, cache);
      await importIntoProject(book, { kind: 'photo' }, sources);
    `, resolveDir: resolve('.') }, outfile: helper, bundle: true, packages: 'external', platform: 'node', format: 'esm' });
    for (const [point, label, journaled] of points) {
      const book = join(root, 'Book ' + point.replace(':', '-'));
      await fs.cp(folder, book, { recursive: true });
      const child = fork(helper, [book, persistenceRoot, cache, point, ...await pictures(root, 4)], { silent: true });
      assert.equal(await exited(child), 'SIGKILL', label);
      // Before the journal the book is as it was and holds only a staging folder; after it the save is waiting.
      if (!journaled) assert.equal(await readFile(join(book, 'photos.json'), 'utf8'), '{}', label);
      assert.equal((await stagingFolders(book)).length, journaled && point === 'manifest' ? 0 : 1, label);
      if (!journaled) await loadProject(book, cache, true);
      const recovered = await reopen(book, cache);
      assert.equal(Object.keys(recovered.photoIndex).length, journaled ? 4 : 0, label);
      assert.equal((await filesIn(book, 'photos')).length, journaled ? 4 : 0, label);
      // Whatever the kill left, nothing is cut short: every kept file decodes.
      for (const name of await filesIn(book, 'photos')) assert.equal((await sharp(join(book, 'photos', name)).metadata()).width, 64, label);
    }
  } finally { await rm(root, { recursive: true }); await rm(output, { recursive: true }); }
});
