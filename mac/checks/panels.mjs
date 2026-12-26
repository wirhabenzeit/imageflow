// Opens the app on a disposable starter book and passes each panel — the thumbnail sidebar, the inspector and the
// asset strip — through its three modes (expanded, compact, hidden) through the View menu's path, then through real
// divider drags that snap into the compact rail and to nothing, and out again from the rail. After each step the canvas must take the
// room the panel gives up, the embedded editor must stay aligned over its sheet, and the compact rails must show
// what Electron's do: thumbnails only in the sidebar, one label-less column of layouts in the inspector, one row of
// small tiles in the strip. The expanded picker must be the dense grid (four columns, like Electron's grid, at the default width).
// Usage: npm run build && bash mac/build.sh && node mac/checks/panels.mjs [--webkit] (opens a window; the Mac must be unlocked)
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const dir = await mkdtemp(join(tmpdir(), 'imageflow-panels-'));
const webkit = process.argv.includes('--webkit');
const child = spawn(resolve(webkit ? '.build/mac-webkit' : '.build/mac', 'ImageFlow.app/Contents/MacOS/ImageFlow'),
  ['--work', dir, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking'],
  { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') },
    stdio: ['pipe', 'ignore', 'pipe'], detached: true });
const output = createInterface({ input: child.stderr });
const exited = new Promise(resolve => child.once('exit', resolve));
let pending;
output.on('line', line => {
  if (line.startsWith('TEST ')) pending?.(JSON.parse(line.slice(5)));
  else if (process.env.VERBOSE) console.error(line);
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
const panels = (op, args) => request({ cmd: 'panels', op, ...args });
const near = (a, b, what) => assert.ok(Math.abs(a - b) < 2, `${what}: ${a} is not ${b}`);

async function settled() {
  const deadline = Date.now() + 90000;
  let state;
  do {
    state = await request({ cmd: 'sidebar', op: 'state' });
    if (state.ready && state.rendered && state.aligned) return state;
    await sleep(100);
  } while (Date.now() < deadline);
  throw new Error('The app did not settle ' + JSON.stringify(state));
}

async function layoutsRendered() {
  const deadline = Date.now() + 90000;
  let state;
  do {
    state = await request({ cmd: 'layouts', op: 'state' });
    if (state.choiceCount > 1 && state.renderedTileCount === state.choiceCount) return state;
    await sleep(150);
  } while (Date.now() < deadline);
  throw new Error('The layout previews did not settle ' + JSON.stringify(state));
}

/// The editor follows the canvas after a layout change: it stays aligned over the selected sheet.
async function aligned(step) {
  const deadline = Date.now() + 5000;
  let state;
  do {
    state = await panels('state');
    if (state.aligned) {
      const chrome = await request({ cmd: 'chrome' });
      const missing = chrome.items.filter(item => !item.visible).map(item => item.id);
      assert.deepEqual(missing, [], step + ': every button has its place in the toolbar');
      // The sidebar has the whole height of the window, and the status bar goes across everything beside it.
      const beside = state.sidebar.mode === 'hidden' ? 0 : state.sidebar.width + 1;
      if (beside) near(state.sidebarHeight, chrome.window[1], step + ': height of the sidebar');
      near(chrome.statusBarRect[0], beside, step + ': the status bar begins at the sidebar');
      near(chrome.statusBarRect[0] + chrome.statusBarRect[2], chrome.window[0], step + ': the status bar ends with the window');
      assert.ok(chrome.assetsToggle.visible && Math.abs(chrome.assetsToggle.rect[0] - beside - 12) < 10, step + ': the assets toggle is at the left end of the status bar');
      return state;
    }
    await sleep(50);
  } while (Date.now() < deadline);
  throw new Error(step + ': the editor is not aligned ' + JSON.stringify(state));
}

try {
  await settled();
  await request({ cmd: 'sidebar', op: 'select', sheet: 2 });
  await settled();
  await layoutsRendered();
  const initial = await panels('state');
  assert.equal(initial.sidebar.mode, 'expanded');
  assert.equal(initial.inspector.mode, 'expanded');
  assert.equal(initial.assets.mode, 'expanded');
  assert.equal(initial.inspector.columns, 4, 'the default inspector shows the layouts four across (a spread takes two)');
  assert.equal(initial.inspector.pickerLabels, true);
  assert.ok(initial.inspector.parametersHeight > 70, 'the parameters show their natural height: ' + initial.inspector.parametersHeight);
  assert.ok(Math.abs(initial.inspector.pickerHeight - initial.inspector.pickerContentHeight) < 1.5,
    'the layout grid is not capped to a share of the pane: ' + JSON.stringify([initial.inspector.pickerHeight, initial.inspector.pickerContentHeight]));
  assert.ok(initial.inspector.scrollHeight >= initial.inspector.pickerHeight + initial.inspector.parametersHeight - 2,
    'the whole inspector is one scrolling document holding every section: ' + initial.inspector.scrollHeight);

  // The Page Template section folds to its header, shortening the one scrolling document; the parameters keep
  // their natural height.
  const folded = await panels('template', { collapsed: true });
  assert.ok(folded.inspector.pickerHeight < 40, 'folding the picker leaves its header: ' + folded.inspector.pickerHeight);
  assert.ok(folded.inspector.contentHeight < initial.inspector.contentHeight - 20, 'folding the picker shortens the inspector document');
  assert.ok(Math.abs(folded.inspector.parametersHeight - initial.inspector.parametersHeight) < 1, 'the parameters keep their natural height');
  const unfolded = await panels('template', { collapsed: false });
  assert.ok(Math.abs(unfolded.inspector.contentHeight - initial.inspector.contentHeight) < 2, 'unfolding restores the inspector document');

  // Each panel through the menu's modes: compact, hidden, and expanded again at its old size.
  for (const panel of ['sidebar', 'inspector']) {
    const before = await panels('state');
    const compact = await panels('mode', { panel, mode: 'compact' });
    assert.equal(compact[panel].mode, 'compact');
    near(compact[panel].width, 88, panel + ' rail width');
    assert.ok(compact.canvasWidth > before.canvasWidth, panel + ' rail gives the canvas room');
    if (panel === 'sidebar') assert.equal(compact.sidebar.compact, true, 'the sidebar shows thumbnails only');
    else {
      assert.equal(compact.inspector.pickerCompact, true);
      assert.equal(compact.inspector.pickerLabels, false, 'the rail has no labels');
      assert.equal(compact.inspector.columns, 1, 'the rail is one column');
      assert.equal(compact.inspector.parametersHidden, true, 'the rail hides the parameters');
    }
    await aligned(panel + ' compact');
    const hidden = await panels('mode', { panel, mode: 'hidden' });
    assert.equal(hidden[panel].mode, 'hidden');
    assert.equal(hidden[panel].width, 0);
    assert.ok(hidden.canvasWidth > compact.canvasWidth, panel + ' hiding gives the canvas more room');
    await aligned(panel + ' hidden');
    // The toolbar toggle brings a hidden panel back in its last visible mode.
    const toggled = await request(panel === 'sidebar' ? { cmd: 'sidebar', op: 'toggle' } : { cmd: 'layouts', op: 'toggle' });
    assert.equal((await panels('state'))[panel].mode, 'compact', panel + ' toggles back to compact');
    assert.ok(toggled);
    const expanded = await panels('mode', { panel, mode: 'expanded' });
    near(expanded[panel].width, before[panel].width, panel + ' expands to its old width');
    near(expanded.canvasWidth, before.canvasWidth, panel + ' gives the room back');
    await aligned(panel + ' expanded');
  }
  const assets = { before: await panels('state') };
  // The asset panel is below the canvas alone, and leaves the Inspector its height.
  near(assets.before.assetsWidth, assets.before.canvasWidth, 'width of the asset panel');
  assets.compact = await panels('mode', { panel: 'assets', mode: 'compact' });
  assert.equal(assets.compact.assets.compact, true, 'the strip shows one row without its bar');
  near(assets.compact.assets.height, 72, 'compact strip height');
  assert.ok(assets.compact.canvasHeight > assets.before.canvasHeight);
  await aligned('assets compact');
  assets.hidden = await panels('mode', { panel: 'assets', mode: 'hidden' });
  assert.equal(assets.hidden.assets.height, 0);
  near(assets.hidden.inspectorHeight, assets.before.inspectorHeight, 'the Inspector keeps its height');
  await request({ cmd: 'assets', op: 'toggle' });
  assert.equal((await panels('state')).assets.mode, 'compact', 'the strip toggles back to compact');
  near((await panels('mode', { panel: 'assets', mode: 'expanded' })).canvasHeight, assets.before.canvasHeight, 'strip restores');

  // A drag of a divider stays within the pane's widths, and hides the pane when it goes on to the edge of the window. The toggle brings it
  // back as wide as it was before that drag.
  for (const [panel, minimum, maximum] of [['sidebar', 180, 340], ['inspector', 240, 360]]) {
    const toggle = () => request(panel === 'sidebar' ? { cmd: 'sidebar', op: 'toggle' } : { cmd: 'layouts', op: 'toggle' });
    const shows = async (mode, width, what) => {
      let state;
      for (const end = Date.now() + 5000; ; await sleep(50)) {
        state = (await panels('state'))[panel];
        if (state.mode === mode && Math.abs(state.width - width) < 2) return;
        assert.ok(Date.now() < end, `${panel} ${what}: ${JSON.stringify(state)} is not ${mode} and ${width} wide`);
      }
    };
    for (const [extent, width] of [[minimum - 20, minimum], [maximum - 30, maximum - 30], [250, 250]]) {
      await panels('drag', { panel, extent });
      await shows('expanded', width, 'dragged to ' + extent);
      await aligned(panel + ' dragged');
    }
    await panels('drag', { panel, extent: 10 });
    await shows('hidden', 0, 'dragged to the edge');
    await aligned(panel + ' dragged away');
    await toggle();
    await shows('expanded', 250, 'back after the drag');
    await panels('mode', { panel, mode: 'compact' });
    await panels('mode', { panel, mode: 'expanded' });
    await shows('expanded', 250, 'after the rail');
  }
  let strip = await panels('drag', { panel: 'assets', extent: 80 });
  assert.equal(strip.assets.mode, 'compact', 'the strip edge snaps to compact');
  strip = await panels('drag', { panel: 'assets', extent: 10 });
  assert.equal(strip.assets.mode, 'hidden', 'the strip edge drags to hidden');
  strip = await panels('drag', { panel: 'assets', extent: 200 });
  assert.equal(strip.assets.mode, 'expanded', 'the strip edge drags back out');
  await aligned('strip dragged');

  // Everything compact at once still edits: the live editor reopens on another spread. Resizing the canvas
  // never selects another sheet on its own.
  for (const panel of ['sidebar', 'inspector', 'assets']) await panels('mode', { panel, mode: 'compact' });
  await sleep(800);
  assert.equal((await settled()).selection, 2, 'a panel change kept the selection');
  await request({ cmd: 'sidebar', op: 'select', sheet: 1 });
  assert.equal((await settled()).selection, 1);
  await request({ cmd: 'sidebar', op: 'key', code: 125 });
  assert.equal((await settled()).selection, 2, 'keyboard navigation works in the rail');
  console.log('Panels passed: expanded, compact and hidden through the menu path and the toggles, and divider drags.');
} finally {
  try { process.kill(-child.pid, 'SIGTERM'); } catch {}
  await Promise.race([exited, sleep(5000, undefined, { ref: false })]);
  await rm(dir, { recursive: true, force: true });
}
