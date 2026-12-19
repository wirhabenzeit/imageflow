import { checkCompositionKeys, closeApp, copySpreadStarter, layoutArtworkReady, menuAction, popupAction, testBook } from './ui-actions.mjs';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';

// Layout switching (#22): a spread keeps one state for all its layouts; the layout picks what is shown.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'layouts-'));
const project = join(work, 'Book.imageflow');
const read = async () => JSON.parse(await readFile(join(project, 'project.json'), 'utf8'));
const settlements = async () => (await read()).spreads.find(({ id }) => id === 'settlements');
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' } });
try {
  // This regression deliberately exercises the original full-spread designs. Copy the complete frozen book,
  // including its template, so simplifying the shipped starter cannot change this test's layout contract.
  await copySpreadStarter(project);
  const w = await testBook(app, project);
  w.setDefaultTimeout(20000);
  // Layout artwork is captured through IPC. Keep a gate in the main process so the next capture can be held
  // deterministically, as the frames it replaced once were.
  await app.evaluate(({ ipcMain }, channel) => {
    const original = ipcMain._invokeHandlers.get(channel);
    if (!original) throw new Error('No layout artwork handler');
    globalThis.__layoutGate = null;
    globalThis.__layoutCalls = 0;
    ipcMain.removeHandler(channel);
    ipcMain.handle(channel, async (...args) => {
      globalThis.__layoutCalls++;
      const gate = globalThis.__layoutGate;
      if (gate) {
        globalThis.__layoutStarted();
        await gate;
      }
      const result = await original(...args);
      // Corrupt one tile of the held batch. The Inspector must discard the entire batch and retry.
      if (gate && result?.artwork?.length) result.artwork[0].bytes = new Uint8Array([0]);
      return result;
    });
  }, 'document:layout-artwork');
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(1400, 900));
  await app.evaluate(({ dialog }, filePath) => { dialog.showSaveDialog = async () => ({ canceled: false, filePath }); }, project);
  const frame = w.frameLocator('iframe.canvas-live-frame[data-current]');
  // data-current marks the newest frame, which may still be loading after a change; read only a rendered one.
  const status = async () => {
    await w.waitForSelector('iframe.canvas-live-frame[data-current][data-ready]', { state: 'attached', timeout: 30000 });
    return frame.locator('body').evaluate(() => window.imageflowRenderStatus);
  };
  const statusLine = () => w.locator('.status').textContent();
  // Runs a change and waits for the book frame that renders its result.
  const rerendered = async (change) => {
    const old = await w.evaluate(() => document.querySelector('iframe.canvas-live-frame[data-current]')?.getAttribute('data-revision') ?? null);
    await change();
    await w.waitForFunction((url) => {
      const current = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
      return current && current.getAttribute('data-revision') !== url;
    }, old, { timeout: 30000 });
  };
  const button = (name) => w.getByRole('button', { name, exact: true });
  const picker = w.getByRole('radiogroup', { name: 'Layout', exact: true });
  const layout = (name) => picker.getByRole('radio', { name, exact: true });
  // The sidebar lists the spread's boxes; each opens its editor on the page. A placed photo is selected, with its
  // photo choice, Remove and crop values in the crop toolbar.
  const ready = () => w.waitForSelector('iframe.canvas-live-frame[data-current][data-ready]');
  const openBox = async (label) => {
    await ready();
    await w.locator('.inspector').getByRole('button', { name: 'Edit ' + label, exact: true }).click();
    await w.locator('.crop-editor, .edit-popover').first().waitFor();
  };
  const closeBox = async () => {
    if (await w.locator('.crop-action-panel').count()) await w.keyboard.press('Escape');
    await w.keyboard.press('Escape');
    await w.waitForFunction(() => !document.querySelector('.crop-editor, .edit-popover'));
  };
  const setCrop = async (box, values) => {
    await openBox(box);
    const toolbar = w.locator('.crop-toolbar');
    await popupAction(app, w, toolbar.locator('.crop-more .action-menu-trigger'), 'Crop Values…');
    const panel = toolbar.getByRole('dialog', { name: 'Crop values' });
    await checkCompositionKeys(panel.getByRole('spinbutton').first());
    for (const [label, value] of Object.entries(values)) {
      await rerendered(async () => {
        await toolbar.getByRole('spinbutton', { name: label, exact: true }).fill(String(value));
        await toolbar.getByRole('spinbutton', { name: label, exact: true }).press('Enter');
      });
    }
    await w.keyboard.press('Escape');
    await panel.waitFor({ state: 'detached' });
    assert.ok(await toolbar.locator('.crop-more .action-menu-trigger').evaluate((node) => node === document.activeElement), 'Escape restores photo actions');
    await closeBox();
  };
  const kept = () => w.locator('.inspector').getByText(/^Set aside/).textContent();

  await w.locator('iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  const layoutReady = async (spread) => {
    // The picker names the spread it draws; wait until it has moved on to this one, then for its capture.
    await w.waitForFunction((spread) => {
      const selected = document.querySelector('.spread-thumb[data-spread="' + CSS.escape(spread) + '"][aria-current="page"]');
      const picker = document.querySelector('.layout-picker.artwork-grid[data-spread="' + CSS.escape(spread) + '"]');
      return !!selected && !!picker && !picker.hasAttribute('aria-busy');
    }, spread);
    await layoutArtworkReady(w);
  };
  const pickerHasNoOverlap = () => picker.getByRole('radio').evaluateAll((items) => {
    const bounds = items.map((item) => item.getBoundingClientRect());
    return bounds.every((a, i) => bounds.slice(i + 1).every((b) =>
      Math.min(a.right, b.right) - Math.max(a.left, b.left) <= 1 || Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top) <= 1));
  });
  await w.locator('.spread-thumb[data-spread="details"]').click();
  await layoutReady('details');
  await w.locator('.spread-thumb[data-spread="closing"]').click();
  await layoutReady('closing');
  await picker.evaluate(grid => {
    window.__layoutImages = new Map([...grid.querySelectorAll('.layout-option')].map(option =>
      [option.getAttribute('aria-label'), option.querySelector('img')]));
  });
  // Hold the next layout capture so the transition is checked even on a fast computer.
  await app.evaluate(() => {
    globalThis.__layoutStartedPromise = new Promise(resolve => { globalThis.__layoutStarted = resolve; });
    globalThis.__layoutGate = new Promise(resolve => { globalThis.__releaseLayouts = resolve; });
  });
  await w.locator('.spread-thumb[data-spread="last-notes"]').click();
  await w.waitForFunction(() => {
    const grid = document.querySelector('.layout-picker[aria-busy="true"]');
    return grid?.getAttribute('data-spread') === 'last-notes';
  });
  const measurePicker = () => picker.evaluate((grid) => {
    const round = (value) => Math.round(value * 100) / 100;
    const boxes = [...grid.querySelectorAll('.layout-option')].map((node) => {
      const box = node.getBoundingClientRect();
      return [box.x, box.y, box.width, box.height].map(round);
    });
    return { height: round(grid.getBoundingClientRect().height), opacity: getComputedStyle(grid).opacity, boxes,
      spread: grid.getAttribute('data-spread'), revision: grid.getAttribute('data-revision'),
      choices: boxes.length, placeholders: grid.querySelectorAll('.artwork-preview').length,
      pictures: grid.querySelectorAll('.artwork-preview-image').length,
      painted: [...grid.querySelectorAll('.artwork-preview-image')].every((image) => image.complete && image.naturalWidth > 0) };
  });
  const pendingLayout = await measurePicker();
  await w.screenshot({ path: join(root, '.build', 'layout-picker-transition.png') });
  assert.equal(await pickerHasNoOverlap(), true, 'Layout labels must not overlap while the next preview is pending.');
  assert.equal(await picker.getAttribute('aria-busy'), 'true');
  assert.equal(await picker.getByRole('radio').evaluateAll((items) => items.every((item) => item.disabled)), true);
  assert.equal(await picker.getByRole('radio').evaluateAll((items) => items.every((item) => getComputedStyle(item).opacity === '1')), true,
    'Retained layout choices do not fade while new previews are pending');
  assert.equal(pendingLayout.spread, 'last-notes');
  assert.equal(pendingLayout.revision, null, 'A pending capture does not claim the new spread\'s revision');
  assert.equal(pendingLayout.opacity, '1', 'The layout picker stays fully opaque while its artwork is pending');
  assert.equal(pendingLayout.placeholders, pendingLayout.choices, 'Every pending choice reserves its artwork area');
  assert.ok(pendingLayout.pictures > 0, 'The grid does not blink empty on page changes');
  assert.ok(await picker.evaluate(grid => [...grid.querySelectorAll('.layout-option')].every(option => {
    const before = window.__layoutImages.get(option.getAttribute('aria-label'));
    return !before || option.querySelector('img') === before;
  })), 'Matching layout images stay mounted while the new page loads');
  assert.equal(await picker.locator('.artwork-preview').evaluateAll((nodes) => nodes.every((node) => getComputedStyle(node).opacity === '1')), true,
    'Pending artwork placeholders stay fully opaque');
  assert.equal(pendingLayout.painted, true, 'Retained artwork stays painted while the next capture is pending');
  assert.equal(await w.locator('iframe.book-frame-layouts').count(), 0, 'Layout previews are host artwork, not iframes');
  const callsBeforeRetry = await app.evaluate(async () => {
    await globalThis.__layoutStartedPromise;
    return globalThis.__layoutCalls;
  });
  await app.evaluate(() => { const release = globalThis.__releaseLayouts; globalThis.__layoutGate = null; release?.(); });
  await layoutReady('last-notes');
  assert.equal(await app.evaluate(() => globalThis.__layoutCalls), callsBeforeRetry + 1,
    'A corrupt preview triggers one replacement capture before the grid becomes ready');
  const settledLayout = await measurePicker();
  assert.equal(await picker.getAttribute('aria-busy'), null, 'The picker is ready once its artwork is captured');
  assert.equal(settledLayout.spread, 'last-notes');
  assert.equal(settledLayout.revision, await w.locator('.spread-thumbs.artwork-list').getAttribute('data-revision'),
    'The Sidebar and the layout picker show the same book revision');
  assert.ok(Math.abs(settledLayout.height - pendingLayout.height) < 1, 'The pending choices keep their height');
  assert.deepEqual(settledLayout.boxes, pendingLayout.boxes, 'The pending choices keep their places');
  assert.equal(settledLayout.pictures, settledLayout.choices, 'Every choice shows its captured artwork');
  assert.equal(settledLayout.painted, true, 'Every captured layout picture is painted');
  assert.equal(await pickerHasNoOverlap(), true);
  assert.equal(await picker.getByRole('radio').count(), 17);
  await w.locator('.inspector').screenshot({ path: join(root, '.build', 'layout-picker-ready.png') });
  // Revisit cached URLs across single-page and full-spread choice sets.
  for (const spread of ['closing', 'last-notes', 'title', 'last-notes', 'closing', 'last-notes']) {
    await w.locator('.spread-thumb[data-spread="' + spread + '"]').click();
    await layoutReady(spread);
    assert.equal(await pickerHasNoOverlap(), true);
  }
  await button('Pages 10–11 · Photo grid 2×2').click();
  await w.locator('[data-spread="settlements"][aria-current="page"]').waitFor();

  // The frozen spread designs remain switchable, with one tile for each custom-picker family and a blank-page
  // choice. Its opening and closing layouts are page layouts, so they are listed after the spreads, for a sheet
  // shown as pages.
  assert.deepEqual(await picker.getByRole('radio').evaluateAll((items) => items.map((item) => item.getAttribute('aria-label'))),
    ['Contents', 'Chapter opener', 'Photo and story', 'Text spread', 'Quote and photo', 'Photo and note', 'Panorama', 'Two photos', 'Photo grid',
      'Feature and details', 'Map', 'Picture list spread', 'Title page', 'Title photo', 'Closing page', 'Picture list', 'Blank page']);

  // A new book revision with unchanged preview inputs reuses the same artwork, map drawing included.
  await layoutReady('settlements');
  const previewBefore = await picker.locator('.artwork-preview-image').first().getAttribute('src');
  await picker.evaluate((grid) => { grid.dataset.reuseProbe = 'retained'; });
  const capturesBefore = await app.evaluate(() => globalThis.__layoutCalls);
  const metadata = await read();
  metadata.title = 'Metadata-only save';
  await rerendered(() => writeFile(join(project, 'project.json'), JSON.stringify(metadata, null, 2)));
  assert.equal(await picker.locator('.artwork-preview-image').first().getAttribute('src'), previewBefore);
  assert.equal(await picker.getAttribute('data-reuse-probe'), 'retained');
  assert.equal(await app.evaluate(() => globalThis.__layoutCalls), capturesBefore, 'A metadata-only save does not capture the layout artwork again');

  // Crops are set per layout; the one set last is the focus other layouts fill around.
  await setCrop('Upper left', { Zoom: 2, Horizontal: 0.3 });
  await setCrop('Lower left', { Zoom: 1.5 });
  assert.deepEqual((await settlements()).boxes.hero.crops, { grid: { centerX: 0.3, centerY: 0.5, zoom: 2 } });
  assert.deepEqual((await settlements()).boxes.hero.focus, { centerX: 0.3, centerY: 0.5 });

  // The tooltip is the layout's name, which its tile may cut off (UI-001); neither hover nor focus changes the spread.
  const before = await read();
  await layout('Two photos').hover();
  assert.equal(await w.locator('#layout-consequence').count(), 0);
  assert.equal(await layout('Two photos').getAttribute('title'), 'Two photos');
  await layout('Text spread').focus();
  assert.deepEqual(await read(), before);

  // A → B: the shared boxes show, the others stay on the spread without Book check warnings.
  await rerendered(() => layout('Two photos').click());
  assert.equal(await statusLine(), 'Two photos · 2 photos set aside');
  let state = await settlements();
  assert.equal(state.definition, 'pair');
  assert.deepEqual(Object.fromEntries(Object.entries(state.boxes).map(([id, box]) => [id, box.photo])),
    { hero: 'segla', second: 'shore', third: 'cottage', fourth: 'light' });
  assert.equal(await kept(), 'Set aside · 2 photos');
  assert.deepEqual((await status()).warnings, []);
  // The pair layout has no crop of its own: it fills around the focus set in the grid.
  assert.equal(Object.hasOwn((await settlements()).boxes.hero.crops ?? {}, 'pair'), false);

  // Undo restores the previous layout in one step, and closes crop mode opened on the switched spread.
  await openBox('Left photo');
  await w.locator('.crop-editor').waitFor();
  // While the crop is open, Presentation is unavailable in the View menu as on the toolbar.
  const presents = async (expected) => {
    for (let attempt = 0; ; attempt++) {
      const enabled = await app.evaluate(({ Menu }) => ['presentation', 'presentation-start'].map((id) => Menu.getApplicationMenu().getMenuItemById(id).enabled));
      if (enabled.every((value) => value === expected)) return;
      assert.ok(attempt < 100, 'Presentation is ' + (expected ? 'available' : 'unavailable') + ': ' + enabled);
      await new Promise((resolve) => setTimeout(resolve, 40));
    }
  };
  await presents(false);
  assert.equal(await button('Presentation').isDisabled(), true);
  await rerendered(() => button('Undo').click());
  await w.waitForFunction(() => !document.querySelector('.crop-editor'));
  await presents(true);
  assert.equal((await settlements()).definition, 'grid');
  await rerendered(() => button('Redo').click());
  assert.equal((await settlements()).definition, 'pair');

  // Replacing a photo starts its crop over; removing one is a real edit.
  await openBox('Left photo');
  await popupAction(app, w, w.locator('.crop-more .action-menu-trigger'), 'Replace Photo…');
  const replace = w.getByRole('dialog', { name: 'Replace photo in Left photo' }).locator('[data-photo]:not(:disabled)').first();
  const replacement = await replace.getAttribute('data-photo');
  await rerendered(() => replace.click());
  assert.deepEqual((await settlements()).boxes.hero, { photo: replacement, params: {} });
  await w.waitForFunction(() => !document.querySelector('.crop-editor'));
  // Backspace on the selected photo removes it as Remove Photo does, in one Undo step (UI-020).
  await openBox('Right photo');
  const kept2 = (await settlements()).boxes.second.photo;
  await rerendered(() => w.keyboard.press('Backspace'));
  await w.waitForFunction(() => !document.querySelector('.crop-editor'));
  assert.equal((await settlements()).boxes.second.photo, undefined);
  assert.equal((await settlements()).definition, 'pair');
  await rerendered(() => button('Undo').click());
  assert.equal((await settlements()).boxes.second.photo, kept2);
  await openBox('Right photo');
  await rerendered(() => popupAction(app, w, w.locator('.crop-more .action-menu-trigger'), 'Remove Photo'));

  // B → C (no photo boxes) → A: the replacement and removal hold, the other photos and their crops return.
  await rerendered(() => layout('Text spread').click());
  assert.equal(await kept(), 'Set aside · 3 photos');
  // A family tile selects its layout normally; its variant field appears beside the other spread settings.
  // The picker on show: during a switch the previous one stays, inert, while the new one loads behind it (HeldPicker),
  // so there are two. Scoped like this, a lookup waits for the new one instead of matching both.
  const shownField = '.held-picker > :not([inert]):not(.held-picker-pending) .layout-family-field';
  const pickerRegion = w.locator(shownField + '[aria-label="Grid size"]');
  const pickerFrame = w.frameLocator(shownField + ' iframe');
  const gridSize = (name) => pickerFrame.getByRole('radio', { name, exact: true });
  const pickerReady = async () => {
    await pickerRegion.waitFor();
    await gridSize('2 × 2').waitFor();
    await w.waitForFunction((selector) => document.querySelector(selector)?.getAttribute('aria-busy') !== 'true', shownField);
  };
  await rerendered(() => layout('Photo grid').click());
  await pickerReady();
  assert.equal(await gridSize('2 × 2').getAttribute('aria-checked'), 'true');
  assert.equal(await gridSize('3 × 3').getAttribute('aria-checked'), 'false');
  assert.equal(await w.locator('dialog.layout-picker-dialog').count(), 0);
  // These are ordinary, always-visible controls: no extra link, drawer or dialog.
  assert.equal(await button('Grid size…').count(), 0);
  assert.equal(await button('Add').isEnabled(), true);
  await gridSize('2 × 2').click();
  assert.equal(await statusLine(), 'Photo grid 2×2');
  state = await settlements();
  assert.deepEqual(Object.fromEntries(Object.entries(state.boxes).map(([id, box]) => [id, box.photo])),
    { hero: replacement, second: undefined, third: 'cottage', fourth: 'light' });
  assert.deepEqual(state.boxes.third.crops, { grid: { centerX: 0.5, centerY: 0.5, zoom: 1.5 } });
  assert.equal(await w.locator('.inspector').getByText(/^Set aside/).count(), 0);

  await rerendered(() => menuAction(app, 'Reload'));
  assert.deepEqual(await settlements(), state);
  assert.deepEqual((await status()).errors, []);
  // A variant is an immediate, single Undo step. No Cancel/Done round trip.
  await pickerReady();
  assert.equal(await gridSize('2 × 2').getAttribute('aria-checked'), 'true');
  await w.locator(shownField + ' iframe').evaluate((node) => { node.dataset.reuseProbe = 'retained'; });
  const pickerHeight = await pickerRegion.evaluate((node) => node.getBoundingClientRect().height);
  await w.evaluate(() => {
    window.__pickerHeights = [];
    window.__pickerVisuals = [];
    window.__pickerMeasure = setInterval(() => {
      const node = document.querySelector('.layout-family-field');
      window.__pickerHeights.push(node?.getBoundingClientRect().height ?? 0);
      window.__pickerVisuals.push({
        notice: document.querySelector('.preview-state, .preview-message')?.textContent ?? '',
        controls: [...document.querySelectorAll('.layout-option')].map((node) => getComputedStyle(node).opacity),
        artwork: [...document.querySelectorAll('.layout-picker .artwork-preview')].map((node) => getComputedStyle(node).opacity),
      });
    }, 10);
  });
  await rerendered(() => gridSize('3 × 3').click());
  await layoutReady('settlements');
  assert.equal(await w.locator(shownField + ' iframe').getAttribute('data-reuse-probe'), 'retained', 'Saving a choice retains the picker frame');
  const heights = await w.evaluate(() => { clearInterval(window.__pickerMeasure); return window.__pickerHeights; });
  assert.ok(heights.every((height) => Math.abs(height - pickerHeight) < 1), 'Saving a choice keeps the picker height stable');
  const visuals = await w.evaluate(() => window.__pickerVisuals);
  assert.ok(visuals.every(({ notice, controls, artwork }) => !notice && [...controls, ...artwork].every((opacity) => opacity === '1')),
    'A grid-size change keeps the remaining previews quiet without a rebuilding badge or opacity changes');
  const position = await pickerRegion.evaluate((node) => {
    const browser = document.querySelector('.layout-picker').getBoundingClientRect();
    const picker = node.getBoundingClientRect();
    return { browserBottom: browser.bottom, pickerTop: picker.top, height: picker.height };
  });
  assert.ok(position.pickerTop >= position.browserBottom, 'Grid size follows the complete layout browser');
  assert.ok(position.height < 60, 'The grid-size field is compact');
  assert.equal(await statusLine(), 'Photo grid 3×3');
  assert.equal((await settlements()).definition, 'grid9');
  assert.equal(await frame.locator('[data-spread="settlements"] [data-box]').count(), 9);
  assert.equal(await layout('Photo grid').getAttribute('aria-checked'), 'true');
  assert.equal(await picker.getByRole('radio').count(), 17);
  // The grid has more boxes than the spread had photos: the empty ones are reported, and nothing else.
  const gridWarnings = (await status()).warnings;
  assert.ok(gridWarnings.length > 0 && gridWarnings.every(({ code, spread }) => code === 'photo-box-empty' && spread === 'settlements'), JSON.stringify(gridWarnings));
  await rerendered(() => button('Undo').click());
  assert.deepEqual(await settlements(), state);

  // A new spread continues the Photo grid layout and gets its own Grid size picker. Until the new picker shows its
  // choice, the previous one stays on show: a new frame starts empty (beta finding F-035).
  await pickerReady();
  await w.evaluate(() => {
    window.__pickerShown = [];
    window.__pickerMeasure = setInterval(() => {
      const shown = [...document.querySelectorAll('.layout-family-field')].filter((node) => !node.closest('.held-picker-pending'));
      window.__pickerShown.push(shown.map((node) => node.getAttribute('aria-busy') === 'true' ? 'busy' : 'ready').join(',') || 'none');
    }, 5);
  });
  await rerendered(() => button('Add').click());
  await pickerReady();
  await w.waitForFunction(() => !document.querySelector('.held-picker-pending'));
  const shownPickers = await w.evaluate(() => { clearInterval(window.__pickerMeasure); return window.__pickerShown; });
  assert.ok(shownPickers.length > 0 && shownPickers.every((value) => value === 'ready'), 'The shown Grid size picker is never empty: ' + [...new Set(shownPickers)]);
  assert.equal(await gridSize('2 × 2').getAttribute('aria-checked'), 'true');
  await rerendered(() => button('Undo').click());
  assert.deepEqual(await settlements(), state);
  await w.locator('.spread-thumb[data-spread="settlements"]').click();
  await w.locator('.spread-thumb[data-spread="settlements"][aria-current="page"]').waitFor();
  await pickerReady();

  // Kept content: Place in… moves it into an empty box, or swaps with what a box shows; it never appears twice.
  const title = async (photo) => JSON.parse(await readFile(join(project, 'photos.json'), 'utf8'))[photo].title;
  const replacedTitle = await title(replacement);
  await rerendered(() => layout('Two photos').click());
  assert.equal(await w.locator('.kept-content').getAttribute('open'), null);
  assert.ok(await w.locator('.spread-contents').evaluate((node) => !!(node.compareDocumentPosition(document.querySelector('.kept-content')) & Node.DOCUMENT_POSITION_FOLLOWING)));
  await w.locator('.kept-content > summary').click();
  await w.locator('.spread-thumb[data-spread="arriving"]').click();
  await w.locator('.spread-thumb[data-spread="settlements"]').click();
  assert.equal(await w.locator('.kept-content').getAttribute('open'), '');
  await w.locator('.kept-content > summary').click();
  await w.locator('.spread-thumb[data-spread="arriving"]').click();
  await w.locator('.spread-thumb[data-spread="settlements"]').click();
  assert.equal(await w.locator('.kept-content').getAttribute('open'), null);
  await w.locator('.kept-content > summary').click();
  const keptNames = () => w.locator('.kept-content .kept-name').allTextContents();
  assert.deepEqual(await keptNames(), ['Boathouses in the snow', 'Last light on the ridge']);
  await rerendered(() => w.getByRole('combobox', { name: 'Place Boathouses in the snow in' }).selectOption({ index: 2 }));
  assert.equal(await statusLine(), 'Boathouses in the snow placed in Right photo');
  state = await settlements();
  assert.deepEqual(state.boxes.second, { params: {}, photo: 'cottage', focus: { centerX: 0.5, centerY: 0.5 } });
  assert.deepEqual(state.boxes.third, { params: {} });
  assert.deepEqual(await keptNames(), ['Last light on the ridge']);
  const swap = w.getByRole('combobox', { name: 'Place Last light on the ridge in' });
  assert.deepEqual(await swap.locator('option').allTextContents(),
    ['Place in…', 'Left photo · swap with ' + replacedTitle, 'Right photo · swap with Boathouses in the snow']);
  await rerendered(() => swap.selectOption({ index: 1 }));
  assert.equal(await statusLine(), 'Last light on the ridge placed in Left photo; ' + replacedTitle + ' is set aside');
  assert.deepEqual(await keptNames(), [replacedTitle]);

  // Dragging a kept item onto a box of its spread moves it the same way.
  const targetBox = frame.locator('[data-spread="settlements"] [data-box="second"]');
  await targetBox.scrollIntoViewIfNeeded();
  const target = await targetBox.boundingBox();
  await rerendered(() => w.evaluate(({ x, y }) => {
    const data = new DataTransfer();
    document.querySelector('.kept-item').dispatchEvent(new DragEvent('dragstart', { bubbles: true, dataTransfer: data }));
    document.querySelector('main').dispatchEvent(new DragEvent('drop', { bubbles: true, cancelable: true, clientX: x, clientY: y, dataTransfer: data }));
  }, { x: target.x + target.width / 2, y: target.y + target.height / 2 }));
  assert.equal(await statusLine(), replacedTitle + ' placed in Right photo; Boathouses in the snow is set aside');
  assert.equal((await settlements()).boxes.second.photo, replacement);
  assert.deepEqual(await keptNames(), ['Boathouses in the snow']);

  // Discard removes kept content from the spread (the source stays); Undo brings it back.
  await rerendered(() => w.getByRole('button', { name: 'Discard Boathouses in the snow' }).click());
  assert.equal(await statusLine(), 'Boathouses in the snow removed from this spread');
  assert.equal(await w.locator('.kept-content').count(), 0);
  assert.ok(JSON.parse(await readFile(join(project, 'photos.json'), 'utf8')).cottage);
  await rerendered(() => button('Undo').click());
  assert.deepEqual(await keptNames(), ['Boathouses in the snow']);

  // Chapter openers declare chapter anchors, stories and text spreads section anchors, on the page with their
  // heading; a Contents layout lists them, numbering the chapters.
  const entries = [['chapter', 'The coast', 4], ['section', 'Arriving', 7], ['section', 'A turn in the path', 14],
    ['section', 'From the notebook', 18], ['chapter', 'Changing weather', 20], ['section', 'The last notes', 30]];
  assert.deepEqual((await status()).anchors.map(({ id, title, page }) => [id, title, page]), entries);
  await rerendered(() => layout('Contents').click());
  assert.deepEqual(await frame.locator('[data-spread="settlements"] .contents li').evaluateAll((items) =>
    items.map((item) => [item.firstElementChild.textContent, Number(item.lastElementChild.textContent)])),
  [['01The coast', 4], ['Arriving', 7], ['A turn in the path', 14], ['From the notebook', 18], ['02Changing weather', 20], ['The last notes', 30]]);
  await rerendered(() => button('Undo').click());
  assert.equal((await settlements()).definition, 'pair');

  // An ID with two parameter types is a template error naming both layouts.
  const templateFile = join(project, 'template', 'index.tsx');
  const templateSource = await readFile(templateFile, 'utf8');

  // A lookup of an anchor no spread declares is a Book check warning on the spread that asked.
  const contentsLookup = "const entries = ctx.book.anchors().filter(({ id }) => id === 'chapter' || id === 'section');";
  assert.ok(templateSource.includes(contentsLookup));
  await rerendered(() => writeFile(templateFile, templateSource.replace(contentsLookup,
    "const entries = [ctx.book.anchor('map'), ...ctx.book.anchors('chapter')].filter(Boolean);")));
  await rerendered(() => layout('Contents').click());
  const missing = (await status()).warnings.filter(({ code }) => code === 'anchor-missing');
  assert.deepEqual(missing.map(({ spread, details }) => [spread, details.anchor]), [['settlements', 'map']]);
  const fullMissing = (await w.evaluate(async () => (await window.imageflow.checkBook((await window.imageflow.currentProject()).value.id, {})).value.diagnostics))
    .filter(({ code }) => code === 'anchor-missing');
  assert.deepEqual(fullMissing.map(({ location, details }) => [location.spread, details.anchor]), [['contents', 'map'], ['settlements', 'map']]);
  await rerendered(() => button('Undo').click());
  await rerendered(() => writeFile(templateFile, templateSource));
  const pairParameters = "parameters: { framed: p.boolean({ label: 'White frame', default: false,";
  assert.ok(templateSource.includes(pairParameters));
  await writeFile(templateFile, templateSource.replace(pairParameters,
    "parameters: { heading: p.integer({ label: 'Heading', default: 1 }), framed: p.boolean({ label: 'White frame', default: false,"));
  await w.waitForFunction(() => /Parameter heading is a string in Title page but an integer in Two photos/
    .test(document.querySelector('.status-error')?.textContent ?? ''), null, { timeout: 30000 });
  await rerendered(() => writeFile(templateFile, templateSource));
  await w.waitForFunction(() => !document.querySelector('.status-error'), null, { timeout: 30000 });
  console.log('ImageFlow layout switching passed.');
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
