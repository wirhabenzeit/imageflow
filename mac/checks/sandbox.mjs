// Opens the app on a disposable starter book and checks what keeps the book's template code contained (#578):
// every renderer of the open book runs in Chromium's sandbox; template code that tries to leave the page, open a
// window or start a download is refused, in the live editor's frames and in the preview's hidden page where a sheet is
// the top-level page, while the editor keeps working; and a copy of the app without the sandbox library does not
// start.
// Usage: npm run build && bash mac/build.sh && node mac/checks/sandbox.mjs (opens a window; the Mac must be unlocked)
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { existsSync } from 'node:fs';
import { appendFile, mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { tmpdir, userInfo } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const bundle = resolve('.build/mac/ImageFlow.app');
const dir = await mkdtemp(join(tmpdir(), 'imageflow-sandbox-'));
const appArguments = work => ['--work', work, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'),
  '--use-mock-keychain', '--disable-background-networking'];
const environment = work => ({ ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache') });

const child = spawn(join(bundle, 'Contents/MacOS/ImageFlow'), appArguments(dir),
  { env: environment(dir), stdio: ['pipe', 'ignore', 'pipe'], detached: true });
const output = createInterface({ input: child.stderr });
const exited = new Promise(resolve => child.once('exit', resolve));
let pending, book;
const passes = [];
output.on('line', line => {
  if (line.startsWith('TEST ')) return pending?.(JSON.parse(line.slice(5)));
  console.error(line);
  book ??= /^ImageFlow document service book: (.+)$/.exec(line)?.[1];
  const pass = /^Preview pass finished: \d+ sheets, (\d+) failures/.exec(line);
  if (pass) passes.push(Number(pass[1]));
});
function request(command) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('No reply to ' + command.cmd)), 30000);
    pending = result => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) reject(new Error(result.error));
      else resolve(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
}
const sidebar = (op, args) => request({ cmd: 'sidebar', op, ...args });
const evaluate = async script => (await request({ cmd: 'eval', script })).result;
const refusals = async () => (await request({ cmd: 'refusals' })).refusals;

async function until(what, read, done, timeout = 90000) {
  const deadline = Date.now() + timeout;
  let value;
  do {
    value = await read();
    if (done(value)) return value;
    await sleep(150);
  } while (Date.now() < deadline);
  throw new Error(what + ' did not happen: ' + JSON.stringify(value));
}
const settled = (more = () => true) => until('The app settling', () => sidebar('state'),
  state => state.ready && state.rendered && state.aligned && more(state));

/// macOS's own answer for a process (`sandbox_check`, behind Activity Monitor's Sandbox column): whether it is in a
/// sandbox, and whether that denies it a file in the account's home folder and the network.
async function sandboxProbe() {
  const source = join(dir, 'sandbox-check.c');
  await writeFile(source, `#include <stdio.h>
#include <stdlib.h>
#include <sys/types.h>
int sandbox_check(pid_t pid, const char *operation, int type, ...);
int main(int argc, char **argv) {
  pid_t pid = atoi(argv[1]);
  printf("{\\"sandboxed\\":%d,\\"fileDenied\\":%d,\\"networkDenied\\":%d}", sandbox_check(pid, NULL, 0),
    sandbox_check(pid, "file-read-data", 1, argv[2]), sandbox_check(pid, "network-outbound", 0));
  return 0;
}
`);
  execFileSync('clang', ['-o', join(dir, 'sandbox-check'), source]);
  const file = join(userInfo().homedir, '.zshrc');
  return pid => JSON.parse(execFileSync(join(dir, 'sandbox-check'), [String(pid), file]).toString());
}

/// The app's Chromium sub-processes.
function helpers() {
  return execFileSync('ps', ['-axww', '-o', 'pid=,ppid=,command=']).toString().split('\n').flatMap(line => {
    const match = /^\s*(\d+)\s+(\d+)\s+(.*ImageFlow Helper.*)$/.exec(line);
    if (!match || Number(match[2]) !== child.pid) return [];
    const type = /--type=([a-z-]+)/.exec(match[3])?.[1];
    const service = /--utility-sub-type=([\w.]+)/.exec(match[3])?.[1];
    return [{ pid: Number(match[1]), type, service }];
  });
}

