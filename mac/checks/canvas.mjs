// What the canvas shows over and around its sheets, on a copy of the starter book: the captions, the guides of a spread and of the cover,
// the hover outline, the menu of a sheet that is not edited, the grid, a hidden cover and Space-drag.
// Usage: npm run build && bash mac/build.sh && node mac/checks/canvas.mjs [folder for pictures of the window]
import assert from 'node:assert/strict';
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

  let state = await until('the sheets have their captions', (s) => s.captions.length === s.ids.length && s.captions.length > 2 && s.captions[1].symbol, 60);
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
  console.log('Canvas passed.');
} finally {
  await app.stop();
}
