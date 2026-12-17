// Node-service smoke: start the Electron-free worker, drive its served React editor in Playwright
// Chromium, edit the Arriving title and pan the photo crop using live-editor.mjs, finish through the
// worker protocol, assert project.json in the disposable copy changed, then measure the worker's
// physical footprint with macOS `footprint -p <pid>`.
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { access, mkdtemp, readFile, readdir, rm } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createInterface } from 'node:readline';
import { chromium } from 'playwright-core';
import { mountEditor, finishEditor } from '../native-canvas/live-editor.mjs';

const root = fileURLToPath(new URL('../../', import.meta.url));

async function findChromium() {
  if (process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE) return process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE;
  const cache = join(homedir(), 'Library', 'Caches', 'ms-playwright');
  let names = [];
  try { names = await readdir(cache); } catch { /* use Playwright's default lookup */ }
  const candidates = [];
  for (const name of names.filter((entry) => /^chromium-\d+$/.test(entry)).sort((a, b) => Number(b.split('-')[1]) - Number(a.split('-')[1]))) {
    for (const arch of ['chrome-mac-arm64', 'chrome-mac-x64']) {
      candidates.push(join(cache, name, arch, 'Google Chrome for Testing.app', 'Contents', 'MacOS', 'Google Chrome for Testing'));
    }
  }
  for (const candidate of candidates) {
    try { await access(candidate); return candidate; } catch { /* try next */ }
  }
  return undefined;
}

const editsDirectory = await mkdtemp(join(tmpdir(), 'imageflow-node-service-edits-'));
const worker = spawn(process.execPath, [join(root, 'spikes/node-service/worker.mjs'), editsDirectory], {
  cwd: root,
  stdio: ['pipe', 'pipe', 'pipe'],
});

let bookFolder;
let stderrText = '';
let resolveBook;
const bookReady = new Promise((resolve) => { resolveBook = resolve; });
worker.stderr.setEncoding('utf8');
worker.stderr.on('data', (chunk) => {
  stderrText += chunk;
  process.stderr.write('[worker] ' + chunk);
  const match = /ImageFlow node-service book: (.+)/.exec(stderrText);
  if (match && !bookFolder) {
    bookFolder = match[1].trim();
    resolveBook(bookFolder);
  }
});

const pending = new Map();
let resolveHello;
let rejectHello;
const hello = new Promise((resolve, reject) => { resolveHello = resolve; rejectHello = reject; });
worker.on('exit', (code, signal) => {
  rejectHello(new Error('Worker exited before its URL line (code ' + code + ', signal ' + signal + ').'));
  for (const entry of pending.values()) entry.reject(new Error('Worker exited before replying (code ' + code + ', signal ' + signal + ').'));
  pending.clear();
});
worker.on('error', (error) => rejectHello(error));
const lines = createInterface({ input: worker.stdout, crlfDelay: Infinity });
lines.on('line', (line) => {
  let message;
  try { message = JSON.parse(line); } catch (error) {
    console.error('Worker wrote non-JSON stdout: ' + line);
    return;
  }
  if (message.id === 0 && typeof message.url === 'string') {
    resolveHello(message);
    return;
  }
  const entry = pending.get(message.id);
  if (entry) {
    pending.delete(message.id);
    clearTimeout(entry.timer);
    entry.resolve(message);
  }
});

let nextCommandId = 1;
function command(action, sheet, timeoutMs = 60000) {
  const id = nextCommandId++;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error('Timed out waiting for worker ' + action + ' reply.'));
    }, timeoutMs);
    pending.set(id, { resolve, reject, timer });
    worker.stdin.write(JSON.stringify({ id, action, sheet }) + '\n');
  });
}

