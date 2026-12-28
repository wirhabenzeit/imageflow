// The edited sheet while the canvas zooms: sharp at every zoom, also the last, and never presented laid out for another scale than its texture has.
// The sheet's frame is made slow at every new scale or size, as a full page of a real book is: that is when a frame of the wrong scale has time to show.
// The bar of what is edited stands at the foot of the canvas, at the same place and of the same height at every zoom, whatever is edited.
// Usage: npm run build && bash mac/build.sh && node mac/checks/zoom.mjs    (opens a window; a locked screen is enough)
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { constants } from 'node:fs';
import { cp, mkdir, mkdtemp, readFile, realpath, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { clearAway, helpersOf, pageOpenEditor } from './document-app.mjs';
import { painted } from './surface.mjs';

const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-zoom-')));
const home = join(work, 'home'), book = join(work, 'copies/Zoom.imageflow');
const copy = { recursive: true, mode: constants.COPYFILE_FICLONE, verbatimSymlinks: true };
await mkdir(home);
await cp(resolve('sample/starter'), book, { ...copy, filter: path => basename(path) !== 'node_modules' });
await cp(resolve('sample/shared/photos'), join(book, 'photos'), copy);
// A map in place of the first panorama.
const project = JSON.parse(await readFile(join(book, 'project.json'), 'utf8'));
project.spreads.splice(project.spreads.findIndex(one => one.definition === 'panorama'), 1, { id: 'where', definition: 'map', params: {}, boxes: {} });
await writeFile(join(book, 'project.json'), JSON.stringify(project, null, 2));
// A green patch in the sheet's lower right corner, and the wait.
const index = join(book, 'template/index.tsx');
await writeFile(index, await readFile(index, 'utf8') + `
if (typeof window !== 'undefined' && location.search.includes('view=sheet')) {
  const w: any = window, patch = document.createElement('div'), now = () => [w.innerWidth, w.innerHeight, w.devicePixelRatio].join();
  patch.style.cssText = 'position:fixed;right:0;bottom:0;width:40px;height:40px;background:#10c030;z-index:9999';
  document.documentElement.append(patch);
  let was = now();
  const look = () => {
    if (was !== now()) for (const end = performance.now() + 120; performance.now() < end;);
    was = now();
    w.requestAnimationFrame(look);
  };
  look();
}
`);
await writeFile(join(work, 'photos.json'), JSON.stringify({ status: 'denied', onRequest: 'denied', assets: [] }));

const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'), ['--user-data', join(work, 'data'), '--copies', join(work, 'copies'), '--book', book,
  '--use-mock-keychain', '--disable-background-networking', '-ApplePersistenceIgnoreState', 'YES'], {
  cwd: work, stdio: ['pipe', 'ignore', 'pipe'],
  env: { PATH: '/usr/bin:/bin', HOME: home, CFFIXED_USER_HOME: home, TMPDIR: tmpdir(), USER: process.env.USER, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_VISIBLE: process.env.IMAGEFLOW_VISIBLE ?? '',
    IMAGEFLOW_FAKE_PHOTOS: join(work, 'photos.json'), IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_USER_DATA: join(work, 'service') },
});
const exited = new Promise(done => child.once('exit', done)), pending = new Map();
let log = '', next = 0, helpers = [];
child.stdin.on('error', () => {});
createInterface({ input: child.stderr }).on('line', line => {
  if (!line.startsWith('TEST ')) { log += line + '\n'; return; }
  const reply = JSON.parse(line.slice(5));
  pending.get(reply.id)?.(reply);
});
const request = command => new Promise((done, fail) => {
  const id = ++next, timer = setTimeout(() => fail(new Error('No answer to ' + command.cmd)), 40_000);
  pending.set(id, reply => { pending.delete(id); clearTimeout(timer); if (reply.error) fail(new Error(reply.error)); else done(reply); });
  child.stdin.write(JSON.stringify({ ...command, id }) + '\n');
});
const tell = command => request({ cmd: 'window', book: 'Zoom', command });
const surface = command => tell({ cmd: 'surface', ...command });
const debug = async () => JSON.parse((await surface({ popups: true })).popups);
const evaluate = async script => JSON.parse((await tell({ cmd: 'eval', script: `JSON.stringify(${script})` })).result);
async function until(what, read, seconds = 60) {
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what);
    await sleep(30);
  }
}

