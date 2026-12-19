// Headless check of the writer lock of a book edited in place (IMAGEFLOW_EDIT), across the document service's
// processes: a second service is refused, every way the service ends releases the lock, and a killed one does not
// block the next open. tests/mac-service-open-in-place.test.ts covers what is written into the book.
// Usage: npm run build && node mac/checks/open-in-place.mjs
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { cp, mkdtemp, readdir, realpath, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createInterface } from 'node:readline';

const root = fileURLToPath(new URL('../../', import.meta.url));
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-open-in-place-')));
const book = join(work, 'Mine.imageflow');
await cp(join(root, 'tests/compat/books/starter'), book, { recursive: true });
// The service finds the desktop app's folder under HOME: a temporary one, never the real Application Support.
const home = join(work, 'home');
const persistence = join(home, 'Library', 'Application Support', 'ImageFlow', 'persistence');
const workers = new Set();

async function locked() {
  const books = await readdir(persistence).catch(() => []);
  for (const name of books) {
    if ((await readdir(join(persistence, name))).includes('writer.lock')) return true;
  }
  return false;
}

function start() {
  const env = { ...process.env, HOME: home, IMAGEFLOW_EDIT: book, IMAGEFLOW_EDIT_LAUNCH: '1' };
  delete env.IMAGEFLOW_BOOK;
  const worker = spawn(process.execPath, [join(root, 'mac/service/worker.mjs'), join(work, 'edits')], { cwd: root, env, stdio: 'pipe' });
  workers.add(worker);
  let stderr = '';
  worker.stderr.setEncoding('utf8');
  worker.stderr.on('data', (chunk) => { stderr += chunk; });
  const exited = new Promise((resolve) => worker.on('exit', (code, signal) => { workers.delete(worker); resolve({ code, signal }); }));
  const hello = new Promise((resolve) => {
    createInterface({ input: worker.stdout }).on('line', (line) => {
      const message = JSON.parse(line);
      if (message.id === 0) resolve(message);
    });
    void exited.then(() => resolve(undefined));
  });
  return { worker, hello, exited, stderr: () => stderr };
}

async function opened() {
  const service = start();
  const hello = await service.hello;
  assert.ok(hello?.url, 'the service did not open the book: ' + service.stderr());
  assert.equal(hello.book.editsInPlace, true);
  assert.equal(await locked(), true);
  return service;
}

try {
  const first = await opened();
  const second = start();
  const refusal = await second.hello;
  assert.match(refusal?.error ?? '', /already open for editing in another ImageFlow session/);
  assert.deepEqual(await second.exited, { code: 1, signal: null });
  assert.match(second.stderr(), /already open for editing/);
  assert.equal(await locked(), true, 'the refused service removed the lock');

  first.worker.stdin.end();
  assert.deepEqual(await first.exited, { code: 0, signal: null });
  assert.equal(await locked(), false, 'closing stdin left the lock');

  for (const [signal, code] of [['SIGTERM', 143], ['SIGINT', 130], ['SIGHUP', 129]]) {
    const service = await opened();
    service.worker.kill(signal);
    assert.deepEqual(await service.exited, { code, signal: null });
    assert.equal(await locked(), false, signal + ' left the lock');
  }

  const killed = await opened();
  killed.worker.kill('SIGKILL');
  await killed.exited;
  assert.equal(await locked(), true, 'a killed service leaves its record');
  const next = await opened();
  next.worker.stdin.end();
  await next.exited;
  assert.equal(await locked(), false);

  // The app can be gone before the book is open.
  const early = start();
  early.worker.stdin.end();
  assert.deepEqual(await early.exited, { code: 0, signal: null });
  assert.equal(await locked(), false, 'closing stdin during startup left the lock');

  // A signal that arrives while the book is still opening releases the lock too.
  const starting = start();
  while (!await locked()) {
    assert.equal(starting.worker.exitCode, null, starting.stderr());
    await new Promise((resolve) => setTimeout(resolve, 5));
  }
  starting.worker.kill('SIGTERM');
  assert.deepEqual(await starting.exited, { code: 143, signal: null });
  assert.equal(await locked(), false, 'SIGTERM during startup left the lock');

  console.log('Open in place: the writer lock is taken, refused, released and recovered.');
} finally {
  for (const worker of workers) worker.kill('SIGKILL');
  await rm(work, { recursive: true, force: true });
}
