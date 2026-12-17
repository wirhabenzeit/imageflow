// Build with bash spikes/cef/build.sh first. Uses the same disposable starter as --sidebar.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const dir = await mkdtemp(join(tmpdir(), 'imageflow-sidebar-'));
const child = spawn(resolve('.build/cef-canvas/CanvasCEF.app/Contents/MacOS/CanvasCEF'),
  [dir, process.execPath, resolve('spikes/node-service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking'],
  { env: { ...process.env, CANVAS_SIDEBAR: '1', CANVAS_GESTURES: '1', CANVAS_TRACE_PLACEHOLDERS: '1', CANVAS_PREVIEW_CACHE: join(dir, 'cache') },
    stdio: ['pipe', 'ignore', 'pipe'], detached: true });
const output = createInterface({ input: child.stderr });
const exited = new Promise(resolve => child.once('exit', resolve));
let pending;
output.on('line', line => {
  if (line.startsWith('GESTURES ')) pending?.(JSON.parse(line.slice(9)));
  else console.error(line);
});
function request(command) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error('No reply to ' + command.cmd)), 30000);
    pending = result => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) reject(new Error(result.error));
      else resolve(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
}
const action = (op, args) => request({ cmd: 'sidebar', op, ...args });
async function settled() {
  const deadline = Date.now() + 90000;
  let state;
  do {
    state = await action('state');
    if (state.ready && state.rendered && state.aligned) {
      const frame = await request({ cmd: 'eval', script: `(() => {
        const f = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
        return f ? [f.dataset.spread, f.dataset.revision] : [];
      })()` });
      assert.deepEqual(JSON.parse(frame.result), [state.ids[state.selection], state.revision], 'stale embedded editor');
      return state;
    }
    await sleep(100);
  } while (Date.now() < deadline);
  throw new Error('Sidebar did not settle ' + JSON.stringify(state));
}

try {
  const initial = await settled();
  assert.ok(initial.width >= 150 && initial.width <= 340);
  const sheet = initial.movable.findIndex((value, i) => value && initial.movable[i + 1]);
  assert.ok(sheet >= 0);
  await action('select', { sheet });
  assert.equal((await settled()).selection, sheet);
  await action('key', { code: 125 });
  assert.equal((await settled()).selection, sheet + 1, 'arrow selection');
  const resized = await action('divider', { width: 290 });
  assert.ok(Math.abs(resized.width - 290) < 2 && resized.canvasWidth < initial.canvasWidth);
  assert.ok((await action('toggle')).canvasWidth > resized.canvasWidth);
  assert.ok(Math.abs((await action('toggle')).width - resized.width) < 2);
  await settled();

  // From here on every preview replacement must be decoded before it is shown:
  // no placeholder on the canvas and no tile dropping to its loading state.
  const blanks = await settled();
  const noFlicker = (state, step) => {
    assert.equal(state.placeholderDraws, blanks.placeholderDraws, step + ': canvas drew a placeholder');
    assert.equal(state.blankedTiles, blanks.blankedTiles, step + ': sidebar tile lost its artwork');
    return state;
  };
  const expected = initial.ids.slice();
  expected.splice(sheet + 1, 0, expected.splice(sheet, 1)[0]);
  await action('move', { sheet, target: sheet + 1 });
  const moved = noFlicker(await settled(), 'move');
  assert.deepEqual(moved.ids, expected);
  assert.equal(moved.selection, sheet + 1);
  assert.ok(moved.undo);
  await action('undo');
  const undone = noFlicker(await settled(), 'undo');
  assert.deepEqual(undone.ids, initial.ids);
  assert.ok(undone.redo);
  await action('redo');
  assert.deepEqual(noFlicker(await settled(), 'redo').ids, expected);
  const swap = moved.swappable.indexOf(true);
  assert.ok(swap >= 0, 'no editable facing-page spread');
  await action('select', { sheet: swap });
  const before = await settled();
  await action('swap', { sheet: swap });
  const after = noFlicker(await settled(), 'swap');
  assert.equal(after.selection, swap);
  assert.notEqual(after.items[swap], before.items[swap]);
  assert.notEqual(after.revision, before.revision);
  assert.deepEqual(after.ids, before.ids);
  await action('undo');
  assert.notEqual((await settled()).revision, after.revision);
  console.log('Sidebar passed: selection, keyboard, split resize, collapse, restore, move, undo, redo, swap and live editor revision.');
} finally {
  try { process.kill(-child.pid, 'SIGTERM'); } catch {}
  await Promise.race([exited, sleep(5000, undefined, { ref: false })]);
  await rm(dir, { recursive: true, force: true });
}
