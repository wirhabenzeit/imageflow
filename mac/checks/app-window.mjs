// The app in its window on a disposable book, for checks: its test control (IMAGEFLOW_TEST_CONTROL), what a check waits
// for, and its end, which takes the whole process group and the folder with it.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { copySample } from '../../desktop/sample-book.mjs';

/** Opens a copy of the starter book, changed by `prepare(book)`, and gives `use` the app. */
export async function withApp({ webkit = false, prepare }, use) {
  const dir = await mkdtemp(join(tmpdir(), 'imageflow-window-'));
  let child, exited;
  try {
    const book = join(dir, 'Book.imageflow');
    await copySample(resolve('sample/starter'), book);
    await prepare?.(book);
    child = spawn(resolve(`.build/${webkit ? 'mac-webkit' : 'mac'}/ImageFlow.app/Contents/MacOS/ImageFlow`),
      ['--work', join(dir, 'work'), '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'),
        ...(webkit ? [] : ['--use-mock-keychain', '--disable-background-networking'])],
      { env: { ...process.env, IMAGEFLOW_BOOK: book, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') },
        stdio: ['pipe', 'ignore', 'pipe'], detached: true });
    exited = new Promise((done) => child.once('exit', done));
    let pending;
    createInterface({ input: child.stderr }).on('line', (line) => {
      if (line.startsWith('TEST ')) pending?.(JSON.parse(line.slice(5)));
      else console.error(line);
    });
    const request = (command) => new Promise((done, reject) => {
      const timer = setTimeout(() => reject(new Error('No reply to ' + JSON.stringify(command))), 30_000);
      pending = (result) => {
        clearTimeout(timer);
        pending = undefined;
        if (result.error) reject(new Error(result.error));
        else done(result);
      };
      child.stdin.write(JSON.stringify(command) + '\n');
    });
    const app = {
      child, dir, request,
      /** The value of an expression in the editor page. */
      evaluate: async (expression) => JSON.parse((await request({ cmd: 'eval', script: `(async () => JSON.stringify(await (${expression}) ?? null))()` })).result),
      async until(what, read, done = Boolean, timeout = 60_000) {
        const deadline = Date.now() + timeout;
        let value;
        do {
          value = await read();
          if (done(value)) return value;
          await sleep(50);
        } while (Date.now() < deadline);
        assert.fail(what + ' did not happen: ' + JSON.stringify(value));
      },
      settled: () => app.until('the app settling', () => request({ cmd: 'sidebar', op: 'state' }), (now) => now.ready && now.rendered && now.aligned, 120_000),
      async quit() {
        await request({ cmd: 'close' });
        assert.equal(await Promise.race([exited, sleep(15_000, 'running', { ref: false })]), 0, 'the app did not quit');
      },
    };
    return await use(app);
  } finally {
    if (child && child.exitCode === null && child.signalCode === null) {
      try { process.kill(-child.pid, 'SIGKILL'); } catch { /* already gone */ }
      await Promise.race([exited, sleep(5000, undefined, { ref: false })]);
    }
    await rm(dir, { recursive: true, force: true, maxRetries: 3 });
  }
}
