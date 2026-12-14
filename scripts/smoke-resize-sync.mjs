import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, testBook } from './ui-actions.mjs';

// While the window or the sidebar is resized, every frame of the app is painted with its labels where the artwork is.
// Both the main canvas and the Sidebar use host CSS Grid artwork: sheets and thumbnails follow the panel with CSS,
// labels stay in normal flow at a constant gap above/below their artwork, and the single active live sheet iframe stays
// aligned to its sheet slot without reloading on resize or Focus Mode toggles.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'resize-sync-'));
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  const page = await testBook(app, join(work, 'Resize.imageflow'), true);
  await page.locator('main.canvas .stage[data-ready]').waitFor();
  await page.locator('main.canvas iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  assert.equal(await page.locator('iframe.book-frame-book').count(), 0, 'Main canvas uses host CSS Grid, not a full-book iframe');
  await page.locator('.spread-thumbs.artwork-list .spread-thumb .artwork-preview-image').first().waitFor();
  // Sample a thumbnail whose picture has loaded, so the artwork is measured, not only its reserved place.
  const lastThumb = page.locator('.spread-thumbs.artwork-list .spread-thumb').last();
  await lastThumb.scrollIntoViewIfNeeded();
  await lastThumb.locator('.artwork-preview-image').waitFor();
  const window = await app.browserWindow(page);
  const resize = (width) => window.evaluate((owner, width) => owner.setContentSize(width, 800), width);
  await resize(1000);
  await page.waitForFunction(() => {
    const list = document.querySelector('.spread-thumbs.artwork-list');
    const preview = list?.querySelector('.spread-thumb .artwork-preview');
    const frame = document.querySelector('main.canvas .canvas-sheet-frame');
    return !!frame && !!list && !!preview && Math.abs(preview.getBoundingClientRect().width - (list.clientWidth - 24)) < .5;
  });
  await page.waitForTimeout(300);
  const initialLiveSrc = await page.locator('main.canvas iframe.canvas-live-frame[data-current]').getAttribute('src');
  const { bookShape, thumbShape } = await page.evaluate(() => {
    const list = document.querySelector('.spread-thumbs.artwork-list');
    const tile = [...list.querySelectorAll('.spread-thumb')].at(-1);
    const thumbBox = tile.querySelector('.artwork-preview').getBoundingClientRect();
    const sheetBox = [...document.querySelectorAll('main.canvas .canvas-sheet-frame')].at(-1).getBoundingClientRect();
    return { bookShape: sheetBox.height / sheetBox.width, thumbShape: thumbBox.height / thumbBox.width };
  });
  await page.evaluate(() => {
    // The end of the book: artwork and labels out of step would be furthest apart there.
    const canvas = document.querySelector('main.canvas');
    canvas.scrollTop = canvas.scrollHeight;
    const log = window.__resizeLog = { frames: [] };
    const probe = document.body.appendChild(document.createElement('div'));
    probe.style.cssText = 'position:fixed;left:0;top:0;height:0;visibility:hidden';
    const observer = new ResizeObserver(() => {
      const stage = document.querySelector('main.canvas .stage');
      const sheets = [...document.querySelectorAll('main.canvas .canvas-sheet')];
      const last = sheets.at(-1);
      const labelBox = last.querySelector('.sheet-label').getBoundingClientRect();
      const frameBox = last.querySelector('.canvas-sheet-frame').getBoundingClientRect();
      const live = document.querySelector('main.canvas iframe.canvas-live-frame[data-current]');
      const liveHost = live?.closest('.canvas-sheet-frame')?.getBoundingClientRect();
      const liveBox = live?.getBoundingClientRect();
      const list = document.querySelector('.spread-thumbs.artwork-list');
      const tile = [...list.querySelectorAll('.spread-thumb')].at(-1);
      const preview = tile.querySelector('.artwork-preview');
      const tileLabel = tile.querySelector('.spread-thumb-label');
      const tileBox = tile.getBoundingClientRect(), pictureBox = preview.getBoundingClientRect();
      log.frames.push({
        book: {
          place: stage.clientWidth,
          width: frameBox.width,
          height: frameBox.height,
          gap: frameBox.top - labelBox.bottom,
          liveSrc: live?.getAttribute('src'),
          liveDrift: liveBox && liveHost ? Math.max(Math.abs(liveBox.left - liveHost.left), Math.abs(liveBox.top - liveHost.top), Math.abs(liveBox.width - liveHost.width), Math.abs(liveBox.height - liveHost.height)) : 0,
        },
        thumbs: { place: list.clientWidth, tile: tileBox.width, width: pictureBox.width, height: pictureBox.height,
          gap: tileLabel.getBoundingClientRect().top - pictureBox.bottom, labelTop: tileLabel.getBoundingClientRect().top - tileBox.top,
          pictureTop: pictureBox.top - tileBox.top, picture: preview.querySelector('img')?.src,
          revision: list.dataset.revision, pictureRevision: tile.dataset.artworkRevision }
      });
    });
    observer.observe(probe);
    let tick = 0, frame;
    const step = () => { probe.style.width = (++tick % 2 + 1) + 'px'; frame = requestAnimationFrame(step); };
    frame = requestAnimationFrame(step);
    log.stop = () => { cancelAnimationFrame(frame); observer.disconnect(); probe.remove(); };
  });
  // Narrower than 1100px the side panels follow the window's width, so the thumbnails change width with the book view.
  for (let width = 1000; width >= 900; width -= 3) { await resize(width); await page.waitForTimeout(12); }
  for (let width = 900; width <= 1090; width += 7) { await resize(width); await page.waitForTimeout(12); }
  await page.waitForTimeout(400);
  const log = await page.evaluate(() => { window.__resizeLog.stop(); return { frames: window.__resizeLog.frames }; });
  const bookFrames = log.frames.map((frame) => frame.book);
  assert.ok(new Set(bookFrames.map(({ place }) => place)).size > 5, 'book changed width');
  for (const { width, height, gap, liveSrc, liveDrift } of bookFrames) {
    assert.ok(Math.abs(height / width - bookShape) < .002, 'book sheet keeps the format shape');
    assert.ok(Math.abs(gap - 6) < .5, 'book: the last sheet label stays 6px above its artwork: ' + gap);
    assert.equal(liveSrc, initialLiveSrc, 'resizing does not reload the active live sheet iframe');
    assert.ok(liveDrift < .5, 'live sheet iframe stays locked to its host sheet slot: ' + liveDrift);
  }
  // The Sidebar's artwork fills the panel, keeps the format's shape and its label's distance while the pictures stay put.
  const thumbFrames = log.frames.map((frame) => frame.thumbs);
  assert.ok(new Set(thumbFrames.map(({ place }) => place)).size > 2, 'thumbs changed width');
  assert.equal(new Set(thumbFrames.map(({ picture }) => picture)).size, 1, 'thumbnails kept the same artwork while the window was resized');
  assert.equal(new Set(thumbFrames.map(({ revision }) => revision)).size, 1, 'resizing the window did not change the book revision');
  assert.ok(thumbFrames.every(({ picture, revision, pictureRevision }) => picture && pictureRevision === revision),
    'the thumbnail picture stays at the book revision while resizing');
  for (const { place, tile, width, height, gap, labelTop, pictureTop } of thumbFrames) {
    assert.ok(Math.abs(tile - (place - 14)) < .5, 'the thumbnail button fills the panel: ' + tile + ' at ' + place + 'px');
    assert.ok(Math.abs(width - (tile - 10)) < .5, 'the thumbnail artwork fills its button: ' + width + ' at ' + tile + 'px');
    assert.ok(Math.abs(height / width - thumbShape) < .001, 'the thumbnail artwork keeps the format shape');
    assert.ok(Math.abs(gap - 2) < .5, 'the thumbnail label stays 2px below its artwork: ' + gap);
    assert.ok(Math.abs((labelTop - pictureTop) - (height + 2)) < .5, 'the thumbnail label stays with its artwork');
  }
  assert.equal(await page.locator('iframe.book-frame-thumbs').count(), 0, 'The Sidebar uses host artwork, not a thumbnail iframe');
  // Resized a lot or toggling Focus Mode: host CSS Grid resizes immediately with zero iframe reloads and exact alignment.
  await resize(1500);
  await page.waitForTimeout(150);
  const focusButton = page.getByRole('button', { name: 'Focus Mode' });
  const checkAlignment = async (label) => {
    const metrics = await page.evaluate(() => {
      const sheets = [...document.querySelectorAll('main.canvas .canvas-sheet')];
      const maxGapError = Math.max(...sheets.map((node) => {
        const labelBox = node.querySelector('.sheet-label').getBoundingClientRect();
        const frameBox = node.querySelector('.canvas-sheet-frame').getBoundingClientRect();
        return Math.abs((frameBox.top - labelBox.bottom) - 6);
      }));
      const live = document.querySelector('main.canvas iframe.canvas-live-frame[data-current]');
      const liveHost = live?.closest('.canvas-sheet-frame')?.getBoundingClientRect();
      const liveBox = live?.getBoundingClientRect();
      const liveDrift = liveBox && liveHost ? Math.max(Math.abs(liveBox.left - liveHost.left), Math.abs(liveBox.top - liveHost.top), Math.abs(liveBox.width - liveHost.width), Math.abs(liveBox.height - liveHost.height)) : 0;
      return { maxGapError, liveDrift, liveSrc: live?.getAttribute('src') };
    });
    assert.ok(metrics.maxGapError < .5, label + ': label/sheet gap drifted by ' + metrics.maxGapError);
    assert.ok(metrics.liveDrift < .5, label + ': live sheet drifted by ' + metrics.liveDrift);
    assert.equal(metrics.liveSrc, initialLiveSrc, label + ': live sheet did not reload on resize/focus');
  };
  await checkAlignment('wide resize');
  await focusButton.click();
  await page.waitForTimeout(100);
  await checkAlignment('focus mode on');
  await focusButton.click();
  await page.waitForTimeout(100);
  await checkAlignment('focus mode off');

  // The reading position holds in every painted frame: CSS resizes all sheets at once, so a scroll position corrected
  // only after the paint would show the book far from where it was, the more so the further down the book.
  await resize(1100);
  await page.waitForTimeout(150);
  await page.evaluate(() => {
    const canvas = document.querySelector('main.canvas');
    const sheets = [...canvas.querySelectorAll('.canvas-sheet-frame')];
    const sheet = sheets[Math.floor(sheets.length / 2)];
    const box = sheet.getBoundingClientRect();
    canvas.scrollTop += box.top + box.height / 2 - canvas.getBoundingClientRect().top - canvas.clientHeight / 2;
  });
  await page.waitForTimeout(200);
  await page.evaluate(() => {
    const canvas = document.querySelector('main.canvas');
    const middle = () => canvas.getBoundingClientRect().top + canvas.clientHeight / 2;
    const sheet = [...canvas.querySelectorAll('.canvas-sheet-frame')].find((node) => {
      const box = node.getBoundingClientRect();
      return box.top <= middle() && box.bottom >= middle();
    });
    const box = sheet.getBoundingClientRect();
    const fraction = (middle() - box.top) / box.height;
    const log = window.__positionLog = [];
    const probe = document.body.appendChild(document.createElement('div'));
    probe.style.cssText = 'position:fixed;left:0;top:0;height:0;visibility:hidden';
    // Observed after the app's own observers, so this reads what the frame is about to paint.
    const observer = new ResizeObserver(() => {
      const now = sheet.getBoundingClientRect();
      log.push({ drift: now.top + fraction * now.height - middle(), sheet: now.height, view: canvas.clientHeight });
    });
    observer.observe(probe);
    let tick = 0, frame;
    const step = () => { probe.style.width = (++tick % 2 + 1) + 'px'; frame = requestAnimationFrame(step); };
    frame = requestAnimationFrame(step);
    window.__stopPositionLog = () => { cancelAnimationFrame(frame); observer.disconnect(); probe.remove(); };
  });
  const divider = await page.getByRole('separator', { name: 'Resize Assets' }).boundingBox();
  const x = divider.x + divider.width / 2, y = divider.y + divider.height / 2;
  await page.mouse.move(x, y);
  await page.mouse.down();
  for (const offset of [...Array(30).keys(), ...[...Array(30).keys()].reverse()]) {
    await page.mouse.move(x, y - offset * 9);
    await page.waitForTimeout(20);
  }
  await page.mouse.up();
  for (let width = 1100; width >= 920; width -= 9) { await resize(width); await page.waitForTimeout(20); }
  await page.waitForTimeout(200);
  const positions = await page.evaluate(() => { window.__stopPositionLog(); return window.__positionLog; });
  assert.ok(new Set(positions.map(({ view }) => view)).size > 10, 'the canvas changed height');
  assert.ok(new Set(positions.map(({ sheet }) => Math.round(sheet))).size > 10, 'the sheets changed size');
  const worst = Math.max(...positions.map(({ drift }) => Math.abs(drift)));
  assert.ok(worst < 2, 'the book stays at its reading position in every painted frame; off by ' + worst.toFixed(1) + 'px in ' +
    positions.filter(({ drift }) => Math.abs(drift) >= 2).length + ' of ' + positions.length + ' frames');

  // Changing a document setting while resizing produces the new revision cleanly with labels still aligned.
  const beforeRevision = await page.locator('main.canvas .stage').getAttribute('data-revision');
  if (!await page.locator('.document-settings').evaluate((node) => node.open)) await page.locator('.document-settings > summary').click();
  await page.locator('.document-settings input[type="checkbox"]').first().click();
  await resize(900);
  await page.waitForFunction((previousRevision) => {
    const current = document.querySelector('main.canvas iframe.canvas-live-frame[data-current][data-ready]');
    return !!current && current.getAttribute('data-revision') !== previousRevision;
  }, beforeRevision);
  const afterGap = await page.evaluate(() => {
    const last = [...document.querySelectorAll('main.canvas .canvas-sheet')].at(-1);
    return Math.abs((last.querySelector('.canvas-sheet-frame').getBoundingClientRect().top - last.querySelector('.sheet-label').getBoundingClientRect().bottom) - 6);
  });
  assert.ok(afterGap < .5, 'Labels remain aligned after revision change during resize: ' + afterGap);
  console.log('Labels stay with the artwork in every frame of a window resize.');
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
