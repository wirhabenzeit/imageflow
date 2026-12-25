// Sync of the app with `--swift-document`: two app processes as two Macs, each with its own state, a copy of one book and one folder as the remote. Sync is set up in Settings and
// started from File → Sync; edits then arrive on the other Mac without anybody asking, are held back while the user is typing there, and are joined with those made there. A book that is
// closed is sent what was edited last, opened with what came meanwhile, and synced without a window at a launch. Then the remote's disk goes away and comes back, and sync is stopped.
// Everything is in a temporary folder. The labels of the status bar are written down as they pass.
// Usage: npm run build && bash mac/build.sh && node mac/checks/sync.mjs [--pictures DIR]
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { cp, lstat, mkdir, mkdtemp, readdir, readFile, realpath, rename, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const executable = resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow');
const pictures = process.argv.includes('--pictures') ? resolve(process.argv[process.argv.indexOf('--pictures') + 1]) : undefined;
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-sync-')));
const remote = join(work, 'Shared');
await mkdir(remote);
if (pictures) await mkdir(pictures, { recursive: true });

let failed = 0;
const began = Date.now(), seconds = () => ((Date.now() - began) / 1000).toFixed(0).padStart(3) + ' s';
async function check(name, body) {
  try { await body(); console.log('ok   ' + seconds() + '  ' + name); }
  catch (error) {
    failed += 1;
    console.log('FAIL ' + seconds() + '  ' + name + '\n     ' + String(error.stack ?? error).split('\n').slice(0, 8).join('\n     '));
    // What follows needs it.
    throw new Error('Stopped after a failure');
  }
}
/** The apps look at the remote every 10 s here; one that is not in front otherwise does once a minute. */
async function until(what, read, limit = 130) {
  for (const end = Date.now() + limit * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + limit + ' s: ' + what);
    await sleep(100);
  }
}

