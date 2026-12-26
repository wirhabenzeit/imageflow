// Opens the app on a disposable starter book and drives the sidebar through IMAGEFLOW_TEST_CONTROL: the cover
// entry and its labels, the quick actions (add, duplicate, delete, the right-click menu) with undo, a book
// settings edit, selection, keyboard, divider resize, collapse and restore, move, undo, redo and swap. After
// every step the embedded editor must show the selected spread at the saved revision, and no preview may drop
// to a placeholder.
// Usage: npm run build && bash mac/build.sh && node mac/checks/sidebar.mjs (opens a window; the Mac must be unlocked)
import assert from 'node:assert/strict';
import { checkSpreadStress } from './spread-stress.mjs';
import { spawn } from 'node:child_process';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const dir = await mkdtemp(join(tmpdir(), 'imageflow-sidebar-'));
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
  if (!webkit) await checkSpreadStress(request, settled);
  const initial = await settled();
  assert.ok(initial.width >= 150 && initial.width <= 340);

  // The cover is the sidebar's own first entry (A2), and every tile carries its pages and its layout's name
  // instead of pixel sizes (A1): "Cover · Photo wrap", "1 Photo title", "2–3 Full-bleed photo / Contents". The cover
  // is always there when the template offers one (E4): the first cover layout, never a "Choose a layout" row.
  assert.equal(initial.ids[0], '.cover', 'the cover is the first sheet');
  assert.deepEqual(initial.labels[0], { pages: 'Cover', name: 'Photo wrap' });
  assert.equal(initial.book.cover, 'laid-out', 'the starter has a cover in its first cover layout');
  // The names come from the template (E2): a spread's own title, else its layout's label.
  const coast = initial.ids.indexOf('coast');
  assert.ok(coast > 0, 'the starter has a coast spread');
  assert.equal(initial.labels[coast].name, 'The coast', JSON.stringify(initial.labels[coast]));
  assert.equal(initial.book.title, 'Along the coast');
  assert.equal(initial.book.spreads, initial.ids.length - 1, 'the header counts the spreads, not the cover');
  assert.ok(initial.book.pages >= initial.book.spreads, 'the header counts pages');
  assert.deepEqual(initial.actions[0], { add: false, duplicate: false, delete: false, up: false, down: false, start: false, end: false },
    'the cover offers no spread action');
  assert.equal(initial.labels[1].pages, '1');
  assert.equal(initial.labels[1].name, 'Photo title', JSON.stringify(initial.labels[1]));
  assert.equal(initial.labels[2].pages, '2–3', JSON.stringify(initial.labels[2]));
  assert.ok(initial.labels[2].name.includes('Contents'), JSON.stringify(initial.labels[2]));

  const sheet = initial.movable.findIndex((value, i) => value && initial.movable[i + 1]);
  assert.ok(sheet >= 0);
  await action('select', { sheet });
  assert.equal((await settled()).selection, sheet);

  // The quick actions (A4): add, duplicate and delete are undoable book edits, and the same actions sit in the
  // sheet's right-click menu.
  const actions = initial.actions[sheet];
  assert.ok(actions.add && actions.duplicate && actions.delete, 'a middle spread takes every action');
  const menu = await action('menu', { sheet });
  const wanted = { 'New Spread': actions.add, 'Duplicate Spread': actions.duplicate, 'Move Up': actions.up,
    'Move Down': actions.down, 'Move to Start': actions.start, 'Move to End': actions.end,
    'Delete Spread': actions.delete };
  for (const [title, enabled] of Object.entries(wanted)) {
    assert.ok(menu.menu.includes(enabled ? title : '[' + title + ']'),
      'the context menu offers ' + title + (enabled ? '' : ' (disabled)') + ': ' + JSON.stringify(menu.menu));
  }

  // Change Layout (E5) is a submenu of the sheet's layouts, as in Electron, shown only with a choice to make.
  const layoutChoices = initial.layouts[sheet].choices;
  assert.equal(menu.menu.some(title => title.startsWith('Change Layout')), layoutChoices.length > 1,
    'Change Layout is offered with more than one layout: ' + JSON.stringify(menu.menu));

  await action('add', { sheet });
  const added = await settled();
  assert.equal(added.ids.length, initial.ids.length + 1, 'add inserted a spread');
  assert.equal(added.selection, sheet + 1, 'the new spread is selected');
  assert.notEqual(added.ids[sheet + 1], initial.ids[sheet + 1], 'the new spread sits after its anchor');
  assert.ok(added.undo, 'add is undoable');
  assert.equal(added.labels[sheet + 1].name, initial.labels[sheet].name,
    'a new spread continues the selected one\'s layout');
  await action('undo');
  const undoneAdd = await settled();
  assert.deepEqual(undoneAdd.ids, initial.ids, 'undo removed the added spread');
  assert.equal(undoneAdd.selection, sheet, 'the anchor is selected again');

  await action('duplicate', { sheet });
  const duplicated = await settled();
  assert.equal(duplicated.ids.length, initial.ids.length + 1, 'duplicate inserted a copy');
  assert.equal(duplicated.ids[sheet + 2], initial.ids[sheet + 1], 'the copy follows the original');
  assert.equal(duplicated.selection, sheet + 1, 'the copy is selected');
  assert.equal(duplicated.labels[sheet + 1].name, initial.labels[sheet].name, 'the copy keeps the layout name');
  await action('undo');
  assert.deepEqual((await settled()).ids, initial.ids, 'undo removed the copy');

  await action('delete', { sheet });
  const deleted = await settled();
  assert.equal(deleted.ids.length, initial.ids.length - 1, 'delete removed the spread');
  assert.equal(deleted.selection, sheet, 'the sheet after the deleted one is selected');
  assert.equal(deleted.ids[sheet], initial.ids[sheet + 1], 'the following sheet took its place');
  await action('undo');
  const restored = await settled();
  assert.deepEqual(restored.ids, initial.ids, 'undo restored the deleted spread');
  assert.equal(restored.selection, sheet, 'the restored spread is selected');

  // Move to Start / Move to End (E5) are undoable moves, like Electron's.
  const mover = initial.actions.findIndex(a => a.start && a.end);
  assert.ok(mover > 1, 'a middle spread can move to either end');
  await action('menu', { sheet: mover, choose: 'Move to Start' });
  const atStart = await settled();
  // As far as the template lets it: a fixed opening spread keeps its place, as in Electron.
  assert.ok(atStart.ids.indexOf(initial.ids[mover]) > 0 && atStart.ids.indexOf(initial.ids[mover]) < mover,
    'the spread moved towards the start: ' + atStart.ids);
  assert.equal(atStart.ids[atStart.selection], initial.ids[mover], 'the moved spread stays selected');
  await action('undo');
  assert.deepEqual((await settled()).ids, initial.ids, 'undo restored the order');
  await action('menu', { sheet: mover, choose: 'Move to End' });
  const atEnd = await settled();
  assert.ok(atEnd.ids.indexOf(initial.ids[mover]) > mover, 'the spread moved towards the end: ' + atEnd.ids);
  await action('undo');
  assert.deepEqual((await settled()).ids, initial.ids, 'undo restored the order');

  // Change Layout applies the chosen layout to the spread directly and is undoable.
  const other = layoutChoices.find(choice => choice.id !== initial.layouts[sheet].current);
  assert.ok(other, 'the spread has another layout to choose');
  await action('changeLayout', { sheet, definition: other.id });
  const relaid = await settled();
  assert.equal(relaid.layouts[sheet].current, other.id, 'the layout changed');
  assert.ok(relaid.labels[sheet].name.includes(other.label), 'the row carries the new layout\'s name: ' + JSON.stringify(relaid.labels[sheet]));
  assert.ok(relaid.undo, 'changing the layout is undoable');
  await action('undo');
  const relaidBack = await settled();
  assert.equal(relaidBack.layouts[sheet].current, initial.layouts[sheet].current, 'undo restored the layout');

  // The menu's own path runs the same command.
  await action('menu', { sheet, choose: 'Delete Spread' });
  assert.equal((await settled()).ids.length, initial.ids.length - 1, 'the menu deleted the spread');
  await action('undo');
  await settled();

  // The Book settings section (A6): folded by default, the book's parameters below the header, edited through
  // the inspector's own undoable path.
  assert.equal(initial.settingsVisible, true, 'the expanded sidebar shows the section');
  const opened = await action('settings', { collapsed: false });
  assert.equal(opened.settingsOpen, true, 'the section unfolds');
  const deadline = Date.now() + 30000;
  let fields;
  do {
    fields = (await action('state')).settingsFields;
    if (fields.length) break;
    await sleep(100);
  } while (Date.now() < deadline);
  assert.ok(fields.includes('theme') && fields.includes('textSize'),
    'the section lists the book settings: ' + JSON.stringify(fields));
  // The format selector (E1) sits above the parameters and lists the template's formats; a change is an undoable
  // book edit that goes through the service, and a format without a cover takes the cover sheet away.
  const formats = (await action('state')).settingsFormat;
  assert.ok(formats, 'the starter offers several formats, so the selector shows');
  assert.equal(formats.selected, 'square');
  assert.equal(formats.labels.length, 3, JSON.stringify(formats));
  const formatBefore = await settled();
  await action('settings', { format: 'landscape' });
  const landscape = await settled();
  assert.equal((await action('state')).settingsFormat.selected, 'landscape', 'the selector follows the book');
  assert.ok(!landscape.ids.includes('.cover'), 'a format without a cover has no cover sheet');
  assert.ok(landscape.undo, 'a format change is undoable');
  await action('undo');
  const formatUndone = await settled();
  assert.deepEqual(formatUndone.ids, formatBefore.ids, 'undo restored the format and its cover');
  assert.equal((await action('state')).settingsFormat.selected, 'square', 'the selector follows the undo');
  await action('settings', { collapsed: true });
  assert.equal((await action('state')).settingsOpen, false, 'the section folds again');
  await action('settings', { collapsed: false });

  const beforeSetting = await settled();
  await action('settings', { set: 'textSize', value: 11 });
  const afterSetting = await settled();
  assert.notEqual(afterSetting.revision, beforeSetting.revision, 'the book setting saved');
  assert.ok(afterSetting.undo, 'the book setting is undoable');
  await action('undo');
  assert.notEqual((await settled()).revision, afterSetting.revision, 'undo restored the book setting');

  await action('key', { code: 125 });
  assert.equal((await settled()).selection, sheet + 1, 'arrow selection');
  if (!webkit) {
    // Click back to the previous sheet. Sample the interval before the service
    // acknowledges open, when the old raster used to travel to the new sheet.
    await action('select', { sheet });
    let observedOpen = false;
    const deadline = Date.now() + 10000;
    while (Date.now() < deadline) {
      const state = await action('state');
      if (state.opening) {
        observedOpen = true;
        assert.equal(state.hasFrame, false, 'old frame on the incoming spread');
      }
      if (state.ready) break;
      await sleep(10);
    }
    assert.ok(observedOpen, 'missed the spread handoff');
    assert.equal((await settled()).selection, sheet);
    await action('select', { sheet: sheet + 1 });
    await settled();
  }
  // From the narrowest to the widest and back: the Book settings stay open, and no name in the sidebar is broken into lines.
  assert.equal((await action('settings', { collapsed: false })).settingsOpen, true);
  for (const width of [180, 200, 240, 290, 340, 260, 180]) {
    await action('divider', { width });
    await sleep(100);
    const state = await action('state');
    assert.ok(Math.abs(state.width - width) < 2, 'the sidebar takes ' + width + ': ' + state.width);
    assert.equal(state.settingsOpen, true, 'the Book settings stay open at ' + width);
    const labels = Object.entries(state.panelLabels);
    assert.ok(labels.some(([name]) => name === 'Book settings') && labels.some(([name]) => name === 'Spreads') && labels.length >= 8, JSON.stringify(labels));
    for (const [name, height] of labels) assert.ok(height > 5 && height <= 20, `"${name}" is ${height} points tall at ${width}`);
  }
  await action('settings', { collapsed: true });
  const resized = await action('divider', { width: 290 });
  assert.ok(Math.abs(resized.width - 290) < 2 && resized.canvasWidth < initial.canvasWidth);
  assert.ok((await action('toggle')).canvasWidth > resized.canvasWidth);
  assert.ok(Math.abs((await action('toggle')).width - resized.width) < 2);
  // The Inspector too comes back as wide as it was.
  const inspector = async mode => (await request({ cmd: 'panels', op: 'mode', panel: 'inspector', mode })).inspector;
  const shown = await inspector('expanded');
  assert.equal((await inspector('hidden')).width, 0);
  assert.ok(Math.abs((await inspector('expanded')).width - shown.width) < 2 && shown.width >= 240, 'the Inspector comes back as wide: ' + shown.width);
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

  // The cover (E4) is a sheet like the others: selecting it moves the live editor there and the app stays ready.
  await action('select', { sheet: 0 });
  const onCover = await settled();
  assert.equal(onCover.selection, 0, 'the live editor opened the cover');
  assert.equal(onCover.canvasSelection, 0, 'the canvas shows the cover');
  assert.ok(onCover.status.indexOf('does not exist') < 0, 'no error reported for the cover: ' + onCover.status);
  await action('select', { sheet: swap });
  await settled();

  if (!webkit) {
    await action('select', { sheet: swap === 1 ? 2 : 1 });
    await request({ cmd: 'close' });
    assert.equal(await Promise.race([exited, sleep(15000, -1, { ref: false })]), 0, 'close during handoff');
  }
  console.log('Sidebar passed: cover entry, labels, quick actions with undo (add, duplicate, delete, menu), '
    + 'book settings edit, selection, keyboard, split resize, collapse, restore, move, undo, redo, swap and live editor revision.');
} finally {
  if (child.exitCode == null && !child.signalCode) {
    try { process.kill(-child.pid, 'SIGTERM'); } catch {}
  }
  await Promise.race([exited, sleep(5000, undefined, { ref: false })]);
  await rm(dir, { recursive: true, force: true });
}
