import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, testBook } from './ui-actions.mjs';

// While the window or the sidebar is resized, every frame of the app is painted with its labels where the artwork is.
// The book view keeps the width it is laid out at and the app scales it to fit, with the labels it draws around it, so
// nothing waits for another process (BookFrame). The Sidebar's thumbnails are host artwork: their CSS grid follows the
// panel while their labels keep their distance from the pictures.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'resize-sync-'));
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  // Register before BookFrame mounts so tests can intercept cross-origin frame messages before BookFrame receives them.
  await app.context().addInitScript(() => {
    window.__interceptBookMessage = null;
    window.addEventListener('message', (event) => {
      if (typeof window.__interceptBookMessage === 'function') window.__interceptBookMessage(event);
    }, true);
  });
  const page = await testBook(app, join(work, 'Resize.imageflow'), true);
  await page.locator('main.canvas .book-frame-book[data-current][data-ready]').waitFor();
  await page.locator('.spread-thumbs.artwork-list .spread-thumb .artwork-preview-image').first().waitFor();
  // Sample a thumbnail whose picture has loaded, so the artwork is measured, not only its reserved place.
  const lastThumb = page.locator('.spread-thumbs.artwork-list .spread-thumb').last();
  await lastThumb.scrollIntoViewIfNeeded();
  await lastThumb.locator('.artwork-preview-image').waitFor();
  const window = await app.browserWindow(page);
  const resize = (width) => window.evaluate((owner, width) => owner.setContentSize(width, 800), width);
  await resize(1000);
  await page.waitForFunction(() => {
    const frame = document.querySelector('main.canvas .book-frame-book[data-current][data-ready]');
    const list = document.querySelector('.spread-thumbs.artwork-list');
    const preview = list?.querySelector('.spread-thumb .artwork-preview');
    if (!frame || !list || !preview) return false;
    const ratio = frame.parentElement.clientWidth / frame.clientWidth;
    return ratio >= .75 && ratio <= 1.33 && Math.abs(preview.getBoundingClientRect().width - (list.clientWidth - 24)) < .01;
  });
  await page.waitForTimeout(400);
  // Where the last sheet is in the book frame's own layout, which the frame reports.
  const lastBook = () => page.frameLocator('.book-frame-book[data-current][data-ready]').locator('.if-spread-container').last()
    .evaluate((node) => node.getBoundingClientRect().top + scrollY);
  await page.evaluate(() => {
    // The end of the book: artwork and labels out of step are furthest apart there.
    const canvas = document.querySelector('main.canvas');
    canvas.scrollTop = canvas.scrollHeight;
    const log = window.__resizeLog = { frames: [], reports: [] };
    // Only the book frame scales in place; the Sidebar's artwork is host DOM whose grid follows the panel.
    const watched = document.querySelector('main.canvas .book-frame-book[data-current]')?.contentWindow;
    window.addEventListener('message', (event) => {
      if (watched && event.data?.type === 'geometry' && event.source === watched) log.reports.push(event.data.fitWidth);
    }, true);
    // Sampled among each resize observer, after the app's own: what the app is painted with.
    const probe = document.body.appendChild(document.createElement('div'));
    probe.style.cssText = 'position:fixed;left:0;top:0;height:0;visibility:hidden';
    const sample = (frame, label, offset) => ({ box: frame.clientWidth, shown: frame.getBoundingClientRect().width, place: frame.parentElement.clientWidth,
      label: Number.parseFloat(label.style.top) + offset });
    new ResizeObserver(() => {
      const labels = document.querySelectorAll('main.canvas .sheet-label');
      const list = document.querySelector('.spread-thumbs.artwork-list');
      const tile = [...list.querySelectorAll('.spread-thumb')].at(-1);
      const preview = tile.querySelector('.artwork-preview');
      const tileLabel = tile.querySelector('.spread-thumb-label');
      const tileBox = tile.getBoundingClientRect(), pictureBox = preview.getBoundingClientRect();
      log.frames.push({ book: sample(document.querySelector('main.canvas .book-frame-book[data-current]'), labels[labels.length - 1], 26),
        thumbs: { place: list.clientWidth, tile: tileBox.width, width: pictureBox.width, height: pictureBox.height,
          gap: tileLabel.getBoundingClientRect().top - pictureBox.bottom, labelTop: tileLabel.getBoundingClientRect().top - tileBox.top,
          pictureTop: pictureBox.top - tileBox.top, picture: preview.querySelector('img')?.src,
          revision: list.dataset.revision, pictureRevision: tile.dataset.artworkRevision } });
    }).observe(probe);
    let tick = 0;
    const step = () => { probe.style.width = (++tick % 2 + 1) + 'px'; requestAnimationFrame(step); };
    requestAnimationFrame(step);
  });
  const sheet = await lastBook();
  const thumbShape = await page.evaluate(() => {
    const list = document.querySelector('.spread-thumbs.artwork-list');
    const tile = [...list.querySelectorAll('.spread-thumb')].at(-1);
    const box = tile.querySelector('.artwork-preview').getBoundingClientRect();
    return box.height / box.width;
  });
  // Narrower than 1100px the side panels follow the window's width, so the thumbnails change width with the book view.
  for (let width = 1000; width >= 900; width -= 3) { await resize(width); await page.waitForTimeout(12); }
  for (let width = 900; width <= 1090; width += 7) { await resize(width); await page.waitForTimeout(12); }
  await page.waitForTimeout(600);
  const log = await page.evaluate(() => window.__resizeLog);
  const box = log.frames[0].book.box;
  assert.deepEqual(log.reports.filter((width) => width !== box), [], 'No book frame laid out at another width while the window was resized a little');
  const bookFrames = log.frames.map((frame) => frame.book);
  assert.ok(new Set(bookFrames.map(({ place }) => place)).size > 10, 'book changed width');
  assert.equal(new Set(bookFrames.map(({ box }) => box)).size, 1, 'book kept the width it is laid out at');
  for (const { box, shown, place, label } of bookFrames) {
    assert.ok(Math.abs(shown - place) < .01, 'book fills its place');
    assert.ok(Math.abs(label - sheet * place / box) < .01, 'book: the last sheet’s label is ' + (label - sheet * place / box) + 'px from it at ' + place + 'px');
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
  // Resized a lot, a frame is replaced at its new width once the window is at rest, and is unscaled again.
  await resize(1500);
  await page.waitForFunction(() => {
    const frame = document.querySelector('main.canvas .book-frame-book[data-current][data-ready]');
    return !!frame && frame.clientWidth === frame.parentElement.clientWidth && !frame.style.transform;
  });
  await page.waitForTimeout(100);
  const label = await page.evaluate(() => { const labels = document.querySelectorAll('main.canvas .sheet-label'); return Number.parseFloat(labels[labels.length - 1].style.top) + 26; });
  assert.ok(Math.abs(label - await lastBook()) < 1, 'The labels follow the layout the frame made');
  // Switching Focus Mode on and off refits via an off-screen replacement iframe instead of resizing the visible
  // iframe in place (which blinked for a frame while the cross-origin frame repainted at its new width).
  await page.evaluate(() => {
    const seen = new Map();
    const log = window.__focusRefitLog = { inPlaceResizes: 0, frameCount: 0 };
    const track = () => {
      const shown = document.querySelector('main.canvas .book-frame-book:not(.book-frame-pending)');
      if (shown) {
        const previous = seen.get(shown);
        if (previous === undefined) { seen.set(shown, shown.clientWidth); log.frameCount = seen.size; }
        else if (previous !== shown.clientWidth) log.inPlaceResizes++;
      }
      requestAnimationFrame(track);
    };
    requestAnimationFrame(track);
  });
  const focusButton = page.getByRole('button', { name: 'Focus Mode' });
  const beforeFocus = await page.locator('main.canvas .book-frame-book[data-current][data-ready]').getAttribute('src');
  await focusButton.click();
  await page.waitForFunction((previous) => {
    const frame = document.querySelector('main.canvas .book-frame-book[data-current][data-ready]');
    return !!frame && frame.getAttribute('src') !== previous && frame.clientWidth === frame.parentElement.clientWidth && !frame.style.transform;
  }, beforeFocus);
  const inFocus = await page.locator('main.canvas .book-frame-book[data-current][data-ready]').getAttribute('src');
  await focusButton.click();
  await page.waitForFunction((previous) => {
    const frame = document.querySelector('main.canvas .book-frame-book[data-current][data-ready]');
    return !!frame && frame.getAttribute('src') !== previous && frame.clientWidth === frame.parentElement.clientWidth && !frame.style.transform;
  }, inFocus);
  const focusLog = await page.evaluate(() => window.__focusRefitLog);
  assert.equal(focusLog.inPlaceResizes, 0, 'Visible book iframe is never resized in place during Focus Mode refits');
  assert.ok(focusLog.frameCount >= 3, 'Focus Mode on/off swapped in refitted replacement frames');

  // P1: A failed refit keeps the active working preview and discards the failed refit so a later resize can retry.
  const beforeFail = await page.locator('main.canvas .book-frame-book[data-current][data-ready]').getAttribute('src');
  await page.evaluate(() => {
    window.__refitFailureSeen = false;
    window.__interceptBookMessage = (event) => {
      if (event.data?.state !== 'ready') return;
      const frame = [...document.querySelectorAll('main.canvas .book-frame-book')].find((node) => node.contentWindow === event.source);
      if (!frame || !frame.getAttribute('src')?.includes('refit=')) return;
      window.__refitFailureSeen = true;
      window.__interceptBookMessage = null;
      event.stopImmediatePropagation();
      window.dispatchEvent(new MessageEvent('message', { origin: event.origin, source: event.source, data: { state: 'error', message: 'Simulated refit error' } }));
    };
  });
  await focusButton.click();
  await page.waitForFunction(() => window.__refitFailureSeen === true);
  await page.waitForFunction((previous) => {
    const current = document.querySelector('main.canvas .book-frame-book[data-current][data-ready]');
    return !!current && current.getAttribute('src') === previous && !document.querySelector('main.canvas .book-frame-book.book-frame-pending');
  }, beforeFail);
  // A subsequent resize retries and lands unscaled again.
  await resize(700);
  await page.waitForFunction((previous) => {
    const current = document.querySelector('main.canvas .book-frame-book[data-current][data-ready]');
    return !!current && current.getAttribute('src') !== previous &&
      current.clientWidth === current.parentElement.clientWidth && !current.style.transform;
  }, beforeFail);
  await focusButton.click();

  // P2: A resize while a new revision is rendering is not lost once the new revision becomes visible.
  await resize(1500);
  await page.waitForFunction(() => {
    const current = document.querySelector('main.canvas .book-frame-book[data-current][data-ready]');
    return !!current && current.clientWidth === current.parentElement.clientWidth && !current.style.transform;
  });
  const beforeRevision = await page.locator('main.canvas .book-frame-book[data-current][data-ready]').getAttribute('data-revision');
  await page.evaluate((previousRevision) => {
    window.__heldReady = null;
    window.__interceptBookMessage = (event) => {
      if (event.data?.state !== 'ready') return;
      const frame = [...document.querySelectorAll('main.canvas .book-frame-book')].find((node) => node.contentWindow === event.source);
      if (!frame || frame.getAttribute('data-revision') === previousRevision) return;
      window.__interceptBookMessage = null;
      event.stopImmediatePropagation();
      window.__heldReady = () => window.dispatchEvent(new MessageEvent('message', { origin: event.origin, source: event.source, data: event.data }));
    };
  }, beforeRevision);
  if (!await page.locator('.document-settings').evaluate((node) => node.open)) await page.locator('.document-settings > summary').click();
  await page.locator('.document-settings input[type="checkbox"]').first().click();
  await page.waitForFunction(() => typeof window.__heldReady === 'function');
  await resize(900);
  await page.waitForTimeout(350);
  await page.evaluate(() => { window.__heldReady(); window.__heldReady = null; });
  await page.waitForFunction((previousRevision) => {
    const current = document.querySelector('main.canvas .book-frame-book[data-current][data-ready]');
    return !!current && current.getAttribute('data-revision') !== previousRevision &&
      current.clientWidth === current.parentElement.clientWidth && !current.style.transform;
  }, beforeRevision);
  console.log('Labels stay with the artwork in every frame of a window resize.');
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
