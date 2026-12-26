// Opens the app on a disposable starter book and drives the native layout picker through IMAGEFLOW_TEST_CONTROL:
// navigate to an interior spread, wait for its layout tiles to render, check the span grid (a spread layout's
// tile twice a page layout's width, rows aligned), switch to another allowed layout through the picker's own
// click path, then undo the switch and verify the original layout — and its cached preview tiles — come back.
// After every step the embedded editor must show the selected spread at the saved revision, and no preview may
// drop to a placeholder. The pane's collapse and restore and the compact rail's true shapes round out the check.
// Usage: npm run build && bash mac/build.sh && node mac/checks/layouts.mjs (opens a window; the Mac must be unlocked)
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const dir = await mkdtemp(join(tmpdir(), 'imageflow-layouts-'));
const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'),
  ['--work', dir, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking'],
  { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache') },
    stdio: ['pipe', 'ignore', 'pipe'], detached: true });
const output = createInterface({ input: child.stderr });
const exited = new Promise(resolve => child.once('exit', resolve));
let pending;
output.on('line', line => {
  if (line.startsWith('TEST ')) pending?.(JSON.parse(line.slice(5)));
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
const layouts = (op, args) => request({ cmd: 'layouts', op, ...args });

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
  throw new Error('The app did not settle ' + JSON.stringify(state));
}

/// Waits until the picker has a choice of layouts and every tile shows its rendered preview.
async function layoutsSettled() {
  const deadline = Date.now() + 90000;
  let state;
  do {
    state = await layouts('state');
    if (state.choiceCount > 1 && state.renderedTileCount === state.choiceCount) return state;
    await sleep(150);
  } while (Date.now() < deadline);
  throw new Error('The layout previews did not settle ' + JSON.stringify(state));
}

/// Waits until the switch (or the undo of one) has landed: the editor shows the saved revision and the picker
/// shows `current`, every tile rendered again.
async function layoutSettledOn(current) {
  const deadline = Date.now() + 90000;
  let book, picker;
  do {
    book = await action('state');
    picker = await layouts('state');
    if (book.ready && book.rendered && book.aligned &&
        picker.current === current && picker.renderedTileCount === picker.choiceCount) {
      const frame = await request({ cmd: 'eval', script: `(() => {
        const f = document.querySelector('iframe.canvas-live-frame[data-current][data-ready]');
        return f ? [f.dataset.spread, f.dataset.revision] : [];
      })()` });
      assert.deepEqual(JSON.parse(frame.result), [book.ids[book.selection], book.revision],
        'the live editor did not reopen at the new revision');
      return { book, picker };
    }
    await sleep(150);
  } while (Date.now() < deadline);
  throw new Error('The layout change did not settle ' + JSON.stringify({ ...picker, book }));
}

try {
  // An interior spread with a choice of layouts.
  await settled();
  await action('select', { sheet: 2 });
  const opened = await settled();
  assert.equal(opened.selection, 2);

  const first = await layoutsSettled();
  assert.equal(first.visible, true, 'the inspector is open by default');
  assert.equal(first.sheet, 2);
  assert.ok(first.choiceCount > 1, 'the interior spread has a choice of layouts');
  const target = first.allowedChoices.find(id => id !== first.current);
  assert.ok(target, 'the spread has an allowed layout other than the current one');
  const original = first.current;

  // The grid's spans: a spread layout's tile is twice a page tile's width plus the gutter between the
  // columns, and every tile in a row shares the row's height, so the labels line up.
  assert.equal(first.tiles.length, first.choiceCount, 'every choice has a tile: ' + JSON.stringify(first.tiles));
  const pageTile = first.tiles.find(tile => tile.span === 1);
  const spreadTile = first.tiles.find(tile => tile.span === 2);
  assert.ok(pageTile && spreadTile, 'the sheet shows page and spread layouts side by side: ' + JSON.stringify(first.spans));
  assert.ok(Math.abs(spreadTile.width - (2 * pageTile.width + 4)) < 1.5,
    'a spread tile is twice a page tile plus the gutter: ' + JSON.stringify([pageTile.width, spreadTile.width]));
  const rows = new Map();
  for (const tile of first.tiles) {
    const heights = rows.get(tile.row) ?? [];
    heights.push(tile.height);
    rows.set(tile.row, heights);
  }
  for (const [row, heights] of rows) {
    assert.ok(heights.every(height => Math.abs(height - heights[0]) < 0.5),
      'row ' + row + ' keeps its tiles aligned: ' + JSON.stringify(heights));
  }
  // A span never splits: a two-column tile starts at a whole column of the grid.
  const inset = Math.min(...first.tiles.map(tile => tile.x));
  const stride = pageTile.width + 4;
  for (const tile of first.tiles.filter(item => item.span === 2)) {
    const slot = (tile.x - inset) / stride;
    assert.ok(Math.abs(slot - Math.round(slot)) < 0.01,
      'a spread tile fills whole columns: ' + JSON.stringify(tile));
  }

  // From here on every preview replacement must be decoded before it is shown: no placeholder on the canvas
  // and no sidebar tile dropping to its loading state, straight through the switch, the undo and back.
  const blanks = await action('state');
  const noFlicker = (state, step) => {
    assert.equal(state.placeholderDraws, blanks.placeholderDraws, step + ': canvas drew a placeholder');
    assert.equal(state.blankedTiles, blanks.blankedTiles, step + ': sidebar tile lost its artwork');
  };

  await layouts('switch', { definition: target });
  const switched = await layoutSettledOn(target);
  noFlicker(switched.book, 'switch');
  assert.equal(switched.picker.current, target);
  assert.equal(switched.picker.spreadId, first.spreadId, 'the same spread switched its layout');
  assert.deepEqual(switched.book.ids, opened.ids, 'a layout switch never reorders the book');
  assert.notEqual(switched.book.revision, opened.revision, 'the switch saved a new revision');
  assert.notEqual(switched.picker.previewKey, first.previewKey, 'the tiles read the switched book');
  assert.ok(switched.book.undo, 'the switch is undoable');

  // Undo through the sidebar's own history path: the original layout — and its cached tiles — come back.
  await action('undo');
  const undone = await layoutSettledOn(original);
  noFlicker(undone.book, 'undo');
  assert.equal(undone.picker.current, original);
  assert.deepEqual(undone.picker.choices, first.choices);
  assert.equal(undone.picker.previewKey, first.previewKey, 'undo restored the original book content');
  assert.notEqual(undone.book.revision, switched.book.revision, 'undo saved its own revision');

  // The pane collapses and restores, giving the canvas its width back and taking it again.
  const openState = await action('state');
  const collapsed = await layouts('toggle');
  assert.equal(collapsed.visible, false);
  // The pane moves away in an animation.
  for (const end = Date.now() + 3000; (await action('state')).canvasWidth <= openState.canvasWidth; await sleep(50)) assert.ok(Date.now() < end, 'collapsing the pane gives the canvas room');
  const restored = await layouts('toggle');
  assert.equal(restored.visible, true);
  for (const end = Date.now() + 3000; Math.abs((await layouts('state')).width - first.width) >= 2; await sleep(50)) assert.ok(Date.now() < end, 'restoring brings the pane width back');
  await settled();
  assert.equal((await layoutsSettled()).current, original, 'the picker keeps the undone layout');

  // The compact rail: one column, and page previews at their true shape — a square page is twice as tall
  // as a spread at the same width, so a page layout is never mistaken for a spread's half.
  const rail = await request({ cmd: 'panels', op: 'mode', panel: 'inspector', mode: 'compact' });
  assert.equal(rail.inspector.columns, 1, 'the rail is one column');
  // The animation that brought the pane back may still be ending.
  for (const end = Date.now() + 3000; Math.abs((await request({ cmd: 'panels', op: 'state' })).inspector.width - 88) >= 2; await sleep(50)) assert.ok(Date.now() < end, 'the rail is 88 points wide');
  const railState = await layoutsSettled();
  assert.equal(railState.tiles.length, railState.choiceCount, 'the rail keeps every choice');
  const railPage = railState.tiles[railState.spans.indexOf('page')];
  const railSpread = railState.tiles[railState.spans.indexOf('spread')];
  assert.ok(railPage && railSpread, 'the rail keeps page and spread choices');
  assert.ok(Math.abs(railPage.width - railSpread.width) < 1, 'the rail gives every tile the column width');
  const pageShape = (railPage.height - 8) / (railSpread.height - 8);
  assert.ok(Math.abs(pageShape - 2) < 0.25,
    'a page preview keeps its true shape beside a spread\u2019s: ' + JSON.stringify([railPage.height, railSpread.height]));
  // The compact rail's room for the ring of the current one: 4 pt on each side (8 pt in all) and no thick white card frame around them.
  const railRatios = railState.aspectRatios;
  const pageIndex = railState.spans.indexOf('page');
  const spreadIndex = railState.spans.indexOf('spread');
  assert.ok(Math.abs(railPage.height - (8 + (railPage.width - 8) / railRatios[pageIndex])) <= 1.5,
    'a compact page tile is its preview plus the room for its ring: ' + JSON.stringify([railPage.height, railPage.width, railRatios[pageIndex]]));
  assert.ok(Math.abs(railSpread.height - (8 + (railSpread.width - 8) / railRatios[spreadIndex])) <= 1.5,
    'a compact spread tile is its preview plus the room for its ring: ' + JSON.stringify([railSpread.height, railSpread.width, railRatios[spreadIndex]]));
  // The Map layout's preview shows the rendered map tiles, not the blank pink failed picture.
  // The tiles come without it first.
  for (const end = Date.now() + 90000; (await layouts('state')).owed;) {
    assert.ok(Date.now() < end, 'the map was not drawn');
    await sleep(150);
  }
  const stats = await layouts('state', { tileStats: true });
  assert.ok(stats.choiceCount > 1, 'the picker has choices');
  const mapTile = stats.choices.includes('map') ? stats.tileStats.map : null;
  assert.ok(mapTile, 'the starter offers the Map layout: ' + JSON.stringify(stats.choices));
  assert.ok(mapTile.distinct >= 5 && mapTile.maxShare < 0.9,
    'the Map layout preview shows its map tiles, not a blank fill: ' + JSON.stringify(mapTile));
  await request({ cmd: 'panels', op: 'mode', panel: 'inspector', mode: 'expanded' });
  await settled();
  console.log('Layouts passed: tile previews, the spread-page span grid, a layout switch through the picker, undo, the pane toggle, and the rail\u2019s true shapes.');
} finally {
  try { process.kill(-child.pid, 'SIGTERM'); } catch {}
  await Promise.race([exited, sleep(5000, undefined, { ref: false })]);
  await rm(dir, { recursive: true, force: true });
}
