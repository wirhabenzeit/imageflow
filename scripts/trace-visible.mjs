// A visible-window profile (#338): what scrolling the canvas and panning a map cost when the window paints. Every other
// benchmark runs hidden, where nothing is painted or composited. This one shows the window and takes the screen while
// it runs (about a minute), so leave the Mac alone meanwhile.
//
//   npm run build && node scripts/stage-desktop.mjs
//   node scripts/trace-visible.mjs [--app /Applications/ImageFlow.app] [--spreads 21] [--out .build/trace-visible]
//
// The book is the starter with a distinct photo per box and the starter's map spread second, with its real map tiles
// (the network prompt is accepted). Each scenario reports, per document (host: the editor window; book, thumbs,
// layouts: the render frames; editor: the map editor's frame), the frames
// drawn and how many took longer than 17 ms (a missed frame on a 120 Hz display) and 33 ms, from requestAnimationFrame;
// and the working set of the GPU process. A Chromium trace of all processes is written beside the summary, to open in
// chrome://tracing or Perfetto.
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { createGzip } from 'node:zlib';
import { createReadStream, createWriteStream } from 'node:fs';
import { pipeline } from 'node:stream/promises';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { parseArgs } from 'node:util';
import { _electron } from 'playwright-core';
import { benchBook, launchTarget } from './bench-book.mjs';
import { clickPage, closeApp, testBook } from './ui-actions.mjs';

const { values } = parseArgs({ options: {
  app: { type: 'string' }, spreads: { type: 'string', default: '21' }, out: { type: 'string', default: '.build/trace-visible' },
  label: { type: 'string', default: 'run' },
} });
const root = fileURLToPath(new URL('../', import.meta.url));
const out = join(root, values.out);
await mkdir(out, { recursive: true });
const work = await mkdtemp(join(root, '.build', 'trace-'));
const project = join(work, 'Book.imageflow');
await benchBook(project, { spreads: Number(values.spreads), unique: true });
// The starter's map spread, second in the book, as profile-editor places it.
const file = join(project, 'project.json');
const data = JSON.parse(await readFile(file, 'utf8'));
data.spreads.splice(1, 0, { id: 'route', definition: 'map', params: { mapTitle: 'Senja' }, boxes: {},
  elements: { map: { params: { tracks: [{ id: 'senja', track: 'kvaenan' }], longitude: 17.4, latitude: 69.3, zoom: 9 } } } });
await writeFile(file, JSON.stringify(data, null, 2));

const app = await _electron.launch(launchTarget(values.app, root, ['--user-data-dir=' + join(work, 'profile')]));
const wait = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
// Frame intervals per document, from requestAnimationFrame. A hidden or throttled document draws no frames.
// The script can run more than once in a frame, so frames are counted by their timestamp, once each.
await app.context().addInitScript(() => {
  if (window.__frames) return;
  window.__frames = [];
  const tick = (now) => {
    if (now !== window.__lastFrame) {
      if (window.__lastFrame !== undefined) window.__frames.push(now - window.__lastFrame);
      window.__lastFrame = now;
    }
    requestAnimationFrame(tick);
  };
  requestAnimationFrame(tick);
});
// The editor window, and the render frames by their view: book, thumbs, layouts, and editor for the map editor's frame.
const documentOf = (url) => url.includes('/render/') ? new URL(url).searchParams.get('view') ?? 'book'
  : url.startsWith('imageflow://editor') ? 'host' : url.split('?')[0].slice(0, 60);
const gpuMB = () => app.evaluate(({ app }) => Math.round((app.getAppMetrics().find(({ type }) => type === 'GPU')?.memory.workingSetSize ?? 0) / 1024));

