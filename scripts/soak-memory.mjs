// Memory soak for the release candidate (#338): does memory return to a plateau over a long session, or climb?
//
//   npm run build && node scripts/stage-desktop.mjs
//   node scripts/soak-memory.mjs [--spreads 21] [--rounds 20] [--reopen 10] [--out .build/soak.json]
//
// Phase 1, one session: each round makes 10 document edits (Page numbers on and off, which re-renders every frame),
// adds three spreads and undoes them, opens and closes the Markdown and Assets windows, and enters and leaves a
// presentation. Phase 2 closes and reopens the book --reopen times. After every round and every reopen it waits
// --idle ms, collects garbage in every renderer and samples:
// - the working set of each process, labelled by what it runs (main, GPU, editor, start, render:book, render:thumbs…);
// - the frames each window holds, and the editor's DOM counters (documents, frames, nodes, listeners, JS heap).
//
// The summary compares the median of the first rounds after warm-up with the last ones, per process. A leak shows as a
// steady climb in `total` or in one process, or as render frames and documents that keep accumulating.
// --only limits each round to some of edits, spreads, markdown, assets and presentation, to find what memory follows.
// --sync syncs the book through the folder backend (IMAGEFLOW_SYNC_FOLDER=1, a temporary folder, never iCloud) and waits
//   after each round until it is in sync; the samples add the folder's size.
// --mcp connects an agent through the app's MCP bridge, as smoke-mcp does, which makes five title changes per round.
// --app runs an installed ImageFlow.app (or its executable) instead of the staged build.
// --visible shows the window; hidden windows do not paint, so GPU memory is understated.
import { mkdir, mkdtemp, readdir, rm, stat, writeFile } from 'node:fs/promises';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { _electron } from 'playwright-core';
import { benchBook, launchTarget } from './bench-book.mjs';
import { agentSettings, closeApp, closeSettings, menuAction, nextPresentation, nextWindow, testBook } from './ui-actions.mjs';

const { values } = parseArgs({ options: {
  spreads: { type: 'string', default: '21' }, rounds: { type: 'string', default: '20' }, reopen: { type: 'string', default: '10' },
  idle: { type: 'string', default: '3000' }, only: { type: 'string', default: 'edits,spreads,markdown,assets,presentation' }, out: { type: 'string' }, app: { type: 'string' }, sync: { type: 'boolean' }, mcp: { type: 'boolean' }, visible: { type: 'boolean' }, keep: { type: 'boolean' },
} });
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'soak-'));
const project = join(work, 'Book.imageflow');
const book = await benchBook(project, { spreads: Number(values.spreads), unique: true });

// --expose-gc lets the samples collect garbage in the main process too.
const app = await _electron.launch({
  ...launchTarget(values.app, root, ['--js-flags=--expose-gc', '--user-data-dir=' + join(work, 'profile')]),
  env: { ...process.env, ...(values.visible ? {} : { IMAGEFLOW_HIDE_WINDOW: '1' }), ...(values.sync ? { IMAGEFLOW_SYNC_FOLDER: '1' } : {}) },
});
const syncFolder = join(work, 'Sync');
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const views = ['book', 'thumbs', 'layouts'];
const only = new Set(values.only.split(','));

// Waits until every view shows a frame other than the ones in `before` (by src), that is, the edit's render.
const currentFrames = (w) => w.evaluate((views) => Object.fromEntries(views.map((view) =>
  [view, document.querySelector('iframe.book-frame-' + view + '[data-current]')?.getAttribute('src')])), views);
async function rendered(w, before) {
  for (const view of views) await w.waitForFunction(({ view, old }) => {
    const frame = document.querySelector('iframe.book-frame-' + view + '[data-current][data-ready]');
    return frame && frame.getAttribute('src') !== old;
  }, { view, old: before[view] });
}
async function edit(w, action) {
  const before = await currentFrames(w);
  await action();
  await rendered(w, before);
}

// Collects garbage in every renderer we can reach (the editor and its out-of-process render frames), twice, since
// a first pass can leave finalizers that free more on the second.
async function collectGarbage() {
  for (let pass = 0; pass < 2; pass++) for (const page of app.windows()) {
    for (const frame of page.frames()) {
      const session = await page.context().newCDPSession(frame === page.mainFrame() ? page : frame).catch(() => undefined);
      if (!session) continue;
      await session.send('HeapProfiler.collectGarbage').catch(() => {});
      await session.detach().catch(() => {});
    }
  }
}

