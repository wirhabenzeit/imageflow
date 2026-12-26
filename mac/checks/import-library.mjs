// Import from Lightroom Classic and from Apple Photos in the app: what is chosen in the library comes onto the book's list by one edit of
// the app, saved as the Electron app saves it, and the previews, the facts and the strip follow. Nothing is drawn again for it. Photos the book has are not added again. Undo and
// Redo take them away and bring them back. The service fetches nothing.
// Lightroom and Photos are stand-ins (tests/lightroom-fake.ts, mac/Sources/Photos/FakePhotosLibrary.swift): no real one and none of the account's own
// ImageFlow folders is touched. The system's Photos picker is not opened: the check hands over what it would.
// Usage: npm run build && bash mac/build.sh [--webkit] && node mac/checks/import-library.mjs [--webkit]
// It opens a window; a locked screen is enough.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { access, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import { copySample } from '../../desktop/sample-book.mjs';

const webkit = process.argv.includes('--webkit');
const bundle = resolve(webkit ? '.build/mac-webkit' : '.build/mac', 'ImageFlow.app');
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-import-library-')));
const folder = join(work, 'Import.imageflow'), user = join(work, 'user'), bridge = join(user, 'lightroom-bridge.json');

async function until(what, read, seconds = 30) {
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what);
    await sleep(50);
  }
}
const text = name => readFile(join(folder, name), 'utf8'), manifest = async name => JSON.parse(await text(name));

