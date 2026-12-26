// The presentation of a book (View → Presentation, ⇧W): it fills the screen, shows the selected sheet sharply, is paged with keys and clicks up to the ends of the book, follows
// edits made elsewhere, and leaves the editor on the sheet shown last. Closing the book and quitting while it is on do no harm.
// Usage: npm run build && bash mac/build.sh && node mac/checks/preview-mode.mjs    (opens windows; a locked screen is enough. KEEP=1 keeps the pictures)
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { constants } from 'node:fs';
import { cp, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-preview-mode-')));
const home = join(work, 'home'), book = join(work, 'copies/Shown.imageflow'), started = Date.now();
const copy = { recursive: true, mode: constants.COPYFILE_FICLONE, verbatimSymlinks: true };
await mkdir(home);
await cp(resolve('sample/starter'), book, { ...copy, filter: path => basename(path) !== 'node_modules' });
await cp(resolve('sample/shared/photos'), join(book, 'photos'), copy);
await writeFile(join(work, 'photos.json'), JSON.stringify({ status: 'denied', onRequest: 'denied', assets: [] }));

const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'), ['--user-data', join(work, 'data'), '--copies', join(work, 'copies'), '--book', book,
  '--use-mock-keychain', '--disable-background-networking', '-ApplePersistenceIgnoreState', 'YES'], {
  cwd: work, stdio: ['pipe', 'ignore', 'pipe'],
  env: { PATH: '/usr/bin:/bin', HOME: home, CFFIXED_USER_HOME: home, TMPDIR: tmpdir(), USER: process.env.USER, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_VISIBLE: process.env.IMAGEFLOW_VISIBLE ?? '',
    IMAGEFLOW_FAKE_PHOTOS: join(work, 'photos.json'), IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_SERVICE_USER_DATA: join(work, 'service') },
});
const exited = new Promise(done => child.once('exit', (code, signal) => done({ code, signal }))), pending = new Map();
let log = '', next = 0;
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
const tell = command => request({ cmd: 'window', book: 'Shown', command });
const presentation = (command = {}) => tell({ cmd: 'presentation', ...command });
const sidebar = (command = {}) => tell({ cmd: 'sidebar', op: 'state', ...command });
const evaluate = async script => JSON.parse((await presentation({ script: `JSON.stringify(${script})` })).result);
async function until(what, read, seconds = 30) {
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what);
    await sleep(40);
  }
}
const said = what => console.log('ok   ' + String(Math.round((Date.now() - started) / 1000)).padStart(3) + ' s  ' + what);
const codes = { Escape: ['\x1b', 53], Right: ['\uf703', 124], Left: ['\uf702', 123], Home: ['\uf729', 115], End: ['\uf72b', 119], Space: [' ', 49], W: ['W', 13], G: ['g', 5] };
const press = (name, more = {}) => presentation({ key: codes[name][0], code: codes[name][1], ...more });

const live = () => until('the live sheet', async () => {
  const one = (await request({ cmd: 'state' })).documents[0];
  if (one?.sheets.some(({ buttons }) => buttons.includes('Not Now'))) await request({ cmd: 'press', title: 'Not Now' });
  return one?.page && sidebar().then(state => state.ready && state, () => undefined);
}, 60);
/** Waits until this sheet is on show, and drawn: what the page says of its place in the book, too. */
let now;
const shows = (sheet, at, count) => until('sheet ' + sheet + ' on show', async () => {
  now = await presentation({ script: `document.querySelector('.presentation-indicator')?.textContent.split(' · ')[1] ?? ''` }).catch(error => ({ sheet: error.message }));
  // An error is that of a page which is still loading.
  return now.open && now.sheet === sheet && now.result?.startsWith(at + 1 + ' / ' + count) && !(await evaluate(`!!document.querySelector('.presentation-message')`)) && now;
}, 10).catch(error => { throw new Error(error.message + ', but ' + now.sheet + ', ' + now.result + ' of ' + count, { cause: error }); });
const gone = async () => { const now = await until('the end of the presentation', async () => { const state = await presentation(); return !state.open && state; }); assert.equal(now.windows, 0, 'its window is gone'); return now; };
let shot = 0;
const picture = async () => { const path = join(work, 'shown-' + ++shot + '.png'); await presentation({ path }); return readFile(path); };

