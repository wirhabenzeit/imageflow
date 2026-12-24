// Files imported by the app with `--swift-document`, from the panel and from a drop, and originals that were moved. The saved book is compared with what the Electron app's own import
// (desktop/project.ts) writes for the same files into a copy of the book. Photos that are dragged out of Photos are linked there. Undo leaves the copies in the folder, for Redo;
// relinking is no step of Undo. The facts of photos go with them.
// Photos is a stand-in (mac/Sources/Photos/FakePhotosLibrary.swift), and none of the account's own ImageFlow folders is touched. The panels are not opened: the check hands over what they would.
// Usage: npm run build && bash mac/build.sh [--webkit] && node mac/checks/import-files.mjs [--webkit]
// It opens a window; a locked screen is enough.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { access, copyFile, cp, mkdir, mkdtemp, readFile, readdir, realpath, rename, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import sharp from 'sharp';
import { copySample } from '../../desktop/sample-book.mjs';

const webkit = process.argv.includes('--webkit');
const bundle = resolve(webkit ? '.build/mac-webkit' : '.build/mac', 'ImageFlow.app');
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-import-files-')));
const folder = join(work, 'Files.imageflow'), theirs = join(work, 'Electron.imageflow'), user = join(work, 'user'), originals = join(work, 'originals');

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
  // Electron's import, with the state it keeps beside the book in this check's folder.
  await build({ stdin: { contents: "export { importIntoProject, loadProject } from './desktop/project'; export { configurePersistence } from './desktop/persistence';", resolveDir: resolve('.') },
    bundle: true, platform: 'node', format: 'esm', packages: 'external', outfile: resolve('.build/unit/import-files.mjs'), logLevel: 'error' });
  const electron = await import(pathToFileURL(resolve('.build/unit/import-files.mjs')));
  electron.configurePersistence(join(work, 'persistence'));
  await copySample(resolve('sample/starter'), folder);
  await cp(folder, theirs, { recursive: true });

  await mkdir(join(originals, 'vault/.obsidian'), { recursive: true });
  const original = name => join(originals, name), color = async (name, background) => { await sharp({ create: { width: 320, height: 240, channels: 3, background } }).toFile(original(name)); return original(name); };
  const cove = await color('cove é?.jpg', '#b3543a'), png = await color('summit.png', '#3a62b3'), far = await color('far.jpg', '#208040'), farther = await color('farther.jpg', '#804020');
  const put = async (name, contents) => { await writeFile(original(name), contents); return original(name); };
  const notes = await put('field-notes.md', '# Field notes\n\nThe light went down at four.\n'), note = await put('vault/day.md', '# Day\n\n![[cove]]\n');
  const track = name => put(name, '<gpx version="1.1"><trk><name>' + name + '</name><trkseg><trkpt lat="1" lon="2"/><trkpt lat="1.1" lon="2.1"/></trkseg></trk></gpx>\n');
  const gpx = await track('a.gpx'), linkedGpx = await track('b.gpx'), damaged = await put('damaged.jpg', 'no picture'), other = await put('letter.pages', 'x');
  const inPhotos = join(work, 'Photos Library.photoslibrary/resources/derivatives/1.jpeg');
  await writeFile(join(work, 'photos.json'), JSON.stringify({ status: 'authorized', dragged: [{ local: 'LOCAL-ID-0001/L0/001', file: inPhotos, isImage: true }],
    assets: [{ local: 'LOCAL-ID-0001/L0/001', cloud: 'CLOUD-ID-0001:001:Ab', filename: 'ph1.HEIC', color: '#d01c8b', width: 2000, height: 1500, created: 1.7e12 }] }));

  const pending = new Map(), home = join(work, 'run');
  let next = 1;
  await mkdir(home);
  child = spawn(join(bundle, 'Contents/MacOS/ImageFlow'), ['--work', home, '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--swift-document',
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
    pending.set(id, reply => { clearTimeout(timer); done(reply); });
    child.stdin.write(JSON.stringify({ ...command, id }) + '\n');
  });
  const tell = command => request({ cmd: 'window', book: 'Files', command });
  const editing = () => request({ cmd: 'editing', book: 'Files' });
  const strip = () => tell({ cmd: 'assets', op: 'state' });
  const shown = async () => (await request({ cmd: 'state' })).documents.find(one => one.book === 'Files');
  await until('the sheet is in the editor', async () => {
    if (!(await shown())?.page) return false;
    const { ready, rendered } = await tell({ cmd: 'sidebar', op: 'state' });
    return ready && rendered && !(await editing()).dirty.length;
  }, 60);
  const settled = () => until('the book to be saved and shown', async () => (await editing()).isCurrent && !(await shown()).unsaved);
  const states = async (ids, wanted) => until(ids + ' ' + wanted, async () => { const { sourceStates } = await strip(); return ids.every(id => sourceStates[id] === wanted); });

  const start = { project: await manifest('project.json'), photos: await manifest('photos.json') };
  /** What was added: the ids by the name of the original. */
  const ids = async () => {
    const project = await manifest('project.json'), photos = await manifest('photos.json'), all = {};
    for (const [list, before] of [[photos, start.photos], [project.texts, start.project.texts], [project.files, start.project.files]])
      for (const [id, entry] of Object.entries(list ?? {})) if (!before?.[id]) all[basename(entry.path ?? (typeof entry === 'string' ? entry : entry.photos?.name)).replace(/^(ph|tx|fl)-[a-f0-9-]{12}-/, '')] = id;
    return all;
  };
  /** The two books, with the ids that each app gave numbered in the order of the lists. */
  const same = async what => {
    const read = async book => {
      let project = await readFile(join(book, 'project.json'), 'utf8'), photos = await readFile(join(book, 'photos.json'), 'utf8'), n = 0;
      for (const id of new Set((photos + project).match(/\b(ph|tx|fl)-[0-9a-f]{8}-[0-9a-f]{3}\b/g))) { n += 1; [project, photos] = [project, photos].map(one => one.replaceAll(id, 'id' + n)); }
      return { project: project.replace(/"bookId": "[^"]*"/, '"bookId": ""'), photos };
    };
    const [mine, reference] = [await read(folder), await read(theirs)];
    assert.equal(mine.photos, reference.photos, what);
    assert.equal(mine.project, reference.project, what);
  };
  const electrons = async (mode, paths) => {
    const book = await electron.loadProject(theirs, join(work, 'fallback'));
    return (await electron.importIntoProject(book, { mode, accept: ['.gpx'] }, paths)).message;
  };

  // From the panel, copied as the book does it.
  const chosen = [cove, notes, png, gpx, note, damaged, other];
  let answer = await tell({ cmd: 'import', op: 'files', paths: chosen, mode: 'copy' });
  assert.equal(answer.error, null, JSON.stringify(answer));
  await settled();
  await electrons(undefined, chosen);
  await same('copied');
  const copied = await ids();
  assert.deepEqual(Object.keys(copied).sort(), ['a.gpx', 'cove é-.jpg', 'day.md', 'field-notes.md', 'summit.png']);
  assert.match(answer.message, /^Imported 2 photos, 2 texts and 1 file/);
  await states(Object.values(copied), 'available');
  assert.deepEqual(await readFile(join(folder, (await manifest('photos.json'))[copied['summit.png']].path)), await readFile(png));
  assert.equal((await editing()).undo, 'Import assets');
  console.log('ok   Copied: the book on disk is what Electron writes: ' + answer.message);

  const number = (await editing()).number;
  answer = await tell({ cmd: 'import', op: 'files', paths: [cove, gpx], mode: 'copy' });
  assert.match(answer.message, /already in this book/);
  assert.equal((await editing()).number, number);
  answer = await tell({ cmd: 'import', op: 'files', paths: [other], mode: 'copy' });
  assert.equal((await editing()).number, number);
  await same('nothing new');
  console.log('ok   What the book has, and what it cannot take, changes nothing: ' + answer.status);

  // Dropped with Option: linked, where the book copies.
  const away = [far, farther, note, linkedGpx];
  answer = await tell({ cmd: 'import', op: 'drop', paths: away, option: true });
  assert.equal(answer.error, null, JSON.stringify(answer));
  await settled();
  await electrons('link', away);
  await same('linked');
  const linked = Object.fromEntries(Object.entries(await ids()).filter(([, id]) => !Object.values(copied).includes(id)));
  // The note is in both, by the same name.
  const linkedNote = Object.keys((await manifest('project.json')).texts).at(-1);
  await states([linked['far.jpg'], linked['farther.jpg'], linkedNote, linked['b.gpx']], 'available');
  await until('the copies in mirror/', async () => (await readdir(join(folder, 'mirror'), { recursive: true }).catch(() => [])).filter(name => /\.(md|gpx)$/.test(name)).length === 2);
  console.log('ok   Linked by a drop with Option: as Electron writes it, approved, and mirrored: ' + answer.message);

  // Out of Photos.
  answer = await tell({ cmd: 'import', op: 'drop', paths: [inPhotos] });
  assert.equal(answer.message, 'Imported 1 photo.', JSON.stringify(answer));
  await settled();
  const [photoID, photo] = Object.entries(await manifest('photos.json')).at(-1);
  assert.deepEqual(photo, { photos: { cloud: 'CLOUD-ID-0001:001:Ab', local: 'LOCAL-ID-0001/L0/001', name: 'ph1.HEIC' } });
  answer = await tell({ cmd: 'import', op: 'drop', paths: [join(work, 'Photos Library.photoslibrary/resources/derivatives/2.jpeg')] });
  assert.match(answer.error ?? '', /Drag it from the Photos app instead/);
  console.log('ok   Photos: a photo that was dragged is linked in its library, and a file from inside the library is refused');

  // Undo and Redo, with the facts.
  const facts = async () => Object.keys((await manifest('assets-meta.json')).assets), added = [copied['summit.png'], linked['far.jpg'], photoID];
  await until('the facts', async () => { const now = await facts(); return added.every(id => now.includes(id)); });
  const imported = [await text('project.json'), await text('photos.json')], stored = await readdir(join(folder, 'photos'));
  for (const step of ['undo', 'undo', 'undo']) { await tell({ cmd: 'sidebar', op: step }); await settled(); }
  assert.deepEqual([await manifest('photos.json'), (await manifest('project.json')).texts], [start.photos, start.project.texts]);
  await until('no facts of what left', async () => { const now = await facts(); return added.every(id => !now.includes(id)); });
  assert.deepEqual(await readdir(join(folder, 'photos')), stored, 'the copies stay, for Redo');
  for (const step of ['redo', 'redo', 'redo']) { await tell({ cmd: 'sidebar', op: step }); await settled(); }
  assert.deepEqual([await text('project.json'), await text('photos.json')], imported);
  await states([...Object.values(copied), linked['far.jpg'], linked['b.gpx'], photoID], 'available');
  await until('the facts again', async () => { const now = await facts(); return added.every(id => now.includes(id)); });
  console.log('ok   Undo takes each import off the lists with its facts and leaves the copies; Redo brings all back');

  // The originals move.
  const moved = join(work, 'moved/deep'), menuItem = async title => { const { menu } = await tell({ cmd: 'assets', op: 'menu' }); return menu.includes(title); };
  await mkdir(moved, { recursive: true });
  for (const path of away) await rename(path, join(moved, basename(path)));
  await states([linked['far.jpg'], linked['farther.jpg'], linkedNote, linked['b.gpx']], 'missing');
  await tell({ cmd: 'assets', op: 'select', ids: [linked['far.jpg']] });
  assert.ok(await menuItem('Locate…') && await menuItem('Locate Folder…'));
  const before = await editing();
  answer = await tell({ cmd: 'source', op: 'locate', key: 'photo:' + linked['far.jpg'], path: join(moved, 'far.jpg') });
  assert.equal(answer.message, 'Located far.jpg.', JSON.stringify(answer));
  await settled();
  await states([linked['far.jpg']], 'available');
  assert.equal((await manifest('photos.json'))[linked['far.jpg']].path, join(moved, 'far.jpg'));
  answer = await tell({ cmd: 'source', op: 'locate', key: 'photo:' + linked['farther.jpg'], path: join(moved, 'day.md') });
  assert.ok(answer.error, 'a text is no photo');
  // One name twice, with the same bytes: the user has to say which.
  await mkdir(join(work, 'moved/twin'));
  await copyFile(join(moved, 'farther.jpg'), join(work, 'moved/twin/farther.jpg'));
  answer = await tell({ cmd: 'source', op: 'locate-folder', folder: join(work, 'moved') });
  assert.equal(answer.message, '2 assets located. Multiple matches need Locate… for: farther.jpg', JSON.stringify(answer));
  await rm(join(work, 'moved/twin'), { recursive: true });
  answer = await tell({ cmd: 'source', op: 'locate-folder', folder: join(work, 'moved') });
  assert.equal(answer.message, '1 asset located.');
  await settled();
  await states([linked['farther.jpg'], linkedNote, linked['b.gpx']], 'available');
  assert.equal((await editing()).undo, before.undo, 'no step of Undo');
  await tell({ cmd: 'sidebar', op: 'undo' });
  await settled();
  assert.equal((await manifest('photos.json'))[linked['far.jpg']].path, join(moved, 'far.jpg'), 'Undo takes back the import before, and not where the original is');
  await tell({ cmd: 'sidebar', op: 'redo' });
  await settled();
  assert.equal((await tell({ cmd: 'source', op: 'offered' })).retry, false, 'nothing is missing');
  console.log('ok   Locate… and Locate Folder… find the originals again, which is no step of Undo');

  // Only a parameter file is gone, and comes back.
  await rename(join(moved, 'b.gpx'), join(work, 'b.gpx'));
  await states([linked['b.gpx']], 'missing');
  const offered = async () => { const { retry, folder, locate } = await tell({ cmd: 'source', op: 'offered' }); return { retry, folder, locate }; };
  assert.deepEqual(await offered(), { retry: true, folder: true, locate: false }, 'another source is selected');
  await rename(join(work, 'b.gpx'), join(moved, 'b.gpx'));
  await tell({ cmd: 'source', op: 'retry' });
  await states([linked['b.gpx']], 'available');
  const { answered } = await tell({ cmd: 'photos' });
  assert.deepEqual(answered, {}, 'the service asked Photos for nothing');
  console.log('ok   Retry is there when only a parameter file is missing');
  await request({ cmd: 'quit' });
  await ended;
} catch (error) {
  console.log('FAIL ' + (error.stack ?? error) + '\n' + log.slice(-3000));
  process.exitCode = 1;
} finally {
  if (child?.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
  await rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
process.exit();
