// Apple Photos pictures in the native app, against a fake Photos library (mac/Sources/Photos/FakePhotosLibrary.swift) that
// stands in for PhotoKit, so no system prompt appears and no real library is read. The app opens a disposable copy of
// the starter book in which two pictures are Photos pictures (photos.json locators with provider "photos"), and the
// document service asks the app for them over the typed protocol:
//  1. Authorized: the pictures arrive in the asset strip (thumbnails loaded, no pending marker left), one is drawn on
//     the book's "coast" page in the colour the fake library gives it, the app tracks the pictures the book holds, and
//     the service that starts again after it ends by itself learns the library's status and still draws them: it
//     hears of a status that changes afterwards (denied) and says so in the strip.
//  2. Denied: the strip shows the pictures as "no access" with the problem text Electron shows and offers Allow Access
//     to Photos…, the page draws no such colour, nothing hangs, and the app has not asked (it asks the system only
//     while the answer is not yet given); the access given in System Settings (the fake's status) brings the pictures.
//  3. Not determined: the app asks once when the book opens, the answer (the fake's "authorized") reaches the service,
//     and the pictures appear.
// Usage: npm run build && bash mac/build.sh && node mac/checks/photos.mjs (opens windows; the Mac must be unlocked)
// Neither the app nor the service touches the account's own ImageFlow folder or Photos library: the app's work folder
// and the service's user data are temporary, and the fake library is the only one the app reads (IMAGEFLOW_TEST_CONTROL).
// Not in the PR checks.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { mkdir, mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import sharp from 'sharp';
import { copySample } from '../../desktop/sample-book.mjs';

const root = await mkdtemp(join(tmpdir(), 'imageflow-photos-'));
const NO_ACCESS = 'ImageFlow may not read the Photos library. Allow it in System Settings → Privacy & Security → Photos.';
// Distinct, saturated colours that no picture of the starter book is mostly made of.
const pictures = [
  { id: 'lib1', cloud: 'CLOUD-ID-0001/L0/001', local: 'LOCAL-ID-0001/L0/001', color: '#d01c8b', width: 2000, height: 1500 },
  { id: 'lib2', cloud: 'CLOUD-ID-0002/L0/001', local: 'LOCAL-ID-0002/L0/001', color: '#1cb8d0', width: 1500, height: 2000 },
];
// The picture on the "coast" page: the starter's aurora photo is replaced by the first Photos picture.
const placed = pictures[0];

/** A copy of the starter book whose "aurora" photo, and one more, are Photos pictures. */
async function makeBook(folder) {
  await copySample(resolve('sample/starter'), folder);
  const index = JSON.parse(await readFile(join(folder, 'photos.json'), 'utf8'));
  for (const picture of pictures) {
    index[picture.id] = { title: picture.id, photos: { cloud: picture.cloud, local: picture.local, name: picture.id + '.HEIC' } };
  }
  await writeFile(join(folder, 'photos.json'), JSON.stringify(index, null, 2));
  const project = (await readFile(join(folder, 'project.json'), 'utf8')).replaceAll('"photo": "aurora"', `"photo": "${placed.id}"`);
  assert.ok(project.includes(`"photo": "${placed.id}"`), 'the starter has no aurora photo to replace');
  await writeFile(join(folder, 'project.json'), project);
}

const fixture = (status, onRequest) => ({
  status, ...(onRequest ? { onRequest } : {}),
  assets: pictures.map(({ local, cloud, color, width, height }) => ({ local, cloud, color, width, height, created: 1.7e12, filename: local + '.HEIC' })),
});

