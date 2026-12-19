// Headless check of the real React embedded lifecycle against the Node document service: an active inline text edit
// is flushed and saved by finishEditing() while the backend delays the save, and a rejected save rejects finish with
// the backend's error while keeping the inline editor open for retry.
// Usage: npm run build && node mac/checks/editor-save-lifecycle.mjs
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { access, mkdtemp, readdir, rm } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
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

const built = spawnSync(process.execPath, [join(root, 'mac/service/build.mjs')], { cwd: root, stdio: 'inherit' });
if (built.status !== 0) process.exit(built.status ?? 1);
const { createNodeBackend } = await import('../service/backend.generated.mjs');
const { startEditor } = await import('../service/editor-server.mjs');

const work = await mkdtemp(join(tmpdir(), 'imageflow-editor-save-lifecycle-'));
const backend = await createNodeBackend({ dist: join(root, 'dist') });
const realCall = backend.call.bind(backend);
let saveMode = 'normal';
let saveDelay = 0;
let saveCalls = 0;
backend.call = async (method, args) => {
  if (method === 'saveProject') {
    saveCalls++;
    if (saveDelay) await new Promise((resolve) => setTimeout(resolve, saveDelay));
    if (saveMode === 'reject') return { error: 'Simulated disk full' };
  }
  return realCall(method, args);
};
let service;
let browser;
let exitCode = 0;
try {
  service = await startEditor(backend);
  browser = await chromium.launch({ headless: true, executablePath: await findChromium() });
  const page = await browser.newPage({ viewport: { width: 900, height: 455 }, deviceScaleFactor: 1 });
  page.setDefaultTimeout(30000);
  const pageErrors = [];
  page.on('pageerror', (error) => pageErrors.push(error.message));
  // Sheet 0 is the book's cover, which every book has; the title spread is the sheet after it.
  await page.goto(service.url + '?sheet=1', { waitUntil: 'domcontentloaded' });
  await service.ready(1);
  await page.waitForSelector('iframe.canvas-live-frame[data-current][data-ready]', { timeout: 60000 });

  const openHeadingEditor = async () => {
    const frame = page.frameLocator('iframe.canvas-live-frame[data-current][data-ready]');
    const heading = frame.locator('[data-edit="heading"]').first();
    await heading.waitFor();
    const box = await heading.boundingBox();
    assert.ok(box && box.width > 0 && box.height > 0);
    await page.mouse.click(box.x + box.width / 2, box.y + box.height / 2);
    await page.locator('.inline-text-editor').waitFor();
    const input = page.frameLocator('.inline-text-editor iframe').locator('[contenteditable="true"]').first();
    await input.waitFor();
    return input;
  };

  const input = await openHeadingEditor();
  await input.fill('Delayed heading');
  saveDelay = 250;
  const started = Date.now();
  const committed = await service.finishEditing();
  assert.ok(Date.now() - started >= 200, 'finishEditing did not wait for the delayed save');
  assert.equal(saveCalls, 1);
  assert.equal(await page.locator('.inline-text-editor').count(), 0);
  const saved = await realCall('currentProject', []);
  assert.equal(saved.value.id, committed.revision);
  assert.equal(saved.value.project.spreads[0].params.heading, 'Delayed heading');

  // Reopen the spread (identity open), begin another edit, and reject its save.
  saveDelay = 0;
  await service.openSpread('title');
  await page.waitForSelector('iframe.canvas-live-frame[data-current][data-ready]', { timeout: 60000 });
  const inputAgain = await openHeadingEditor();
  await inputAgain.fill('Rejected heading');
  saveMode = 'reject';
  await assert.rejects(service.finishEditing(), /Simulated disk full/);
  assert.equal(await page.locator('.inline-text-editor').count(), 1, 'a rejected finish leaves the inline editor open to retry');
  const state = await (await fetch(service.url + 'control/state')).json();
  assert.equal(state.lastFinish.ok, false);
  assert.match(state.lastFinish.error, /Simulated disk full/);
  assert.equal(state.lastFinish.revision, committed.revision);

  // The save can be retried after the backend recovers.
  saveMode = 'normal';
  const retried = await service.finishEditing();
  assert.notEqual(retried.revision, committed.revision);
  const afterRetry = await realCall('currentProject', []);
  assert.equal(afterRetry.value.project.spreads[0].params.heading, 'Rejected heading');
  assert.deepEqual(pageErrors, []);
  console.log('React embedded save lifecycle passed: delayed finish waited and committed; rejected save kept editing and retried.');
} catch (error) {
  exitCode = 1;
  console.error(error instanceof Error ? error.stack ?? error.message : error);
} finally {
  if (browser) await browser.close().catch(() => {});
  if (service) await service.close().catch(() => {});
  else if (backend) await backend.close?.().catch(() => {});
  await rm(work, { recursive: true, force: true }).catch(() => {});
}
process.exit(exitCode);
