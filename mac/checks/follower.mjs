// Headless check of a book the app edits itself, which the document service only follows (mac/README.md, "Following a
// book the app edits"): edits of several kinds are handed over (`followBook`) without being saved, and every answer
// must be the one a full load of the same files gives, in a second service that has the book open for editing. Nothing
// in the followed book's folder may change, down to its modification times. Templates run in Playwright's Chromium.
// Usage: npm run build && node mac/checks/follower.mjs
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash, randomUUID } from 'node:crypto';
import { cp, mkdtemp, readdir, readFile, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { chromium } from 'playwright-core';
import sharp from 'sharp';
import { connect } from './service-client.mjs';

const root = fileURLToPath(new URL('../../', import.meta.url));
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-follower-')));
const book = join(work, 'Followed.imageflow');
const linked = join(work, 'linked.md');
const services = new Set();
let compared = 0, expected = 0;

const text = (value) => JSON.stringify(value, null, 2) + '\n';

// The starter with its middle spreads repeated, small pictures, and a text that is linked.
async function makeBook() {
  await cp(join(root, 'tests/compat/books/starter'), book, { recursive: true });
  const project = JSON.parse(await readFile(join(book, 'project.json'), 'utf8'));
  const photos = JSON.parse(await readFile(join(book, 'photos.json'), 'utf8'));
  let hue = 0;
  const picture = (path, width) => sharp({ create: { width, height: 400, channels: 3, background: { r: 40 + 9 * hue++, g: 90, b: 120 } } }).jpeg().toFile(path);
  for (const { path } of Object.values(photos)) {
    await rm(join(book, path));
    await picture(join(book, path), 600);
  }
  for (let index = 0; index < 12; index++) {
    photos['more' + index] = { path: 'photos/more' + index + '.jpg', title: 'Picture ' + index, caption: 'What picture ' + index + ' shows' };
    await picture(join(book, 'photos/more' + index + '.jpg'), 300 + 20 * index);
  }
  const [first, ...middle] = project.spreads, last = middle.pop();
  project.spreads = [first, ...middle, ...middle.map((spread) => ({ ...structuredClone(spread), id: spread.id + '-again' })), last];
  await writeFile(linked, 'As first read\n');
  project.texts.linked = { path: linked, linked: true };
  await writeFile(join(book, 'project.json'), text(project));
  await writeFile(join(book, 'photos.json'), text(photos));
  return { project, photos };
}

async function start(name, { follow, edit }) {
  const env = { ...process.env, HOME: join(work, 'home-' + name),
    PLAYWRIGHT_BROWSERS_PATH: process.env.PLAYWRIGHT_BROWSERS_PATH ?? join(homedir(), 'Library/Caches/ms-playwright') };
  delete env.IMAGEFLOW_BOOK; delete env.IMAGEFLOW_EDIT; delete env.IMAGEFLOW_EDIT_LAUNCH;
  if (edit) Object.assign(env, { IMAGEFLOW_EDIT: edit, IMAGEFLOW_EDIT_LAUNCH: '1' });
  const worker = spawn(process.execPath, [join(root, 'mac/service/worker.mjs'), join(work, 'edits-' + name)], { cwd: root, env, stdio: 'pipe' });
  services.add(worker);
  let stderr = '';
  worker.stderr.setEncoding('utf8').on('data', (chunk) => { stderr += chunk; });
  const exited = new Promise((resolve) => worker.on('exit', (code) => { services.delete(worker); resolve(code); }));
  const events = [];
  const client = connect(worker, { diagnostics: () => stderr, onEvent: (event, data) => events.push({ event, data }) });
  const opened = await client.open(120000, follow ? { follow } : {});
  assert.equal(opened.error, undefined, name + ' did not open: ' + opened.error);
  const editor = await fetch(opened.url);
  const cookie = editor.headers.getSetCookie().map((line) => line.split(';')[0]).join('; ');
  return {
    opened, events, request: client.request,
    async ask(operation, params) {
      const reply = await client.request(operation, params);
      assert.equal(reply.error, undefined, operation + ': ' + reply.error);
      return reply;
    },
    /** What a render of the book at a preview's revision is given. */
    async rendered(preview) {
      const url = new URL(preview);
      const reply = await fetch(url.origin + url.pathname + '/data', { headers: { cookie } });
      assert.equal(reply.status, 200);
      return await reply.json();
    },
    async stop() { worker.stdin.end(); assert.equal(await exited, 0, stderr); },
  };
}

/** Every file and folder of a book: its bytes, and when it was last changed. */
async function everything(folder) {
  const lines = ['. ' + (await stat(folder)).mtimeMs];
  for (const entry of await readdir(folder, { recursive: true, withFileTypes: true })) {
    const path = join(entry.parentPath, entry.name);
    lines.push(relative(folder, path) + ' ' + (await stat(path)).mtimeMs + ' ' + (entry.isFile() ? createHash('sha256').update(await readFile(path)).digest('hex') : ''));
  }
  return lines.sort();
}

// What two services, or two folders with the same files, may say differently: IDs made on the way, the folders of the
// book and of the service, ports, and keys made of a file's place and times.
const plain = (value) => JSON.parse(JSON.stringify(value)
  .replaceAll(/[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}/g, 'ID').replaceAll(/\b[0-9a-f]{40,}\b/g, 'KEY').replaceAll(/sentinel=[^"&]*/g, 'sentinel')
  .replaceAll(/127\.0\.0\.1:\d+/g, 'HOST').replaceAll(/[^"]*\/imageflow-document-service-[^/"]*\/workspaces\/[^/"]*/g, 'WORKSPACE')
  .replaceAll(/[^"]*\/Followed\.imageflow/g, 'BOOK'));

/** Where two values differ, with both: the values themselves are too large to print. */
function differences(ours, theirs, path = '') {
  const nested = (value) => value !== null && typeof value === 'object';
  if (!nested(ours) || !nested(theirs)) return Object.is(ours, theirs) ? [] : [path + ': ' + JSON.stringify(ours)?.slice(0, 200) + ' / ' + JSON.stringify(theirs)?.slice(0, 200)];
  // Not their order: two loads of one book read its photos and texts at the same time, and list them as they finish.
  const [keys, others] = [Object.keys(ours).sort(), Object.keys(theirs).sort()];
  if (keys.join() !== others.join()) return [path + ' has ' + keys.join().slice(0, 400) + ' / ' + others.join().slice(0, 400)];
  return keys.flatMap((key) => differences(ours[key], theirs[key], path + '/' + key));
}

/** All the app can ask about the book as it is. */
async function states(service) {
  const sidebar = await service.ask('getSidebar', { sheet: 0 });
  const { sheet: _sheet, affectedSpreadIDs: _affected, message, ...answer } = sidebar;
  assert.equal(message, undefined);
  const sheets = [];
  for (let sheet = 0; sheet < sidebar.sidebar.ids.length; sheet++) {
    // `followed` is the app's own revision, which a book that is loaded in full has none of.
    const shown = async (command) => { const { followed: _followed, ...rest } = await service.ask(command, { sheet }); return rest; };
    sheets.push([await shown('getLayouts'), await shown('getInspector')]);
  }
  const { info: { editsInPlace: _inPlace, ...info } } = await service.ask('getBookInfo');
  const all = plain({ answer, sheets, info, assets: (await service.ask('getAssets')).assets, render: await service.rendered(sidebar.previews[0]) });
  // A digest the writer's service makes in the background is not an answer about the book.
  for (const source of Object.values(all.render.sources)) delete source.digest;
  return all;
}

// A calendar: pages that do not face each other, in one of two formats. One small picture stands for all of its photos.
async function makeCalendar() {
  const folder = join(work, 'calendar/Followed.imageflow');
  await cp(join(root, 'tests/compat/books/calendar'), folder, { recursive: true, filter: (path) => !path.endsWith('.jpg') || path.includes('/template/') });
  const project = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8'));
  const photos = JSON.parse(await readFile(join(folder, 'photos.json'), 'utf8'));
  for (const { path } of Object.values(photos)) {
    await sharp({ create: { width: 600, height: 400, channels: 3, background: '#357' } }).jpeg().toFile(join(folder, path));
  }
  return { folder, project, photos };
}

/** Opens a book to follow, to hand its edits over and to compare it. The caller changes `project` and `photos`. */
let copies = 0;
async function follow(name, book, project, photos) {
  const before = await everything(book);
  const follower = await start(name, { follow: { folder: book } });
  assert.equal(follower.opened.info.editsInPlace, undefined);

  let sent, order = 0;
  const hand = async (more = {}) => {
    sent = randomUUID();
    const reply = await follower.ask('followBook', { revision: sent, order: ++order, project: text(project), photos: text(photos), ...more });
    assert.equal(reply.revision, sent);
    assert.ok(reply.previews.every((url) => url.includes('/render/' + sent + '?')));
    return reply;
  };
  /** The followed book answers as a service does that has just loaded these files, open for editing. */
  const sameAsLoaded = async (what) => {
    expected++;
    // By the same name, which layout previews are keyed by.
    const copy = join(work, 'loaded' + ++copies, 'Followed.imageflow');
    await cp(book, copy, { recursive: true, preserveTimestamps: true });
    await writeFile(join(copy, 'project.json'), text(project));
    await writeFile(join(copy, 'photos.json'), text(photos));
    const loaded = await start('loaded' + copies, { edit: copy });
    assert.deepEqual(differences(await states(follower), await states(loaded)).slice(0, 20), [], what + ': the followed book differs from a full load');
    await loaded.stop();
    await rm(copy, { recursive: true });
    assert.deepEqual(await everything(book), before, what + ': the book’s folder changed');
    compared++;
  };
  await sameAsLoaded('as opened');
  return { follower, before, hand, sameAsLoaded, sent: () => sent };
}

let browser;
try {
  const { project, photos } = await makeBook();
  const { follower, before, hand, sameAsLoaded, sent } = await follow('follower', book, project, photos);

  const sheet = (id) => project.spreads.find((spread) => spread.id === id);
  const countries = ['Norway', 'Sweden', 'Denmark', 'Iceland'].map((name, index) => ({ id: 'country-' + index, name, longitude: 10 + index, latitude: 60 }));
  const edits = {
    'a parameter': () => { sheet('coast').params.heading = 'Another heading'; project.title = 'Another title'; },
    'a layout switch': () => { sheet('settlements').pages.left = { definition: 'photo', params: {}, boxes: {}, elements: {} }; },
    'a moved spread': () => { const [moved] = project.spreads.splice(2, 1); project.spreads.splice(9, 0, moved); },
    'an assigned photo': () => { sheet('settlements').pages.left.boxes.hero = { photo: 'more3' }; },
    'a caption': () => { photos.more3.caption = 'Another caption'; },
    // Items of a list, a kind of setting with items of their own IDs: added, then one moved, changed and removed.
    'list items': () => { sheet('details').pages.right = { definition: 'mapPage', params: {}, boxes: {}, elements: { map: { params: { countries: countries.slice(0, 3) } } } }; },
    'changed list items': () => { sheet('details').pages.right.elements.map.params.countries = [{ ...countries[2], name: 'Finland' }, countries[0], countries[3]]; },
    'a removed spread': () => { project.spreads.splice(project.spreads.indexOf(sheet('still')), 1); },
  };
  for (const [what, edit] of Object.entries(edits)) {
    edit();
    assert.equal((await hand()).reloaded, false, what + ' reads nothing again');
    await sameAsLoaded(what);
  }

  // A photo removed and brought back by Undo: what had been read of it went with it.
  const removed = photos.more3, { boxes } = sheet('settlements').pages.left;
  const order = Object.entries(photos);
  delete photos.more3;
  sheet('settlements').pages.left.boxes = {};
  assert.equal((await hand()).reloaded, false);
  await sameAsLoaded('a removed photo');
  for (const id of Object.keys(photos)) delete photos[id];
  Object.assign(photos, Object.fromEntries(order), { more3: removed });
  sheet('settlements').pages.left.boxes = boxes;
  assert.equal((await hand()).reloaded, true);
  await sameAsLoaded('a removal undone');

  // A sheet opens by its spread in the page, though an edit moves it after it was asked for: while the page still opens
  // another, and while that sheet waits its turn.
  browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 1200, height: 800 } });
  await page.goto(follower.opened.url + '?sheet=2');
  const place = (id) => project.spreads.findIndex((spread) => spread.id === id) + shift;
  const shift = follower.opened.sidebar.ids[0] === '.cover' ? 1 : 0;
  const spreadShown = () => page.evaluate(() => new URL(document.querySelector('iframe.canvas-live-frame[data-current]').src).searchParams.get('spread'));
  for (const later of [0, 0, 60, 120, 240]) {
    const one = follower.ask('openSheet', { sheet: place('coast'), spread: 'coast' });
    const two = follower.ask('openSheet', { sheet: place('headlands'), spread: 'headlands' });
    await new Promise((resolve) => setTimeout(resolve, later));
    const [a, b] = [place('coast') - shift, place('headlands') - shift];
    [project.spreads[a], project.spreads[b]] = [project.spreads[b], project.spreads[a]];
    await hand();
    assert.equal((await one).spread, 'coast');
    assert.deepEqual(await two, { sheet: place('headlands'), spread: 'headlands', revision: sent() });
    assert.equal(await spreadShown(), 'headlands');
  }
  await hand();
  assert.equal((await follower.ask('finishSheet', { sheet: 0 })).sheet, place('headlands'));
  await sameAsLoaded('after opening sheets');
  await page.close();

  // Whatever would change the book is refused, asked by the app or by the page.
  const { ids } = (await follower.ask('getSidebar', { sheet: 0, assets: false })).sidebar;
  const spread = { sheet: 1, spread: ids[1] };
  for (const [operation, params] of Object.entries({
    moveSpread: { ...spread, target: 2 }, swapSpreadPages: spread, undo: spread, redo: spread, addSpread: spread, duplicateSpread: spread,
    deleteSpread: spread, moveSpreadToStart: spread, moveSpreadToEnd: spread, changeFormat: { ...spread, format: 'default' }, reloadBook: {},
    switchLayout: { sheet: 1, definition: 'photo' }, setParameter: { sheet: 1, key: 'heading', value: 'x' },
    setSelectedParameter: { sheet: 1, spread: ids[1], box: 'hero', attached: [], path: 'caption', value: true },
    replacePhoto: { sheet: 1, spread: ids[1], box: 'hero', attached: [], photo: 'more1' }, importFiles: { sheet: 0, paths: [linked] },
    importPhotos: { sheet: 0, locators: [{ provider: 'lightroom', catalog: randomUUID(), uuid: randomUUID() }] }, retrySources: { sheet: 0 },
    locateSource: { sheet: 0, key: 'markdown:linked', path: linked }, locateSourcesInFolder: { sheet: 0, folder: work },
    removeSources: { sheet: 0, keys: ['photo:more1'] }, renameSource: { sheet: 0, key: 'markdown:arrival', name: 'x' }, createText: { sheet: 0, name: 'x' },
  })) {
    assert.match((await follower.request(operation, params)).error ?? '', /only follows this book/, operation);
  }
  const bridge = async (method, ...args) => {
    const secret = /"secret":"([^"]+)"/.exec(await (await fetch(follower.opened.url)).text())[1];
    const reply = await fetch(follower.opened.url + '__imageflow/bridge/' + method, { method: 'POST',
      headers: { 'content-type': 'application/json', 'x-imageflow-secret': secret, origin: new URL(follower.opened.url).origin }, body: JSON.stringify({ args }) });
    return await reply.text();
  };
  assert.match(await bridge('currentProject'), new RegExp(sent()));
  assert.match(await bridge('saveProject', sent(), { project, photoIndex: photos }, 'From the page'), /only follows this book/);
  assert.match(await bridge('history', sent(), 'undo'), /only follows this book/);
  assert.deepEqual(await everything(book), before, 'a refused operation changed the book’s folder');

  // The writer saves the first of two edits, and the original of a linked text changes: the service loads the book again
  // by itself, and it must stay the second one. The approval of that text comes with the first.
  const approvals = JSON.stringify({ 'markdown:linked': { path: linked } });
  project.title = 'The first';
  assert.equal((await hand({ approvals })).reloaded, true);
  const first = text(project);
  project.title = 'The second';
  sheet('coast').params.heading = 'The second heading';
  assert.equal((await hand({ approvals })).reloaded, false);
  await writeFile(join(book, 'project.json'), first);
  const written = await everything(book);
  follower.events.length = 0;
  await writeFile(linked, 'As changed since\n');
  const changed = () => follower.events.find(({ event, data }) => event === 'bookChanged' && !data.building)?.data;
  for (const deadline = Date.now() + 30000; !changed();) {
    assert.ok(Date.now() < deadline, 'the service did not notice the linked original');
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  const event = changed();
  assert.equal(event.error, undefined);
  assert.equal(event.followed, sent());
  assert.equal(event.templateHash, (await follower.ask('getDefaultDeclarations', {})).templateHash);
  assert.notEqual(event.revision, sent(), 'another drawing has an ID of its own');
  assert.equal(event.info.title, 'The second');
  const { project: shown, texts } = await follower.rendered(event.previews[0]);
  assert.equal(texts.linked, 'As changed since\n');
  assert.deepEqual(shown.spreads.map(({ id }) => id), project.spreads.map(({ id }) => id));
  assert.equal(shown.spreads.find(({ id }) => id === 'coast').params.heading, 'The second heading');

  // The Book check reads the folder: it is of the last save.
  await follower.ask('checkBook', {});
  const report = () => follower.events.find(({ event }) => event === 'checkFinished')?.data;
  for (const deadline = Date.now() + 60000; !report();) {
    assert.ok(Date.now() < deadline, 'the Book check did not finish');
    await new Promise((resolve) => setTimeout(resolve, 50));
  }
  assert.match(report().revision ?? '', /./, JSON.stringify(report().issues));
  assert.equal(report().issues.some(({ code }) => code === 'authoring-check-failed'), false);

  // A template change is one the manifests do not show.
  const { templateHash: templateBefore } = await follower.ask('getDefaultDeclarations', {});
  const styles = join(book, 'template/styles.css');
  await writeFile(styles, await readFile(styles, 'utf8') + '\n/* changed */\n');
  const again = await follower.ask('followBook', { revision: sent(), project: text(project), photos: text(photos), reload: true });
  assert.equal(again.reloaded, true);
  assert.notEqual(again.revision, sent());
  assert.notEqual(again.templateHash, templateBefore);
  assert.equal((await follower.ask('getDefaultDeclarations', {})).templateHash, again.templateHash);

  // The PDF is of the book as it was last followed, saved or not.
  project.spreads.splice(project.spreads.indexOf(sheet('headlands')), 1);
  await hand();
  const exported = await follower.ask('exportBook', {});
  // These pictures are small, so every photo is found too coarse for print: each placed one says which spreads were printed.
  const printed = exported.errors.filter(({ code }) => code === 'photo-resolution-low').map((issue) => issue.spread);
  assert.ok(printed.includes('headlands-again') && !printed.includes('headlands'), 'the PDF is of another state');
  assert.ok((await stat(exported.path)).size > 10000);
  await follower.ask('discardExport', { token: exported.token });

  // A book whose pages do not face each other, and a change of its format.
  const calendar = await makeCalendar();
  const months = await follow('calendar', calendar.folder, calendar.project, calendar.photos);
  for (const [what, edit] of Object.entries({
    'a removed page': () => { calendar.project.spreads.splice(4, 1); },
    'another format': () => { calendar.project.format = 'a2'; },
  })) {
    edit();
    assert.equal((await months.hand()).reloaded, false, what + ' reads nothing again');
    await months.sameAsLoaded('the calendar, ' + what);
  }
  // Its declarations are also to be had in the format it did not choose.
  const { declarations, ...defaults } = await months.follower.ask('getDefaultDeclarations', {});
  assert.deepEqual({ ...defaults, templateHash: '' }, { readFor: 'defaultFormat', defaultFormatId: 'a3', templateHash: '' });
  assert.deepEqual([JSON.parse(declarations).formatId, Object.keys(JSON.parse(declarations).spreads)], ['a3', ['cover', 'month']]);
  await months.follower.stop();

  await follower.stop();
  const left = await everything(book);
  const besides = (lines) => lines.filter((line) => !/^(?:\.|template|template\/styles\.css) /.test(line));
  assert.deepEqual(besides(left), besides(written), 'the service wrote into the book');
  console.log('Follower: ' + compared + ' of ' + expected + ' states equal those of a full load, and the book’s folder is as it was.');
} finally {
  await browser?.close();
  for (const worker of services) worker.kill('SIGKILL');
  await rm(work, { recursive: true, force: true });
}
