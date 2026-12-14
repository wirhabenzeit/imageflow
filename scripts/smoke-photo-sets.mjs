import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { PDFDocument } from 'pdf-lib';
import sharp from 'sharp';
import { copySample } from '../desktop/sample-book.mjs';
import { closeApp, layoutArtworkReady, exportAction, pickLayout, testBook, undoBook } from './ui-actions.mjs';

// Photo sets in the real app (issue 423), on the starter's Day by day layouts: a spread switched to the layout, photos
// dropped on its target and on an item, one added by an agent, one removed and two reordered on the page, the page and
// spread variants switched back and forth, the book reopened and exported.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'photo-sets-'));
const folder = join(work, 'Sets.imageflow');
const spreadId = 'headlands';
const ready = 'iframe.canvas-live-frame[data-current][data-ready]';
let app, client;
const launch = () => _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  await copySample(join(root, 'sample/starter'), folder);
  // Six phone photos over two days, with capture times in their EXIF, registered as the sample's photos are.
  const taken = { 'day-a1': '2026:03:14 08:05:00', 'day-a2': '2026:03:14 12:40:00', 'day-a3': '2026:03:14 18:20:00',
    'day-b1': '2026:03:15 07:55:00', 'day-b2': '2026:03:15 10:30:00', 'day-b3': '2026:03:15 16:45:00' };
  const index = JSON.parse(await readFile(join(folder, 'photos.json'), 'utf8'));
  for (const [i, [id, time]] of Object.entries(taken).entries()) {
    const [width, height] = i % 2 ? [600, 800] : [900, 600];
    await sharp({ create: { width, height, channels: 3, background: { r: 40 + i * 30, g: 120, b: 200 - i * 20 } } })
      .jpeg().withExif({ IFD2: { DateTimeOriginal: time } }).toFile(join(folder, 'photos', id + '.jpg'));
    index[id] = { path: 'photos/' + id + '.jpg', title: 'Phone ' + id };
  }
  // One more photo on each of 27 further days, for a spread with more days than it has room for.
  const crowd = Array.from({ length: 27 }, (_, i) => 'crowd-' + String(i + 1).padStart(2, '0'));
  for (const [i, id] of crowd.entries()) {
    await sharp({ create: { width: 300, height: 200, channels: 3, background: { r: 200, g: 60 + i * 5, b: 90 } } })
      .jpeg().withExif({ IFD2: { DateTimeOriginal: '2026:04:' + String(i + 1).padStart(2, '0') + ' 09:15:00' } }).toFile(join(folder, 'photos', id + '.jpg'));
    index[id] = { path: 'photos/' + id + '.jpg', title: 'Crowd ' + id };
  }
  await writeFile(join(folder, 'photos.json'), JSON.stringify(index, null, 2) + '\n');
  const readBook = async () => JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
  const sheetOf = (book) => book.spreads.find(({ id }) => id === spreadId);

  app = await launch();
  let w = await testBook(app, folder);
  const errors = [];
  w.on('pageerror', (error) => errors.push(error.message));
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find((window) => window.webContents.getURL() === 'imageflow://editor/')?.setContentSize(1440, 1000));
  await w.locator(ready).waitFor({ state: 'attached' });
  let frame = w.frameLocator(ready);
  const inspector = () => w.getByRole('complementary', { name: 'Inspector', exact: true });
  const status = () => frame.locator('body').evaluate(() => window.imageflowRenderStatus);
  const rerendered = async (action) => {
    const before = await w.locator(ready).getAttribute('data-revision');
    await action();
    await w.waitForFunction((before) => {
      const frame = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
      return frame && frame.getAttribute('data-revision') !== before;
    }, before);
  };
  // The saved book once it meets `check`: saves follow the edit.
  const saved = async (check, message) => {
    for (const until = Date.now() + 20000; Date.now() < until; await new Promise((resolve) => setTimeout(resolve, 100))) {
      const book = await readBook();
      if (check(book)) return book;
    }
    throw new Error(message + ': ' + JSON.stringify(sheetOf(await readBook())));
  };
  const clean = async () => {
    const current = await status();
    assert.equal(current.state, 'ready', JSON.stringify(current));
    assert.deepEqual(current.errors, []);
    // The spread under test raises nothing (the layout's text fits and no saved state is reported); the sample's own
    // warnings elsewhere are not this script's.
    assert.deepEqual(current.warnings.filter(({ spread }) => spread === spreadId), []);
  };
  const box = async (selector) => {
    await w.locator('.sheet-label[data-canvas-spread="' + spreadId + '"]').scrollIntoViewIfNeeded();
    const rect = await frame.locator('[data-spread="' + spreadId + '"] ' + selector).first().boundingBox();
    assert.ok(rect, selector);
    return rect;
  };
  // Photos dragged from the Assets strip, dropped on the canvas as the strip's own drag does.
  const drop = async (ids, rect) => {
    const event = await w.evaluateHandle((ids) => {
      const data = new DataTransfer();
      data.setData('application/x-imageflow-photo', ids[0]);
      data.setData('application/x-imageflow-photos', JSON.stringify(ids));
      return data;
    }, ids);
    const at = { dataTransfer: event, clientX: rect.x + rect.width / 2, clientY: rect.y + rect.height / 2 };
    await w.locator('.canvas').dispatchEvent('dragover', at);
    await w.locator('.canvas').dispatchEvent('drop', at);
    await event.dispose();
  };
  const items = (state) => state?.sets?.days ?? [];

  // Switch the panorama spread to Day by day: its photo is set aside, and the empty set offers its target.
  await w.locator('.spread-thumb[data-spread="' + spreadId + '"]').click();
  const choice = inspector().getByRole('radio', { name: 'Day by day', exact: true });
  await choice.waitFor();
  await pickLayout(w, choice);
  let book = await saved((book) => sheetOf(book).definition === 'dayByDay', 'The spread switched to Day by day');
  assert.equal(sheetOf(book).sets, undefined, 'an empty set stores no entry');
  assert.equal(book.schemaVersion, 2, 'a book without set items keeps its format');
  await frame.locator('[data-spread="' + spreadId + '"] [data-set-target="days"]').waitFor();
  await clean();
  // The layout picker draws the candidates, the set included, without errors.
  await layoutArtworkReady(w);
  assert.ok(await choice.locator('img').evaluate(image => image.naturalWidth > 0));

  // Three photos dropped on the target join the set in order; one dropped on an item is added, never replacing it.
  await rerendered(() => box('[data-set-target="days"]').then((rect) => drop(['day-b2', 'day-a1', 'day-a3'], rect)));
  book = await saved((book) => items(sheetOf(book)).length === 3, 'Three dropped photos joined the set');
  const first = items(sheetOf(book));
  assert.deepEqual(first.map((key) => sheetOf(book).boxes[key].photo), ['day-b2', 'day-a1', 'day-a3']);
  assert.ok(first.every((key) => /^days-[0-9a-z]{8}$/.test(key)), first.join());
  const onItem = first[0];
  await rerendered(() => box('[data-box="' + onItem + '"]').then((rect) => drop(['day-b1'], rect)));
  book = await saved((book) => items(sheetOf(book)).length === 4, 'A photo dropped on an item joined the set');
  assert.equal(sheetOf(book).boxes[onItem].photo, 'day-b2', 'the item it landed on keeps its photo');
  assert.equal(sheetOf(book).boxes[items(sheetOf(book))[3]].photo, 'day-b1');
  // One Undo takes the drop back, and Redo brings the same item back.
  const dropped = items(sheetOf(book));
  await undoBook(w);
  await saved((book) => items(sheetOf(book)).length === 3, 'Undo took the drop back');
  await undoBook(w, 'redo');
  book = await saved((book) => items(sheetOf(book)).length === 4, 'Redo brought the drop back');
  assert.deepEqual(items(sheetOf(book)), dropped);

  // An agent adds one more through MCP, as add_set_items.
  const connection = await w.evaluate(() => window.imageflow.mcpSettings(true));
  client = new Client({ name: 'Photo set smoke', version: '1' });
  await client.connect(new StdioClientTransport({ ...connection.value.launch, stderr: 'pipe' }));
  const call = async (name, args = {}) => {
    const response = await client.callTool({ name, arguments: args }, { timeout: 110000 });
    const data = response.structuredContent ?? JSON.parse(response.content.find((item) => item.type === 'text').text);
    assert.ok(!response.isError, JSON.stringify(data));
    return data;
  };
  const project = (await call('list_books')).projects.find((item) => item.folder === folder).project;
  const context = await call('get_authoring_context', { project });
  const added = await call('apply_book_changes', { project, expectedRevision: context.revision, idempotencyKey: 'add', label: 'Add a photo',
    operations: [{ op: 'add_set_items', spread: spreadId, box: 'days', sources: ['day-a2'] }] });
  assert.equal(added.committed, true);
  book = await saved((book) => items(sheetOf(book)).length === 5, 'The agent’s photo joined the set');
  const inspected = await call('inspect_book', { project, view: 'spreads', spread: spreadId });
  assert.deepEqual(inspected.items[0].photoSets?.map(({ set, items }) => [set, items.length]), [['days', 5]], JSON.stringify(inspected.items[0]));

  // Saved as book format 7: the order in `sets`, each item a photo box state of its own.
  assert.equal(book.schemaVersion, 7);
  const sheet = sheetOf(book);
  assert.deepEqual(Object.keys(sheet.sets), ['days']);
  for (const key of sheet.sets.days) assert.match(sheet.boxes[key].photo, /^day-/);
  assert.equal(sheet.boxes.hero.photo, 'shore', 'the panorama photo stays with the spread, set aside');
  // Rendered by capture time, one row per day, with the time under each photo.
  const labels = frame.locator('[data-spread="' + spreadId + '"] .day-label');
  for (const until = Date.now() + 20000; await labels.count() !== 2 && Date.now() < until;) await new Promise((resolve) => setTimeout(resolve, 200));
  assert.deepEqual(await labels.locator('.day-number').allTextContents(), ['14', '15']);
  assert.deepEqual(await labels.locator('.day-weekday').allTextContents(), ['Saturday', 'Sunday']);
  assert.deepEqual(await frame.locator('[data-spread="' + spreadId + '"] .day-time').allTextContents(), ['08:05', '12:40', '18:20', '07:55', '10:30']);
  assert.equal(await frame.locator('[data-spread="' + spreadId + '"] [data-set="days"]').count(), 5);
  await clean();
  // The Inspector lists the set as one row with its count, which expands to its items.
  const row = inspector().getByRole('button', { name: 'Photos, 5 photos', exact: true });
  await row.click();
  await inspector().getByRole('button', { name: 'Edit Photos 5', exact: true }).waitFor();
  assert.equal(await inspector().locator('.set-items > li').count(), 5);
  await row.click();
  console.log('Drops on the target and on an item, an agent’s add, format 7, the day rows and the Inspector row passed.');

  // Remove Photo on an item removes the item; the others close up.
  const removed = sheet.sets.days[1];
  const removedRect = await box('[data-box="' + removed + '"]');
  await app.evaluate(({ Menu }) => {
    globalThis.popupItems = [];
    Menu.prototype.popup = function ({ callback }) {
      globalThis.popupItems = this.items.map(({ label }) => label);
      const item = this.items.find((item) => item.label === 'Remove Photo');
      if (!item?.enabled) throw new Error('Unavailable popup action: Remove Photo');
      item.click(item);
      callback?.();
    };
  });
  await rerendered(() => w.mouse.click(removedRect.x + removedRect.width / 2, removedRect.y + removedRect.height / 2, { button: 'right' }));
  book = await saved((book) => items(sheetOf(book)).length === 4, 'Remove Photo removed the item');
  assert.equal(sheetOf(book).boxes[removed], undefined, 'no empty item stays behind');
  assert.deepEqual(items(sheetOf(book)), sheet.sets.days.filter((key) => key !== removed));
  await clean();

  // Dragging an item onto another of the set swaps their places in the order; each keeps its photo.
  await w.keyboard.press('Escape');
  const order = items(sheetOf(book));
  const [a, b] = [order[0], order[2]];
  const dragItem = async (item, onto) => {
    const from = await box('[data-box="' + item + '"]'), to = await box('[data-box="' + onto + '"]');
    await rerendered(async () => {
      await w.mouse.move(from.x + from.width / 2, from.y + from.height / 2);
      await w.mouse.down();
      for (let step = 1; step <= 10; step++) await w.mouse.move(from.x + from.width / 2 + (to.x - from.x) * step / 10, from.y + from.height / 2 + (to.y - from.y) * step / 10);
      await w.mouse.move(to.x + to.width / 2, to.y + to.height / 2);
      await w.mouse.up();
    });
  };
  await dragItem(a, b);
  book = await saved((book) => items(sheetOf(book))[0] === b, 'Dragging an item onto another reordered the set');
  assert.deepEqual(items(sheetOf(book)), [b, order[1], a, order[3]]);
  assert.equal(sheetOf(book).boxes[a].photo, sheet.boxes[a].photo);
  assert.equal(sheetOf(book).boxes[b].photo, sheet.boxes[b].photo);
  const kept = { order: items(sheetOf(book)), boxes: Object.fromEntries(items(sheetOf(book)).map((key) => [key, sheetOf(book).boxes[key]])) };
  await clean();
  console.log('Remove Photo and the same-set reorder passed.');

  // The page variant on the left page takes the set; switching back to the spread brings the same items, in order.
  await w.keyboard.press('Escape');
  const sheetRect = await box('.if-sheet');
  await w.mouse.click(sheetRect.x + sheetRect.width * .2, sheetRect.y + 5);
  const days = inspector().getByRole('radio', { name: 'Days', exact: true });
  await days.waitFor();
  await pickLayout(w, days);
  book = await saved((book) => sheetOf(book).split && sheetOf(book).pages?.left?.definition === 'dayByDayPage', 'The left page switched to Days');
  assert.deepEqual(items(sheetOf(book).pages.left), kept.order);
  for (const key of kept.order) assert.deepEqual(sheetOf(book).pages.left.boxes[key], kept.boxes[key]);
  assert.equal(await frame.locator('[data-spread="' + spreadId + '"] [data-if-page="left"] [data-set="days"]').count(), 4);
  await clean();
  // On the page, a drag within the set reorders it too: the editor reads a page as a copy of its state, and two copies
  // once passed for two states, which swapped the photos instead (#426).
  await w.keyboard.press('Escape');
  const [c, d] = [kept.order[1], kept.order[3]];
  await dragItem(c, d);
  book = await saved((book) => items(sheetOf(book).pages.left)[1] === d, 'Dragging an item onto another reordered the set on the page');
  kept.order = [kept.order[0], d, kept.order[2], c];
  assert.deepEqual(items(sheetOf(book).pages.left), kept.order);
  for (const key of kept.order) assert.deepEqual(sheetOf(book).pages.left.boxes[key], kept.boxes[key]);
  await clean();
  await w.keyboard.press('Escape');
  await w.mouse.click(sheetRect.x + sheetRect.width * .2, sheetRect.y + 5);
  await pickLayout(w, inspector().getByRole('radio', { name: 'Day by day', exact: true }));
  book = await saved((book) => !sheetOf(book).split && sheetOf(book).definition === 'dayByDay' && items(sheetOf(book)).length === 4, 'The spread switched back to Day by day');
  assert.deepEqual(items(sheetOf(book)), kept.order);
  for (const key of kept.order) assert.deepEqual(sheetOf(book).boxes[key], kept.boxes[key]);
  await clean();
  // A layout without the set keeps it, as one Set aside entry, and gives it back.
  await pickLayout(w, inspector().getByRole('radio', { name: 'Panorama', exact: true }));
  book = await saved((book) => sheetOf(book).definition === 'panorama', 'The spread switched to Panorama');
  assert.deepEqual(items(sheetOf(book)), kept.order);
  assert.equal(await inspector().getByText(/^Set aside/).textContent(), 'Set aside · 4 photos');
  await inspector().locator('details.kept-content summary').click();
  assert.equal(await inspector().locator('.kept-item').filter({ hasText: 'Photos · 4' }).count(), 1);
  await clean();
  await pickLayout(w, inspector().getByRole('radio', { name: 'Day by day', exact: true }));
  book = await saved((book) => sheetOf(book).definition === 'dayByDay', 'The spread switched back to Day by day again');
  assert.deepEqual(items(sheetOf(book)), kept.order);
  assert.equal(await frame.locator('[data-spread="' + spreadId + '"] [data-set="days"]').count(), 4);
  await clean();
  console.log('Switching between the page and spread variants, and to a layout without the set, kept the items.');

  // A full set over more days than a page has room for still draws every photo with an area: 29 days, and one day
  // with 31 photos. The layout says the rows are very small and raises nothing else, no text over another.
  // The frame is the app's own document in another origin: its items are counted through the frame, until they are there.
  const drawn = async (count) => {
    const shown = () => frame.locator('[data-spread="' + spreadId + '"] [data-set="days"]').count();
    for (const until = Date.now() + 30000; await shown() !== count; await new Promise((resolve) => setTimeout(resolve, 100))) {
      if (Date.now() > until) throw new Error('The spread draws ' + await shown() + ' of ' + count + ' items: ' + JSON.stringify(await status()).slice(0, 1500));
    }
  };
  const change = async (key, label, operations) => assert.equal((await call('apply_book_changes', { project,
    expectedRevision: (await call('get_authoring_context', { project })).revision, idempotencyKey: key, label, operations })).committed, true);
  // First many photos on one of two days: the row narrows its gaps, and photos too narrow for a time have none under
  // them, so nothing is reported.
  await change('dense', 'Fill one day', [{ op: 'add_set_items', spread: spreadId, box: 'days', sources: Array(25).fill('day-a1') }]);
  await saved((book) => items(sheetOf(book)).length === 29, 'The agent filled one day');
  await drawn(29);
  await clean();
  await change('crowd', 'Crowd the set', [{ op: 'add_set_items', spread: spreadId, box: 'days', sources: [...crowd, ...Array(4).fill('day-a1')] }]);
  book = await saved((book) => items(sheetOf(book)).length === 60, 'The agent filled the set');
  await drawn(60);
  const crowded = await status();
  assert.equal(crowded.state, 'ready', JSON.stringify(crowded));
  assert.deepEqual(crowded.errors, []);
  assert.deepEqual(crowded.warnings.filter(({ spread }) => spread === spreadId).map(({ code }) => code), ['template:days-crowded'], JSON.stringify(crowded.warnings.filter(({ spread }) => spread === spreadId)));
  const sizes = await frame.locator('[data-spread="' + spreadId + '"] [data-set="days"]').evaluateAll((nodes) => nodes.map((node) => { const { width, height } = node.getBoundingClientRect(); return Math.min(width, height); }));
  assert.ok(sizes.every((size) => size > 1), JSON.stringify(sizes));
  await change('uncrowd', 'Remove the crowd', items(sheetOf(book)).filter((key) => !kept.order.includes(key)).map((item) => ({ op: 'remove_set_item', spread: spreadId, box: 'days', item })));
  book = await saved((book) => items(sheetOf(book)).length === 4, 'The agent removed the crowd');
  assert.deepEqual(items(sheetOf(book)), kept.order);
  await drawn(4);
  await clean();
  console.log('A crowded set drew every photo and said its rows are very small.');

  // Reopened, the book shows the same set; it exports without errors.
  const before = await readFile(join(folder, 'project.json'), 'utf8');
  await client.close();
  client = undefined;
  await closeApp(app);
  app = await launch();
  w = await testBook(app, folder);
  w.on('pageerror', (error) => errors.push(error.message));
  await w.locator(ready).waitFor({ state: 'attached' });
  await w.locator('.spread-thumb[data-spread="' + spreadId + '"]').click();
  await w.locator('iframe.canvas-live-frame[data-spread="' + spreadId + '"][data-current][data-ready]').waitFor({ state: 'attached' });
  frame = w.frameLocator(ready);
  await clean();
  assert.equal(await frame.locator('[data-spread="' + spreadId + '"] [data-set="days"]').count(), 4);
  assert.equal(await readFile(join(folder, 'project.json'), 'utf8'), before, 'reopening changes nothing');
  const pdfPath = join(work, 'Sets.pdf');
  await app.evaluate(({ dialog }, filePath) => { dialog.showSaveDialog = async () => ({ canceled: false, filePath }); }, pdfPath);
  await exportAction(w);
  await w.waitForFunction(() => document.querySelector('.status-error') || (document.querySelector('.status')?.textContent ?? '').startsWith('PDF saved'), null, { timeout: 180000 });
  assert.match(await w.locator('.status').textContent(), /^PDF saved/);
  assert.equal((await PDFDocument.load(await readFile(pdfPath))).getPageCount(), 32);
  assert.deepEqual(errors, []);
  console.log('Photo sets passed: drops, an agent’s add, format 7, removal, reorder, page/spread switches, reopen and a 32-page PDF.');
} finally {
  await client?.close();
  if (app) await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