// Working set per process, labelled by what runs in it, and the frames each window holds.
const sampleProcesses = () => app.evaluate(({ app, webContents }) => {
  const labels = new Map();
  const label = (pid, name) => { if (pid > 0) labels.set(pid, [...new Set([...(labels.get(pid) ?? []), name])]); };
  const view = (url) => {
    try {
      const parsed = new URL(url);
      if (!/\/render\//.test(parsed.pathname)) return undefined;
      return 'render:' + (parsed.searchParams.get('view') ?? 'book');
    } catch { return undefined; }
  };
  const windows = [];
  for (const contents of webContents.getAllWebContents()) {
    if (contents.isDestroyed()) continue;
    const url = contents.getURL();
    const owner = url.startsWith('imageflow://editor') ? 'editor' + (new URL(url).pathname.replace(/\/$/, '') || '') : view(url) ?? contents.getType();
    label(contents.getOSProcessId(), owner);
    const frames = contents.mainFrame.framesInSubtree;
    for (const frame of frames) { const name = view(frame.url); if (name) label(frame.osProcessId, name); }
    windows.push({ owner, frames: frames.length, renderFrames: frames.filter((frame) => view(frame.url)).length });
  }
  const processes = app.getAppMetrics().map(({ pid, type, memory }) => ({
    pid, type, label: type === 'Tab' ? (labels.get(pid) ?? ['tab']).join('+') : type === 'Browser' ? 'main' : type.toLowerCase(),
    mb: Math.round(memory.workingSetSize / 1024),
  }));
  const { rss, heapUsed, heapTotal, external, arrayBuffers } = process.memoryUsage();
  const mb = (bytes) => Math.round(bytes / 1048576);
  return { processes, windows, main: { rss: mb(rss), heapUsed: mb(heapUsed), heapTotal: mb(heapTotal), external: mb(external), arrayBuffers: mb(arrayBuffers) } };
});

async function sample(phase, index, w) {
  await wait(Number(values.idle));
  await collectGarbage();
  await wait(500);
  await app.evaluate(() => globalThis.gc?.());
  const { processes, windows, main } = await sampleProcesses();
  const byLabel = {};
  for (const { label, mb } of processes) byLabel[label] = (byLabel[label] ?? 0) + mb;
  let dom;
  if (w && !w.isClosed()) {
    const session = await w.context().newCDPSession(w);
    await session.send('Performance.enable');
    const { metrics } = await session.send('Performance.getMetrics');
    const metric = Object.fromEntries(metrics.map(({ name, value }) => [name, value]));
    dom = { documents: metric.Documents, frames: metric.Frames, nodes: metric.Nodes, listeners: metric.JSEventListeners,
      heapMB: Math.round(metric.JSHeapUsedSize / 1048576), heapTotalMB: Math.round(metric.JSHeapTotalSize / 1048576), iframes: await w.evaluate(() => document.querySelectorAll('iframe').length) };
    await session.detach();
  }
  const syncMB = values.sync ? Math.round(await folderSize(syncFolder) / 1048576) : undefined;
  const record = { phase, index, syncMB, totalMB: processes.reduce((sum, { mb }) => sum + mb, 0), processCount: processes.length, byLabel, main, windows, dom };
  console.error(phase + ' ' + index + ': ' + record.totalMB + ' MB in ' + processes.length + ' processes' +
    (syncMB !== undefined ? ', sync folder ' + syncMB + ' MB' : '') + ', main heap ' + main.heapUsed + ' MB, external ' + main.external + ' MB' + (dom ? ', editor ' + dom.documents + ' documents, ' + dom.iframes + ' iframes, ' + dom.heapMB + ' MB heap' : ''));
  return record;
}

async function folderSize(path) {
  let total = 0;
  for (const entry of await readdir(path, { withFileTypes: true }).catch(() => [])) {
    const child = join(path, entry.name);
    total += entry.isDirectory() ? await folderSize(child) : (await stat(child).catch(() => ({ size: 0 }))).size;
  }
  return total;
}

// Sync through a temporary folder, as smoke-sync sets it up: choose the folder, then Start Syncing.
async function startSync(w) {
  await mkdir(syncFolder, { recursive: true });
  await app.evaluate(({ dialog }, folder) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths: [folder] }); }, syncFolder);
  // The benchmark book was not made in this profile: Start Syncing asks to trust it first.
  await app.evaluate(({ dialog }) => {
    dialog.showMessageBox = async (...args) => {
      const { buttons = [] } = args.at(-1);
      return { response: Math.max(0, buttons.findIndex((button) => /^Trust/.test(button))), checkboxChecked: false };
    };
  });
  const chosen = await w.evaluate(() => window.imageflow.chooseSyncFolder());
  if (!chosen.value) throw new Error('No sync folder: ' + JSON.stringify(chosen));
  for (let attempt = 0; !await app.evaluate(({ Menu }) => Menu.getApplicationMenu().getMenuItemById('sync-start')?.enabled); attempt++) {
    if (attempt > 400) throw new Error('Start Syncing stayed disabled');
    await wait(50);
  }
  for (const page of app.windows()) if (page.url() === 'imageflow://editor/sync') await page.close();
  const started = await syncAction(w, 'start');
  if ('error' in started) throw new Error('Start Syncing failed: ' + started.error);
  await inSync(w);
}
async function syncAction(w, action) {
  for (let attempt = 0; ; attempt++) {
    const result = await w.evaluate((action) => window.imageflow.syncAction(action), action);
    if (!('error' in result) || !/finishing another operation/.test(result.error) || attempt > 100) return result;
    await wait(100);
  }
}
async function inSync(w) {
  const state = () => w.evaluate(() => ({ state: document.querySelector('.sync-status')?.getAttribute('data-state'), title: document.querySelector('.sync-status')?.getAttribute('title') }));
  for (const end = Date.now() + 120000; Date.now() < end; await wait(100)) if ((await state()).state === 'in-sync') return;
  throw new Error('The book did not sync within 2 minutes: ' + JSON.stringify(await state()));
}