const running = new Set();
class Mac {
  pending = new Map();
  next = 1;
  log = '';
  launches = 0;
  /** Each label once, in the order in which it was seen. */
  labels = [];
  constructor(name) {
    this.name = name;
    this.place = join(work, name);
    this.userData = join(this.place, 'user data');
    this.copies = join(this.place, 'copies');
    this.book = join(this.copies, 'books/Coast.imageflow');
  }
  async start(...books) {
    const place = join(this.place, 'app-' + ++this.launches);
    await mkdir(place, { recursive: true });
    await mkdir(this.userData, { recursive: true });
    await mkdir(this.copies, { recursive: true });
    this.child = spawn(executable, ['--work', place, '--node', process.execPath, '--service', resolve('mac/service/worker.mjs'), '--swift-document', '--user-data', this.userData,
      '--copies', this.copies, '--use-mock-keychain', '--disable-background-networking', ...books.flatMap(one => ['--book', one]), '-ApplePersistenceIgnoreState', 'YES'],
    { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_SYNC_POLL: '10', IMAGEFLOW_PREVIEW_CACHE: join(this.place, 'cache'), IMAGEFLOW_SERVICE_USER_DATA: join(this.place, 'user') }, stdio: ['pipe', 'ignore', 'pipe'] });
    running.add(this);
    this.ended = new Promise(done => this.child.on('exit', () => { running.delete(this); done(); }));
    createInterface({ input: this.child.stderr }).on('line', line => {
      this.log += line + '\n';
      if (!line.startsWith('TEST ')) return;
      const reply = JSON.parse(line.slice(5));
      this.pending.get(reply.id)?.(reply);
    });
  }
  request(command) {
    return new Promise((done, fail) => {
      const id = this.next++, timer = setTimeout(() => fail(new Error(this.name + ' does not answer ' + JSON.stringify(command) + '\n' + this.log.slice(-1500))), 60_000);
      this.pending.set(id, reply => { clearTimeout(timer); if (reply.error) fail(new Error(this.name + ': ' + reply.error)); else done(reply); });
      this.child.stdin.write(JSON.stringify({ ...command, id }) + '\n');
    });
  }
  async open() {
    const { answers } = await this.request({ cmd: 'open', paths: [this.book] });
    assert.equal(answers[0].opened, true, answers[0].error);
  }
  document() { return this.request({ cmd: 'state' }).then(({ documents }) => documents.find(one => one.book === 'Coast')); }
  async sync(click) {
    const now = await this.request({ cmd: 'sync', book: 'Coast', ...(click ? { click } : {}) });
    if (now.label && this.labels.at(-1) !== now.label) this.labels.push(now.label);
    return now;
  }
  shows(label, limit) { return until(this.name + ' shows “' + label + '”', async () => (await this.sync()).label === label, limit); }
  settings(more = {}) { return this.request({ cmd: 'syncSettings', ...more }); }
  menu(action) { return this.request({ cmd: 'action', book: 'Coast', action }); }
  offers(...actions) { return this.request({ cmd: 'validate', book: 'Coast', actions }).then(({ offers }) => actions.map(action => offers[action].enabled)); }
  /** Answers a sheet once it is there. */
  async answer(title, limit = 40) {
    await until('a sheet with ' + title, async () => (await this.document()).sheets.some(({ buttons }) => buttons.includes(title)), limit);
    await this.request({ cmd: 'press', title });
  }
  async startSyncing() {
    assert.deepEqual(await this.offers('syncNow:', 'startSyncing:', 'stopSyncing:'), [false, true, false]);
    await this.menu('startSyncing:');
    await this.answer('Trust and Sync');
    await this.shows('In sync');
  }
  heading(spread, value) { return this.request({ cmd: 'edit', book: 'Coast', operations: [{ op: 'set_parameter', scope: 'spread', spread, key: 'heading', value }] }); }
  async project() { return JSON.parse(await readFile(join(this.book, 'project.json'), 'utf8')); }
  /** The headings in the book folder. */
  async headings() { return Object.fromEntries((await this.project()).spreads.filter(one => one.params.heading !== undefined).map(one => [one.id, one.params.heading])); }
  has(spread, value, limit) { return until(this.name + ' has “' + value + '”', async () => (await this.sync().catch(() => {}), (await this.headings())[spread] === value), limit); }
  /** Until the page itself has the heading. It takes a change, or loads the whole book if the change comes while it is still loading. */
  draws(spread, value) {
    const script = 'window.imageflow ? window.imageflow.currentProject().then(one => JSON.stringify(one.value.project)) : null';
    return until(this.name + '’s page has “' + value + '”', async () => {
      const { result } = await this.request({ cmd: 'window', book: 'Coast', command: { cmd: 'eval', script } }).catch(() => ({}));
      let project = result ? JSON.parse(result) : null;
      if (typeof project === 'string') project = JSON.parse(project);
      return project?.spreads.find(one => one.id === spread).params.heading === value;
    }, 60);
  }
  async close() {
    await this.request({ cmd: 'close', book: 'Coast' });
    await until(this.name + ' has closed the book', async () => !(await this.document()), 40);
  }
  async quit() {
    await this.request({ cmd: 'quit' });
    await Promise.race([this.ended, sleep(40_000).then(() => { throw new Error(this.name + ' did not quit'); })]);
  }
}
const exists = path => lstat(path).then(() => true, () => false);
/** The versions of the book that the remote has. */
async function versions() {
  const names = await readdir(remote, { recursive: true }).catch(() => []);
  return names.filter(name => /\/snapshots\/[^/]+\.json$/.test(name)).length;
}

