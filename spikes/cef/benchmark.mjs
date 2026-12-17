// Run from the repository root after staging Electron and building CanvasCEF.
import { execFileSync, spawn } from 'node:child_process';
import { cp, mkdir, mkdtemp, readdir, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { resolve, join } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { _electron } from 'playwright-core';
import electron from 'electron';
import { copySample } from '../../desktop/sample-book.mjs';

const sequence = [3, 1, 3, 1, 3, 1, 3];
const helper = resolve('.build/footprint');
execFileSync('clang', ['-Wall', 'spikes/cef/footprint.c', '-o', helper]);
function memory(root, hybrid, retries = 2) {
  const rows = execFileSync('ps', ['-axo', 'pid=,ppid=,comm='], { encoding: 'utf8' })
    .split('\n').map(line => line.trim().match(/^(\d+)\s+(\d+)\s+(.+)$/)).filter(Boolean);
  const groups = new Map([[String(root), hybrid ? 'CEF' : 'Electron']]);
  for (let added = true; added;) {
    added = false;
    for (const [, pid, parent, name] of rows) {
      if (!groups.has(parent) || groups.has(pid)) continue;
      if (hybrid && name.includes('/Electron.app/')) throw new Error('Unexpected Electron process');
      groups.set(pid, name.endsWith('/node') ? 'Node' : groups.get(parent));
      added = true;
    }
  }
  const totals = {};
  const detail = {};
  const names = new Map(rows.map(([, pid, , name]) => [pid, name.split('/').pop()]));
  let lines;
  try {
    lines = execFileSync(helper, [...groups.keys()], { encoding: 'utf8', stdio: 'pipe' }).trim().split('\n');
  } catch (error) {
    // The temporary renderer can exit between ps and proc_pid_rusage.
    if (error.status === 2 && retries) return memory(root, hybrid, retries - 1);
    throw error;
  }
  for (const line of lines) {
    const [pid, bytes] = line.split(' ');
    const group = groups.get(pid);
    totals[group] = (totals[group] ?? 0) + Number(bytes) / 1048576;
    const kind = names.get(pid) ?? group;
    detail[kind] = [...(detail[kind] ?? []), Math.round(Number(bytes) / 1048576)];
  }
  if (hybrid && !totals.Node) throw new Error('Missing Node worker');
  return { processes: groups.size, ...totals, ...(process.env.BENCH_DETAIL ? { detail } : {}), total: Object.values(totals).reduce((a, b) => a + b, 0) };
}

async function baseline(dir) {
  const book = join(dir, 'Along the coast.imageflow');
  await copySample(resolve('sample/starter'), book);
  const env = { ...process.env };
  delete env.ELECTRON_RUN_AS_NODE;
  const start = performance.now();
  const app = await _electron.launch({ executablePath: electron, env,
    args: [resolve('.build/desktop'), '--user-data-dir=' + join(dir, 'profile'), book] });
  try {
    const page = await app.firstWindow();
    await page.waitForURL('imageflow://editor/');
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows().forEach(w => w.setContentSize(1100, 840)));
    const ready = 'iframe.canvas-live-frame[data-current][data-ready]';
    await page.waitForSelector(ready);
    const launch = performance.now() - start;
    const select = async index => page.evaluate(async ({ index, ready }) => {
      const target = document.querySelectorAll('button.cover-thumb, button.spread-thumb')[index];
      const before = performance.now();
      target.click();
      while (document.querySelector(ready)?.dataset.spread !== target.dataset.spread) {
        if (performance.now() - before > 15000) throw new Error('Selection timed out ' + target.dataset.spread);
        await new Promise(resolve => requestAnimationFrame(resolve));
      }
      return performance.now() - before;
    }, { index, ready });
    await select(sequence[0]);
    await sleep(5000);
    const first = memory(app.process().pid, false);
    const switches = [];
    for (const index of sequence.slice(1)) {
      switches.push(await select(index));
      await sleep(600);
    }
    await sleep(5000);
    return { launch, first, switches, last: memory(app.process().pid, false) };
  } finally { await app.close(); }
}

