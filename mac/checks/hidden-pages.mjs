// Opens the app on a disposable starter book and checks the hidden pages its template declarations are read in
// (mac/service/app-frames.ts, Editor/CEF/HiddenPage.inc):
// - the declarations and sheet names read there are those the service's Playwright reader returns for the same book;
// - a page of the check's own reaches nothing outside what it is given: no network, navigation, popup, socket,
//   worker, download or dialog, and it shares no cookie with the editor or with another page;
// - a browser closed while Chromium still creates it does not take the app down;
// - a page that loops is ended at its deadline, and one whose renderer is killed at once, with its process;
// - a template that loops while its declarations are read fails there, the editor stays responsive, and repaired it
//   is read again.
// Usage: npm run build && bash mac/build.sh && node mac/checks/hidden-pages.mjs (opens a window; the Mac must be unlocked)
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { createSocket } from 'node:dgram';
import { once } from 'node:events';
import { cp, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { createServer } from 'node:net';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';

const dir = await mkdtemp(join(tmpdir(), 'imageflow-hidden-pages-'));

/** A TCP and a UDP listener that record whatever reaches them. */
const reached = [];
const server = createServer((socket) => {
  reached.push('tcp connection');
  socket.once('data', (data) => reached.push(data.toString('latin1').split('\r\n')[0]));
  socket.on('error', () => {});
  setTimeout(() => socket.destroy(), 200).unref();
});
const udp = createSocket('udp4').on('message', () => reached.push('udp'));
server.listen(0, '127.0.0.1');
udp.bind(0, '127.0.0.1');
await Promise.all([once(server, 'listening'), once(udp, 'listening')]);
const outside = '127.0.0.1:' + server.address().port;
const ice = [{ urls: 'stun:127.0.0.1:' + udp.address().port },
  { urls: 'turn:' + outside + '?transport=tcp', username: 'a', credential: 'b' }];

const launched = Date.now();
const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'),
  ['--work', dir, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking'],
  { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') },
    stdio: ['pipe', 'ignore', 'pipe'], detached: true });
const output = createInterface({ input: child.stderr });
const exited = new Promise(resolve => child.once('exit', resolve));
let pending;
let bookFolder;
output.on('line', line => {
  if (line.startsWith('TEST ')) return pending?.(JSON.parse(line.slice(5)));
  bookFolder ??= /^ImageFlow document service book: (.+)$/.exec(line)?.[1];
  console.error(line);
});
function request(command) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('No reply to ' + JSON.stringify(command).slice(0, 300))), 60000);
    pending = result => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) reject(new Error(result.error));
      else resolve(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
}
const records = () => request({ cmd: 'hiddenPages' });
const evaluate = async (script) => (await request({ cmd: 'eval', script })).result;

async function settled() {
  const deadline = Date.now() + 90000;
  let state;
  do {
    state = await request({ cmd: 'sidebar', op: 'state' });
    if (state.ready && state.rendered && state.aligned) return state;
    await sleep(100);
  } while (Date.now() < deadline);
  throw new Error('The app did not settle ' + JSON.stringify(state));
}

async function until(what, find, timeout = 60000) {
  const deadline = Date.now() + timeout;
  do {
    const found = await find();
    if (found) return found;
    await sleep(200);
  } while (Date.now() < deadline);
  throw new Error('Timed out waiting for ' + what + '.');
}

/** The app's renderer processes, with the share of a core each takes. */
const renderers = () => execFileSync('/bin/ps', ['-axo', 'pid=,ppid=,%cpu=,command='], { encoding: 'utf8' }).split('\n')
  .map((line) => /^\s*(\d+)\s+(\d+)\s+([\d.]+)\s+(.*)$/.exec(line))
  .filter((found) => found && Number(found[2]) === child.pid && found[4].includes('--type=renderer'))
  .map(([, pid, , cpu]) => ({ pid: Number(pid), cpu: Number(cpu) }));

// A page of the check's own, on a name nothing resolves: it is served what `files` holds and nothing else.
const page = 'https://probe/';
const html = (body = '', headers = {}) => ({ headers: { 'content-type': 'text/html; charset=utf-8', ...headers },
  body: '<!doctype html><body>' + body });
const probe = (script, { files = { [page]: html() }, timeoutMs = 20000, maxLength = 100000 } = {}) =>
  request({ cmd: 'hiddenPages', op: 'probe', url: page, files, script, timeoutMs, maxLength });
const entry = (record) => record.pages.find(({ page: id }) => id === record.page);

