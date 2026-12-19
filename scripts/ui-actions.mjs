import { access, cp, readFile, writeFile } from 'node:fs/promises';
import { basename } from 'node:path';
import { fileURLToPath } from 'node:url';
import { copySample } from '../desktop/sample-book.mjs';
const activePages = new WeakMap();
const pageApps = new WeakMap();

// Retry only machine-readable transient responses, never user-facing message text.
/**
 * Closes a test app in cleanup. A failed test can leave the app unable to quit (a busy book cancels Quit), and
 * Playwright's close then waits forever, so the failure would surface only as a CI timeout. After `ms` the process is
 * killed instead, so the original error is reported.
 */
export async function closeApp(app, ms = 15000) {
  const process = app.process();
  let timer;
  const closed = await Promise.race([
    app.close().then(() => true, () => true),
    new Promise((resolve) => { timer = setTimeout(() => resolve(false), ms); }),
  ]);
  clearTimeout(timer);
  if (!closed && process.exitCode === null) {
    console.error('The app did not close within ' + ms / 1000 + ' s; killing it.');
    process.kill('SIGKILL');
  }
}

export async function retryBookRefresh(operation, ready, { attempts = 5, delay = 100 } = {}) {
  let result;
  for (let attempt = 0; attempt < attempts; attempt++) {
    result = await operation();
    const stale = result.value?.diagnostics?.some((finding) => finding.code === 'source-changed');
    if (result.code !== 'BOOK_BUSY' && !stale) break;
    if (attempt + 1 < attempts) {
      await ready();
      if (delay) await new Promise((resolve) => setTimeout(resolve, delay));
    }
  }
  return result;
}

