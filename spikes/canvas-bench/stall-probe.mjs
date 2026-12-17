// Probes the periodic window stalls seen in some benchmark runs (see README.md): windows that should change on every
// display refresh, recorded with ScreenCaptureKit, while the embedded editor logs its own frames.
//
//   node spikes/canvas-bench/stall-probe.mjs [--wait-disconnect] [step ...]
//
// Steps run in order, the native ones on one app instance:
//   control         a plain AppKit window moving stripes for 6 s (Control.swift): no CEF, no Node
//   base            the native canvas scrolling 1.5 pt per refresh for 6 s
//   service/editor  the same, with the Node service stopped (or the editor's renderer busy) for 500 ms at 1 s
//   hide/show       hide or show the editor's view, then `base`
//   fling[-target]  the benchmark's scroll scenario, optionally with its 500 ms stall
// --wait-disconnect runs the steps, waits for a Screen Sharing viewer to disconnect, and runs them again: the stalls
// appeared only after a viewer disconnected.
import { execFileSync, spawn } from 'node:child_process';
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { mkdtemp, mkdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const args = process.argv.slice(2);
const waitDisconnect = args.includes('--wait-disconnect');
const steps = args.filter((a) => !a.startsWith('--'));
if (!steps.length) steps.push('control', 'base', 'service', 'base', 'hide', 'show');
const out = resolve('.build/canvas-bench', 'probe-' + new Date().toISOString().replace(/[:.]/g, '-'));
mkdirSync(out, { recursive: true });
const recorderBinary = resolve('.build/canvas-bench/recorder');
const controlBinary = resolve('.build/canvas-bench/control');
execFileSync('swiftc', ['-O', '-parse-as-library', 'spikes/canvas-bench/Recorder.swift', '-o', recorderBinary], { stdio: 'inherit' });
execFileSync('swiftc', ['-O', '-parse-as-library', 'spikes/canvas-bench/Control.swift', '-o', controlBinary], { stdio: 'inherit' });
const awake = spawn('caffeinate', ['-d', '-i', '-u', '-t', '3600'], { stdio: 'ignore' });
awake.unref();
process.on('exit', () => awake.kill());

const sharing = () => execFileSync('pmset', ['-g', 'assertions'], { encoding: 'utf8' }).includes('Remote user is connected');
const locked = () => { try { execFileSync(controlBinary, ['--locked']); return true; } catch { return false; } };
/** Recording needs an unlocked, awake screen: wait for one rather than fail. */
async function unlocked() {
  if (!locked()) return;
  console.log(`  screen locked or asleep (${clock()}): waiting for it to be unlocked…`);
  while (locked()) await sleep(2000);
  console.log(`  unlocked (${clock()}, Screen Sharing viewer ${sharing() ? 'connected' : 'not connected'})`);
  await sleep(2000);
}
const clock = () => new Date().toTimeString().slice(0, 8);

/** A process answering one line per command on stdout. */
function lined(child) {
  const waiting = [];
  createInterface({ input: child.stdout }).on('line', (line) => waiting.shift()?.(line));
  return (text) => new Promise((done) => { waiting.push(done); if (text) child.stdin.write(text + '\n'); });
}
function startRecorder(pid) {
  const child = spawn(recorderBinary, [String(pid), out], { stdio: ['pipe', 'pipe', 'inherit'] });
  const send = lined(child);
  return { ready: send(), send, close: () => child.stdin.end() };
}

// Gaps over 25 ms between t0 and t1, as "start+length" in ms from t0.
function gaps(times, t0, t1) {
  const list = [];
  for (let i = 1; i < times.length; i++) {
    if (times[i] < t0 || times[i - 1] > t1) continue;
    const gap = (times[i] - times[i - 1]) / 1e6;
    if (gap > 25) list.push(`${Math.round((times[i - 1] - t0) / 1e6)}+${Math.round(gap)}`);
  }
  return list.join(' ') || '-';
}
const inRun = (times, t0, t1) => times.filter((t) => t >= t0 && t <= t1).length;

// ---- the native hybrid ----

const dir = await mkdtemp(join(tmpdir(), 'imageflow-stall-probe-'));
await mkdir(join(dir, 'previews'), { recursive: true });
const child = spawn(resolve('.build/cef-canvas/CanvasCEF.app/Contents/MacOS/CanvasCEF'),
  [dir, process.execPath, resolve('spikes/node-service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking'],
  { env: { ...process.env, CANVAS_GESTURES: '1', CANVAS_FLOAT: '1', CANVAS_PREVIEW_CACHE: join(dir, 'previews') }, stdio: ['pipe', 'ignore', 'pipe'], detached: true });
const waiting = [];
let previewsDone;
const previewsReady = new Promise((done) => { previewsDone = done; });
const log = [];
createInterface({ input: child.stderr }).on('line', (line) => {
  log.push([String(process.hrtime.bigint()), line.slice(0, 400)]);
  if (process.env.VERBOSE) console.error('  [native] ' + line.slice(0, 240));
  if (line.startsWith('Preview pass finished:')) previewsDone(line);
  if (line.startsWith('GESTURES ')) waiting.shift()?.(JSON.parse(line.slice(9)));
});
const command = (value) => new Promise((done, fail) => {
  waiting.push((reply) => reply.error ? fail(new Error(reply.error)) : done(reply));
  child.stdin.write(JSON.stringify(value) + '\n');
});

// The editor's own frames: rAF times in epoch ms, plus visibility changes.
const install = `(() => { const s = window.__probe = { raf: [], vis: [], running: true };
  document.addEventListener('visibilitychange', () => s.vis.push([performance.timeOrigin + performance.now(), document.visibilityState]));
  const tick = (t) => { s.raf.push(performance.timeOrigin + t); if (s.running) requestAnimationFrame(tick); };
  requestAnimationFrame(tick); return document.visibilityState; })()`;
const collect = `(() => { const s = window.__probe; if (!s) return 'null'; s.running = false; return JSON.stringify({ raf: s.raf, vis: s.vis, state: document.visibilityState }); })()`;

let recorder;
let direction = 1;

async function nativeStep(id, step) {
  if (step === 'hide' || step === 'show') await command({ cmd: 'editor', hidden: step === 'hide' });
  await sleep(500);
  await command({ cmd: 'eval', script: install });
  let ticks;
  const [kind, stall] = step.startsWith('fling') ? ['fling', step.split('-')[1]] : ['creep', step];
  if (kind === 'fling') {
    // The benchmark's scroll scenario, from the benchmark's starting state.
    await command({ cmd: 'prepare', sheet: 2, bottom: 0.5, size: [1100, 840] });
    const fling = (d) => [...Array.from({ length: 12 }, () => ({ t: 'scroll', dy: 40 * d })), { t: 'idle' },
      ...Array.from({ length: 60 }, (_, k) => ({ t: 'scroll', dy: 80 * 0.95 ** k * d }))];
    const idle = (n) => Array.from({ length: n }, () => ({ t: 'idle' }));
    ticks = [...fling(1), ...idle(30), ...fling(-1), ...idle(90)];
    if (stall) ticks[6] = { ...ticks[6], stall: { target: stall, ms: 500 } };
  } else {
    ticks = Array.from({ length: 360 }, () => ({ t: 'scroll', dy: 1.5 * direction }));
    if (stall === 'service' || stall === 'editor') ticks[60] = { ...ticks[60], stall: { target: stall, ms: 500 } };
    direction = -direction;
  }
  const started = await recorder.send('start ' + id);
  if (started.startsWith('error')) throw new Error(started);
  // The clock offset between the page's epoch milliseconds and mach_absolute_time.
  const offset = BigInt(Date.now()) * 1_000_000n - process.hrtime.bigint();
  const result = await command({ cmd: 'run', ticks });
  await sleep(200);
  await recorder.send('stop');
  const page = JSON.parse((await command({ cmd: 'eval', script: collect })).result);
  const toMach = (ms) => Number(BigInt(Math.round(ms * 1e6)) - offset);
  const frames = JSON.parse(readFileSync(join(out, id + '.json'))).frames.map((f) => f.t);
  const t0 = result.events[0].t, t1 = result.events.at(-1).t;
  const raf = page.raf.map(toMach);
  const record = { step, events: result.events, frames, raf, vis: page.vis.map(([t, v]) => [toMach(t), v]), state: page.state };
  writeFileSync(join(out, id + '.probe.json'), JSON.stringify(record));
  console.log(`${id}: window ${inRun(frames, t0, t1)} frames, gaps ${gaps(frames, t0, t1)}`);
  console.log(`${' '.repeat(id.length)}  editor rAF ${inRun(raf, t0, t1)}, gaps ${gaps(raf, t0, t1)}; visibility ${page.state}`);
}

async function controlStep(id) {
  const control = spawn(controlBinary, [], { stdio: ['pipe', 'pipe', 'inherit'] });
  const send = lined(control);
  await send();
  await sleep(1000);
  const own = startRecorder(control.pid);
  try {
    if (!(await own.ready).startsWith('ready')) throw new Error('recorder not ready for the control window');
    const started = await own.send('start ' + id);
    if (started.startsWith('error')) throw new Error(started);
    const t0 = Number(process.hrtime.bigint()) + 50e6;
    await send('run 6');
    const t1 = Number(process.hrtime.bigint()) - 150e6;
    await own.send('stop');
    const frames = JSON.parse(readFileSync(join(out, id + '.json'))).frames.map((f) => f.t);
    console.log(`${id}: control window ${inRun(frames, t0, t1)} frames in ${Math.round((t1 - t0) / 1e6)} ms, gaps ${gaps(frames, t0, t1)}`);
  } finally {
    own.close();
    // Closing stdin ends the control app; SIGKILL in case its run loop ignores that.
    control.stdin.end();
    control.kill('SIGKILL');
    await sleep(500);
  }
}

async function phase(name) {
  console.log(`\n${name} (${clock()}, Screen Sharing viewer ${sharing() ? 'connected' : 'not connected'})`);
  for (const [n, step] of steps.entries()) {
    const id = `${name}-${n + 1}-${step}`;
    await unlocked();
    if (step === 'control') {
      // A second capture stream left the native window's stream without frames: restart it afterwards.
      recorder?.close();
      recorder = undefined;
      await controlStep(id);
      continue;
    }
    if (!recorder) {
      recorder = startRecorder(child.pid);
      if (!(await recorder.ready).startsWith('ready')) throw new Error('recorder not ready');
    }
    await nativeStep(id, step);
  }
}

try {
  const finished = await Promise.race([previewsReady, sleep(180000).then(() => null)]);
  if (!finished?.includes(', 0 failures')) throw new Error('previews: ' + finished);
  await command({ cmd: 'prepare', sheet: 2, bottom: 0.5, size: [1100, 840] });
  // The recorder picks the app's largest on-screen window, so it starts (in `phase`) once the window is in place.
  await phase(waitDisconnect ? 'before' : 'run');
  if (waitDisconnect) {
    if (sharing()) {
      console.log(`\nWaiting for the Screen Sharing viewer to disconnect (${clock()})…`);
      while (sharing()) await sleep(1000);
      await sleep(3000);
    } else console.log('\nNo Screen Sharing viewer connected: running again without waiting.');
    for (const name of ['after', 'later']) {
      await phase(name);
      if (name === 'after') await sleep(20000);
    }
  }
} finally {
  recorder?.close();
  writeFileSync(join(out, 'app.log'), log.map((l) => l.join(' ')).join('\n'));
  try { process.kill(-child.pid, 'SIGTERM'); } catch {}
  await sleep(1000);
  await rm(dir, { recursive: true, force: true });
  console.log('Results in ' + out);
}
