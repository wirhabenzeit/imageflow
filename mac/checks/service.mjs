// Headless check of the document service's sidebar protocol: real mutations through the production reorder and
// swap constraints, history, previews and the refreshed editor, in a Playwright Chromium instead of the app.
// Usage: npm run build && node mac/checks/service.mjs
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { access, mkdtemp, readFile, readdir, rm } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { createInterface } from 'node:readline';
import { chromium } from 'playwright-core';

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

const editsDirectory = await mkdtemp(join(tmpdir(), 'imageflow-node-sidebar-'));
const worker = spawn(process.execPath, [join(root, 'mac/service/worker.mjs'), editsDirectory], {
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
  const match = /ImageFlow document service book: (.+)/.exec(stderrText);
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
  try { message = JSON.parse(line); } catch { return; }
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
function command(fields, timeoutMs = 60000) {
  const id = nextCommandId++;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error('Timed out waiting for worker ' + fields.action + ' reply.'));
    }, timeoutMs);
    pending.set(id, { resolve, reject, timer });
    worker.stdin.write(JSON.stringify({ id, ...fields }) + '\n');
  });
}
const revisionOf = (url) => /\/render\/([a-f0-9-]{36})\?/.exec(url)?.[1];

let browser;
let exitCode = 0;
try {
  const helloReply = await hello;
  await bookReady;
  const projectPath = join(bookFolder, 'project.json');
  const initialProject = JSON.parse(await readFile(projectPath, 'utf8'));
  assert.ok(helloReply.sidebar, 'initial id=0 reply should include sidebar metadata');
  // The sidebar lists the cover first: a book whose format offers one always has it, in the first cover layout
  // (src/default-cover.ts), even though the starter's file holds none until its next real save.
  assert.equal(initialProject.cover, undefined, 'merely opening the starter did not write a cover into its file');
  assert.deepEqual(helloReply.sidebar.ids, ['.cover', ...initialProject.spreads.map((spread) => spread.id)]);
  assert.equal(helloReply.previews.length, helloReply.sidebar.ids.length);
  assert.equal(helloReply.sidebar.movable.length, helloReply.sidebar.ids.length);
  assert.equal(helloReply.sidebar.swappable.length, helloReply.sidebar.ids.length);
  assert.equal(helloReply.sidebar.canUndo, false);
  assert.equal(helloReply.sidebar.canRedo, false);
  assert.equal(typeof helloReply.revision, 'string', 'initial id=0 reply should include the authoritative revision');
  assert.ok(helloReply.previews.every((url) => revisionOf(url) === helloReply.revision));
  assert.deepEqual(helloReply.history, { canUndo: false, canRedo: false });

  const executablePath = await findChromium();
  browser = await chromium.launch({ headless: true, ...(executablePath ? { executablePath } : {}) });
  const context = await browser.newContext({ viewport: { width: 900, height: 455 }, deviceScaleFactor: 1 });
  const page = await context.newPage();
  page.setDefaultTimeout(30000);
  const pageErrors = [];
  page.on('pageerror', (error) => pageErrors.push(error.message));

  async function openSheet(sheet) {
    const opened = await command({ action: 'open', sheet });
    assert.equal(opened.error, undefined, 'open failed: ' + opened.error);
    assert.equal(opened.sheet, sheet);
  }
  async function finishSheet(sheet) {
    const finished = await command({ action: 'finish', sheet });
    assert.equal(finished.error, undefined, 'finish failed: ' + finished.error);
    assert.ok(finished.sidebar, 'finish reply should include sidebar metadata');
    assert.equal(revisionOf(finished.preview), finished.revision, 'finish preview should be at the authoritative revision');
    assert.equal(finished.history?.canUndo, finished.sidebar.canUndo);
    assert.equal(finished.history?.canRedo, finished.sidebar.canRedo);
    assert.ok(Array.isArray(finished.affectedSpreadIDs));
    assert.deepEqual(finished.sidebar.ids, (await command({ action: 'sidebar', op: 'state', sheet: finished.sheet })).sidebar.ids);
    return finished;
  }
  async function waitForEditor(ids, selected, previews) {
    const revision = revisionOf(previews[selected]);
    assert.ok(revision);
    await page.waitForFunction(({ spread, revision }) => {
      const frame = [...document.querySelectorAll('iframe.canvas-live-frame')]
        .find((node) => node.dataset.spread === spread && node.hasAttribute('data-current') && node.hasAttribute('data-ready'));
      return !!frame && frame.dataset.revision === revision;
    }, { spread: ids[selected], revision }, { timeout: 60000 });
  }
  async function sidebar(op, sheet, extra = {}) {
    const reply = await command({ action: 'sidebar', op, sheet, ...extra });
    assert.equal(reply.error, undefined, 'sidebar ' + op + ' failed: ' + reply.error);
    assert.equal(reply.previews.length, reply.sidebar.ids.length);
    assert.equal(reply.sidebar.movable.length, reply.sidebar.ids.length);
    assert.equal(reply.sidebar.swappable.length, reply.sidebar.ids.length);
    assert.equal(typeof reply.revision, 'string', op + ' should return the authoritative revision');
    assert.ok(reply.previews.every((url) => revisionOf(url) === reply.revision), op + ' previews should be at the authoritative revision');
    assert.ok(Array.isArray(reply.affectedSpreadIDs), op + ' should return affected spread IDs');
    assert.ok(reply.history, op + ' should return history metadata');
    assert.equal(reply.history.canUndo, reply.sidebar.canUndo);
    assert.equal(reply.history.canRedo, reply.sidebar.canRedo);
    return reply;
  }

  // The cover is a sheet like the others and mounts the editor: start on it.
  const first = 0;
  await page.goto(helloReply.url + '?sheet=0', { waitUntil: 'domcontentloaded' });
  await openSheet(first);
  await page.waitForSelector('iframe.canvas-live-frame[data-current][data-ready]', { timeout: 60000 });
  await page.waitForFunction(() => window.imageflowBookStatus?.state === 'ready', null, { timeout: 30000 });
  // The embedded page is told the same host as the render frames (ADR 0016).
  assert.deepEqual(await page.evaluate(() => window.imageflow.hostWithout()), ['picker-components']);
  await waitForEditor(helloReply.sidebar.ids, first, helloReply.previews);
  await finishSheet(first);

  const source = helloReply.sidebar.movable.findIndex((movable, index) => movable && helloReply.sidebar.movable[index + 1]);
  assert.ok(source >= 0, 'no adjacent movable spreads in starter');
  const target = source + 1;
  await openSheet(source);
  await waitForEditor(helloReply.sidebar.ids, source, helloReply.previews);
  await finishSheet(source);

  const ids = helloReply.sidebar.ids.slice();
  const movedId = ids[source];
  const expected = ids.slice();
  expected.splice(target, 0, expected.splice(source, 1)[0]);
  const moved = await sidebar('move', source, { target, spread: movedId });
  assert.deepEqual(moved.sidebar.ids, expected);
  assert.equal(moved.sheet, target);
  assert.equal(moved.sidebar.canUndo, true);
  assert.equal(moved.sidebar.canRedo, false);
  assert.deepEqual(moved.affectedSpreadIDs, expected.slice(source, target + 1));
  assert.notEqual(moved.revision, helloReply.revision);
  assert.deepEqual(moved.history, { canUndo: true, canRedo: false, undo: 'Spread moved' });
  const movedProject = JSON.parse(await readFile(projectPath, 'utf8'));
  assert.deepEqual(movedProject.spreads.map((spread) => spread.id), expected.filter((id) => id !== '.cover'));
  await openSheet(target);
  await waitForEditor(expected, target, moved.previews);
  await finishSheet(target);

  // Undo/redo keep the selected stable spread ID and point at its new index.
  const undone = await sidebar('undo', target, { spread: movedId });
  assert.deepEqual(undone.sidebar.ids, ids);
  assert.equal(undone.sheet, source);
  assert.equal(undone.sidebar.canUndo, false);
  assert.equal(undone.sidebar.canRedo, true);
  assert.deepEqual(undone.affectedSpreadIDs, ids, 'history invalidates every spread conservatively');
  assert.notEqual(undone.revision, moved.revision);
  assert.deepEqual(undone.history, { canUndo: false, canRedo: true, redo: 'Spread moved' });
  await openSheet(source);
  await waitForEditor(ids, source, undone.previews);
  await finishSheet(source);
  const redone = await sidebar('redo', source, { spread: movedId });
  assert.deepEqual(redone.sidebar.ids, expected);
  assert.equal(redone.sheet, target);
  assert.equal(redone.sidebar.canRedo, false);
  assert.deepEqual(redone.affectedSpreadIDs, expected, 'redo invalidates every spread conservatively');
  assert.notEqual(redone.revision, undone.revision);
  assert.deepEqual(redone.history, { canUndo: true, canRedo: false, undo: 'Spread moved' });
  const noop = await sidebar('move', target, { target, spread: expected[target] });
  assert.equal(noop.sheet, target);
  assert.deepEqual(noop.sidebar.ids, expected);
  assert.deepEqual(noop.affectedSpreadIDs, []);
  assert.equal(noop.revision, redone.revision);
  assert.deepEqual(noop.history, { canUndo: true, canRedo: false, undo: 'Spread moved' });
  await openSheet(target);
  await waitForEditor(expected, target, redone.previews);
  await finishSheet(target);

  // Swap pages, then reopen the same index: the editor must refresh in place.
  const swap = redone.sidebar.swappable.indexOf(true);
  assert.ok(swap >= 0, 'starter should have a swappable facing-page spread');
  await openSheet(swap);
  await waitForEditor(expected, swap, redone.previews);
  await finishSheet(swap);
  const beforeSwapProject = JSON.parse(await readFile(projectPath, 'utf8'));
  const beforeSwapRevision = revisionOf(redone.previews[swap]);
  const swapped = await sidebar('swap', swap, { spread: expected[swap] });
  assert.deepEqual(swapped.sidebar.ids, expected);
  assert.equal(swapped.sheet, swap);
  assert.notEqual(revisionOf(swapped.previews[swap]), beforeSwapRevision);
  assert.deepEqual(swapped.affectedSpreadIDs, [expected[swap]]);
  assert.notEqual(swapped.revision, redone.revision);
  assert.deepEqual(swapped.history, { canUndo: true, canRedo: false, undo: 'Pages swapped' });
  const afterSwapProject = JSON.parse(await readFile(projectPath, 'utf8'));
  // Sidebar indices include the cover entry; find the spread by ID rather than by offset.
  const beforeSpread = beforeSwapProject.spreads.find((spread) => spread.id === expected[swap]);
  const afterSpread = afterSwapProject.spreads.find((spread) => spread.id === expected[swap]);
  assert.deepEqual(afterSpread.pages.left, beforeSpread.pages.right);
  assert.deepEqual(afterSpread.pages.right, beforeSpread.pages.left);
  await openSheet(swap);
  await waitForEditor(expected, swap, swapped.previews);
  await finishSheet(swap);
  // Navigate elsewhere before undoing the swap: the order is unchanged, so only the service's affected list can
  // tell the sidebar that the swapped spread (conservatively every spread for history) is stale.
  const elsewhere = swap === 0 ? Math.min(1, expected.length - 1) : 0;
  assert.notEqual(elsewhere, swap, 'need a different spread to navigate to before undo');
  const afterUndoSwap = await sidebar('undo', elsewhere, { spread: expected[elsewhere] });
  assert.equal(afterUndoSwap.sheet, elsewhere, 'undo keeps the current spread selected');
  assert.deepEqual(afterUndoSwap.sidebar.ids, expected);
  assert.deepEqual(afterUndoSwap.affectedSpreadIDs, expected);
  assert.ok(afterUndoSwap.affectedSpreadIDs.includes(expected[swap]), 'undo must invalidate the swapped spread after navigating elsewhere');
  assert.notEqual(afterUndoSwap.revision, swapped.revision);
  assert.deepEqual(afterUndoSwap.history, { canUndo: true, canRedo: true, undo: 'Spread moved', redo: 'Pages swapped' });
  assert.notEqual(revisionOf(afterUndoSwap.previews[swap]), revisionOf(swapped.previews[swap]));
  await openSheet(swap);
  await waitForEditor(expected, swap, afterUndoSwap.previews);
  await finishSheet(swap);

  // A stale spread ID is refused without changing the book.
  const stale = await command({ action: 'sidebar', op: 'swap', sheet: swap, spread: expected[swap] + '-stale' });
  assert.ok(stale.error, 'stale spread should be rejected');
  const state = await sidebar('state', swap);
  assert.equal(state.sheet, swap);
  assert.deepEqual(state.affectedSpreadIDs, []);
  assert.equal(state.revision, afterUndoSwap.revision);
  assert.deepEqual(state.history, afterUndoSwap.history);
  await finishSheet(swap);

  assert.deepEqual(pageErrors, []);
  console.log('Document service passed: initial/finish metadata, move, undo/redo selection, swap, previews and refreshed editor.');
} catch (error) {
  exitCode = 1;
  console.error(error instanceof Error ? error.stack ?? error.message : error);
} finally {
  if (browser) await browser.close().catch(() => {});
  worker.stdin.end();
  await new Promise((resolve) => {
    if (worker.exitCode !== null || worker.signalCode !== null) { resolve(); return; }
    const timer = setTimeout(() => {
      if (worker.exitCode === null) worker.kill('SIGTERM');
      resolve();
    }, 5000);
    worker.once('exit', () => { clearTimeout(timer); resolve(); });
  });
  lines.close();
  await rm(editsDirectory, { recursive: true, force: true }).catch(() => {});
}
process.exit(exitCode);
