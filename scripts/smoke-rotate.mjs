import { closeApp, copySpreadStarter, exportAction, nextPresentation, popupAction, testBook } from './ui-actions.mjs';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { PDFDict, PDFDocument, PDFName, PDFNumber } from 'pdf-lib';
import { _electron } from 'playwright-core';

// #361: a placed photo turns and flips inside its box, from the crop toolbar's menu and with `[` and `]`. The book
// draws the turned rendition, the crop is measured on it, and the book is saved as format 5 while a photo is turned.
// Presentation and PDF export draw the turned picture too.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'rotate-'));
const project = join(work, 'Book.imageflow');
await copySpreadStarter(project);
const read = async () => JSON.parse(await readFile(join(project, 'project.json'), 'utf8'));
const hero = async () => (await read()).spreads.find(({ id }) => id === 'arriving').boxes.hero;

let app;
try {
  app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
    env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' }, timeout: 15000 });
  const w = await testBook(app, project, false);
  w.setDefaultTimeout(30000);
  const requested = [];
  app.context().on('request', (request) => { if (/\/(photo|proof-photo)\//.test(request.url())) requested.push(request.url()); });
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(1400, 900));
  const ready = 'iframe.canvas-live-frame[data-current][data-ready]';
  await w.locator(ready).waitFor();
  const image = () => w.frameLocator(ready).locator('[data-spread="arriving"] [data-box="hero"] > img');
  // The picture the book shows, once it has loaded: its address and natural shape.
  const shown = async (pattern) => {
    let last;
    for (let i = 0; i < 150; i++) {
      last = await image().evaluate(async (node) => {
        if (!node.getAttribute('src')) return { src: null };
        try { await node.decode(); } catch { return { src: node.getAttribute('src'), failed: true }; }
        return { src: node.getAttribute('src'), landscape: node.naturalWidth > node.naturalHeight, ppi: Number(node.parentElement.dataset.ppi) };
      }).catch(() => undefined);
      if (last?.src && !last.failed && pattern.test(last.src)) return last;
      await new Promise((resolve) => setTimeout(resolve, 200));
    }
    assert.fail('The book never showed ' + pattern + ': ' + JSON.stringify(last));
  };
  const saved = async (check) => {
    for (let i = 0; i < 100; i++) {
      const box = await hero();
      if (check(box)) return box;
      await new Promise((resolve) => setTimeout(resolve, 100));
    }
    assert.fail('Not saved: ' + JSON.stringify(await hero()));
  };

  await w.locator('.spread-thumb[data-spread="arriving"]').click();
  const upright = await shown(/\/render\/(?:photos\/[\w-]+\/\d+-[0-9a-f]{64}\/|[\w-]+\/)photo\/segla$/);
  const before = await read();
  assert.ok(before.schemaVersion < 5);

  await w.locator('.inspector').getByRole('button', { name: 'Edit Main photo', exact: true }).click();
  const editor = w.locator('.crop-editor .crop-window');
  await editor.waitFor();
  const overlay = () => editor.locator('img').evaluate(async (node) => { await node.decode(); return { src: node.getAttribute('src'), landscape: node.naturalWidth > node.naturalHeight }; });
  assert.equal((await overlay()).landscape, upright.landscape);

  // `]` turns the photo to the right: one saved edit, and the crop editor and the book show the turned picture.
  // Canvas keys apply when no control has focus, as after clicking the photo itself.
  await w.evaluate(() => document.activeElement?.blur());
  await w.keyboard.press(']');
  assert.equal((await saved((box) => box.rotation === 90)).mirror, undefined);
  assert.equal((await read()).schemaVersion, 5, 'a turned photo makes the book format 5');
  const right = await shown(/\/turned\/90\/photo\/[\w-]+$/);
  assert.equal(right.landscape, !upright.landscape, 'the turned picture has the other shape');
  assert.ok(right.ppi > 0);
  await w.waitForFunction(() => /\/turned\/90\/photo\//.test(document.querySelector('.crop-editor .crop-window img')?.getAttribute('src') ?? ''));
  assert.equal((await overlay()).landscape, !upright.landscape);

  // The menu flips what is on screen; a crop made on the turned picture is kept through a flip.
  await popupAction(app, w, w.locator('.crop-toolbar .crop-more .action-menu-trigger'), 'Flip Horizontally');
  assert.equal((await saved((box) => box.mirror === true)).rotation, 270);
  await shown(/\/turned\/270m\/photo\/[\w-]+$/);
  await popupAction(app, w, w.locator('.crop-toolbar .crop-more .action-menu-trigger'), 'Flip Horizontally');
  await saved((box) => box.rotation === 90 && box.mirror === undefined);
  const menu = await popupAction(app, w, w.locator('.crop-toolbar .crop-more .action-menu-trigger'), 'Rotate Left');
  await saved((box) => box.rotation === undefined && box.mirror === undefined);
  // The menu shows the brackets beside the two turns, and leaves the keys to the page.
  assert.deepEqual(['Rotate Left', 'Rotate Right', 'Flip Horizontally'].map((label) => { const item = menu.find((item) => item.label === label); return [item.accelerator ?? null, !!item.accelerator && item.registerAccelerator]; }),
    [['[', false], [']', false], [null, false]]);
  assert.equal((await read()).schemaVersion, before.schemaVersion, 'turned back, the book is its earlier format again');
  const back = await shown(/\/render\/(?:photos\/[\w-]+\/\d+-[0-9a-f]{64}\/|[\w-]+\/)photo\/segla$/);
  assert.equal(back.landscape, upright.landscape);
  assert.equal(back.ppi, upright.ppi, 'the crop is the first one again');

  // `[` turns left.
  await w.evaluate(() => document.activeElement?.blur());
  await w.keyboard.press('[');
  await saved((box) => box.rotation === 270);
  const status = await w.frameLocator(ready).locator('body').evaluate(() => window.imageflowRenderStatus);
  assert.deepEqual(status.errors.filter(({ code }) => /^photo-(decode|render)/.test(code ?? '')), [], 'the turned photo loads');
  await shown(/\/turned\/270\/photo\/[\w-]+$/);
  // With Command, Control or Option the zoom and arrow keys are not the photo's: the crop stays, and the key is left
  // for the View menu's Zoom In (⌘+, ⌘=) and Zoom Out (⌘−), which see only keys the page does not handle.
  await w.evaluate(() => {
    document.activeElement?.blur();
    window.__passed = [];
    document.addEventListener('keydown', (event) => { if (!['Meta', 'Control', 'Alt', 'Shift'].includes(event.key) && !event.defaultPrevented) window.__passed.push(event.key); });
  });
  const crop = () => w.evaluate(() => [document.querySelector('.crop-zoom').textContent, document.querySelector('.crop-window img').style.left, document.querySelector('.crop-window img').style.top].join(' '));
  const unzoomed = await crop();
  for (const key of ['Meta+=', 'Meta+Shift+=', 'Meta+-', 'Control+=', 'Alt+=', 'Meta+ArrowRight', 'Alt+ArrowDown', 'Control+ArrowLeft']) await w.keyboard.press(key);
  assert.equal(await crop(), unzoomed, 'keys with Command, Control or Option leave the crop alone');
  assert.equal(await w.evaluate(() => window.__passed.length), 8, 'and are left for the menu: ' + await w.evaluate(() => window.__passed.join(' ')));
  // Plain keys still zoom and move the photo, Shift in larger steps, and are the photo's alone.
  await w.keyboard.press('=');
  await w.waitForFunction(() => document.querySelector('.crop-zoom').textContent === '1.1×');
  const zoomed = await crop();
  await w.keyboard.press('Shift+ArrowRight');
  assert.notEqual(await crop(), zoomed, 'Shift with an arrow key moves the photo');
  assert.equal(await w.evaluate(() => window.__passed.length), 8);
  assert.equal(await w.locator('.crop-toolbar').getByRole('button', { name: 'Zoom in', exact: true }).getAttribute('title'), 'Zoom In (+)');
  assert.equal(await w.locator('.crop-toolbar').getByRole('button', { name: 'Zoom out', exact: true }).getAttribute('title'), 'Zoom Out (−)');
  await w.locator('.crop-toolbar').getByRole('button', { name: 'Reset Crop', exact: true }).click();
  await w.waitForFunction((unzoomed) => [document.querySelector('.crop-zoom').textContent, document.querySelector('.crop-window img').style.left, document.querySelector('.crop-window img').style.top].join(' ') === unzoomed, unzoomed);
  // Quit is refused while a photo is selected (finishQuit), so the selection ends first. The app then quits at once:
  // no turned rendition is left running.
  await w.keyboard.press('Escape');
  await w.waitForFunction(() => !document.querySelector('.crop-editor'));

  // Presentation shows the turned picture, at a size made for the screen.
  const opened = nextPresentation(app);
  await w.getByRole('button', { name: 'Presentation', exact: true }).click();
  const viewer = await opened;
  await viewer.waitForURL('imageflow://editor/presentation');
  const present = '.book-frame-present[data-current][data-ready]';
  await viewer.locator(present).waitFor({ timeout: 30000 });
  const presented = viewer.frameLocator(present).locator('.if-present-crop:visible [data-box="hero"] > img[src]');
  await presented.waitFor();
  const proof = await presented.evaluate(async (node) => { await node.decode(); return { src: node.getAttribute('src'), landscape: node.naturalWidth > node.naturalHeight }; });
  assert.match(proof.src, /\/turned\/270\/proof-photo\/[\w-]+\/\d+$/);
  assert.equal(proof.landscape, !upright.landscape, 'the presentation shows the turned picture');
  const ended = viewer.waitForEvent('close');
  await viewer.keyboard.press('Escape').catch(() => {});
  await ended;

  // PDF export loads the turned picture at print size and embeds it in its turned shape.
  const output = join(work, 'book.pdf');
  await app.evaluate(({ dialog }, filePath) => {
    dialog.showSaveDialog = async () => ({ canceled: false, filePath });
    dialog.showMessageBox = async () => ({ response: 1 });
  }, output);
  requested.length = 0;
  await exportAction(w);
  await w.waitForFunction(() => document.querySelector('.status-error') ||
    document.querySelector('.status')?.textContent?.startsWith('PDF saved'), null, { timeout: 120000 });
  assert.match(await w.locator('.status').textContent(), /^PDF saved\./);
  assert.ok(requested.some((url) => /\/turned\/270\/photo\/[\w-]+(\/\d+)?$/.test(url)), 'export asked for the turned picture: ' + requested.join(' '));
  const pdf = await PDFDocument.load(await readFile(output));
  const shapes = pdf.context.enumerateIndirectObjects().flatMap(([, object]) => {
    const dict = object.dict ?? (object instanceof PDFDict ? object : undefined);
    if (dict?.get(PDFName.of('Subtype')) !== PDFName.of('Image')) return [];
    const width = dict.lookupMaybe(PDFName.of('Width'), PDFNumber)?.asNumber(), height = dict.lookupMaybe(PDFName.of('Height'), PDFNumber)?.asNumber();
    return width && height ? [{ width, height }] : [];
  });
  const size = await w.evaluate(async (src) => { const image = new Image(); image.src = src; await image.decode(); return image.naturalWidth / image.naturalHeight; }, upright.src);
  assert.ok(shapes.some(({ width, height }) => Math.abs(width / height - 1 / size) < 0.02), 'the PDF holds the picture in its turned shape: ' + JSON.stringify(shapes));

  const closing = Date.now();
  await closeApp(app);
  app = undefined;
  assert.ok(Date.now() - closing < 10000, 'the app quits after turning photos');
  console.log('Rotate smoke passed');
} finally {
  if (app) await closeApp(app).catch(() => {});
  await rm(work, { recursive: true, force: true });
}