async function hybrid(dir, prebuilt = false, options = {}) {
  const previewCache = options.previewCache ?? join(dir, 'preview-cache');
  await mkdir(previewCache, { recursive: true });
  const start = performance.now();
  const app = spawn(resolve('.build/cef-canvas/CanvasCEF.app/Contents/MacOS/CanvasCEF'),
    [dir, process.execPath, resolve('spikes/node-service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking',
      ...(process.env.CEF_EXTRA_ARGS ?? '').split(' ').filter(Boolean)],
    { env: { ...process.env, CANVAS_BENCH: sequence.join(','), CANVAS_PREVIEW_CACHE: previewCache },
      stdio: ['ignore', 'ignore', 'pipe'], detached: true });
  const exited = new Promise((done, fail) => { app.once('exit', done); app.once('error', fail); });
  const kill = () => { try { process.kill(-app.pid, 'SIGTERM'); } catch {} };
  const timeout = setTimeout(kill, 120000);
  const result = { switches: [] };
  let backgroundCount = 0;
  let previewReadyCount = 0;
  try {
    for await (const line of createInterface({ input: app.stderr })) {
      if (line.startsWith('Preview ready:')) {
        previewReadyCount += 1;
        if (++backgroundCount === 7) result.duringPreviews = memory(app.pid, true);
      }
      if (line.startsWith('First preview:')) {
        result.firstPreview = performance.now() - start;
        result.firstPreviewFromCache = line.includes('from cache');
      }
      if (line.startsWith('Preview pass finished:')) {
        if (!line.includes(', 0 failures')) throw new Error(line);
        result.allPreviews = performance.now() - start;
      }
      if (line.startsWith('Spread ') && !result.launch) result.launch = performance.now() - start;
      if (line.startsWith('BENCH switch ')) result.switches.push(Number(line.split(' ')[2]));
      if (line === 'BENCH first') result.first = memory(app.pid, true);
      if (line === 'BENCH last') result.last = memory(app.pid, true);
      if (process.env.VERBOSE) console.error(line);
    }
    result.previewsRendered = previewReadyCount;
    if (await exited !== 0 || !result.first || !result.last || result.switches.length !== sequence.length - 1)
      throw new Error('Incomplete CEF benchmark. Run with VERBOSE=1 for diagnostics.');
    const files = await readdir(dir);
    const expectedFiles = Array.from({ length: 17 }, (_, i) => 'sheet-' + String(i + 1).padStart(3, '0') + '.png');
    if (options.expectAllCached) {
      if (previewReadyCount !== 0)
        throw new Error('Expected a cached launch to render zero previews, got ' + previewReadyCount + '.');
      if (!result.firstPreviewFromCache)
        throw new Error('Expected the first-preview path to use the cache.');
      if (!expectedFiles.every(name => files.includes(name)))
        throw new Error('Expected all 17 cached previews on disk.');
    } else if (!prebuilt) {
      if (!(result.firstPreview < result.launch && result.launch < result.allPreviews) ||
          !expectedFiles.every(name => files.includes(name)))
        throw new Error('Expected a live editor before completion and all 17 starter previews on disk.');
    }
    return result;
  } finally { clearTimeout(timeout); if (app.exitCode === null) kill(); }
}

async function cached(dir) {
  await cp(resolve('.build/bench-fixture'), dir, { recursive: true });
  return hybrid(dir, true);
}

async function warm(dir) {
  const previewCache = join(dir, 'warm-preview-cache');
  await mkdir(previewCache, { recursive: true });
  const first = join(dir, 'first');
  const second = join(dir, 'second');
  await mkdir(first);
  await mkdir(second);
  // Fresh book copies and fresh output directories; only the preview cache persists.
  const initial = await hybrid(first, false, { previewCache });
  if (initial.firstPreviewFromCache || initial.previewsRendered === 0)
    throw new Error('Expected the first warm launch to render previews into an empty cache.');
  return hybrid(second, false, { previewCache, expectAllCached: true });
}

const engines = { electron: baseline, cef: hybrid, cached, warm };
for (const name of process.argv.length > 2 ? process.argv.slice(2) : ['electron', 'cef']) {
  const dir = await mkdtemp(join(tmpdir(), 'imageflow-bench-'));
  try { console.log(JSON.stringify({ name, ...await engines[name](dir) })); }
  finally { await rm(dir, { recursive: true, force: true }); }
}
