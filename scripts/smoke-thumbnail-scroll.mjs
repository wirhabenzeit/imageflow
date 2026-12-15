import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, testBook } from './ui-actions.mjs';
import { copySample } from '../desktop/sample-book.mjs';
import { packagedMacExecutable } from './mac-paths.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'thumbnail-scroll-'));
const book = join(work, 'Scroll.imageflow');
const packaged = process.argv.includes('--packaged');
let app, page;
let finishThumbnails;
try {
  await copySample(join(root, 'sample/starter'), book);
  const [photo] = Object.keys(JSON.parse(await readFile(join(book, 'photos.json'), 'utf8')));
  await writeFile(join(book, 'template/index.tsx'), `import { box, defineTemplate, mm, p, Spread, printFormat } from 'imageflow';
export default defineTemplate({ id: 'thumbnail-scroll', version: '1', contract: 1,
  format: printFormat({ label: 'Scroll', trim: { width: mm(100), height: mm(100) }, bleed: mm(3), safe: mm(8),
    ends: 'inside-covers', pageCount: { min: 2, max: 120, step: 2 } }),
  spreads: ({ spread }) => ({ plain: spread({ label: 'Plain', boxes: { photo: box.photo('Photo') },
    parameters: { heading: p.string({ label: 'Heading', default: 'New spread' }) },
    render: ctx => <Spread><ctx.Text parameter="heading" rect={ctx.geometry.page('left', 'safe')} />
      <ctx.PhotoBox id="photo" rect={ctx.geometry.page('right', 'safe')} /></Spread> }) }) });`);
  await writeFile(join(book, 'project.json'), JSON.stringify({ schemaVersion: 1, title: 'Scroll', template: { id: 'thumbnail-scroll', version: '1' },
    spreads: Array.from({ length: 16 }, (_, i) => ({ id: 'sheet-' + i, definition: 'plain', params: { heading: 'Spread ' + (i + 1) },
      boxes: { photo: { photo, params: {} } }, elements: {} })) }));
  app = await _electron.launch({ executablePath: packaged ? packagedMacExecutable(root) : electron, args: [...(packaged ? [] : [join(root, '.build/desktop')]), '--user-data-dir=' + join(work, 'profile')],
    env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
  // Thumbnail artwork is captured through IPC. Hold the next batch in the main process, as the thumbnail frame's
  // photo requests were once held, until the canvas has shown.
  await app.evaluate(async ({ ipcMain }, channel) => {
    // The handler is registered once the app is ready; the first thumbnail capture must not slip past the gate.
    while (!ipcMain._invokeHandlers.get(channel)) await new Promise(resolve => setTimeout(resolve, 10));
    const original = ipcMain._invokeHandlers.get(channel);
    ipcMain.removeHandler(channel);
    ipcMain.handle(channel, async (...args) => {
      await globalThis.__holdThumbnailArtwork;
      return original(...args);
    });
    globalThis.__holdThumbnailArtwork = new Promise(resolve => { globalThis.__releaseThumbnailArtwork = resolve; });
  }, 'document:thumbnail-artwork');
  finishThumbnails = () => app.evaluate(() => globalThis.__releaseThumbnailArtwork?.()).catch(() => {});
  page = await testBook(app, book);
  await app.browserWindow(page).then(handle => handle.evaluate(window => window.setContentSize(1400, 900)));
  const ready = () => page.waitForFunction(() => {
    const stage = document.querySelector('main.canvas .stage[data-ready]');
    return !!stage && document.querySelectorAll('.spread-thumbs.artwork-list .spread-thumb').length > 0;
  });
  // A tile names the revision of its picture; the list names the book's current one.
  const artworkReady = (id) => page.waitForFunction((id) => {
    const list = document.querySelector('.spread-thumbs.artwork-list');
    const tile = document.querySelector('.spread-thumb[data-spread="' + CSS.escape(id) + '"]');
    const image = tile?.querySelector('.artwork-preview-image');
    return !!list && !!tile && tile.dataset.artworkRevision === list.dataset.revision && !!image &&
      image.complete && image.naturalWidth > 0;
  }, id);
  await page.waitForFunction(() => {
    const stage = document.querySelector('main.canvas .stage[data-ready]');
    const live = document.querySelector('main.canvas .canvas-live-frame[data-current][data-ready]');
    const artwork = [...document.querySelectorAll('main.canvas .canvas-sheet-frame .artwork-preview-image')]
      .some(img => img.complete && img.naturalWidth > 0);
    return !!stage && !!live && artwork;
  });
  assert.equal(await page.locator('.artwork-list .artwork-preview-image').count(), 0, 'the first canvas appears while thumbnail artwork is held');
  finishThumbnails();
  await ready();
  await page.locator('.spread-thumb .artwork-preview-image').first().waitFor();
  const distant = page.locator('.spread-thumb[data-spread="sheet-14"] .artwork-preview-image');
  assert.equal(await distant.count(), 0, 'offscreen thumbnail artwork is deferred');
  assert.equal(await page.locator('.spread-thumb[data-spread="sheet-14"]').getAttribute('data-artwork-revision'), null,
    'offscreen thumbnails hold no captured revision');
  await page.locator('.spread-thumb[data-spread="sheet-14"]').click();
  await page.waitForFunction(() => document.querySelector('.thumbs-scroll').scrollTop > 1000);
  await artworkReady('sheet-14');
  for (const action of ['Add', 'Duplicate']) {
    const before = await page.evaluate(() => {
      const list = document.querySelector('.thumbs-scroll');
      window.thumbnailScrollSamples = [list.scrollTop];
      list.onscroll = () => window.thumbnailScrollSamples.push(list.scrollTop);
      return { top: list.scrollTop, selected: document.querySelector('.spread-thumb[aria-current="page"]').dataset.spread,
        count: document.querySelectorAll('.artwork-list .spread-thumb').length };
    });
    await page.getByRole('button', { name: action, exact: true }).click();
    await page.waitForFunction(before => {
      const selected = document.querySelector('.spread-thumb[aria-current="page"]');
      return !!selected && selected.dataset.spread !== before.selected;
    }, before);
    await ready();
    const selected = await page.locator('.spread-thumb[aria-current="page"]').getAttribute('data-spread');
    await artworkReady(selected);
    assert.equal(await page.locator('.artwork-list .spread-thumb').count(), before.count + 1, action + ' adds one thumbnail');
    const after = await page.evaluate(() => {
      const list = document.querySelector('.thumbs-scroll'), selected = document.querySelector('.spread-thumb[aria-current="page"]');
      const outer = list.getBoundingClientRect(), inner = selected.getBoundingClientRect();
      return { top: list.scrollTop, selected: selected.dataset.spread, samples: window.thumbnailScrollSamples,
        visible: inner.top >= outer.top - 1 && inner.bottom <= outer.bottom + 1 };
    });
    assert.notEqual(after.selected, before.selected, action + ' selects the new spread');
    assert.ok(after.top >= before.top - 2, action + ' keeps the sidebar near the insertion point: ' + before.top + ' → ' + after.top);
    assert.ok(after.samples.every(top => top >= before.top - 2), action + ' never jumps up while the new thumbnail loads: ' + after.samples);
    assert.ok(after.visible, action + ' brings the new thumbnail into view');
  }
  console.log('Canvas reveals before thumbnails, sidebar artwork loads on scroll, and Add/Duplicate preserve the insertion point.');
} catch (error) {
  if (page && !page.isClosed()) {
    console.error(await page.evaluate(() => ({ status: document.querySelector('.status')?.textContent,
      scroll: document.querySelector('.thumbs-scroll')?.scrollTop,
      tiles: document.querySelectorAll('.artwork-list .spread-thumb').length,
      pictures: document.querySelectorAll('.artwork-list .artwork-preview-image').length,
      frames: [...document.querySelectorAll('.canvas-live-frame')].map(f => ({ src: f.src, ready: f.hasAttribute('data-ready'), current: f.hasAttribute('data-current'), className: f.className })) })));
  }
  throw error;
} finally {
  await finishThumbnails?.();
  if (app) await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
