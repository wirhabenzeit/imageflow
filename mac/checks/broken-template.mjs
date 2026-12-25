// Breaks the template of an open disposable starter book, as an outside edit would, and checks that closing the window
// still quits the app within a few seconds and leaves no service behind: with a template that failed to load (looping,
// or with declarations that do not validate) and with one still loading, also while a sheet waits for it to open (#593).
// Usage: npm run build && bash mac/build.sh && node mac/checks/broken-template.mjs (opens a window; the Mac must be unlocked)
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

// A close takes a fraction of a second, whatever the template does: less than CEF's own 5 s wait for a browser that
// does not close (#595), and far less than the template's limit of 30 s.
const limitMs = 4_000;

const looping = (source) => source + '\n;for (;;) {}\n';
const invalid = (source) => {
  const changed = source.replace(/version: '[^']+',/, "version: '',");
  assert.notEqual(changed, source, 'the starter declares a version');
  return changed;
};

const cases = [
  // The starter saves no cover: without the template's word for it, the last sheet's index would point past the list.
  { name: 'declarations that do not validate, on the last sheet', change: invalid, last: true, error: /^Template → version/ },
  { name: 'a looping template that failed', change: looping, error: /did not finish within 30 s/ },
  { name: 'a looping template still loading', change: looping },
  { name: 'a looping template still loading, with a sheet waiting to open', change: looping, navigate: true },
];

/** The document service the app started. */
const serviceOf = (app) => execFileSync('/bin/ps', ['-axo', 'pid=,ppid=,command=']).toString().split('\n')
  .map((line) => /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(line))
  .find((found) => found && Number(found[2]) === app && found[3].includes('worker.mjs'))?.[1];
const running = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };

async function check({ name, change, last, error, navigate }) {
  const dir = await mkdtemp(join(tmpdir(), 'imageflow-broken-template-'));
  const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'),
    ['--work', dir, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking'],
    { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') },
      stdio: ['pipe', 'ignore', 'pipe'], detached: true });
  const output = createInterface({ input: child.stderr });
  const exited = new Promise((done) => child.once('exit', done));
  let pending;
  let bookFolder;
  output.on('line', (line) => {
    if (line.startsWith('TEST ')) return pending?.(JSON.parse(line.slice(5)));
    bookFolder ??= /^ImageFlow document service book: (.+)$/.exec(line)?.[1];
    console.error(line);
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
  const state = () => request({ cmd: 'sidebar', op: 'state' });
  const status = async () => (await request({ cmd: 'chrome' })).status;
  async function until(what, find, timeout = 90_000) {
    const deadline = Date.now() + timeout;
    do {
      const found = await find();
      if (found) return found;
      await sleep(100);
    } while (Date.now() < deadline);
    throw new Error(name + ': timed out waiting for ' + what + '.');
  }
  const settled = () => until('the app to settle', async () => {
    const now = await state();
    return now.ready && now.rendered && now.aligned ? now : undefined;
  });
  let service;
  try {
    let shown = await settled();
    if (last) {
      await request({ cmd: 'sidebar', op: 'select', sheet: shown.ids.length - 1 });
      shown = await settled();
      assert.equal(shown.selection, shown.ids.length - 1);
    }
    const source = join(bookFolder, 'template/index.tsx');
    await writeFile(source, change(await readFile(source, 'utf8')));
    if (error) await until('the template to fail', async () => error.test(await status()));
    else await until('the book to load again', async () => (await status()) === 'Reading the changed book…');
    if (navigate) {
      await request({ cmd: 'sidebar', op: 'select', sheet: shown.selection + 3 });
      await until('the sheet to be asked for', async () => (await state()).opening);
    }
    service = Number(serviceOf(child.pid));
    assert.ok(service, 'the app has its document service');
    const closing = Date.now();
    await request({ cmd: 'close' });
    const code = await Promise.race([exited, sleep(45_000, 'still running', { ref: false })]);
    const took = Date.now() - closing;
    assert.equal(code, 0, name + ': the app did not quit cleanly: ' + code);
    assert.ok(took < limitMs, name + ': quitting took ' + took + ' ms');
    // The service ends once the app is gone; a write still in flight is given its time first.
    await until('the service to end', () => !running(service), 15_000);
    console.log('Closed with ' + name + ': quit in ' + took + ' ms, the service gone ' + (Date.now() - closing) + ' ms after closing.');
  } finally {
    if (child.exitCode === null && child.signalCode === null) {
      try { process.kill(-child.pid, 'SIGKILL'); } catch {}
    }
    if (service && running(service)) process.kill(service, 'SIGKILL');
    await rm(dir, { recursive: true, force: true, maxRetries: 5 });
  }
}

for (const one of cases) await check(one);
console.log('Broken templates passed: the window closes and the app quits with a failed or a loading template.');
