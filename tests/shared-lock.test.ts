import assert from 'node:assert/strict';
import { execFile, fork, spawn } from 'node:child_process';
import type { ChildProcess } from 'node:child_process';
import { chmod, mkdir, mkdtemp, readdir, realpath, rename, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { build } from 'esbuild';
import { acquireProjectLock, configurePersistence, holdsProjectLock, lostLockMessage, persistProjectManifests } from '../desktop/persistence';
import { holdWriterLock, writerLockName, writersFolder } from '../desktop/shared-lock';

// One writer per book across this app and the native one (desktop/shared-lock.ts, #821). The native app is stood in for
// by what its lock is to the kernel: a flock on the same file, held by another process (`lockf`, as the Swift tests stand
// in for this app). mac/Tests/BookTests/BookBridgeLockTests.swift has the other half.
const onlyMac = { skip: process.platform !== 'darwin' && 'the native app is for the Mac' };

async function fixture() {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-shared-lock-')));
  const book = join(root, 'Book.imageflow'), books = join(root, 'user/books');
  await mkdir(book);
  configurePersistence(join(root, 'user/persistence'));
  const file = async () => join(writersFolder(books), writerLockName(await stat(book, { bigint: true })));
  return { root, book, books, file };
}

const exited = (child: ChildProcess) => new Promise<void>((done) => child.exitCode !== null || child.signalCode !== null ? done() : child.once('exit', () => done()));

/** The native app with the book open: a process of its own that holds the flock until it is killed. */
async function nativeHolder(file: string) {
  await mkdir(join(file, '..'), { recursive: true });
  const holder = spawn('/usr/bin/lockf', ['-k', '-s', '-t', '0', file, '/bin/sh', '-c', 'echo held; exec /bin/sleep 60'], { stdio: ['ignore', 'pipe', 'ignore'], detached: true });
  const held = await new Promise<boolean>((done) => { holder.stdout.once('data', () => done(true)); holder.once('exit', () => done(false)); });
  return { held, holder };
}
/** As a process that ends without a word: `lockf` and what it runs, which are a group of their own. */
async function crash(holder: ChildProcess) {
  process.kill(-holder.pid!, 'SIGKILL');
  await exited(holder);
}
/** Whether the lock can be had right now, as the native app asks. */
const free = (file: string) => new Promise<boolean>((done) => spawn('/usr/bin/lockf', ['-k', '-s', '-t', '0', file, '/usr/bin/true']).once('exit', (code) => done(code === 0)));
async function eventually(what: () => Promise<boolean>, message: string) {
  const until = Date.now() + 5000;
  while (!await what()) { assert.ok(Date.now() < until, message); await new Promise((done) => setTimeout(done, 25)); }
}

/** This app in a process of its own, which opens the book when told and says how that went. */
async function electron(root: string) {
  const output = await mkdtemp(join(resolve('.build'), 'shared-lock-'));
  const helper = join(output, 'open.mjs');
  await build({ stdin: { contents: `
    import { acquireProjectLock, configurePersistence } from './desktop/persistence';
    configurePersistence(process.argv[3]);
    process.on('message', async (message) => {
      if (message === 'release') { await release?.(); process.exit(0); }
      try { release = await acquireProjectLock(process.argv[2]); process.send({ locked: true }); }
      catch (error) { process.send({ error: error.message }); }
    });
    let release;
    process.send({ ready: true });
  `, resolveDir: resolve('.') }, outfile: helper, bundle: true, packages: 'external', platform: 'node', format: 'esm' });
  const next = (child: ChildProcess) => new Promise<{ ready?: true; locked?: true; error?: string }>((done) => child.once('message', done));
  return {
    output, next,
    async start(book: string) {
      const child = fork(helper, [book, join(root, 'user/persistence')], { silent: true });
      await next(child);
      return child;
    },
  };
}

test('the native app first: this app is refused, and has the book once the native app is gone, however it went', onlyMac, async () => {
  const { root, book, file } = await fixture();
  try {
    const { held, holder } = await nativeHolder(await file());
    assert.ok(held);
    try {
      await assert.rejects(acquireProjectLock(book), /already open for editing in another ImageFlow session/);
      // Nothing of this app's own lock was begun.
      assert.deepEqual(await readdir(join(root, 'user')), ['books']);
    } finally { await crash(holder); }
    // The kernel dropped it with the process: nothing is left to judge.
    await eventually(async () => free(await file()), 'the lock stayed');
    const release = await acquireProjectLock(book);
    await release();
  } finally { await rm(root, { recursive: true, force: true }); }
});

test('this app first: the native app is refused until the book is closed here', onlyMac, async () => {
  const { root, book, books, file } = await fixture();
  try {
    const release = await acquireProjectLock(book), path = await file();
    assert.equal(await free(path), false, 'the native app would have taken the lock');
    assert.equal((await nativeHolder(path)).held, false);
    // The lock is the folder's, wherever it is called.
    const moved = join(root, 'Renamed.imageflow');
    await rename(book, moved);
    assert.equal(join(writersFolder(books), writerLockName(await stat(moved, { bigint: true }))), path);
    await rename(moved, book);
    await release();
    assert.equal(await free(path), true, 'the lock is free as soon as the release has returned');
    await release();
    const native = await nativeHolder(path);
    assert.ok(native.held);
    await crash(native.holder);
  } finally { await rm(root, { recursive: true, force: true }); }
});

test('this app, killed with the book open, leaves it free for the native app', onlyMac, async () => {
  const { root, book, file } = await fixture();
  await mkdir(resolve('.build'), { recursive: true });
  const app = await electron(root);
  try {
    const child = await app.start(book);
    const answer = app.next(child);
    child.send('open');
    assert.deepEqual(await answer, { locked: true });
    assert.equal(await free(await file()), false);
    child.kill('SIGKILL');
    await exited(child);
    // The holder reads the app's pipe to its end, which is now.
    await eventually(async () => free(await file()), 'the lock outlived the app');
    // This app's own record is still there, and its owner does not answer: the next open replaces it.
    const release = await acquireProjectLock(book);
    await release();
  } finally { await rm(root, { recursive: true, force: true }); await rm(app.output, { recursive: true, force: true }); }
});

test('both at the same moment: one has the book, whichever it is', onlyMac, async () => {
  const { root, book, file } = await fixture();
  await mkdir(resolve('.build'), { recursive: true });
  const app = await electron(root);
  const children: ChildProcess[] = [];
  try {
    const path = await file();
    for (let round = 0; round < 8; round++) {
      const child = await app.start(book);
      children.push(child);
      const answer = app.next(child);
      // Neither waits for the other.
      child.send('open');
      const native = await nativeHolder(path);
      const opened = await answer;
      assert.equal(Number(native.held) + Number(!!opened.locked), 1, 'round ' + round + ': ' + JSON.stringify({ native: native.held, opened }));
      if (native.held) await crash(native.holder);
      child.send('release');
      await exited(child);
      await eventually(() => free(path), 'the lock stayed after round ' + round);
    }
    // And two copies of this app.
    const pair = [await app.start(book), await app.start(book)];
    children.push(...pair);
    const answers = pair.map(app.next);
    for (const child of pair) child.send('open');
    const results = await Promise.all(answers);
    assert.equal(results.filter((result) => result.locked).length, 1, JSON.stringify(results));
    for (const child of pair) { child.send('release'); await exited(child); }
  } finally {
    for (const child of children) { child.kill('SIGKILL'); await exited(child); }
    await rm(root, { recursive: true, force: true });
    await rm(app.output, { recursive: true, force: true });
  }
});

test('a book that cannot be locked is not opened for editing', onlyMac, async () => {
  const { root, book, books } = await fixture();
  try {
    // A Mac without the tool.
    await assert.rejects(holdWriterLock(books, book, 'darwin', join(root, 'no-lockf')), /could not lock this book for editing.*did not start/);
    // A tool that cannot take the lock, as on a volume without locks: it ends with another answer than "taken".
    await assert.rejects(holdWriterLock(books, book, 'darwin', '/usr/bin/false'), /could not lock this book for editing.*answered 1/);
    // Where there is no native app there is nothing to take.
    const release = await holdWriterLock(join(root, 'elsewhere'), book, 'linux');
    await release!();
    await assert.rejects(stat(join(root, 'elsewhere')), { code: 'ENOENT' });
  } finally { await rm(root, { recursive: true, force: true }); }
});

/** Ends the `lockf` that holds this lock for the app, and nothing else: what no signal to the app does. */
const killHolder = (file: string) => new Promise<void>((done, fail) => execFile('/usr/bin/pkill', ['-KILL', '-f', '^/usr/bin/lockf .*' + file.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')],
  (error) => error ? fail(new Error('No holder of ' + file + ' was found to end.', { cause: error })) : done()));

test('a holder that ends alone is replaced, and the book stays this app\'s', onlyMac, async () => {
  const { root, book, books, file } = await fixture();
  try {
    const release = (await holdWriterLock(books, book))!;
    assert.equal(release.lost(), false);
    await killHolder(await file());
    await eventually(async () => release.lost() === false && !await free(await file()), 'The lock was not taken again after its holder ended.');
    await release();
    await eventually(async () => free(await file()), 'The lock was not given back.');
  } finally { await rm(root, { recursive: true, force: true }); }
});

test('a lock that the other app took while its holder was gone is lost: nothing more is saved to the book', onlyMac, async () => {
  const { root, book, file } = await fixture();
  try {
    // A `lockf` that finds the lock taken once the flag is there: the native app was faster to take it than this one to take it again.
    const flag = join(root, 'taken'), tool = join(root, 'lockf');
    await writeFile(tool, '#!/bin/sh\n[ -e "' + flag + '" ] && exit 75\nexec /usr/bin/lockf "$@"\n');
    await chmod(tool, 0o755);
    const release = await acquireProjectLock(book, tool);
    try {
      assert.equal(await holdsProjectLock(book), true);
      await writeFile(flag, '');
      await killHolder(await file());
      await eventually(async () => !await holdsProjectLock(book), 'The book still counted as locked after its holder ended.');
      // Long enough for the attempt to take it again to have been refused.
      await eventually(async () => free(await file()), 'The lock was not let go.');
      const bytes = Buffer.from('{}');
      await assert.rejects(persistProjectManifests(book, { 'project.json': bytes, 'photos.json': bytes }, { 'project.json': bytes, 'photos.json': bytes }), { message: lostLockMessage });
      assert.equal(await holdsProjectLock(book), false);
    } finally { await release(); }
  } finally { await rm(root, { recursive: true, force: true }); }
});