let child, log = '';
try {
  await access(join(bundle, 'Contents/MacOS/ImageFlow'));
  await build({ entryPoints: [resolve('tests/lightroom-fake.ts')], bundle: true, platform: 'node', format: 'esm', packages: 'external', outfile: resolve('.build/unit/lightroom-fake.mjs'), logLevel: 'error' });
  const { FakeLightroom, catalogId, uuid } = await import(pathToFileURL(resolve('.build/unit/lightroom-fake.mjs')));
  await copySample(resolve('sample/starter'), folder);
  const picked = [1, 2].map(n => ({ local: `LOCAL-ID-000${n}/L0/001`, cloud: `CLOUD-ID-000${n}:001:Ab`, filename: `ph${n}.HEIC` }));
  await writeFile(join(work, 'photos.json'), JSON.stringify({ status: 'authorized', assets: picked.map(one => ({ ...one, color: '#d01c8b', width: 2000, height: 1500, created: 1.7e12 })) }));

  const pending = new Map(), home = join(work, 'run');
  let next = 1;
  await mkdir(home);
  child = spawn(join(bundle, 'Contents/MacOS/ImageFlow'), ['--work', home,
    '--user-data', join(work, 'home'), '--copies', join(work, 'copies'), ...(webkit ? [] : ['--use-mock-keychain', '--disable-background-networking']),
    '--book', folder, '-ApplePersistenceIgnoreState', 'YES'],
  { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_SERVICE_USER_DATA: user, IMAGEFLOW_FAKE_PHOTOS: join(work, 'photos.json') }, stdio: ['pipe', 'ignore', 'pipe'] });
  const ended = new Promise(done => child.on('exit', done));
  createInterface({ input: child.stderr }).on('line', line => {
    if (!line.startsWith('TEST ')) { log += line + '\n'; return; }
    const reply = JSON.parse(line.slice(5));
    pending.get(reply.id)?.(reply);
    pending.delete(reply.id);
  });
  const request = command => new Promise((done, fail) => {
    const id = next++, timer = setTimeout(() => fail(new Error('No answer to ' + JSON.stringify(command))), 40_000);
    pending.set(id, reply => { clearTimeout(timer); if (reply.error) fail(new Error(reply.error)); else done(reply); });
    child.stdin.write(JSON.stringify({ ...command, id }) + '\n');
  });
  const tell = command => request({ cmd: 'window', book: 'Import', command });
  const editing = () => request({ cmd: 'editing', book: 'Import' });
  const strip = () => tell({ cmd: 'assets', op: 'state' });
  await until('the sheet is in the editor', async () => {
    const document = (await request({ cmd: 'state' })).documents.find(one => one.book === 'Import');
    if (!document?.page) return false;
    const { ready, rendered } = await tell({ cmd: 'sidebar', op: 'state' });
    return ready && rendered && !(await editing()).dirty.length;
  }, 60);
  const question = () => tell({ cmd: 'import', op: 'sheet' }), press = title => tell({ cmd: 'import', op: 'sheet', press: title });
  const asked = words => until('the question: ' + words, async () => { const sheet = await question(); return sheet.texts.some(one => one.includes(words)) && sheet; });
  /** The window and the service have the book as it is, on disk too. */
  const settled = () => until('the book to be saved and shown', async () => {
    const now = await editing(), document = (await request({ cmd: 'state' })).documents.find(one => one.book === 'Import');
    return now.isCurrent && !document.unsaved && now;
  });
  /** Which previews become outdated. */
  const outdated = async (act, done) => {
    const seen = new Set();
    let isOver = false;
    const looking = (async () => { while (!isOver) { for (const id of (await editing()).dirty) seen.add(id); await sleep(10); } })();
    try { await act(); await done(); } finally { isOver = true; await looking; }
    return [...seen];
  };
  const start = await text('photos.json'), before = Object.keys(JSON.parse(start));
  const added = async () => Object.entries(await manifest('photos.json')).filter(([id]) => !before.includes(id));

  // Without the plugin the app offers to open Lightroom, which no check does.
  await tell({ cmd: 'import', op: 'lightroom' });
  await asked('Lightroom Classic is not connected');
  await press('Cancel');
  const lightroom = new FakeLightroom(bridge, '1.3.1');
  for (let n = 0; n < 4; n++) lightroom.add(n, { color: '#' + (0x204060 + n * 4099).toString(16) });
  await until('the bridge file', () => access(bridge).then(() => true, () => false));
  await lightroom.connect();
  await tell({ cmd: 'import', op: 'lightroom' });
  await asked('No photos are selected in Lightroom Classic');
  await press('Cancel');
  lightroom.selection = [uuid(0), uuid(1)];
  await tell({ cmd: 'import', op: 'lightroom' });
  await asked('Import 2 photos selected in Lightroom Classic?');
  await press('Cancel');
  await settled();
  assert.equal(await text('photos.json'), start);
  console.log('ok   Lightroom: not connected, nothing selected and a Cancel leave the book as it was');

  const isThere = async count => until('the pictures in the strip', async () => {
    const now = await strip(), ids = (await added()).map(([id]) => id);
    return ids.length === count && ids.every(id => now.sourceStates[id] === 'available' && now.thumbnails[id]) && ids;
  });
  await tell({ cmd: 'import', op: 'lightroom' });
  await asked('Import 2 photos');
  let words;
  const drawn = await outdated(async () => { words = (await press('Import')).status; }, async () => { await settled(); await isThere(2); });
  assert.deepEqual(drawn, [], 'no sheet shows the new pictures');
  assert.equal(words, 'Imported 2 photos.');
  assert.deepEqual((await added()).map(([, entry]) => entry), [0, 1].map(n => ({ lightroom: { catalog: catalogId, uuid: uuid(n), name: 'DSC_000' + n + '.ARW' } })));
  assert.ok((await added()).every(([id]) => /^ph-[0-9a-f]{8}-[0-9a-f]{3}$/.test(id)));
  assert.equal((await editing()).undo, 'Import assets');
  const project = await text('project.json');
  assert.ok((await added()).every(([id]) => !project.includes(id)), 'and in no box');
  assert.equal(await text('photos.json'), JSON.stringify(await manifest('photos.json'), null, 2) + '\n');
  console.log('ok   Lightroom: 2 photos on the list as Electron writes them, their previews in the strip, and no sheet drawn again');

  lightroom.selection = [uuid(1), uuid(2)];
  await tell({ cmd: 'import', op: 'lightroom' });
  await asked('Import 2 photos');
  assert.equal((await press('Import')).status, 'Imported 1 photo; 1 file is already in this book.');
  await isThere(3);
  const undone = (await editing()).number;
  await tell({ cmd: 'import', op: 'lightroom' });
  await asked('Import 2 photos');
  assert.equal((await press('Import')).status, '2 files are already in this book; nothing new to import.');
  assert.equal((await editing()).number, undone, 'and no step of Undo');
  console.log('ok   Lightroom: a photo that the book has is not added again');

  const { status } = await tell({ cmd: 'import', op: 'picked', ids: [...picked.map(one => one.local), 'NO-SUCH-PHOTO/L0/001'] });
  assert.equal(status, 'Imported 2 photos.');
  const all = await isThere(5);
  assert.deepEqual((await added()).slice(3).map(([, entry]) => entry), picked.map(one => ({ photos: { cloud: one.cloud, local: one.local, name: one.filename } })));
  await tell({ cmd: 'import', op: 'picked', ids: ['NO-SUCH-PHOTO/L0/001'] });
  await asked('Only still photos can be linked from Photos.');
  await press('Cancel');
  const facts = await until('the facts', async () => { const { assets } = await manifest('assets-meta.json').catch(() => ({ assets: {} })); return all.every(id => assets[id]?.revisions) && assets; });
  assert.equal(facts[all[3]].digest === facts[all[0]].digest, false);
  console.log('ok   Photos: 2 photos named, listed and shown, and one that the library cannot name left out');

  const imported = await text('photos.json');
  for (const [step, count] of [['undo', 3], ['undo', 2], ['undo', 0], ['redo', 2], ['redo', 3], ['redo', 5]]) {
    await tell({ cmd: 'sidebar', op: step });
    await until(step + ' to ' + count, async () => (await added()).length === count);
    await settled();
    const { sourceStates } = await until('the strip', async () => { const now = await strip(); return Object.keys(now.sourceStates).filter(id => all.includes(id)).length === count && now; });
    assert.ok(before.every(id => sourceStates[id]));
    if (!count) assert.equal(await text('photos.json'), start);
  }
  assert.equal(await text('photos.json'), imported);
  await isThere(5);
  const fetched = lightroom.jobs.filter(({ type }) => type === 'thumbnails' || type === 'render').flatMap(job => job.photos ?? job.uuids);
  assert.equal(fetched.length, 3, 'each picture was fetched once');
  assert.equal((await tell({ cmd: 'photos' })).imageRequests.length, 2, 'each picture is asked for once');
  assert.equal((await editing()).refused.count, 0);
  console.log('ok   Undo and Redo take the photos off the list and bring them back; every picture fetched once, by the app');

  await lightroom.send([uuid(3), uuid(0)]);
  const [sent] = (await until('the photo that was sent from Lightroom', async () => { const now = await added(); return now.length === 6 && now; })).at(-1);
  assert.equal((await isThere(6)).length, 6);
  await tell({ cmd: 'assets', op: 'select', ids: [sent] });
  await tell({ cmd: 'assets', op: 'menu', choose: 'Refresh from Lightroom Classic' });
  const asks = () => lightroom.jobs.filter(({ type }) => type === 'thumbnails' || type === 'render').flatMap(job => job.photos ?? job.uuids).length;
  await until('its picture once more', async () => asks() === 5);
  console.log('ok   Lightroom: Send to ImageFlow adds the photo that is new, and Refresh fetches its picture again');
  await request({ cmd: 'quit' });
  await ended;
  await lightroom.quit(true);
} catch (error) {
  console.log('FAIL ' + (error.stack ?? error) + '\n' + log.slice(-3000));
  process.exitCode = 1;
} finally {
  if (child?.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
  await rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
process.exit();