const studio = new Mac('Studio'), laptop = new Mac('Laptop');
try {
  await cp('sample/starter', studio.book, { recursive: true });
  await cp('sample/shared/photos', join(studio.book, 'photos'), { recursive: true });
  // The second one needs no book yet. The first start after a build takes long.
  await Promise.all([studio.start(studio.book), laptop.start()]);
  await until('the book is open', async () => (await studio.document())?.page, 90);

  await check('off until it is set up: nothing in the window, and the menu offers nothing', async () => {
    assert.deepEqual((await studio.settings()).chosen, ['Off']);
    assert.equal((await studio.sync()).label, null);
    assert.deepEqual(await studio.offers('syncNow:', 'startSyncing:', 'stopSyncing:', 'downloadOriginals:'), [false, false, false, false]);
    assert.equal(await exists(join(studio.userData, 'native-settings.json')), false);
  });
  await check('a folder is chosen in Settings, and kept', async () => {
    // Inside a book: refused.
    const { sheets } = await studio.settings({ choose: 'Folder', folder: join(studio.book, 'photos') }).then(() => until('the message', async () => { const now = await studio.settings(); return now.sheets.length === 1 && now; }, 20));
    assert.ok(sheets[0].some(text => text.includes('inside a book')), sheets[0].join('|'));
    await studio.request({ cmd: 'press', title: 'OK' });
    for (const mac of [studio, laptop]) {
      await mac.settings({ choose: 'Folder', folder: remote });
      const now = await until('the folder is the storage', async () => { const now = await mac.settings(); return now.place === 'Shared' && now; }, 20);
      assert.deepEqual(now.chosen, ['Folder']);
      assert.ok(!now.enabled.includes('iCloud'), 'this build is not entitled to iCloud');
      const { sync, ...others } = JSON.parse(await readFile(join(mac.userData, 'native-settings.json'), 'utf8'));
      // The system has two names for its temporary folder.
      assert.deepEqual([sync.kind, await realpath(sync.path), others], ['folder', remote, {}]);
    }
    if (pictures) await studio.settings({ path: join(pictures, 'settings.png') });
    assert.equal(await versions(), 0, 'no book syncs by itself');
  });
  await check('Start Syncing asks to trust the book, and sends it', async () => {
    await studio.startSyncing();
    assert.ok(await versions() >= 1);
    assert.deepEqual(await studio.offers('syncNow:', 'startSyncing:', 'stopSyncing:'), [true, false, true]);
    assert.equal((await studio.sync()).shown, 'In sync');
    if (pictures) await studio.request({ cmd: 'sync', book: 'Coast', path: join(pictures, 'in-sync.png') });
  });
  await check('the copy on the other Mac is asked about, and joins', async () => {
    await cp(studio.book, laptop.book, { recursive: true });
    await laptop.open();
    await laptop.answer('Same Book', 90);
    await until('it can start', async () => (await laptop.offers('startSyncing:'))[0], 30);
    await laptop.startSyncing();
    assert.equal((await laptop.project()).bookId, (await studio.project()).bookId);
  });

  await check('an edit arrives on the other Mac without anybody asking, in its folder and its window', async () => {
    await studio.heading('coast', 'From the studio');
    await laptop.has('coast', 'From the studio');
    await laptop.draws('coast', 'From the studio');
    await laptop.shows('In sync');
    // Taken in, it is no step of Undo.
    assert.equal((await laptop.request({ cmd: 'editing', book: 'Coast' })).undo, null);
  });
  await check('what arrives while the user is typing waits, and is joined with edits of another spread', async () => {
    // Some seconds after a change the book is checked, which enters what a field has. After that it stays open.
    await until('a field stays open', async () => {
      await laptop.request({ cmd: 'type', book: 'Coast', text: '' });
      for (const end = Date.now() + 8000; Date.now() < end; await sleep(200)) if (!(await laptop.sync()).holds) return false;
      return true;
    }, 40);
    await laptop.request({ cmd: 'type', book: 'Coast', text: 'a word' });
    await studio.heading('coast', 'Changed in the studio');
    // By itself, it looks at the folder, gets the version, and waits with it. That is said after some seconds, and the user can ask again.
    await laptop.shows('Changes waiting');
    assert.deepEqual(await laptop.offers('syncNow:'), [true]);
    for (const end = Date.now() + 3000; Date.now() < end; await sleep(200)) assert.equal((await laptop.headings()).coast, 'From the studio');
    assert.equal((await laptop.sync()).holds, true);
    // Then the version has to be joined once more, with this.
    await laptop.heading('title', 'Changed on the laptop');
    assert.equal((await laptop.headings()).coast, 'From the studio');
    assert.equal((await laptop.request({ cmd: 'typed', book: 'Coast' })).text, 'a word');
    await laptop.request({ cmd: 'endTyping', book: 'Coast' });
    await Promise.all([laptop.has('coast', 'Changed in the studio'), studio.has('title', 'Changed on the laptop')]);
    assert.equal((await laptop.headings()).title, 'Changed on the laptop');
    await Promise.all([laptop.shows('In sync'), studio.shows('In sync')]);
    assert.deepEqual((await studio.project()).spreads, (await laptop.project()).spreads);
  });
  await check('a field that only has the focus does not hold it back for long', async () => {
    await laptop.request({ cmd: 'type', book: 'Coast', text: '' });
    await studio.heading('coast', 'Past an idle field');
    await laptop.has('coast', 'Past an idle field');
    await laptop.shows('In sync');
    await studio.heading('coast', 'Changed in the studio');
    await laptop.has('coast', 'Changed in the studio');
    await laptop.shows('In sync');
  });

  await check('closing sends the last edit; the next opening has what came meanwhile', async () => {
    const before = await versions();
    await laptop.heading('title', 'The last edit');
    await laptop.close();
    assert.ok(await versions() > before, 'it was sent as the book closed');
    await studio.has('title', 'The last edit');
    await studio.heading('coast', 'While it was closed');
    await studio.shows('Changes to sync', 20).catch(() => {});
    await studio.sync(true);
    await until('it is sent', async () => (await studio.sync()).label === 'In sync' && await versions() > before + 1);
    await laptop.open();
    await laptop.has('coast', 'While it was closed');
    assert.equal((await laptop.headings()).title, 'The last edit');
    await laptop.shows('In sync');
  });
  await check('a launch syncs the books that sync, without a window', async () => {
    assert.deepEqual(JSON.parse(await readFile(join(laptop.userData, 'native-settings.json'), 'utf8')).syncedBooks, [laptop.book]);
    await laptop.quit();
    const before = await versions();
    await studio.heading('coast', 'While it was not running');
    await studio.sync(true);
    await until('it is sent', async () => (await studio.sync()).label === 'In sync' && await versions() > before);
    await laptop.start();
    await until('it arrives', async () => (await laptop.headings()).coast === 'While it was not running', 60);
    assert.equal(await laptop.document(), undefined);
    await laptop.open();
    await laptop.shows('In sync');
    assert.equal((await laptop.headings()).coast, 'While it was not running');
  });

  await check('a folder that is away is said, not made anew, and found again', async () => {
    await rename(remote, remote + ' away');
    await studio.sync(true);
    await studio.shows('Sync unavailable', 30);
    assert.match((await studio.sync()).detail, /The sync folder “Shared” is not available\. Connect its drive/);
    if (pictures) await studio.request({ cmd: 'sync', book: 'Coast', path: join(pictures, 'unavailable.png') });
    await laptop.sync(true);
    await laptop.shows('Sync unavailable', 30);
    assert.equal(await exists(remote), false);
    await rename(remote + ' away', remote);
    for (const mac of [studio, laptop]) { await mac.sync(true); await mac.shows('In sync', 30); }
  });
  await check('a book that is stopped gets and sends nothing; with sync off neither does any other', async () => {
    await laptop.menu('stopSyncing:');
    await laptop.answer('Stop Syncing');
    await until('nothing is shown', async () => (await laptop.sync()).label === null, 30);
    await studio.settings({ choose: 'Off' });
    await until('nothing is shown', async () => (await studio.sync()).label === null, 30);
    const before = await versions(), had = (await laptop.headings()).coast;
    await studio.heading('coast', 'Not sent');
    await laptop.heading('title', 'Not sent either');
    // Longer than an edit waits to be sent.
    await sleep(14_000);
    assert.equal(await versions(), before);
    assert.equal((await laptop.headings()).coast, had);
    assert.equal(JSON.parse(await readFile(join(studio.userData, 'native-settings.json'), 'utf8')).sync, undefined);
    // Both can go on from there.
    await studio.settings({ choose: 'Folder', folder: remote });
    await until('it is sent', async () => (await studio.sync()).label === 'In sync' && await versions() > before, 60);
    await laptop.menu('startSyncing:');
    await laptop.answer('Trust and Sync');
    await laptop.has('coast', 'Not sent', 60);
    await studio.has('title', 'Not sent either', 60);
  });
  await check('the status passed through its states, and the version has a cover', async () => {
    const seen = new Set([...studio.labels, ...laptop.labels]);
    for (const label of ['Syncing…', 'In sync', 'Changes waiting', 'Changes to sync', 'Sync unavailable']) assert.ok(seen.has(label), label + ' was not seen: ' + [...seen]);
    assert.ok((await until('the cover is drawn', async () => { const now = await studio.sync(); return now.cover && now; }, 60)).cover > 1000);
    const covers = (await readdir(remote, { recursive: true })).filter(name => /\/covers\/[^/]+\.jpg$/.test(name));
    assert.ok(covers.length > 0, 'a cover was sent');
    if (pictures) await cp(join(remote, covers[0]), join(pictures, 'cover.jpg'));
  });
  await check('both quit', () => Promise.all([studio.quit(), laptop.quit()]));
} catch (error) {
  if (!failed) { failed += 1; console.log('FAIL ' + (error.stack ?? error)); }
} finally {
  for (const mac of running) { mac.child.kill('SIGKILL'); await mac.ended; }
  console.log('Labels: Studio ' + studio.labels.join(' → ') + '\n        Laptop ' + laptop.labels.join(' → '));
  if (failed) {
    const file = join(tmpdir(), 'imageflow-sync.log');
    await writeFile(file, [studio, laptop].map(mac => '== ' + mac.name + '\n' + mac.log).join('\n'));
    console.log('The apps’ messages: ' + file);
  }
  await rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
process.exit(failed ? 1 : 0);
