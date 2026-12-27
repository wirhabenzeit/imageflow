// What the canvas shows over and around its sheets, on a copy of the starter book: the captions, the guides of a spread and of the cover,
// the hover outline, the menu of a sheet that is not edited, the grid, a hidden cover and Space-drag; several spreads selected at once;
// and the hidden cover of a book that is opened again.
// Usage: npm run build && bash mac/build.sh && node mac/checks/canvas.mjs [folder for pictures of the window]
import assert from 'node:assert/strict';
import { readFile, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { launch } from './document-app.mjs';

const out = process.argv[2] && resolve(process.argv[2]);
const app = await launch();
try {
  const canvas = (command = {}) => app.inWindow({ cmd: 'canvas', op: 'state', ...command });
  const menu = (...path) => app.ask({ cmd: 'menu', path });
  const choose = async (...path) => assert.equal((await menu(...path)).enabled, true, path.join(' › ') + ' is off');
  const until = (what, holds, seconds) => app.until(what, async () => { const state = await canvas(); return holds(state) && state; }, seconds);
  const select = (sheet) => app.inWindow({ cmd: 'sidebar', op: 'select', sheet });
  const picture = async (name) => { if (out) { await new Promise((done) => setTimeout(done, 700)); await app.inWindow({ cmd: 'screenshot', cache: true, path: join(out, name + '.png') }); } };
  await app.opened();

  let state = await until('the sheets have their captions', (s) => s.ids[0] === '.cover' && s.captions.length === s.ids.length && s.captions.length > 2 && s.captions[1].symbol, 60);
  const cover = state.ids.indexOf('.cover');
  assert.equal(cover, 0, 'the starter book has a cover');
  assert.match(state.captions[cover].title, /^Cover/);
  assert.match(state.captions[1].title, /^Pages? \d/);
  assert.ok(['Spread layout', 'Two page layouts', 'Single page'].includes(state.captions[1].symbol));
  assert.ok(state.frames.every(([x]) => x === state.frames[0][0]), 'one column');
  console.log('ok   captions above the sheets: ' + state.captions.slice(0, 3).map(({ title }) => title).join(' / '));

  await select(1);
  assert.deepEqual(state.shown, [], 'no guides until they are asked for');
  await choose('View', 'Show Guides');
  state = await until('the guides show', (s) => s.guides && s.shown.some(({ sheet }) => sheet === 1) && s.shown.some(({ sheet }) => sheet === cover));
  const of = (sheet) => state.shown.find((one) => one.sheet === sheet);
  assert.deepEqual(of(1).frame, state.frames[1], 'the guides lie on their sheet');
  assert.ok(of(1).kinds.includes('trim') && of(1).kinds.includes('safe'), of(1).kinds.join());
  assert.ok(of(cover).kinds.includes('fold'), 'the cover shows its spine and flaps: ' + of(cover).kinds.join());
  assert.equal(state.guidesOnTop, true, 'over the live editor');
  await picture('canvas-guides-spread');
  await select(cover);
  await picture('canvas-guides-cover');
  await choose('View', 'Show Guides');
  await until('the guides are gone', (s) => !s.guides && !s.shown.length);
  console.log('ok   View › Show Guides: bleed and safe area on a spread, folds on the cover');

  await select(1);
  state = await canvas({ op: 'hover', sheet: 2, x: 0.25, y: 0.5 });
  assert.ok(state.hover, 'a sheet under the pointer is outlined');
  assert.equal((await canvas({ op: 'hover', sheet: 1 })).hover, null, 'the edited sheet is marked by its editor');
  console.log('ok   the hover outline');

  const titles = (await canvas({ op: 'menu', sheet: 2 })).titles;
  for (const title of ['Duplicate Spread', 'Delete Spread']) assert.ok(titles.includes(title), 'the menu of another sheet: ' + titles.join(', '));
  await until('the menu selected its sheet', (s) => s.selected === 2);
  assert.deepEqual((await canvas({ op: 'menu', sheet: cover })).titles, ['Hide Cover']);
  console.log('ok   the menu of a sheet that is not being edited');

  await select(1);
  await choose('View', 'Canvas Layout', 'Grid');
  state = await until('two columns', (s) => s.grid && s.columns === 2);
  assert.equal(state.frames[0][1], state.frames[1][1], 'two sheets in the first row');
  assert.ok(state.frames[1][0] > state.frames[0][0] + state.frames[0][2], 'side by side');
  await picture('canvas-grid-2');
  await choose('View', 'Canvas Layout', 'Columns', '3 Columns');
  state = await until('three columns', (s) => s.columns === 3 && s.frames[2][1] === s.frames[0][1]);
  await picture('canvas-grid-3');
  // Down is the sheet below, in the same column.
  await select(1);
  await canvas({ op: 'key', key: 'down' });
  await until('the sheet below', (s) => s.selected === 4);
  await choose('View', 'Canvas Layout', 'Vertical');
  await until('one column again', (s) => s.columns === 1 && !s.grid);
  console.log('ok   Canvas Layout: grid with columns, and back');

  await select(cover);
  await choose('View', 'Show Cover');
  state = await until('the cover is hidden', (s) => !s.cover && s.frames[cover][2] === 0 && s.selected === 1);
  assert.equal(state.frames[1][1], state.frames[cover][1], 'the first spread stands where the cover did');
  await picture('canvas-no-cover');
  await select(cover);
  await until('a cover that is chosen is shown', (s) => s.cover && s.frames[cover][2] > 0);
  console.log('ok   Show Cover');

  await select(1);
  assert.deepEqual((await canvas({ op: 'pan', by: [0, 60] })).moved, [0, 0], 'at fit there is nowhere to go');
  for (let step = 0; step < 4; step += 1) await choose('View', 'Zoom In');
  await new Promise((done) => setTimeout(done, 500));
  const pan = await canvas({ op: 'pan', by: [-40, 60] });
  assert.ok(pan.magnification > 1 && pan.moved[1] !== 0, 'Space-drag moves a zoomed canvas: ' + JSON.stringify(pan.moved));
  console.log('ok   Space-drag moves the zoomed canvas');
  await choose('View', 'Zoom to Fit');

  // A scroll selects nothing, however far away it rests. What was open stays open there.
  await select(1);
  await app.until('the title is in the editor', async () => (await app.inWindow({ cmd: 'sidebar', op: 'state' })).ready);
  await app.inWindow({ cmd: 'surface', click: true, x: 0.73, y: 0.83 });
  await until('its heading is open', (s) => s.edited && s.bar, 10);
  await canvas({ op: 'scroll', sheet: 6 });
  await new Promise((done) => setTimeout(done, 800));
  state = await canvas();
  assert.deepEqual([state.selected, state.inView, state.bar], [1, false, false], 'nothing is selected, and the bar of an unseen sheet is away');
  await app.inWindow({ cmd: 'panels', op: 'mode', panel: 'inspector', mode: 'hidden' });
  assert.equal((await canvas()).inView, false, 'a panel does not take the canvas back to it');
  await app.inWindow({ cmd: 'panels', op: 'mode', panel: 'inspector', mode: 'expanded' });
  await canvas({ op: 'scroll', sheet: 1 });
  await until('the bar is back with its sheet', (s) => s.inView && s.bar && s.edited && s.selected === 1);
  await app.inWindow({ cmd: 'page', op: 'actions', actions: [{ name: 'done' }] });
  await until('it is closed', (s) => !s.bar && !s.edited);
  await canvas({ op: 'scroll', sheet: 6 });
  await canvas({ op: 'key', key: 'down' });
  await until('an arrow key goes from the selected sheet, and shows where it went', (s) => s.selected === 2 && s.inView);
  await canvas({ op: 'scroll', sheet: 6 });
  await canvas({ op: 'click', sheet: 6 });
  await until('a click selects', (s) => s.selected === 6 && s.inView);
  console.log('ok   a scroll selects nothing: the open editor and the keys stay with the selected sheet');

  // Nothing changes a sheet that is out of view. What would brings it back first, and a key does only that.
  const undoLabel = async () => (await app.inWindow({ cmd: 'sidebar', op: 'selection' })).undo;
  const away = async () => { await canvas({ op: 'scroll', sheet: 7 }); await until('sheet 4 is out of view', (s) => s.selected === 4 && !s.inView); };
  const press = (code, characters) => canvas({ op: 'press', code, characters });
  await select(4);
  await app.until('sheet 4 is in the editor', async () => (await app.inWindow({ cmd: 'sidebar', op: 'state' })).ready);
  await app.inWindow({ cmd: 'surface', click: true, x: 0.3, y: 0.4 });
  await until('its photo is open', (s) => s.bar && s.edited && s.keys === 'page', 10);
  await away();
  await press(123, '\uF702');
  await until('an arrow brings the photo back', (s) => s.inView && s.bar);
  // Longer than the page waits before it saves a crop.
  await new Promise((done) => setTimeout(done, 700));
  assert.equal(await undoLabel(), null, 'and does not move it');
  await press(123, '\uF702');
  await app.until('the next one moves it', async () => await undoLabel() === 'Crop updated', 10);
  await app.inWindow({ cmd: 'page', op: 'actions', actions: [{ name: 'done' }] });
  const sheets = (await until('nothing is open', (s) => !s.bar && !s.edited && s.keys === 'page')).ids;
  await away();
  await press(51, '\x7f');
  state = await until('Delete shows the sheet', (s) => s.inView);
  assert.deepEqual([state.ids, await undoLabel()], [sheets, 'Crop updated'], 'and deletes nothing');
  await press(51, '\x7f');
  await until('the next one deletes it', (s) => s.ids.length === sheets.length - 1, 10);
  await app.inWindow({ cmd: 'sidebar', op: 'undo' });
  await until('and Undo has it back', (s) => s.ids.join() === sheets.join() && s.selected === 4 && s.inView, 10);
  await app.until('its layouts are on show', async () => (await app.inWindow({ cmd: 'layouts', op: 'read' })).spreadId === sheets[4], 10);
  await away();
  await app.inWindow({ cmd: 'layouts', op: 'switch' });
  await until('a layout shows the sheet that gets it', (s) => s.selected === 4 && s.inView);
  await app.until('the layout is in the book', async () => await undoLabel() !== 'Crop updated', 10);
  await away();
  await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 4 });
  await until('a click on the selected tile shows its sheet', (s) => s.selected === 4 && s.inView);
  console.log('ok   a key, a layout and a click in the list bring back the selected sheet before anything changes it');

  // Several spreads of the list at once.
  const list = (command = {}) => app.inWindow({ cmd: 'sidebar', op: 'selection', ...command });
  const listUntil = async (what, holds) => {
    let last;
    try { return await app.until(what, async () => { last = await list(); return holds(last) && last; }, 10); } catch (error) { throw new Error(error.message + ' ' + JSON.stringify(last)); }
  };
  await select(2);
  const before = (await list()).ids, [a, b, c, d] = before.slice(2, 6);
  await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 3, shift: true });
  await listUntil('⇧-click selects two', (s) => s.selected.join() === [a, b].join() && s.requested === 3);
  await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 5, command: true });
  await listUntil('⌘-click adds a third', (s) => s.selected.join() === [a, b, d].join() && s.requested === 5);
  await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 5, command: true });
  await listUntil('⌘-click takes it away again', (s) => s.selected.join() === [a, b].join());
  await app.inWindow({ cmd: 'sidebar', op: 'press', code: 125, characters: '\uF701', shift: true });
  await listUntil('⇧-down extends', (s) => s.selected.length === 3);
  await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 2 });
  await listUntil('a plain click selects one', (s) => s.selected.join() === a && s.requested === 2);
  await app.inWindow({ cmd: 'sidebar', op: 'press', code: 0, characters: 'a', command: true });
  let group = await listUntil('⌘A selects the spreads, not the cover', (s) => s.selected.length === s.ids.length - 1 && !s.selected.includes('.cover'));
  assert.equal(group.requested, 2, 'the sheet on show stays');
  console.log('ok   ⇧-click, ⌘-click, ⇧-arrows and ⌘A select several spreads, not the cover');

  await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 2 });
  await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 3, shift: true });
  group = await listUntil('two again', (s) => s.selected.join() === [a, b].join());
  await picture('canvas-selection');
  group = await list({ sheet: 3 });
  assert.equal(group.selected.length, 2, 'a right click within the selection keeps it');
  const titles2 = group.menu.map(({ title }) => title);
  assert.ok(!titles2.includes('Change Layout') && !titles2.includes('Swap Pages'), titles2.join());
  assert.ok(titles2.includes('Duplicate 2 Spreads') && titles2.includes('Delete 2 Spreads'), 'the menu says how many it means: ' + titles2.join());
  assert.ok(group.can.down && group.can.delete && group.can.duplicate);
  assert.equal(group.can.up, false, 'nothing goes before the opening page');
  await choose('Book', 'Move Down');
  group = await listUntil('both moved down', (s) => s.ids.slice(2, 5).join() === [c, a, b].join());
  assert.deepEqual(group.selected, [a, b], 'still selected');
  assert.equal(group.undo, '2 spreads moved');
  const edit = (await app.ask({ cmd: 'menus' })).menus.find(({ title }) => title === 'Edit').items.map(({ title }) => title);
  const undo = edit.find((title) => title.startsWith('Undo'));
  console.log('     Edit offers: ' + undo);
  await choose('Edit', undo);
  await listUntil('one Undo moves both back', (s) => s.ids.join() === before.join());
  console.log('ok   Move Down moves the selection, and one Undo takes it back');

  // With sheets between them the rows move one past another, and the sheet on show goes along.
  const [e, f] = before.slice(6, 8);
  await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 2 });
  await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 4, shift: true });
  await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 7, command: true });
  await listUntil('four with a gap', (s) => s.selected.join() === [a, b, c, f].join() && s.requested === 7);
  await choose('Book', 'Move Down');
  await listUntil('each block moved down, still selected and on show', (s) => s.ids.slice(2, 7).join() === [d, a, b, c, e].join()
    && s.selected.join() === [a, b, c, f].join() && s.ids[s.requested] === f);
  await choose('Book', 'Move Up');
  await listUntil('and up again', (s) => s.ids.join() === before.join() && s.selected.join() === [a, b, c, f].join() && s.ids[s.requested] === f);
  await choose('Book', 'Move to End');
  await listUntil('to the end, far from where the view was', (s) => s.ids.slice(-5, -1).join() === [a, b, c, f].join()
    && s.selected.join() === [a, b, c, f].join() && s.ids[s.requested] === f);
  await new Promise((done) => setTimeout(done, 800));
  assert.deepEqual((await list()).selected, [a, b, c, f], 'and stays selected when the canvas has settled');
  await choose('Edit', (await app.ask({ cmd: 'menus' })).menus.find(({ title }) => title === 'Edit').items.map(({ title }) => title).find((title) => title.startsWith('Undo')));
  await listUntil('back again', (s) => s.ids.join() === before.join());
  console.log('ok   a selection with a gap moves as blocks, and the sheet on show goes with it');

  await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 2 });
  await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 3, shift: true });
  await choose('Book', 'Duplicate 2 Spreads');
  group = await listUntil('the copies are selected', (s) => s.ids.length === before.length + 2 && s.selected.length === 2 && !s.selected.some((id) => before.includes(id)));
  assert.equal(group.undo, '2 spreads duplicated');
  await choose('Book', 'Delete 2 Spreads');
  group = await listUntil('the copies are gone', (s) => s.ids.join() === before.join() && s.selected.length === 1);
  assert.equal(group.undo, '2 spreads deleted');
  console.log('ok   Duplicate and Delete Spread take the selection and say how many, each as one step');

  // A sheet chosen on the canvas is meant alone, though it is one of those selected: nothing there shows that others are.
  const book = async () => (await app.ask({ cmd: 'menus' })).menus.find(({ title }) => title === 'Book').items.map(({ title }) => title);
  const two = async () => {
    await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 2 });
    await app.inWindow({ cmd: 'sidebar', op: 'click', sheet: 3, shift: true });
    await listUntil('two are selected', (s) => s.selected.join() === [a, b].join() && s.requested === 3);
  };
  for (const [how, command, shown] of [
    ['a click in the live editor', { op: 'click', sheet: 3, x: 0.25 }, b],
    ['a click on the preview of another of them', { op: 'click', sheet: 2 }, a],
    ['a menu of the canvas', { op: 'menu', sheet: 2 }, a],
    ['an arrow key on the canvas', { op: 'key', key: 'down' }, c],
  ]) {
    await two();
    await canvas(command);
    await listUntil(how + ' leaves one', (s) => s.selected.join() === shown);
    assert.ok((await book()).includes('Delete Spread'), how + ': ' + (await book()).join());
  }
  console.log('ok   a sheet chosen on the canvas is selected alone');

  // A hidden cover is remembered for the book: it opens on a spread. Without spreads the cover is all there is to show.
  await select(1);
  await choose('View', 'Show Cover');
  await until('the cover is hidden', (s) => !s.cover);
  const reopen = async (change) => {
    await app.ask({ cmd: 'close' });
    await app.until('the book is closed', async () => !(await app.ask({ cmd: 'state' })).documents.length);
    await change?.();
    await app.ask({ cmd: 'open', paths: [app.book] });
    await app.opened();
  };
  await reopen();
  await until('it opens on the first spread, the cover still hidden', (s) => !s.cover && s.frames[cover]?.[2] === 0 && s.selected === 1 && s.frames[1][2] > 0);
  await reopen(async () => {
    const file = join(app.book, 'project.json');
    await writeFile(file, JSON.stringify({ ...JSON.parse(await readFile(file, 'utf8')), spreads: [] }));
  });
  await until('a book of only a cover shows it', (s) => s.ids.join() === '.cover' && s.frames[0]?.[2] > 0);
  console.log('ok   a hidden cover is kept when the book opens again, unless it is the only sheet');
  console.log('Canvas passed.');
} finally {
  await app.stop();
}
