// Compares canvas interaction in the shipping Electron editor with the native AppKit canvas of the CEF + Node hybrid
// (#519), on the same starter book, with the same 60 Hz input schedule. See README.md.
//
//   node spikes/canvas-bench/bench.mjs [--reps N] [--only pinch,scroll] [electron] [native]
//
// Needs a Vite build, `node scripts/stage-desktop.mjs` and `bash spikes/cef/build.sh`; builds the recorder itself.
// Writes raw captures and per-run metrics under .build/canvas-bench/<timestamp>/ and prints a summary table.
import { execFileSync, spawn } from 'node:child_process';
import { appendFileSync, mkdirSync, writeFileSync } from 'node:fs';
import { mkdtemp, mkdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import electron from 'electron';
import { _electron } from 'playwright-core';
import { copySample } from '../../desktop/sample-book.mjs';
import { analyze, markdown } from './analyze.mjs';

const args = process.argv.slice(2);
const option = (name, fallback) => { const i = args.indexOf(name); return i < 0 ? fallback : args.splice(i, 2)[1]; };
const reps = Number(option('--reps', 3));
const only = option('--only', '')?.split(',').filter(Boolean);
// --dry checks the drivers without recording (it works with the screen locked): it prints what each app reported.
const dry = args.includes('--dry') && !!args.splice(args.indexOf('--dry'), 1);
const targets = args.length ? args : ['electron', 'native'];

// Keep the display awake and the screen unlocked for the whole run: nothing is composited behind the lock screen.
// `-u` declares the user active, which also holds off an idle lock that `-d` alone does not; it needs a timeout.
if (!dry) {
  const awake = spawn('caffeinate', ['-d', '-i', '-u', '-t', '7200'], { stdio: 'ignore' });
  awake.unref();
  process.on('exit', () => awake.kill());
}

const out = resolve('.build/canvas-bench', new Date().toISOString().replace(/[:.]/g, '-'));
mkdirSync(out, { recursive: true });
const recorderBinary = resolve('.build/canvas-bench/recorder');
execFileSync('swiftc', ['-O', '-parse-as-library', 'spikes/canvas-bench/Recorder.swift', '-o', recorderBinary], { stdio: 'inherit' });

// The same spread in both, "The coast" (pages 4–5): Electron's canvas starts with the cover, the native one with the
// first spread.
const SHEET = { electron: 3, native: 2 };
const SIZE = [1100, 840];

// ---- input schedules, one entry per 60 Hz tick ----

const idle = (n) => Array.from({ length: n }, () => ({ t: 'idle' }));
function pinch(P, stall) {
  const ticks = [
    ...Array.from({ length: 30 }, () => ({ t: 'pinch', d: 2 ** (1 / 30), x: P.x, y: P.y })),
    ...idle(18),
    ...Array.from({ length: 30 }, () => ({ t: 'pinch', d: 2 ** (-1 / 30), x: P.x, y: P.y })),
    ...idle(60),
  ];
  if (stall) ticks.splice(8, 1, { ...ticks[8], stall });
  return ticks;
}
function fling(direction, P) {
  const drag = Array.from({ length: 12 }, (_, i) => ({ t: 'scroll', dy: 40 * direction, phase: i === 0 ? 1 : 2, x: P.x, y: P.y }));
  const momentum = Array.from({ length: 60 }, (_, k) => ({ t: 'scroll', dy: 80 * 0.95 ** k * direction, phase: 0, momentum: k === 0 ? 1 : k === 59 ? 3 : 2, x: P.x, y: P.y }));
  return [...drag, { t: 'scroll', dy: 0, phase: 4, x: P.x, y: P.y }, ...momentum];
}
function scroll(P, stall) {
  const ticks = [...fling(1, P), ...idle(30), ...fling(-1, P), ...idle(90)];
  if (stall) ticks.splice(6, 1, { ...ticks[6], stall });
  return ticks;
}
function resize() {
  const step = (from, to, n) => Array.from({ length: n }, (_, i) => ({ t: 'resize', size: [Math.round(from + (to - from) * (i + 1) / n), SIZE[1]] }));
  return [...step(SIZE[0], 1500, 60), ...idle(30), ...step(1500, SIZE[0], 60), ...idle(60)];
}

// Stalls: `editor` is the web renderer that runs the editor (Electron's whole UI, or the editor embedded in the native
// canvas); `sheet` is Electron's live-sheet frame; `service` is the hybrid's Node document service. 500 ms each.
const scenarios = [
  { name: 'pinch', make: (P) => pinch(P) },
  { name: 'pinch, editor stall', make: (P) => pinch(P, { target: 'editor', ms: 500 }) },
  { name: 'pinch, sheet stall', make: (P) => pinch(P, { target: 'sheet', ms: 500 }), apps: ['electron'] },
  { name: 'scroll', make: (P) => scroll(P) },
  { name: 'scroll, editor stall', make: (P) => scroll(P, { target: 'editor', ms: 500 }) },
  { name: 'scroll, service stall', make: (P) => scroll(P, { target: 'service', ms: 500 }), apps: ['native'] },
  { name: 'resize', make: () => resize() },
].filter((s) => !only?.length || only.some((o) => s.name.startsWith(o)));

/** A pinch anchor on the cached sheet below the live one, and a point on the live sheet, both near their shared edge. */
function points(geometry) {
  const live = geometry.sheets[geometry.live];
  const next = geometry.sheets[geometry.live + 1];
  const [cx, , cw] = geometry.canvas;
  return {
    P: { x: cx + cw * 0.55, y: next[1] + next[3] * 0.12 },
    Q: { x: cx + cw * 0.4, y: live[1] + live[3] * 0.88 },
  };
}

// ---- recorder ----

function startRecorder(pid, dir) {
  const child = spawn(recorderBinary, [String(pid), dir], { stdio: ['pipe', 'pipe', 'inherit'] });
  const lines = createInterface({ input: child.stdout });
  const waiting = [];
  lines.on('line', (line) => waiting.shift()?.(line));
  const next = () => new Promise((done) => waiting.push(done));
  const command = async (text) => { const reply = next(); child.stdin.write(text + '\n'); const line = await reply; if (line.startsWith('error')) throw new Error(line); return line; };
  return { ready: next().then((line) => { if (!line.startsWith('ready')) throw new Error('recorder: ' + line); return line; }), command, close: () => child.stdin.end() };
}

// ---- Electron: the shipping editor ----

async function electronTarget(dir) {
  const book = join(dir, 'Bench.imageflow');
  await copySample(resolve('sample/starter'), book);
  const env = { ...process.env };
  delete env.ELECTRON_RUN_AS_NODE;
  delete env.IMAGEFLOW_HIDE_WINDOW;
  const app = await _electron.launch({ executablePath: electron, env, args: [resolve('.build/desktop'), '--user-data-dir=' + join(dir, 'profile'), book] });
  const page = await app.firstWindow();
  await page.waitForURL('imageflow://editor/');
  await page.waitForSelector('main.canvas .stage[data-ready]');
  await page.waitForSelector('iframe.canvas-live-frame[data-current][data-ready]', { timeout: 60000 });
  // Electron captures a sheet's artwork when the sheet comes near the viewport, and the native canvas renders every
  // preview in a background pass. Scroll through the book once so a scroll measures showing artwork on revisits, not
  // capturing it.
  for (let step = 0; ; step++) {
    const done = await page.evaluate(() => {
      const canvas = document.querySelector('main.canvas');
      const sheets = [...canvas.querySelectorAll('.canvas-sheet')];
      if (sheets.every((sheet) => sheet.dataset.artworkRevision)) return true;
      canvas.scrollTop += canvas.clientHeight * 0.8;
      return false;
    });
    if (done) break;
    if (step > 120) throw new Error('Electron did not capture every sheet');
    await sleep(1000);
  }
  const pid = app.process().pid;

  const geometry = () => app.evaluate(async ({ BrowserWindow }) => {
    const window = BrowserWindow.getAllWindows().find((w) => w.webContents.getURL() === 'imageflow://editor/');
    const content = window.getContentBounds();
    const geometry = await window.webContents.executeJavaScript(`(() => {
      const r = (e) => { const b = e.getBoundingClientRect(); return [b.left, b.top, b.width, b.height]; };
      const canvas = document.querySelector('main.canvas');
      const frames = [...canvas.querySelectorAll('.canvas-sheet-frame')];
      const live = frames.findIndex((f) => f.querySelector('iframe.canvas-live-frame[data-current]'));
      return { canvas: r(canvas), sheets: frames.map(r), live, zoom: document.querySelector('.canvas-zoom-value')?.textContent };
    })()`);
    const shift = ([x, y, w, h]) => [x + content.x, y + content.y, w, h];
    return { window: [content.x, content.y, content.width, content.height], canvas: shift(geometry.canvas), sheets: geometry.sheets.map(shift), live: geometry.live, zoom: geometry.zoom };
  });

  async function prepare({ sheet, bottom }) {
    await app.evaluate(({ BrowserWindow }, size) => {
      const window = BrowserWindow.getAllWindows().find((w) => w.webContents.getURL() === 'imageflow://editor/');
      window.setAlwaysOnTop(true, 'floating');
      window.setContentBounds({ x: 120, y: 80 + 28, width: size[0], height: size[1] });
      window.show();
    }, SIZE);
    const fit = page.getByRole('button', { name: 'Return to Fit', exact: true });
    if (await fit.isVisible().catch(() => false)) await fit.click();
    await page.waitForFunction(() => !document.querySelector('main.canvas .stage')?.style.transform);
    const selected = await page.evaluate((sheet) => {
      const target = document.querySelectorAll('button.cover-thumb, button.spread-thumb')[sheet];
      const live = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
      if (live?.dataset.spread !== target.dataset.spread) target.click();
      return target.dataset.spread;
    }, sheet);
    await page.waitForFunction((spread) => document.querySelector('iframe.canvas-live-frame[data-current][data-ready]')?.dataset.spread === spread, selected, { timeout: 30000 });
    await page.evaluate(({ sheet, bottom }) => {
      const canvas = document.querySelector('main.canvas');
      const frame = canvas.querySelectorAll('.canvas-sheet-frame')[sheet];
      const c = canvas.getBoundingClientRect();
      canvas.scrollTop += frame.getBoundingClientRect().bottom - c.top - c.height * bottom;
    }, { sheet, bottom });
    await sleep(1500);
    return geometry();
  }

  async function run(ticks) {
    // Per-frame samples in the editor's renderer: visible cached sheets without artwork, the reading position, the zoom.
    await page.evaluate(() => {
      const canvas = document.querySelector('main.canvas');
      const stage = canvas.querySelector('.stage');
      const frames = () => [...canvas.querySelectorAll('.canvas-sheet-frame')];
      const center = () => { const c = canvas.getBoundingClientRect(); return { x: c.left + c.width / 2, y: c.top + c.height / 2, c }; };
      const { x, y } = center();
      const list = frames();
      const index = Math.max(0, list.findLastIndex((f) => f.getBoundingClientRect().top <= y));
      const b0 = list[index].getBoundingClientRect();
      const anchor = { index, u: (x - b0.left) / b0.width, v: (y - b0.top) / b0.height };
      const width0 = stage.getBoundingClientRect().width;
      const samples = [];
      window.__bench = { samples, running: true };
      const tick = () => {
        if (!window.__bench.running) return;
        const { x, y, c } = center();
        const all = frames();
        let blank = 0;
        for (const frame of all) {
          const b = frame.getBoundingClientRect();
          // The live sheet, and a cover without a layout, which has no artwork.
          if (b.bottom < c.top || b.top > c.bottom || frame.querySelector('iframe.canvas-live-frame[data-current][data-ready]') ||
            frame.closest('.canvas-sheet-cover-unset')) continue;
          const image = frame.querySelector('img.artwork-preview-image');
          if (!image || !image.complete || !image.naturalWidth) blank++;
        }
        const b = all[anchor.index].getBoundingClientRect();
        samples.push({ t: performance.timeOrigin + performance.now(), blank,
          anchor: [b.left + anchor.u * b.width - x, b.top + anchor.v * b.height - y], zoom: stage.getBoundingClientRect().width / width0 });
        requestAnimationFrame(tick);
      };
      requestAnimationFrame(tick);
    });
    const events = await app.evaluate(async ({ BrowserWindow }, ticks) => {
      const window = BrowserWindow.getAllWindows().find((w) => w.webContents.getURL() === 'imageflow://editor/');
      const content = window.getContentBounds();
      const frames = window.webContents.mainFrame.framesInSubtree;
      const sheetFrame = frames.find((f) => f !== window.webContents.mainFrame && f.url.includes('render'));
      const busy = (ms) => `(() => { const end = performance.now() + ${ms}; while (performance.now() < end) {} })()`;
      const now = () => process.hrtime.bigint();
      const interval = 16_666_667n;
      const start = now() + interval;
      const events = [];
      for (let i = 0; i < ticks.length; i++) {
        const due = start + BigInt(i) * interval;
        const wait = Number(due - now()) / 1e6;
        if (wait > 0) await new Promise((r) => setTimeout(r, wait));
        while (now() < due) { /* the last fraction of a millisecond */ }
        const tick = ticks[i];
        const at = now();
        const x = tick.x - content.x, y = tick.y - content.y;
        if (tick.t === 'pinch') {
          // A trackpad pinch reaches the page as ctrl-wheel events; deltaY here is the inverse of the DOM's deltaY,
          // and the canvas zooms by exp(-domDeltaY * 0.01).
          window.webContents.sendInputEvent({ type: 'mouseWheel', x: Math.round(x), y: Math.round(y), deltaX: 0, deltaY: Math.log(tick.d) * 100,
            modifiers: ['control'], hasPreciseScrollingDeltas: true, canScroll: true });
        } else if (tick.t === 'scroll') {
          if (tick.dy) window.webContents.sendInputEvent({ type: 'mouseWheel', x: Math.round(x), y: Math.round(y), deltaX: 0, deltaY: -tick.dy,
            hasPreciseScrollingDeltas: true, canScroll: true });
        } else if (tick.t === 'resize') {
          window.setContentBounds({ x: content.x, y: content.y, width: tick.size[0], height: tick.size[1] });
        }
        if (tick.stall) {
          const target = tick.stall.target === 'sheet' ? sheetFrame : window.webContents;
          target?.executeJavaScript(busy(tick.stall.ms)).catch(() => {});
        }
        events.push({ i, t: String(at) });
      }
      return { events, offset: String(BigInt(Math.round(Date.now() * 1e6)) - now()), sheetFrame: sheetFrame?.url };
    }, ticks);
    await sleep(100);
    const samples = await page.evaluate(() => { window.__bench.running = false; return window.__bench.samples; });
    const offset = BigInt(events.offset);
    return {
      events: events.events.map((e) => ({ i: e.i, t: Number(BigInt(e.t)) })),
      samples: samples.map((s) => ({ ...s, t: Number(BigInt(Math.round(s.t * 1e6)) - offset) })),
      note: events.sheetFrame ? undefined : 'no live-sheet frame found',
    };
  }

  return { name: 'electron', pid, prepare, run, close: () => app.close() };
}

// ---- native: AppKit canvas, embedded CEF editor, Node document service ----

async function nativeTarget(dir) {
  const previews = join(dir, 'previews');
  await mkdir(previews, { recursive: true });
  const child = spawn(resolve('.build/cef-canvas/CanvasCEF.app/Contents/MacOS/CanvasCEF'),
    [dir, process.execPath, resolve('spikes/node-service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking'],
    { env: { ...process.env, CANVAS_GESTURES: '1', CANVAS_FLOAT: '1', CANVAS_PREVIEW_CACHE: previews }, stdio: ['pipe', 'ignore', 'pipe'], detached: true });
  const waiting = [];
  let previewsDone;
  const previewsReady = new Promise((done) => { previewsDone = done; });
  createInterface({ input: child.stderr }).on('line', (line) => {
    if (process.env.VERBOSE) console.error('  [native] ' + line.slice(0, 240));
    if (line.startsWith('Preview pass finished:')) previewsDone(line);
    if (line.startsWith('GESTURES ')) waiting.shift()?.(JSON.parse(line.slice(9)));
  });
  const command = (value) => new Promise((done, fail) => {
    waiting.push((reply) => reply.error ? fail(new Error(reply.error)) : done(reply));
    child.stdin.write(JSON.stringify(value) + '\n');
  });
  const exited = new Promise((done) => child.once('exit', done));
  // As the Electron run, previews of every sheet first.
  const finished = await Promise.race([previewsReady, sleep(180000).then(() => null)]);
  if (!finished) throw new Error('native previews did not finish');
  if (!finished.includes(', 0 failures')) throw new Error(finished);
  return {
    name: 'native', pid: child.pid,
    prepare: ({ sheet, bottom }) => command({ cmd: 'prepare', sheet, bottom, size: SIZE }),
    run: async (ticks) => {
      const reply = await command({ cmd: 'run', ticks });
      return { events: reply.events, samples: reply.samples };
    },
    close: async () => { try { process.kill(-child.pid, 'SIGTERM'); } catch {} await Promise.race([exited, sleep(5000)]); },
  };
}

/** What the app itself reported during a dry run: its zoom over time, blank sheets, the reading position. */
function reported({ samples, events, ticks }) {
  const every = (n) => samples.filter((_, i) => i % n === 0);
  return {
    ticks: ticks.length, events: events.length, samples: samples.length,
    zoom: every(10).map((s) => Math.round(s.zoom * 100) / 100).join(' '),
    blankSamples: samples.filter((s) => s.blank > 0).length,
    anchorY: every(15).map((s) => Math.round(s.anchor[1])).join(' '),
  };
}

// ---- main ----

const summary = [];
for (const name of targets) {
  const dir = await mkdtemp(join(tmpdir(), 'imageflow-canvas-bench-'));
  console.log(`\n${name}: starting`);
  const target = name === 'electron' ? await electronTarget(dir) : await nativeTarget(dir);
  try {
    // The recorder picks the app's largest on-screen window, so the window must be in place first.
    await target.prepare({ sheet: SHEET[name], bottom: 0.5 });
    mkdirSync(join(out, name), { recursive: true });
    const recorder = dry ? { command: async () => {}, close: () => {} } : startRecorder(target.pid, join(out, name));
    if (!dry) await recorder.ready;
    for (const scenario of scenarios) {
      if (scenario.apps && !scenario.apps.includes(name)) continue;
      for (let rep = 0; rep < reps; rep++) {
        const geometry = await target.prepare({ sheet: SHEET[name], bottom: 0.5 });
        const { P, Q } = points(geometry);
        const ticks = scenario.make(P);
        const id = `${scenario.name.replace(/[^a-z]+/g, '-')}-${rep + 1}`;
        await recorder.command('start ' + id);
        const result = await target.run(ticks);
        await sleep(300);
        await recorder.command('stop');
        const record = { app: name, scenario: scenario.name, rep: rep + 1, P, Q, geometry, ticks, ...result };
        writeFileSync(join(out, name, id + '.run.json'), JSON.stringify(record));
        const metrics = dry ? reported(record) : analyze(join(out, name, id), record);
        appendFileSync(join(out, 'metrics.jsonl'), JSON.stringify({ app: name, scenario: scenario.name, rep: rep + 1, ...metrics }) + '\n');
        summary.push({ app: name, scenario: scenario.name, ...metrics });
        console.log(`  ${scenario.name} #${rep + 1}: ${JSON.stringify(metrics)}`);
      }
    }
    recorder.close();
  } finally {
    await target.close();
    await rm(dir, { recursive: true, force: true });
  }
}
writeFileSync(join(out, 'summary.json'), JSON.stringify(summary, null, 1));
if (!dry) {
  const table = markdown(summary);
  writeFileSync(join(out, 'results.md'), table);
  console.log('\n' + table);
}
console.log('\nResults in ' + out);

