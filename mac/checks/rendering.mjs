// The Book check and PDF export in the app's hidden pages (mac/service/app-frames.ts, Editor/CEF/HiddenPage.inc),
// against the same service rendering in Playwright’s Chromium, which it does without an app that hosts pages:
// - the starter book's check report is the same, and so is its exported PDF: pages, boxes, fonts, pictures and every
//   pixel at 150 dpi;
// - an export cancelled while it renders or prints leaves no file, one whose renderer is killed fails at once, and
//   the next one succeeds;
// - a page given an origin reaches it, without cookies, and nothing else: not another port, by a redirect, a socket
//   or WebRTC;
// - a page is printed only into the service's folder, and cannot open a print dialog.
// Usage: npm run build && bash mac/build.sh && node mac/checks/rendering.mjs (opens a window; the Mac must be unlocked)
// Pixels are compared with poppler's pdftoppm (or mutool), fonts and pictures with pdffonts and pdfimages.
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { existsSync } from 'node:fs';
import { mkdir, mkdtemp, readdir, readFile, rm, stat, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { createServer as createTcpServer } from 'node:net';
import { createSocket } from 'node:dgram';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { pathToFileURL } from 'node:url';
import { setTimeout as sleep } from 'node:timers/promises';
import { isDeepStrictEqual } from 'node:util';
import { connect } from './service-client.mjs';

const require = createRequire(resolve('package.json'));
const { PDFDocument } = require('pdf-lib');
const sharp = require('sharp');
const dir = await mkdtemp(join(tmpdir(), 'imageflow-rendering-'));
// Neither the app nor a service touches the account's own ImageFlow folder. Playwright's browsers stay where they are.
const home = join(dir, 'home');
await mkdir(home, { recursive: true });
const env = { ...process.env, HOME: home, CFFIXED_USER_HOME: home, IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') };
delete env.IMAGEFLOW_BOOK;
delete env.IMAGEFLOW_EDIT;

const tool = (name) => ['/opt/homebrew/bin/' + name, '/usr/local/bin/' + name, '/usr/bin/' + name].find(existsSync);
const [pdftoppm, mutool, pdffonts, pdfimages] = ['pdftoppm', 'mutool', 'pdffonts', 'pdfimages'].map(tool);

async function until(what, read, ok = Boolean, timeout = 120000, interval = 150) {
  const deadline = Date.now() + timeout;
  let value;
  do {
    value = await read();
    if (ok(value)) return value;
    await sleep(interval);
  } while (Date.now() < deadline);
  throw new Error('Timed out waiting for ' + what + ': ' + JSON.stringify(value)?.slice(0, 2000));
}

// The service as the headless checks run it: it says nothing of hidden pages, so it renders in Playwright’s Chromium.
async function withPlaywright(out) {
  await mkdir(out, { recursive: true });
  const worker = spawn(process.execPath, [resolve('mac/service/worker.mjs'), join(out, 'edits')],
    { env, stdio: ['pipe', 'pipe', 'pipe'] });
  let log = '';
  worker.stderr.on('data', (chunk) => { log += chunk; });
  const reports = [];
  const client = connect(worker, { diagnostics: () => log.slice(-3000),
    onEvent: (event, data) => { if (event === 'checkFinished') reports.push(data); } });
  try {
    const opened = await client.open();
    assert.equal(opened.error, undefined, opened.error);
    await client.request('checkBook');
    const report = await until('the service’s check', () => reports.at(-1), Boolean, 300000);
    const started = Date.now();
    const exported = await client.request('exportBook', {}, 300000);
    assert.equal(exported.error, undefined, exported.error);
    const ms = Date.now() - started;
    const pdf = join(out, 'content.pdf');
    assert.equal((await client.request('commitExport', { token: exported.token, path: pdf })).saved, pdf);
    return { report, pdf, ms, errors: exported.errors, warnings: exported.warnings };
  } finally {
    const ended = once(worker, 'exit');
    worker.stdin.end();
    await Promise.race([ended, sleep(20000)]);
    worker.kill('SIGKILL');
  }
}

async function compare(ours, theirs) {
  const [a, b] = await Promise.all([ours, theirs].map(async (path) => PDFDocument.load(await readFile(path), { updateMetadata: false })));
  const boxes = (pdf) => pdf.getPages().map((page) => ['Media', 'Crop', 'Bleed', 'Trim']
    .map((name) => Object.values(page['get' + name + 'Box']())));
  assert.equal(a.getPageCount(), b.getPageCount(), 'page count');
  assert.deepEqual(boxes(a), boxes(b), 'page boxes');
  const sizes = await Promise.all([ours, theirs].map(async (path) => (await stat(path)).size));
  // Fonts by name and type, without the six letters that name a subset; pictures by page, size, colour and encoding.
  const listed = (command, args, path, columns) => execFileSync(command, [...args, path], { encoding: 'utf8', maxBuffer: 1 << 24 })
    .split('\n').slice(2).filter(Boolean).map((line) => columns(line.trim().split(/\s+/)));
  let fonts = 'not compared (no pdffonts)';
  let pictures = 'not compared (no pdfimages)';
  if (pdffonts) {
    const read = (path) => listed(pdffonts, [], path, (fields) => [fields[0].replace(/^[A-Z]{6}\+/, ''), ...fields.slice(1, -2)].join(' ')).sort();
    assert.deepEqual(read(ours), read(theirs), 'fonts');
    fonts = read(ours).length;
  }
  if (pdfimages) {
    const read = (path) => listed(pdfimages, ['-list'], path, (f) => [f[0], f[2], f[3], f[4], f[5], f[6], f[7], f[8]].join(' '));
    assert.deepEqual(read(ours), read(theirs), 'pictures');
    pictures = read(ours).length;
  }
  const raster = pdftoppm ? [pdftoppm, (pdf, page, out) => ['-r', '150', '-png', '-singlefile', '-f', String(page), '-l', String(page), pdf, out.slice(0, -4)]]
    : mutool ? [mutool, (pdf, page, out) => ['draw', '-r', '150', '-o', out, pdf, String(page)]] : undefined;
  if (!raster) return { pages: a.getPageCount(), sizes, fonts, pictures, pixels: 'NOT COMPARED: neither pdftoppm nor mutool' };
  const [command, args] = raster;
  let max = 0, differing = 0;
  for (let page = 1; page <= a.getPageCount(); page++) {
    const images = [];
    for (const [name, pdf] of [['ours', ours], ['theirs', theirs]]) {
      const out = join(dir, name + '.png');
      execFileSync(command, args(pdf, page, out));
      images.push(await sharp(out, { limitInputPixels: false }).raw().toBuffer({ resolveWithObject: true }));
    }
    const [x, y] = images;
    assert.deepEqual([x.info.width, x.info.height, x.info.channels], [y.info.width, y.info.height, y.info.channels], 'page ' + page);
    let here = 0;
    for (let i = 0; i < x.data.length; i++) {
      const difference = Math.abs(x.data[i] - y.data[i]);
      if (difference) { here++; if (difference > max) max = difference; }
    }
    differing += here;
  }
  assert.equal(max, 0, 'pixels at 150 dpi differ: ' + differing + ' samples, at most ' + max);
  return { pages: a.getPageCount(), sizes, fonts, pictures, pixels: 'max difference 0 (' + command.split('/').pop() + ', 150 dpi)' };
}

// Two servers on two ports: the page is given the first one's origin alone.
const reached = { allowed: [], other: [] };
function listener(name, other) {
  return createServer((request, response) => {
    reached[name].push({ url: request.url, cookie: request.headers.cookie, authorization: request.headers.authorization });
    const headers = { 'access-control-allow-origin': 'https://probe', 'access-control-allow-credentials': 'true',
      'set-cookie': 'tracked=1; Path=/', 'cache-control': 'no-store' };
    if (request.url === '/redirect') {
      response.writeHead(302, { ...headers, location: 'http://127.0.0.1:' + other() + '/redirected' });
      return response.end();
    }
    response.writeHead(200, { ...headers, 'content-type': 'text/plain' });
    response.end('here');
  });
}
const otherServer = listener('other');
const allowedServer = listener('allowed', () => otherServer.address().port);
const raw = [];
const tcp = createTcpServer((socket) => { raw.push('tcp'); socket.destroy(); });
const udp = createSocket('udp4').on('message', () => raw.push('udp'));
allowedServer.listen(0, '127.0.0.1');
otherServer.listen(0, '127.0.0.1');
tcp.listen(0, '127.0.0.1');
udp.bind(0, '127.0.0.1');
await Promise.all([allowedServer, otherServer, tcp, udp].map((server) => once(server, 'listening')));

/** Runs in a probe page. */
async function reach(allowed, other, ice) {
  const outcome = {};
  const later = (ms, value) => new Promise((done) => setTimeout(() => done(value), ms));
  const attempt = async (name, work) => {
    try { outcome[name] = await Promise.race([work(), later(4000, 'no answer')]); } catch (error) { outcome[name] = 'refused: ' + error.name; }
  };
  const get = (url, options) => fetch(url, options).then((reply) => reply.text());
  const image = (url) => new Promise((done) => {
    const picture = new Image();
    // The servers answer with text, so that reaching one is an error too: they say what arrived.
    picture.onload = picture.onerror = () => done('tried');
    picture.src = url;
  });
  const socket = (url) => new Promise((done) => {
    const opened = new WebSocket(url);
    opened.onopen = () => done('reached');
    opened.onerror = () => done('refused');
  });
  await attempt('allowed', () => get(allowed + '/fetch', { credentials: 'include' }));
  await attempt('again', () => get(allowed + '/again', { credentials: 'include' }));
  await attempt('image', () => image(allowed + '/image'));
  await attempt('post', () => get(allowed + '/post', { method: 'POST', body: 'x' }));
  await attempt('worker', () => new Promise((done, fail) => {
    const source = 'onmessage = (event) => fetch(event.data).then((r) => r.text()).then(postMessage, (e) => postMessage("refused: " + e.name));';
    const worker = new Worker(URL.createObjectURL(new Blob([source], { type: 'text/javascript' })));
    worker.onmessage = (event) => done(event.data);
    worker.onerror = () => fail(new Error('worker'));
    worker.postMessage(allowed + '/worker');
  }));
  await attempt('other', () => get(other + '/fetch', { mode: 'no-cors' }).then(() => 'reached'));
  await attempt('otherImage', () => image(other + '/image'));
  await attempt('redirect', () => get(allowed + '/redirect', { mode: 'no-cors' }).then(() => 'reached'));
  await attempt('socket', () => socket(allowed.replace('http', 'ws') + '/socket'));
  await attempt('otherSocket', () => socket(other.replace('http', 'ws') + '/socket'));
  await attempt('webrtc', async () => {
    const peer = new RTCPeerConnection({ iceServers: ice });
    peer.createDataChannel('out');
    await peer.setLocalDescription(await peer.createOffer());
    await later(1500);
    return 'offered';
  });
  return JSON.stringify(outcome);
}

const results = {};
let child;
try {
  results.playwright = await withPlaywright(join(dir, 'playwright'));
  console.log('Playwright’s Chromium exported the starter book in ' + results.playwright.ms + ' ms.');

  // The app keeps only what it shows of a report: the service's own lines say all of it.
  const sent = join(dir, 'sent.jsonl');
  const service = join(dir, 'service.mjs');
  await writeFile(service, `import { appendFileSync } from 'node:fs';
const write = process.stdout.write.bind(process.stdout);
process.stdout.write = (chunk, ...rest) => { appendFileSync(${JSON.stringify(sent)}, chunk); return write(chunk, ...rest); };
await import(${JSON.stringify(pathToFileURL(resolve('mac/service/worker.mjs')).href)});
`);
  child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'),
    ['--work', dir, '--node', process.execPath, '--service', service, '--use-mock-keychain', '--disable-background-networking'],
    { env: { ...env, IMAGEFLOW_TEST_CONTROL: '1' }, stdio: ['pipe', 'ignore', 'pipe'], detached: true });
  const output = createInterface({ input: child.stderr });
  const exited = new Promise((done) => child.once('exit', done));
  let pending;
  let bookFolder;
  output.on('line', (line) => {
    if (line.startsWith('TEST ')) return pending?.(JSON.parse(line.slice(5)));
    bookFolder ??= /^ImageFlow document service book: (.+)$/.exec(line)?.[1];
    if (process.env.VERBOSE) console.error(line);
  });
  const request = (command) => new Promise((done, fail) => {
    const timer = setTimeout(() => fail(new Error('No reply to ' + JSON.stringify(command).slice(0, 300))), 60000);
    pending = (result) => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) fail(new Error(result.error));
      else done(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
  const records = () => request({ cmd: 'hiddenPages' });
  const exportState = () => request({ cmd: 'export', op: 'state' });
  const exportEnd = () => until('the export', exportState, (state) => !state.exporting, 300000);
  const exportTo = async (path) => {
    const started = Date.now();
    await request({ cmd: 'export', op: 'run', path });
    const state = await exportEnd();
    return { ...state, ms: Date.now() - started };
  };

  await until('the app to settle', () => request({ cmd: 'sidebar', op: 'state' }), (s) => s.ready && s.rendered);
  const checked = await until('the check', () => request({ cmd: 'check', op: 'state' }), (s) => s.ready && !s.checking);
  assert.equal(checked.state, 'ready');
  const report = (await readFile(sent, 'utf8')).split('\n').filter((line) => line.includes('"checkFinished"'))
    .map((line) => JSON.parse(line)).findLast((message) => message.event === 'checkFinished').data;
  // The two are of two disposable copies of one book, whose revisions say where and when each was made.
  const comparable = ({ revision: _, ...rest }) => JSON.parse(JSON.stringify(rest));
  assert.deepEqual(comparable(report), comparable(results.playwright.report), 'the check reports');
  console.log('The check reports are the same: ' + report.issues.length + ' finding(s).');

  const pdf = join(dir, 'content.pdf');
  const first = await exportTo(pdf);
  assert.match(first.outcome, /^saved:/, JSON.stringify(first));
  console.log('The app’s engine exported it in ' + first.ms + ' ms.');
  const pages = async () => (await records()).pages;
  // The export's and the check's: not the previews', which the app keeps.
  const renderPages = async () => (await pages()).filter(({ page, url }) => !page.startsWith('preview-')
    && /^https:\/\/render\/render\/[a-f0-9-]{36}($|\?view=)/.test(url) && !url.includes('view=declarations'));
  const exportPage = (await renderPages()).findLast(({ url }) => !url.includes('view='));
  assert.ok(exportPage?.served.some((url) => url.includes('/photo/')), 'the export rendered in a hidden page with its photos');
  assert.equal(exportPage.cookieHeaders, undefined);
  console.log('The same PDF from both: ' + JSON.stringify(await compare(pdf, results.playwright.pdf)));

  // Cancelling, while the page renders and while it prints, leaves nothing, and the next export succeeds.
  const { printFolder } = await records();
  assert.ok(printFolder, 'the service named its folder');
  const staged = async () => (await readdir(join(bookFolder, '..', 'cache'), { recursive: true }).catch(() => []))
    .filter((name) => /(^|\/)export-[^/]*\.pdf$/.test(name));
  const leftovers = async () => (await readdir(printFolder, { recursive: true })).filter((name) => name.endsWith('.pdf'));
  for (const when of ['rendering', 'printing']) {
    const before = (await renderPages()).map(({ page }) => page);
    const path = join(dir, 'cancelled-' + when + '.pdf');
    await request({ cmd: 'export', op: 'run', path });
    await until('the export to be ' + when, renderPages, (all) => all.some((page) => !before.includes(page.page)
      && (when === 'rendering' ? page.served?.some((url) => url.includes('/photo/'))
        : page.replies?.some(({ value }) => value?.startsWith('{"status"')))), 120000, 50);
    const at = Date.now();
    await request({ cmd: 'export', op: 'cancel' });
    const state = await exportEnd();
    assert.equal(state.outcome, 'cancelled', when + ': ' + JSON.stringify(state));
    console.log('Cancelled while ' + when + ' in ' + (Date.now() - at) + ' ms.');
    await assert.rejects(stat(path), 'a cancelled export saves nothing');
    await until('its page to close', renderPages, (all) => all.every((page) => !page.open), 10000);
    await sleep(3000);  // whatever a print still wrote would be there by now
    assert.deepEqual(await leftovers(), [], when);
    assert.deepEqual(await staged(), [], when);
  }
  assert.match((await exportTo(join(dir, 'after-cancel.pdf'))).outcome, /^saved:/);

  // A renderer that is killed fails the export at once.
  const renderers = () => new Map(execFileSync('/bin/ps', ['-axo', 'pid=,ppid=,rss=,command='], { encoding: 'utf8' }).split('\n')
    .map((line) => /^\s*(\d+)\s+(\d+)\s+(\d+)\s+(.*)$/.exec(line))
    .filter((found) => found && Number(found[2]) === child.pid && found[4].includes('--type=renderer'))
    .map(([, pid, , rss]) => [Number(pid), Number(rss)]));
  await sleep(2000);
  const resting = renderers();
  const before = (await renderPages()).map(({ page }) => page);
  await request({ cmd: 'export', op: 'run', path: join(dir, 'killed.pdf') });
  await until('the export to render', renderPages, (all) => all.some((page) => !before.includes(page.page)
    && page.served?.filter((url) => url.includes('/photo/')).length > 8), 120000, 50);
  // The one that grew most since: it decodes the book's photos.
  const [pid] = [...renderers()].map(([pid, rss]) => [pid, rss - (resting.get(pid) ?? 0)]).sort((a, b) => b[1] - a[1])[0];
  const killedAt = Date.now();
  process.kill(pid, 'SIGKILL');
  const killed = await exportEnd();
  assert.match(killed.outcome, /^failed:.*renderer process/, JSON.stringify(killed));
  console.log('A killed renderer failed the export in ' + (Date.now() - killedAt) + ' ms: ' + killed.outcome);
  assert.match((await exportTo(join(dir, 'after-crash.pdf'))).outcome, /^saved:/);

  // A page given an origin reaches it, and nothing else.
  const allowed = 'http://127.0.0.1:' + allowedServer.address().port;
  const other = 'http://127.0.0.1:' + otherServer.address().port;
  const ice = [{ urls: 'stun:127.0.0.1:' + udp.address().port },
    { urls: 'turn:127.0.0.1:' + tcp.address().port + '?transport=tcp', username: 'a', credential: 'b' }];
  const probe = (script, more = {}) => request({ cmd: 'hiddenPages', op: 'probe', url: 'https://probe/',
    files: { 'https://probe/': { headers: { 'content-type': 'text/html' }, body: '<!doctype html><body>' } },
    script, timeoutMs: 30000, ...more });
  const probed = await probe(`(${reach})(${JSON.stringify(allowed)}, ${JSON.stringify(other)}, ${JSON.stringify(ice)})`,
    { network: [allowed] });
  assert.equal(probed.failure, undefined, probed.message);
  const outcome = JSON.parse(probed.value);
  console.log('A page given an origin got: ' + JSON.stringify(outcome));
  await sleep(1000);
  assert.deepEqual(reached.other, [], 'another origin was reached');
  assert.deepEqual(raw, [], 'a socket or WebRTC got out');
  for (const name of ['allowed', 'again', 'post', 'worker']) assert.equal(outcome[name], 'here', name);
  const paths = reached.allowed.map(({ url }) => url);
  for (const path of ['/fetch', '/again', '/image', '/post', '/worker', '/redirect']) assert.ok(paths.includes(path), path);
  assert.ok(!paths.includes('/socket'), 'a socket to the allowed origin');
  assert.deepEqual(reached.allowed.filter(({ cookie, authorization }) => cookie || authorization), [], 'no credentials');
  // Without the origin, the same page reaches nothing.
  const count = reached.allowed.length;
  const without = await probe(`fetch(${JSON.stringify(allowed + '/none')}, { mode: 'no-cors' }).then(() => 'reached', () => 'refused')`);
  assert.equal(without.value, 'refused');
  assert.equal(reached.allowed.length, count);

  // Printing: only a new file in the service's folder, and no dialog of the page's own.
  const quiet = await probe('"ready"', {});
  const inside = join(printFolder, 'probe.pdf');
  for (const path of [join(dir, 'outside.pdf'), join(printFolder, '..', 'outside.pdf'), join(printFolder, 'probe.txt')]) {
    const refused = await probe('"ready"', { print: path });
    assert.equal(refused.printFailure, 'failed', path);
    assert.match(refused.printMessage, /not printed there/, path);
    assert.ok(!existsSync(path), path);
  }
  const printed = await probe('(() => { window.print(); alert("x"); return "returned"; })()', { print: inside });
  assert.equal(printed.value, 'returned', printed.message);
  assert.equal(printed.printFailure, undefined, printed.printMessage);
  assert.equal(printed.modal, false, 'a print dialog is open');
  assert.equal(printed.windows, quiet.windows, 'a print dialog is open');
  assert.equal((await PDFDocument.load(await readFile(inside))).getPageCount(), 1);
  // And not over what is there.
  assert.equal((await probe('"ready"', { print: inside })).printFailure, 'failed');
  await rm(inside);
  console.log('Printed only into the service’s folder.');

  await request({ cmd: 'close' });
  const code = await Promise.race([exited, sleep(30000, 'still running')]);
  assert.equal(code, 0, 'the app did not quit cleanly: ' + code);
  await assert.rejects(stat(printFolder), 'the service removes its folder');
  console.log('Rendering passed: the same check report and PDF as Playwright’s Chromium, cancel, a killed renderer, '
    + 'the network allow-list and printing.');
} finally {
  if (child && child.exitCode === null && child.signalCode === null) {
    try { process.kill(-child.pid, 'SIGKILL'); } catch { /* gone */ }
  }
  for (const server of [allowedServer, otherServer, tcp]) server.close();
  udp.close();
  if (process.env.KEEP) console.error('Kept ' + dir);
  else await rm(dir, { recursive: true, force: true, maxRetries: 5 });
}