// Asks the editor's book to reload from disk and returns once it did. The main process refuses a reload while it
// is finishing another operation on the book (a watcher refresh, a linked-source rescan, a save), and the editor
// reports that as an ordinary error result, so a bare `openProject('reload')` silently leaves a slow runner on the
// previous revision. Retry until the reload ran, and fail loudly if it never does.
export async function reloadBook(page, { timeout = 30000 } = {}) {
  const deadline = Date.now() + timeout;
  for (;;) {
    const result = await page.evaluate(() => window.imageflow.openProject('reload'));
    if (result.value) return result.value;
    const busy = result.code === 'BOOK_BUSY' || /finishing another operation/.test(result.error ?? '');
    if (!busy || Date.now() > deadline) throw new Error('The book did not reload: ' + JSON.stringify(result));
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
}

// A native window can disappear before Electron acknowledges the click that closes it.
export async function clickClosingWindow(page, button) {
  const closed = page.waitForEvent('close');
  void closed.catch(() => {});
  await button.click().catch((error) => {
    if (!page.isClosed() || !error.message.includes('Target page, context or browser has been closed')) throw error;
  });
  await closed;
}

// Background renders (thumbnails, cover previews, the Book check) open hidden windows too. Wait for the window that
// loads `url`, even if one of those races it; on a slow runner they open while the wanted window is still coming.
export function nextWindow(app, url, timeout = 10000) {
  return app.waitForEvent('window', {
    timeout,
    predicate: async (page) => {
      try { await page.waitForURL(url, { timeout }); return true; }
      catch { return false; }
    },
  });
}
export const nextPresentation = (app) => nextWindow(app, 'imageflow://editor/presentation');
export const nextSettings = (app) => nextWindow(app, 'imageflow://editor/settings', 20000);

// Playwright adds the iframe's screen offset to descendant bounding boxes but omits its ancestor's transform.
export async function canvasArtworkBounds(page, selector) {
  const iframe = page.locator('.canvas .canvas-live-frame[data-current]:not(.canvas-live-frame-pending), .canvas .book-frame-book:not(.book-frame-pending)').first();
  const rect = await iframe.contentFrame().locator(selector).evaluate(node => {
    const { x, y, width, height } = node.getBoundingClientRect();
    return { x, y, width, height };
  });
  const parent = await iframe.evaluate(node => {
    const { x, y, width, height } = node.getBoundingClientRect();
    return { x, y, scaleX: width / node.clientWidth, scaleY: height / node.clientHeight };
  });
  return { x: parent.x + rect.x * parent.scaleX, y: parent.y + rect.y * parent.scaleY,
    width: rect.width * parent.scaleX, height: rect.height * parent.scaleY };
}

// The live canvas frame renders only the selected sheet (#511): selects `id` and returns the selector of its ready
// frame, to read or click into that spread.
export async function showSpread(page, id, { timeout = 30000 } = {}) {
  const live = '.canvas iframe.canvas-live-frame[data-spread="' + id + '"][data-current]:not(.canvas-live-frame-pending)';
  if (!await page.locator(live).count()) await page.locator('.spread-thumb[data-spread="' + id + '"]').click();
  await page.locator(live + '[data-ready]').waitFor({ state: 'attached', timeout });
  return live + '[data-ready]';
}

// A live frame reports only the sheet it renders (#511): these are the whole book's findings, from the Book check, one
// entry per place where it groups several.
export async function bookFindings(page) {
  const checked = await page.evaluate(async () => window.imageflow.checkBook((await window.imageflow.currentProject()).value.id, {}));
  if (!checked.value) throw new Error('The Book check did not run: ' + JSON.stringify(checked.error));
  const findings = checked.value.diagnostics.flatMap(({ occurrences, location, ...issue }) =>
    (occurrences ?? [location ?? {}]).map((at) => ({ ...issue, ...at })));
  return { errors: findings.filter(({ severity }) => severity === 'error'), warnings: findings.filter(({ severity }) => severity === 'warning') };
}

/**
 * Shows each spread in turn, reads its frame with `inFrame(body, id)` and merges the findings the frames report. A frame
 * renders one sheet (#511), so only its findings for its own spread (and any that name none) are taken, with exact counts:
 * a finding reported twice in one render stays twice. A text that continues across spreads can make a frame report a
 * finding for another spread, which that spread's frame must report too, so that none is dropped unseen.
 */
export async function readSpreads(page, ids, inFrame) {
  const spreads = {}, own = { errors: [], warnings: [] }, foreign = [];
  for (const id of ids) {
    const body = page.frameLocator(await showSpread(page, id)).locator('body');
    spreads[id] = await body.evaluate(inFrame, id);
    const status = await body.evaluate(() => window.imageflowRenderStatus);
    for (const list of ['errors', 'warnings']) for (const finding of status[list]) {
      if (finding.spread === id || finding.spread === undefined) own[list].push(finding);
      else foreign.push({ list, finding, from: id });
    }
  }
  const key = ({ code, spread, box, element }) => JSON.stringify([code, spread, box, element]);
  const lost = foreign.filter(({ list, finding }) => !own[list].some((known) => key(known) === key(finding)));
  if (lost.length) throw new Error('A spread\'s own frame does not report what another frame says about it: ' + JSON.stringify(lost));
  return { spreads, ...own };
}

/**
 * Exports the book from its window to `path` and returns what came of it: `saved` (the app wrote a PDF there), `path`, the
 * export's `errors` and `warnings` as the app got them back, `error` when the export failed, the `questions` it asked
 * ("Export PDF with errors?") and the `notice` shown afterwards. A caller that expects a question passes the button to
 * answer it with as `answer`; without one, a question cancels the export and fails the smoke, as the real dialog would
 * by never being answered. `click` starts the export another way than the toolbar's Export button. The dialogs are the
 * book's own again once the export has its result.
 */
export async function exportToPdf(app, page, path, { answer, click, timeout = 120000 } = {}) {
  await app.evaluate(({ dialog, ipcMain }, { path, answer }) => {
    const run = globalThis.exportRun = { questions: [] };
    const dialogs = { showSaveDialog: dialog.showSaveDialog, showMessageBox: dialog.showMessageBox };
    dialog.showSaveDialog = async () => ({ canceled: false, filePath: path });
    dialog.showMessageBox = async (...args) => { run.questions.push(args.at(-1)); return { response: answer ?? 0 }; };
    const channel = 'project:export';
    // Electron keeps its invoke handlers in this private map; without it this throws, and the helper needs another way.
    const original = ipcMain._invokeHandlers.get(channel);
    if (!original) throw new Error('No export handler');
    const handle = (handler) => { ipcMain.removeHandler(channel); ipcMain.handle(channel, handler); };
    handle(async (...args) => {
      handle(original);
      try { return run.result = await original(...args); }
      catch (error) { run.result = { error: String(error) }; throw error; }
      finally { Object.assign(dialog, dialogs); }
    });
  }, { path, answer });
  if (click) await click();
  else await exportAction(page);
  const deadline = Date.now() + timeout;
  let run;
  while (!(run = await app.evaluate(() => globalThis.exportRun.result && globalThis.exportRun))) {
    if (Date.now() > deadline) throw new Error('The export did not finish: ' + await page.locator('.status').textContent());
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  const { result, questions } = run;
  if (answer === undefined && questions.length) throw new Error('The export asked a question the smoke does not expect: ' + JSON.stringify(questions.map(({ message, detail }) => ({ message, detail }))));
  const saved = !!result.value;
  if (saved) await access(path);
  // The notice follows the result; a cancelled export leaves none.
  if (saved || result.error) await page.waitForFunction((failed) => failed ? !!document.querySelector('.status-error')
    : document.querySelector('.status')?.textContent.startsWith('PDF saved'), !!result.error);
  await page.locator('.export-button:not([data-exporting])').waitFor();
  return { saved, path, errors: result.value?.errors ?? [], warnings: result.value?.warnings ?? [], error: result.error, questions,
    notice: await page.locator('.status').textContent() };
}

// Generic spread-editor regressions use this fixed book rather than depending on the evolving page starter: the
// sample book of Photobook starter 0.9.0, whose layouts are all spreads, with its template kept on the current
// template API. Only the temporary book title changes.
export async function copySpreadStarter(path) {
  await copySample(fileURLToPath(new URL('../tests/fixtures/spread-starter', import.meta.url)), path, {
    shared: fileURLToPath(new URL('../sample/shared', import.meta.url)),
  });
  const file = path + '/project.json';
  const project = JSON.parse(await readFile(file, 'utf8'));
  project.title = basename(path, '.imageflow');
  await writeFile(file, JSON.stringify(project, null, 2) + '\n');
}

// Fixtures use real document opening; package creation and picker behavior have their own workflow test.
export async function testBook(app, path, create = false) {
  if (create) await copySample(fileURLToPath(new URL('../sample/starter', import.meta.url)), path);
  if (create) {
    const file = path + '/project.json';
    const project = JSON.parse(await readFile(file, 'utf8'));
    project.title = basename(path, '.imageflow');
    await writeFile(file, JSON.stringify(project, null, 2) + '\n');
  }
  const remembered = activePages.get(app);
  const owner = remembered && !remembered.isClosed() ? remembered : app.windows().find((page) => page.url() === 'imageflow://editor/start') ?? await app.firstWindow();
  await owner.waitForFunction(() => !!window.imageflow);
  await app.evaluate(({ dialog }, path) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths: [path] }); }, path);
  const before = new Set(app.windows());
  const result = await owner.evaluate(() => window.imageflow.openProject('open'));
  if (result.error) throw new Error(result.error);
  const page = app.windows().find((page) => !before.has(page) && page.url() === 'imageflow://editor/') ?? owner;
  page.setDefaultTimeout(30000);
  await page.emulateMedia({ colorScheme: null });
  activePages.set(app, page);
  pageApps.set(page, app);
  return page;
}
export async function menuAction(app, name) {
  const labels = { 'New project…': 'New Book…', 'Open project…': 'Open…', Reload: 'Version on Disk', 'Reload Book': 'Version on Disk',
    'Agent Connections…': 'Connect an Agent…', 'Move Spread Down': 'Move Down', 'Move Spread Up': 'Move Up', 'Add Spread': 'New Spread',
    'Show Book Check': 'Check Book', 'Save a Copy…': 'Duplicate…', 'Assets…': 'Manage Assets…' };
  const ids = { 'Delete Spread': 'delete-spread', 'Undo Book Edit': 'undo', 'Redo Book Edit': 'redo', 'Undo Project Edit': 'undo', 'Redo Project Edit': 'redo' };
  const page = activePages.get(app) ?? app.windows().find((page) => page.url() === 'imageflow://editor/') ?? await app.firstWindow();
  const request = { label: labels[name] ?? name, commandId: ids[name], id: await app.browserWindow(page).then((window) => window.evaluate((window) => window.id)) };
  for (let attempt = 0; attempt < 300; attempt++) {
    const clicked = await app.evaluate(({ Menu, BrowserWindow }, { label, commandId, id }) => {
      const walk = (menu) => menu.items.flatMap((item) => [item, ...item.submenu ? walk(item.submenu) : []]);
      const item = commandId ? Menu.getApplicationMenu().getMenuItemById(commandId) : walk(Menu.getApplicationMenu()).find((item) => item.label === label);
      if (!item) throw new Error('Missing menu command: ' + label);
      if (!item.enabled) return false;
      item.click(item, BrowserWindow.fromId(id));
      return true;
    }, request);
    if (clicked) return page;
    await new Promise((resolve) => setTimeout(resolve, 40));
  }
  throw new Error('Menu command stayed disabled: ' + name);
}
// Exercise the renderer's real IPC and native Menu implementation, selecting the requested native item.
export async function popupAction(app, page, trigger, label, click = {}) {
  await app.evaluate(({ Menu }, label) => {
    globalThis.popupItems = [];
    Menu.prototype.popup = function ({ callback }) {
      globalThis.popupItems = this.items.map(({ label, enabled, type, accelerator, registerAccelerator }) => ({ label, enabled, type, accelerator, registerAccelerator }));
      const item = this.items.find((item) => item.label === label);
      if (label && (!item || !item.enabled)) throw new Error('Unavailable popup action: ' + label);
      if (item) item.click(item);
      callback?.();
    };
  }, label);
  await trigger.click(click);
  return app.evaluate(() => new Promise((resolve, reject) => {
    const until = Date.now() + 5000;
    const poll = () => globalThis.popupItems.length ? resolve(globalThis.popupItems) : Date.now() > until ? reject(new Error('Native menu did not open')) : setTimeout(poll, 20);
    poll();
  }));
}
export async function exportAction(page) {
  await page.evaluate(() => {
    window.__exportStarted = false;
    const status = document.querySelector('.status');
    const previous = status?.textContent;
    const observer = new MutationObserver(() => {
      if (document.querySelector('.export-button[data-exporting]') || status?.textContent !== previous) {
        window.__exportStarted = true; observer.disconnect();
      }
    });
    observer.observe(document.querySelector('.studio'), { subtree: true, childList: true, characterData: true });
    setTimeout(() => observer.disconnect(), 10000);
  });
  await page.getByRole('button', { name: /^Export (?:Content )?PDF…$/ }).click();
  await page.waitForFunction(() => window.__exportStarted);

}
// Opens Settings on its Agents pane through the native menu and returns that window's page.
export async function agentSettings(app) {
  const url = 'imageflow://editor/settings';
  const existing = app.windows().find((page) => page.url() === url);
  const created = existing ? undefined : nextSettings(app);
  await menuAction(app, 'Agent Connections…');
  const page = existing ?? await created;
  page.setDefaultTimeout(20000);
  // Follow the app's native appearance, as the editor page does, instead of Playwright's default light scheme.
  await page.emulateMedia({ colorScheme: null });
  await page.getByRole('tab', { name: 'Agents', selected: true }).waitFor();
  await page.getByRole('checkbox', { name: 'Allow agents to use open books', exact: true }).and(page.locator(':enabled')).waitFor();
  return page;
}
export async function closeSettings(app) {
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find((owner) => owner.webContents.getURL().startsWith('imageflow://editor/settings'))?.close());
}

