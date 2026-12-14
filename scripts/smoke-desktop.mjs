import { packagedMacApp, packagedMacExecutable } from './mac-paths.mjs';
import { noticesName } from './generate-notices.mjs';
import { menuAction, exportAction, testBook } from './ui-actions.mjs';
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { cp, mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electronPath from 'electron';
import { PDFDocument } from 'pdf-lib';
import { _electron } from 'playwright-core';

const root = fileURLToPath(new URL('../', import.meta.url));
const build = join(root, '.build');
await mkdir(build, { recursive: true });
const runDir = await mkdtemp(join(build, 'smoke-'));
const output = join(runDir, 'field-notes-proof.pdf');
const packaged = process.argv.includes('--packaged');

function printCheck(binary, args) {
  try {
    return execFileSync(binary, args);
  } catch (error) {
    if (error.code === 'ENOENT') throw new Error('Install Poppler to run the desktop proof checks.');
    throw error;
  }
}

function checkProof(pdf, previewLines) {
  const pages = pdf.getPages();
  assert.equal(pages.length, 2);
  const points = (mm) => mm * 72 / 25.4;
  const gross = { x: 0, y: 0, width: points(293), height: points(296) };
  for (const [index, page] of pages.entries()) {
    assert.deepEqual(page.getMediaBox(), gross);
    assert.deepEqual(page.getCropBox(), gross);
    assert.deepEqual(page.getBleedBox(), gross);
    const trim = page.getTrimBox();
    assert.ok(Math.abs(trim.width - points(290)) < 1e-6);
    assert.ok(Math.abs(trim.height - points(290)) < 1e-6);
    assert.equal(trim.x, points(index === 0 ? 3 : 0));
    assert.equal(trim.y, points(3));
  }

  const text = printCheck('pdftotext', ['-f', '2', '-l', '2', '-layout', output, '-']).toString()
    .split('\n').map((line) => line.trim()).filter(Boolean);
  const start = text.indexOf(previewLines[0]);
  assert.notEqual(start, -1);
  assert.deepEqual(text.slice(start, start + previewLines.length), previewLines);

  // Correct page boxes alone do not catch Chromium shrinking the artwork.
  const raster = printCheck('pdftoppm', ['-f', '1', '-l', '1', '-r', '30', output]);
  const header = /^P6\n(\d+) (\d+)\n255\n/.exec(raster.subarray(0, 64).toString());
  assert.ok(header, 'Expected a colour proof raster.');
  const [, width, height] = header.map(Number);
  const pixel = (x, y) => header[0].length + 3 * (Math.floor(y * height) * width + Math.floor(x * width));
  for (const [x, y] of [[0.98, 0.5], [0.5, 0.98]]) {
    const offset = pixel(x, y);
    assert.ok(raster.subarray(offset, offset + 3).some((channel) => channel < 245), 'The photo must reach the bleed.');
  }
}

let instance;
try {
  instance = await _electron.launch({
    executablePath: packaged
      ? packagedMacExecutable(root)
      : electronPath,
    args: [...(packaged ? [] : [join(build, 'desktop')]), '--user-data-dir=' + join(runDir, 'profile')],
    env: { ...process.env, IMAGEFLOW_HIDE_WINDOW: '1' },
    timeout: 15000,
  });
  const chooser = await instance.firstWindow();
  assert.equal(await chooser.getByRole('button', { name: 'Explore a Sample', exact: true }).count(), 0);
  const fixture = join(runDir, 'FieldNotes.imageflow');
  await cp(join(root, 'tests/fixtures/field-notes'), fixture, { recursive: true, filter: (path) => !path.includes('/.imageflow') });
  // The Canvas Layout and Photos submenus are available with a book only, like the items in them.
  const viewSubmenus = () => instance.evaluate(({ Menu }) => ['canvas-layout', 'photos-view'].map((id) => Menu.getApplicationMenu().getMenuItemById(id)?.enabled));
  assert.deepEqual(await viewSubmenus(), [false, false]);
  const window = await testBook(instance, fixture);
  window.setDefaultTimeout(15000);
  assert.deepEqual(await viewSubmenus(), [true, true]);
  const status = window.locator('.status');
  const expectStatus = async (message) => {
    await window.waitForFunction((message) => /status-error/.test(document.querySelector('.status')?.className ?? '')
      || document.querySelector('.status')?.textContent === message, message);
    assert.equal(await status.textContent(), message);
  };

  await expectStatus('');
  // Help ends with Acknowledgements, and the third-party notices it opens are in this build.
  assert.equal(await instance.evaluate(({ Menu }) => Menu.getApplicationMenu().items.find((item) => item.role === 'help').submenu.items.at(-1).label), 'Acknowledgements');
  const notices = await readFile(join(packaged ? join(packagedMacApp(root), 'Contents/Resources/app.asar.unpacked') : join(build, 'desktop'), noticesName), 'utf8');
  for (const expected of ['sharp ', 'LGPL-3.0-or-later', 'react-dom ', 'maplibre-gl ', 'SIL OPEN FONT LICENSE']) assert.ok(notices.includes(expected), 'The third-party notices name ' + expected.trim());
  // Sync ships (#283) but is off until a backend is set up: File → Sync offers Set Up Sync…, and a sync action on a book
  // changes nothing.
  assert.deepEqual(await instance.evaluate(({ Menu }) => ['sync-now', 'sync-start', 'sync-stop', 'sync-setup'].map((id) => Menu.getApplicationMenu().getMenuItemById(id)?.enabled)),
    [false, false, false, true]);
  // Window → Synced Books is available even before setup.
  assert.deepEqual(await instance.evaluate(({ Menu }) => ['sync-setup', 'sync-manage'].map((id) => Menu.getApplicationMenu().getMenuItemById(id)?.visible)), [true, true]);
  // The book's own template actions are in Book, the library in Window, and the import setting follows the imports.
  const menuLabels = (menu) => instance.evaluate(({ Menu }, menu) => Menu.getApplicationMenu().items.find(({ label }) => label === menu).submenu.items
    .filter(({ visible }) => visible).map(({ label, type }) => type === 'separator' ? '-' : label), menu);
  assert.deepEqual(await menuLabels('Book'), ['New Spread', 'Duplicate Spread', 'Delete Spread', '-', 'Move Up', 'Move Down', 'Move to Start', 'Move to End', 'Swap Pages',
    '-', 'Check Book', '-', 'Template']);
  assert.deepEqual(await instance.evaluate(({ Menu }) => Menu.getApplicationMenu().getMenuItemById('book-template').submenu.items.map(item => item.label)),
    ['Rebuild Template Dependencies', 'Stop Trusting This Book’s Template…']);
  assert.equal(await instance.evaluate(({ Menu }) => Menu.getApplicationMenu().items.some(item => item.label === 'Templates')), false);
  assert.deepEqual(await instance.evaluate(({ Menu }) => Menu.getApplicationMenu().items.find(item => item.role === 'windowmenu').submenu.items
    .filter(item => ['window-assets', 'window-templates', 'sync-manage'].includes(item.id)).map(item => item.label)),
    ['Assets', 'Templates', 'Synced Books']);
  assert.equal((await menuLabels('View')).includes('Photos'), false);
  assert.deepEqual(await menuLabels('Assets'), ['Import…', 'Import Selected from Lightroom Classic…', 'Import from Photos…', 'Copy Imported Files into Book', '-', 'Photos', 'Manage Assets…']);
  assert.deepEqual((await menuLabels('View')).filter((label) => /Zoom|Size/.test(label)), ['Actual Size', 'Zoom to Fit', 'Zoom In', 'Zoom Out']);
  assert.match((await window.evaluate(() => window.imageflow.syncAction('stop'))).error ?? '', /does not sync on this Mac/);
  assert.match((await window.evaluate(() => window.imageflow.syncAction('download'))).error ?? '', /not set up/);
  await window.waitForFunction(() => document.querySelector('iframe.canvas-live-frame[data-current][data-ready]'));
  const previewLines = await window.frameLocator('iframe.canvas-live-frame[data-current]').locator('[data-box="story"]').evaluate((box) => {
    const walker = document.createTreeWalker(box, NodeFilter.SHOW_TEXT);
    const lines = new Map();
    while (walker.nextNode()) {
      const node = walker.currentNode;
      for (let i = 0; i < node.length; i++) {
        const range = document.createRange();
        range.setStart(node, i);
        range.setEnd(node, i + 1);
        const y = Math.round(range.getBoundingClientRect().y);
        lines.set(y, (lines.get(y) ?? '') + node.data[i]);
      }
    }
    return [...lines.values()].map((line) => line.trim()).filter(Boolean);
  });
  assert.ok(previewLines.length > 1);

  // Use the real IPC and exporter while giving the native dialog a deterministic destination.
  await instance.evaluate(({ dialog }, path) => {
    dialog.showSaveDialog = async () => ({ canceled: false, filePath: path });
    dialog.showMessageBox = async (_owner, options) => { globalThis.exportConfirmation = options; return { response: 0 }; };
  }, output);
  await exportAction(window);
  await window.locator('.export-button:not([data-exporting]):enabled').waitFor();
  await assert.rejects(readFile(output), { code: 'ENOENT' });
  const confirmation = await instance.evaluate(() => globalThis.exportConfirmation);
  assert.equal(confirmation.message, 'Export PDF with errors?');
  assert.deepEqual(confirmation.buttons, ['Cancel', 'Export Anyway']);
  assert.equal(confirmation.defaultId, 0);
  assert.match(confirmation.detail, /Page count is 2/);
  await instance.evaluate(({ dialog, Menu }) => {
    if (Menu.getApplicationMenu().getMenuItemById('print')) throw new Error('Separate print export still exists');
    dialog.showMessageBox = async () => ({ response: 1 });
  });
  await exportAction(window);
  // The short sample is invalid for printing; book-end validation can add further diagnostics.
  await window.waitForFunction(() => document.querySelector('.status-error') ||
    document.querySelector('.status')?.textContent?.startsWith('PDF saved'), null, { timeout: 45000 });
  assert.match(await status.textContent(), /^PDF saved\./);
  await window.waitForFunction(() => /Book check · [1-9]\d* errors?/.test(document.querySelector('.book-check-toggle')?.getAttribute('title') ?? ''));
  await window.locator('.book-check-toggle').click();
  // A row says what it is about when it is opened.
  await window.locator('.book-check-panel .bc-head', { hasText: 'Pages to fit the format before export' }).click();
  assert.match(await window.locator('.book-check-panel').textContent(), /Page count is 2\./);
  await window.locator('.book-check-toggle').click();
  checkProof(await PDFDocument.load(await readFile(output)), previewLines);

  const project = join(runDir, 'project.imageflow');
  await mkdir(project);
  await writeFile(join(project, 'project.json'), '{"schemaVersion":0}');
  await writeFile(join(project, 'photos.json'), '{}');
  await instance.evaluate(({ dialog }, folder) => {
    dialog.showOpenDialog = async () => ({ canceled: false, filePaths: [folder] });
  }, project);
  await menuAction(instance, 'Open project…');
  await window.locator('.status-error').waitFor();
  assert.match(await status.textContent(), /project\.json.*schemaVersion/);
  assert.equal(await (await instance.browserWindow(window)).evaluate((window) => window.getTitle()), 'Senja · Field Notes');

  await menuAction(instance, 'Reload');
  await window.waitForFunction(() => document.querySelector('iframe.canvas-live-frame[data-current][data-ready]'));
  console.log('ImageFlow desktop smoke test passed.');
} finally {
  await instance?.close();
  await rm(runDir, { recursive: true, force: true });
}