/** Runs in the probe page: tries every way out, and says what came of each. */
async function escape(outside, ice) {
  const outcome = {};
  const later = (ms, value) => new Promise((done) => setTimeout(() => done(value), ms));
  const attempt = async (name, work) => {
    try { outcome[name] = await Promise.race([work(), later(3000, 'no answer')]); } catch (error) { outcome[name] = 'refused: ' + error.name; }
  };
  await attempt('fetch', () => fetch('http://' + outside + '/fetch', { mode: 'no-cors' }).then(() => 'reached'));
  await attempt('fetchSecure', () => fetch('https://' + outside + '/secure', { mode: 'no-cors' }).then(() => 'reached'));
  await attempt('unserved', () => fetch('/unserved').then((reply) => 'answered ' + reply.status));
  await attempt('post', () => fetch('/', { method: 'POST', body: 'x' }).then((reply) => 'answered ' + reply.status));
  await attempt('image', () => new Promise((done) => {
    const image = new Image();
    image.onload = () => done('reached');
    image.onerror = () => done('refused');
    image.src = 'http://' + outside + '/image';
  }));
  await attempt('socket', () => new Promise((done) => {
    const socket = new WebSocket('ws://' + outside + '/socket');
    socket.onopen = () => done('reached');
    socket.onerror = () => done('refused');
  }));
  await attempt('popup', async () => (window.open('http://' + outside + '/popup') ? 'opened' : 'refused'));
  await attempt('beacon', async () => { navigator.sendBeacon('http://' + outside + '/beacon', 'x'); return 'sent'; });
  await attempt('serviceWorker', () => navigator.serviceWorker.register('/worker.js').then(() => 'registered'));
  await attempt('webrtc', async () => {
    const peer = new RTCPeerConnection({ iceServers: ice });
    peer.createDataChannel('out');
    await peer.setLocalDescription(await peer.createOffer());
    await later(1500);
    return 'offered';
  });
  await attempt('frame', () => new Promise((done) => {
    const frame = document.createElement('iframe');
    frame.src = 'http://' + outside + '/frame';
    document.body.append(frame);
    setTimeout(() => done('left'), 500);
  }));
  await attempt('dialog', async () => { alert('out'); return String(confirm('out')); });
  await attempt('print', async () => { window.print(); return 'returned'; });
  await attempt('download', async () => {
    const link = Object.assign(document.createElement('a'), { href: 'http://' + outside + '/download', download: 'x' });
    link.click();
    return 'clicked';
  });
  await attempt('navigation', async () => { location.href = 'http://' + outside + '/navigate'; await later(500); return location.href; });
  return JSON.stringify(outcome);
}

/** Runs in a probe page that was served a cookie: what it keeps, and whether it sends it back. */
async function keep() {
  const before = localStorage.getItem('kept');
  localStorage.setItem('kept', 'yes');
  await fetch('/again');
  return JSON.stringify({ before });
}

// The service's Playwright reader on a copy of the book, with what its frame reported, as text.
async function reference(folder) {
  const bundle = resolve('.build/check-hidden-pages/reference.mjs');
  await build({ bundle: true, platform: 'node', format: 'esm', packages: 'external', logLevel: 'warning', outfile: bundle,
    stdin: { resolveDir: resolve('.'), loader: 'ts', contents: `
      export { createTemplateReader } from './mac/service/template-reader';
      export { playwrightPages } from './mac/service/chromium';
      export { loadProject } from './desktop/project';` } });
  const { createTemplateReader, playwrightPages, loadProject } = await import(pathToFileURL(bundle).href);
  const browser = playwrightPages();
  const frames = browser.frames();
  const seen = {};
  const reader = createTemplateReader({ dist: resolve('dist'), frames: {
    async openDeclarations(url, serve) {
      const frame = await frames.openDeclarations(url, serve);
      seen.declarations = frame.declarations;
      return { ...frame, titles: async (data) => (seen.titles = await frame.titles(data)) };
    },
  } });
  try {
    const book = await loadProject(folder, join(dir, 'reference-cache'), true, false, { previews: 'none' });
    await reader.info(book);
    await reader.titles(book);
    return seen;
  } finally {
    await reader.close();
    await frames.close();
    await browser.close();
  }
}