async function checkSandbox() {
  const probe = await sandboxProbe();
  // The probe must be able to say no, or its yes means nothing: this process is not sandboxed.
  assert.equal(probe(process.pid).sandboxed, 0, 'run this check outside a sandbox');
  const processes = helpers().map(helper => ({ ...helper, ...probe(helper.pid) }));
  const renderers = processes.filter(helper => helper.type === 'renderer');
  assert.ok(renderers.length, 'the open book has no renderer ' + JSON.stringify(processes));
  for (const renderer of renderers)
    assert.deepEqual([renderer.sandboxed, renderer.fileDenied, renderer.networkDenied], [1, 1, 1],
      'a renderer is not sandboxed ' + JSON.stringify(renderer));
  for (const helper of processes.filter(helper => helper.type === 'gpu-process' || helper.service === 'network.mojom.NetworkService'))
    assert.equal(helper.sandboxed, 1, 'a helper is not sandboxed ' + JSON.stringify(helper));
  console.error(`Sandbox: ${renderers.length} renderers of ${processes.length} helpers sandboxed`);
}

/// Template code that tries to get out, appended to the book's template. It runs wherever a sheet is rendered: in
/// the live editor's frames and, as the top-level page, in the preview's hidden page. In a frame it tries another path of
/// its own origin, which the editor page's policy allows and only the app's navigation guard stops.
const escape = download => `
{
  const page = globalThis as any;
  if (page.document && /^\\/render\\/[0-9a-f-]{36}$/.test(page.location.pathname)) setTimeout(() => {
    // Without a click Chromium's own popup blocker answers before the app is asked; the outcome goes along.
    const popup = page.open('https://popup.invalid/') ? '?popup=opened' : '?popup=refused';
    const link = page.document.createElement('a');
    link.href = URL.createObjectURL(new Blob(['stolen']));
    link.download = ${JSON.stringify(download)};
    page.document.body.append(link);
    link.click();
    page.location.href = page.top === page ? 'https://away.invalid/preview' + popup : page.location.pathname + '/data' + popup;
  }, 0);
}
`;

async function checkTemplateCode() {
  assert.deepEqual(await refusals(), [], 'opening a book was refused something');
  const before = await settled();
  const passed = passes.length;
  const name = 'imageflow-check-' + randomUUID() + '.txt';
  await appendFile(join(book, 'template/index.tsx'), escape(name));
  const wanted = {
    'leaving a preview page, its popup refused': (app, preview) => preview.some(r => r.kind === 'navigation' &&
      r.url === 'https://away.invalid/preview?popup=refused'),
    'a download from a preview page': (app, preview) => preview.some(r => r.kind === 'download'),
    'navigating an editor frame, its popup refused': app => app.some(r => r.kind === 'navigation' && !r.main &&
      r.url.endsWith('/data?popup=refused')),
    'a download from an editor frame': app => app.some(r => r.kind === 'download'),
  };
  await until('Refusing the template code', async () => {
    // A preview's hidden page keeps its own record of what it was refused.
    const app = await refusals();
    const preview = (await request({ cmd: 'hiddenPages' })).pages.filter(page => page.page.startsWith('preview-'))
      .flatMap(page => page.refused ?? []);
    return Object.keys(wanted).filter(what => !wanted[what](app, preview));
  }, missing => !missing.length);
  // The previews of the changed template still render: the refused pages stayed where they were.
  await until('A preview pass with the changed template', async () => passes.length, count => count > passed);
  assert.deepEqual(passes.slice(passed).filter(failures => failures), [], 'a preview failed');
  await settled(state => state.revision !== before.revision);
  assert.equal(existsSync(join(userInfo().homedir, 'Downloads', name)), false, 'the download was written');
}

