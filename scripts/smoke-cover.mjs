import assert from 'node:assert/strict';
import { copyFile, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import electron from 'electron';
import { PDFDocument } from 'pdf-lib';
import { _electron } from 'playwright-core';
import { copySample } from '../desktop/sample-book.mjs';
import { bookShows, closeApp, describeBookFrames, menuAction, popupAction, reloadBook, testBook, undoBook, waitForProject } from './ui-actions.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'cover-'));
const folder = join(work, 'Cover.imageflow');
const projectFile = join(folder, 'project.json');
const readProject = async () => JSON.parse(await readFile(projectFile, 'utf8'));
const ready = '.canvas iframe.book-frame-book[data-current][data-ready]';
// The Cover view draws the cover as a sheet of the canvas, from a frame of its own.
// The book view draws the cover as its first sheet: the cover is that sheet of the book frame.
const coverReady = ready;
const onCover = (frame, selector) => frame.frameLocator(ready).locator('[data-spread=".cover"] ' + selector);
const coverLabel = (text) => '.sheet-label[data-canvas-spread=".cover"]:has-text("' + text + '")';
const points = (mm) => Math.round(mm * 72 / 25.4 * 100) / 100;
let app, client, window;
let failed = false;

try {
  await copySample(join(root, 'sample/starter'), folder);
  const project = await readProject();
  const page = (id, definition) => ({ id, definition, params: {}, boxes: {}, elements: {} });
  project.spreads = [page('start', 'title'), ...Array.from({ length: 15 }, (_, i) => page('spread-' + i, 'panorama')),
    page('end', 'credits')];
  await writeFile(projectFile, JSON.stringify(project));
  const templateFile = join(folder, 'template/index.tsx');
  const template = await readFile(templateFile, 'utf8');
  const withCoverLimit = template.replace('blurbJacket: blurb.coverFormat }',
    'blurbJacket: { ...blurb.coverFormat, output: { ...blurb.coverFormat.output, maxFileSize: 1024 } } }');
  assert.notEqual(withCoverLimit, template);
  // A cover element with an editor of its own, which reads the book (context.book) as a spread's editors do.
  const withBadge = withCoverLimit.replace("boxes: { hero: box.photo('Cover photo') },",
    `boxes: { hero: box.photo('Cover photo') },
      elements: { badge: { label: 'Badge', parameters: { badge: p.string({ label: 'Badge text', default: 'New' }) },
        editor: { label: 'Edit badge', parameters: ['badge'], component: ({ values, set, commit, context }) =>
          <form onSubmit={(event) => { event.preventDefault(); commit(); }}>
            <input aria-label="Badge text" value={String(values.badge)} onChange={(event) => set({ badge: event.target.value })} />
            <output aria-label="Book pages">{context.book.pageCount}</output><button type="submit">Save badge</button>
          </form> } } },`).replace('render: ({ cover, document, geometry: g, PhotoBox, Text }) => {', 'render: ({ cover, document, geometry: g, PhotoBox, Text, Element, elements }) => {')
    .replace('<PhotoBox id="hero" rect={picture} />', `<PhotoBox id="hero" rect={picture} />
            <Element id="badge" rect={{ x: picture.x + 4, y: picture.y + picture.height - 16, width: 40, height: 12 }}
              style={{ background: '#fff', fontSize: '12pt' }}>{String(elements.badge.params.badge)}</Element>`);
  assert.ok(withBadge.includes('id="badge"') && withBadge.includes('Edit badge'));
  await writeFile(templateFile, withBadge);
  app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
    env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
  window = await testBook(app, folder);
  await window.locator(ready).waitFor();

  const connection = await window.evaluate(() => window.imageflow.mcpSettings(true));
  client = new Client({ name: 'Cover smoke', version: '1' });
  await client.connect(new StdioClientTransport({ ...connection.value.launch, stderr: 'pipe' }));
  async function call(name, args = {}, error = false) {
    const result = await client.callTool({ name, arguments: args }, { timeout: 110000 });
    const data = result.structuredContent ?? JSON.parse(result.content.find(item => item.type === 'text').text);
    assert.equal(!!result.isError, error, JSON.stringify(data));
    return { data, result };
  }
  const handle = (await call('list_books')).data.projects.find((item) => item.folder === folder).project;
  const plain = (await call('check_book', { project: handle })).data;
  assert.equal(plain.render.cover, undefined);
  assert.ok(plain.diagnostics.every(({ location }) => !location?.cover));

  // The cover is the book's first sheet, in the canvas and the thumbnails; selecting it shows it in the Inspector.
  await window.locator(coverLabel('623 × 316 mm')).waitFor();
  // A book without a cover yet is not wrong: the cover's place is a strip that offers to choose a layout, with no finding.
  const coverStrip = await window.locator('.sheet-label[data-canvas-spread=".cover"]').evaluate((label) => {
    const frame = document.querySelector('.canvas iframe.book-frame-book[data-current][data-ready]').getBoundingClientRect();
    return { width: parseFloat(label.style.width), frame: frame.width };
  });
  const placeHeight = await window.frameLocator(coverReady).locator('[data-spread=".cover"]').evaluate((node) => node.getBoundingClientRect().height / node.getBoundingClientRect().width);
  assert.ok(placeHeight < .1, 'a cover without a layout holds a strip, not a blank sheet');
  assert.ok(coverStrip.width > coverStrip.frame * .8);
  assert.equal(await window.locator('.cover-thumb .issue-dot, .sheet-label[data-canvas-spread=".cover"] .issue-dot').count(), 0);
  await window.getByRole('button', { name: 'Choose a cover layout', exact: true }).click();
  await window.locator('.cover-thumb[aria-pressed="true"]').waitFor();
  // The arrows step off the cover onto the first spread, and back.
  await window.locator('.canvas').focus();
  await window.keyboard.press('ArrowDown');
  await window.locator('.spread-thumb[data-spread="start"][aria-current="page"]').waitFor();
  await window.keyboard.press('ArrowUp');
  await window.locator('.cover-thumb[aria-pressed="true"]').waitFor();
  // The same in the spread list, and from the cover the first spread follows, not the one after the spread selected before.
  await window.locator('.spread-thumb[data-spread="spread-3"]').click();
  await window.locator('.cover-thumb').click();
  await window.locator('.cover-thumb[aria-pressed="true"]').waitFor();
  // With the cover selected no spread is: the Spreads bar's buttons for the selected spread rest, as the Book menu's do.
  for (const name of ['Add', 'Duplicate', 'Move spread up', 'Move spread down', 'Delete']) {
    assert.equal(await window.locator('.spread-bar').getByRole('button', { name, exact: true }).isDisabled(), true, name + ' while the cover is selected');
  }
  await window.keyboard.press('ArrowDown');
  await window.locator('.spread-thumb[data-spread="start"][aria-current="page"]').waitFor();
  assert.equal(await window.evaluate(() => document.activeElement?.dataset.spread), 'start');
  await window.keyboard.press('ArrowUp');
  await window.locator('.cover-thumb[aria-pressed="true"]').waitFor();
  assert.equal(await window.evaluate(() => document.activeElement?.dataset.spread), '.cover');
  // The cover's frame fills the canvas width; boxes are measured in the window from the frame's rectangle.
  const inWindow = async (selector) => {
    const iframe = window.locator(coverReady);
    const box = await iframe.contentFrame().locator('[data-spread=".cover"] ' + selector).evaluate((node) => { const { x, y, width, height } = node.getBoundingClientRect(); return { x, y, width, height }; });
    const frame = await iframe.evaluate((node) => { const { x, y, width } = node.getBoundingClientRect(); return { x, y, scale: width / node.clientWidth }; });
    return { x: frame.x + box.x * frame.scale, y: frame.y + box.y * frame.scale, width: box.width * frame.scale, height: box.height * frame.scale };
  };
  // Coordinates measured before a smooth reveal finishes do not stay over the same element.
  // The reveal starts a moment after the selection, so the position must hold for longer than that (about 320 ms).
  const settleCanvasScroll = async () => {
    let previous, stable = 0;
    for (let wait = Date.now(); stable < 8;) {
      const current = await window.locator('.canvas').evaluate((canvas) => ({ top: canvas.scrollTop, left: canvas.scrollLeft }));
      stable = previous && current.top === previous.top && current.left === previous.left ? stable + 1 : 0;
      previous = current;
      if (Date.now() - wait > 10000) throw new Error('The canvas did not stop scrolling.');
      await new Promise((resolve) => setTimeout(resolve, 40));
    }
  };
  // The cover's title is typed on the cover, as a page's heading is: the Inspector leaves settings the page edits to it.
  async function typeOnCover(text) {
    await window.locator(coverReady).waitFor();
    const title = await inWindow('[data-edit="title"]');
    await window.mouse.click(title.x + title.width / 2, title.y + title.height / 2);
    const typing = window.frameLocator('.inline-text-editor iframe').getByRole('textbox');
    await typing.waitFor();
    await window.locator('.inline-text-editor.showing').waitFor();
    await typing.press('ControlOrMeta+a');
    await typing.pressSequentially(text);
    await window.getByRole('button', { name: 'Done', exact: true }).click();
    await window.locator('.inline-text-editor').waitFor({ state: 'detached' });
    for (let wait = Date.now(); (await readProject()).cover.params.title !== text; await new Promise((resolve) => setTimeout(resolve, 100))) {
      if (Date.now() - wait > 20000) throw new Error('The title typed on the cover was not saved.');
    }
    await onCover(window, '[data-edit="title"]').filter({ hasText: text }).waitFor();
  }
  // The Inspector shows the cover as it shows a spread: its layouts as previews, and what is on it.
  const layouts = window.getByRole('radiogroup', { name: 'Layout', exact: true });
  await window.locator('.layout-picker.placed').waitFor();
  // A layout dragged onto the cover is chosen for it, as one dragged onto a spread is.
  const waitCover = async (matches, message) => {
    for (let wait = Date.now(); !matches((await readProject()).cover); await new Promise((resolve) => setTimeout(resolve, 100))) {
      if (Date.now() - wait > 20000) throw new Error(message);
    }
  };
  const sheet = await inWindow('.if-cover-sheet');
  await window.evaluate(({ x, y }) => {
    const data = new DataTransfer();
    data.setData('application/x-imageflow-layout', 'wrapPhoto');
    for (const type of ['dragover', 'drop']) document.querySelector('.canvas').dispatchEvent(new DragEvent(type, { bubbles: true, cancelable: true, clientX: x, clientY: y, dataTransfer: data }));
  }, { x: sheet.x + sheet.width / 2, y: sheet.y + sheet.height / 2 });
  await waitCover((cover) => cover?.definition === 'wrapPhoto', 'The layout dropped on the cover was not chosen.');
  await undoBook(window, 'undo', false);
  await waitCover((cover) => cover === undefined, 'Undo did not take the cover layout back.');
  await window.getByRole('button', { name: 'Choose a cover layout', exact: true }).waitFor();
  await window.locator(coverReady).waitFor();
  // The book frame paints the canvas backdrop itself so a replacement occludes the retiring frame atomically (no double
  // drop shadows or cover-placeholder flash), and a retiring frame hides an unset cover placeholder too (for thumbs).
  const canvasBg = await window.locator('.canvas').evaluate((node) => getComputedStyle(node).backgroundColor);
  const frameCheck = await window.frameLocator(coverReady).locator('.if-cover-sheet.if-cover-unset').evaluate((node) => {
    const bodyBg = getComputedStyle(document.body).backgroundColor;
    document.documentElement.classList.add('if-retiring');
    const retiringVisibility = getComputedStyle(node).visibility;
    document.documentElement.classList.remove('if-retiring');
    return { bodyBg, retiringVisibility };
  });
  assert.equal(frameCheck.bodyBg, canvasBg, 'book frame paints the canvas backdrop');
  assert.equal(frameCheck.retiringVisibility, 'hidden', 'retiring frame hides the unset cover placeholder');
  await layouts.getByRole('radio', { name: 'Photo wrap', exact: true }).click();
  await onCover(window, '[data-box="hero"]').waitFor();
  await layouts.getByRole('radio', { name: 'Photo wrap', exact: true, checked: true }).waitFor();
  const contents = window.locator('.inspector .spread-contents');
  await contents.getByRole('button', { name: 'Edit Cover title', exact: true }).waitFor();
  await contents.getByRole('button', { name: 'Edit Cover photo', exact: true }).waitFor();
  await window.evaluate(() => {
    const sheet = document.querySelector('.canvas-artwork');
    const transitions = [];
    const observer = new MutationObserver(() => {
      const pending = sheet.querySelector('iframe.book-frame-book[data-current]:not([data-ready])');
      if (!pending) return;
      const shown = sheet.querySelector('iframe.book-frame-book[data-ready]:not(.book-frame-pending)');
      transitions.push(!!shown && getComputedStyle(shown).visibility === 'visible');
    });
    observer.observe(sheet, { childList: true, subtree: true, attributes: true });
    window.coverTransitions = () => { observer.disconnect(); return transitions; };
  });
  await typeOnCover('A physical cover');
  const transitions = await window.evaluate(() => window.coverTransitions());
  assert.ok(transitions.length > 0 && transitions.every(Boolean), 'A ready cover stays visible while the replacement loads.');
  assert.equal((await readProject()).schemaVersion, 3);
  assert.equal((await readProject()).cover.params.title, 'A physical cover');
  await window.locator('.book-check-toggle').click();
  await window.locator('.book-check-heading').filter({ hasText: 'This cover' }).waitFor();
  await window.locator('.book-check-panel .has-current').filter({ hasText: 'Empty photo box' }).locator('.bc-thumb.issue-current').waitFor();
  await window.locator('.book-check-list:not(.book-check-stale)').waitFor();
  await window.keyboard.press('Escape');
  // View > Show Cover takes the cover's sheet off the canvas and out of the spread list, and the book remembers it. The
  // cover's findings stay in the Book check, and going to one shows the cover again.
  const hiddenCovers = () => window.evaluate(() => JSON.parse(localStorage.getItem('imageflow.canvas-cover-hidden.v1') ?? '[]').length);
  await menuAction(app, 'Show Cover');
  await window.locator('.cover-thumb').waitFor({ state: 'detached' });
  await window.locator('.sheet-label[data-canvas-spread=".cover"]').waitFor({ state: 'detached' });
  assert.equal(await hiddenCovers(), 1);
  await window.locator('.book-check-toggle').click();
  await window.locator('.book-check-list:not(.book-check-stale)').waitFor();
  const onHiddenCover = window.locator('.book-check-panel .bc-row').filter({ hasText: 'Empty photo box' }).locator('.bc-thumb, .bc-place').filter({ hasText: 'Cover' });
  await window.locator('.book-check-panel .bc-row').filter({ hasText: 'Empty photo box' }).locator('.bc-head').click();
  await onHiddenCover.first().click();
  await window.locator('.cover-thumb[aria-pressed="true"]').waitFor();
  await window.locator(coverLabel('623 × 316 mm')).waitFor();
  assert.equal(await hiddenCovers(), 0);
  // Going back to the frame kept beneath must also work during its reorder animation (A → B → A).
  await menuAction(app, 'Show Cover');
  await window.locator('.cover-thumb').waitFor({ state: 'detached' });
  await menuAction(app, 'Show Cover');
  await window.locator(coverLabel('623 × 316 mm')).waitFor();
  await window.locator('.cover-thumb').click();
  await window.locator('.cover-thumb[aria-pressed="true"]').waitFor();
  await window.keyboard.press('Escape');
  await window.locator(coverReady).waitFor();
  const photos = JSON.parse(await readFile(join(folder, 'photos.json'), 'utf8'));
  const photo = Object.keys(photos)[0];
  await contents.getByRole('button', { name: 'Edit Cover photo', exact: true }).click();
  await window.getByRole('combobox', { name: 'Choose photo for Cover photo' }).selectOption(photo);
  await window.getByRole('combobox', { name: 'Replace photo in Cover photo' }).waitFor();
  await window.keyboard.press('Escape');
  await onCover(window, '[data-box="hero"] img').waitFor();
  assert.equal((await readProject()).cover.boxes.hero.photo, photo);
  // A photo dragged from the sidebar onto a cover box goes into that box, as on the pages (F-048).
  const hero = await inWindow('[data-box="hero"]');
  const dragOnCover = (type, id, x, y) => window.evaluate(({ type, id, x, y }) => {
    const data = new DataTransfer();
    data.setData('application/x-imageflow-photo', id);
    return !document.querySelector('.canvas').dispatchEvent(new DragEvent(type, { bubbles: true, cancelable: true, clientX: x, clientY: y, dataTransfer: data }));
  }, { type, id, x, y });
  const dropOnCover = async (id, x, y) => { await dragOnCover('dragover', id, x, y); await dragOnCover('drop', id, x, y); };
  const other = Object.keys(photos).find((id) => id !== photo);
  assert.equal(await dragOnCover('dragover', other, hero.x + hero.width / 2, hero.y + hero.height / 2), true);
  await window.locator('.box-highlight[data-canvas-spread=".cover"]').waitFor();
  await dragOnCover('drop', other, hero.x + hero.width / 2, hero.y + hero.height / 2);
  await window.waitForFunction(() => !document.querySelector('.box-highlight[data-canvas-spread=".cover"]'));
  for (let wait = Date.now(); (await readProject()).cover.boxes.hero.photo !== other; await new Promise((resolve) => setTimeout(resolve, 100))) {
    if (Date.now() - wait > 20000) throw new Error('The photo dropped on the cover was not placed.');
  }
  // Dropping the first photo back restores the cover for the steps below; drops wait while the book saves.
  for (let wait = Date.now(); (await readProject()).cover.boxes.hero.photo !== photo; await new Promise((resolve) => setTimeout(resolve, 250))) {
    if (Date.now() - wait > 20000) throw new Error('The second photo dropped on the cover was not placed.');
    await dropOnCover(photo, hero.x + hero.width / 2, hero.y + hero.height / 2);
  }
  // The manifest reaches disk before the renderer adopts the save and displays its revision. With queued saves, an
  // intermediate revision is not enough: the current project must hold the restored photo, and its frame must be shown.
  await waitForProject(window, (current) => current.project.cover?.boxes.hero.photo === photo);
  await bookShows(window);
  await menuAction(app, 'Show Guides');
  // The menu command reaches the editor asynchronously, and the drops above may still be redrawing the cover.
  await window.locator('.cover-guides .gutter-guide').nth(1).waitFor({ state: 'attached' });
  assert.equal(await window.locator('.cover-guides .gutter-guide').count(), 2);
  await menuAction(app, 'Show Guides');

  // The canvas edits the cover as it edits a spread: its title is typed on the cover, its photo is selected to crop,
  // and the canvas zooms.
  await typeOnCover('Typed on the cover');
  const photoBox = await inWindow('[data-box="hero"]');
  await window.mouse.click(photoBox.x + photoBox.width / 2, photoBox.y + photoBox.height / 2);
  await window.locator('.crop-editor .crop-window').waitFor();
  await window.keyboard.press('Escape');
  await window.locator('.crop-editor').waitFor({ state: 'detached' });
  const fitted = (await inWindow('[data-box="hero"]')).width;
  await window.getByRole('button', { name: 'Zoom book in', exact: true }).click();
  for (let wait = Date.now(); (await inWindow('[data-box="hero"]')).width <= fitted * 1.1; await new Promise((resolve) => setTimeout(resolve, 100))) {
    if (Date.now() - wait > 10000) throw new Error('The canvas did not zoom the cover.');
  }
  await window.getByRole('button', { name: 'Return to Fit', exact: true }).click();
  await typeOnCover('A physical cover');

  // What acts on a sheet acts on the cover. Pointing at its photo in the Inspector outlines the box on the cover.
  await contents.getByRole('button', { name: 'Edit Cover photo', exact: true }).hover();
  await window.locator('.box-highlight[data-canvas-spread=".cover"]').waitFor();
  await window.mouse.move(1, 1);
  await window.waitForFunction(() => !document.querySelector('.box-highlight[data-canvas-spread=".cover"]'));
  // Choose Photo File… in the box's menu imports a file into the cover's box: here a copy of a photo the book holds,
  // which the import recognises and places. Replace Photo… is the photo bar's, and picks among the book's photos.
  const replacement = join(work, 'replacement.jpg');
  await copyFile(join(folder, photos[other].path), replacement);
  await app.evaluate(({ dialog }, filePaths) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths }); }, [replacement]);
  const canvasBox = await window.locator('.canvas').boundingBox();
  const heroAt = async () => { const box = await inWindow('[data-box="hero"]'); return { x: box.x + box.width / 2, y: box.y + box.height / 2 }; };
  let at = await heroAt();
  const boxMenu = await popupAction(app, window, window.locator('.canvas'), 'Choose Photo File…', { button: 'right', position: { x: at.x - canvasBox.x, y: at.y - canvasBox.y } });
  assert.ok(!boxMenu.some(({ label }) => label === 'Replace Photo…'), JSON.stringify(boxMenu));
  await waitCover((cover) => cover.boxes.hero.photo === other, 'The file chosen with Choose Photo File… was not placed on the cover.');
  await window.locator(coverReady).waitFor();
  // A source selected in Assets takes the Inspector; a click on the cover selects the cover again, and opens nothing.
  // Show in Assets shows the photo in the strip whatever its filter: Unused, which hides a placed photo, is cleared.
  await window.locator('.sources-bar .photo-filter-trigger').click();
  await window.getByRole('dialog', { name: 'Filter photos' }).getByRole('radio', { name: 'Unused' }).click();
  await window.locator('.source-photo[data-id="' + other + '"]').waitFor({ state: 'detached' });
  await window.keyboard.press('Escape');
  await window.getByRole('dialog', { name: 'Filter photos' }).waitFor({ state: 'detached' });
  await popupAction(app, window, contents.getByRole('button', { name: 'Edit Cover photo', exact: true }), 'Show in Assets', { button: 'right' });
  await contents.waitFor({ state: 'detached' });
  await window.locator('.source-photo[data-id="' + other + '"][aria-selected="true"]').waitFor();
  assert.equal(await window.locator('.sources-bar').getByRole('button', { name: /^Remove filter/ }).count(), 0);
  at = await heroAt();
  await window.mouse.click(at.x, at.y);
  await contents.getByRole('button', { name: 'Edit Cover photo', exact: true }).waitFor();
  assert.equal(await window.locator('.crop-editor').count(), 0);
  for (let wait = Date.now(); (await readProject()).cover.boxes.hero.photo !== photo; await new Promise((resolve) => setTimeout(resolve, 250))) {
    if (Date.now() - wait > 20000) throw new Error('The first photo dropped back on the cover was not placed.');
    await dropOnCover(photo, at.x, at.y);
  }
  await waitForProject(window, (current) => current.project.cover?.boxes.hero.photo === photo);
  await bookShows(window);
  // A spread's thumbnail selects the spread, the cover's the cover again: one selected sheet.
  await window.locator('.spread-thumb').first().click();
  await window.locator('.cover-thumb[aria-pressed="false"]').waitFor();
  await window.locator('.cover-thumb').click();
  await contents.getByRole('button', { name: 'Edit Cover photo', exact: true }).waitFor();

  // An element with an editor of its own opens it from the cover, with the cover's context, and saves to the cover.
  await settleCanvasScroll();
  const badge = await inWindow('[data-element="badge"]');
  await window.mouse.click(badge.x + badge.width / 2, badge.y + badge.height / 2);
  const badgeEditor = window.frameLocator('.element-editor iframe');
  await badgeEditor.getByLabel('Badge text').waitFor();
  assert.ok(Number(await badgeEditor.getByLabel('Book pages').textContent()) > 0, 'the editor reads the book');
  await badgeEditor.getByLabel('Badge text').fill('Signed');
  await badgeEditor.getByRole('button', { name: 'Save badge' }).click();
  await waitCover((cover) => cover.elements.badge?.params.badge === 'Signed', 'The cover element\'s editor did not save.');
  await window.locator('.element-editor').waitFor({ state: 'detached' }).catch(async () => {
    await window.locator('.element-editor').getByRole('button', { name: 'Close', exact: true }).click();
    await window.locator('.element-editor').waitFor({ state: 'detached' });
  });
  await onCover(window, '[data-element="badge"]').filter({ hasText: 'Signed' }).waitFor();

  let destination = 0;
  async function exportPdf(name, pageCount, width, height, trimWidth, trimHeight, expectCoverLimit = false) {
    const filePath = join(work, 'proof-' + destination++ + '.pdf');
    await app.evaluate(({ dialog }, filePath) => {
      globalThis.coverExportDetails = [];
      dialog.showSaveDialog = async () => ({ canceled: false, filePath });
      dialog.showMessageBox = async (_, options) => {
        globalThis.coverExportDetails.push(options.detail ?? '');
        return { response: 1 };
      };
    }, filePath);
    // A name clicks the export icon, which exports the shown view; a function exports another way, such as the menu.
    if (typeof name === 'function') await name(); else await window.getByRole('button', { name, exact: true }).click();
    await window.waitForFunction(() => document.querySelector('.status-bar .status')?.textContent.includes('PDF saved.'));
    // The status may still say so from the export before: this one has saved once its file is there.
    for (let wait = Date.now(); !await readFile(filePath).then(() => true, () => false); await new Promise((resolve) => setTimeout(resolve, 100))) {
      if (Date.now() - wait > 60000) throw new Error('No PDF was saved at ' + filePath);
    }
    await window.waitForFunction(() => document.querySelector('.status-bar .status')?.textContent.includes('PDF saved.'));
    assert.equal((await app.evaluate(() => globalThis.coverExportDetails)).some((detail) => /the format allows 0 MB/.test(detail)), expectCoverLimit);
    const pdf = await PDFDocument.load(await readFile(filePath));
    assert.equal(pdf.getPageCount(), pageCount);
    const first = pdf.getPage(0);
    for (const box of [first.getMediaBox(), first.getBleedBox()]) {
      assert.equal(Math.round(box.width * 100) / 100, width);
      assert.equal(Math.round(box.height * 100) / 100, height);
    }
    assert.equal(Math.round(first.getTrimBox().width * 100) / 100, trimWidth);
    assert.equal(Math.round(first.getTrimBox().height * 100) / 100, trimHeight);
  }
  await exportPdf('Export Cover PDF…', 1, points(623), points(316), points(603), points(296));

  const sources = async () => (await call('inspect_book', { project: handle, view: 'sources' })).data.items;
  assert.ok((await sources()).find(({ id }) => id === photo).usage.some(({ cover }) => cover));
  const interior = (await call('check_book', { project: handle, preview: { target: { spread: 'start' }, maxEdge: 256 } })).data;
  assert.equal(interior.render.cover, undefined);
  assert.ok(interior.diagnostics.every(({ location }) => !location?.cover));
  const checked = (await call('check_book', { project: handle, cover: true })).data;
  assert.equal(checked.render.cover.status, 'ready');
  assert.equal(checked.render.counts.units, 0);
  const context = (await call('get_authoring_context', { project: handle })).data;
  assert.ok(context.template.coverFormats.blurbJacket);
  const operations = [{ op: 'insert_spread', after: 'spread-14', definition: 'panorama', ref: 'more' }];
  const draft = (await call('check_book', { project: handle, expectedRevision: context.revision, draft: { operations },
    preview: { target: { cover: true, box: 'hero' }, maxEdge: 256 }, inspect: { cover: true, box: 'hero' } })).data;
  assert.equal(draft.image.cover, true, JSON.stringify(draft));
  assert.equal(draft.image.interiorPages, 34);
  assert.equal(draft.image.previewPages, 28);
  assert.equal(draft.render.inspection.items[0].cover, true);
  assert.equal((await readProject()).spreads.length, 17);
  const synthetic = (await call('check_book', { project: handle,
    fixtures: { cover: { layout: 'wrapPhoto', format: 'blurbJacket', pages: 51 }, cases: ['empty'] } })).data;
  assert.equal(synthetic.fixtures.cover.interiorPages, 51);
  assert.equal(synthetic.fixtures.coverage.rendered, 1);
  assert.ok(synthetic.fixtures.diagnostics.some(({ code }) => code === 'cover-page-count'));
  assert.equal((await readProject()).cover.params.title, 'A physical cover');

  const commit = async (operations, key) => {
    const current = (await call('inspect_book', { project: handle, view: 'summary' })).data;
    const result = (await call('apply_book_changes', { project: handle, expectedRevision: current.revision,
      idempotencyKey: key, label: 'Cover smoke ' + key, operations })).data;
    assert.equal(result.committed, true, JSON.stringify(result));
    return result;
  };
  await commit([...operations, { op: 'insert_spread', after: '$more', definition: 'panorama' }], 'whitewall-36');
  await window.locator(coverLabel('624.5 × 316 mm')).waitFor();
  await window.locator('.spread-thumb').first().click();
  await exportPdf('Export Content PDF…', 36, points(293), points(296), points(290), points(290));
  // The menu beside the export icon exports the other PDF, whichever sheet is selected.
  await exportPdf(() => popupAction(app, window, window.locator('.export-menu .action-menu-trigger'), 'Export Cover PDF…'),
    1, points(624.5), points(316), points(604.5), points(296));
  await window.locator('.cover-thumb').click();

  const blurb = await commit([{ op: 'select_format', format: 'blurbJacket' },
    ...Array.from({ length: 7 }, () => ({ op: 'insert_spread', after: 'spread-14', definition: 'panorama' })),
    { op: 'set_parameter', scope: 'cover', key: 'backFlapText', value: 'Back flap proof' },
    { op: 'set_parameter', scope: 'cover', key: 'frontFlapText', value: 'Front flap proof' },
    { op: 'set_crop', cover: true, box: 'hero', centerX: .5, centerY: .5, zoom: 1.25 }], 'blurb-50');
  assert.equal(blurb.affectedCover, true);
  const getCover = async () => (await call('inspect_book', { project: handle, view: 'cover' })).data.cover;
  const at50 = await getCover();
  assert.equal(at50.interiorPages, 50);
  assert.equal(at50.artwork.boxes.hero.crops.wrapPhoto.zoom, 1.25);
  assert.equal(points(at50.geometry.regions.backFlap.width), 284);
  await onCover(window, '[data-edit="frontFlapText"]').filter({ hasText: 'Front flap proof' }).waitFor();
  await commit(operations, 'blurb-52');
  const at52 = await getCover();
  assert.equal(at52.interiorPages, 52);
  assert.equal(points(at52.geometry.regions.frontFlap.width), 280);
  await window.locator(coverReady).waitFor();
  await exportPdf('Export Cover PDF…', 1, 2377, 882, 2359, 864, true);

  await commit([{ op: 'select_format', format: 'landscape' }], 'landscape');
  await window.locator('.cover-thumb').waitFor({ state: 'detached' });
  await window.getByRole('button', { name: 'Export PDF…', exact: true }).waitFor();
  assert.equal((await readProject()).cover.params.title, 'A physical cover');
  const retained = await getCover();
  assert.equal(retained.status, 'unavailable');
  assert.equal(retained.artwork.params.title, 'A physical cover');
  assert.ok((await sources()).find(({ id }) => id === photo).usage.every(({ cover }) => !cover));
  await undoBook(window);
  await window.locator('.cover-thumb').click();
  await onCover(window, '[data-edit="title"]').filter({ hasText: 'A physical cover' }).waitFor();

  // Without a rendered book neither PDF can be exported: the export menu's two items rest with the Export button.
  const exportItems = async () => (await popupAction(app, window, window.locator('.export-menu .action-menu-trigger'), ''))
    .filter(({ label }) => label.startsWith('Export')).map(({ label, enabled }) => [label, enabled]);
  assert.deepEqual(await exportItems(), [['Export Content PDF…', true], ['Export Cover PDF…', true]]);
  await writeFile(templateFile, withBadge + '\nthis is not a template');
  await window.evaluate(() => window.imageflow.openProject('reload')).catch(() => undefined);
  await window.locator('.preview-state, .preview-message').waitFor();
  assert.equal(await window.locator('.export-button').isDisabled(), true);
  assert.deepEqual(await exportItems(), [['Export Content PDF…', false], ['Export Cover PDF…', false]]);
  await writeFile(templateFile, withBadge);
  await reloadBook(window);
  await window.locator(coverReady).waitFor();
  await window.waitForFunction(() => !document.querySelector('.preview-state, .preview-message'));

  const calendar = join(work, 'Calendar.imageflow');
  await copySample(join(root, 'sample/calendar'), calendar);
  const calendarWindow = await testBook(app, calendar);
  await calendarWindow.locator(ready).waitFor();
  assert.equal(await calendarWindow.locator('.cover-thumb').count(), 0);
  const calendarProject = (await call('list_books')).data.projects.find((item) => item.folder === calendar).project;
  const unavailable = await call('check_book', { project: calendarProject, preview: { target: { cover: true } } }, true);
  assert.equal(unavailable.data.error.code, 'COVER_UNAVAILABLE', JSON.stringify(unavailable.data));
  console.log('Cover editing, PDF geometry, MCP draft and saved edits, format switching, Undo, and calendar opt-out passed.');
} catch (error) {
  failed = true;
  if (window && !window.isClosed()) {
    await window.screenshot({ path: join(work, 'failure.png') }).catch(() => {});
    const state = await Promise.all([
      describeBookFrames(window).catch((failure) => ({ unavailable: String(failure) })),
      window.evaluate(async () => ({
        current: await window.imageflow.currentProject(),
        coverHidden: localStorage.getItem('imageflow.canvas-cover-hidden.v1'),
        labels: [...document.querySelectorAll('.sheet-label')].map((node) => ({ spread: node.dataset.canvasSpread, text: node.textContent })),
        editors: [...document.querySelectorAll('.element-editor, .crop-editor, .edit-popover')].map((node) => ({ className: node.className, text: node.textContent, html: node.outerHTML.slice(0, 2000) })),
        canvasScroll: { top: document.querySelector('.canvas')?.scrollTop, left: document.querySelector('.canvas')?.scrollLeft },
        notice: document.querySelector('.status-bar')?.textContent,
      })).catch((failure) => ({ unavailable: String(failure) })),
    ]);
    await writeFile(join(work, 'failure.json'), JSON.stringify({ error: String(error), state }, null, 2));
  }
  console.error('Cover smoke failure artifacts:', work);
  throw error;
} finally {
  await client?.close();
  if (app) await closeApp(app);
  if (!failed) await rm(work, { recursive: true, force: true });
}
