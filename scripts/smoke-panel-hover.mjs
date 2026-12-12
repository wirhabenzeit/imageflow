import assert from 'node:assert/strict';
import { mkdtemp } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, menuAction, popupAction, testBook } from './ui-actions.mjs';
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'panel-hover-'));
const env = { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' }; delete env.ELECTRON_RUN_AS_NODE;
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')], env });
try {
  const page = await testBook(app, join(work, 'Panels.imageflow'), true);
  await page.locator('.book-frame-book[data-current][data-ready]').waitFor();
  await page.evaluate(() => {
    window.panelWrites = [];
    const write = Storage.prototype.setItem;
    Storage.prototype.setItem = function(key, value) { if (key === 'imageflow.workspace.v1') window.panelWrites.push(JSON.parse(value)); return write.call(this, key, value); };
  });
  const divider = page.getByRole('separator', { name: 'Resize Sidebar' });
  const box = await divider.boundingBox();
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  await page.mouse.down();
  for (let i = 1; i <= 20; i++) await page.mouse.move(box.x + box.width / 2 + i * 4, box.y + box.height / 2);
  assert.equal(await page.evaluate(() => window.panelWrites.length), 0, 'no persistence during drag');
  await page.mouse.up();
  await page.waitForFunction(() => window.panelWrites.length === 1);
  const size = Number(await divider.getAttribute('aria-valuenow'));
  assert.equal(await page.evaluate(() => window.panelWrites[0].left), size);
  await divider.focus(); await page.keyboard.press('ArrowRight');
  await page.waitForFunction(() => window.panelWrites.length === 2);
  assert.equal(Number(await divider.getAttribute('aria-valuenow')), size + 10);
  await page.keyboard.press('Home');
  await page.waitForFunction(() => window.panelWrites.length === 3);
  assert.equal(Number(await divider.getAttribute('aria-valuenow')), 232);
  // Keyboard resizing animates the grid. Wait for its final width before measuring click coordinates.
  await page.locator('.workspace').evaluate(async workspace => {
    workspace.getBoundingClientRect();
    await Promise.all(workspace.getAnimations().map(animation => animation.finished));
  });
  // data-current marks the newest frame, which may still be loading behind the shown one; hover a rendered one.
  await page.waitForSelector('.book-frame-book[data-current][data-ready]', { state: 'attached', timeout: 30000 });
  const sheet = page.frameLocator('.book-frame-book[data-current]').locator('.if-spread-container[data-spread]').nth(2);
  await sheet.scrollIntoViewIfNeeded();
  const bounds = await sheet.boundingBox(); const id = await sheet.getAttribute('data-spread');
  await page.mouse.move(bounds.x + bounds.width / 2, bounds.y + 12);
  await page.locator('.sheet-hover[data-canvas-spread="' + id + '"]').waitFor();
  await page.mouse.click(bounds.x + bounds.width / 2, bounds.y + 12);
  await page.locator('.sheet-selection[data-canvas-spread="' + id + '"]').waitFor();
  assert.equal(await page.locator('.sheet-hover').count(), 0);
  await page.mouse.move(5, 5);
  assert.equal(await page.locator('.sheet-hover').count(), 0);
  console.log('Panel persistence, keyboard sizing, canvas hover and selection passed.');
  await page.emulateMedia({ reducedMotion: 'reduce' });
  const capture = async name => {
    for (const colorScheme of ['dark', 'light']) {
      await page.emulateMedia({ colorScheme, reducedMotion: 'reduce' });
      await page.screenshot({ path: join(work, name + '-' + colorScheme + '.png') });
    }
  };
  await capture('expanded');
  const setMode = async (name, mode) => {
    await app.evaluate(({ Menu }, { name, mode }) => {
      Menu.prototype.popup = function ({ callback }) {
        const choice = this.items.find(item => item.label === name)?.submenu?.items.find(item => item.label === mode);
        if (!choice?.enabled) throw new Error('Missing workspace option ' + name + ' / ' + mode);
        choice.click(choice);
        callback?.();
      };
    }, { name, mode });
    await page.getByRole('button', { name: 'Workspace', exact: true }).click();
  };
  const modes = [['left', 'Sidebar'], ['right', 'Inspector'], ['bottom', 'Assets']];
  for (const [side, name] of modes) {
    await setMode(name, 'Compact');
    await page.locator('[data-panel="' + side + '"][data-mode="compact"]').waitFor();
  }
  await page.waitForFunction(() => window.panelWrites.length === 6);
  await page.locator('.book-frame-book[data-current][data-ready]').waitFor();
  await page.waitForTimeout(600);
  await capture('compact');
  const canvasSize = () => page.locator('.canvas').evaluate(node => [node.offsetLeft, node.offsetTop, node.clientWidth, node.clientHeight,
    node.scrollLeft, node.scrollTop, document.querySelector('.canvas-zoom-value').textContent]);
  const before = await canvasSize();
  for (const [side, name] of modes) {
    const overlay = page.locator('[data-panel="' + side + '"][data-preview]');
    await page.getByRole('button', { name: 'Reveal ' + name }).hover();
    await overlay.waitFor({ timeout: 3000 });
    await page.waitForTimeout(350);
    assert.deepEqual(await canvasSize(), before, name + ' preview keeps the canvas fixed');
    await page.screenshot({ path: join(work, side + '.png') });
    await page.mouse.move(5, 5);
    await overlay.waitFor({ state: 'detached', timeout: 3000 });
  }
  assert.equal(await page.evaluate(() => window.panelWrites.length), 6, 'previews do not change preferences');
  // Keyboard reveal hands focus to the overlay and Escape returns it to the rail.
  const revealAssets = page.getByRole('button', { name: 'Reveal Assets' });
  await revealAssets.press('Enter');
  await page.waitForFunction(() => document.activeElement?.getAttribute('aria-label') === 'Pin Assets');
  await page.keyboard.press('Escape');
  await page.waitForFunction(() => document.activeElement?.getAttribute('aria-label') === 'Reveal Assets');
  const drag = await page.evaluateHandle(() => {
    const data = new DataTransfer();
    data.setData('application/x-imageflow-photo', 'one');
    return data;
  });
  await revealAssets.dispatchEvent('dragenter', { dataTransfer: drag });
  await page.locator('.sources-host[data-preview]').waitFor({ timeout: 3000 });
  await page.locator('.sources-host').dispatchEvent('dragleave', { dataTransfer: drag });
  await page.locator('.sources-host[data-preview]').waitFor({ state: 'detached', timeout: 3000 });
  await drag.dispose();
  await menuAction(app, 'Focus Mode');
  await page.locator('.workspace[data-focus-mode]').waitFor();
  assert.equal(await page.locator('[data-mode="hidden"]').count(), 3);
  await page.screenshot({ path: join(work, 'focus.png') });
  await page.getByRole('button', { name: 'Reveal Inspector' }).hover();
  await page.getByRole('button', { name: 'Pin Inspector' }).click({ timeout: 3000 });
  await page.locator('.workspace[data-focus-mode] .inspector-host[data-mode="expanded"]').waitFor({ timeout: 3000 });
  assert.equal(await page.locator('[data-mode="hidden"]').count(), 2, 'pinning leaves the other panels hidden');
  // The left page of Contents is a placed photo. Navigation should reveal just the compact strip.
  await sheet.scrollIntoViewIfNeeded();
  const placed = await sheet.boundingBox();
  const canvas = page.locator('.canvas');
  const view = await canvas.boundingBox();
  await popupAction(app, page, canvas, 'Show in Assets', { button: 'right', position: {
    x: placed.x + placed.width / 4 - view.x, y: Math.max(30, placed.y - view.y + 60),
  } });
  await page.locator('.workspace[data-focus-mode] .sources-host[data-mode="compact"] .source-photo[aria-selected="true"]').waitFor({ timeout: 5000 });
  assert.equal(await page.locator('[data-mode="hidden"]').count(), 1);
  await page.mouse.move(5, 5);
  await menuAction(app, 'Focus Mode');
  await page.locator('.workspace[data-focus-mode]').waitFor({ state: 'detached' });
  assert.equal(await page.locator('[data-mode="compact"]').count(), 3);
  assert.equal(await page.evaluate(() => window.panelWrites.length), 6, 'focus restores the workspace without a preference write');
  await page.getByRole('button', { name: 'Reveal Inspector' }).click();
  await page.getByRole('button', { name: 'Pin Inspector' }).click();
  await page.getByRole('separator', { name: 'Resize Inspector' }).waitFor();
  assert.equal(await page.locator('[data-mode="expanded"]').count(), 1);
  await setMode('Assets', 'Hidden');
  await page.waitForFunction(() => window.panelWrites.at(-1)?.bottomHidden);
  await page.reload({ waitUntil: 'domcontentloaded' });
  await page.locator('.book-frame-book[data-current][data-ready]').waitFor();
  assert.equal(await page.locator('[data-panel="left"]').getAttribute('data-mode'), 'compact');
  assert.equal(await page.locator('[data-panel="right"]').getAttribute('data-mode'), 'expanded');
  assert.equal(await page.locator('[data-panel="bottom"]').getAttribute('data-mode'), 'hidden');
  await menuAction(app, 'Show Assets');
  await page.locator('[data-panel="bottom"][data-mode="compact"]').waitFor();
  // All controls, including the cover export menu and zoom, must fit in Focus Mode.
  await menuAction(app, 'Focus Mode');
  await page.locator('.workspace[data-focus-mode]').waitFor();
  const editorWindow = await app.browserWindow(page);
  await editorWindow.evaluate(w => w.setSize(300, w.getSize()[1]));
  await page.waitForFunction(() => innerWidth === 300);
  await page.locator('.toolbar').screenshot({ path: join(work, 'toolbar-minimum.png') });
  const buttons = await page.locator('.toolbar button:visible').evaluateAll(nodes => nodes.map(node => {
    const { left, right } = node.getBoundingClientRect();
    return { left, right, label: node.getAttribute('aria-label') || node.textContent };
  }));
  assert.ok(buttons.every(({ left, right }) => left >= 0 && right <= 300), JSON.stringify(buttons));
  const zoomIn = buttons.find(button => button.label === 'Zoom book in');
  assert.ok(zoomIn.right <= buttons.find(button => button.label === 'Presentation').left, JSON.stringify(buttons));
  console.log('Compact panels, hover overlays, pinning and Focus Mode passed', work);
} finally { await closeApp(app); }
