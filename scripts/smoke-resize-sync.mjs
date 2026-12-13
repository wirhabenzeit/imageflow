import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, testBook } from './ui-actions.mjs';

// While the window or the sidebar is resized, every frame of the app is painted with its labels where the artwork is.
// The book view and the thumbnails are not resized with their place: they keep the width they are laid out at and the
// app scales them to fit, with the labels it draws around them, so nothing waits for another process (BookFrame).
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
  await page.locator('.spread-thumbs .book-frame-thumbs[data-current][data-ready]').waitFor();
  const window = await app.browserWindow(page);
  const resize = (width) => window.evaluate((owner, width) => owner.setContentSize(width, 800), width);
  await resize(1000);
  await page.waitForFunction(() => {
    const settled = (selector, least, most) => {
      const frame = document.querySelector(selector);
      if (!frame) return false;
      const ratio = frame.parentElement.clientWidth / frame.clientWidth;
      return ratio >= least && ratio <= most;
    };
    return settled('main.canvas .book-frame-book[data-current][data-ready]', .75, 1.33) &&
      settled('.spread-thumbs .book-frame-thumbs[data-current][data-ready]', .9, 1.25);
  });
  await page.waitForTimeout(400);
  // Where the last sheet is in each frame's own layout, which the frame reports.
  const last = (view) => page.frameLocator('.book-frame-' + view + '[data-current][data-ready]').locator('.if-spread-container').last()
    .evaluate((node) => node.getBoundingClientRect().top + scrollY);
  await page.evaluate(() => {
    // The end of the book: artwork and labels out of step are furthest apart there.
    const canvas = document.querySelector('main.canvas');
    canvas.scrollTop = canvas.scrollHeight;
    const log = window.__resizeLog = { frames: [], reports: [] };
    // Only the book and thumbnail frames scale in place; unrelated frames (such as layout previews in the Inspector)
    // load on their own schedule and still report geometry at their own width.
    const watched = [
      document.querySelector('main.canvas .book-frame-book[data-current]')?.contentWindow,
      document.querySelector('.spread-thumbs .book-frame-thumbs[data-current]')?.contentWindow,
    ];
    window.addEventListener('message', (event) => {
      if (event.data?.type === 'geometry' && watched.includes(event.source)) log.reports.push(event.data.fitWidth);
    }, true);
    // Sampled among each frame's resize observers, after the app's own: what the frame is painted with.
    const probe = document.body.appendChild(document.createElement('div'));
    probe.style.cssText = 'position:fixed;left:0;top:0;height:0;visibility:hidden';
    const sample = (frame, label, offset) => ({ box: frame.clientWidth, shown: frame.getBoundingClientRect().width, place: frame.parentElement.clientWidth,
      label: Number.parseFloat(label.style.top) + offset });
    new ResizeObserver(() => {
      const labels = document.querySelectorAll('main.canvas .sheet-label'), thumbs = document.querySelectorAll('.spread-thumbs .spread-thumb');
      log.frames.push({ book: sample(document.querySelector('main.canvas .book-frame-book[data-current]'), labels[labels.length - 1], 26),
        thumbs: sample(document.querySelector('.spread-thumbs .book-frame-thumbs[data-current]'), thumbs[thumbs.length - 1], 5) });
    }).observe(probe);
    let tick = 0;
    const step = () => { probe.style.width = (++tick % 2 + 1) + 'px'; requestAnimationFrame(step); };
    requestAnimationFrame(step);
  });
  const sheets = { book: await last('book'), thumbs: await last('thumbs') };
  // Narrower than 1100px the side panels follow the window's width, so the thumbnails change width with the book view.
  for (let width = 1000; width >= 900; width -= 3) { await resize(width); await page.waitForTimeout(12); }
  for (let width = 900; width <= 1090; width += 7) { await resize(width); await page.waitForTimeout(12); }
  await page.waitForTimeout(600);
  const log = await page.evaluate(() => window.__resizeLog);
  const boxes = [log.frames[0].book.box, log.frames[0].thumbs.box];
  assert.deepEqual(log.reports.filter((width) => !boxes.includes(width)), [], 'No frame laid out at another width while the window was resized a little');
  for (const view of ['book', 'thumbs']) {
    const frames = log.frames.map((frame) => frame[view]);
    assert.ok(new Set(frames.map(({ place }) => place)).size > (view === 'book' ? 10 : 2), view + ' changed width');
    assert.equal(new Set(frames.map(({ box }) => box)).size, 1, view + ' kept the width it is laid out at');
    for (const { box, shown, place, label } of frames) {
      assert.ok(Math.abs(shown - place) < .01, view + ' fills its place');
      assert.ok(Math.abs(label - sheets[view] * place / box) < .01, view + ': the last sheet’s label is ' + (label - sheets[view] * place / box) + 'px from it at ' + place + 'px');
    }
  }
  // Resized a lot, a frame is replaced at its new width once the window is at rest, and is unscaled again.
  await resize(1500);
  await page.waitForFunction(() => {
    const frame = document.querySelector('main.canvas .book-frame-book[data-current][data-ready]');
    return !!frame && frame.clientWidth === frame.parentElement.clientWidth && !frame.style.transform;
  });
  await page.waitForTimeout(100);
  const label = await page.evaluate(() => { const labels = document.querySelectorAll('main.canvas .sheet-label'); return Number.parseFloat(labels[labels.length - 1].style.top) + 26; });
  assert.ok(Math.abs(label - await last('book')) < 1, 'The labels follow the layout the frame made');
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
