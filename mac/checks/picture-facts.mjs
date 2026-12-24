// A book with pictures of Lightroom Classic and Apple Photos in the app with `--swift-document`, where the app owns both libraries and hands the
// document service what it knows of the pictures. Launched twice: the first launch fetches the pictures, and the app's own session writes what was
// learned into `assets-meta.json`; the second fetches none, and Lightroom connecting changes nothing on the page. Then a picture
// edited in Lightroom draws its sheet again and no other, without the book being loaded; access to Photos is taken and given; and the service ends
// and starts over. The book has pictures that are files too, in its folder and one linked from outside: the app reads them, the service opens and watches
// none of them (a preload in its Node writes down what it opens), one that changes draws its sheet alone, and one that is taken away and put back is
// missing and then there in the strip. The service itself asks no library for anything. Lightroom and Photos are stand-ins (tests/lightroom-fake.ts,
// mac/Sources/Photos/FakePhotosLibrary.swift): no real one and none of the account's own ImageFlow folders is touched.
// Usage: npm run build && bash mac/build.sh [--webkit] && node mac/checks/picture-facts.mjs [--webkit]
// It opens a window; a locked screen is enough.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { access, chmod, mkdir, mkdtemp, readdir, readFile, realpath, rename, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import sharp from 'sharp';
import { copySample } from '../../desktop/sample-book.mjs';

const webkit = process.argv.includes('--webkit');
const bundle = resolve(webkit ? '.build/mac-webkit' : '.build/mac', 'ImageFlow.app');
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-picture-facts-')));
const folder = join(work, 'Pictures.imageflow'), user = join(work, 'user'), bridge = join(user, 'lightroom-bridge.json');
const count = 6, inPhotos = { id: 'ph0', local: 'LOCAL-ID-0001/L0/001', cloud: 'CLOUD-ID-0001/L0/001' };

async function until(what, read, seconds = 30) {
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what);
    await sleep(50);
  }
}
const manifest = async name => JSON.parse(await readFile(join(folder, name), 'utf8'));

// Every path the service opens or watches, by whichever function of Node.
const node = join(work, 'node'), opened = join(work, 'opened.txt'), outside = join(work, 'outside'), linkedFile = join(outside, 'linked.jpg');
await writeFile(join(work, 'spy.mjs'), `
  import fs from 'node:fs';
  import { syncBuiltinESMExports } from 'node:module';
  const append = fs.appendFileSync;
  let isWriting = false;
  const note = line => { if (isWriting) return; isWriting = true; try { append(${JSON.stringify(opened)}, line); } finally { isWriting = false; } };
  for (const owner of [fs, fs.promises]) for (const name of ['open', 'openSync', 'readFile', 'readFileSync', 'createReadStream', 'copyFile', 'copyFileSync', 'watch', 'watchFile', 'cp', 'cpSync']) {
    const own = owner[name];
    if (own) owner[name] = function (path, ...rest) { note(name + ' ' + path + '\\n'); return own.call(this, path, ...rest); };
  }
  syncBuiltinESMExports();
`);
await writeFile(node, `#!/bin/sh\nexec '${process.execPath}' --import '${pathToFileURL(join(work, 'spy.mjs'))}' "$@"\n`);
await chmod(node, 0o755);
/** The pictures among them. */
const opens = async () => {
  const all = (await readFile(opened, 'utf8')).split('\n');
  assert.ok(all.some(line => line.endsWith('/project.json')), 'the service was listened to');
  return all.filter(line => line.includes(outside) || line.includes(join(folder, 'photos') + '/'));
};
/** The previews and which file each is. */
const previews = async () => {
  const store = join(user, 'Cache/proxies');
  return Promise.all((await readdir(store)).sort().map(async name => name + ' ' + (await stat(join(store, name))).ino));
};
const picture = color => sharp({ create: { width: 1800, height: 1200, channels: 3, background: color } }).jpeg().toBuffer();

