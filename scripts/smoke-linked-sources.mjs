import { packagedMacExecutable } from './mac-paths.mjs';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { cp, mkdir, mkdtemp, readFile, realpath, rename, rm, stat, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { _electron } from 'playwright-core';
import sharp from 'sharp';
import { closeApp, testBook, menuAction, reloadBook, retryBookRefresh, waitForPage } from './ui-actions.mjs';
import { createRouteFixture } from './route-fixture.mjs';

const root = fileURLToPath(new URL('../', import.meta.url));
const work = await realpath(await mkdtemp(join(root, '.build/linked-smoke-')));
const folder = join(work, 'Linked Book.imageflow');
const external = join(work, 'external');
await mkdir(external);
const photo = join(external, 'Landscape.png');
const text = join(external, 'Story.md');
const file = join(external, 'Route.gpx');
await sharp({ create: { width: 3200, height: 2400, channels: 3, background: '#275a48' } }).png().toFile(photo);
await writeFile(text, '# Linked story\n\nWords from outside the book.');
// Not byte for byte the book's own track, which an import would recognise as already in the book (F-044).
await writeFile(file, (await readFile(join(root, 'sample/starter/files/kvaenan.gpx'), 'utf8')) + '\n<!-- linked -->\n');
const packaged = process.argv.includes('--packaged');
const app = await _electron.launch({ executablePath: packaged ? packagedMacExecutable(root) : electron, args: [...(packaged ? [] : [join(root, '.build/desktop')]), '--user-data-dir=' + join(work, 'profile')], env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' } });
const stderr = [];
app.process().stderr.on('data', (bytes) => stderr.push(String(bytes)));
const current = async (page) => (await page.evaluate(() => window.imageflow.currentProject())).value;
async function ready(page) {
  page.setDefaultTimeout(30000);
  await page.locator('iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  await page.waitForFunction(() => !document.querySelector('.preview-state') && !document.querySelector('.book-check-stale'));
}
async function reload(page) { await page.reload(); await ready(page); }
async function assetWindow() {
  for (let attempt = 0; attempt < 200; attempt++) {
    const found = app.windows().find((window) => window.url() === 'imageflow://editor/assets');
    if (found) return found;
    await new Promise((resolve) => setTimeout(resolve, 25));
  }
  throw new Error('Assets window did not open');
}

try {
  await createRouteFixture(folder);
  // Replacing the first story with linked Markdown leaves arrival.md starting in a later, smaller box.
  // Keep that unrelated story short so the print checks measure source availability rather than text overflow.
  await writeFile(join(folder, 'texts/arrival.md'), '# Sample story\n\nA short story for the remaining sample spreads.\n');
  const page = await testBook(app, folder);
  await ready(page);
  let summary = await current(page);
  assert.ok((await page.evaluate(async () => { const { value } = await window.imageflow.currentProject(); value.project.importMode = 'link'; return window.imageflow.saveProject(value.id, value); })).value);
  const imported = {};
  for (const [kind, path] of [['photo', photo], ['markdown', text], ['file', file]]) {
    const result = await page.evaluate(async ({ kind, path }) => {
      const { value } = await window.imageflow.currentProject();
      return window.imageflow.importFiles(value.id, { kind, paths: [path], accept: ['.gpx'] });
    }, { kind, path });
    assert.ok(result.value, JSON.stringify(result));
    imported[kind] = result.value.imported[0];
  }
  await reload(page);
  summary = await current(page);
  assert.equal(Object.values(summary.sources).filter((source) => (source.kind === 'photo' ? source.locator?.provider === 'linked' : source.linked)).length, 3);
  // Independent pages render their own boxes; the remembered spread state is inactive.
  const arrival = summary.project.spreads.find(({ id }) => id === 'arriving');
  const grid = summary.project.spreads.find(({ id }) => id === 'settlements');
  assert.equal(arrival.pages.left.definition, 'photo');
  assert.equal(arrival.pages.right.definition, 'textPage');
  assert.equal(grid.pages.right.definition, 'gridPage');
  arrival.pages.left.boxes.hero = { photo: imported.photo, params: {}, crops: { photo: { centerX: .3, centerY: .6, zoom: 1.2 } } };
  grid.pages.right.boxes.hero = { photo: imported.photo, params: {} };
  arrival.pages.right.boxes.body = { text: imported.markdown, params: {} };
  summary.project.spreads.find(({ id }) => id === 'road').elements.route.params.track = imported.file;
  assert.ok((await page.evaluate((s) => window.imageflow.saveProject(s.id, { project: s.project, photoIndex: s.photoIndex }), summary)).value);
  await reload(page);
  // A HEIC photo is linked as it is, and the app decodes it through macOS for its renditions (#328).
  const heic = join(external, 'IMG_0001.HEIC');
  await cp(join(root, 'tests/fixtures/turned.heic'), heic);
  const heicImport = await page.evaluate(async (path) => {
    const { value } = await window.imageflow.currentProject();
    return window.imageflow.importFiles(value.id, { kind: 'photo', paths: [path] });
  }, heic);
  assert.equal(heicImport.value?.counts.photos, 1, JSON.stringify(heicImport));
  const heicId = heicImport.value.imported[0];
  await reload(page);
  assert.deepEqual((await current(page)).photoIndex[heicId].path, heic);
  // Import… asks whether to copy, checked as the book's policy says; checking it copies this import only.
  const asked = join(external, 'Copied once.md');
  await writeFile(asked, '# Copied once\n\nThis import only.\n');
  await app.evaluate(({ dialog }, filePath) => { dialog.showOpenDialog = async (_owner, options) => {
    globalThis.importControls = options.controls.map(({ label, value }) => ({ label, value }));
    return { canceled: false, filePaths: [filePath], values: [true] };
  }; }, asked);
  const panelImport = await page.evaluate(async () => {
    const { value } = await window.imageflow.currentProject();
    return window.imageflow.importFiles(value.id, { kind: 'markdown' });
  });
  assert.equal(panelImport.value?.counts.texts, 1, JSON.stringify(panelImport));
  assert.deepEqual(await app.evaluate(() => globalThis.importControls), [{ label: 'Copy into book', value: false }]);
  const panelText = (await current(page)).project;
  assert.equal(typeof panelText.texts[panelImport.value.imported[0]], 'string', 'copied into the book');
  assert.equal(panelText.importMode, 'link', 'the book still links');
  // Fetch the HEIC thumbnail from the render frame via its keyed editor thumbnail URL.
  const heicThumbUrl = (await current(page)).photos[heicId];
  assert.ok(heicThumbUrl, 'the HEIC has a thumbnail URL');
  const bookFrame = page.frames().find((frame) => frame.url().includes('/view/') || frame.url().startsWith('imageflow://render')) ?? page.frames()[1];
  const heicThumb = await bookFrame.evaluate(async (url) => {
    const response = await fetch(url);
    if (!response.ok) return response.status;
    const bitmap = await createImageBitmap(await response.blob());
    return { width: bitmap.width, height: bitmap.height };
  }, heicThumbUrl);
  assert.deepEqual(heicThumb, { width: 160, height: 240 }, 'an upright thumbnail of the HEIC');
  const crop = (await current(page)).project.spreads.find(({ id }) => id === 'arriving').pages.left.boxes.hero.crops;
  const replacement = join(external, 'New.png');
  await sharp({ create: { width: 3600, height: 2800, channels: 3, background: '#e4b874' } }).png().toFile(replacement);
  await rename(replacement, photo);
  await waitForPage(page, async (id) => (await window.imageflow.currentProject()).value.photoSizes[id]?.width === 3600, imported.photo);
  assert.deepEqual((await current(page)).project.spreads.find(({ id }) => id === 'arriving').pages.left.boxes.hero.crops, crop);
  const goodPhoto = await readFile(photo);
  await writeFile(photo, goodPhoto.subarray(0, 12));
  await waitForPage(page, async (id) => {
    const source = (await window.imageflow.currentProject()).value.sources['photo:' + id];
    return source.state === 'unreadable' && source.cached;
  }, imported.photo);
  await writeFile(photo, goodPhoto);
  await waitForPage(page, async (id) => (await window.imageflow.currentProject()).value.sources['photo:' + id].state === 'available', imported.photo);
  const markdownReplacement = join(external, 'new.md');
  await writeFile(markdownReplacement, '# Revised externally\n\nA second edition.');
  await rename(markdownReplacement, text);
  await waitForPage(page, async (id) => (await window.imageflow.currentProject()).value.texts[id]?.includes('A second edition.'), imported.markdown);
  // A text renamed where it is, as Obsidian renames a note with its title, is followed to its new name, and back.
  const renamedText = join(external, 'Story – renamed.md');
  const followed = (path) => waitForPage(page, async ({ id, path }) => {
    const { value } = await window.imageflow.currentProject();
    return value.project.texts[id]?.path === path && value.sources['markdown:' + id].state === 'available' && value.texts[id]?.includes('A second edition.');
  }, { id: imported.markdown, path });
  await rename(text, renamedText);
  await followed(renamedText);
  await rename(renamedText, text);
  await followed(text);
  const fileBefore = (await current(page)).sources['file:' + imported.file].digest;
  await writeFile(file, (await readFile(file, 'utf8')).replace('</gpx>', '<!-- external save --></gpx>'));
  await waitForPage(page, async ({ id, before }) => (await window.imageflow.currentProject()).value.sources['file:' + id].digest !== before, { id: imported.file, before: fileBefore });
  await ready(page);
  // An external write during rendering must neither change pinned image bytes nor publish a falsely current PDF.
  const race = join(work, 'Race.pdf');
  const raceReplacement = join(external, 'Race.png');
  await sharp({ create: { width: 3600, height: 2800, channels: 3, background: '#354177' } }).png().toFile(raceReplacement);
  const ownerId = await (await app.browserWindow(page)).evaluate((window) => window.id);
  await app.evaluate(({ BrowserWindow, dialog }, { id, replacement, photo, output }) => {
    dialog.showSaveDialog = async () => ({ canceled: false, filePath: output });
    const fs = process.getBuiltinModule('node:fs');
    const owner = BrowserWindow.fromId(id);
    const send = owner.webContents.send.bind(owner.webContents);
    owner.webContents.send = (channel, ...args) => {
      // Progress is a TaskProgress ({ text, done, total, cancel }) or, from older senders, a string.
      if (channel === 'project:progress' && String(args[0]?.text ?? args[0]).startsWith('Rendering spreads')) {
        fs.renameSync(replacement, photo);
        owner.webContents.send = send;
      }
      return send(channel, ...args);
    };
  }, { id: ownerId, replacement: raceReplacement, photo, output: race });
  let state = await current(page);
  let raced;
  for (let attempt = 0; attempt < 5; attempt++) {
    raced = await page.evaluate((id) => window.imageflow.exportBook(id), (await current(page)).id);
    if (raced.code !== 'BOOK_BUSY' && !raced.error?.includes('while preparing export')) break;
    await new Promise((resolve) => setTimeout(resolve, 250));
  }
  assert.match(raced.error, /Assets changed during export/);
  await reload(page);
  await assert.rejects(stat(race), { code: 'ENOENT' });
  await waitForPage(page, async () => (await window.imageflow.currentProject()).value.sources && !document.querySelector('.preview-state'));
  // Remove all originals. The book stays editable and every source keeps a marked cached view.
  const photoBytes = await readFile(photo); const textBytes = await readFile(text); const fileBytes = await readFile(file); const heicBytes = await readFile(heic);
  await Promise.all([photo, text, file, heic].map((path) => rm(path)));
  await waitForPage(page, async () => Object.values((await window.imageflow.currentProject()).value.sources).filter((source) => (source.kind === 'photo' ? source.locator?.provider === 'linked' : source.linked)).every((source) => source.state === 'missing' && source.cached));
  await ready(page);
  await menuAction(app, 'Assets…');
  const managerWindow = await assetWindow();
  const manager = managerWindow.getByRole('region', { name: 'Assets' });
  await manager.waitFor();
  // A linked-file refresh may still own the book just after the renderer becomes ready.
  // Retry only that explicit busy response; any other error must fail with its actual message.
  const collection = await retryBookRefresh(async () => {
    await manager.getByRole('button', { name: /^Copy All \d+ into Book…$/ }).click();
    const alert = manager.getByRole('alert');
    await alert.waitFor();
    return { error: await alert.innerText(), code: await alert.getAttribute('data-error-code') };
  }, () => ready(page));
  assert.match(collection.error, /Cannot include all assets/);
  await page.screenshot({ path: join(root, '.build/linked-missing-sources.png') });
  await managerWindow.close();
  const checked = await retryBookRefresh(async () => {
    state = await current(page);
    return page.evaluate((id) => window.imageflow.checkBook(id, {}), state.id);
  }, () => ready(page));
  assert.ok(checked.value?.diagnostics.some((finding) => finding.code === 'source-unavailable' && finding.location?.source === imported.photo),
    'A placed linked photo is reported unavailable: ' + imported.photo + '\n' + JSON.stringify(checked));
  // The text and the file are whole in the book's mirror (ADR 0015): one warning for both, and no error of theirs.
  const mirroredFinding = checked.value?.diagnostics.filter((finding) => finding.code === 'source-mirrored');
  assert.equal(mirroredFinding?.length, 1, JSON.stringify(checked));
  assert.deepEqual([mirroredFinding[0].severity, mirroredFinding[0].details.texts, mirroredFinding[0].details.files], ['warning', 1, 1], JSON.stringify(mirroredFinding));
  assert.ok(mirroredFinding[0].occurrences?.some((place) => place.source === imported.markdown), JSON.stringify(mirroredFinding));
  assert.ok(!checked.value.diagnostics.some((finding) => finding.severity === 'error' && [finding.location?.source, finding.location?.parameter].includes(imported.markdown)), JSON.stringify(checked));
  assert.equal(await readFile(join(folder, 'mirror/texts', imported.markdown + '.md'), 'utf8'), String(textBytes));
  const print = join(work, 'Missing-print.pdf');
  await app.evaluate(({ dialog }, filePath) => {
    dialog.showSaveDialog = async () => ({ canceled: false, filePath });
    dialog.showMessageBox = async () => ({ response: 0 });
  }, print);
  const blocked = await page.evaluate((id) => window.imageflow.exportBook(id), state.id);
  assert.equal(blocked.value, null, 'Missing originals require confirmation before export');
  await assert.rejects(stat(print), { code: 'ENOENT' });
  const proof = join(work, 'Missing-proof.pdf');
  await app.evaluate(({ dialog }, filePath) => {
    dialog.showSaveDialog = async () => ({ canceled: false, filePath });
    dialog.showMessageBox = async () => ({ response: 1 });
  }, proof);
  const warned = await page.evaluate((id) => window.imageflow.exportBook(id), (await current(page)).id);
  assert.ok(warned.value, JSON.stringify(warned));
  assert.ok(warned.value.errors.some((finding) => finding.code === 'source-unavailable'));
  await stat(proof);
  assert.match(execFileSync('pdftotext', [proof, '-']).toString(), /ORIGINAL UNAVAILABLE/);
  // With the photos back, the text and the file that are still away print from their mirror: nothing is asked, no
  // error is found and no page is marked.
  await Promise.all([writeFile(photo, photoBytes), writeFile(heic, heicBytes)]);
  await waitForPage(page, async () => Object.values((await window.imageflow.currentProject()).value.sources).every((source) => source.kind === 'photo' ? source.state === 'available' : !source.linked || source.away === 'mirror'));
  await ready(page);
  const mirrorPrint = join(work, 'Mirror-print.pdf');
  await app.evaluate(({ dialog }, filePath) => {
    dialog.showSaveDialog = async () => ({ canceled: false, filePath });
    dialog.showMessageBox = async (...args) => { throw new Error('An export from the mirror asked: ' + JSON.stringify(args.at(-1))); };
  }, mirrorPrint);
  const fromMirror = await retryBookRefresh(async () => page.evaluate(async () => window.imageflow.exportBook((await window.imageflow.currentProject()).value.id)), () => ready(page));
  assert.ok(fromMirror.value, JSON.stringify(fromMirror));
  assert.deepEqual(fromMirror.value.errors, [], 'Texts and files printed from their mirror are no export errors');
  assert.doesNotMatch(execFileSync('pdftotext', [mirrorPrint, '-']).toString(), /ORIGINAL UNAVAILABLE/);
  // The Inspector of a text shown from its copy offers Locate… beside Edit Text…, which keeps the link on this Mac.
  const found = join(external, 'Found.md');
  await writeFile(found, textBytes);
  await app.evaluate(({ dialog }, filePath) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths: [filePath] }); }, found);
  await page.getByRole('tab', { name: /^Texts/ }).click();
  await page.locator('.source-text[data-id="' + imported.markdown + '"]').click();
  const textInspector = page.locator('.source-inspector');
  await textInspector.getByRole('button', { name: 'Edit Text…' }).waitFor();
  const locate = textInspector.getByRole('button', { name: 'Locate…' });
  assert.ok(await locate.isEnabled(), 'Locate… is offered for a text shown from its copy');
  await locate.click();
  await waitForPage(page, async (id) => {
    const { value } = await window.imageflow.currentProject();
    return value.sources['markdown:' + id].state === 'available' && value.project.texts[id].path.endsWith('/Found.md');
  }, imported.markdown);
  await locate.waitFor({ state: 'detached' });
  assert.equal(await textInspector.getByRole('alert').count(), 0);
  await Promise.all([writeFile(text, textBytes), writeFile(file, fileBytes)]);
  await waitForPage(page, async () => Object.values((await window.imageflow.currentProject()).value.sources).every((source) => source.state === 'available'));
  await ready(page);
  await reload(page);
  // An unavailable unused library original is a warning, not a reason to block printing.
  const unused = join(external, 'Unused.png');
  // Another picture than the linked one, which an import would recognise as already in the book (F-044).
  const unusedBytes = await sharp({ create: { width: 320, height: 240, channels: 3, background: '#5a4827' } }).png().toBuffer();
  await writeFile(unused, unusedBytes);
  const unusedImport = await page.evaluate(async (path) => {
    const { value } = await window.imageflow.currentProject();
    return window.imageflow.importFiles(value.id, { kind: 'photo', mode: 'link', paths: [path] });
  }, unused);
  assert.ok(unusedImport.value, JSON.stringify(unusedImport));
  const unusedId = unusedImport.value.imported[0];
  await reload(page);
  await rm(unused);
  await waitForPage(page, async (id) => (await window.imageflow.currentProject()).value.sources['photo:' + id].state === 'missing', unusedId);
  const unusedPrint = join(work, 'Unused-missing-print.pdf');
  await app.evaluate(({ dialog }, filePath) => { dialog.showSaveDialog = async () => ({ canceled: false, filePath }); }, unusedPrint);
  const printable = await page.evaluate((id) => window.imageflow.exportBook(id), (await current(page)).id);
  assert.ok(printable.value, JSON.stringify(printable));
  assert.deepEqual(printable.value.errors, [], 'An unused missing original does not introduce export errors');
  await stat(unusedPrint);
  await writeFile(unused, unusedBytes);
  // Verify that the open editor renders the restored revision through its file watcher.
  await waitForPage(page, async (id) => {
    const { value } = await window.imageflow.currentProject();
    const frame = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
    return value.sources['photo:' + id].state === 'available' && frame?.dataset.revision === value.id;
  }, unusedId);
  // Linked assets show their Linked file badge, and the native context menu copies only the selected original into this book.
  await menuAction(app, 'Assets…');
  const linkedWindow = await assetWindow();
  const linkedRow = linkedWindow.locator('[data-source="photo:' + unusedId + '"]');
  const linkedBadge = linkedRow.locator('.source-origin-linked').getByText('Linked file', { exact: true });
  await linkedBadge.waitFor();
  await app.evaluate(({ Menu, dialog }) => {
    // Copy into Book asks first: it cuts the photo off from its original.
    dialog.showMessageBox = async () => ({ response: 0 });
    Menu.prototype.popup = function ({ callback }) {
      globalThis.assetMenuLabels = this.items.map(({ label }) => label);
      this.items.find(({ label }) => label === 'Copy into Book…').click();
      callback();
    };
  });
  await linkedRow.click({ button: 'right' });
  await waitForPage(linkedWindow, async (id) => !(await window.imageflow.currentProject()).value.photoIndex[id].linked, unusedId);
  assert.deepEqual(await app.evaluate(() => globalThis.assetMenuLabels), ['Quick Look', 'Place on Current Spread', '', 'Show in Finder', 'Copy into Book…', '', 'Remove from Book']);
  await linkedBadge.waitFor({ state: 'detached' });
  await stat(unused);
  await linkedWindow.close();
  // A shared manifest cannot approve a local file, even when its extension is valid for a parameter.
  const unselected = join(external, 'NotChosen.gpx');
  await writeFile(unselected, '<gpx><!-- private dummy fixture --></gpx>');
  const manifestPath = join(folder, 'project.json');
  const manifest = JSON.parse(await readFile(manifestPath, 'utf8'));
  manifest.files.notchosen = { path: unselected, linked: true };
  await writeFile(manifestPath, JSON.stringify(manifest, null, 2));
  await reloadBook(page);
  await reload(page);
  assert.equal((await current(page)).sources['file:notchosen'].state, 'unapproved');
  const loadedFile = () => page.frameLocator('iframe.canvas-live-frame[data-current][data-ready]').locator('body').evaluate(async () =>
    (await (await fetch(location.pathname + '/data')).json()).files.notchosen.text);
  assert.equal(await loadedFile(), undefined);
  const historyBeforeLocate = (await current(page)).history;
  await app.evaluate(({ dialog }, filePath) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths: [filePath] }); }, unselected);
  await menuAction(app, 'Assets…');
  const accessWindow = await assetWindow();
  const accessManager = accessWindow.getByRole('region', { name: 'Assets' });
  const unapprovedRow = accessManager.getByRole('option').filter({ hasText: 'NotChosen.gpx' });
  await unapprovedRow.getByText('Locate to approve', { exact: true }).waitFor();
  await app.evaluate(({ Menu }) => {
    Menu.prototype.popup = function ({ callback }) {
      globalThis.assetMenuLabels = this.items.map(({ label }) => label);
      this.items.find(({ label }) => label === 'Locate…').click();
      callback();
    };
  });
  await unapprovedRow.click({ button: 'right' });
  await accessWindow.waitForFunction(() => !document.querySelector('[data-source="file:notchosen"]')?.textContent.includes('Locate to approve'));
  assert.deepEqual(await app.evaluate(() => globalThis.assetMenuLabels), ['Quick Look', 'Choose Files in a Spread’s Settings', 'Rename… (Copy into Book First)', '', 'Show in Finder', 'Locate…', 'Locate Folder…', 'Copy into Book…', '', 'Remove from Book']);
  assert.deepEqual((await current(page)).history, historyBeforeLocate, 'Locate does not add an empty Undo step');
  await accessWindow.close();
  // Locate publishes a new revision to the open book. Verify that very frame can read the approved file.
  await waitForPage(page, async () => {
    const { value } = await window.imageflow.currentProject();
    const frame = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
    return value?.sources['file:notchosen']?.state === 'available' && frame?.dataset.revision === value.id;
  });
  assert.match(await loadedFile(), /private dummy fixture/);
  // Save a Copy exposes collection as an explicit choice and opens an independent, portable document.
  const portable = join(work, 'Portable.imageflow');
  await app.evaluate(({ dialog }, filePath) => {
    dialog.showSaveDialog = async (...args) => {
      globalThis.duplicateOptions = args.at(-1);
      return { canceled: false, filePath, value: true };
    };
  }, portable);
  const before = new Set(app.windows());
  await menuAction(app, 'Save a Copy…');
  for (let attempt = 0; !app.windows().some((page) => !before.has(page) && page.url() === 'imageflow://editor/'); attempt++) {
    assert.ok(attempt < 300, 'Duplicate opens the copied book');
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  const { control } = await app.evaluate(() => globalThis.duplicateOptions);
  assert.equal(control.label, 'Include all files');
  assert.equal(control.value, true);
  assert.match(control.note, /linked files keep their full paths/);
  const copy = app.windows().find((page) => !before.has(page) && page.url() === 'imageflow://editor/');
  assert.ok(copy);
  await ready(copy);
  const portableState = await current(copy);
  assert.ok(Object.values(portableState.sources).every((source) => !(source.kind === 'photo' ? source.locator?.provider === 'linked' : source.linked) && source.state === 'available'));
  assert.deepEqual(portableState.project.spreads.find(({ id }) => id === 'arriving').pages.left.boxes.hero.crops, crop);
  assert.equal(portableState.project.spreads.find(({ id }) => id === 'arriving').pages.left.boxes.hero.photo, imported.photo);
  await rm(external, { recursive: true });
  await reloadBook(copy);
  await reload(copy);
  assert.ok(Object.values((await current(copy)).sources).every((source) => source.state === 'available'));
  // The copy stores the HEIC as it is.
  assert.match((await current(copy)).photoIndex[heicId].path, /^photos\/.*\.HEIC$/);
  // A note linked from an Obsidian vault is stored with Obsidian's dialect and offers to open there (ADR 0015); a
  // Markdown file from anywhere else stays plain Markdown. The dialect is the book's, so it is format 6.
  const vault = join(work, 'Vault');
  await mkdir(join(vault, '.obsidian'), { recursive: true });
  await mkdir(join(vault, 'Portugal'));
  const note = join(vault, 'Portugal', 'Sagres.md');
  await writeFile(note, 'To [[Sagres|the cape]], ==twice==. %%check the price%%');
  const loose = join(work, 'Loose.md');
  await writeFile(loose, 'To [[Sagres|the cape]].');
  // The book may still be finishing a reload of the sources above, on a slow runner for seconds: a busy answer has not
  // started the import, so it is asked again. So is the answer that the book changed, when the reload replaced the book
  // between reading its ID and the import (seen twice on the packaged-app runner).
  let notes;
  for (const deadline = Date.now() + 30000;;) {
    notes = await page.evaluate(async (paths) => {
      const { value } = await window.imageflow.currentProject();
      return window.imageflow.importFiles(value.id, { kind: 'markdown', paths, mode: 'link' });
    }, [note, loose]);
    if ((notes.code !== 'BOOK_BUSY' && !notes.error?.startsWith('The book changed.')) || Date.now() > deadline) break;
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  assert.ok(notes.value, JSON.stringify(notes));
  const [noteId, looseId] = notes.value.imported;
  const withNotes = await current(page);
  assert.deepEqual(withNotes.project.texts[noteId], { path: note, linked: true, dialect: 'obsidian' });
  assert.deepEqual(withNotes.project.texts[looseId], { path: loose, linked: true });
  assert.equal(withNotes.project.schemaVersion, 6);
  assert.deepEqual(withNotes.sources['markdown:' + noteId].openIn, { id: 'obsidian', label: 'Obsidian' });
  assert.equal(withNotes.sources['markdown:' + looseId].openIn, undefined);
  assert.equal(JSON.parse(await readFile(join(folder, 'project.json'), 'utf8')).schemaVersion, 6);
  // Copied into the book, the note keeps its dialect and is no app's file any more.
  const copied = await page.evaluate((key) => window.imageflow.sourceAction({ action: 'copy', keys: [key] }), 'markdown:' + noteId);
  assert.ok(!copied || !('error' in copied), JSON.stringify(copied));
  const owned = (await current(page)).project.texts[noteId];
  assert.equal(owned.dialect, 'obsidian');
  assert.equal(owned.linked, undefined);
  assert.match(owned.path, /^texts\//);
  assert.equal((await current(page)).sources['markdown:' + noteId].openIn, undefined);
  console.log('Linked photos, Markdown and parameter files, atomic refresh, cached missing states, export consistency, portable Save a Copy and a note from an Obsidian vault passed.');
} catch (error) { console.error(stderr.join('\n')); throw error; }
finally { await closeApp(app); await rm(work, { recursive: true, force: true }); }
