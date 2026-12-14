// After building and staging the desktop app, run with node scripts/review-windows.mjs.
// Use a private profile and folder backend. Only the remote listing is simulated.
import assert from 'node:assert/strict';
import { mkdir, mkdtemp, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, menuAction, nextWindow, popupAction, testBook } from './ui-actions.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build/window-review-'));
const profile = join(work, 'profile'), backend = join(work, 'Sync');
await mkdir(profile);
await mkdir(backend);
await writeFile(join(profile, 'settings.json'), JSON.stringify({ sync: { kind: 'folder', path: backend } }));
console.log(work);
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + profile],
  env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
const open = async (name, request) => (await Promise.all([nextWindow(app, 'imageflow://editor/' + name), request()]))[0];
async function capture(page, name) {
  const owner = await app.browserWindow(page);
  const [normal, minimum] = await owner.evaluate(w => [w.getSize(), w.isResizable() && w.getMinimumSize()]);
  for (const [size, bounds] of [['normal', normal], ['minimum', minimum]]) {
    if (!bounds) continue;
    await owner.evaluate((w, [width, height]) => w.setSize(width, height), bounds);
    for (const colorScheme of ['light', 'dark']) {
      await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' });
      await page.evaluate(async () => {
        await document.fonts.ready;
        await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
      });
      const file = name + '-' + size + '-' + colorScheme;
      await page.screenshot({ path: join(work, file + '.png'), animations: 'disabled' });
      const [width, height, overflow] = await page.evaluate(() => [innerWidth, innerHeight, document.documentElement.scrollWidth - innerWidth]);
      console.log(file, width, height);
      assert.ok(overflow <= 1, file + ' overflows by ' + overflow + 'px');
    }
  }
  await owner.evaluate((w, [width, height]) => w.setSize(width, height), normal);
  await owner.dispose();
}
try {
  const start = await app.firstWindow();
  await start.locator('.recent-empty').waitFor();
  await start.locator('.recent-books[aria-busy=false]').waitFor();
  await capture(start, 'start-empty');
  const sync = await open('sync', () => start.evaluate(() => window.imageflow.showSync()));
  await sync.getByText('No books on this Mac or in “Sync”.').waitFor();
  await capture(sync, 'sync-empty');
  await app.evaluate(({ ipcMain }) => {
    const original = ipcMain._invokeHandlers.get('books:remote');
    ipcMain.removeHandler('books:remote');
    const pending = [];
    ipcMain.handle('books:remote', () => new Promise(resolve => pending.push(resolve)));
    globalThis.finishListing = () => {
      ipcMain.removeHandler('books:remote');
      ipcMain.handle('books:remote', original);
      for (const resolve of pending) resolve({ error: 'The sync folder is unavailable. Check the connection and try again.' });
    };
  });
  await Promise.all([start.reload(), sync.reload()]);
  await start.locator('.library-note').waitFor();
  await sync.locator('.sync-window[aria-busy=true]').waitFor();
  await capture(start, 'start-loading');
  await sync.getByText('Looking for books…').waitFor();
  await capture(sync, 'sync-loading');
  await app.evaluate(() => globalThis.finishListing());
  await start.getByText('· Sync unavailable').waitFor();
  await sync.locator('.sync-summary[role=alert]').waitFor();
  await capture(start, 'start-error');
  await sync.getByText('Couldn’t load the book list.').waitFor();
  await capture(sync, 'sync-error');
  const settings = await open('settings', () => start.evaluate(() => window.imageflow.showSettings('sync')));
  await settings.getByRole('tab', { name: 'Sync', selected: true }).waitFor();
  await capture(settings, 'settings');
  const templates = await open('templates', () => start.evaluate(() => window.imageflow.showTemplates()));
  await templates.locator('.template-library-row').first().waitFor();
  await capture(templates, 'templates');
  const page = await testBook(app, join(work, 'A long title for an illustrated collection of photographs from the coast.imageflow'), true);
  await page.locator('.canvas iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  await capture(page, 'editor');
  await page.locator('.book-check-toggle').click();
  await page.locator('.book-check-panel').waitFor();
  await capture(page, 'check');
  const assets = await open('assets', () => page.evaluate(() => window.imageflow.showAssets([])));
  await assets.locator('.asset-row').first().waitFor();
  await capture(assets, 'assets');
  await assets.getByRole('searchbox').fill('no such asset');
  await assets.locator('.asset-empty').waitFor();
  await capture(assets, 'assets-empty');
  await sync.reload();
  await sync.locator('.sync-row[data-state]').first().waitFor();
  await capture(sync, 'sync-book');
  await menuAction(app, 'Welcome to ImageFlow');
  await start.locator('.library-local').first().waitFor();
  await capture(start, 'start-book');
  // A failed remote listing must leave the local book visible.
  await app.evaluate(({ ipcMain }) => {
    ipcMain.removeHandler('books:remote');
    ipcMain.handle('books:remote', () => ({ error: 'The sync folder is unavailable.' }));
  });
  await sync.reload();
  await sync.locator('.sync-summary[role=alert]').waitFor();
  await sync.locator('.sync-row[data-state]').first().waitFor();
  assert.equal(await sync.locator('.sync-empty').count(), 0);
  await capture(sync, 'sync-local-error');
  // Hold the local rename open while the remote is unavailable. Only the failure is an alert.
  await app.evaluate(({ ipcMain }) => {
    const rename = ipcMain._invokeHandlers.get('app:rename-recent');
    const ready = new Promise(resolve => { globalThis.finishRename = resolve; });
    ipcMain.removeHandler('app:rename-recent');
    ipcMain.handle('app:rename-recent', async (...args) => { await ready; return rename(...args); });
  });
  await popupAction(app, sync, sync.locator('.sync-row[data-state]').first(), 'Rename…', { button: 'right' });
  const title = sync.getByRole('textbox', { name: 'Book title' });
  await title.fill('Coastal photographs');
  await title.press('Enter');
  await sync.locator('.sync-summary[role=status]', { hasText: 'Renaming…' }).waitFor();
  assert.equal(await sync.locator('.sync-summary.sync-state-problem').count(), 0);
  await app.evaluate(() => globalThis.finishRename());
  await sync.locator('.sync-summary[role=alert]', { hasText: 'The sync folder is unavailable.' }).waitFor();
} finally {
  await closeApp(app);
}