let child, log = '';
async function launch(name) {
  const pending = new Map(), home = join(work, name);
  let next = 1;
  await mkdir(home, { recursive: true });
  // The plugin's file is of the run before.
  await rm(bridge, { force: true });
  child = spawn(join(bundle, 'Contents/MacOS/ImageFlow'), ['--work', home, '--node', node, '--service', resolve('mac/service/worker.mjs'), '--swift-document',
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
  const tell = command => request({ cmd: 'window', book: 'Pictures', command });
  await until('the sheet is in the editor', async () => {
    const document = (await request({ cmd: 'state' })).documents.find(one => one.book === 'Pictures');
    return document?.page && (await tell({ cmd: 'sidebar', op: 'state' })).ready;
  }, 60);
  return {
    evaluate: async script => JSON.parse((await tell({ cmd: 'eval', script })).result),
    tell, pid: child.pid,
    /** What the service told of the book by itself: "load", or the sheets it draws again. */
    changes: async () => (await request({ cmd: 'editing', book: 'Pictures' })).changes,
    document: async () => (await request({ cmd: 'state' })).documents.find(one => one.book === 'Pictures'),
    async quit() { await request({ cmd: 'quit' }); await ended; },
  };
}
/** The share of a sheet's preview, in the file that the window draws, that is red as the edited picture. */
async function red(sheet) {
  const windows = join(work, 'second/windows'), name = 'spread-' + createHash('sha256').update(sheet).digest('hex') + '.png';
  const [window] = await readdir(windows);
  try {
    const { data } = await sharp(await readFile(join(windows, window, name))).removeAlpha().raw().toBuffer({ resolveWithObject: true });
    let near = 0;
    for (let at = 0; at < data.length; at += 3) if (Math.abs(data[at] - 224) + Math.abs(data[at + 1] - 32) + Math.abs(data[at + 2] - 32) < 60) near += 1;
    return near / (data.length / 3);
  } catch { return 0; } // Missing, or replaced while it was read.
}
/** The jobs that asked for pixels, by picture. */
const fetched = lightroom => lightroom.jobs.filter(({ type }) => type === 'thumbnails' || type === 'render').flatMap(job => job.photos ?? job.uuids).length;
/** Counts what the page is told of the book and how often a frame reads it again. */
const watch = `(() => {
  const api = window.imageflow, seen = window.__seen = { reads: 0, sheet: document.querySelector('iframe') };
  const { renderData } = api;
  api.renderData = (...args) => { seen.reads += 1; return renderData(...args); };
  new MutationObserver(() => { if (document.querySelector('iframe') !== seen.sheet) seen.replaced = true; }).observe(document.body, { subtree: true, childList: true });
  return JSON.stringify(!!seen.sheet);
})()`;
const seen = `JSON.stringify({ reads: window.__seen.reads, replaced: !!window.__seen.replaced })`;

try {
  await access(join(bundle, 'Contents/MacOS/ImageFlow'));
  await build({ entryPoints: [resolve('tests/lightroom-fake.ts')], bundle: true, platform: 'node', format: 'esm', packages: 'external', outfile: resolve('.build/unit/lightroom-fake.mjs'), logLevel: 'error' });
  const { FakeLightroom, catalogId, uuid } = await import(pathToFileURL(resolve('.build/unit/lightroom-fake.mjs')));
  await copySample(resolve('sample/starter'), folder);
  const photos = await manifest('photos.json'), project = await manifest('project.json');
  const ids = Array.from({ length: count }, (_, index) => 'lr' + index);
  ids.forEach((id, index) => { photos[id] = { title: id, lightroom: { catalog: catalogId, uuid: uuid(index), name: 'DSC_' + index + '.ARW' } }; });
  const boxes = project.spreads.flatMap(spread => [spread, ...Object.values(spread.pages ?? {})]).flatMap(one => Object.values(one.boxes ?? {})).filter(box => box?.photo);
  assert.ok(boxes.length >= 2, 'the starter has too few photos');
  boxes.slice(0, 2).forEach((box, index) => { box.photo = ids[index]; });
  photos[inPhotos.id] = { title: inPhotos.id, photos: { local: inPhotos.local, cloud: inPhotos.cloud, name: 'ph0.HEIC' } };
  await writeFile(join(work, 'photos.json'), JSON.stringify({ status: 'authorized', assets: [{ local: inPhotos.local, cloud: inPhotos.cloud, color: '#d01c8b', width: 2000, height: 1500, created: 1.7e12, filename: 'ph0.HEIC' }] }));
  const sheetOf = id => project.spreads.find(spread => JSON.stringify(spread).includes(`"photo":"${id}"`)).id;
  // The files: those the starter has, one of them in no spread, and one outside the book, allowed as in the Electron app.
  const inBook = Object.keys(await manifest('photos.json')), away = inBook[0], awayFile = join(folder, photos[away].path);
  const third = boxes.find(box => inBook.includes(box.photo) && !ids.slice(0, 2).some(id => JSON.stringify(project.spreads.find(spread => JSON.stringify(spread).includes(`"photo":"${id}"`))).includes(JSON.stringify(box))));
  third.photo = 'linked';
  await mkdir(outside);
  await writeFile(linkedFile, await picture('#305070'));
  photos.linked = { title: 'linked', path: linkedFile, linked: true };
  await build({ entryPoints: [resolve('desktop/source-access.ts')], bundle: true, platform: 'node', format: 'esm', packages: 'external', outfile: resolve('.build/unit/source-access.mjs'), logLevel: 'error' });
  const { approveSource, configureSourceAccess } = await import(pathToFileURL(resolve('.build/unit/source-access.mjs')));
  configureSourceAccess(join(work, 'home/source-access'));
  await approveSource(folder, { kind: 'photo', path: linkedFile, linked: true, key: 'photo:linked' });
  await writeFile(join(folder, 'photos.json'), JSON.stringify(photos));
  await writeFile(join(folder, 'project.json'), JSON.stringify(project));
  const lightroomNow = () => {
    const lightroom = new FakeLightroom(bridge, '1.3.1');
    ids.forEach((id, index) => lightroom.add(index, { color: '#' + (0x204060 + index * 4099).toString(16) }));
    return lightroom;
  };
  const connect = async lightroom => { await until('the bridge file', () => access(bridge).then(() => true, () => false)); await lightroom.connect(); };

  /** The app has the libraries, and the service asked for nothing of Photos. */
  const owned = async images => {
    assert.equal(JSON.parse(await readFile(bridge, 'utf8')).pid, app.pid, 'the plugin finds the app');
    const { answered, imageRequests, trackedSets, requestAccessCalls } = await app.tell({ cmd: 'photos' });
    assert.deepEqual([answered, imageRequests.length, trackedSets.at(-1), requestAccessCalls], [{}, images, [inPhotos.local], 0]);
  };

  let app = await launch('first'), lightroom = lightroomNow();
  await connect(lightroom);
  const facts = await until('the facts are in the book', async () => {
    const { assets } = await manifest('assets-meta.json').catch(() => ({ assets: {} }));
    return [...ids, inPhotos.id].every(id => assets[id]?.revisions) && [...inBook, 'linked'].every(id => assets[id]?.digest) && assets;
  }, 60);
  // The session took its own write for no edit and no change from outside.
  const after = await app.document();
  assert.deepEqual([after.unsaved, after.dot, after.problem ?? null], [false, false, null]);
  assert.deepEqual(await manifest('project.json'), project);
  assert.equal(fetched(lightroom), count);
  await owned(1);
  console.log(`ok   first launch: ${count + 1} fetched by the app and none by the service, and their facts are in the book`);
  const strip = async () => await app.tell({ cmd: 'assets', op: 'state' }), stateOf = async id => (await strip()).sourceStates[id];
  assert.equal(facts.linked.digest, createHash('sha256').update(await readFile(linkedFile)).digest('hex'));
  assert.equal(facts.linked.revisions, undefined);
  await until('the strip to have every picture', async () => { const now = await strip(); return [...ids, inPhotos.id, ...inBook, 'linked'].every(id => now.sourceStates[id] === 'available' && now.thumbnails[id]); });
  assert.deepEqual(await opens(), [], 'the service opened no picture');
  console.log(`ok   the ${inBook.length + 1} pictures that are files: read by the app, and none opened or watched by the service; the strip has them all`);
  const stored = await previews();
  await app.quit();
  await lightroom.quit(true);

  app = await launch('second');
  lightroom = lightroomNow();
  assert.equal(await app.evaluate(watch), true, 'the page has a sheet');
  await sleep(1500);
  const before = await app.evaluate(seen);
  await connect(lightroom);
  await until('Lightroom was asked', () => lightroom.jobs.some(({ type }) => type === 'metadata'));
  await sleep(4000);
  assert.equal(fetched(lightroom), 0);
  assert.deepEqual(await app.evaluate(seen), before, 'the page drew nothing for the connection');
  assert.deepEqual((await manifest('assets-meta.json')).assets, facts);
  await owned(0);
  assert.deepEqual((await app.changes()).filter(one => one.length), [], 'no sheet was drawn again and the book was not loaded');
  assert.deepEqual(await previews(), stored, 'no preview was made');
  assert.deepEqual(await opens(), []);
  console.log('ok   second launch: 0 fetched, no preview made, and Lightroom connecting changed nothing on the page');

  // Its sheet is in the editor.
  const edited = sheetOf('lr0'), { ids: sheets } = await app.tell({ cmd: 'sidebar', op: 'state' });
  await app.tell({ cmd: 'sidebar', op: 'select', sheet: sheets.indexOf(edited) });
  await until('the sheet of the picture is in the editor', async () => { const now = await app.tell({ cmd: 'sidebar', op: 'state' }); return now.ready && now.rendered; });
  await sleep(1000);
  const { reads } = await app.evaluate(seen);
  assert.ok(await red(edited) < 0.01);
  lightroom.edit(uuid(0), { develop: { Exposure2012: 1 }, color: '#e02020' });
  await lightroom.changes([uuid(0)]);
  await until('the edited picture', async () => (await app.changes()).some(one => one.length));
  await sleep(1500);
  assert.deepEqual((await app.changes()).filter(one => one.length), [[edited]], 'its sheet alone, and no load of the book');
  assert.notEqual((await manifest('assets-meta.json')).assets.lr0.digest, facts.lr0.digest);
  await until('the page to draw the picture', async () => (await app.evaluate(seen)).reads > reads);
  await app.tell({ cmd: 'sidebar', op: 'select', sheet: 0 });
  await until('the preview of the sheet to show the picture', async () => await red(edited) > 0.02);
  assert.equal(fetched(lightroom), 1);
  console.log('ok   a picture edited in Lightroom: 1 fetched, its sheet drawn again in the page and as a preview, the book not loaded');

  // A linked file that another program saved again, and a file of the book that is taken away and put back.
  const told = (await app.changes()).length, since = async () => (await app.changes()).slice(told).filter(one => one.length);
  await writeFile(linkedFile, await picture('#e02020'));
  await until('the linked file as it is now', async () => (await since()).length);
  await sleep(1500);
  assert.deepEqual(await since(), [[sheetOf('linked')]], 'its sheet alone, and no load of the book');
  assert.equal((await manifest('assets-meta.json')).assets.linked.digest, createHash('sha256').update(await readFile(linkedFile)).digest('hex'));
  await until('the preview of its sheet to show it', async () => await red(sheetOf('linked')) > 0.02);
  await rename(awayFile, join(work, 'away.jpg'));
  await until('the strip to say that the file is missing', async () => await stateOf(away) === 'missing');
  assert.ok((await strip()).thumbnails[away], 'its thumbnail stays');
  await rename(join(work, 'away.jpg'), awayFile);
  await until('the strip to have the file again', async () => await stateOf(away) === 'available');
  await sleep(1000);
  assert.deepEqual((await since()).filter(one => one === 'load'), [], 'the book was not loaded');
  assert.deepEqual(await opens(), [], 'the service opened no picture');
  console.log('ok   files: a changed one draws its sheet alone; one taken away is missing in the strip and there again once it is back; the book not loaded');

  // While the user edits in the page a change waits.
  await app.tell({ cmd: 'sidebar', op: 'select', sheet: sheets.indexOf('coast') });
  const heading = await until('the inspector of the sheet', async () => {
    const form = await app.tell({ cmd: 'inspector', op: 'state' });
    return form.sheet === sheets.indexOf('coast') && !form.busy && form.contents?.find(item => item.kind === 'text' && item.label === 'Heading');
  });
  // Not while the page still changes to that sheet, which would end the editing.
  await until('the page to be done with the change of sheet', async () => await app.evaluate(`JSON.stringify([...document.querySelectorAll('iframe')].map(frame => frame.dataset.spread).join() === 'coast')`));
  await sleep(500);
  await app.tell({ cmd: 'inspector', op: 'selectContent', id: heading.id });
  const isEditing = async () => (await app.tell({ cmd: 'photos' })).editingReported;
  await until('the app to know of the editing', isEditing);
  const changed = async () => (await app.changes()).filter(one => one.length).length, heard = await changed();
  lightroom.edit(uuid(1), { develop: { Exposure2012: 1 }, color: '#20c040' });
  await lightroom.changes([uuid(1)]);
  await until('the second picture to be fetched', () => fetched(lightroom) === 2);
  await sleep(2500);
  assert.equal(await changed(), heard, 'nothing was told while the user edits');
  await until('the editing to end', async () => {
    await app.tell({ cmd: 'eval', script: 'JSON.stringify(window.__imageflowEditBar && window.__imageflowEditBar.action("discard"))' });
    await sleep(400);
    return !await isEditing();
  });
  await until('the change after the editing', async () => await changed() > heard);
  console.log('ok   a picture edited while the user types: told when the typing ends');

  await app.tell({ cmd: 'photos', op: 'status', status: 'denied' });
  await until('the strip to say there is no access', async () => await stateOf(inPhotos.id) === 'denied');
  await app.tell({ cmd: 'photos', op: 'status', status: 'authorized' });
  await until('the strip to show the picture again', async () => await stateOf(inPhotos.id) === 'available');
  await owned(0);
  console.log('ok   access to Photos taken and given: the strip follows, and nothing is fetched');

  const { pid } = await app.tell({ cmd: 'service', op: 'state' });
  await app.tell({ cmd: 'service', op: 'kill' });
  await until('the new service', async () => { const now = await app.tell({ cmd: 'service', op: 'state' }); return now.phase === 'running' && now.pid !== pid && now.ready; });
  await until('the pictures after the restart', async () => { const { sourceStates } = await app.tell({ cmd: 'assets', op: 'state' }); return [...ids, inPhotos.id, ...inBook, 'linked'].every(id => sourceStates[id] === 'available'); });
  assert.equal(fetched(lightroom), 2);
  await owned(0);
  console.log('ok   a service that starts over is handed the pictures, and nothing is fetched');

  // The originals of an export are the service's to ask for, by way of the app. Two pictures of Lightroom are placed.
  const pdf = join(work, 'Book.pdf'), jobs = lightroom.jobs.length;
  await app.tell({ cmd: 'export', op: 'run', path: pdf });
  const outcome = await until('the export to end', async () => (await app.tell({ cmd: 'export', op: 'state' })).outcome, 90);
  assert.equal(outcome, 'saved:' + pdf);
  const originals = lightroom.jobs.slice(jobs).filter(({ type }) => type === 'render');
  assert.deepEqual([originals.flatMap(job => job.uuids).sort(), originals.map(job => job.size === 'preview').some(Boolean)], [[uuid(0), uuid(1)], false]);
  console.log('ok   an export: the service got the originals of the placed pictures through the app');
  await app.quit();
  await lightroom.quit(true);
} catch (error) {
  console.log('FAIL ' + (error.stack ?? error) + '\n' + log.slice(-3000));
  process.exitCode = 1;
} finally {
  if (child?.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
  await rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
process.exit();
