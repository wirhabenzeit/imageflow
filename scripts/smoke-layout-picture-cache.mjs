import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { closeApp, layoutArtworkReady, recordCaptures, testBook, waitForProject } from './ui-actions.mjs';
import { copySample } from '../desktop/sample-book.mjs';

// A deliberately slow map makes redraws observable without depending on internet access or a WebGL driver.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build/layout-picture-cache-'));
const book = join(work, 'Book.imageflow');
await copySample(join(root, 'sample', 'starter'), book);
const mapFile = join(book, 'template/map.tsx');
const drawing = `async function drawMap(view, target) {
  window.__mapDraws = (window.__mapDraws ?? 0) + 1;
  (window.__mapDrawDetails ??= []).push({ view, width: target.width, height: target.height, ratio: target.pixelRatio });
  await new Promise(resolve => setTimeout(resolve, 500));
  target.signal.throwIfAborted();
  const canvas = document.createElement('canvas');
  canvas.width = Math.ceil(target.width * target.pixelRatio);
  canvas.height = Math.ceil(target.height * target.pixelRatio);
  const ctx = canvas.getContext('2d');
  ctx.fillStyle = view.longitude === 10 ? '#008040' : '#4060a0';
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  return canvas;
}
\n`;
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' } });
const pictures = [];
// The Inspector's layout choices and the Sidebar's thumbnails are pixels from short-lived, isolated render windows
// now. Read each window while it is open; the record survives it, and carries both the map draws and a sampled pixel.
const captures = recordCaptures(app, async (page) => {
  await page.waitForFunction(() => window.imageflowRenderStatus?.state === 'ready', null, { timeout: 60000 });
  return page.evaluate(() => {
    const images = [...document.querySelectorAll('[data-rendered="ready"] img')].map((image) => {
      const canvas = document.createElement('canvas');
      canvas.width = canvas.height = 1;
      const context = canvas.getContext('2d', { willReadFrequently: true });
      context.drawImage(image, 0, 0, 1, 1);
      return { spread: image.closest('[data-spread]')?.dataset.spread, color: [...context.getImageData(0, 0, 1, 1).data] };
    });
    return { draws: window.__mapDraws ?? 0, details: window.__mapDrawDetails ?? [], images };
  });
});
try {
  // Leave the copied template unchanged: its hash must match the trusted built-in template, so startup grants
  // its network origins after activating the document. Replacing only draw() in the browser keeps that path real.
  await app.context().route('**/template/template.js', async (route) => {
    const originalUrl = route.request().url() + '?original=1';
    const body = drawing + `
      const original = window.ImageFlowRuntime.RenderedImage;
      window.ImageFlowRuntime.RenderedImage = (props) => window.ImageFlowReact.createElement(original,
        { ...props, output: 'raster', draw: (target) => drawMap(props.inputs, target) });
      const template = await import(${JSON.stringify(originalUrl)});
      export default template.default;
    `;
    await route.fulfill({ contentType: 'text/javascript', body });
  });
  app.context().on('response', (response) => {
    if (!response.url().includes('/picture/')) return;
    pictures.push({ method: response.request().method(), status: response.status(), url: response.url() });
  });
  const page = await testBook(app, book);
  const startup = (await page.evaluate(() => window.imageflow.currentProject())).value;
  assert.deepEqual(startup.network, ['https://tiles.openfreemap.org', 'https://tiles.mapterhorn.com'], 'The book starts with approved network access');
  // The default previews are captured pixels, not live frames: no preview iframe is mounted for either panel.
  await page.waitForFunction(() => document.querySelector('.artwork-list .spread-thumb img.artwork-preview-image')?.naturalWidth);
  assert.equal(await page.locator('.spread-thumbs-frames iframe, .layout-picker-frames iframe').count(), 0,
    'The default previews do not mount live frames');

  const id = async () => (await page.evaluate(() => window.imageflow.currentProject())).value.id;
  // Opens the capture directly, for a spread whose picker batch may still be cached in the app. This is the same
  // isolated render the Inspector asks for, with the same picture cache.
  async function captureLayout(spread) {
    for (let attempt = 0; attempt < 10; attempt++) {
      const from = captures.records.length;
      const project = await id();
      const result = await page.evaluate(([project, spread]) => window.imageflow.layoutArtwork(project, spread), [project, spread]);
      if (result?.artwork?.length) {
        return captures.waitFor((record) => captures.records.indexOf(record) >= from && record.view === 'layouts' && record.spread === spread);
      }
      // The Inspector may have replaced the capture in this slot with one of its own; try again once it is at rest.
      await page.waitForTimeout(100);
    }
    throw new Error('The isolated layout capture for ' + spread + ' was replaced by another request');
  }
  async function waterThumbnail() {
    const project = await id();
    const button = page.locator('.artwork-list [data-spread="water"]');
    await button.scrollIntoViewIfNeeded();
    await page.waitForFunction(project => document.querySelector('.artwork-list [data-spread="water"]')?.dataset.artworkRevision === project, project);
    // A capture window takes one batch after the other: it can be read before the map of this page is in it.
    return captures.waitFor(record => record.view === 'thumbs' && record.tiles.includes('water') && record.url.includes(project) &&
      record.value.images.some(({ spread }) => spread === 'water'));
  }

  // The starter's full-spread and single-page maps each produce their own cached picture. Each newly selected
  // spread asks the Inspector for its own batch; a spread whose batch is still cached shows again without asking.
  const mapLayouts = 2;
  async function selectCapture(spread) {
    const from = captures.records.length;
    await page.locator('.spread-thumb[data-spread="' + spread + '"]').click();
    await layoutArtworkReady(page);
    return captures.waitFor((record) => captures.records.indexOf(record) >= from && record.view === 'layouts' && record.spread === spread);
  }
  // The spread selected at startup, title, has its choices captured first, and they draw the map layout they offer.
  // Wait for them: otherwise it is chance whether they have drawn it when the next selection replaces their capture.
  await layoutArtworkReady(page);
  await captures.waitFor((record) => record.view === 'layouts' && record.spread === 'title');
  await selectCapture('arriving');
  // Count only once every layouts capture has been read: one still loading, or one that failed, would hide its draws.
  const layoutCaptures = () => captures.records.filter((record) => record.view === 'layouts');
  for (let n = 0; !layoutCaptures().every(({ done }) => done); n++) {
    assert.ok(n < 600, 'Every layout capture finishes: ' + JSON.stringify(layoutCaptures().map(({ spread, done, error }) => ({ spread, done, error }))));
    await page.waitForTimeout(100);
  }
  assert.deepEqual(layoutCaptures().filter(({ error }) => error).map(({ spread, error }) => ({ spread, error })), [], 'Every layout capture was read');
  const drawnSoFar = layoutCaptures().flatMap((record) => record.value.details);
  assert.equal(drawnSoFar.length, mapLayouts, 'The first layout previews draw each map layout once: ' + JSON.stringify(drawnSoFar));
  assert.equal(new Set(drawnSoFar.map(({ width, height }) => width + 'x' + height)).size, mapLayouts,
    'Each draw is for a layout of its own: ' + JSON.stringify(drawnSoFar));

  // A preview of another spread reuses the map picture already drawn for each layout.
  for (const spread of ['settlements', 'last-notes', 'headlands']) {
    const record = await selectCapture(spread);
    assert.equal(record.value.draws, 0, 'Switching to ' + spread + ' reuses the map picture without drawing: ' + JSON.stringify(record.value.details));
  }
  const beforeReturn = captures.records.length;
  await page.locator('.spread-thumb[data-spread="arriving"]').click();
  await layoutArtworkReady(page);
  await page.waitForTimeout(300);
  assert.equal(captures.records.length, beforeReturn, 'A cached batch is shown again without loading');

  // Changed map settings stay in the layout's cached picture: another spread's layouts borrow the map last drawn there
  // rather than drawing the new one in all of them. The old preview frame was reloaded page by page; the capture is one
  // fresh window, so it is read directly.
  const manifest = join(book, 'project.json');
  const project = JSON.parse(await readFile(manifest, 'utf8'));
  const spread = project.spreads.find(({ id }) => id === 'settlements');
  spread.elements ??= {};
  spread.elements.map = { params: { longitude: 10 } };
  await writeFile(manifest, JSON.stringify(project));
  await waitForProject(page, async (current) => current.id !== startup.id);
  // Let the selected spread's picker settle first: the direct capture below replaces its own batch in the main process.
  await layoutArtworkReady(page, { timeout: 60000 });
  const changed = await captureLayout('settlements');
  assert.equal(changed.value.draws, 0, 'Changed map settings borrow the last map drawn in each layout');
  const borrowed = changed.value.images.find(({ spread }) => spread === 'map');
  assert.ok(borrowed, 'The captured layouts include the map picture: ' + JSON.stringify(changed.value.images));
  // The cached copy is WebP, so its colour may be a step off.
  assert.ok([64, 96, 160].every((value, i) => Math.abs(borrowed.color[i] - value) <= 3),
    'The borrowed map is the one last drawn for the layout: ' + borrowed.color);

  // Changed code in the map file draws its pictures again: the picture cache scope follows the template file's hash.
  // The selected spread's picker asks for a fresh batch when the template hash changes; read that capture.
  const previous = await id();
  const fromCode = captures.records.length;
  await writeFile(mapFile, await readFile(mapFile, 'utf8') + '\n// Template changed\n');
  await waitForProject(page, async (current) => current.id !== previous);
  const changedCode = await captures.waitFor((record) => captures.records.indexOf(record) >= fromCode &&
    record.view === 'layouts' && record.spread === 'arriving');
  assert.equal(changedCode.value.draws, mapLayouts, 'Changed code in the map file draws its pictures again');

  // An actual map on page Y must survive editing a different page X in the sidebar's whole-book capture.
  const mapBook = JSON.parse(await readFile(manifest, 'utf8'));
  const water = mapBook.spreads.find(({ id }) => id === 'water');
  water.definition = 'map';
  delete water.split;
  // Use distinct inputs so an existing default map cannot satisfy the first thumbnail.
  water.elements = { map: { params: { longitude: 10 } } };
  const settings = page.locator('.document-settings');
  if (await settings.getAttribute('open') === null) await settings.locator('summary').click();
  const beforeMap = await id();
  await writeFile(manifest, JSON.stringify(mapBook));
  await waitForProject(page, async (current) => current.id !== beforeMap);
  const firstMap = await waterThumbnail();
  // Its colour is that of the new setting. This capture drew it, or found it as an earlier one of the same book left it.
  const drawn = firstMap.value.images.find(({ spread }) => spread === 'water');
  assert.ok(drawn && [0, 128, 64].every((value, i) => Math.abs(drawn.color[i] - value) <= 3), JSON.stringify(firstMap.value));

  // An edit on another page recaptures the sidebar, but the map is restored from the picture cache: nothing is drawn.
  if (await settings.getAttribute('open') === null) await settings.locator('summary').click();
  const beforeEdit = await id();
  await page.getByRole('checkbox', { name: 'Page numbers', exact: true }).uncheck();
  await waitForProject(page, async (current) => current.id !== beforeEdit);
  await layoutArtworkReady(page, { timeout: 60000 });
  await page.waitForTimeout(200);
  const unchanged = await waterThumbnail();
  assert.equal(unchanged.value.draws, 0, 'An edit on another page does not redraw the sidebar map: ' + JSON.stringify({
    firstMap: firstMap.value.details, replacement: unchanged.value.details }));
  const restored = unchanged.value.images.find(({ spread }) => spread === 'water');
  assert.ok(restored, 'The cached water page is in the replacement capture: ' + JSON.stringify(unchanged.value.images));
  assert.ok([0, 128, 64].every((value, i) => Math.abs(restored.color[i] - value) <= 3),
    'The sidebar map is restored, not blank: ' + restored.color);
  console.log('Picture cache passed: layout navigation, cached-batch reuse, map settings, template invalidation and sidebar stability through unrelated edits.');
} catch (error) { console.error('Picture requests:', pictures); throw error; }
finally { captures.stop(); await closeApp(app); await rm(work, { recursive: true, force: true }); }
