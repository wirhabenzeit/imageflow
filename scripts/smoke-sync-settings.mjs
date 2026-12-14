// Settings → Sync (#306, #461) in the app:
// - Without iCloud entitlements or IMAGEFLOW_SYNC_FOLDER, the pane offers only Off and explains that iCloud requires a
//   signed release, while keeping a fixed height; chooseSyncFolder and generic sync patches are refused.
// - With IMAGEFLOW_SYNC_FOLDER=1, choosing a folder sets it up, opens the Sync window (#307), syncs a book via Start
//   Syncing and Sync Now, shows storage size and unused tooltip, toggles Sync automatically, turns sync off, and keeps
//   a second book opted out until switched on.
// - A settings file naming iCloud in a build without iCloud entitlements leaves sync off and says so.
// - A legacy beta settings file naming S3 loads cleanly with sync off, preserves other settings, and removes any leftover sync-credentials.json.
import assert from 'node:assert/strict';
import { access, mkdir, mkdtemp, readdir, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, closeSettings, testBook, waitForPage } from './ui-actions.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const work = await realpath(await mkdtemp(join(root, '.build/sync-settings-smoke-')));
const profile = join(work, 'profile');
const syncDir = join(work, 'Sync Folder');
await mkdir(syncDir);

async function launch(folderFlag = false) {
  return _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + profile],
    env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1', IMAGEFLOW_SYNC_FOLDER: folderFlag ? '1' : '' } });
}
async function openSettings(app, pane) {
  const start = await app.firstWindow();
  await start.waitForLoadState();
  await start.evaluate((pane) => window.imageflow.showSettings(pane), pane);
  for (const deadline = Date.now() + 15000; Date.now() < deadline; await new Promise((resolve) => setTimeout(resolve, 50))) {
    const settings = app.windows().find((page) => page.url() === 'imageflow://editor/settings');
    if (settings) { settings.setDefaultTimeout(20000); return { start, settings }; }
  }
  throw new Error('Settings did not open.');
}
const savedSettings = async () => JSON.parse(await readFile(join(profile, 'settings.json'), 'utf8').catch(() => '{}'));

