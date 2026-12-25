// The CEF app needs no browser outside itself: with none to be found, it opens the starter book, renders its previews,
// checks it and exports a PDF, and its process tree holds nothing but the app, its own helpers and the service's Node.
// Usage: npm run build && bash mac/build.sh && node mac/checks/one-browser.mjs (opens a window; the Mac must be unlocked)
import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { once } from 'node:events';
import { chmod, mkdir, mkdtemp, open, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { promisify } from 'node:util';

const run = promisify(execFile);
const dir = await mkdtemp(join(tmpdir(), 'imageflow-one-browser-'));
const home = join(dir, 'home');
const browsers = join(dir, 'no-browsers');
await Promise.all([home, browsers].map((path) => mkdir(path, { recursive: true })));
// In place of the browser the service would drive (mac/service/chromium.ts): a launch leaves a note and fails. The
// variable comes before any lookup in the account's Playwright cache, which stays as it is.
const launched = join(dir, 'launched');
const tripwire = join(dir, 'no-browser');
await writeFile(tripwire, '#!/bin/sh\necho "$@" >> "' + launched + '"\nexit 1\n');
await chmod(tripwire, 0o755);
// Neither the app nor its service touches the account's own ImageFlow folder.
const env = { ...process.env, HOME: home, CFFIXED_USER_HOME: home, IMAGEFLOW_TEST_CONTROL: '1',
  IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache'), PLAYWRIGHT_BROWSERS_PATH: browsers, PLAYWRIGHT_CHROMIUM_EXECUTABLE: tripwire };
delete env.IMAGEFLOW_BOOK;
delete env.IMAGEFLOW_EDIT;

const bundle = resolve('.build/mac/ImageFlow.app');
const startedAt = Date.now();
const child = spawn(join(bundle, 'Contents/MacOS/ImageFlow'),
  ['--work', dir, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'),
    '--use-mock-keychain', '--disable-background-networking'],
  { env, stdio: ['pipe', 'ignore', 'pipe'], detached: true });
const exited = new Promise((done) => child.once('exit', done));

// Every process of the app's tree, looked at often: a browser would be a child of the service.
const seen = new Map();
let servicePid;
async function sample() {
  const { stdout } = await run('/bin/ps', ['-axo', 'pid=,ppid=,state=,rss=,command='], { maxBuffer: 1 << 24 });
  const all = stdout.split('\n').map((line) => /^\s*(\d+)\s+(\d+)\s+(\S+)\s+(\d+)\s+(.*)$/.exec(line)).filter(Boolean)
    .map(([, pid, ppid, state, rss, command]) => ({ pid: Number(pid), ppid: Number(ppid), state, rss: Number(rss), command }));
  const tree = new Set([child.pid]);
  for (let grew = true; grew;) {
    grew = false;
    for (const { pid, ppid } of all) if (!tree.has(pid) && tree.has(ppid)) { tree.add(pid); grew = true; }
  }
  const live = all.filter(({ pid, state }) => tree.has(pid) && !state.startsWith('Z'));
  for (const found of live) {
    seen.set(found.pid + ' ' + found.command, found);
    if (found.ppid === child.pid && found.command.includes('worker.mjs')) servicePid = found.pid;
  }
  return live;
}
let sampling = true;
const sampled = (async () => {
  while (sampling) {
    await sample();
    await sleep(100);
  }
})();
/** What is neither the app's own bundle, the service's Node and its bundler, nor one of macOS's own command-line
 *  tools (the service asks diskutil about a volume), none of which is a browser. */
const foreign = () => [...seen.values()].map(({ command }) => command).filter((command) =>
  !command.startsWith(bundle + '/') && !command.startsWith(process.execPath + ' ') && !/^\/(usr|bin|sbin)\//.test(command)
  && !/^\S.*\/node_modules\/(@esbuild\/[^/]+\/bin\/)?esbuild[ /]/.test(command)
  // ps gives a process that is ending no path, only the first letters of its name: judged by those alone.
  && !(/^\([^/]*\)$/.test(command) && !/chrom|headless|firefox|safari|webkit|edge|brave|opera/i.test(command)));

const output = createInterface({ input: child.stderr });
let log = '';
let pending;
output.on('line', (line) => {
  if (line.startsWith('TEST ')) return pending?.(JSON.parse(line.slice(5)));
  log += line + '\n';
  if (process.env.VERBOSE) console.error(line);
});
const request = (command) => new Promise((done, fail) => {
  const timer = setTimeout(() => fail(new Error('No reply to ' + JSON.stringify(command))), 60_000);
  pending = (result) => {
    clearTimeout(timer);
    pending = undefined;
    if (result.error) fail(new Error(result.error));
    else done(result);
  };
  child.stdin.write(JSON.stringify(command) + '\n');
});
async function until(what, read, ok, timeout = 120_000) {
  const deadline = Date.now() + timeout;
  let value;
  do {
    value = await read();
    if (ok(value)) return value;
    assert.equal(child.exitCode, null, 'the app ended while waiting for ' + what + '\n' + log.slice(-3000));
    await sleep(100);
  } while (Date.now() < deadline);
  throw new Error('Timed out waiting for ' + what + ': ' + JSON.stringify(value)?.slice(0, 2000) + '\n' + log.slice(-3000));
}
const sidebar = () => request({ cmd: 'sidebar', op: 'state' });
const running = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };

try {
  await until('the book to open', sidebar, (state) => state.ready);
  const openedMs = Date.now() - startedAt;
  await until('the previews', sidebar, (state) => state.ready && state.rendered);
  const previewsMs = Date.now() - startedAt;
  await sleep(3000);
  const service = (await sample()).find(({ pid }) => pid === servicePid);
  assert.ok(service, 'the app has its document service');
  console.log('Opened the starter book in ' + openedMs + ' ms, its previews in ' + previewsMs
    + ' ms; the service then holds ' + Math.round(service.rss / 1024) + ' MB.');

  const state = () => request({ cmd: 'check', op: 'state' });
  await until('the check the app runs on opening', state, (check) => check.ready && !check.checking);
  await request({ cmd: 'check', op: 'run' });
  const checked = await until('a check', state, (check) => check.ready && !check.checking, 300_000);
  assert.equal(checked.state, 'ready', JSON.stringify(checked));

  const pdf = join(dir, 'content.pdf');
  await request({ cmd: 'export', op: 'run', path: pdf });
  const exported = await until('the export', () => request({ cmd: 'export', op: 'state' }), (job) => !job.exporting, 300_000);
  assert.match(exported.outcome, /^saved:/, JSON.stringify(exported));
  const file = await open(pdf);
  const header = Buffer.alloc(5);
  await file.read(header, 0, 5, 0);
  await file.close();
  assert.equal(String(header), '%PDF-');

  await request({ cmd: 'close' });
  assert.equal(await Promise.race([exited, sleep(30_000, 'still running', { ref: false })]), 0, 'the app did not quit cleanly');
  sampling = false;
  await sampled;
  const left = () => [...seen.values()].filter(({ pid }) => running(pid)).map(({ command }) => command);
  for (const end = Date.now() + 15_000; left().length && Date.now() < end;) await sleep(100);
  assert.deepEqual(left(), [], 'processes of the app’s tree that stayed');
  const tried = await readFile(launched, 'utf8').catch(() => '');
  assert.equal(tried, '', 'the service tried to start a browser:\n' + tried);
  assert.deepEqual(foreign(), [], 'processes that are not the app’s own');
  console.log('One browser passed: opened, previewed, checked and exported with no browser outside the app ('
    + seen.size + ' processes seen, all the app’s own or the service’s Node).');
} finally {
  sampling = false;
  if (child.exitCode === null && child.signalCode === null) {
    try { process.kill(-child.pid, 'SIGKILL'); } catch { /* gone */ }
  }
  if (servicePid && running(servicePid)) process.kill(servicePid, 'SIGKILL');
  if (process.env.KEEP) console.error('Kept ' + dir);
  else await rm(dir, { recursive: true, force: true, maxRetries: 5 });
}