export async function undoBook(page, direction = 'undo', ready = true) {
  const before = (await page.evaluate(() => window.imageflow.currentProject())).value.id;
  await page.getByRole('button', { name: direction === 'undo' ? 'Undo' : 'Redo', exact: true }).click();
  let next;
  for (let attempt = 0; attempt < 300; attempt++) {
    next = (await page.evaluate(() => window.imageflow.currentProject())).value.id;
    if (next !== before) break;
    await new Promise((resolve) => setTimeout(resolve, 30));
  }
  if (next === before) throw new Error('Book Undo did not complete');
  if (ready) await waitForProject(page, (current) => page.evaluate((id) => {
    const stage = document.querySelector('.canvas .stage[data-ready]');
    return !!stage && stage.dataset.revision === id;
  }, current.id));
}

// Playwright's polling callback is synchronous: an async callback is truthy before its value resolves.
export async function waitForProject(page, check) {
  for (let attempt = 0; attempt < 400; attempt++) {
    const result = await page.evaluate(() => window.imageflow.currentProject());
    if (result.value && await check(result.value)) return result.value;
    await new Promise((resolve) => setTimeout(resolve, 40));
  }
  throw new Error('Book did not reach the expected state');
}

export async function waitForPage(page, predicate, argument, { timeout = 30000 } = {}) {
  const deadline = Date.now() + timeout;
  while (Date.now() < deadline) {
    if (await page.evaluate(predicate, argument)) return;
    await new Promise((resolve) => setTimeout(resolve, 40));
  }
  throw new Error('Window did not reach the expected state');
}