try {
  const { ids } = await live(), count = ids.length;
  assert.ok(count > 4 && ids[0] === '.cover', String(ids));
  await sidebar({ op: 'select', sheet: 2 });
  await until('the selection', async () => (await sidebar()).selection === 2);

  // By the menu, on the selected sheet.
  const before = await until('the menu item', async () => { const now = await presentation(); return now.enabled && now; });
  assert.deepEqual([before.title, before.open], ['Presentation', false]);
  const opened = await presentation({ choose: 'Presentation' });
  assert.deepEqual([opened.open, opened.title, opened.enabled], [true, 'End Presentation', true]);
  await shows(ids[2], 2, count);
  const { fills, surface } = await presentation(), paint = await until('a steady picture', async () => { const { paint } = JSON.parse((await presentation()).surface); return paint.steady && paint; });
  assert.ok(fills, 'the window fills the screen: ' + surface);
  const [width, ratio] = await evaluate('[innerWidth, devicePixelRatio]');
  assert.equal(paint.width, width * ratio);
  assert.ok(paint.covers && paint.density >= paint.needed && paint.presented > 0, JSON.stringify(paint));
  const third = await picture();
  said('the menu presents the selected sheet, ' + paint.width + '×' + paint.height + ' pixels on the whole screen');

  await press('Right');
  await shows(ids[3], 3, count);
  assert.notDeepEqual(await picture(), third, 'another picture');
  await press('Left');
  await shows(ids[2], 2, count);
  await press('Space');
  await shows(ids[3], 3, count);
  await presentation({ click: [0.2, 0.5] });
  await shows(ids[2], 2, count);
  await presentation({ click: [0.8, 0.5] });
  await shows(ids[3], 3, count);
  for (const [end, on, at] of [['Home', 'Left', 0], ['End', 'Right', count - 1]]) {
    await press(end);
    await shows(ids[at], at, count);
    await press(on);
    // Nothing is to happen.
    await sleep(300);
    await shows(ids[at], at, count);
    await picture();
  }
  said('keys and clicks turn the spreads, up to the cover and the last');

  // The overview takes the first Escape.
  await press('G');
  await until('the overview', () => evaluate(`!!document.querySelector('.presentation-overview')`));
  await press('Escape');
  await until('the spread', () => evaluate(`!document.querySelector('.presentation-overview')`));
  await press('Left');
  await shows(ids[count - 2], count - 2, count);
  await press('Escape');
  assert.equal((await gone()).title, 'Presentation');
  assert.equal((await sidebar()).selection, count - 2, 'the editor is on the sheet shown last');
  said('Escape leaves, and the editor is on the sheet shown last');

  // ⇧W, where no text takes it; again in the presentation. An agent takes away the sheet on show meanwhile.
  await until('the live sheet', async () => { const now = await presentation(); return now.enabled && (await tell({ cmd: 'page' })).connected; });
  await press('W', { shift: true, in: 'book' });
  await shows(ids[count - 2], count - 2, count);
  await request({ cmd: 'edit', book: 'Shown', operations: [{ op: 'remove_spread', spread: ids[count - 2] }] });
  await until('the book without the sheet', async () => (await presentation({ script: `document.querySelector('.presentation-indicator').textContent` })).result.endsWith(' / ' + (count - 1)));
  await press('Home');
  await press('Right');
  await shows(ids[1], 1, count - 1);
  await press('End');
  await shows(ids[count - 1], count - 2, count - 1);
  await press('W', { shift: true });
  await gone();
  assert.equal((await sidebar()).ids.length, count - 1);
  said('⇧W enters and leaves, and the presentation follows an edit made elsewhere');

  // The book is closed, at once and under a page that is still loading.
  for (const loaded of [true, false]) {
    if (!loaded) {
      await request({ cmd: 'open', paths: [book] });
      await live();
    }
    await until('the menu item', async () => (await presentation()).enabled);
    await presentation({ choose: 'Presentation' });
    if (loaded) await until('the page', async () => (await presentation()).connected);
    await request({ cmd: 'close', book: 'Shown' });
    await until('the closed book', async () => { const now = await request({ cmd: 'state' }); return !now.documents.length && !now.sessions; });
  }
  await request({ cmd: 'open', paths: [book] });
  await live();
  await until('the menu item', async () => (await presentation()).enabled);
  await presentation({ choose: 'Present from Beginning' });
  await shows('.cover', 0, count - 1);
  await request({ cmd: 'quit' });
  assert.deepEqual(await Promise.race([exited, sleep(20_000, undefined, { ref: false })]), { code: 0, signal: null });
  said('closing the book and quitting end it');
} catch (error) {
  console.log('FAIL ' + String(error.stack).slice(0, 2000) + '\n' + log.slice(-3000));
  process.exitCode = 1;
} finally {
  if (child.exitCode === null && child.signalCode === null) { child.kill('SIGKILL'); await exited; }
  if (process.env.KEEP) console.log(work); else await rm(work, { recursive: true, force: true });
}
