import { closeApp, copySpreadStarter, popupAction, testBook } from './ui-actions.mjs';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';

// #361: a placed photo turns and flips inside its box, from the crop toolbar's menu and with `[` and `]`. The book
// draws the turned rendition, the crop is measured on it, and the book is saved as format 5 while a photo is turned.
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
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(1400, 900));
  const ready = 'iframe.book-frame-book[data-current][data-ready]';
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
  const upright = await shown(/\/render\/[\w-]+\/photo\/[\w-]+$/);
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
  await popupAction(app, w, w.locator('.crop-toolbar .crop-more .action-menu-trigger'), 'Flip horizontally');
  assert.equal((await saved((box) => box.mirror === true)).rotation, 270);
  await shown(/\/turned\/270m\/photo\/[\w-]+$/);
  await popupAction(app, w, w.locator('.crop-toolbar .crop-more .action-menu-trigger'), 'Flip horizontally');
  await saved((box) => box.rotation === 90 && box.mirror === undefined);
  await popupAction(app, w, w.locator('.crop-toolbar .crop-more .action-menu-trigger'), 'Rotate left');
  await saved((box) => box.rotation === undefined && box.mirror === undefined);
  assert.equal((await read()).schemaVersion, before.schemaVersion, 'turned back, the book is its earlier format again');
  const back = await shown(/\/render\/[\w-]+\/photo\/[\w-]+$/);
  assert.equal(back.landscape, upright.landscape);
  assert.equal(back.ppi, upright.ppi, 'the crop is the first one again');

  // `[` turns left.
  await w.evaluate(() => document.activeElement?.blur());
  await w.keyboard.press('[');
  await saved((box) => box.rotation === 270);
  const status = await w.frameLocator(ready).locator('body').evaluate(() => window.imageflowRenderStatus);
  assert.deepEqual(status.errors.filter(({ code }) => /^photo-(decode|render)/.test(code ?? '')), [], 'the turned photo loads');
  await shown(/\/turned\/270\/photo\/[\w-]+$/);
  console.log('Rotate smoke passed');
} finally {
  if (app) await closeApp(app).catch(() => {});
  await rm(work, { recursive: true, force: true });
}