// Clicks a point on the book canvas. A different page is selected first, including either half of a full-spread
// image; the next click reaches its box or element.
export async function clickPage(page, x, y) {
  const other = await page.evaluate(([x, y]) => {
    const hit = document.elementFromPoint(x, y);
    if (!hit?.closest('.canvas .stage') || hit.closest('.inline-editor, .inline-text-editor, .edit-popover, .editing-bar, .element-editor')) return false;
    const sheet = document.querySelector('.canvas .sheet-selection');
    const active = sheet?.dataset.layoutMode === 'spread' ? document.querySelector('.canvas .active-spread-page') : sheet;
    const selected = active?.getBoundingClientRect();
    return !selected || x < selected.left || x > selected.right || y < selected.top || y > selected.bottom;
  }, [x, y]);
  if (other) {
    await page.mouse.click(x, y);
    await page.waitForFunction(([x, y]) => {
      const sheet = document.querySelector('.canvas .sheet-selection');
      const active = sheet?.dataset.layoutMode === 'spread' ? document.querySelector('.canvas .active-spread-page') : sheet;
      const selected = active?.getBoundingClientRect();
      return selected && x >= selected.left && x <= selected.right && y >= selected.top && y <= selected.bottom;
    }, [x, y]);
  }
  await page.mouse.click(x, y);
}

