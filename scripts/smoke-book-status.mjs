import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import electron from 'electron';
import { PDFDocument } from 'pdf-lib';
import { _electron } from 'playwright-core';
import { closeApp, testBook } from './ui-actions.mjs';

// #516: the warm book-status frame is reused across edits, so it must not build print-page clones on updates. Those
// clones accumulated in the hidden document; only a print export still needs them.
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'book-status-'));
const folder = join(work, 'Status.imageflow');
const output = join(work, 'Status.pdf');
const source = `import { defineTemplate, mm, p, printFormat, Spread } from 'imageflow';
export default defineTemplate({id:'status-test',version:'1',contract:1,
format:printFormat({label:'Status',trim:{width:mm(100),height:mm(100)},bleed:{all:mm(3),binding:mm(0)},safe:mm(5),ends:'inside-covers',pageCount:{min:2,max:20,step:2}}),
parameters:{note:p.string({label:'Note',default:'First'})},
spreads:{page:{label:'Page',render:(ctx)=><Spread><div data-note={ctx.document.note} style={{position:'absolute',left:'10mm',top:'20mm',width:'60mm',height:'20mm',background:'#284d43'}} /></Spread>}}});
`;
await mkdir(join(folder, 'template'), { recursive: true });
await writeFile(join(folder, 'template/index.tsx'), source);
await writeFile(join(folder, 'project.json'), JSON.stringify({ schemaVersion: 1, title: 'Status', template: { id: 'status-test', version: '1' },
  spreads: [{ id: 'one', definition: 'page' }] }));
await writeFile(join(folder, 'photos.json'), '{}');
const app = await _electron.launch({ executablePath: electron, args: [join(root, '.build/desktop'), '--user-data-dir=' + join(work, 'profile')],
  env: { ...process.env, ELECTRON_RUN_AS_NODE: undefined, IMAGEFLOW_HIDE_WINDOW: '1' } });
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const statusState = () => app.evaluate(async ({ BrowserWindow }) => {
  const windows = BrowserWindow.getAllWindows().filter((window) => !window.isDestroyed() && !window.webContents.isDestroyed() &&
    window.webContents.getURL().includes('view=book-status'));
  if (windows.length !== 1) return { windows: windows.length };
  const window = windows[0];
  try {
    const state = await window.webContents.executeJavaScript(`(() => ({
      ready: window.imageflowRenderStatus?.state === 'ready',
      hasRunner: typeof window.imageflowRunBookStatus === 'function',
      printPages: document.querySelectorAll('.if-print-page').length,
      nodes: document.querySelectorAll('*').length,
      styles: document.querySelectorAll('style').length,
      runs: window.__smokeStatus?.runs ?? 0,
      last: window.__smokeStatus?.last ?? null,
      baseline: window.__smokeStatus?.baseline ?? null,
    }))()`);
    return { windows: 1, id: window.webContents.id, ...state };
  } catch {
    return { windows: 1, id: window.webContents.id, loading: true };
  }
});

async function waitForStatus(matches, message, timeout = 20000) {
  const deadline = Date.now() + timeout;
  let state;
  for (;;) {
    state = await statusState();
    if (state.windows === 1 && !state.loading && matches(state)) return state;
    if (Date.now() > deadline) throw new Error(message + ': ' + JSON.stringify(state));
    await sleep(50);
  }
}

