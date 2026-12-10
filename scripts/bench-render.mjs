// Measures editor rendering cost (issue #11): time from one edit to every book frame being ready, memory, and
// rapid consecutive edits. Builds a book from the starter spreads, optionally with a distinct photo per box.
//
//   npm run build && node scripts/stage-desktop.mjs
//   node scripts/bench-render.mjs --spreads 151 --unique [--visible] [--repeat 5]
//
// With an IMAGEFLOW_PROFILE=1 build, it also reports how long each step of a render took in each view (median over
// --repeat edits), from the imageflow.render.* marks in src/render.tsx, and long tasks in the editor window.
//
// --spreads   spread count (15 ≈ 28 pages, 51 ≈ 100 pages, 151 ≈ 300 pages)
// --unique    copy a photo file per photo box, as in a real book
// --visible   show the window; hidden windows skip painting and can understate the cost
// --app       an installed ImageFlow.app (or its executable) instead of the staged build; render steps need a profiling build
// --repeat    timed single edits, reported as the median (default 1)
// --settle    milliseconds to wait after opening before editing, for background work such as the cover (default 1500)
import { mkdtemp, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { _electron } from 'playwright-core';
import { benchBook, launchTarget } from './bench-book.mjs';
import { testBook } from './ui-actions.mjs';

const { values } = parseArgs({ options: {
  spreads: { type: 'string', default: '15' }, unique: { type: 'boolean' }, visible: { type: 'boolean' },
  repeat: { type: 'string', default: '1' }, settle: { type: 'string', default: '1500' }, app: { type: 'string' },
} });
const root = fileURLToPath(new URL('../', import.meta.url));
const work = await mkdtemp(join(root, '.build', 'bench-'));
const project = join(work, 'Book.imageflow');
const { spreads, pages, photos } = await benchBook(project, { spreads: Number(values.spreads), unique: values.unique });

const app = await _electron.launch({
  ...launchTarget(values.app, root, ['--user-data-dir=' + join(work, 'profile')]),
  env: { ...process.env, ...(values.visible ? {} : { IMAGEFLOW_HIDE_WINDOW: '1' }) },
});
// Render step timings and long tasks, by frame. Recorded only while `marks` is set.
let marks;
await app.context().exposeBinding('__benchRecord', ({ frame }, record) => { marks?.push({ url: frame.url(), ...record }); });
await app.context().addInitScript(() => {
  const emit = (record) => { void window.__benchRecord(record).catch(() => {}); };
  new PerformanceObserver((list) => { for (const e of list.getEntries()) emit({ type: 'longtask', duration: e.duration }); }).observe({ type: 'longtask' });
  new PerformanceObserver((list) => { for (const e of list.getEntries()) if (e.name.startsWith('imageflow.render.')) emit({ type: e.name.slice(17), duration: e.duration }); })
    .observe({ type: 'measure' });
});
const viewOf = (url) => url.includes('view=thumbs') ? 'thumbs' : url.includes('view=layouts') ? 'layouts' : url.startsWith('imageflow://editor') ? 'host' : 'book';
const median = (values) => { const sorted = [...values].sort((a, b) => a - b); return sorted.length ? Math.round(sorted[Math.floor((sorted.length - 1) / 2)]) : undefined; };
const memoryMB = async () => Math.round((await app.evaluate(({ app }) =>
  app.getAppMetrics().reduce((sum, metric) => sum + metric.memory.workingSetSize, 0))) / 1024);
try {
  marks = [];
  const w = await testBook(app, project);
  w.setDefaultTimeout(300000);
  await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(1400, 900));
  await app.evaluate(({ dialog }, folder) => { dialog.showOpenDialog = async () => ({ canceled: false, filePaths: [folder] }); }, project);
  const views = ['book', 'thumbs', 'layouts'];
  const allReady = (page = w) => page.waitForFunction((views) => views.every((view) =>
    document.querySelector('iframe.book-frame-' + view + '[data-current][data-ready]')), views);
  let start = Date.now();
  // When each view of the opened book is first ready, and its render steps.
  const openViewMs = {};
  await Promise.all(views.map((view) => w.waitForFunction((view) =>
    document.querySelector('iframe.book-frame-' + view + '[data-current][data-ready]'), view).then(() => { openViewMs[view] = Date.now() - start; })));
  await allReady();
  const openMs = Date.now() - start;
  // Since 37bcc441 the views show before their pictures have loaded. Also time until the thumbnails near the screen
  // are drawn (the frame loads pictures only near the screen); until then the first open waited for every thumbnail.
  const thumbs = w.frameLocator('iframe.book-frame-thumbs[data-current]').locator('body');
  let thumbsShownMs;
  while (Date.now() - start < 300000) {
    const { total, loaded } = await thumbs.evaluate(() => {
      const images = [...document.images].filter((img) => img.getAttribute('src'));
      return { total: images.length, loaded: images.filter((img) => img.complete && img.naturalWidth).length };
    }).catch(() => ({ total: 0, loaded: -1 }));
    if (total && loaded === total) { thumbsShownMs = Date.now() - start; break; }
    await w.waitForTimeout(50);
  }
  // Photo requests during the open, by view: how many, and when they started and finished (Resource Timing).
  const openRequests = {};
  for (const frame of w.frames()) {
    if (!frame.url().includes('/render/')) continue;
    const entries = await frame.evaluate(() => performance.getEntriesByType('resource')
      .filter(({ name }) => /\/(photo|thumb)\//.test(name))
      .map(({ name, startTime, responseEnd }) => ({ kind: name.match(/\/(photo|thumb)\//)[1], start: Math.round(startTime), end: Math.round(responseEnd) }))).catch(() => []);
    if (!entries.length) continue;
    const durations = entries.map(({ start, end }) => end - start);
    openRequests[viewOf(frame.url())] = { count: entries.length, firstStart: Math.min(...entries.map(({ start }) => start)),
      lastEnd: Math.max(...entries.map(({ end }) => end)), medianMs: median(durations), maxMs: Math.max(...durations),
      kinds: [...new Set(entries.map(({ kind }) => kind))] };
  }
  const openSteps = {};
  for (const { url, type, duration } of marks) {
    if (type === 'longtask') continue;
    const view = viewOf(url);
    openSteps[view] ??= {};
    openSteps[view][type] = Math.round((openSteps[view][type] ?? 0) + duration);
  }
  marks = undefined;
  await w.waitForTimeout(Number(values.settle));
  const idleMB = await memoryMB();
  // Which renderer process runs each view: frames in the editor's process share its main thread.
  const processes = await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().flatMap((window) =>
    window.webContents.mainFrame.framesInSubtree.map((frame) => ({ url: frame.url, pid: frame.osProcessId }))));
  const editorPid = processes.find(({ url }) => url.startsWith('imageflow://editor'))?.pid;
  const viewProcess = Object.fromEntries(processes.filter(({ url }) => url.includes('/render/'))
    .map(({ url, pid }) => [viewOf(url), pid === editorPid ? 'editor' : 'own']));

  // A document parameter changes every page, so the whole book re-renders, as after most edits.
  if (await w.locator('.template-controls').getAttribute('open') === null) await w.locator('.template-controls > summary').click();
  const pageNumbers = w.getByRole('checkbox', { name: 'Page numbers', exact: true });
  // Clicks the element itself: a click at its coordinates lands on the spread list when Book settings has just moved.
  const toggle = () => pageNumbers.evaluate((input) => input.click());
  let peakMB = idleMB;
  const sampler = setInterval(() => { memoryMB().then((value) => { peakMB = Math.max(peakMB, value); }, () => {}); }, 100);
  const edits = [];
  for (let run = 0; run < Number(values.repeat); run++) {
    // Wait for the frame that renders the edit: it has a new URL, while the previous frame stays ready meanwhile.
    const before = await w.evaluate((views) => Object.fromEntries(views.map((view) =>
      [view, document.querySelector('iframe.book-frame-' + view + '[data-current]')?.getAttribute('src')])), views);
    marks = [];
    start = Date.now();
    await toggle();
    const ms = {};
    for (const view of views) {
      await w.waitForFunction(({ view, old }) => {
        const frame = document.querySelector('iframe.book-frame-' + view + '[data-current][data-ready]');
        return frame && frame.getAttribute('src') !== old;
      }, { view, old: before[view] });
      ms[view] = Date.now() - start;
    }
    await w.waitForTimeout(300);
    const steps = {};
    for (const { url, type, duration } of marks) {
      const view = viewOf(url);
      steps[view] ??= {};
      if (type === 'longtask') { steps[view].longtasks = (steps[view].longtasks ?? 0) + 1; steps[view].longestTask = Math.max(steps[view].longestTask ?? 0, Math.round(duration)); }
      else steps[view][type] = (steps[view][type] ?? 0) + duration;
    }
    marks = undefined;
    edits.push({ ms, steps });
    await w.waitForTimeout(500);
  }
  clearInterval(sampler);
  const editMs = Object.fromEntries(views.map((view) => [view, median(edits.map(({ ms }) => ms[view]))]));
  const stepMs = {};
  for (const view of new Set(edits.flatMap(({ steps }) => Object.keys(steps)))) {
    stepMs[view] = Object.fromEntries([...new Set(edits.flatMap(({ steps }) => Object.keys(steps[view] ?? {})))]
      .map((type) => [type, median(edits.map(({ steps }) => steps[view]?.[type] ?? 0))]));
  }

  // Five rapid edits: time until the last one is on screen, then make sure no older render replaces it.
  const book = w.frameLocator('iframe.book-frame-book[data-current]');
  const shows = async (numbered) => (await book.locator('.folio').count().catch(() => -1) > 0) === numbered;
  const expected = !await pageNumbers.isChecked();
  start = Date.now();
  // Waits for each click to show before the next, not for its render.
  for (let i = 0; i < 5; i++) {
    const was = await pageNumbers.isChecked();
    await toggle();
    const clicked = Date.now();
    while (await pageNumbers.isChecked() === was) {
      if (Date.now() - clicked > 10000) throw new Error('Rapid edit ' + (i + 1) + ' did not register within 10 s.');
      await w.waitForTimeout(5);
    }
  }
  while (!await shows(expected)) {
    if (Date.now() - start > 30000) {
      const state = { checked: await pageNumbers.isChecked(), expected, folios: await book.locator('.folio').count().catch(() => -1),
        params: (await w.evaluate(() => window.imageflow.currentProject())).value?.params };
      throw new Error('The last of five rapid edits did not appear within 30 s: ' + JSON.stringify(state));
    }
    await w.waitForTimeout(25);
  }
  const rapid5Ms = Date.now() - start;
  await w.waitForTimeout(1000);
  const finalCorrect = await shows(expected);
  const images = await book.locator('body').evaluate(() => ({
    boxes: document.querySelectorAll('img').length,
    loaded: [...document.images].filter((img) => img.getAttribute('src') && img.complete && img.naturalWidth).length,
  }));
  // Open the book again in the same app, with its photo renditions already made: the usual case.
  await w.close();
  start = Date.now();
  const again = await testBook(app, project);
  again.setDefaultTimeout(300000);
  await allReady(again);
  const reopenMs = Date.now() - start;
  console.log(JSON.stringify({
    spreads, pages, photos, openMs, thumbsShownMs, reopenMs, openViewMs, openSteps, openRequests, process: viewProcess, editMs, stepMs, idleMB, peakMB, rapid5Ms,
    finalCorrect, images,
  }));
} finally {
  await app.close();
  await rm(work, { recursive: true, force: true });
}