async function launch(name, library) {
  const dir = join(root, name);
  const userData = join(dir, 'user-data');
  await mkdir(userData, { recursive: true });
  const book = join(dir, 'Book.imageflow');
  await makeBook(book);
  const fakePath = join(dir, 'fake-photos.json');
  await writeFile(fakePath, JSON.stringify(library));
  const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'),
    ['--work', dir, '--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--use-mock-keychain', '--disable-background-networking'],
    { env: {
        ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_FAKE_PHOTOS: fakePath, IMAGEFLOW_SERVICE_USER_DATA: userData,
        IMAGEFLOW_BOOK: book, IMAGEFLOW_PREVIEW_CACHE: join(dir, 'cache'),
      }, stdio: ['pipe', 'ignore', 'pipe'], detached: true });
  const output = createInterface({ input: child.stderr });
  const exited = new Promise(done => child.once('exit', done));
  let pending;
  let log = '';
  output.on('line', line => {
    if (line.startsWith('TEST ')) return pending?.(JSON.parse(line.slice(5)));
    log += line + '\n';
    console.error(line);
  });
  const request = (command, timeout = 60000) => new Promise((done, fail) => {
    const timer = setTimeout(() => fail(new Error('No reply to ' + command.cmd + '\n' + log.slice(-2000))), timeout);
    pending = result => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) fail(new Error(result.error)); else done(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
  const app = {
    dir, request,
    assets: (op = 'state', args) => request({ cmd: 'assets', op, ...args }),
    photos: (op = 'state', args) => request({ cmd: 'photos', op, ...args }),
    service: (op = 'state') => request({ cmd: 'service', op }),
    running: () => child.exitCode === null && child.signalCode === null,
    async until(what, read, ok, timeout = 90000) {
      const deadline = Date.now() + timeout;
      let value;
      do {
        value = await read();
        if (ok(value)) return value;
        assert.ok(app.running(), 'the app ended while waiting for ' + what + '\n' + log.slice(-3000));
        await sleep(150);
      } while (Date.now() < deadline);
      throw new Error('Timed out waiting for ' + what + ': ' + JSON.stringify(value?.tileThumbnails ? Object.fromEntries(pictures.map(({ id }) => [id, [value.sourceStates[id], value.sourceProblems[id], value.thumbnails[id], value.tileThumbnails[id], value.sourcePending[id]]])) : value).slice(0, 1500) + '\n' + log.slice(-3000));
    },
    async settled() {
      return app.until('the book to open', () => request({ cmd: 'sidebar', op: 'state' }), state => state.ready && state.rendered);
    },
    /** The share of the "coast" page's preview (the window's own picture of the sheet) that is near `color`. */
    async share(color, ids) {
      const path = join(dir, 'spread-' + createHash('sha256').update(ids[ids.indexOf('coast')]).digest('hex') + '.png');
      if (!await stat(path).then(() => true, () => false)) return 0;
      let data, info;
      try { ({ data, info } = await sharp(await readFile(path)).removeAlpha().raw().toBuffer({ resolveWithObject: true })); }
      catch { return 0; } // Replaced while it was read.
      const want = [1, 3, 5].map(at => parseInt(color.slice(at, at + 2), 16));
      let near = 0;
      for (let i = 0; i < data.length; i += 3 * 5) {
        if (Math.abs(data[i] - want[0]) + Math.abs(data[i + 1] - want[1]) + Math.abs(data[i + 2] - want[2]) < 90) near++;
      }
      return near / (data.length / (3 * 5));
    },
    async finish() {
      if (app.running()) { try { process.kill(-child.pid, 'SIGTERM'); } catch { /* gone */ } }
      await Promise.race([exited, sleep(5000, undefined, { ref: false })]);
      if (app.running()) { try { process.kill(-child.pid, 'SIGKILL'); } catch { /* gone */ } }
    },
    async quit() {
      await request({ cmd: 'close' }, 15000).catch(() => {});
      assert.equal(await Promise.race([exited, sleep(20000, -1, { ref: false })]), 0, 'close the book\n' + log.slice(-2000));
    },
  };
  return app;
}

/** True once every picture has a thumbnail, none is pending, and the strip's tile for it (when the strip scrolled it into view) shows it. */
const shown = state => pictures.every(({ id }) =>
  state.sourceStates[id] === 'available' && state.thumbnails[id] && !state.sourcePending[id]
  && (state.tileThumbnails[id] === undefined || state.tileThumbnails[id] === 'loaded'));

// `node mac/checks/photos.mjs denied` runs one of the scenarios: authorized, editing, denied, asks, refused.
const only = name => !process.argv[2] || process.argv[2] === name;

try {
  // 1. Authorized.
  if (only('authorized')) {
    const app = await launch('authorized', fixture('authorized'));
    try {
      const book = await app.settled();
      const state = await app.until('the Photos pictures in the strip', () => app.assets(), shown);
      for (const { id } of pictures) assert.equal(state.providers[id], 'photos');
      for (const { id } of pictures) {
        const size = (await stat(state.thumbnails[id])).size;
        assert.ok(size > 500, 'the thumbnail of ' + id + ' is a picture: ' + size + ' bytes');
        const { dominant } = await sharp(state.thumbnails[id]).stats();
        const want = pictures.find(p => p.id === id).color;
        assert.ok(Math.abs(dominant.r - parseInt(want.slice(1, 3), 16)) + Math.abs(dominant.g - parseInt(want.slice(3, 5), 16))
          + Math.abs(dominant.b - parseInt(want.slice(5, 7), 16)) < 120, id + ' thumbnail is not ' + want + ': ' + JSON.stringify(dominant));
      }
      // On the page: the window's own picture of the coast sheet holds the picture's colour.
      const onPage = await app.until('the picture on the coast page', () => app.share(placed.color, book.ids), share => share > 0.04);
      console.error(`Authorized: the strip shows ${pictures.length} Photos pictures, ${(onPage * 100).toFixed(1)} % of the coast page is ${placed.color}`);

      const bridge = await app.photos();
      assert.equal(bridge.fake, true);
      assert.equal(bridge.status, 'authorized');
      assert.ok(bridge.answered.photosImage >= pictures.length && bridge.imageRequests.length >= pictures.length, 'the service asked for the pictures: ' + JSON.stringify(bridge));
      assert.equal(bridge.requestAccessCalls, 0, 'authorized access is not asked for');
      assert.ok(bridge.generation > 0 && bridge.trackedSets.at(-1)?.length === pictures.length, 'the book\'s pictures are tracked: ' + JSON.stringify(bridge));
      assert.deepEqual(bridge.trackedSets.at(-1).sort(), pictures.map(p => p.local).sort());

      // A change in the library the book holds reaches the service, which asks again.
      const before = bridge.changesSent.length;
      await app.photos('change', { ids: [pictures[1].local] });
      await app.until('the change to be reported', () => app.photos(), now => now.changesSent.length > before);

      // The service ends by itself: the next one learns the status at hello, asks for the pictures and is tracked.
      const old = (await app.service()).pid;
      await app.service('kill');
      const restarted = await app.until('the new service', () => app.service(), s => s.phase === 'running' && s.pid !== old && s.pid > 0 && s.acceptsEdits && s.ready);
      assert.equal(restarted.restarts, 1);
      const again = await app.until('the pictures after the restart', () => app.assets(), shown);
      assert.ok(pictures.every(({ id }) => again.thumbnails[id]), 'the pictures are back');
      await app.until('the pictures tracked again', () => app.photos(), now => now.trackedSets.at(-1)?.length === pictures.length);

      // The system's answer changes while the app runs (the user revokes access in System Settings): the strip says so.
      await app.photos('status', { status: 'denied' });
      const revoked = await app.until('the strip to say there is no access', () => app.assets(), s => pictures.every(({ id }) => s.sourceStates[id] === 'denied'));
      for (const { id } of pictures) assert.equal(revoked.sourceProblems[id], NO_ACCESS);
      console.error('Authorized: the service that started again drew the pictures and heard of the revoked access.');
      await app.quit();
    } finally { await app.finish(); }
  }

  // 1b. Editing: the page says the user is editing (an open inline editor), the app tells the service, and tells it
  // again when the editing ends. The service's holding back of reloads meanwhile is tested in
  // tests/mac-service-provided-photos.test.ts.
  if (only('editing')) {
    const app = await launch('editing', fixture('authorized'));
    try {
      const book = await app.settled();
      await app.until('the Photos pictures in the strip', () => app.assets(), shown);
      const COAST = book.ids.indexOf('coast');
      await app.request({ cmd: 'sidebar', op: 'select', sheet: COAST });
      await app.settled();
      const inspector = (op, args) => app.request({ cmd: 'inspector', op, ...args });
      const form = await app.until('the coast inspector', () => inspector('state'),
        value => value.sheet === COAST && value.contents?.some(item => item.kind === 'text' && item.label === 'Heading') && !value.busy);
      assert.equal((await app.photos()).editingReported, false, 'nothing is being edited yet');
      await inspector('selectContent', { id: form.contents.find(item => item.kind === 'text' && item.label === 'Heading').id });
      const pageSays = async () => JSON.parse((await app.request({ cmd: 'eval', script: 'JSON.stringify(window.__imageflowEditing || false)' })).result);
      await app.until('the page to say the user is editing', pageSays, value => value !== false, 30000);
      await app.until('the service to be told', () => app.photos(), now => now.editingReported === true, 30000);
      // The editor's bar discards it (asked again until the page has closed it, as the first ask may come before the editor is up).
      await app.until('the page to say the editing is over', async () => {
        await app.request({ cmd: 'eval', script: 'JSON.stringify(window.__imageflowEditBar && window.__imageflowEditBar.action("discard"))' });
        await sleep(400);
        return pageSays();
      }, value => value === false, 30000);
      await app.until('the service to be told it is over', () => app.photos(), now => now.editingReported === false, 30000);
      console.error('Editing: the page reported the open inline editor, and the app told the service when it began and ended.');
      await app.quit();
    } finally { await app.finish(); }
  }

  // 2. Denied.
  if (only('denied')) {
    const app = await launch('denied', fixture('denied'));
    try {
      const book = await app.settled();
      const state = await app.until('the strip to say there is no access', () => app.assets(), s => pictures.every(({ id }) => s.sourceStates[id] === 'denied'));
      for (const { id } of pictures) {
        assert.equal(state.sourceProblems[id], NO_ACCESS, 'the problem text is Electron\'s');
        assert.equal(state.thumbnails[id], null, 'no picture to show without access');
        assert.notEqual(state.tileThumbnails[id], 'loaded');
        assert.notEqual(state.sourcePending[id], true, 'nothing to wait for without access');
      }
      await app.assets('select', { ids: [pictures[0].id] });
      const menu = await app.assets('menu');
      assert.ok(menu.menu.includes('Allow Access to Photos…'), 'the menu offers Allow Access to Photos…: ' + menu.menu.join(' | '));
      await sleep(3000);
      assert.ok(await app.share(placed.color, book.ids) < 0.01, 'the page draws a picture that cannot be read');
      const bridge = await app.photos();
      assert.equal(bridge.requestAccessCalls, 0, 'the app did not ask for access that was refused');
      assert.equal(bridge.status, 'denied');
      assert.equal((await app.service()).phase, 'running', 'the service carries on');

      // Allowed in System Settings: the status moves, the service reads again, the pictures come.
      await app.photos('status', { status: 'authorized' });
      const granted = await app.until('the pictures after access was given', () => app.assets(), shown);
      assert.ok(pictures.every(({ id }) => granted.thumbnails[id]));
      await app.until('the picture on the coast page', () => app.share(placed.color, book.ids), share => share > 0.04);
      console.error('Denied: the strip shows no access and offers Allow Access to Photos…, and the pictures come once access is given.');
      await app.quit();
    } finally { await app.finish(); }
  }

  // 3. Not determined: the app asks when a book with Photos pictures opens, once.
  if (only('asks')) {
    const app = await launch('asks', fixture('notDetermined', 'authorized'));
    try {
      const book = await app.settled();
      const state = await app.until('the pictures after the app asked', () => app.assets(), shown);
      assert.ok(pictures.every(({ id }) => state.thumbnails[id]));
      const bridge = await app.photos();
      assert.equal(bridge.requestAccessCalls, 1, 'the app asks once: ' + JSON.stringify(bridge));
      assert.equal(bridge.status, 'authorized');
      await app.until('the picture on the coast page', () => app.share(placed.color, book.ids), share => share > 0.04);
      // A reload does not ask again.
      await app.request({ cmd: 'source', op: 'retry' });
      await app.settled();
      assert.equal((await app.photos()).requestAccessCalls, 1, 'the app does not ask twice');
      console.error('Not determined: the app asked once, and the pictures appeared.');
      await app.quit();
    } finally { await app.finish(); }
  }

  // 3b. Not determined and the answer is no: the strip says so, nothing hangs.
  if (only('refused')) {
    const app = await launch('refused', fixture('notDetermined', 'denied'));
    try {
      await app.settled();
      const state = await app.until('the strip to say there is no access', () => app.assets(), s => pictures.every(({ id }) => s.sourceStates[id] === 'denied'));
      for (const { id } of pictures) assert.equal(state.sourceProblems[id], NO_ACCESS);
      assert.equal((await app.photos()).requestAccessCalls, 1);
      console.error('Not determined, refused: the strip says there is no access.');
      await app.quit();
    } finally { await app.finish(); }
  }

  console.log('Photos passed: pictures from a fake library in the strip and on a page, a change reported, the service that starts again, revoked and given access, and the one question the app asks when a book opens.');
} finally {
  await rm(root, { recursive: true, force: true });
}