try {
  const page = await testBook(app, folder);
  page.setDefaultTimeout(25000);
  await page.locator('iframe.canvas-live-frame[data-current][data-ready]').waitFor();
  const initial = await waitForStatus((state) => state.ready && state.hasRunner,
    'The warm book-status frame did not finish its first render');
  assert.equal(initial.printPages, 0, 'The warm book-status frame starts without print-page clones');
  const statusWindow = initial.id;

  const hooked = await app.evaluate(async ({ BrowserWindow }) => {
    const window = BrowserWindow.getAllWindows().find((candidate) => candidate.webContents.getURL().includes('view=book-status'));
    if (!window) return false;
    return await window.webContents.executeJavaScript(`(() => {
      const original = window.imageflowRunBookStatus;
      if (typeof original !== 'function') return false;
      const state = window.__smokeStatus = {
        runs: 0, last: null,
        baseline: {
          nodes: document.querySelectorAll('*').length,
          styles: document.querySelectorAll('style').length,
          sheets: document.querySelectorAll('.if-sheet').length,
        },
      };
      window.imageflowRunBookStatus = async function (...args) {
        const result = await original.apply(this, args);
        state.runs++;
        state.last = {
          state: result.status.state,
          printPages: document.querySelectorAll('.if-print-page').length,
          nodes: document.querySelectorAll('*').length,
          styles: document.querySelectorAll('style').length,
          sheets: document.querySelectorAll('.if-sheet').length,
          sheetNote: document.querySelector('.if-sheet [data-note]')?.getAttribute('data-note') ?? '',
        };
        return result;
      };
      return true;
    })()`);
  });
  assert.equal(hooked, true, 'The initial book-status frame installs its warm-update runner');

  await page.locator('.template-controls > summary').click();
  const note = page.getByLabel('Note', { exact: true });
  await note.waitFor();
  const updates = 4;
  for (let index = 1; index <= updates; index++) {
    const before = await waitForStatus((state) => state.id === statusWindow && state.ready && Number.isInteger(state.runs),
      'The warm book-status frame was unavailable before edit ' + index);
    const value = 'Note ' + index;
    await note.fill(value);
    await note.blur();
    const updated = await waitForStatus((state) => state.runs > before.runs && state.last?.state === 'ready',
      'Edit ' + index + ' did not update the warm book-status frame');
    assert.equal(updated.id, statusWindow, 'Ordinary edits reuse the warm book-status frame');
    assert.equal(updated.last.printPages, 0, 'Book-status update ' + index + ' builds no print-page clones');
    assert.equal(updated.last.nodes, updated.baseline.nodes, 'Book-status update ' + index + ' keeps the document node count flat');
    assert.equal(updated.last.styles, updated.baseline.styles, 'Book-status update ' + index + ' adds no print stylesheet');
    assert.equal(updated.last.sheets, updated.baseline.sheets, 'Book-status update ' + index + ' keeps the sheet count');
    assert.equal(updated.last.sheetNote, value, 'Book-status update ' + index + ' renders the edited book');
  }
  const settled = await statusState();
  assert.equal(settled.windows, 1);
  assert.equal(settled.printPages, 0, 'The settled warm frame has no accumulated print-page clones');

  // Print export still builds its own print pages from the edited book.
  await app.evaluate(({ dialog }, filePath) => {
    globalThis.statusExportPrompts = [];
    dialog.showSaveDialog = async () => ({ canceled: false, filePath });
    dialog.showMessageBox = async (_owner, options) => { globalThis.statusExportPrompts.push(options); return { response: 0 }; };
  }, output);
  let exported;
  for (let attempt = 0; attempt < 10; attempt++) {
    exported = await page.evaluate(async () => {
      const { value } = await window.imageflow.currentProject();
      return window.imageflow.exportBook(value.id);
    });
    if (exported.value || !/Assets changed while preparing export/.test(exported.error ?? '')) break;
    await sleep(200);
  }
  assert.ok(exported.value, JSON.stringify({ exported, prompts: await app.evaluate(() => globalThis.statusExportPrompts) }));
  assert.deepEqual(exported.value.errors, [], JSON.stringify(exported.value.errors));
  const pdf = await PDFDocument.load(await readFile(output));
  assert.equal(pdf.getPageCount(), 2, 'The print PDF still exports every page of the edited book');
  console.log('Warm book-status updates and print export passed: ' + updates + ' edits left no print-page clones; PDF has 2 pages.');
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