// Clicks a choice in a layout picker and waits for the book view to show the result. Selecting a page shows the
// Inspector another picker, in a new frame, and Chromium sends a click made within a few hundred milliseconds of that
// to the app's page instead (an out-of-process frame's hit testing lags its layout). A click the picker never received
// is made again, up to three times; one it received is never repeated.
export async function pickLayout(page, choice) {
  const ready = '.canvas .stage[data-ready]';
  const before = await page.locator(ready).getAttribute('data-revision');
  for (let attempt = 0; attempt < 3; attempt++) {
    await choice.click();
    const changed = await page.waitForFunction(({ ready, before }) => {
      const stage = document.querySelector(ready);
      return stage && stage.getAttribute('data-revision') !== before;
    }, { ready, before }, { timeout: 2000 }).then(() => true, () => false);
    if (changed) return;
  }
  throw new Error('The layout picker did not apply the choice.');
}

// Observe each document loaded in the panel capture windows, including later batches that reuse a window.
export function recordCaptures(app, inspect) {
  const records = [];
  const listeners = new Map();
  const listener = (page) => {
    let lastUrl;
    const inspectNavigation = (frame) => {
      if (frame !== page.mainFrame() || page.isClosed()) return;
      const url = frame.url();
      if (!url.startsWith('imageflow://render/') || lastUrl === url) return;
      const address = new URL(url);
      const view = address.searchParams.get('view');
      if (view !== 'layouts' && view !== 'thumbs') return;
      lastUrl = url;
      const record = { page, url, view, spread: address.searchParams.get('spread') ?? '',
        tiles: address.searchParams.getAll('tile'), done: false };
      records.push(record);
      void inspect(page, address).then(value => { record.value = value; }, error => {
        record.error = String(error);
      }).finally(() => { record.done = true; });
    };
    listeners.set(page, inspectNavigation);
    page.on('framenavigated', inspectNavigation);
    page.once('close', () => listeners.delete(page));
    inspectNavigation(page.mainFrame());
  };
  app.on('window', listener);
  return {
    records,
    stop() {
      app.off('window', listener);
      for (const [page, onNavigation] of listeners) page.off('framenavigated', onNavigation);
    },
    async waitFor(match, { timeout = 30000 } = {}) {
      const deadline = Date.now() + timeout;
      for (;;) {
        const found = records.find((record) => record.done && !record.error && match(record));
        if (found) return found;
        if (Date.now() > deadline) {
          const latest = records.filter((record) => record.done && record.error && match(record)).at(-1);
          throw new Error('No finished capture matched' + (latest ? '; the last one failed: ' + latest.error : '') + ': ' +
            JSON.stringify(records.map(({ url, view, spread, done, error }) => ({ url, view, spread, done, error }))));
        }
        await new Promise((resolve) => setTimeout(resolve, 20));
      }
    },
  };
}

// Waits until a default artwork picker has painted: its capture arrived, it is no longer busy, and every image decoded.
// A capture that failed falls back to a labelled picker, which has no artwork grid, so this fails loudly.
export async function layoutArtworkReady(page, { root = '.layout-picker', timeout = 30000 } = {}) {
  await page.waitForFunction((root) => {
    const picker = document.querySelector(root + '.artwork-grid');
    const images = [...picker?.querySelectorAll('img.artwork-preview-image') ?? []];
    return !!picker && !picker.hasAttribute('aria-busy') && images.length > 0 &&
      images.every((image) => image.complete && image.naturalWidth > 0);
  }, root, { timeout });
}