let app;
try {
  // 1. Default unentitled build (no folder flag): only Off is offered, with an honest note about signed releases.
  app = await launch(false);
  const initial = await openSettings(app, 'sync');
  const errors = [];
  initial.settings.on('pageerror', (error) => errors.push(error.message));
  await initial.settings.getByRole('tab', { name: 'Sync', selected: true }).waitFor();
  await waitForPage(initial.settings, async () => !!(await window.imageflow.getSettings()).value && !document.querySelector('input[name=sync-kind]')?.disabled);
  assert.deepEqual(await initial.settings.getByRole('radio').evaluateAll((radios) => radios.map((radio) => [radio.value, radio.checked])), [['off', true]]);
  await initial.settings.getByText('iCloud sync requires a signed release of ImageFlow.', { exact: true }).waitFor();
  assert.match((await initial.settings.evaluate(() => window.imageflow.chooseSyncFolder())).error ?? '', /only available/);
  assert.match((await initial.settings.evaluate(() => window.imageflow.updateSettings({ booksFolder: '/tmp' }))).error ?? '', /Invalid app settings/);
  assert.equal(await initial.settings.getByRole('button', { name: 'Manage Synced Books…' }).isEnabled(), false);
  await initial.start.getByRole('button', { name: 'Set Up Sync…' }).waitFor();
  const pane = await initial.settings.evaluate(() => document.querySelector('.settings-window > div').getBoundingClientRect().height);
  assert.deepEqual(errors, []);
  await closeApp(app);

  // 2. Folder backend (development/tests): set up, sync a book, check Sync window sizes/tooltips, toggle preferences, turn off.
  app = await launch(true);
  const { start, settings } = await openSettings(app, 'sync');
  settings.on('pageerror', (error) => errors.push(error.message));
  await settings.getByRole('tab', { name: 'Sync', selected: true }).waitFor();
  await waitForPage(settings, async () => !!(await window.imageflow.getSettings()).value && !document.querySelector('input[name=sync-kind]')?.disabled);
  assert.deepEqual(await settings.getByRole('radio').evaluateAll((radios) => radios.map((radio) => [radio.value, radio.checked])), [['off', true], ['folder', false]]);
  const height = () => settings.evaluate(() => document.querySelector('.settings-window > div').getBoundingClientRect().height);
  const sameHeight = async (what) => assert.equal(await height(), pane, what + ' keeps the height of the pane');

  await app.evaluate(({ dialog }, dir) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths: [dir] }); }, syncDir);
  await settings.locator('input[name=sync-kind][value=folder]').click();
  await settings.locator('.sync-place', { hasText: /^Sync Folder$/ }).waitFor();
  assert.equal(await settings.locator('input[name=sync-kind][value=folder]').isChecked(), true);
  await sameHeight('A folder');

  const syncPage = async () => {
    for (let attempt = 0; attempt < 400; attempt++) {
      const page = app.windows().find((page) => page.url() === 'imageflow://editor/sync');
      if (page) { page.setDefaultTimeout(30000); return page; }
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
    throw new Error('The Sync window did not open.');
  };
  let sync = await syncPage();
  await sync.getByText('No books on this Mac or in “Sync Folder”.').waitFor();
  await start.getByRole('button', { name: 'Set Up Sync…' }).waitFor({ state: 'detached' });

  // Sync automatically (#284) is on by default, an ordinary preference: unchecking it is saved as `false`.
  await settings.getByRole('checkbox', { name: 'Keep originals on this Mac' }).waitFor();
  const automatic = settings.getByRole('checkbox', { name: 'Sync automatically' });
  assert.equal(await automatic.isChecked(), true);
  await automatic.uncheck();
  await waitForPage(settings, async () => (await window.imageflow.getSettings()).value?.syncAutomatically === false);
  await automatic.check();
  await waitForPage(settings, async () => (await window.imageflow.getSettings()).value?.syncAutomatically === undefined);

  const saved = await savedSettings();
  assert.deepEqual(saved.sync, { kind: 'folder', path: syncDir });
  // A backend is set only through Settings → Sync: the generic settings patch may not set one, from any window.
  for (const page of [settings, start]) {
    assert.match((await page.evaluate((sync) => window.imageflow.updateSettings({ sync }), { kind: 'folder', path: work })).error, /Settings → Sync/);
  }
  assert.deepEqual((await savedSettings()).sync, saved.sync);

  // Start Syncing trusts and pushes a book; Sync Now pushes an edit; Sync window shows size and unused tooltip.
  await app.evaluate(({ dialog }) => {
    globalThis.asked = [];
    dialog.showMessageBox = async (...args) => { globalThis.asked.push(args.at(-1).message); return { response: 0, checkboxChecked: false }; };
  });
  const book = await testBook(app, join(work, 'Folder Book.imageflow'), true);
  book.setDefaultTimeout(30000);
  await book.locator('iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  const windowId = await app.browserWindow(book).then((window) => window.evaluate((window) => window.id));
  const menu = (id) => app.evaluate(({ Menu, BrowserWindow }, { id, windowId }) => {
    const item = Menu.getApplicationMenu().getMenuItemById(id);
    if (!item?.enabled) return false;
    item.click(undefined, BrowserWindow.fromId(windowId));
    return true;
  }, { id, windowId });
  for (let attempt = 0; !await menu('sync-start'); attempt++) {
    assert.ok(attempt < 400, 'a book offers Start Syncing once sync is set up');
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  const statusIs = (state) => waitForPage(book, (state) => document.querySelector('.sync-status')?.getAttribute('data-state') === state, state);
  await statusIs('in-sync');
  assert.match(await book.locator('.sync-status').getAttribute('title'), /Sync Folder/, 'the status names the folder');
  const bookId = (await book.evaluate(() => window.imageflow.currentProject())).value.project.bookId;
  const snapshots = async (id = bookId) => (await readdir(join(syncDir, 'books', id, 'snapshots')).catch(() => [])).filter((f) => f.endsWith('.json'));
  assert.equal((await snapshots()).length, 1, 'the first commit is in the sync folder');
  assert.ok((await app.evaluate(() => globalThis.asked)).includes('Trust this book and sync it?'), 'Start Syncing asked to trust the book');
  for (let attempt = 0; (await readdir(join(syncDir, 'books', bookId, 'originals')).catch(() => [])).length === 0; attempt++) {
    assert.ok(attempt < 400, 'the book’s own originals follow the commit');
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  await book.evaluate(async () => {
    const { value } = await window.imageflow.currentProject();
    value.project.title = 'Edited before Sync Now';
    return window.imageflow.saveProject(value.id, { project: value.project, photoIndex: value.photoIndex });
  });
  await statusIs('ahead');
  assert.equal(await menu('sync-now'), true);
  for (let attempt = 0; (await snapshots()).length < 2; attempt++) {
    assert.ok(attempt < 400, 'Sync Now pushed the edit');
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  await statusIs('in-sync');

  const row = sync.locator('.sync-row[data-book="' + bookId + '"]');
  await row.locator('.sync-state', { hasText: 'Up to date' }).waitFor();
  assert.equal(await row.getByRole('switch').getAttribute('aria-checked'), 'true');
  await row.locator('.sync-size', { hasText: /^[0-9.]+ (KB|MB)$/ }).waitFor();
  const size = row.locator('.sync-size');
  assert.match(await size.getAttribute('title'), /^[0-9.]+ [KM]B\n(.+: .+\n)*Texts, files and history: .+\n\nLooking for what is no longer used…$/);
  await row.hover();
  await sync.locator('.sync-row[data-book="' + bookId + '"] .sync-size:is([title$="All of it is in use."], [title*="Clean Up can free"])').waitFor();

  // Off stops syncing cleanly.
  await settings.locator('input[name=sync-kind][value=off]').click();
  for (let attempt = 0; (await savedSettings()).sync; attempt++) {
    assert.ok(attempt < 400, 'sync is off');
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  await waitForPage(book, () => !document.querySelector('.sync-status'));
  await sync.getByText('Sync is off on this Mac.', { exact: true }).waitFor();
  await sameHeight('Off');

  // A second book made while sync is off stays opted out when sync is turned back on, until switched on in the Sync window.
  const second = await testBook(app, join(work, 'Second Book.imageflow'), true);
  await second.locator('iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  await second.close();
  const allSnapshots = async () => {
    const books = await readdir(join(syncDir, 'books')).catch(() => []);
    let count = 0;
    for (const id of books) count += (await snapshots(id)).length;
    return count;
  };
  const before = await allSnapshots();
  await app.evaluate(({ dialog }, dir) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths: [dir] }); }, syncDir);
  await settings.locator('input[name=sync-kind][value=folder]').click();
  await settings.locator('.sync-place', { hasText: /^Sync Folder$/ }).waitFor();
  sync = await syncPage();
  const secondRow = sync.getByRole('row', { name: 'Second Book' });
  await secondRow.locator('.sync-state', { hasText: 'Not syncing' }).waitFor();
  assert.equal(await secondRow.getByRole('switch').getAttribute('aria-checked'), 'false');
  await sync.locator('.sync-row[data-book="' + bookId + '"] .sync-state', { hasText: 'Up to date' }).waitFor();
  const again = await testBook(app, join(work, 'Second Book.imageflow'), false);
  await again.locator('iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  await again.evaluate(() => window.imageflow.currentProject());
  for (let attempt = 0; !await app.evaluate(({ Menu }) => Menu.getApplicationMenu().getMenuItemById('sync-start')?.enabled); attempt++) {
    assert.ok(attempt < 400, 'the book that was not turned on offers Start Syncing');
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  await new Promise((resolve) => setTimeout(resolve, 1500));
  assert.equal(await allSnapshots(), before, 'nothing was pushed');
  await secondRow.getByRole('switch').click();
  await secondRow.locator('.sync-state', { hasText: 'Up to date' }).waitFor();
  assert.equal(await allSnapshots(), before + 1);
  await settings.locator('input[name=sync-kind][value=off]').click();
  await waitForPage(book, () => !document.querySelector('.sync-status'));
  assert.deepEqual(errors, []);
  await closeSettings(app);
  await closeApp(app);

  // 3. A settings file naming iCloud in a build without iCloud entitlements: sync is off and the pane says so.
  await writeFile(join(profile, 'settings.json'), JSON.stringify({ ...await savedSettings(), sync: { kind: 'icloud' } }));
  app = await launch(false);
  const plain = await openSettings(app, 'sync');
  await plain.settings.getByRole('tab', { name: 'Sync', selected: true }).waitFor();
  await plain.settings.getByText('iCloud sync is not available in this build of ImageFlow, so sync is off on this Mac.', { exact: true }).waitFor();
  assert.equal(await plain.settings.evaluate(() => document.querySelector('.settings-window > div').getBoundingClientRect().height), pane);
  assert.equal((await plain.settings.evaluate(() => window.imageflow.syncBackendState())).value?.icloud, undefined);
  assert.match((await plain.settings.evaluate(() => window.imageflow.saveSyncBackend({ backend: { kind: 'icloud' } }))).error, /not available/);
  assert.match((await plain.settings.evaluate(() => window.imageflow.updateSettings({ sync: { kind: 'icloud' } }))).error, /Settings → Sync/);
  assert.match((await plain.settings.evaluate(() => window.imageflow.updateSettings({ syncBooksUnchosen: true }))).error, /Settings → Sync/);
  assert.equal(await app.evaluate(({ Menu }) => Menu.getApplicationMenu().getMenuItemById('sync-setup')?.enabled), true, 'File → Sync offers Set Up Sync…');
  assert.equal((await plain.start.evaluate(() => window.imageflow.libraryRemote())).value, null, 'the library lists no remote');
  await closeApp(app);

  // 4. A legacy beta settings file naming S3 loads cleanly with sync off, keeps other settings, and cleans up sync-credentials.json.
  const staleCredentials = join(profile, 'sync-credentials.json');
  await writeFile(staleCredentials, JSON.stringify({ entries: {} }));
  await writeFile(join(profile, 'settings.json'), JSON.stringify({ appearance: 'dark', sync: { kind: 's3', endpoint: 'https://s3.example.com', region: 'auto', bucket: 'books' } }));
  app = await launch(false);
  const migrated = await openSettings(app, 'sync');
  await migrated.settings.getByRole('tab', { name: 'Sync', selected: true }).waitFor();
  const loaded = (await migrated.settings.evaluate(() => window.imageflow.getSettings())).value;
  assert.equal(loaded?.appearance, 'dark');
  assert.equal(loaded?.sync, undefined);
  await assert.rejects(() => access(staleCredentials), { code: 'ENOENT' });
  await closeApp(app);
  app = undefined;
  console.log('Sync settings smoke passed.');
} finally {
  if (app) await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