try {
  await until('the live sheet', async () => {
    const one = (await request({ cmd: 'state' })).documents[0];
    if (one?.sheets.some(({ buttons }) => buttons.includes('Not Now'))) await request({ cmd: 'press', title: 'Not Now' });
    return one?.page && tell({ cmd: 'sidebar', op: 'state' }).then(state => state.ready, () => false);
  });
  await until('the previews', () => /Preview pass finished/.test(log));

  // A Retina display and a window that fills most of it, wherever the check runs.
  await surface({ backing: 2, window: [1700, 1050] });
  const [, height] = await evaluate('[innerWidth, innerHeight]'), corner = { x: 0.97, y: 0.94 };
  await surface({ zoom: 0.5 });
  await painted(surface);
  // A point just inside the patch's left edge.
  const edge = [1160.5, height - 25];
  await surface({ watch: edge });
  const steps = [];
  for (const zoom of [0.8, 1.2, 1.5, 1.9, 2.4, 3.2, 4, 2, 1]) {
    await surface({ zoom, ...corner });
    // Longer than the frame is slow: what is wrong shows by then.
    const from = Date.now(), paint = await painted(surface);
    steps.push([zoom, paint.needed.toFixed(2), paint.density.toFixed(2), paint.width + '×' + paint.height, Date.now() - from + ' ms'].join('  '));
    await sleep(300);
  }
  // A pinch, whose steps come faster than the page can follow.
  for (let zoom = 1; zoom < 4; zoom *= 1.04) await surface({ zoom, ...corner });
  for (let zoom = 4; zoom > 0.6; zoom /= 1.04) await surface({ zoom, ...corner });
  await painted(surface);
  await sleep(300);
  const { colors, refused, presented } = (await debug()).paint;
  const wrong = colors.map(one => one.split(' ')).filter(one => one[10] !== '10c030');
  assert.ok(colors.length >= 6, 'frames were presented at the steps: ' + colors.length);
  assert.deepEqual(wrong, [], wrong.length + ' of ' + colors.length + ' frames have not the sheet’s corner where it is');
  console.log('ok   no frame of another scale: ' + presented + ' presented, ' + refused + ' refused\n     zoom, needed and painted pixels per layout pixel, texture, time\n     ' + steps.join('\n     '));

  await surface({ zoom: 9, ...corner });
  const most = await painted(surface), last = (await surface({})).zoom;
  assert.ok(last >= 4 && most.needed > 8, 'the last zoom: ' + JSON.stringify(most));
  assert.ok(most.density >= most.needed - 0.001 && most.covers, JSON.stringify(most));
  assert.ok(most.width * most.height * 4 < 64e6, 'a buffer is of the size of the window: ' + JSON.stringify(most));
  // The patch's edge is as sharp as the texture: a stretched one has a ramp of pixels there.
  await until('a sharp edge', async () => {
    const row = (await debug()).paint.colors.at(-1).split(' ').map(one => one.match(/../g).map(part => parseInt(part, 16)));
    // The ground is a photo, of nearly one color there.
    const like = color => row.filter(one => one.every((part, i) => Math.abs(part - color[i]) < 24)).length;
    return like(row[16]) >= 6 && row.length - like(row[16]) - like(row[0]) <= 2;
  }, 3).catch(async () => assert.fail('the edge is not sharp: ' + (await debug()).paint.colors.at(-1)));
  console.log('ok   sharp at the last zoom, ' + last.toFixed(2) + ': ' + most.density.toFixed(2) + ' pixels painted for ' + most.needed.toFixed(2) + ' on the screen, in ' + most.width + '×' + most.height);

  // Scrolled out of the part and back.
  const start = most.part;
  for (const [x, y] of [[-300, -60], [-300, -60], [600, 120]]) {
    await surface({ scroll: [x, y] });
    const paint = await painted(surface);
    assert.ok(paint.density >= paint.needed - 0.001, JSON.stringify(paint));
    if (x < 0) assert.notEqual(paint.part, start);
  }
  await sleep(200);
  assert.ok((await debug()).paint.colors.every(one => one.split(' ')[10] === '10c030'), 'every frame has the corner where it is');
  console.log('ok   the part follows the scroll');

  // The pointer, the caret and a dropdown where only a part of the sheet is painted.
  await evaluate(`(() => {
    const add = (tag, id, css) => { const one = document.createElement(tag); one.id = id; one.style.cssText = 'position:fixed;z-index:9999;' + css; document.body.append(one); return one; };
    const area = add('textarea', 'zoom-text', 'left:1070px;top:${height - 60}px;width:80px;height:24px;font:10px/12px sans-serif');
    area.onmousedown = event => { area.dataset.at = event.clientX + ',' + event.clientY; };
    const select = add('select', 'zoom-select', 'left:1070px;top:${height - 100}px;width:80px;height:20px');
    for (let i = 0; i < 3; i++) select.add(new Option('Choice ' + i, i));
    return true;
  })()`);
  await sleep(200);
  await surface({ click: true, x: 1100.5 / 1200, y: (height - 50 + 0.5) / height });
  const at = await until('the click', () => evaluate(`document.querySelector('#zoom-text').dataset.at ?? null`), 3);
  assert.equal(at, '1100,' + (height - 50));
  await surface({ text: 'Zoom' });
  await until('the text', () => evaluate(`document.querySelector('#zoom-text').value === 'Zoom'`), 3);
  await until('the caret in view', async () => { const now = await surface({ inputState: true }); return now.caretInView && now.selection[0] === 4; }, 3);
  await surface({ mouse: 'down', x: 1110 / 1200, y: (height - 90) / height });
  await surface({ mouse: 'up', x: 1110 / 1200, y: (height - 90) / height });
  const { rect } = await until('the dropdown', async () => { const { popup } = await debug(); return popup.visible && popup.painted && popup; }, 3);
  assert.ok(Math.abs(rect[0] - 1070) <= 3 && rect[2] >= 70 && rect[2] < 140 && (Math.abs(rect[1] - (height - 80)) <= 3 || Math.abs(rect[1] + rect[3] - (height - 100)) <= 3), 'the dropdown is at its control: ' + rect);
  await surface({ mouse: 'click', x: (rect[0] + 20) / 1200, y: (rect[1] + rect[3] * 0.85) / height });
  await until('the choice', () => evaluate(`document.querySelector('#zoom-select').value === '2'`), 3);
  // Keys that would scroll the zoomed page, and a focus out of view, leave the part where it is.
  const part = (await debug()).paint.part;
  await evaluate(`(() => { for (const id of ['#zoom-text', '#zoom-select']) document.querySelector(id).remove(); const far = document.createElement('input'); far.id = 'zoom-far'; far.style.cssText = 'position:fixed;left:5px;top:5px'; document.body.append(far); far.focus(); return true; })()`);
  await surface({ text: 'far' });
  await sleep(300);
  const offset = await evaluate('[visualViewport.offsetLeft, visualViewport.offsetTop]'), place = part.match(/[\d.]+/g).map(Number);
  assert.ok(Math.abs(offset[0] - place[0]) < 0.6 && Math.abs(offset[1] - place[1]) < 0.6, 'the part stays: ' + offset + ' for ' + part);
  await evaluate(`(() => { document.querySelector('#zoom-far').remove(); return true; })()`);
  assert.equal((await debug()).paint.colors.at(-1).split(' ')[10], '10c030');
  console.log('ok   pointer, text, caret and dropdown in the part');
  // A text, a photo, the settings of a story and a map: one bar, at one place, however large the sheet is.
  const feet = new Set(), inspector = command => tell({ cmd: 'inspector', ...command });
  for (const [kind, sheet, id] of [['text', 1, 'field:heading'], ['crop', 1, 'hero'], ['popover', 8, 'body'], ['element', 5, 'map']]) {
    const { ids } = await tell({ cmd: 'sidebar', op: 'state' });
    await surface({ zoom: 1 });
    await tell({ cmd: 'sidebar', op: 'select', sheet });
    await until('what is on sheet ' + sheet, async () => {
      const [side, now] = [await tell({ cmd: 'sidebar', op: 'state' }), await inspector({ op: 'state' })];
      return side.ready && side.aligned && now.spreadId === ids[sheet] && now.contents;
    });
    if (kind === 'element') await tell({ cmd: 'eval', script: `${pageOpenEditor}({ element: 'map' }).then(() => 'true')` });
    else await inspector({ op: 'selectContent', id });
    const bar = await until('the bar of the ' + kind, async () => { const now = await tell({ cmd: 'editBar' }); return now.kind === kind && !now.hidden && now; }, 20);
    for (const zoom of [1, 2.5, 3.6]) {
      await surface({ zoom });
      await painted(surface);
      const { frame: [x, y, width, height], canvas, hidden } = await tell({ cmd: 'editBar' });
      assert.ok(!hidden && width === bar.frame[2], `${kind} at ${zoom}: ${width} wide, not ${bar.frame[2]}`);
      assert.ok(Math.abs(x + width / 2 - canvas[0] - canvas[2] / 2) < 1.5 && x >= canvas[0], `${kind} at ${zoom}: in the middle of the canvas`);
      feet.add([y - canvas[1], height].join());
      // Nothing of the page's own bars shows, which grow with the sheet.
      assert.deepEqual(await evaluate(`[...document.querySelectorAll('.crop-toolbar, .inline-editor-bar, .edit-popover-compact > *')].filter(one => getComputedStyle(one).visibility !== 'hidden' && getComputedStyle(one).display !== 'none').map(one => one.className)`), [], kind);
    }
    await tell({ cmd: 'editBar', op: 'done' });
    await until('the bar goes', async () => (await tell({ cmd: 'editBar' })).hidden, 10);
  }
  assert.equal(feet.size, 1, 'one place and height above the panel: ' + [...feet].join(' | '));
  console.log('ok   the bar of a text, a photo, a story and a map at one place at every zoom');
  helpers = helpersOf(child);
  await request({ cmd: 'quit' });
  await Promise.race([exited, sleep(10_000)]);
} catch (error) {
  console.log('FAIL ' + String(error.stack).slice(0, 3000) + '\n' + log.slice(-2000));
  process.exitCode = 1;
} finally {
  if (child.exitCode === null && child.signalCode === null) { helpers = helpersOf(child); child.kill('SIGKILL'); await exited; }
  if (process.env.KEEP) console.log(work); else await clearAway(work, helpers);
}
