import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { canvasArtworkBounds, closeApp, menuAction, testBook } from './ui-actions.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'canvas-zoom-'));
const folder = join(work, 'Zoom.imageflow');
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  const page = await testBook(app, folder, true);
  const canvas = page.locator('main.canvas');
  const stage = canvas.locator('.stage');
  await canvas.locator('.stage[data-ready]').waitFor();
  await canvas.locator('.canvas-live-frame[data-current][data-ready]').waitFor();
  const settled = () => page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))));
  const state = () => canvas.evaluate(node => ({ left: node.scrollLeft, top: node.scrollTop, width: node.clientWidth,
    stage: node.querySelector('.stage').getBoundingClientRect().width, overflow: getComputedStyle(node).overflowX }));
  const fit = async () => { await page.getByRole('button', { name: 'Return to Fit', exact: true }).click(); await settled(); };
  const deviceScale = await page.evaluate(() => window.devicePixelRatio);
  const manifests = await Promise.all(['project.json', 'photos.json'].map(name => readFile(join(folder, name), 'utf8')));
  await canvas.evaluate(node => {
    const stage = node.querySelector('.stage');
    const sheet = stage.querySelectorAll('.canvas-sheet-frame')[1];
    node.scrollTop = stage.offsetTop + (sheet.getBoundingClientRect().top - stage.getBoundingClientRect().top) - 60;
  });
  await settled();
  const original = await state();
  assert.equal(original.overflow, 'hidden');
  await page.getByRole('button', { name: 'Zoom book in', exact: true }).click();
  await page.waitForFunction(width => Math.abs(document.querySelector('.canvas .stage').getBoundingClientRect().width / width - 1.2) < .01, original.stage);
  await settled();
  assert.equal(await page.locator('.canvas-zoom-value').textContent(), '120%');
  await fit();
  await page.waitForFunction(top => Math.abs(document.querySelector('main.canvas').scrollTop - top) < 3, original.top);
  assert.equal((await state()).left, 0);

  // A native ctrl-wheel pinch keeps the point under the pointer fixed as the page changes size.
  const secondSheet = canvas.locator('.canvas-sheet-frame').nth(1);
  await secondSheet.waitFor();
  const paperOnScreen = () => secondSheet.boundingBox();
  const before = await paperOnScreen();
  const bounds = await canvas.boundingBox();
  const point = { x: bounds.x + bounds.width * .55, y: Math.max(bounds.y + 80, Math.min(bounds.y + bounds.height - 80, before.y + before.height * .3)) };
  const fraction = { x: (point.x - before.x) / before.width, y: (point.y - before.y) / before.height };
  // Gentle pinches must leave Fit too; a snap threshold must not swallow small deltas.
  await stage.dispatchEvent('wheel', { ctrlKey: true, deltaY: -.5, clientX: point.x, clientY: point.y, bubbles: true, cancelable: true });
  await page.waitForFunction(() => document.querySelector('.canvas-zoom-value').textContent !== 'Fit');
  await fit();
  const initialLiveSrc = await canvas.locator('iframe.canvas-live-frame[data-current]').getAttribute('src');
  // Send several wheel events in each frame to model a real trackpad pinch, including closely spaced events.
  const sendPinch = (delta, steps) => stage.evaluate(async (node, { delta, steps, point }) => {
    const samples = [];
    // The preview places the sheet under the pointer (or nearest it) where the laid out zoom will show it. The other
    // sheets move by the labels and gaps between, which keep their size, so only that sheet is measured.
    const distance = (frame) => {
      const box = frame.getBoundingClientRect();
      return Math.max(0, box.top - point.y, point.y - box.bottom) * 1e4 + Math.max(0, box.left - point.x, point.x - box.right);
    };
    const frames = [...node.querySelectorAll('.canvas-sheet-frame')];
    const index = frames.indexOf([...frames].sort((a, b) => distance(a) - distance(b))[0]);
    for (let i = 0; i < steps; i++) {
      for (let j = 0; j < 3; j++) node.dispatchEvent(new WheelEvent('wheel', { ctrlKey: true, deltaY: delta / steps / 3,
        clientX: point.x, clientY: point.y, bubbles: true, cancelable: true }));
      await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
      const canvas = node.closest('.canvas');
      const sheet = node.querySelectorAll('.canvas-sheet-frame')[index];
      const sheetBox = sheet.getBoundingClientRect();
      samples.push({ index, width: node.getBoundingClientRect().width,
        liveSrc: node.querySelector('iframe.canvas-live-frame[data-current]')?.getAttribute('src'),
        liveCount: node.querySelectorAll('iframe.canvas-live-frame').length,
        sheetX: sheetBox.left, sheetY: sheetBox.top, sheetWidth: sheetBox.width, sheetHeight: sheetBox.height, scrollTop: canvas.scrollTop });
    }
    return samples;
  }, { delta, steps, point });
  // The last frame of a pinch's preview is where its laid out zoom shows the sheet: nothing jumps when it settles.
  const landsWhereShown = async (samples, label) => {
    await page.waitForFunction(() => !document.querySelector('.canvas .stage').style.transform);
    await settled();
    const shown = samples.at(-1), laid = await canvas.locator('.canvas-sheet-frame').nth(shown.index).boundingBox();
    const off = [laid.x - shown.sheetX, laid.y - shown.sheetY, laid.width - shown.sheetWidth, laid.height - shown.sheetHeight];
    assert.ok(off.every(pixels => Math.abs(pixels) < 3), label + ' settles where its preview showed the sheet; off by ' + JSON.stringify(off.map(Math.round)));
  };
  const samples = await sendPinch(-Math.log(2) / .01, 22);
  assert.equal(samples[0].index, 1, 'the first pinch is on the second sheet, whose place under the pointer is checked');
  await landsWhereShown(samples, 'Pinching in');
  assert.ok(samples.every(sample => sample.liveSrc === initialLiveSrc && sample.liveCount === 1), 'Pinching keeps the single live sheet iframe without reloading');
  assert.ok(samples.every((sample, i) => i === 0 || sample.width >= samples[i - 1].width), 'Zoom progresses without reversing');
  const strayed = samples.map(sample => sample.sheetY + sample.sheetHeight * fraction.y - point.y);
  assert.ok(strayed.every(pixels => Math.abs(pixels) < 3), 'The same position stays under the pointer throughout the pinch; off by ' +
    JSON.stringify(strayed.map(pixels => Math.round(pixels * 10) / 10)) + ' px, ' + JSON.stringify({ point, before, canvas: bounds, scroll: samples.map(({ scrollTop }) => Math.round(scrollTop)) }));
  await page.waitForFunction(width => Math.abs(document.querySelector('.canvas .stage').getBoundingClientRect().width / width - 2) < .01, original.stage);
  // The pinch previews as a transform and is laid out once it pauses.
  await page.waitForFunction(() => document.querySelector('.canvas-zoom-value').textContent === '200%' &&
    !document.querySelector('.canvas .stage').style.transform);
  await settled();
  const after = await paperOnScreen();
  assert.ok(Math.abs(after.x + after.width * fraction.x - point.x) < 3, 'Pinch retains the horizontal pointer anchor');
  assert.ok(Math.abs(after.y + after.height * fraction.y - point.y) < 3, 'Pinch retains the vertical pointer anchor');

  // Space-drag pans the viewport without opening an editor or moving a photo.
  const beforePan = await state();
  await canvas.focus();
  await page.keyboard.down('Space');
  await page.mouse.move(point.x, point.y);
  await page.mouse.down();
  await page.mouse.move(point.x - 100, point.y - 60, { steps: 5 });
  await page.mouse.up();
  await page.keyboard.up('Space');
  const afterPan = await state();
  assert.ok(afterPan.left > beforePan.left + 50, 'Space-drag pans horizontally');
  assert.ok(afterPan.top > beforePan.top + 30, 'Space-drag pans vertically');
  assert.equal(await page.locator('.crop-editor, .edit-popover').count(), 0);
  // Pinching back through 100% keeps moving locally, even after navigating elsewhere while enlarged.
  await canvas.evaluate(node => { node.scrollTop += 600; });
  const crossing = await sendPinch(Math.log(2 / .99) / .01, 22);
  await landsWhereShown(crossing, 'Pinching out below Fit');
  assert.ok(crossing.at(-1).width < original.stage, 'The pinch continues below Fit');
  assert.ok(Math.abs(crossing.at(-1).scrollTop - original.top) > 80, 'Crossing Fit does not jump back to the original reading position');
  await fit();
  await page.waitForFunction(top => Math.abs(document.querySelector('main.canvas').scrollTop - top) < 3, original.top);
  assert.equal((await state()).left, 0);
  assert.equal((await state()).overflow, 'hidden');
  // Ordinary wheel input keeps the fitted view locked horizontally and scrolls vertically.
  const locked = await state();
  await canvas.hover();
  await page.mouse.wheel(150, 80);
  await page.waitForFunction(top => document.querySelector('main.canvas').scrollTop > top + 20, locked.top);
  assert.equal((await state()).left, 0);

  await menuAction(app, 'Zoom Out');
  await page.waitForFunction(() => document.querySelector('.canvas-zoom-value').textContent === '83%');
  assert.ok((await state()).stage < original.stage);
  await canvas.focus(); await page.keyboard.press('Escape');
  await page.waitForFunction(() => document.querySelector('.canvas-zoom-value').textContent === 'Fit');
  // Zoom to Fit (⌘9) has nothing to do while the canvas fits, and is available once it is zoomed.
  const zoomFit = () => app.evaluate(({ Menu }) => { const { enabled, accelerator } = Menu.getApplicationMenu().getMenuItemById('zoom-fit'); return { enabled, accelerator }; });
  for (let attempt = 0; (await zoomFit()).enabled; attempt++) { assert.ok(attempt < 100, 'Zoom to Fit is disabled while the canvas fits'); await new Promise((resolve) => setTimeout(resolve, 40)); }
  assert.equal((await zoomFit()).accelerator, 'CmdOrCtrl+9');
  await menuAction(app, 'Zoom In');
  await page.waitForFunction(() => document.querySelector('.canvas-zoom-value').textContent === '120%');
  await menuAction(app, 'Zoom to Fit');
  await page.waitForFunction(() => document.querySelector('.canvas-zoom-value').textContent === 'Fit');
  const stageTransform = () => page.evaluate(() => document.querySelector('.canvas .stage').style.transform);
  // Actual Size mid-pinch: the unsettled pinch is laid out first, no preview is left behind, and Actual Size lands on
  // the same zoom from any zoom (a sheet's width is linear in the zoom, not proportional to it).
  const actualSize = () => app.evaluate(({ Menu, BrowserWindow }) => {
    const item = Menu.getApplicationMenu().getMenuItemById('zoom-actual');
    item.click(item, BrowserWindow.getAllWindows().find((window) => window.webContents.getURL() === 'imageflow://editor/'));
  });
  await actualSize();
  await page.waitForFunction(() => document.querySelector('.canvas-zoom-value').textContent !== 'Fit');
  await settled();
  const actualLabel = await page.locator('.canvas-zoom-value').textContent();
  // From the main process, so the command arrives while the pinch shows its preview and before it settles (140 ms).
  const previewed = await app.evaluate(async ({ Menu, BrowserWindow }, point) => {
    const window = BrowserWindow.getAllWindows().find((window) => window.webContents.getURL() === 'imageflow://editor/');
    window.webContents.sendInputEvent({ type: 'mouseWheel', x: Math.round(point.x), y: Math.round(point.y), deltaX: 0, deltaY: 40, modifiers: ['control'] });
    await new Promise((resolve) => setTimeout(resolve, 60));
    const shown = await window.webContents.executeJavaScript("document.querySelector('.canvas .stage').style.transform");
    const item = Menu.getApplicationMenu().getMenuItemById('zoom-actual');
    item.click(item, window);
    return shown;
  }, point);
  assert.ok(previewed.includes('scale'), 'The pinch shows its preview before the command: ' + previewed);
  await new Promise((resolve) => setTimeout(resolve, 400));
  assert.equal(await stageTransform(), '', 'Actual Size mid-pinch leaves no pinch preview');
  assert.equal(await page.locator('.canvas-zoom-value').textContent(), actualLabel, 'Actual Size is the same zoom from any zoom');
  await fit();

  // A scroll right after a pinch keeps the pinch's pointer anchor through its layout.
  const anchoredBefore = await paperOnScreen();
  const anchoredFraction = { x: (point.x - anchoredBefore.x) / anchoredBefore.width, y: (point.y - anchoredBefore.y) / anchoredBefore.height };
  await stage.evaluate(async (node, point) => {
    for (let i = 0; i < 6; i++) {
      node.dispatchEvent(new WheelEvent('wheel', { ctrlKey: true, deltaY: -10, clientX: point.x, clientY: point.y, bubbles: true, cancelable: true }));
      await new Promise((resolve) => requestAnimationFrame(resolve));
    }
    node.dispatchEvent(new WheelEvent('wheel', { deltaY: 1, clientX: point.x, clientY: point.y, bubbles: true, cancelable: true }));
  }, point);
  await page.waitForFunction(() => document.querySelector('.canvas-zoom-value').textContent !== 'Fit' && !document.querySelector('.canvas .stage').style.transform);
  await settled();
  const anchoredAfter = await paperOnScreen();
  assert.ok(Math.abs(anchoredAfter.x + anchoredAfter.width * anchoredFraction.x - point.x) < 3 &&
    Math.abs(anchoredAfter.y + anchoredAfter.height * anchoredFraction.y - point.y) < 3, 'A scroll right after a pinch keeps its pointer anchor');
  await fit();

  // A pinch pushed past 300% responds as soon as it reverses, without first unwinding the excess.
  const reversal = await stage.evaluate(async (node, point) => {
    const send = async (deltaY, count) => {
      for (let i = 0; i < count; i++) {
        node.dispatchEvent(new WheelEvent('wheel', { ctrlKey: true, deltaY, clientX: point.x, clientY: point.y, bubbles: true, cancelable: true }));
        await new Promise((resolve) => requestAnimationFrame(resolve));
      }
      return node.getBoundingClientRect().width;
    };
    const limit = await send(-100, 12);
    const reversed = await send(20, 2);
    return { limit, reversed };
  }, point);
  assert.ok(reversal.reversed < reversal.limit * .9, 'Reversing a pinch at the zoom limit zooms out at once: ' + JSON.stringify(reversal));
  await page.waitForFunction(() => !document.querySelector('.canvas .stage').style.transform);
  await fit();

  // Grid layouts retain their fitted width and scale relative to that width too.
  await menuAction(app, 'Grid');
  await page.waitForSelector('.canvas-grid');
  await settled();
  const grid = await state();
  await page.getByRole('button', { name: 'Zoom book in', exact: true }).click();
  await page.waitForFunction(width => Math.abs(document.querySelector('.canvas .stage').getBoundingClientRect().width / width - 1.2) < .01, grid.stage);
  await page.screenshot({ path: join(root, '.build/canvas-zoom-preview.png') });
  // Escape works immediately after using a zoom button, without refocusing the paper.
  await page.keyboard.press('Escape');
  await page.waitForFunction(() => document.querySelector('.canvas-zoom-value').textContent === 'Fit');
  assert.deepEqual(await Promise.all(['project.json', 'photos.json'].map(name => readFile(join(folder, name), 'utf8'))), manifests);
  assert.equal(await page.evaluate(() => window.devicePixelRatio), deviceScale, 'Canvas zoom does not zoom the application chrome');
  console.log('Canvas fit, relative zoom, pointer pinch, Space-drag, exact Fit restoration and menu commands passed.');
} finally { await closeApp(app); await rm(work, { recursive: true, force: true }); }