/**
 * What each book view and thumbnail frame shows, read inside the frames (the editor cannot read them, they are on
 * another origin): for a test that times out waiting for the book, so its log says why.
 */
export async function describeBookFrames(page) {
  const frames = [];
  for (const element of await page.locator('iframe.book-frame, iframe.canvas-live-frame').elementHandles()) {
    const attributes = await element.evaluate((frame) => {
      const { width, height } = frame.getBoundingClientRect();
      return { className: frame.className, current: frame.hasAttribute('data-current'), ready: frame.hasAttribute('data-ready'),
        revision: frame.dataset.revision, src: frame.getAttribute('src'), box: Math.round(width) + '×' + Math.round(height),
        display: getComputedStyle(frame).display, visibility: getComputedStyle(frame).visibility };
    });
    const frame = await element.contentFrame();
    const inside = frame ? await frame.evaluate(() => ({
      readyState: document.readyState,
      status: window.imageflowRenderStatus && { state: window.imageflowRenderStatus.state, message: window.imageflowRenderStatus.message },
      spreads: document.querySelectorAll('.if-spread-container').length,
      pictures: [...document.querySelectorAll('.if-rendered-image')].map((node) => node.dataset.rendered).join(' '),
      images: [...document.querySelectorAll('img')].filter((image) => image.getAttribute('src') && !image.complete).length + ' loading',
    })).catch((error) => ({ unavailable: String(error).slice(0, 200) })) : { unavailable: 'no frame' };
    frames.push({ ...attributes, ...inside });
  }
  const host = await page.evaluate(() => ({ status: document.querySelector('.status')?.textContent, window: innerWidth + '×' + innerHeight,
    visibility: document.visibilityState }))
    .catch((error) => ({ unavailable: String(error) }));
  return { ...host, frames };
}

/**
 * Waits until the book view shows the book as it is now: its ready frame on show renders the current revision. With
 * `since`, a revision ID, first waits for the book to move past it, for an edit that may still be saving. A frame
 * marked ready may be the previous revision's, still on show while the next renders; waiting for a ready frame alone
 * then measured the old one, or none while they swapped (beta CI flakiness).
 */
export async function bookShows(page, { since, timeout = 30000 } = {}) {
  const deadline = Date.now() + timeout;
  for (;;) {
    const shown = await page.evaluate(async (since) => {
      const { value } = await window.imageflow.currentProject();
      if (!value || value.id === since) return false;
      const stage = document.querySelector('.canvas .stage[data-ready]');
      if (!stage || stage.dataset.revision !== value.id) return false;
      const live = stage.querySelector('iframe.canvas-live-frame[data-current]');
      return !live || (live.hasAttribute('data-ready') && live.dataset.revision === value.id);
    }, since);
    if (shown) return;
    if (Date.now() > deadline) throw new Error('The book view did not show the current book: ' + JSON.stringify(await describeBookFrames(page)));
    await new Promise((resolve) => setTimeout(resolve, 40));
  }
}

// Escape, Tab and single-line Enter can close or replace the frame a control is in on key-down. Playwright's
// keyboard.press then waits for a key-up the gone frame never acknowledges, which hung CI on a slow runner. Send the
// key-down to the control instead: it runs the same handler as the real key and doesn't wait on the replaced frame.
export async function keyDown(control, combo) {
  const key = combo.replace('Shift+', '');
  await control.evaluate((node, { key, shiftKey }) => {
    node.dispatchEvent(new KeyboardEvent('keydown', { key, shiftKey, bubbles: true, cancelable: true }));
  }, { key, shiftKey: combo.startsWith('Shift+') });
}

// A key that closes its window can close it before Electron acknowledges the press.
export async function pressClosing(page, key) {
  await page.keyboard.press(key).catch((error) => {
    if (!page.isClosed() && !error.message.includes('has been closed')) throw error;
  });
}

// Simulate keys owned by the input method, including the final Chromium key after composition ends.
export async function checkCompositionKeys(control) {
  await control.evaluate((node) => {
    for (const composition of [{ isComposing: true }, { keyCode: 229 }]) {
      for (const key of ['Enter', 'Escape']) {
        const event = new KeyboardEvent('keydown', { key, bubbles: true, cancelable: true, ...composition });
        if (!node.dispatchEvent(event)) throw new Error('The editor consumed ' + key + ' during composition');
      }
    }
  });
}
