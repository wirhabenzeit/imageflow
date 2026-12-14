import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, menuAction, testBook } from './ui-actions.mjs';

// Verifies the host CSS Grid + hybrid main canvas:
// 1. Constant label/sheet gaps through continuous resize (no BookFrame scaling or delayed refit snap).
// 2. Single active live iframe (`canvas-live-frame`) layered cleanly over captured WebP sheet bitmaps.
// 3. Instant 1-column <-> multi-column grid transitions and zoom up to 200% with crisp live sheet fill.
// 4. Switching spreads moves the live iframe while keeping previous sheet artwork painted.
// 5. Reordering spreads updates host CSS Grid sheets immediately.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'canvas-artwork-'));
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  const page = await testBook(app, join(work, 'Canvas.imageflow'), true);
  page.setDefaultTimeout(25000);
  const owner = await app.browserWindow(page);
  await owner.evaluate((win) => win.setContentSize(1400, 900));

  const stage = page.locator('main.canvas .stage.canvas-grid-stage');
  await stage.locator('[data-ready]').first().waitFor();
  await page.waitForFunction(() => !!document.querySelector('main.canvas .stage[data-ready]'));
  await page.waitForFunction(() => document.querySelector('main.canvas .canvas-sheet img.artwork-preview-image')?.naturalWidth > 0);
  await page.locator('main.canvas iframe.canvas-live-frame[data-current][data-ready]').waitFor();

  // Only one live single-spread iframe is mounted on the canvas (never a whole-book iframe).
  assert.equal(await page.locator('main.canvas iframe.book-frame-book').count(), 0);
  assert.equal(await page.locator('main.canvas iframe.canvas-live-frame[data-current]').count(), 1);

  // Measure constant label-to-sheet gap and locked selection outline across a continuous sidebar drag.
  const sample = () => stage.evaluate((node) => {
    const sheets = [...node.querySelectorAll('.canvas-sheet')];
    const frames = sheets.map((s) => s.querySelector('.canvas-sheet-frame').getBoundingClientRect());
    const labels = sheets.map((s) => s.querySelector('.sheet-label').getBoundingClientRect());
    const live = node.querySelector('iframe.canvas-live-frame[data-current]');
    const liveBox = live?.getBoundingClientRect();
    const liveHost = live?.closest('.canvas-sheet-frame')?.getBoundingClientRect();
    return {
      width: frames[0].width,
      labelGaps: frames.map((f, i) => f.top - labels[i].bottom),
      sheetGaps: sheets.slice(1).map((_, i) => labels[i + 1].top - frames[i].bottom),
      liveDrift: liveBox && liveHost ? Math.max(
        Math.abs(liveBox.left - liveHost.left), Math.abs(liveBox.top - liveHost.top),
        Math.abs(liveBox.width - liveHost.width), Math.abs(liveBox.height - liveHost.height),
      ) : -1,
    };
  });
  const divider = page.getByRole('separator', { name: 'Resize Sidebar' });
  const initial = await sample();
  const samples = [initial];
  for (const direction of [1, -1]) {
    const box = await divider.boundingBox();
    const x = box.x + box.width / 2, y = box.y + box.height / 2;
    await page.mouse.move(x, y);
    await page.mouse.down();
    for (let i = 1; i <= 10; i++) {
      await page.mouse.move(x + direction * i * 14, y);
      samples.push(await sample());
    }
    await page.mouse.up();
    await page.waitForTimeout(450);
    const settled = await sample();
    assert.ok(Math.abs(settled.width - samples.at(-1).width) < 0.5, 'Main canvas width snapped after resize settled');
    assert.ok(settled.labelGaps.every((g, i) => Math.abs(g - samples.at(-1).labelGaps[i]) < 0.2), 'Label gaps snapped after resize');
  }
  const allLabelGaps = samples.flatMap((s) => s.labelGaps);
  const allSheetGaps = samples.flatMap((s) => s.sheetGaps);
  assert.ok(Math.max(...allLabelGaps) - Math.min(...allLabelGaps) < 0.25, 'Label-to-sheet gaps drifted during resize');
  assert.ok(Math.max(...allSheetGaps) - Math.min(...allSheetGaps) < 0.25, 'Inter-sheet gaps drifted during resize');
  assert.ok(samples.every((s) => s.liveDrift >= 0 && s.liveDrift < 0.5), 'Live sheet frame drifted from host sheet frame');

  // Switch spreads: live iframe moves to the newly selected spread while previous keeps its bitmap painted.
  const secondThumb = page.locator('.artwork-list .spread-thumb').nth(1);
  const secondId = await secondThumb.getAttribute('data-spread');
  const firstId = await page.locator('.artwork-list .spread-thumb').first().getAttribute('data-spread');
  await secondThumb.click();
  await page.locator(`main.canvas iframe.canvas-live-frame[data-spread="${secondId}"][data-current][data-ready]`).waitFor();
  assert.equal(await page.locator('main.canvas iframe.canvas-live-frame[data-current]').count(), 1);
  assert.ok(await page.locator(`main.canvas .canvas-sheet[data-canvas-spread="${firstId}"] img.artwork-preview-image`).evaluate((img) => img.naturalWidth > 0),
    'Previous spread retains its captured WebP artwork after live iframe moves');

  // Multi-column grid mode & back to single column.
  await menuAction(app, 'Grid');
  await page.waitForFunction(() => Number(document.querySelector('main.canvas .stage')?.dataset.columns) >= 2);
  const twoColBoxes = await stage.locator('.canvas-sheet:not(.canvas-sheet-cover)').evaluateAll((nodes) =>
    nodes.slice(0, 2).map((n) => n.getBoundingClientRect()));
  assert.ok(Math.abs(twoColBoxes[0].top - twoColBoxes[1].top) < 1 && twoColBoxes[1].left > twoColBoxes[0].right,
    'Grid lays out spreads side by side');
  await menuAction(app, 'Vertical');
  await page.waitForFunction(() => !document.querySelector('main.canvas .stage')?.dataset.columns);

  // Zoom in: stage grows and live sheet iframe fills 100% of its zoomed sheet frame cleanly.
  const beforeZoom = await stage.evaluate((n) => n.getBoundingClientRect().width);
  await page.getByRole('button', { name: 'Zoom book in', exact: true }).click();
  await page.getByRole('button', { name: 'Zoom book in', exact: true }).click();
  await page.waitForFunction((w) => document.querySelector('main.canvas .stage').getBoundingClientRect().width > w * 1.35, beforeZoom);
  const zoomed = await sample();
  assert.ok(zoomed.liveDrift >= 0 && zoomed.liveDrift < 0.5, 'Live sheet frame stays locked at zoomed scale');
  await page.getByRole('button', { name: 'Return to Fit', exact: true }).click();

  // Spread reorder updates host CSS Grid sheet order immediately.
  const order = () => stage.locator('.canvas-sheet:not(.canvas-sheet-cover)').evaluateAll((nodes) => nodes.map((n) => n.dataset.canvasSpread));
  const beforeOrder = await order();
  await page.locator('.artwork-list .spread-thumb').nth(1).dragTo(page.locator('.artwork-list .spread-thumb').nth(3));
  await page.waitForFunction((id) => document.querySelectorAll('main.canvas .canvas-sheet:not(.canvas-sheet-cover)')[1]?.dataset.canvasSpread !== id, beforeOrder[1]);
  assert.notDeepEqual(await order(), beforeOrder);

  console.log('Main canvas CSS Grid + hybrid live sheet passed resize, switching, grid mode, zoom and reorder.');
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
