import assert from 'node:assert/strict';
import { cp, mkdtemp, readdir, readFile, stat, writeFile } from 'node:fs/promises';
import { basename, join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import sharp from 'sharp';
import { clickClosingWindow, clickPage, closeApp, reloadBook } from './ui-actions.mjs';

// The template library: import from its own window, live updates in an open New Book picker, removal, a failed import,
// creating books from a library template and from the built-in starter's example or opening spreads, and Save Template to Library.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'template-library-'));
const library = join(work, 'Templates');
const travel = join(work, 'travel');
const broken = join(work, 'broken');
await cp(join(root, 'sample/starter/template'), travel, { recursive: true });
const source = await readFile(join(travel, 'index.tsx'), 'utf8');
const retitled = (version) => source.replace("id: 'imageflow-starter',", "id: 'travel',").replace(/version: '[^']+',/, `version: '${version}',`)
  .replace("label: 'Photobook',", "label: 'Travel journal',");
await writeFile(join(travel, 'index.tsx'), retitled('1.0.0'));
await cp(join(root, 'sample/starter/template'), broken, { recursive: true });
await writeFile(join(broken, 'index.tsx'), source.replace('spreads: ({ spread, page: pageLayout }) => ({', 'spreads: ({ spread, page: pageLayout }) => ({ broken: 1,'));

const settingsURL = 'imageflow://editor/templates';
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1', IMAGEFLOW_TEMPLATES: library } });
const choose = (paths) => app.evaluate(({ dialog }, paths) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths: paths }); }, paths);
const answer = (response, checkboxChecked = false) => app.evaluate(({ dialog }, [response, checkboxChecked]) => {
  globalThis.messages = [];
  dialog.showMessageBox = async (...args) => { globalThis.messages.push(args.at(-1)); return { response, checkboxChecked }; };
}, [response, checkboxChecked]);
const messages = () => app.evaluate(() => globalThis.messages);
// The message box with this text, once it was shown.
const shown = (text) => app.evaluate((_electron, text) => new Promise((resolve, reject) => {
  const until = Date.now() + 30000;
  const wait = () => {
    const found = globalThis.messages.find((options) => options.message === text);
    if (found) resolve(found);
    else if (Date.now() > until) reject(new Error('No message box "' + text + '" within 30 s; shown: ' + JSON.stringify(globalThis.messages.map(({ message }) => message))));
    else setTimeout(wait, 50);
  };
  wait();
}), text);
// The sites an open book's editors may reach now, asking as the app would.
const editorNetwork = (page) => page.evaluate(async () => {
  const frame = [...document.querySelectorAll('iframe.canvas-live-frame[data-ready]:not([aria-hidden="true"])')].at(-1);
  const result = await window.imageflow.editorNetwork(new URL(frame.src).pathname.split('/').at(-1), ['https://tiles.openfreemap.org']);
  if ('error' in result) throw new Error(result.error);
  return result.value.origins;
});
const saveAs = (filePath) => app.evaluate(({ dialog }, filePath) => { dialog.showSaveDialog = async () => ({ canceled: false, filePath }); }, filePath);
// Hidden render windows come and go while templates are checked, so windows are found by URL.
async function windowAt(url, known = new Set()) {
  for (let attempt = 0; attempt < 500; attempt++) {
    const page = app.windows().find((page) => !known.has(page) && page.url() === url);
    if (page) { page.setDefaultTimeout(30000); return page; }
    await new Promise((resolve) => setTimeout(resolve, 40));
  }
  throw new Error('No window at ' + url);
}
const menu = (label) => app.evaluate(({ Menu }, label) => Menu.getApplicationMenu().items.flatMap((item) => item.submenu?.items ?? [])
  .find((item) => item.label === label).click(), label);