const results = [];
try {
  await app.evaluate(({ dialog }) => { dialog.showMessageBox = async () => ({ response: 0, checkboxChecked: false }); });
  const w = await testBook(app, project);
  w.setDefaultTimeout(60000);
  await app.evaluate(({ BrowserWindow }) => { const window = BrowserWindow.getAllWindows().find((window) => window.webContents.getURL() === 'imageflow://editor/'); window.setContentSize(1500, 1000); window.show(); window.focus(); });
  const ready = '.canvas-live-frame[data-current][data-ready]';
  await w.locator(ready).waitFor();
  // Thumbnails, map tiles and the background cover first, so they do not land in the scenarios.
  await wait(15000);

  async function scenario(name, action) {
    for (const frame of w.frames()) await frame.evaluate(() => { window.__frames = []; }).catch(() => {});
    const gpuBefore = await gpuMB();
    const started = Date.now();
    await action();
    const ms = Date.now() - started;
    const documents = {};
    for (const frame of w.frames()) {
      const frames = await frame.evaluate(() => window.__frames ?? []).catch(() => []);
      if (!frames.length) continue;
      const sorted = [...frames].sort((a, b) => a - b);
      const name = documentOf(frame.url());
      documents[name] = { frames: frames.length, fps: Math.round(frames.length / (frames.reduce((sum, value) => sum + value, 0) / 1000)),
        p50: Math.round(sorted[Math.floor(sorted.length / 2)] * 10) / 10, p95: Math.round(sorted[Math.floor(sorted.length * .95)] * 10) / 10,
        max: Math.round(sorted.at(-1)), over17: frames.filter((value) => value > 17).length, over33: frames.filter((value) => value > 33).length, over100: frames.filter((value) => value > 100).length };
    }
    const result = { name, ms, gpuMB: { before: gpuBefore, after: await gpuMB() }, documents };
    console.error(name + ': ' + JSON.stringify(result.documents.host ?? {}) + ' book ' + JSON.stringify(result.documents.book ?? {}));
    results.push(result);
  }

  await app.evaluate(({ contentTracing }) => contentTracing.startRecording({
    included_categories: ['devtools.timeline', 'disabled-by-default-devtools.timeline', 'disabled-by-default-devtools.timeline.frame',
      'toplevel', 'blink', 'cc', 'gpu', 'viz', 'benchmark', 'latencyInfo', 'v8.execute', 'disabled-by-default-devtools.screenshot'],
  }));
  const canvas = await w.locator('.canvas').boundingBox();
  const center = { x: canvas.x + canvas.width / 2, y: canvas.y + canvas.height / 2 };
  await scenario('idle', () => wait(3000));
  await scenario('scroll-canvas', async () => {
    await w.mouse.move(center.x, center.y);
    for (let pass = 0; pass < 2; pass++) for (let i = 0; i < 60; i++) { await w.mouse.wheel(0, pass ? -120 : 120); await wait(16); }
    await wait(1000);
  });
  await scenario('select-map-spread', async () => {
    await w.locator('[aria-label="Spreads"] button[data-spread="route"]').click();
    await wait(2500);
  });
  await scenario('open-map-editor', async () => {
    const map = w.frameLocator(ready).locator('[data-element="map"]');
    await map.scrollIntoViewIfNeeded();
    const box = await map.boundingBox();
    await clickPage(w, box.x + box.width * .7, box.y + box.height * .6);
    await w.locator('.inline-editor.showing').waitFor();
    await wait(3000);
  });
  await scenario('pan-map', async () => {
    const box = await w.locator('.inline-editor.showing').boundingBox();
    const x = box.x + box.width / 2, y = box.y + box.height / 2;
    for (let drag = 0; drag < 4; drag++) {
      await w.mouse.move(x, y);
      await w.mouse.down();
      for (let n = 1; n <= 40; n++) { await w.mouse.move(x + (drag % 2 ? 1 : -1) * n * 6, y + (drag < 2 ? -1 : 1) * n * 3); await wait(16); }
      await w.mouse.up();
      await wait(300);
    }
    await wait(1500);
  });
  await scenario('zoom-map', async () => {
    const box = await w.locator('.inline-editor.showing').boundingBox();
    await w.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
    for (let i = 0; i < 20; i++) { await w.mouse.wheel(0, i < 10 ? -100 : 100); await wait(50); }
    await wait(2000);
  });
  await scenario('close-map-editor', async () => {
    for (let i = 0; i < 3 && await w.locator('.inline-editor').count(); i++) { await w.keyboard.press('Escape'); await wait(200); }
    await w.locator('.inline-editor').waitFor({ state: 'detached' });
    await wait(2000);
  });
  const trace = join(work, 'trace.json');
  await app.evaluate(({ contentTracing }, path) => contentTracing.stopRecording(path), trace);
  await pipeline(createReadStream(trace), createGzip(), createWriteStream(join(out, values.label + '-trace.json.gz')));
  await writeFile(join(out, values.label + '-summary.json'), JSON.stringify({ app: values.app ?? 'staged build', spreads: Number(values.spreads), results }, null, 2));
  console.log(JSON.stringify(results.map(({ name, ms, gpuMB, documents }) => ({ name, ms, gpuMB,
    ...Object.fromEntries(Object.entries(documents).map(([name, { fps, p95, over17, over33, max }]) => [name, { fps, p95, over17, over33, max }])) })), null, 1));
} finally {
  await closeApp(app);
  await rm(work, { recursive: true, force: true });
}
