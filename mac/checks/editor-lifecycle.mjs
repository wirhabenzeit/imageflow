// Headless check of editor-server.mjs + editor-bridge.js explicit lifecycle transport:
// opens by stable spread ID (and the legacy sheet index), waits for a delayed finish, propagates rejected saves with
// the committed revision, reloads a revision, disposes the React lifecycle and removes the embedded styling.
// Uses a tiny test page exposing window.__imageflowEmbedded so it runs without building dist.
// Usage: node mac/checks/editor-lifecycle.mjs
import assert from 'node:assert/strict';
import { access, mkdir, mkdtemp, readdir, rm, writeFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { chromium } from 'playwright-core';
import { startEditor } from '../service/editor-server.mjs';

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

const work = await mkdtemp(join(tmpdir(), 'imageflow-editor-lifecycle-'));
const dist = join(work, 'dist');
await mkdir(join(dist, 'assets'), { recursive: true });
const ids = ['spread-a', 'spread-b', 'spread-c'];
const html = `<!doctype html><html><head><script>
(() => {
  const state = window.__lifecycleTest = {
    ids: ${JSON.stringify(ids)},
    opens: [], finishes: 0, reloads: [], disposed: false,
    currentSpread: ${JSON.stringify(ids[0])}, revision: 'rev-1',
    finishMode: 'ok', finishDelay: 0, finishError: 'Disk full while saving.',
    openMode: 'ok', openError: 'Could not open spread.',
    reloadMode: 'ok', reloadError: 'Could not reload revision.',
  };
  const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  window.__imageflowEmbedded = {
    async openSpread(id, options) {
      state.opens.push({ id, options: options ?? null });
      if (state.openMode === 'reject') throw new Error(state.openError);
      if (id === 'spread-slow') await delay(80);
      state.currentSpread = id;
      return { spreadId: id, sheet: state.ids.indexOf(id), revision: options?.revision ?? state.revision, geometry: null };
    },
    async finishEditing() {
      state.finishes++;
      if (state.finishMode === 'reject') {
        const error = new Error(state.finishError);
        error.revision = state.revision;
        throw error;
      }
      if (state.finishMode === 'delay') await delay(state.finishDelay);
      const saved = await window.imageflow.saveProject(state.revision, { project: {}, photoIndex: {} }, 'Lifecycle test edit');
      if (saved && saved.error) {
        const error = new Error(saved.error);
        error.revision = state.revision;
        throw error;
      }
      state.revision = saved.value.id;
      const spreadId = state.currentSpread ?? state.ids[0];
      return { revision: state.revision, spreadId, sheet: state.ids.indexOf(spreadId) };
    },
    async reload(revision) {
      state.reloads.push(revision);
      if (state.reloadMode === 'reject') {
        const error = new Error(state.reloadError);
        error.revision = state.revision;
        throw error;
      }
      state.revision = revision;
      const spreadId = state.currentSpread ?? state.ids[0];
      return { spreadId, sheet: state.ids.indexOf(spreadId), revision, geometry: null };
    },
    async dispose() {
      state.disposed = true;
    },
  };
})();
</script></head><body><div class="stage"></div></body></html>`;
await writeFile(join(dist, 'index.html'), html);

let revisionCounter = 0;
let currentRevision = 'rev-1';
const summary = () => ({
  id: currentRevision,
  folder: join(work, 'Book.imageflow'),
  handle: 'book',
  project: { cover: undefined, spreads: ids.map((id) => ({ id, definition: 'page', params: {}, boxes: {}, elements: {} })) },
  photoIndex: {}, photos: {}, photoSizes: {}, texts: {},
});
const backend = {
  allowsPictureWrites: false,
  dist: async () => dist,
  call: async (method, args) => {
    if (method === 'currentProject') return { value: summary() };
    if (method === 'saveProject') {
      revisionCounter++;
      currentRevision = 'rev-saved-' + (revisionCounter + 1);
      return { value: summary() };
    }
    if (method === 'requestBookStatus') return null;
    if (method === 'sidebar') return { value: { sheet: 0, sidebar: { ids, movable: ids.map(() => false), swappable: ids.map(() => false), canUndo: false, canRedo: false }, changed: false, revision: currentRevision, affectedSpreadIDs: [], history: { canUndo: false, canRedo: false } } };
    throw new Error('Unexpected backend call: ' + method + ' ' + JSON.stringify(args));
  },
  fetchRender: async () => ({ status: 404, headers: { 'content-type': 'text/plain' }, body: Buffer.from('') }),
  subscribe: async () => () => {},
  setOrigins: () => {},
  close: async () => {},
};

let browser;
let exitCode = 0;
let service;
try {
  service = await startEditor(backend);
  const executablePath = await findChromium();
  browser = await chromium.launch({ headless: true, ...(executablePath ? { executablePath } : {}) });
  const page = await browser.newPage({ viewport: { width: 800, height: 600 } });
  page.setDefaultTimeout(30000);
  const pageErrors = [];
  page.on('pageerror', (error) => pageErrors.push(error.message));
  await page.goto(service.url + '?sheet=0', { waitUntil: 'domcontentloaded' });
  const initial = await service.ready(0);
  assert.equal(initial.spreadId, 'spread-a');
  assert.equal(initial.revision, 'rev-1');
  assert.equal(await page.evaluate(() => window.__imageflowHost?.embedded), true);
  assert.deepEqual((await page.evaluate(() => window.__lifecycleTest.opens)).map((entry) => entry.id), ['spread-a']);
  assert.equal(await page.evaluate(() => document.documentElement.classList.contains('imageflow-live-editor-isolated')), true);

  // Explicit identity open, plus the legacy sheet-index API resolving to an ID at the server boundary.
  const opened = await service.openSpread('spread-b');
  assert.equal(opened.spreadId, 'spread-b');
  assert.equal(opened.sheet, 1);
  assert.equal(opened.revision, 'rev-1');
  const selected = await service.select(2);
  assert.equal(selected.spreadId, 'spread-c');
  assert.equal(selected.sheet, 2);
  const opens = await page.evaluate(() => window.__lifecycleTest.opens);
  assert.deepEqual(opens.map((entry) => entry.id), ['spread-a', 'spread-b', 'spread-c']);
  assert.equal(opens[2].options?.revision, 'rev-1');

  // A delayed finish is awaited, then returns the committed revision and the worker-compatible summary.
  await page.evaluate(() => { window.__lifecycleTest.finishMode = 'delay'; window.__lifecycleTest.finishDelay = 220; });
  const started = Date.now();
  const finished = await service.finish();
  assert.ok(Date.now() - started >= 180, 'finish did not wait for the delayed save');
  assert.equal(finished.saved, true);
  assert.equal(finished.revision, 'rev-saved-2');
  assert.equal(finished.spreadId, 'spread-c');
  assert.equal(finished.sheet, 2);
  assert.equal(finished.summary.id, 'rev-saved-2');
  assert.equal((await service.finishEditing()).revision, 'rev-saved-3');

  // A rejected save rejects finish and reports it in control state, leaving the editor available for a retry.
  await page.evaluate(() => { window.__lifecycleTest.finishMode = 'reject'; window.__lifecycleTest.finishError = 'Disk full while saving.'; });
  await assert.rejects(service.finish(), /Disk full while saving\./);
  const state = await (await fetch(service.url + 'control/state')).json();
  assert.equal(state.lastFinish.ok, false);
  assert.match(state.lastFinish.error, /Disk full while saving\./);
  assert.equal(state.lastFinish.revision, 'rev-saved-3');
  await page.evaluate(() => { window.__lifecycleTest.finishMode = 'ok'; });
  const retried = await service.finish();
  assert.equal(retried.revision, 'rev-saved-4');

  // Revision reload goes straight to React; a failed reload is reported too.
  const reloaded = await service.reload('rev-reloaded');
  assert.equal(reloaded.revision, 'rev-reloaded');
  assert.equal(reloaded.spreadId, 'spread-c');
  assert.deepEqual(await page.evaluate(() => window.__lifecycleTest.reloads), ['rev-reloaded']);
  await page.evaluate(() => { window.__lifecycleTest.reloadMode = 'reject'; });
  await assert.rejects(service.reload('rev-bad'), /Could not reload revision\./);
  await page.evaluate(() => { window.__lifecycleTest.reloadMode = 'ok'; });

  // An open failure is reported through the same request waiter.
  await page.evaluate(() => { window.__lifecycleTest.openMode = 'reject'; });
  await assert.rejects(service.openSpread('spread-a'), /Could not open spread\./);
  await page.evaluate(() => { window.__lifecycleTest.openMode = 'ok'; });

  await service.dispose();
  assert.equal(await page.evaluate(() => window.__lifecycleTest.disposed), true);
  assert.equal(await page.evaluate(() => document.documentElement.classList.contains('imageflow-live-editor-isolated')), false);
  assert.equal(await page.evaluate(() => !!document.getElementById('imageflow-live-editor-isolation')), false);
  await assert.rejects(service.openSpread('spread-a'));
  assert.deepEqual(pageErrors, []);
  console.log('Editor lifecycle passed: identity open, legacy select, delayed finish, rejected finish with revision, reload and disposal.');
} catch (error) {
  exitCode = 1;
  console.error(error instanceof Error ? error.stack ?? error.message : error);
} finally {
  if (browser) await browser.close().catch(() => {});
  if (service) await service.close().catch(() => {});
  await rm(work, { recursive: true, force: true }).catch(() => {});
}
process.exit(exitCode);