try {
  const start = await app.firstWindow();
  start.setDefaultTimeout(30000);
  await start.locator('.start-window').waitFor();

  // An open New Book picker follows changes made in Templates.
  const created = start.evaluate(() => window.imageflow.openProject('new'));
  void created.catch(() => {});
  const picker = await windowAt('imageflow://editor/new');
  await picker.getByRole('heading', { name: 'New Book' }).waitFor();
  await picker.getByRole('option', { name: /Photobook/ }).waitFor();
  await picker.getByRole('option', { name: /Wall calendar/ }).waitFor();
  await picker.getByRole('option', { name: /Typography/ }).waitFor();
  assert.equal(await picker.getByRole('option').count(), 3, 'the built-in photobook, calendar and typography templates');

  assert.equal(await picker.getByRole('button', { name: 'Manage Templates…', exact: true }).count(), 0);
  await menu('Templates');
  const settings = await windowAt(settingsURL);
  const list = settings.getByRole('listbox', { name: 'Templates' });
  await list.getByText('Photobook', { exact: true }).waitFor();
  await list.getByRole('option').filter({ has: settings.getByText('Photobook', { exact: true }) }).locator('.template-preview img').waitFor();
  assert.equal(await settings.getByRole('main', { name: 'Templates' }).count(), 1);
  const cover = await settings.evaluate(async () => {
    const { value } = await window.imageflow.library();
    const book = value.find(({ id }) => id === 'imageflow-starter');
    const { value: src } = await window.imageflow.templatePreview(book.id, book.hash);
    // A render the library saved already comes as its picture URL rather than as data.
    if (!src || src.startsWith('data:')) return src?.split(',')[1];
    const bytes = new Uint8Array(await (await fetch(src)).arrayBuffer());
    return btoa(String.fromCharCode(...bytes));
  });
  assert.ok(cover, 'The photobook has a generated preview');
  const pixels = await sharp(Buffer.from(cover, 'base64')).stats();
  assert.ok(pixels.channels.some(({ stdev }) => stdev > 1), 'The photobook preview contains visible content');

  // Import shows the packages and network sites the template brings; the sites are not allowed unless asked to.
  await answer(0);
  await choose([travel, broken]);
  await settings.getByRole('button', { name: 'Import…' }).click();
  await settings.getByText('Travel journal 1.0.0 was added to the library.').waitFor();
  await settings.getByText(/could not be imported/).waitFor();
  const review = await shown('Import Travel journal 1.0.0?');
  assert.match(review.detail, /maplibre-gl 5\.24\.1 \(BSD-3-Clause\)/);
  assert.match(review.detail, /https:\/\/tiles\.openfreemap\.org/);
  assert.equal(review.checkboxLabel, 'Allow these sites in every book made from this version');
  const travelEntry = list.getByRole('option').filter({ has: settings.getByText('Travel journal', { exact: true }) });
  await travelEntry.click();
  const detail = settings.getByRole('region', { name: 'Template details' });
  await detail.getByText('maplibre-gl 5.24.1 · BSD-3-Clause').waitFor();
  await detail.getByText(/https:\/\/tiles\.openfreemap\.org/).first().waitFor();
  const trust = detail.getByRole('checkbox', { name: 'Allow network access' });
  assert.equal(await trust.isChecked(), false);
  await trust.check();
  await trust.and(settings.locator(':enabled')).waitFor();
  assert.equal(await trust.isChecked(), true);
  await trust.uncheck();
  await trust.and(settings.locator(':enabled')).waitFor();
  assert.equal(await trust.isChecked(), false);
  await list.getByText('Travel journal', { exact: true }).waitFor();
  assert.deepEqual(await readdir(library), ['travel'], 'a failed import leaves nothing in the library');
  await picker.getByRole('option', { name: /Travel journal/ }).waitFor();

  // Export a library entry to share it: the file holds the template's files.
  const shared = join(work, 'Travel journal.imageflow-template');
  await saveAs(shared);
  await settings.getByRole('button', { name: 'Export…' }).click();
  await settings.getByText('Exported.').waitFor();
  const archive = await readFile(shared);
  assert.equal(archive.subarray(0, 4).toString('latin1'), 'PK\x03\x04');
  assert.ok(archive.includes('index.tsx'));

  // Removal asks first, then the template disappears from the picker too.
  await answer(1);
  await settings.getByRole('button', { name: 'Move to Trash' }).click();
  await settings.waitForFunction(() => globalThis.document.querySelector('.template-settings button:not(:disabled)'));
  assert.deepEqual(await readdir(library), ['travel'], 'Cancel keeps the template');
  await answer(0);
  await settings.getByRole('button', { name: 'Move to Trash' }).click();
  await travelEntry.waitFor({ state: 'detached' });
  await picker.getByRole('option', { name: /Travel journal/ }).waitFor({ state: 'detached' });
  assert.deepEqual(await readdir(library).catch(() => []), []);

  // Import the shared file from the picker itself, allowing its sites, then create a book from it: the template's
  // opening spreads, no content.
  await answer(0, true);
  await choose([shared]);
  await settings.getByRole('button', { name: 'Import…' }).click();
  await travelEntry.click();
  await picker.getByRole('option', { name: /Travel journal/ }).click();
  // A copy of the starter's template, so it starts with the same layout tour by default.
  const shape = sheet => sheet.split ? { pages: Object.fromEntries(Object.entries(sheet.pages).map(([side, page]) => [side, page.definition ?? null])) } : { layout: sheet.definition };
  const tour = JSON.parse(await readFile(join(root, 'sample/starter/project.json'), 'utf8')).spreads.map(shape);
  assert.equal(await picker.getByRole('group', { name: 'Start with' }).getByRole('radio', { name: tour.length + ' starting spreads' }).isChecked(), true);
  const book = join(work, 'Journey.imageflow');
  await saveAs(book);
  await clickClosingWindow(picker, picker.getByRole('button', { name: 'Create' }));
  assert.deepEqual(await created, { value: null });
  const project = JSON.parse(await readFile(join(book, 'project.json'), 'utf8'));
  assert.equal(project.title, 'Journey');
  assert.equal(project.template.id, 'travel');
  assert.equal(project.schemaVersion, 2);
  assert.equal(project.spreads.filter(sheet => sheet.split).length, 11);
  assert.equal(project.template.version, '1.0.0');
  assert.match(project.template.hash, /^[a-f0-9]{64}$/);
  // Agents started in or above a new book find the template API reference as a project skill.
  assert.match(await readFile(join(book, '.claude/skills/imageflow-templates/SKILL.md'), 'utf8'), /^---\nname: imageflow-templates\n/);
  assert.deepEqual(project.spreads.map(shape), tour);
  assert.deepEqual(JSON.parse(await readFile(join(book, 'photos.json'), 'utf8')), {});
  for (const folder of ['photos', 'texts', 'files']) assert.ok((await stat(join(book, folder))).isDirectory());
  await assert.rejects(stat(join(book, 'template', 'library.json')));
  assert.equal(await readFile(join(book, 'template', 'index.tsx'), 'utf8'), retitled('1.0.0'));
  const editor = await windowAt('imageflow://editor/');
  await editor.locator('iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  assert.equal(await editor.locator('.spread-thumb').count(), tour.length);
  // The book's template is the version allowed at import, so its editors go online without asking.
  await answer(1);
  assert.deepEqual(await editorNetwork(editor), ['https://tiles.openfreemap.org']);
  assert.deepEqual(await messages(), []);
  // A map spread, with its editor open while the trust changes.
  const unmapped = await editor.locator('iframe.canvas-live-frame[data-current][data-ready]').getAttribute('src');
  const journey = JSON.parse(await readFile(join(book, 'project.json'), 'utf8'));
  journey.spreads.splice(1, 0, { id: 'map-spread', definition: 'map' });
  await writeFile(join(book, 'project.json'), JSON.stringify(journey, null, 2) + '\n');
  await editor.waitForFunction((src) => {
    const frame = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
    return frame && frame.getAttribute('src') !== src;
  }, unmapped);
  await editor.locator('.spread-thumb[data-spread="map-spread"]').click();
  await editor.locator('iframe.canvas-live-frame[data-spread="map-spread"][data-current][data-ready]').waitFor();
  const mapElement = editor.frameLocator('iframe.canvas-live-frame[data-current]').locator('[data-spread="map-spread"] [data-element="map"]');
  await mapElement.scrollIntoViewIfNeeded();
  const mapBox = await mapElement.boundingBox();
  await clickPage(editor, mapBox.x + mapBox.width * .4, mapBox.y + mapBox.height / 2);
  // The map is framed on the page; its toolbar is the editor's chrome.
  await editor.getByRole('toolbar', { name: 'Edit map' }).waitFor();
  const mapSettings = editor.locator('.selection-editor');
  await mapSettings.getByRole('combobox', { name: 'Map style' }).waitFor();
  await mapSettings.screenshot({ path: join(work, 'map-inspector.png') });
  // Whether the open map editor's frame may reach the map server: a request its policy blocks reports a violation.
  const editorReach = async () => {
    await editor.locator('iframe.element-editor-frame').waitFor();
    return editor.frameLocator('iframe.element-editor-frame').locator('body').evaluate(() => new Promise((resolve) => {
      let blocked = false;
      document.addEventListener('securitypolicyviolation', (event) => { if (event.blockedURI.includes('tiles.openfreemap.org')) blocked = true; });
      fetch('https://tiles.openfreemap.org/imageflow-probe', { signal: AbortSignal.timeout(1500) }).catch(() => {})
        .finally(() => setTimeout(() => resolve(blocked ? 'blocked' : 'allowed'), 200));
    }));
  };
  assert.equal(await editorReach(), 'allowed');
  const editorBefore = await editor.locator('iframe.element-editor-frame').getAttribute('src');

  // A book made here is the user's own (ADR 0006): stopping the library's trust in the template and editing the book's
  // template change nothing for it, and nothing asks.
  await answer(1);
  await travelEntry.click();
  await trust.and(settings.locator(':enabled')).waitFor();
  assert.equal(await trust.isChecked(), true);
  await trust.uncheck();
  await settings.waitForFunction(() => !globalThis.document.querySelector('.template-settings input[type="checkbox"]:checked'));
  assert.equal(await editorReach(), 'allowed', 'the open editor keeps the sites of a book made here');
  await editor.getByRole('toolbar', { name: 'Edit map' }).getByRole('button', { name: 'Done', exact: true }).click();
  const unchanged = await editor.locator('iframe.canvas-live-frame[data-current][data-ready]').getAttribute('src');
  const checkedBefore = await editor.locator('.canvas .stage').getAttribute('data-rendered-revision');
  await writeFile(join(book, 'template', 'index.tsx'), retitled('1.1.0'));
  await editor.waitForFunction((src) => {
    const frame = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
    return frame && frame.getAttribute('src') !== src;
  }, unchanged);
  // The app asks about a new template version's sites once its background check of the book has reported, which can be
  // after the view shows it. Wait for that report: the direct editorNetwork calls below bypass the app's record of what
  // it has asked, so a later report would ask a second time.
  await editor.waitForFunction((before) => {
    const stage = document.querySelector('.canvas .stage');
    return stage.dataset.renderedRevision !== before && stage.dataset.renderedRevision === stage.dataset.revision;
  }, checkedBefore);
  assert.deepEqual(await editorNetwork(editor), ['https://tiles.openfreemap.org']);
  assert.deepEqual(await messages(), [], 'editing the template of a book made here never asks');

  // Stop Trusting This Book's Template takes the sites away: the book then asks like a book from elsewhere, and Not Now
  // keeps it offline. The first answer confirms stopping, every later one is Not Now.
  await app.evaluate(({ dialog }) => {
    globalThis.messages = [];
    const responses = [0];
    dialog.showMessageBox = async (...args) => { globalThis.messages.push(args.at(-1)); return { response: responses.shift() ?? 1, checkboxChecked: false }; };
  });
  const trusted = await editor.locator('iframe.canvas-live-frame[data-current][data-ready]').getAttribute('src');
  // The item is in the Book menu, and only a trusted book offers it.
  const stopTrusting = async (expected) => {
    for (let attempt = 0; ; attempt++) {
      const enabled = await app.evaluate(({ Menu }) => Menu.getApplicationMenu().items.find(({ label }) => label === 'Book').submenu.getMenuItemById('stop-trusting-book')?.enabled);
      if (enabled === expected) return;
      assert.ok(attempt < 100, 'Stop Trusting This Book’s Template… is ' + (expected ? 'enabled' : 'disabled') + ': ' + enabled);
      await new Promise((resolve) => setTimeout(resolve, 50));
    }
  };
  await stopTrusting(true);
  await app.evaluate(({ BrowserWindow, Menu }) => {
    const owner = BrowserWindow.getAllWindows().find((window) => window.webContents.getURL() === 'imageflow://editor/');
    Menu.getApplicationMenu().getMenuItemById('stop-trusting-book').click(undefined, owner);
  });
  await shown('Stop trusting this book’s template?');
  await editor.waitForFunction((src) => {
    const frame = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
    return frame && frame.getAttribute('src') !== src;
  }, trusted);
  await stopTrusting(false);
  // Opening an editor asks, as for a book from elsewhere.
  assert.deepEqual(await editorNetwork(editor), []);
  const question = await shown('Trust this book’s template?');
  assert.deepEqual(question.buttons, ['Trust This Book', 'Not Now']);
  assert.match(question.detail, /tiles\.openfreemap\.org/);
  // New template versions are imported through Templates, without book-authoring menus.
  await writeFile(join(travel, 'index.tsx'), retitled('1.1.0'));
  await answer(0);
  await choose([travel]);
  await settings.getByRole('button', { name: 'Import…' }).click();
  await settings.getByText('Travel journal 1.1.0 replaced the earlier version in the library.').waitFor();
  await shown('Import Travel journal 1.1.0?');
  assert.deepEqual((await messages()).map(({ message }) => message), ['Import Travel journal 1.1.0?'],
    'a new version is reviewed again, and the open book is not asked about again');
  await list.getByText('1.1.0').waitFor();

  // Removing the library entry never affects the book.
  await answer(0);
  await settings.getByRole('button', { name: 'Move to Trash' }).click();
  await travelEntry.waitFor({ state: 'detached' });
  await reloadBook(editor);
  await editor.locator('iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  assert.equal(await editor.locator('.spread-thumb').count(), tour.length + 1, 'the starting spreads and the map spread');

  // New Book starts the built-in starter with its starting spreads (the default) or empty. Neither copies the sample's
  // photos, texts or files into the book.
  const noContent = async (folder) => {
    const project = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
    assert.equal(project.template.id, 'imageflow-starter');
    assert.equal(project.title + '.imageflow', basename(folder), 'named after its file');
    assert.deepEqual([project.texts, project.files], [{}, {}]);
    assert.deepEqual(JSON.parse(await readFile(join(folder, 'photos.json'), 'utf8')), {});
    for (const name of ['photos', 'texts', 'files']) assert.deepEqual(await readdir(join(folder, name)), [], name + ' stays empty');
    for (const spread of project.spreads) for (const state of [spread, ...Object.values(spread.pages ?? {})]) assert.deepEqual(Object.values(state.boxes ?? {}).filter(box => box.photo || box.text), []);
    return project;
  };
  const newStarter = async (name, option) => {
    const pending = editor.evaluate(() => window.imageflow.openProject('new'));
    void pending.catch(() => {});
    const modal = await windowAt('imageflow://editor/new', new Set([picker]));
    await modal.getByRole('option', { name: /Photobook/ }).click();
    const start = modal.getByRole('group', { name: 'Start with' });
    assert.deepEqual(await start.getByRole('radio').evaluateAll((items) => items.map((item) => item.closest('label').textContent.trim())),
      [tour.length + ' starting spreads', 'Empty book'], 'two choices');
    assert.equal(await start.getByRole('radio', { name: tour.length + ' starting spreads' }).isChecked(), true);
    if (option) await start.getByRole('radio', { name: option }).check();
    const folder = join(work, name);
    await saveAs(folder);
    await clickClosingWindow(modal, modal.getByRole('button', { name: 'Create' }));
    assert.deepEqual(await pending, { value: null });
    return folder;
  };
  const started = await noContent(await newStarter('Started.imageflow'));
  assert.deepEqual(started.spreads.map(shape), tour, 'the layout tour, in the sample order');
  assert.ok(!/Senja|Along the coast/.test(JSON.stringify(started)), 'no sample text');
  const empty = await noContent(await newStarter('Empty.imageflow', 'Empty book'));
  assert.deepEqual(empty.spreads, []);

  // Opening a template file from Finder imports it.
  await answer(0);
  await app.evaluate(({ app }, path) => app.emit('open-file', { preventDefault() {} }, path), shared);
  await shown('Travel journal 1.0.0 was added to the library.');
  assert.equal((await messages())[0].message, 'Import Travel journal 1.0.0?');
  await list.getByText('Travel journal', { exact: true }).waitFor();
  console.log('Template library smoke test passed.');
} catch (error) {
  console.error('Template library workflow failed:', error);
  throw error;
} finally {
  await closeApp(app);
}
