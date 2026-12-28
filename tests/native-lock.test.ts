import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdir, mkdtemp, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { nativeAppHolds } from '../desktop/native-lock';
import { acquireProjectLock, configurePersistence } from '../desktop/persistence';
import { sourceBookKey } from '../desktop/source-identity';

// A book that the native app has open for editing is refused (docs/development/native-release.md, "Both apps on one Mac").
test('a book whose native writer lock is held is not opened', { skip: process.platform !== 'darwin' && 'the native app is for the Mac' }, async () => {
  const root = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-native-lock-')));
  try {
    const book = join(root, 'Book.imageflow'), books = join(root, 'user/books'), state = join(books, 'A1B2'), lock = join(state, 'writer.lock');
    await mkdir(book);
    await mkdir(state, { recursive: true });
    const key = await sourceBookKey(book), info = await stat(book, { bigint: true });
    const volume = /^volume-(.{36})-/.exec(key)?.[1];
    assert.ok(volume, 'the test folder is on a volume with a UUID');
    // As JSONEncoder writes it: the birth time has more digits than a number of JavaScript holds.
    await writeFile(join(state, 'home.json'), `{"version":1,"path":${JSON.stringify(book)},"folder":{"inode":${info.ino},"birth":${info.birthtimeNs},"volume":"${volume}"},"assigned":true}`);
    await writeFile(lock, '');
    assert.equal(await nativeAppHolds(books, key), false, 'a lock nobody holds');

    // The native app's lock is a flock, which `lockf` takes too.
    const holder = spawn('/usr/bin/lockf', ['-k', lock, '/bin/sleep', '30']);
    try {
      const until = Date.now() + 5000;
      while (!await nativeAppHolds(books, key)) { assert.ok(Date.now() < until, 'the lock was not seen'); await new Promise((done) => setTimeout(done, 50)); }
      assert.equal(await nativeAppHolds(books, key.replace(/\d$/, (digit) => String((Number(digit) + 1) % 10))), false, 'another folder');
      assert.equal(await nativeAppHolds(books, key.replace(/^volume-.{36}/, '16777233')), true, 'a volume this app found no UUID of');
      configurePersistence(join(root, 'user/persistence'));
      await assert.rejects(acquireProjectLock(book), /newer ImageFlow app/);
    } finally {
      holder.kill('SIGKILL');
      await new Promise((done) => holder.once('exit', done));
    }
    // The kernel dropped it with the process: there is no stale lock.
    const until = Date.now() + 5000;
    while (await nativeAppHolds(books, key)) { assert.ok(Date.now() < until, 'the lock stayed'); await new Promise((done) => setTimeout(done, 50)); }
    const release = await acquireProjectLock(book);
    await release();
  } finally { await rm(root, { recursive: true, force: true }); }
});
