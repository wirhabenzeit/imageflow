// Exercise Window commands against a real book and an isolated local sync folder.
import assert from 'node:assert/strict';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, nextWindow, testBook } from './ui-actions.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build/management-'));
const profile = join(work, 'profile');
const backend = join(work, 'Library');
let app;
try {
  await mkdir(profile);
  await mkdir(backend);
  await writeFile(join(profile, 'settings.json'), JSON.stringify({ sync: { kind: 'folder', path: backend } }));
  const env = { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' };
  delete env.ELECTRON_RUN_AS_NODE;
  app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + profile], env });
  const welcome = await app.firstWindow();
  await welcome.getByRole('button', { name: 'Synced Books', exact: true }).waitFor({ timeout: 10000 });
  const menu = await app.evaluate(({ Menu }) => {
    const root = Menu.getApplicationMenu();
    return ['window-assets', 'window-templates', 'sync-manage'].map(id => {
      const { enabled, accelerator } = root.getMenuItemById(id);
      return { enabled, accelerator };
    });
  });
  assert.deepEqual(menu.map(item => item.enabled), [false, true, true], 'only Assets requires a book');
  assert.deepEqual(menu.map(item => item.accelerator), [2, 3, 4].map(n => (process.platform === 'darwin' ? 'Control+Command+' : 'Ctrl+Shift+') + n));
  // Fail just this window's first reload, leaving the normal recents handler in place.
  const welcomeWindow = await app.browserWindow(welcome);
  await welcomeWindow.evaluate(w => {
    w.webContents.ipc.handleOnce('app:recents', () => ({ error: 'Could not read recent books.' }));
  });
  await welcome.reload();
  await welcome.getByRole('alert').filter({ hasText: 'Could not read recent books.' }).waitFor({ timeout: 5000 });
  await welcome.getByRole('heading', { name: 'Couldn’t load the book list.' }).waitFor({ timeout: 5000 });
  assert.equal(await welcome.locator('.recent-books').getAttribute('aria-busy'), 'false');
  await welcome.reload();
  await welcome.getByRole('heading', { name: 'No books yet' }).waitFor({ timeout: 5000 });
  const page = await testBook(app, join(work, 'Norway.imageflow'), true);
  await page.locator('.canvas-live-frame[data-current][data-ready]').waitFor();
  const owner = await (await app.browserWindow(page)).evaluate(w => w.id);
  for (const [id, path, ready] of [
    ['window-assets', 'assets', '.asset-row'],
    ['window-templates', 'templates', '.template-settings [role="option"]'],
    ['sync-manage', 'sync', '.sync-row[data-state]'],
  ]) {
    const open = () => app.evaluate(({ Menu, BrowserWindow }, { id, owner }) => {
      const item = Menu.getApplicationMenu().getMenuItemById(id);
      if (!item?.enabled) throw new Error('Unavailable command ' + id);
      item.click(item, BrowserWindow.fromId(owner));
    }, { id, owner });
    const url = 'imageflow://editor/' + path;
    const [view] = await Promise.all([nextWindow(app, url), open()]);
    await view.locator(ready).first().waitFor({ timeout: 12000 });
    await open();
    const native = await app.browserWindow(view);
    const title = await native.evaluate(w => w.getTitle());
    if (path === 'assets') assert.match(title, /Norway/);
    if (path === 'templates') await view.locator('.template-library-row[aria-selected="true"]').waitFor({ timeout: 5000 });
    const readyImages = () => view.locator('.asset-icon img, .template-hero img, .sync-cover img')
      .evaluateAll(images => Promise.all(images.map(image => image.decode())));
    await readyImages();
    await view.screenshot({ path: join(work, path + '.png') });
    if (path === 'assets') {
      const search = view.getByRole('searchbox', { name: 'Search assets' });
      await search.fill('segla.jpg');
      await view.getByRole('option').click();
      const actions = view.getByRole('button', { name: 'Actions', exact: true });
      await actions.waitFor();
      await app.evaluate(({ Menu }) => {
        const popup = Menu.prototype.popup;
        Menu.prototype.popup = function ({ x, y, callback }) {
          Menu.prototype.popup = popup;
          globalThis.assetMenuPosition = { x, y };
          callback?.();
        };
      });
      const anchor = await actions.evaluate(button => {
        const { left, bottom } = button.getBoundingClientRect();
        return { x: Math.round(left), y: Math.round(bottom) };
      });
      await view.mouse.move(5, 5);
      await actions.press('Enter');
      const position = await app.evaluate(() => new Promise(resolve => {
        const deadline = Date.now() + 3000;
        const check = () => globalThis.assetMenuPosition || Date.now() >= deadline
          ? resolve(globalThis.assetMenuPosition) : setTimeout(check, 20);
        check();
      }));
      assert.deepEqual(position, anchor, 'keyboard activation anchors the menu to Actions');
      await search.fill('no-such-asset');
      await view.getByRole('button', { name: 'Clear Search and Filters' }).click();
      assert.equal(await search.inputValue(), '');
      assert.ok(await view.getByRole('option').count() > 1);
    }
    if (path === 'templates') {
      const search = view.getByRole('searchbox', { name: 'Search templates' });
      const detail = view.getByRole('region', { name: 'Template details' });
      await detail.evaluate(node => { node.scrollTop = node.scrollHeight; });
      await view.locator('.template-detail.more-above').waitFor({ timeout: 5000 });
      await search.fill('calendar');
      await view.getByRole('option', { selected: true, name: /Wall calendar/ }).waitFor();
      assert.equal(await view.getByRole('option').count(), 1);
      assert.equal(await detail.evaluate(node => node.scrollTop === 0 && !node.classList.contains('more-above')), true);
      await app.evaluate(({ dialog }) => {
        dialog.showSaveDialog = async (_owner, options) => {
          globalThis.managementSaveTitle = options.title;
          return { canceled: true };
        };
      });
      await view.getByRole('button', { name: 'New Book…' }).click();
      await view.locator('.template-settings button.primary:enabled').waitFor({ timeout: 12000 });
      assert.equal(await app.evaluate(() => globalThis.managementSaveTitle), 'New Book');
      await search.fill('no-such-template');
      assert.ok(await view.getByRole('button', { name: 'New Book…' }).isDisabled());
      await view.getByRole('button', { name: 'Clear Search' }).click();
      assert.equal(await search.inputValue(), '');
      await view.getByRole('option', { selected: true, name: /Photobook/ }).waitFor();
    }
    if (path === 'sync') {
      const [settings] = await Promise.all([nextWindow(app, 'imageflow://editor/settings'), view.getByRole('button', { name: 'Sync Settings…' }).click()]);
      await settings.getByRole('tab', { name: 'Sync', selected: true }).waitFor({ timeout: 5000 });
      await settings.screenshot({ path: join(work, 'settings.png') });
    }
    if (path !== 'sync') {
      // Hidden Electron windows cannot switch native focus. Check both styles applied by useListSelection.
      const colors = await view.getByRole('option', { selected: true }).evaluate(row => {
        const color = () => getComputedStyle(row).backgroundColor;
        const root = document.documentElement.classList;
        const inactive = root.contains('window-inactive');
        root.remove('window-inactive');
        const active = color();
        root.add('window-inactive');
        const dimmed = color();
        root.toggle('window-inactive', inactive);
        return [active, dimmed];
      });
      assert.notEqual(colors[0], colors[1], path + ' dims inactive selection');
    }
    const width = await native.evaluate(w => { const size = w.getMinimumSize(); w.setSize(...size); return size[0]; });
    await view.waitForFunction(width => outerWidth === width, width, { timeout: 5000 });
    await view.emulateMedia({ colorScheme: 'dark' });
    await readyImages();
    await view.screenshot({ path: join(work, path + '-minimum.png') });
    const clipped = await view.evaluate(() => [...document.querySelectorAll('main, .window-toolbar, .window-footer')]
      .filter(node => node.scrollWidth > node.clientWidth + 1).map(node => node.className));
    assert.deepEqual(clipped, [], path + ' fits at minimum width');
    assert.equal(app.windows().filter(p => p.url() === url).length, 1, path + ' reuses its window');
  }
  console.log('Window commands, recovery, keyboard menus, reuse and minimum sizes passed.');
} finally {
  try { if (app) await closeApp(app); }
  finally { await rm(work, { recursive: true, force: true }); }
}