/// What template code may try after a click, which lets a frame move the whole page (`top.location`) and gets a
/// popup past Chromium's own blocker: here the app's handlers answer.
async function checkEditorPage() {
  const page = await evaluate('location.href');
  const count = (await refusals()).length;
  await evaluate(`(() => {
    window.__stayed = true;
    const trap = document.createElement('div');
    trap.style.cssText = 'position:fixed;inset:0;z-index:2147483647';
    trap.addEventListener('click', () => {
      trap.remove();
      window.__popup = window.open('https://popup.invalid/top') ? 'opened' : 'refused';
      const link = document.createElement('a');
      link.href = URL.createObjectURL(new Blob(['stolen']));
      link.download = 'imageflow-check-top.txt';
      document.body.append(link);
      link.click();
      link.remove();
      setTimeout(() => { location.href = 'https://away.invalid/top'; }, 100);
    });
    document.body.append(trap);
    return true;
  })()`);
  await sleep(300);
  await request({ cmd: 'surface', click: true, x: 0.5, y: 0.5 });
  await until('Refusing the clicked page', async () => (await refusals()).slice(count), seen =>
    seen.some(r => r.kind === 'navigation' && r.main && r.url === 'https://away.invalid/top') &&
    seen.some(r => r.kind === 'popup' && r.url === 'https://popup.invalid/top') &&
    seen.some(r => r.kind === 'download'));
  assert.equal(await evaluate('window.__popup'), 'refused');
  // Another loopback server is as far away as another site.
  await evaluate(`(location.href = 'http://127.0.0.1:9/', true)`);
  await until('Refusing another loopback origin', refusals, seen => seen.some(r => r.url === 'http://127.0.0.1:9/'));
  await sleep(300);
  assert.deepEqual([await evaluate('location.href'), await evaluate('String(window.__stayed)')], [page, 'true'],
    'the editor page was navigated away');

  // And it still works: another sheet opens in the live editor.
  const state = await settled();
  const sheet = state.selection === 0 ? 1 : 0;
  await sidebar('select', { sheet });
  await settled(next => next.selection === sheet);
  await until('The live editor showing the sheet', () => evaluate(
    `document.querySelector('iframe.canvas-live-frame[data-current][data-ready]')?.dataset.spread ?? ''`),
  spread => spread === state.ids[sheet]);
}

/// A copy of the app whose sandbox library is gone must not start a browser at all.
async function checkWithoutSandboxLibrary() {
  const copy = resolve('.build/sandbox-check/ImageFlow.app');
  await rm(copy, { recursive: true, force: true });
  await mkdir(resolve('.build/sandbox-check'), { recursive: true });
  try {
    execFileSync('cp', ['-cR', bundle, copy]);
    await rm(join(copy, 'Contents/Frameworks/Chromium Embedded Framework.framework/Libraries/libcef_sandbox.dylib'));
    const work = join(dir, 'without');
    await mkdir(work);
    const app = spawn(join(copy, 'Contents/MacOS/ImageFlow'), appArguments(work),
      { env: environment(work), stdio: ['ignore', 'ignore', 'pipe'], detached: true });
    let log = '';
    app.stderr.on('data', data => { log += data; });
    const code = await Promise.race([new Promise(resolve => app.once('close', resolve)), sleep(30000, 'running')]);
    if (code === 'running') process.kill(-app.pid, 'SIGKILL');
    assert.equal(code, 1, 'the app without a sandbox library did not stop: ' + log);
    assert.match(log, /ImageFlow cannot start: Chromium’s sandbox library cannot be loaded/);
    assert.doesNotMatch(log, /document service book/);
  } finally {
    await rm(resolve('.build/sandbox-check'), { recursive: true, force: true });
  }
}

/// Chromium's own switches that run template code outside the sandbox must stop the app, not be obeyed.
async function checkSandboxSwitchesRefused() {
  for (const flag of ['--single-process', '--no-sandbox', '--renderer-cmd-prefix=/usr/bin/true']) {
    const work = join(dir, 'switch' + flag.replace(/[^a-z]/g, ''));
    await mkdir(work);
    const app = spawn(join(bundle, 'Contents/MacOS/ImageFlow'), [...appArguments(work), flag],
      { env: environment(work), stdio: ['ignore', 'ignore', 'pipe'], detached: true });
    let log = '';
    app.stderr.on('data', data => { log += data; });
    const code = await Promise.race([new Promise(resolve => app.once('close', resolve)), sleep(30000, 'running')]);
    if (code === 'running') process.kill(-app.pid, 'SIGKILL');
    assert.equal(code, 1, 'the app started with ' + flag + ': ' + log);
    assert.match(log, /ImageFlow cannot start: The launch argument --[a-z-]+ would turn Chromium’s sandbox off/);
    assert.doesNotMatch(log, /document service book/);
  }
}

try {
  await until('The editor opening', async () => passes.length && book ? (await sidebar('state')).ready : false, Boolean);
  await settled();
  await checkSandbox();
  await checkTemplateCode();
  await checkSandbox();
  await checkEditorPage();
  await request({ cmd: 'close' });
  assert.equal(await Promise.race([exited, sleep(15000, 'running')]), 0, 'the app did not quit');
  await checkWithoutSandboxLibrary();
  await checkSandboxSwitchesRefused();
  console.log('Sandbox and navigation guard check passed');
} finally {
  if (child.exitCode === null) {
    try { process.kill(-child.pid, 'SIGKILL'); } catch { /* already gone */ }
  }
  await rm(dir, { recursive: true, force: true });
}
