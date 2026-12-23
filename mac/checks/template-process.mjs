// Template code that computes for seconds must not hold up the editor page (README, "Template code"). A copy of the
// starter book gets a layout that burns 4 s in the live sheet's frame; while it does, the page's own timer and
// round trips from the app to the page say how long the page was stuck.
// It fails, and `npm run test:mac` leaves it out, until those frames have a renderer process of their own (the render server's
// answers would carry `Origin-Agent-Cluster: ?1`). With --measure it says how it is now.
// Usage: npm run build && bash mac/build.sh && node mac/checks/template-process.mjs [--webkit] [--measure]
// (opens a window; the Mac must be unlocked). --measure prints the numbers, with the memory of the app's processes, and
// holds nothing; WebKit keeps all frames of a page in one process, so there it only measures.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { readFile, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { withApp } from './app-window.mjs';

const webkit = process.argv.includes('--webkit');
const measure = webkit || process.argv.includes('--measure');
const burnMs = 4000;
// What the page may be stuck for: its own work of opening a sheet, on a busy machine.
const limitMs = 1000;
const slowSheet = 'still';

/** Once in each document of the live editor's frames (they can go from sheet to sheet): previews and the reading of the template stay fast. */
async function slowLayout(book) {
  const template = join(book, 'template/index.tsx');
  const source = await readFile(template, 'utf8');
  const anchor = '  const { document, pageNumbers: page } = context;\n';
  assert.ok(source.includes(anchor), 'the starter template has the line the slow layout is added after');
  await writeFile(template, source.replaceAll(anchor, anchor + `  const view = globalThis as any;
  if (view.parent !== view && !view.burnt && (context as any).spread === '${slowSheet}' && /view=sheet/.test(view.location?.search ?? '')) {
    view.burnt = true;
    for (const end = Date.now() + ${burnMs}; Date.now() < end;) { /* a layout that takes long */ }
    view.parent.postMessage('slow layout done', '*');
  }
`));
}

/** The app's own processes and what each holds in memory, in MB (its footprint, which counts no shared pages twice). */
function memory(app) {
  const processes = execFileSync('/bin/ps', ['-axo', 'pid=,ppid=,command=']).toString().split('\n').flatMap((line) => {
    const [, pid, parent, command] = /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(line) ?? [];
    return Number(pid) === app.child.pid || (Number(parent) === app.child.pid && command.includes('ImageFlow Helper'))
      ? [{ pid, kind: /--type=([\w-]+)/.exec(command)?.[1] ?? 'app' }] : [];
  });
  return processes.map(({ pid, kind }) => {
    const [, size, unit] = /Footprint:\s+([\d.]+)\s+(KB|MB|GB)/.exec(execFileSync('/usr/bin/footprint', [pid]).toString()) ?? [];
    return { kind, mb: Math.round(Number(size) * { KB: 1 / 1024, MB: 1, GB: 1024 }[unit]) };
  });
}

await withApp({ webkit, prepare: slowLayout }, async (app) => {
  const { ids } = await app.settled();
  await app.evaluate(`(() => {
    const watch = window.__stuck = { longest: 0, last: performance.now(), done: false };
    addEventListener('message', (event) => { if (event.data === 'slow layout done') watch.done = true; });
    watch.timer = setInterval(() => { const now = performance.now(); watch.longest = Math.max(watch.longest, now - watch.last); watch.last = now; }, 5);
    return true;
  })()`);
  const started = Date.now();
  await app.request({ cmd: 'sidebar', op: 'select', sheet: ids.indexOf(slowSheet) });
  let longestPing = 0;
  await app.until('the slow sheet', async () => {
    const { ms, failed, message } = await app.request({ cmd: 'page', op: 'ping' });
    longestPing = Math.max(longestPing, failed ? Infinity : ms);
    if (failed) console.error('A ping failed: ' + message);
    return app.evaluate(`window.__stuck.done && document.querySelector('iframe.canvas-live-frame[data-current][data-ready]')?.dataset.spread`);
  }, (shown) => shown === slowSheet);
  const took = Date.now() - started;
  const stuck = await app.evaluate('(clearInterval(window.__stuck.timer), window.__stuck.longest)');
  console.log(`The slow sheet took ${took} ms. The editor page was stuck for ${Math.round(stuck)} ms at most, and answered the app after ${Math.round(longestPing)} ms at most.`);
  assert.ok(took >= burnMs, 'the layout did not take its time, so this check shows nothing');
  if (measure) {
    await app.settled();
    const held = memory(app);
    console.log(`Memory: ${held.reduce((sum, { mb }) => sum + mb, 0)} MB (${held.map(({ kind, mb }) => `${kind} ${mb}`).join(', ')}).`);
  } else {
    assert.ok(stuck < limitMs, `the editor page was stuck for ${Math.round(stuck)} ms while a layout computed`);
    assert.ok(longestPing < limitMs, `the editor page answered after ${Math.round(longestPing)} ms while a layout computed`);
  }
  await app.quit();
});
if (!measure) console.log('Template process check passed');