let browser;
let exitCode = 0;
try {
  const { url } = await hello;
  assert.ok(url.startsWith('http://127.0.0.1:'), 'Worker URL should be a loopback origin: ' + url);
  await bookReady;
  const projectPath = join(bookFolder, 'project.json');
  const initialProject = await readFile(projectPath, 'utf8');

  const executablePath = await findChromium();
  browser = await chromium.launch({ headless: true, ...(executablePath ? { executablePath } : {}) });
  const context = await browser.newContext({ viewport: { width: 900, height: 455 }, deviceScaleFactor: 1 });
  const page = await context.newPage();
  page.setDefaultTimeout(30000);
  const pageErrors = [];
  page.on('pageerror', (error) => { pageErrors.push(error); console.error('[page error] ' + error.message); });
  if (process.env.SMOKE_DEBUG) {
    page.on('console', (message) => console.error('[page ' + message.type() + '] ' + message.text() + ' @ ' + JSON.stringify(message.location())));
    page.on('response', (response) => { if (response.status() >= 400) console.error('[page http ' + response.status() + '] ' + response.url()); });
    const photoRequests = new Set();
    page.on('request', (request) => {
      const url = new URL(request.url());
      if (url.pathname.startsWith('/render/photos/')) photoRequests.add(url.pathname.split('/').slice(-2).join('/'));
    });
    process.on('exit', () => console.error('DEBUG photo requests: ' + [...photoRequests].sort().join(', ')));
  }

  await page.goto(url + '?sheet=3', { waitUntil: 'domcontentloaded' });
  const opened = await command('open', 3);
  assert.equal(opened.error, undefined, 'open failed: ' + opened.error);
  assert.equal(opened.id, 1);
  assert.equal(opened.sheet, 3);
  await page.waitForSelector('iframe.canvas-live-frame[data-current][data-ready]', { timeout: 60000 });
  await page.waitForFunction(() => !!document.querySelector('.studio'), null, { timeout: 30000 });
  await page.waitForFunction(() => window.imageflowBookStatus?.state === 'ready', null, { timeout: 30000 });
  const bookStatusFrame = await page.$('iframe[data-imageflow-book-status]');
  assert.equal(bookStatusFrame, null, 'Node-service must answer book status without a hidden render iframe');

  // Exercise the shared live-editor helper on the served page (warm mount of the already selected spread).
  const geometry = await mountEditor(page, 'arriving');
  assert.ok(geometry && geometry.width > 0 && geometry.height > 0, 'Arriving sheet geometry missing');

  const live = page.frameLocator('iframe.canvas-live-frame[data-current][data-ready]');
  async function clickUntil(selector, openedSelector, label) {
    const target = live.locator(selector).first();
    await target.waitFor();
    const box = await target.boundingBox();
    assert.ok(box && box.width > 0 && box.height > 0, label + ' bounding box');
    for (let attempt = 0; attempt < 3; attempt++) {
      await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
      if (await page.locator(openedSelector).waitFor({ timeout: 1500 }).then(() => true, () => false)) return;
    }
    throw new Error('Click did not open ' + openedSelector + ' on ' + selector);
  }
  async function waitForRevision(id) {
    await page.waitForFunction((revision) => {
      const frame = document.querySelector('iframe.canvas-live-frame[data-current]');
      return frame?.dataset.revision === revision && frame.hasAttribute('data-ready');
    }, id, { timeout: 60000 });
  }

  // Edit the "Arriving" heading through the real inline text editor.
  const heading = live.locator('[data-edit][data-inline-text]').filter({ hasText: 'Arriving' }).first();
  await heading.waitFor();
  const headingBox = await heading.boundingBox();
  assert.ok(headingBox && headingBox.width > 0 && headingBox.height > 0, 'Arriving heading box');
  for (let attempt = 0; attempt < 3; attempt++) {
    await page.mouse.click(headingBox.x + headingBox.width / 2, headingBox.y + headingBox.height / 2);
    if (await page.locator('.inline-text-editor.showing').waitFor({ timeout: 1500 }).then(() => true, () => false)) break;
    if (attempt === 2) throw new Error('Arriving inline title editor did not open');
  }
  await page.frameLocator('.inline-text-editor iframe').getByRole('textbox').fill('Arriving north');
  await finishEditor(page, { keepVisible: true });
  const afterTitle = await page.evaluate(async () => (await window.imageflow.currentProject()).value);
  assert.ok(afterTitle?.id, 'currentProject returned no summary after title save');
  await waitForRevision(afterTitle.id);

  const afterTitleProject = await readFile(projectPath, 'utf8');
  assert.notEqual(afterTitleProject, initialProject, 'project.json did not change after title edit');
  const titleJson = JSON.parse(afterTitleProject);
  const arrivingTitle = titleJson.spreads.find((spread) => spread.id === 'arriving')?.pages?.right?.params?.heading;
  assert.match(String(arrivingTitle), /Arriving north/, 'Title edit missing from project.json');

  // Open the photo crop and pan it.
  await clickUntil('[data-box][data-box-type="photo"]', '.crop-editor', 'Photo box');
  await page.waitForSelector('.crop-window');
  const cropBox = await page.locator('.crop-window').boundingBox();
  assert.ok(cropBox && cropBox.width > 0 && cropBox.height > 0, 'Crop window box');
  const startX = cropBox.x + cropBox.width / 2;
  const startY = cropBox.y + cropBox.height / 2;
  await page.mouse.move(startX, startY);
  await page.mouse.down();
  await page.mouse.move(startX - cropBox.width * 0.22, startY + cropBox.height * 0.14, { steps: 8 });
  await page.mouse.up();
  await finishEditor(page, { keepVisible: true });
  const afterCrop = await page.evaluate(async () => (await window.imageflow.currentProject()).value);
  await waitForRevision(afterCrop.id);

  const finalProject = await readFile(projectPath, 'utf8');
  assert.notEqual(finalProject, afterTitleProject, 'project.json did not change after crop pan');
  const finalJson = JSON.parse(finalProject);
  const initialJson = JSON.parse(initialProject);
  const arrivingInitial = initialJson.spreads.find((spread) => spread.id === 'arriving');
  const arrivingFinal = finalJson.spreads.find((spread) => spread.id === 'arriving');
  assert.notDeepEqual(arrivingFinal.pages.left.boxes.hero.crops, arrivingInitial.pages.left.boxes.hero.crops,
    'Crop pan missing from project.json');

  const finished = await command('finish', 3);
  assert.equal(finished.error, undefined, 'finish failed: ' + finished.error);
  assert.equal(finished.sheet, 3);
  assert.equal(Object.hasOwn(finished, 'path'), false, 'Node-service finish must not return a preview path');

  const footprint = execFileSync('/usr/bin/footprint', ['-p', String(worker.pid)], { encoding: 'utf8', maxBuffer: 8 * 1024 * 1024 });
  const summary = footprint.split('\n').filter((line) => /Footprint:|phys_footprint/.test(line)).join('\n');
  console.log(summary.trim());
  console.log('Node-service smoke passed: title + crop saved; worker pid ' + worker.pid + ' had no Electron process.');
  if (pageErrors.length) console.error('Page errors observed (non-fatal): ' + pageErrors.length);
} catch (error) {
  exitCode = 1;
  console.error(error instanceof Error ? error.stack ?? error.message : error);
  if (process.env.SMOKE_DEBUG && browser) {
    for (const context of browser.contexts()) {
      for (const page of context.pages()) {
        console.error('DEBUG PAGE', await page.evaluate(async () => {
          const frame = document.querySelector('iframe[data-imageflow-book-status]');
          const current = await window.imageflow?.currentProject?.().catch((e) => ({ error: String(e) }));
          return JSON.stringify({
            hiddenStatusFrame: frame ? { src: frame.src, connected: frame.isConnected } : null,
            error: document.querySelector('.error-text, [role="alert"], .status-error')?.textContent ?? '',
            inline: !!document.querySelector('.inline-text-editor'),
            inlineBar: !!document.querySelector('.inline-text-editor-bar'),
            studioBusy: !!document.querySelector('.studio.is-busy'),
            canvasBusy: !!document.querySelector('.canvas[aria-busy]'),
            summaryId: current?.value?.id ?? current?.error ?? null,
            renderState: window.imageflowBookStatus?.state ?? null,
            templateId: window.imageflowBookStatus?.template?.id ?? null,
            liveFrame: (() => { const f = document.querySelector('iframe.canvas-live-frame'); return f ? { revision: f.dataset.revision, ready: f.hasAttribute('data-ready'), current: f.hasAttribute('data-current') } : null; })(),
          });
        }).catch((e) => 'evaluate failed: ' + e.message));
      }
    }
  }
} finally {
  if (browser) await browser.close().catch(() => {});
  worker.stdin.end();
  await new Promise((resolve) => {
    if (worker.exitCode !== null || worker.signalCode !== null) { resolve(); return; }
    const timer = setTimeout(() => {
      // Our own child only; never a pattern kill.
      if (worker.exitCode === null) worker.kill('SIGTERM');
      resolve();
    }, 5000);
    worker.once('exit', () => { clearTimeout(timer); resolve(); });
  });
  lines.close();
  await rm(editsDirectory, { recursive: true, force: true }).catch(() => {});
}
process.exit(exitCode);
