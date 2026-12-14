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
    const book = document.querySelector('.book-frame-book[data-current][data-ready]:not(.book-frame-pending)');
    return !!book && document.querySelectorAll('.spread-thumbs.artwork-list .spread-thumb').length > 0;
  });
  await ready();
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  // Record every painted host frame, including the interval while a candidate loads.
  await page.evaluate(() => {
    window.reorderSamples = [];
    const sample = () => {
      const frame = document.querySelector('.book-frame-book[data-current][data-ready]:not(.book-frame-pending)');
      window.reorderSamples.push({ revision: frame?.dataset.revision,
        labels: [...document.querySelectorAll('.sheet-label')].map(node => ({ id: node.dataset.canvasSpread, text: node.textContent, top: node.style.top })),
        tiles: [...document.querySelectorAll('.artwork-list [data-list-id]')].map(node =>
          ({ id: node.dataset.listId, picture: node.querySelector('.artwork-preview-image')?.getAttribute('src') })),
        motions: document.getAnimations().filter(a => a.effect?.target?.matches('[data-canvas-spread], .spread-thumb'))
          .map(a => ({ target: a.effect.target.getAttribute('data-canvas-spread') ?? a.effect.target.dataset.spread ?? a.effect.target.className, start: a.startTime })) });
      requestAnimationFrame(sample);
    };
    requestAnimationFrame(sample);
  });
  const labels = () => page.locator('.sheet-label').evaluateAll(nodes => nodes.map(node => node.dataset.canvasSpread));
  const initial = await labels();
  await page.locator('.spread-thumb').nth(1).click();
  async function move(action) {
    const before = await page.locator('.book-frame-book[data-current]').getAttribute('data-revision');
    await menuAction(app, action);
    await page.waitForFunction(before => document.querySelector('.book-frame-book[data-current]')?.getAttribute('data-revision') !== before, before);
    await ready();
    await page.waitForFunction(() => !document.getAnimations().some(a => a.effect?.target?.matches('[data-canvas-spread], .spread-thumb')));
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
  assert.ok(samples.some(sample => sample.motions.length >= 2), 'canvas labels and sidebar tiles animate');
  for (let i = 1; i < samples.length; i++) {
    // A move rearranges the frame on show at once (provisional order), so labels may change places; each keeps the
    // text of the artwork it labels until the edited book renders.
    const texts = (sample) => Object.fromEntries(sample.labels.map(({ id, text }) => [id, text]));
    if (!samples[i].revision || samples[i].revision !== samples[i - 1].revision) continue;
    assert.deepEqual(texts(samples[i]), texts(samples[i - 1]), 'labels stay with displayed artwork while rendering');
    const pictures = (sample) => Object.fromEntries(sample.tiles.filter(({ picture }) => picture).map(({ id, picture }) => [id, picture]));
    const before = pictures(samples[i - 1]), after = pictures(samples[i]);
    for (const [id, picture] of Object.entries(after)) {
      if (before[id]) assert.equal(picture, before[id], 'thumbnail artwork stays with its spread while the displayed revision is unchanged');
    }
  }
  await menuAction(app, 'Grid');
  await page.waitForFunction(() => document.querySelector('main.canvas-grid'));
  await move('Move Spread Down');
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await page.evaluate(() => { window.reorderSamples = []; });
  await move('Undo Book Edit');
  assert.ok((await page.evaluate(() => window.reorderSamples)).every(sample => !sample.motions.length), 'Reduce Motion suppresses sliding');
  const beforeDrag = await page.locator('.book-frame-book[data-current]').getAttribute('data-revision');
  await page.locator('.spread-thumb').nth(1).dragTo(page.locator('.spread-thumb').nth(3));
  await page.waitForFunction(before => document.querySelector('.book-frame-book[data-current]')?.getAttribute('data-revision') !== before, beforeDrag);
  await ready();
  await move('Undo Book Edit');
  // A structural edit shows at once: the sidebar and the book view's labels list the added spread while the book view
  // still shows the frame from before the edit, which the edit's render replaces later.
  await page.emulateMedia({ reducedMotion: 'no-preference' });
  await page.locator('.spread-thumb').nth(1).click();
  await ready();
  const shownBefore = await page.locator('.book-frame-book[data-ready]:not(.book-frame-pending)').getAttribute('data-revision');
  const thumbsBefore = await page.locator('.spread-thumb').count();
  await page.evaluate((before) => {
    window.provisionalSample = new Promise((resolve) => {
      const sample = () => {
        const thumbs = document.querySelectorAll('.spread-thumb').length;
        if (thumbs !== before) resolve({ thumbs, labels: document.querySelectorAll('.sheet-label').length,
          revision: document.querySelector('.book-frame-book[data-ready]:not(.book-frame-pending)')?.dataset.revision });
        else requestAnimationFrame(sample);
      };
      requestAnimationFrame(sample);
    });
  }, thumbsBefore);
  await page.getByRole('button', { name: 'Add', exact: true }).click();
  const provisional = await page.evaluate(() => window.provisionalSample);
  assert.equal(provisional.thumbs, thumbsBefore + 1, 'the added spread shows in the sidebar');
  assert.equal(provisional.revision, shownBefore, 'before the edited book has rendered');
  await page.waitForFunction(before => document.querySelector('.book-frame-book[data-ready]:not(.book-frame-pending)')?.dataset.revision !== before, shownBefore);
  await ready();
  assert.equal(await page.locator('.spread-thumb').count(), thumbsBefore + 1);
  await move('Undo Book Edit');
  assert.equal(await page.locator('.spread-thumb').count(), thumbsBefore);
  // A busy frame handles two provisional orders at once. It must report where its sheets rest, not where a slide still
  // running from the first one shows them: else a spread that moved up after a deletion was reported past the end of
  // the shorter book, and the editor scrolled to blank space below the last spread until the replacement showed.
  await page.locator('.spread-thumb').nth(1).click();
  await ready();
  await page.evaluate(() => {
    window.provisionalGeometry = [];
    window.addEventListener('message', (event) => {
      if (event.data?.type === 'geometry' && event.data.motion !== undefined && event.data.sheets.length > 4) window.provisionalGeometry.push(event.data);
    });
  });
  const busy = await page.context().newCDPSession(page.frames().find((frame) => frame.url().includes('view=book')));
  await busy.send('Emulation.setCPUThrottlingRate', { rate: 20 });
  const beforeDelete = await page.locator('.book-frame-book[data-current]').getAttribute('data-revision');
  await menuAction(app, 'Delete Spread');
  await page.waitForFunction(before => document.querySelector('.book-frame-book[data-current]')?.getAttribute('data-revision') !== before, beforeDelete);
  // The slowed frame may be gone already, replaced by the edited book's.
  await busy.send('Emulation.setCPUThrottlingRate', { rate: 1 }).catch(() => {});
  await ready();
  const reports = await page.evaluate(() => window.provisionalGeometry);
  assert.ok(reports.length, 'the deletion showed at once');
  for (const report of reports) {
    for (const sheet of report.sheets) assert.ok(sheet.y + sheet.height <= report.height + 1, 'a provisional sheet lies within the book: ' + JSON.stringify({ sheet: sheet.spread, y: sheet.y, height: report.height }));
  }
  await move('Undo Book Edit');
  console.log('Canvas reorder, synchronized replacement, Undo/Redo, rapid moves, Reduce Motion and immediate structural edits passed.');
} finally { await closeApp(app); }