// An agent on the app's own bridge, configured as Settings → Agents shows it.
let client, agentProject, agentEdits = 0;
async function connectAgent() {
  const settings = await agentSettings(app);
  await settings.getByRole('checkbox', { name: 'Allow agents to use open books', exact: true }).check();
  await settings.getByText('Claude Code and other agents').click();
  const configuration = settings.getByRole('textbox', { name: 'MCP connection configuration' });
  await configuration.waitFor();
  const config = JSON.parse(await configuration.inputValue()).mcpServers.imageflow;
  await closeSettings(app);
  client = new Client({ name: 'ImageFlow memory soak', version: '1.0.0' });
  await client.connect(new StdioClientTransport({ ...config, stderr: 'pipe' }));
  agentProject = (await agent('list_books')).projects[0].project;
}
async function agent(name, args = {}) {
  const response = await client.callTool({ name, arguments: args }, { timeout: 110000 });
  const data = response.structuredContent ?? JSON.parse(response.content.find((content) => content.type === 'text').text);
  return response.isError ? { error: data } : data;
}
// A title change, retried while the book is busy with the editor's own save or a sync.
async function agentEdit() {
  for (let attempt = 0; attempt < 50; attempt++) {
    const revision = (await agent('list_books')).projects.find(({ project }) => project === agentProject)?.revision;
    const result = await agent('apply_book_changes', { project: agentProject, expectedRevision: revision, idempotencyKey: 'soak-' + ++agentEdits,
      label: 'Soak title', operations: [{ op: 'set_title', title: 'Soak ' + agentEdits }] });
    if (!result.error) return;
    await wait(200);
  }
  throw new Error('The agent edit kept failing');
}