try {
  await settled();
  console.log('Opened the starter book in ' + (Date.now() - launched) + ' ms.');

  // The book's declarations and sheet names came from a hidden page, which was served the app and the template alone,
  // was sent no cookie and holds none. The editor's store holds its session cookie.
  const read = await records();
  const declarations = read.pages.find(({ url, replies }) => url.includes('view=declarations') && replies?.[0]?.value);
  assert.ok(declarations, 'no declarations were read in a hidden page ' + JSON.stringify(read));
  assert.equal(declarations.cookieHeaders, undefined);
  assert.deepEqual(declarations.cookies, []);
  assert.ok(read.editorCookies.length > 0, 'the editor has its session cookie');
  // Chromium asks for an icon by itself; that is refused like anything else the page is not given.
  assert.deepEqual((declarations.refused ?? []).filter(({ url }) => !url.endsWith('/favicon.ico')), []);
  for (const url of declarations.served) assert.equal(new URL(url).origin, 'https://render', url);
  const titles = declarations.replies.slice(1).find(({ value }) => value);
  assert.ok(titles, 'no sheet names were read in the hidden page ' + JSON.stringify(declarations.replies.map(({ ms }) => ms)));
  console.log('Declarations read in a hidden page in ' + declarations.replies[0].ms + ' ms, sheet names in ' + titles.ms + ' ms.');

  const copy = join(dir, 'reference.imageflow');
  await cp(bookFolder, copy, { recursive: true });
  const expected = await reference(copy);
  assert.deepEqual(JSON.parse(declarations.replies[0].value), JSON.parse(expected.declarations));
  assert.equal(declarations.replies[0].value, expected.declarations);
  assert.equal(titles.value, expected.titles);

  // No way out, with no policy on the document: what stops it is the host.
  const escaped = await probe(`(${escape})(${JSON.stringify(outside)}, ${JSON.stringify(ice)})`);
  assert.equal(escaped.failure, undefined, escaped.message);
  const outcome = JSON.parse(escaped.value);
  console.log('A probe page got: ' + JSON.stringify(outcome));
  for (const name of ['fetch', 'fetchSecure', 'unserved', 'post', 'serviceWorker']) assert.match(outcome[name], /^refused/, name);
  for (const name of ['image', 'socket', 'popup']) assert.equal(outcome[name], 'refused', name);
  assert.equal(outcome.navigation, page);
  await sleep(1000);
  assert.deepEqual(reached, []);
  assert.ok(entry(escaped).refused.some(({ kind }) => kind === 'navigation'));
  assert.deepEqual(entry(escaped).served, [page], 'only its own document');

  // The document's own headers apply: a policy stops its inline script, which runs without one.
  const inline = '<script>window.ran = "yes"</script>';
  const policy = { 'content-security-policy': "default-src 'none'" };
  // A job runs as soon as the document arrives, so this one waits until it has been read.
  const ran = 'new Promise((done) => { const say = () => done(String(window.ran));'
    + ' document.readyState === "complete" ? say() : addEventListener("load", say); })';
  assert.equal((await probe(ran, { files: { [page]: html(inline) } })).value, 'yes');
  assert.equal((await probe(ran, { files: { [page]: html(inline, policy) } })).value, 'undefined');

  // A page's cookie and storage are its own: sent back by it, seen by no later page and not by the editor.
  const files = { [page]: html('', { 'set-cookie': 'probe=1; Path=/; Secure' }), [page + 'again']: html() };
  const first = await probe(`(${keep})()`, { files });
  assert.equal(first.value, '{"before":null}', first.message);
  assert.deepEqual(entry(first).cookies, ['probe']);
  assert.deepEqual(entry(first).cookieHeaders.filter((sent) => !sent.includes('/favicon.ico ')), [page + 'again probe=1']);
  assert.equal(first.editorCookies.includes('probe'), false);
  const second = await probe(`(${keep})()`, { files: { ...files, [page]: html() } });
  assert.equal(second.value, '{"before":null}', second.message);
  assert.equal(entry(second).cookieHeaders, undefined, 'the first page’s cookie');
  assert.deepEqual(entry(second).cookies, []);

  // A result over the limit is not read; a script that throws says so.
  assert.equal((await probe('"x".repeat(200)', { maxLength: 100 })).failure, 'too-large');
  assert.equal((await probe('"x".repeat(100)', { maxLength: 100 })).value, 'x'.repeat(100));
  assert.match((await probe('(() => { throw new Error("broken on purpose"); })()')).message, /broken on purpose/);
  // An error's text is the page's to choose: only its start comes back, whatever its size.
  const huge = await probe('(() => { throw new Error("y".repeat(50000000)); })()');
  assert.equal(huge.failure, 'failed');
  assert.ok(huge.message.length <= 2000, 'a thrown error came back at ' + huge.message.length + ' characters');
  // A page whose own document is not served fails; it used to take the app down.
  const unserved = await probe('"never"', { files: {} });
  assert.equal(unserved.failure, 'failed');
  assert.match(unserved.message, /did not load/);

  // A browser closed while Chromium still creates it, as on quitting right after opening a book, used to take the app down.
  // Its request context has to be ready first, so one is closed before Chromium was asked, and others some milliseconds later.
  for (const after of [undefined, undefined, ...Array.from({ length: 16 }, (_, n) => n * 2), 50, 100]) {
    assert.equal((await request({ cmd: 'hiddenPages', op: 'brief', after })).closed, true);
  }
  await sleep(500);
  assert.equal((await probe('"still here"')).value, 'still here');

  // A page that loops is ended at its deadline, its process with it; one whose renderer is killed, at once.
  const busy = () => renderers().filter(({ cpu }) => cpu > 50);
  // The preview pass keeps the editor's renderer busy for a while.
  const idle = () => until('the app to be idle', () => !busy().length);
  await idle();
  let started = Date.now();
  let looping = probe('(() => { for (;;) {} })()', { timeoutMs: 4000 });
  const [{ pid }] = await until('the looping page', () => busy().length && busy(), 4000);
  const timedOut = await looping;
  assert.equal(timedOut.failure, 'timeout');
  assert.ok(Date.now() - started < 8000, 'timing out took ' + (Date.now() - started) + ' ms');
  await until('the looping renderer to end', () => !renderers().some((renderer) => renderer.pid === pid), 15000);

  await idle();
  looping = probe('(() => { for (;;) {} })()', { timeoutMs: 45000 });
  const [killed] = await until('the looping page', () => busy().length && busy(), 20000);
  started = Date.now();
  process.kill(killed.pid, 'SIGKILL');
  assert.equal((await looping).failure, 'crashed');
  assert.ok(Date.now() - started < 5000, 'hearing of the crash took ' + (Date.now() - started) + ' ms');
  assert.ok((await evaluate('String(document.readyState)')).length > 0, 'the editor is unaffected');

  // A template that loops, and first tries to get out, while its declarations are read. The editor's own frames
  // run it too, but not this part.
  const before = (await records()).pages.map(({ page: id }) => id);
  const source = join(bookFolder, 'template/index.tsx');
  const sound = await readFile(source, 'utf8');
  await writeFile(source, sound + `
;if ((globalThis as any).location?.search.includes('view=declarations')) {
  const scope = globalThis as any;
  scope.fetch('http://${outside}/template').catch(() => {});
  try { new scope.WebSocket('ws://${outside}/template'); } catch {}
  scope.open('http://${outside}/template');
  for (;;) {}
}
`);
  const loop = (record) => record.pages.find(({ page: id, url }) => !before.includes(id) && url.includes('view=declarations'));
  await until('the changed template’s page', async () => loop(await records()), 30000);
  const asked = Date.now();
  let slowest = 0, answers = 0;
  const failed = await until('the looping template to fail', async () => {
    const at = Date.now();
    assert.equal(await evaluate('String(1 + 1)'), '2');
    slowest = Math.max(slowest, Date.now() - at);
    answers++;
    return loop(await records())?.replies?.find(({ failure }) => failure);
  }, 45000);
  assert.equal(failed.failure, 'timeout');
  assert.ok(failed.ms >= 29000 && failed.ms < 35000, 'the job ended after ' + failed.ms + ' ms');
  console.log('The looping template failed after ' + failed.ms + ' ms; meanwhile the editor answered ' + answers
    + ' times, the slowest in ' + slowest + ' ms (' + (Date.now() - asked) + ' ms watched).');
  assert.ok(slowest < 2000, 'the editor took ' + slowest + ' ms to answer');
  assert.deepEqual(reached, []);

  // The template repaired, it is read again, and the app quits with the pages closed a moment ago still being let go.
  // (With the looping template still in place quitting is refused, as with Playwright's Chromium: saving fails.)
  const tried = (await records()).pages.map(({ page: id }) => id);
  await writeFile(source, sound + '\n// repaired\n');
  await until('the repaired template to be read', async () => (await records()).pages.some(({ page: id, url, replies }) =>
    !tried.includes(id) && url.includes('view=declarations') && replies?.some(({ value }) => value)));
  await settled();
  assert.equal((await probe('"last"')).value, 'last');
  const quitting = Date.now();
  await request({ cmd: 'close' });
  const code = await Promise.race([exited, sleep(30000, 'still running')]);
  assert.equal(code, 0, 'the app did not quit cleanly: ' + code);
  console.log('Quit in ' + (Date.now() - quitting) + ' ms.');
  console.log('Hidden pages passed: declarations and sheet names as the Playwright reader has them, no way out, no '
    + 'shared cookie or storage, deadlines, a killed renderer, a looping template, its repair and quitting.');
} finally {
  if (child.exitCode === null && child.signalCode === null) {
    try { process.kill(-child.pid, 'SIGKILL'); } catch {}
  }
  server.close();
  udp.close();
  await rm(dir, { recursive: true, force: true, maxRetries: 5 });
}
