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
  // View → Sidebar, Inspector and Assets each choose a mode.
  const setMode = async (name, mode) => {
    const side = { Sidebar: 'left', Inspector: 'right', Assets: 'bottom' }[name];
    const id = await app.browserWindow(page).then(window => window.evaluate(window => window.id));
    await app.evaluate(({ Menu, BrowserWindow }, { item, id }) => {
      const choice = Menu.getApplicationMenu().getMenuItemById(item);
      if (!choice?.enabled) throw new Error('Missing workspace option ' + item);
      choice.click(choice, BrowserWindow.fromId(id));
    }, { item: 'panel-' + side + '-' + mode.toLowerCase(), id });
  };
  // Dragging the Sidebar's divider past its smallest size snaps it to the compact rail, with one preference write at
  // the end that keeps its expanded width.
  const start = await divider.boundingBox();
  await page.mouse.move(start.x + start.width / 2, start.y + start.height / 2);
  await page.mouse.down();
  for (let i = 1; i <= 15; i++) await page.mouse.move(start.x + start.width / 2 - i * 10, start.y + start.height / 2);
  await page.locator('[data-panel="left"][data-mode="compact"]').waitFor();
  assert.equal(await page.evaluate(() => window.panelWrites.length), 3, 'no persistence while dragging through modes');
  await page.mouse.up();
  await page.waitForFunction(() => window.panelWrites.length === 4);
  assert.deepEqual(await page.evaluate(() => [window.panelWrites[3].left, window.panelWrites[3].leftCompact]), [232, true]);
  // The press that ended a drag is not a click that reveals the panel.
  await page.waitForTimeout(400);
  assert.equal(await page.locator('[data-panel="left"][data-preview]').count(), 0);
  assert.equal(await page.evaluate(() => getSelection().toString()), '', 'a drag selects no text');
  await page.mouse.move(5, 300);
  const modes = [['left', 'Sidebar'], ['right', 'Inspector'], ['bottom', 'Assets']];
  await setMode('Assets', 'Compact');
  await page.locator('[data-panel="bottom"][data-mode="compact"]').waitFor();
  // The compact Inspector is a rail of the layout previews, without their names.
  await setMode('Inspector', 'Compact');
  await page.locator('[data-panel="right"][data-mode="compact"] .inspector-compact .layout-picker.artwork-grid').waitFor();
  assert.equal(await page.locator('[data-panel="right"] .inspector-compact .layout-option-name').first().isVisible(), false);
  await page.waitForFunction(() => window.panelWrites.length === 6);
  await setMode('Inspector', 'Hidden');
  await page.locator('[data-panel="right"][data-mode="hidden"]').waitFor({ state: 'attached' });
  await page.waitForFunction(() => window.panelWrites.length === 7);
  await page.locator('.book-frame-book[data-current][data-ready]').waitFor();
  await page.waitForTimeout(600);
  await capture('compact');
  const canvasSize = () => page.locator('.canvas').evaluate(node => [node.offsetLeft, node.offsetTop, node.clientWidth, node.clientHeight,
    node.scrollLeft, node.scrollTop, document.querySelector('.canvas-zoom-value').textContent]);
  const before = await canvasSize();
  for (const [side, name] of modes) {
    const overlay = page.locator('[data-panel="' + side + '"][data-preview]');
    await page.getByRole('button', { name: 'Reveal ' + name }).click();
    await overlay.waitFor({ timeout: 3000 });
    await page.waitForTimeout(350);
    assert.deepEqual(await canvasSize(), before, name + ' preview keeps the canvas fixed');
    await page.screenshot({ path: join(work, side + '.png') });
    await page.mouse.move(5, 5);
    await overlay.waitFor({ state: 'detached', timeout: 3000 });
  }
  assert.equal(await page.evaluate(() => window.panelWrites.length), 7, 'previews do not change preferences');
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
  assert.equal(await page.locator('[data-mode="compact"]').count(), 2);
  assert.equal(await page.evaluate(() => window.panelWrites.length), 7, 'focus restores the workspace without a preference write');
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
  // Dragging a compact rail's edge out expands it; dragging an expanded edge all the way in hides it, and dragging out of
  // the hidden edge shows the rail again.
  const dragBy = async (target, dx, dy) => {
    const box = await target.boundingBox();
    const x = box.x + box.width / 2, y = box.y + box.height / 2;
    await page.mouse.move(x, y); await page.mouse.down();
    for (let i = 1; i <= 12; i++) await page.mouse.move(x + dx * i / 12, y + dy * i / 12);
    await page.mouse.up();
  };
  await dragBy(page.locator('[data-panel="bottom"] > .panel-edge'), 0, -180);
  await page.locator('[data-panel="bottom"][data-mode="expanded"]').waitFor();
  await dragBy(page.getByRole('separator', { name: 'Resize Inspector' }), 320, 0);
  await page.locator('[data-panel="right"][data-mode="hidden"]').waitFor({ state: 'attached' });
  // Resting on a hidden bar previews the panel, and dragging the preview's edge keeps it at that size.
  await page.getByRole('button', { name: 'Reveal Inspector' }).hover();
  await page.locator('.inspector-host[data-preview]').waitFor({ timeout: 3000 });
  await dragBy(page.locator('.inspector-host > .panel-peek-edge'), -30, 0);
  await page.locator('[data-panel="right"][data-mode="expanded"]:not([data-preview])').waitFor();
  // Pressing a hidden bar straight away drags it: dragged past its compact rail, the Inspector expands.
  await dragBy(page.getByRole('separator', { name: 'Resize Inspector' }), 400, 0);
  await page.locator('[data-panel="right"][data-mode="hidden"]').waitFor({ state: 'attached' });
  await dragBy(page.getByRole('button', { name: 'Reveal Inspector' }), -200, 0);
  await page.locator('[data-panel="right"][data-mode="expanded"]').waitFor();
  // Resting on a compact edge, as before a drag, opens no preview; the drag then expands the panel, selecting no text.
  const leftEdge = await page.getByRole('button', { name: 'Reveal Sidebar' }).boundingBox();
  const grab = { x: leftEdge.x + leftEdge.width / 2, y: leftEdge.y + 300 };
  await page.mouse.move(grab.x, grab.y);
  await page.waitForTimeout(800);
  assert.equal(await page.locator('[data-preview]').count(), 0, 'resting on a compact edge opens no preview');
  await page.mouse.down();
  for (let i = 1; i <= 12; i++) await page.mouse.move(grab.x + i * 16, grab.y + i * 2);
  await page.waitForTimeout(700);
  assert.equal(await page.locator('[data-preview]').count(), 0, 'no preview opens during a drag');
  await page.mouse.up();
  await page.locator('[data-panel="left"][data-mode="expanded"]').waitFor();
  assert.equal(await page.evaluate(() => getSelection().toString()), '', 'dragging selects no text');
  await dragBy(page.getByRole('separator', { name: 'Resize Sidebar' }), -160, 0);
  await page.locator('[data-panel="left"][data-mode="compact"]').waitFor();
  // Clicking a preview's edge keeps the panel open.
  await page.getByRole('button', { name: 'Reveal Sidebar' }).click();
  await page.locator('.project-panel[data-preview]').waitFor();
  // The kept panel stays where it floated while its column opens: its width never dips in between.
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await page.evaluate(() => {
    window.panelWidths = [];
    const sample = () => { window.panelWidths.push(document.querySelector('.project-panel').getBoundingClientRect().width);
      if (window.panelWidths.length < 40) requestAnimationFrame(sample); };
    requestAnimationFrame(sample);
  });
  await page.locator('.project-panel > .panel-peek-edge').click();
  await page.locator('[data-panel="left"][data-mode="expanded"]:not([data-preview])').waitFor();
  await page.waitForFunction(() => window.panelWidths.length >= 40);
  const widths = await page.evaluate(() => window.panelWidths);
  assert.ok(Math.min(...widths) >= widths[0] - 1, 'no dip while keeping a preview: ' + widths.join(','));
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await dragBy(page.getByRole('separator', { name: 'Resize Sidebar' }), -160, 0);
  await page.locator('[data-panel="left"][data-mode="compact"]').waitFor();
  await page.mouse.move(300, 300);
  assert.equal(await page.locator('[data-preview]').count(), 0, 'a drag never opens a preview');
  // A panel's toolbar button shows whether it is shown, and its arrow chooses the mode.
  const sidebarButton = page.getByRole('button', { name: 'Toggle Sidebar', exact: true });
  assert.equal(await sidebarButton.getAttribute('aria-pressed'), 'true');
  await popupAction(app, page, page.locator('[data-panel-toggle="left"] .action-menu-trigger'), 'Hidden');
  await page.locator('[data-panel="left"][data-mode="hidden"]').waitFor({ state: 'attached' });
  assert.equal(await sidebarButton.getAttribute('aria-pressed'), 'false');
  await sidebarButton.click();
  await page.locator('[data-panel="left"][data-mode="compact"]').waitFor();
  // Switching the Inspector between expanded and compact keeps the same layout artwork mounted, so resizing across the
  // threshold never blanks the previews or jumps the section below them.
  const layoutPictures = () => page.evaluate(() => [...document.querySelectorAll('[data-panel="right"] .layout-picker .artwork-preview-image')]
    .map((image) => image.src));
  const layoutArtworkReady = (previous = []) => page.waitForFunction((previous) => {
    const picker = document.querySelector('[data-panel="right"] .layout-picker');
    if (!picker?.hasAttribute('data-revision') || picker.getAttribute('aria-busy') === 'true') return false;
    const images = [...picker.querySelectorAll('.artwork-preview-image')];
    return images.length > 0 && images.every((image) => image.complete && image.naturalWidth > 0) &&
      (previous.length === 0 || images.some((image) => !previous.includes(image.src)));
  }, previous);
  await setMode('Inspector', 'Expanded');
  await page.locator('[data-panel="right"][data-mode="expanded"] .layout-picker.artwork-grid').waitFor();
  await layoutArtworkReady();
  assert.equal(await page.locator('[data-panel="right"] iframe.book-frame-layouts').count(), 0,
    'Layout previews are host artwork, not iframes');
  assert.equal(await page.locator('[data-panel="left"] iframe.book-frame-thumbs').count(), 0,
    'Sidebar thumbnails are host artwork, not iframes');
  await page.evaluate(() => {
    window.__expandedLayoutPicker = document.querySelector('[data-panel="right"] .layout-picker');
    window.__expandedLayoutPictures = [...document.querySelectorAll('[data-panel="right"] .layout-picker .artwork-preview-image')].map((image) => image.src);
    window.__layoutPickerWaiting = false;
    window.__layoutPickerObserver = new MutationObserver(() => {
      const picker = document.querySelector('[data-panel="right"] .layout-picker');
      if (picker && !picker.classList.contains('artwork-grid')) window.__layoutPickerWaiting = true;
    });
    window.__layoutPickerObserver.observe(document.querySelector('[data-panel="right"]'), { subtree: true, attributes: true, attributeFilter: ['class'] });
  });
  await setMode('Inspector', 'Compact');
  await page.locator('[data-panel="right"][data-mode="compact"] .inspector-compact .layout-picker.artwork-grid').waitFor();
  assert.equal(await page.evaluate(() => document.querySelector('[data-panel="right"] .layout-picker') === window.__expandedLayoutPicker),
    true, 'collapsing the Inspector reuses its mounted layout artwork without reloading');
  assert.deepEqual(await layoutPictures(), await page.evaluate(() => window.__expandedLayoutPictures),
    'collapsing the Inspector keeps the same layout artwork');
  await setMode('Inspector', 'Expanded');
  await page.locator('[data-panel="right"][data-mode="expanded"] .layout-picker.artwork-grid').waitFor();
  assert.equal(await page.evaluate(() => document.querySelector('[data-panel="right"] .layout-picker') === window.__expandedLayoutPicker),
    true, 'expanding the Inspector reuses its mounted layout artwork without reloading');
  assert.deepEqual(await layoutPictures(), await page.evaluate(() => window.__expandedLayoutPictures),
    'expanding the Inspector keeps the same layout artwork');
  await setMode('Inspector', 'Compact');
  await page.locator('[data-panel="right"][data-mode="compact"] .inspector-compact .layout-picker.artwork-grid').waitFor();
  assert.equal(await page.evaluate(() => { window.__layoutPickerObserver.disconnect(); return window.__layoutPickerWaiting; }),
    false, 'layout picker never fell back to waiting while switching between expanded and compact');
  // Changing the selected spread while in Compact captures that spread's artwork so reopening Expanded never shows the
  // previous spread's previews or clickable buttons.
  const previousLayoutPictures = await layoutPictures();
  const otherSpread = page.locator('.spread-thumbs .spread-thumb:not([aria-current="page"])').first();
  const otherSpreadId = await otherSpread.getAttribute('data-spread');
  await otherSpread.click();
  await page.waitForFunction((id) => {
    const picker = document.querySelector('[data-panel="right"] .layout-picker');
    return picker?.getAttribute('data-spread') === id && picker.getAttribute('aria-busy') !== 'true';
  }, otherSpreadId);
  await setMode('Inspector', 'Expanded');
  await page.locator('[data-panel="right"][data-mode="expanded"] .layout-picker.artwork-grid').waitFor();
  await layoutArtworkReady(previousLayoutPictures);
  assert.notDeepEqual(await layoutPictures(), previousLayoutPictures,
    'reopening Expanded after selecting another spread shows fresh previews instead of stale ones');
  // The compact Sidebar skips page numbers and reuses the mounted artwork list without reloading.
  assert.equal(await page.locator('[data-panel="left"][data-mode="compact"] .spread-thumb-label').first().isVisible(), false,
    'compact Sidebar hides page numbers and spread names');
  const thumbPictures = () => page.evaluate(() => Object.fromEntries([...document.querySelectorAll('[data-panel="left"] .spread-thumb .artwork-preview-image')]
    .map((image) => [image.closest('[data-spread]').dataset.spread, image.src])));
  const thumbArtworkReady = () => page.waitForFunction(() => {
    const list = document.querySelector('[data-panel="left"] .spread-thumbs.artwork-list');
    const images = [...(list?.querySelectorAll('.spread-thumb .artwork-preview-image') ?? [])];
    return !!list && images.length > 0 && images.every((image) => image.naturalWidth > 0);
  });
  await thumbArtworkReady();
  await page.evaluate(() => {
    window.__compactThumbsList = document.querySelector('[data-panel="left"] .spread-thumbs.artwork-list');
    window.__compactThumbPictures = Object.fromEntries([...document.querySelectorAll('[data-panel="left"] .spread-thumb .artwork-preview-image')]
      .map((image) => [image.closest('[data-spread]').dataset.spread, image.src]));
  });
  await setMode('Sidebar', 'Expanded');
  await page.locator('[data-panel="left"][data-mode="expanded"] .spread-thumbs.artwork-list').waitFor();
  assert.equal(await page.evaluate(() => document.querySelector('[data-panel="left"] .spread-thumbs.artwork-list') === window.__compactThumbsList),
    true, 'expanding the Sidebar reuses its mounted thumbnail list without reloading');
  const expandedPictures = await thumbPictures();
  assert.ok(Object.entries(await page.evaluate(() => window.__compactThumbPictures)).every(([id, src]) => expandedPictures[id] === src),
    'expanding the Sidebar keeps the same thumbnail artwork');
  await setMode('Sidebar', 'Compact');
  await page.locator('[data-panel="left"][data-mode="compact"]').waitFor();
  assert.equal(await page.evaluate(() => document.querySelector('[data-panel="left"] .spread-thumbs.artwork-list') === window.__compactThumbsList),
    true, 'collapsing the Sidebar reuses its mounted thumbnail list without reloading');
  const compactPictures = await thumbPictures();
  assert.ok(Object.entries(compactPictures).every(([id, src]) => expandedPictures[id] === src),
    'collapsing the Sidebar keeps the same thumbnail artwork');
  await setMode('Sidebar', 'Expanded');
  await page.locator('[data-panel="left"][data-mode="expanded"] .spread-thumbs.artwork-list').waitFor();
  const expandedAgain = await thumbPictures();
  assert.ok(Object.entries(compactPictures).every(([id, src]) => expandedAgain[id] === src),
    'expanding the Sidebar again keeps the same thumbnail artwork');
  await setMode('Sidebar', 'Compact');
  await page.locator('[data-panel="left"][data-mode="compact"]').waitFor();
  // Resizing a panel pinned in Focus Mode keeps its saved mode.
  await setMode('Inspector', 'Hidden');
  await page.locator('[data-panel="right"][data-mode="hidden"]').waitFor({ state: 'attached' });
  await menuAction(app, 'Focus Mode');
  await page.locator('.workspace[data-focus-mode]').waitFor();
  await page.getByRole('button', { name: 'Reveal Inspector' }).hover();
  await page.getByRole('button', { name: 'Pin Inspector' }).click({ timeout: 3000 });
  const saved = () => page.evaluate(() => JSON.parse(localStorage.getItem('imageflow.workspace.v1')));
  const width = (await saved()).right;
  await dragBy(page.getByRole('separator', { name: 'Resize Inspector' }), -30, 0);
  await page.waitForFunction(width => JSON.parse(localStorage.getItem('imageflow.workspace.v1')).right !== width, width);
  assert.equal((await saved()).rightHidden, true, 'a Focus Mode resize keeps the Inspector hidden');
  await menuAction(app, 'Focus Mode');
  await page.locator('.workspace[data-focus-mode]').waitFor({ state: 'detached' });
  await page.locator('[data-panel="right"][data-mode="hidden"]').waitFor({ state: 'attached' });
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
