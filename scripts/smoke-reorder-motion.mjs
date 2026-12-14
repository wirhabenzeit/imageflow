import assert from 'node:assert/strict';
import { mkdtemp } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, menuAction, testBook } from './ui-actions.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'reorder-motion-'));
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')], env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  const page = await testBook(app, join(work, 'Reorder.imageflow'), true);
  const ready = () => page.waitForFunction(() => {
    const stage = document.querySelector('main.canvas .stage[data-ready]');
    const live = document.querySelector('main.canvas .canvas-live-frame[data-current][data-ready]:not(.canvas-live-frame-pending)');
    return !!stage && !!live && document.querySelectorAll('.spread-thumbs.artwork-list .spread-thumb').length > 0;
  });
  await ready();
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  // Record every painted host frame, including the interval while a candidate loads.
  await page.evaluate(() => {
    window.reorderSamples = [];
    const sample = () => {
      const stage = document.querySelector('main.canvas .stage');
      window.reorderSamples.push({ revision: stage?.dataset.renderedRevision,
        labels: [...document.querySelectorAll('.sheet-label')].map(node => ({ id: node.dataset.canvasSpread, text: node.textContent, top: node.getBoundingClientRect().top })),
        tiles: [...document.querySelectorAll('.artwork-list [data-list-id]')].map(node =>
          ({ id: node.dataset.listId, revision: node.dataset.artworkRevision, picture: node.querySelector('.artwork-preview-image')?.getAttribute('src') })),
        motions: document.getAnimations().filter(a => a.effect?.target?.matches('.canvas-sheet[data-canvas-spread], .spread-thumb'))
          .map(a => ({ target: a.effect.target.getAttribute('data-canvas-spread') ?? a.effect.target.dataset.spread ?? a.effect.target.className, start: a.startTime })) });
      requestAnimationFrame(sample);
    };
    requestAnimationFrame(sample);
  });
  const labels = () => page.locator('.sheet-label').evaluateAll(nodes => nodes.map(node => node.dataset.canvasSpread));
  const initial = await labels();
  await page.locator('.spread-thumb').nth(1).click();
  async function move(action) {
    const before = await page.locator('main.canvas .stage').getAttribute('data-revision');
    await menuAction(app, action);
    await page.waitForFunction(before => document.querySelector('main.canvas .stage')?.getAttribute('data-revision') !== before, before);
    await ready();
    await page.waitForFunction(() => !document.getAnimations().some(a => a.effect?.target?.matches('.canvas-sheet[data-canvas-spread], .spread-thumb')));
    const host = await labels();
    const order = await page.locator('.artwork-list [data-list-id]').evaluateAll(nodes => nodes.map(node => node.dataset.listId));
    assert.deepEqual(order, host, 'the Sidebar lists the spreads in the order the canvas labels them');
    return host;
  }
  const moved = await move('Move Spread Down');
  assert.notDeepEqual(moved, initial);
  assert.deepEqual(await move('Undo Book Edit'), initial);
  assert.deepEqual(await move('Redo Book Edit'), moved);
  await menuAction(app, 'Move Spread Down');
  await menuAction(app, 'Move Spread Down');
  await ready();
  await move('Undo Book Edit');
  const samples = await page.evaluate(() => window.reorderSamples);
  assert.ok(samples.some(sample => sample.motions.length >= 2), 'canvas sheets and sidebar tiles animate');
  for (let i = 1; i < samples.length; i++) {
    const texts = (sample) => Object.fromEntries(sample.labels.map(({ id, text }) => [id, text]));
    if (!samples[i].revision || samples[i].revision !== samples[i - 1].revision) continue;
    assert.deepEqual(texts(samples[i]), texts(samples[i - 1]), 'labels stay with displayed artwork while revision is unchanged');
    const pictures = (sample) => Object.fromEntries(sample.tiles.filter(({ picture }) => picture).map(({ id, revision, picture }) => [id, { revision, picture }]));
    const before = pictures(samples[i - 1]), after = pictures(samples[i]);
    for (const [id, entry] of Object.entries(after)) {
      if (before[id] && before[id].revision === entry.revision) {
        assert.equal(entry.picture, before[id].picture, 'thumbnail artwork stays with its spread while its artwork revision is unchanged');
      }
    }
  }
  await menuAction(app, 'Grid');
  await page.waitForFunction(() => document.querySelector('main.canvas-grid'));
  await move('Move Spread Down');
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.evaluate(() => { window.reorderSamples = []; });
  await move('Undo Book Edit');
  assert.ok((await page.evaluate(() => window.reorderSamples)).every(sample => !sample.motions.length), 'Reduce Motion suppresses sliding');
  const beforeDrag = await page.locator('main.canvas .stage').getAttribute('data-revision');
  await page.locator('.spread-thumb').nth(1).dragTo(page.locator('.spread-thumb').nth(3));
  await page.waitForFunction(before => document.querySelector('main.canvas .stage')?.getAttribute('data-revision') !== before, beforeDrag);
  await ready();
  await move('Undo Book Edit');
  // A structural edit updates both the sidebar and host CSS Grid sheets immediately.
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await page.locator('.spread-thumb').nth(1).click();
  await ready();
  const shownBefore = await page.locator('main.canvas .stage').getAttribute('data-revision');
  const thumbsBefore = await page.locator('.spread-thumb').count();
  await page.getByRole('button', { name: 'Add', exact: true }).click();
  await page.waitForFunction(before => document.querySelectorAll('.spread-thumb').length === before + 1 && document.querySelectorAll('main.canvas .canvas-sheet:not(.canvas-sheet-cover)').length === before + 1, thumbsBefore);
  await page.waitForFunction(before => document.querySelector('main.canvas .stage')?.dataset.revision !== before, shownBefore);
  await ready();
  assert.equal(await page.locator('.spread-thumb').count(), thumbsBefore + 1);
  assert.equal(await page.locator('main.canvas .canvas-sheet:not(.canvas-sheet-cover)').count(), thumbsBefore + 1);
  await move('Undo Book Edit');
  assert.equal(await page.locator('.spread-thumb').count(), thumbsBefore);
  // Deleting a spread removes it immediately and keeps every remaining sheet strictly inside the stage bounds.
  await page.locator('.spread-thumb').nth(1).click();
  await ready();
  const beforeDelete = await page.locator('main.canvas .stage').getAttribute('data-revision');
  await menuAction(app, 'Delete Spread');
  await page.waitForFunction(before => document.querySelector('main.canvas .stage')?.getAttribute('data-revision') !== before, beforeDelete);
  await ready();
  const boundsCheck = await page.evaluate(() => {
    const stageBox = document.querySelector('main.canvas .stage').getBoundingClientRect();
    return [...document.querySelectorAll('main.canvas .canvas-sheet-frame')].map((node) => ({
      spread: node.closest('.canvas-sheet').dataset.canvasSpread,
      overflow: node.getBoundingClientRect().bottom - stageBox.bottom,
    }));
  });
  for (const sheet of boundsCheck) assert.ok(sheet.overflow <= 1, 'sheet lies within the stage: ' + JSON.stringify(sheet));
  await move('Undo Book Edit');
  console.log('Canvas reorder, synchronized replacement, Undo/Redo, rapid moves, Reduce Motion and immediate structural edits passed.');
} finally { await closeApp(app); }