const samples = [];
try {
  let w = await testBook(app, project);
  w.setDefaultTimeout(120000);
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(1400, 900));
  await rendered(w, {});
  if (values.sync) await startSync(w);
  if (values.mcp) await connectAgent();
  samples.push(await sample('session', 0, w));

  for (let round = 1; round <= Number(values.rounds); round++) {
    if (await w.locator('.template-controls').getAttribute('open') === null) await w.locator('.template-controls > summary').click();
    const pageNumbers = w.getByRole('checkbox', { name: 'Page numbers', exact: true });
    if (only.has('edits')) for (let i = 0; i < 10; i++) await edit(w, () => pageNumbers.evaluate((input) => input.click()));
    // New Spread adds after the selected spread, and the cover or the last sheet takes none after it.
    if (only.has('spreads')) {
      await w.locator('[aria-label="Spreads"] button[data-spread="s3"]').click();
      for (let i = 0; i < 3; i++) await edit(w, () => menuAction(app, 'Add Spread'));
      for (let i = 0; i < 3; i++) await edit(w, () => menuAction(app, 'Undo Book Edit'));
    }

    if (only.has('markdown')) {
      const [markdown] = await Promise.all([nextWindow(app, 'imageflow://editor/markdown', 20000),
        w.evaluate(() => window.imageflow.showMarkdown({ id: 'arrival' }))]);
      await markdown.getByRole('textbox', { name: 'Markdown source' }).waitFor();
      await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find((window) => window.webContents.getURL() === 'imageflow://editor/markdown')?.close());
      await markdown.waitForEvent('close');
    }

    if (only.has('assets')) {
      const [assets] = await Promise.all([nextWindow(app, 'imageflow://editor/assets', 20000), w.evaluate(() => window.imageflow.showAssets([]))]);
      await assets.waitForLoadState();
      await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().find((window) => window.webContents.getURL() === 'imageflow://editor/assets')?.close());
      await assets.waitForEvent('close');
    }

    if (only.has('presentation')) {
      const opened = nextPresentation(app);
      void opened.catch(() => {});
      const started = await w.evaluate(() => window.imageflow.startPresentation('s3'));
      if (!('value' in started)) throw new Error('Presentation did not start: ' + JSON.stringify(started));
      const presentation = await opened;
      await presentation.waitForFunction(() => document.querySelector('iframe[data-ready]'), undefined, { timeout: 30000 }).catch(() => {});
      // Only the presentation itself may close it (as Escape does there); the editor's request is refused.
      const closed = presentation.waitForEvent('close');
      await presentation.evaluate(() => window.imageflow.closePresentation()).catch(() => {});
      await closed;
    }

    if (values.mcp) for (let i = 0; i < 5; i++) { await agentEdit(); await wait(300); }
    if (values.sync) { await wait(1000); await inSync(w); }

    samples.push(await sample('session', round, w));
  }

  for (let cycle = 1; cycle <= Number(values.reopen); cycle++) {
    await w.close();
    samples.push(await sample('closed', cycle));
    w = await testBook(app, project);
    w.setDefaultTimeout(120000);
    await rendered(w, {});
    samples.push(await sample('reopened', cycle, w));
  }
} finally {
  await client?.close().catch(() => {});
  await closeApp(app);
  if (!values.keep) await rm(work, { recursive: true, force: true });
}

// First rounds after warm-up against the last ones: the median, so a single GC hiccup does not decide.
const median = (list) => { const sorted = [...list].sort((a, b) => a - b); return sorted.length ? sorted[Math.floor((sorted.length - 1) / 2)] : undefined; };
function trend(list) {
  if (list.length < 6) return undefined;
  const span = Math.max(2, Math.floor(list.length / 4));
  const early = list.slice(1, 1 + span), late = list.slice(-span);
  const labels = [...new Set(list.flatMap(({ byLabel }) => Object.keys(byLabel)))].sort();
  const row = (pick) => ({ early: median(early.map(pick)), late: median(late.map(pick)) });
  return {
    totalMB: row((s) => s.totalMB),
    byLabel: Object.fromEntries(labels.map((label) => [label, row((s) => s.byLabel[label] ?? 0)])),
    editorDocuments: row((s) => s.dom?.documents ?? 0), editorHeapMB: row((s) => s.dom?.heapMB ?? 0),
    renderFrames: row((s) => s.windows.reduce((sum, { renderFrames }) => sum + renderFrames, 0)),
  };
}
const summary = { book, sync: !!values.sync, mcp: !!values.mcp, rounds: Number(values.rounds), reopen: Number(values.reopen),
  session: trend(samples.filter(({ phase }) => phase === 'session')),
  closed: trend(samples.filter(({ phase }) => phase === 'closed')),
  reopened: trend(samples.filter(({ phase }) => phase === 'reopened')) };
if (values.out) await writeFile(values.out, JSON.stringify({ summary, samples }, null, 2));
console.log(JSON.stringify(summary, null, 2));
