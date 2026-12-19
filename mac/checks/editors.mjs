// Headless check of the editors the native app opens by name, with nothing on the page to click: a document editor
// with no marked node (its row under Book settings) and the editor of an element the sheet does not draw (its On this
// spread row), through the document service and the embedded page, in a Playwright Chromium instead of the app.
// Usage: npm run build && node mac/checks/editors.mjs
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { access, mkdir, mkdtemp, readdir, rm, writeFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright-core';

const root = fileURLToPath(new URL('../../', import.meta.url));

async function findChromium() {
  if (process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE) return process.env.PLAYWRIGHT_CHROMIUM_EXECUTABLE;
  const cache = join(homedir(), 'Library', 'Caches', 'ms-playwright');
  const names = await readdir(cache).catch(() => []);
  for (const name of names.filter((entry) => /^chromium-\d+$/.test(entry)).sort((a, b) => Number(b.split('-')[1]) - Number(a.split('-')[1]))) {
    for (const arch of ['chrome-mac-arm64', 'chrome-mac-x64']) {
      const candidate = join(cache, name, arch, 'Google Chrome for Testing.app', 'Contents', 'MacOS', 'Google Chrome for Testing');
      try { await access(candidate); return candidate; } catch { /* try next */ }
    }
  }
  return undefined;
}

const template = `import { defineTemplate, mm, p, printFormat, Spread } from 'imageflow';
const PaperEditor = () => <p>paper editor</p>;
const RingEditor = () => <p>ring editor</p>;
export default defineTemplate({ id: 'editors', version: '1', contract: 1,
  format: printFormat({ label: 'Square', trim: { width: mm(100), height: mm(100) }, bleed: mm(0), safe: mm(5), ends: 'inside-covers', pageCount: { min: 2, max: 100, step: 2 } }),
  parameters: { paper: p.string({ label: 'Paper', default: 'white' }) },
  editors: { paper: { label: 'Edit paper', parameters: ['paper'], component: PaperEditor } },
  spreads: { plain: { label: 'Plain',
    elements: { ring: { label: 'Ring', parameters: { x: p.number({ label: 'X', default: 0 }) },
      editor: { label: 'Place the ring', parameters: ['x'], component: RingEditor } } },
    render: () => <Spread /> } },
});`;

const work = await mkdtemp(join(tmpdir(), 'imageflow-node-editors-'));
const book = join(work, 'Editors.imageflow');
await mkdir(join(book, 'template'), { recursive: true });
await writeFile(join(book, 'template/index.tsx'), template);
await writeFile(join(book, 'project.json'), JSON.stringify({ schemaVersion: 1, title: 'Editors',
  template: { id: 'editors', version: '1' }, spreads: [{ id: 'one', definition: 'plain' }] }));
await writeFile(join(book, 'photos.json'), '{}');
const worker = spawn(process.execPath, [join(root, 'mac/service/worker.mjs'), join(work, 'edits')], {
  cwd: root, stdio: ['pipe', 'pipe', 'inherit'],
  // The service writes under the home folder: never the files a running ImageFlow reads.
  env: { ...process.env, HOME: join(work, 'home'), IMAGEFLOW_BOOK: book },
});

const pending = new Map();
let resolveHello, rejectHello;
const hello = new Promise((resolve, reject) => { resolveHello = resolve; rejectHello = reject; });
worker.on('exit', (code, signal) => {
  const error = new Error('Worker exited early (code ' + code + ', signal ' + signal + ').');
  rejectHello(error);
  for (const entry of pending.values()) entry.reject(error);
});
const lines = createInterface({ input: worker.stdout, crlfDelay: Infinity });
lines.on('line', (line) => {
  let message;
  try { message = JSON.parse(line); } catch { return; }
  if (message.id === 0 && typeof message.url === 'string') return resolveHello(message);
  const entry = pending.get(message.id);
  if (!entry) return;
  pending.delete(message.id);
  clearTimeout(entry.timer);
  entry.resolve(message);
});

let nextId = 1;
async function command(fields) {
  const id = nextId++;
  const reply = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('Timed out waiting for the ' + fields.action + ' reply.')), 60000);
    pending.set(id, { resolve, reject, timer });
    worker.stdin.write(JSON.stringify({ id, ...fields }) + '\n');
  });
  assert.equal(reply.error, undefined, fields.action + ' failed: ' + reply.error);
  return reply;
}

let browser;
try {
  const helloReply = await hello;
  const sheet = helloReply.sidebar.ids.indexOf('one');
  const executablePath = await findChromium();
  browser = await chromium.launch({ headless: true, ...(executablePath ? { executablePath } : {}) });
  const page = await (await browser.newContext({ viewport: { width: 900, height: 455 } })).newPage();
  page.setDefaultTimeout(30000);
  const pageErrors = [];
  page.on('pageerror', (error) => pageErrors.push(error.message));
  await page.goto(helloReply.url + '?sheet=' + sheet, { waitUntil: 'domcontentloaded' });
  await command({ action: 'open', sheet });
  await page.waitForSelector('iframe.canvas-live-frame[data-current][data-ready]', { timeout: 60000 });

  const { inspector } = await command({ action: 'inspector', op: 'state', sheet });
  assert.deepEqual(inspector.documentEditors, [{ id: 'paper', label: 'Edit paper' }]);

  const dialog = (name) => page.getByRole('dialog', { name });
  // The dialog is on top where it is drawn, and the editor's own component has rendered in its frame.
  async function shows(name, text) {
    await dialog(name).waitFor();
    await dialog(name).frameLocator('iframe').getByText(text).waitFor();
    assert.ok(await dialog(name).evaluate((node) => {
      const box = node.getBoundingClientRect();
      return box.width > 0 && box.height > 0 && node.contains(document.elementFromPoint(box.x + box.width / 2, box.y + box.height / 2));
    }), name + ' is covered or empty');
  }
  const open = (request) => page.evaluate((value) => window.__imageflowOpenEditor(value), request);

  assert.deepEqual(await open({ editor: 'paper' }), { opened: true });
  await shows('Edit paper', 'paper editor');
  // The element is not drawn: its row's selection opens the editor all the same, and the open one closes first.
  assert.deepEqual(await page.evaluate(() => window.__imageflowSelect({ type: 'element', id: 'ring' })), { opened: true });
  await shows('Place the ring', 'ring editor');
  assert.equal(await dialog('Edit paper').count(), 0);
  assert.deepEqual(await open({ editor: 'gone' }), { opened: false });
  await command({ action: 'finish', sheet });
  assert.equal(await page.getByRole('dialog').count(), 0, 'finishing the sheet closes the editor');

  assert.deepEqual(pageErrors, []);
  console.log('Editors opened by name passed: a document editor without a marked node, and an element that is not drawn.');
} finally {
  if (browser) await browser.close().catch(() => {});
  worker.removeAllListeners('exit');
  if (worker.exitCode === null && worker.signalCode === null) {
    const exited = new Promise((resolve) => worker.once('exit', resolve));
    worker.stdin.end();
    const timer = setTimeout(() => worker.kill('SIGTERM'), 5000);
    await exited;
    clearTimeout(timer);
  }
  lines.close();
  await rm(work, { recursive: true, force: true }).catch(() => {});
}
