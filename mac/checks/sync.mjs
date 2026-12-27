// Sync of the app: two app processes as two Macs, each with its own state, a copy of one book and one folder as the remote. Sync is set up in Settings and
// started from File → Sync; edits then arrive on the other Mac without anybody asking, are held back while the user is typing there, and are joined with those made there. A book that is
// closed is sent what was edited last, opened with what came meanwhile, and synced without a window at a launch. Then the remote's disk goes away and comes back, and sync is stopped.
// The template library syncs through the same folder: a template arrives without the trust it has on the other Mac, waits when the storage is another one, and goes to the Trash.
// Conflicts are decided in each of the ways the sheet has; the book is deleted from the storage, kept, synced anew and downloaded in Synced Books; one that a sync left unfinished is opened.
// An agent on one of the Macs, the real MCP client over the helper of the built app, decides conflicts.
// Everything is in a temporary folder; no configuration of an agent is read or written. The labels of the status bar are written down as they pass.
// Usage: npm run build && bash mac/build.sh && node mac/checks/sync.mjs [--pictures DIR]
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { cp, lstat, mkdir, mkdtemp, readdir, readFile, realpath, rename, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { Client } from '@modelcontextprotocol/client';
import { StdioClientTransport } from '@modelcontextprotocol/client/stdio';

const contents = resolve('.build/mac/ImageFlow.app/Contents'), executable = join(contents, 'MacOS/ImageFlow'), helper = join(contents, 'Helpers/imageflow-mcp');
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
    this.child = spawn(executable, ['--work', place, '--user-data', this.userData,
      '--copies', this.copies, '--use-mock-keychain', '--disable-background-networking', ...books.flatMap(one => ['--book', one]), '-ApplePersistenceIgnoreState', 'YES'],
    { env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_SYNC_POLL: '10', IMAGEFLOW_PREVIEW_CACHE: join(this.place, 'cache'), IMAGEFLOW_USER_DATA: join(this.place, 'user') }, stdio: ['pipe', 'ignore', 'pipe'] });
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
  /** Some seconds after a change the book is checked, which enters what a field has. After that it stays open. */
  async types(text) {
    await until('a field stays open', async () => {
      await this.request({ cmd: 'type', book: 'Coast', text: '' });
      for (const end = Date.now() + 8000; Date.now() < end; await sleep(200)) if (!(await this.sync()).holds) return false;
      return true;
    }, 40);
    await this.request({ cmd: 'type', book: 'Coast', text });
  }
  /** Changes something and sends it at once. */
  async sends(...headings) {
    const before = await versions();
    for (const [spread, value] of headings) await this.heading(spread, value);
    await this.sync(true);
    await until(this.name + ' has sent it', async () => (await this.sync()).label === 'In sync' && await versions() > before);
  }
  /** Changes what the other Mac has changed, too, and opens the sheet that asks about it. */
  async conflict(count, ...headings) {
    for (const [spread, value] of headings) await this.heading(spread, value);
    await this.sync(true);
    await this.shows('Changed on two Macs');
    await until('the sheet for conflicts', async () => {
      if ((await this.document()).sheets.length) return true;
      await this.sync(true);
      return false;
    }, 40);
    const sheet = await this.sheet();
    assert.equal(sheet.texts[0], count === 1 ? 'Resolve sync conflict' : 'Resolve ' + count + ' sync conflicts');
    return sheet;
  }
  sheet(path) { return this.request({ cmd: 'sheet', book: 'Coast', ...(path ? { path } : {}) }); }
  books(more = {}) { return this.request({ cmd: 'syncedBooks', ...more }); }
  /** The row that fits, once Synced Books lists it. */
  listed(what, fits, limit = 60) { return until(this.name + ' lists ' + what, async () => (await this.books({ look: true })).rows.find(fits), limit); }
  /** Answers a sheet of Synced Books. */
  async answerInList(text, title) {
    const sheet = await until('the question', async () => (await this.books()).sheets[0], 40);
    assert.match(sheet.join(' '), text);
    await this.request({ cmd: 'press', title });
  }
  templates(more = {}) { return this.request({ cmd: 'templates', ...more }); }
  /** Once the library has this version. */
  template(id, version) { return until(this.name + ' has ' + id + ' ' + version, async () => (await this.templates()).templates.find(one => one.id === id && one.version === version), 60); }
  async imports(folder) {
    await until('the templates are read', async () => (await this.templates()).templates.length >= 3, 90);
    await this.templates({ import: [folder] });
    await until('asked about the import', async () => (await this.templates()).sheets, 60);
    await this.request({ cmd: 'press', title: 'Import' });
    await until('imported', async () => !(await this.templates()).isBusy, 30);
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
/** An agent on this Mac. Its tools answer with what they return, or with `{ error }`. */
async function agentOn(mac) {
  assert.equal((await mac.request({ cmd: 'agents', on: true })).on, true);
  const connection = join(mac.userData, 'mcp-connection.json');
  await until('the app listens', () => exists(connection), 20);
  const client = new Client({ name: 'Check agent', version: '1.0.0' });
  await client.connect(new StdioClientTransport({ command: helper, args: ['--connection', connection], env: { PATH: process.env.PATH, HOME: work }, stderr: 'ignore' }));
  const call = async (name, args = {}) => (await client.callTool({ name, arguments: args })).structuredContent;
  /** The book as `list_books` has it now. */
  const book = async () => (await call('list_books')).projects.find(one => one.folder === mac.book);
  const resolveConflicts = async (args = {}) => call('resolve_sync_conflicts', { project: (await book()).project, ...args });
  return { client, call, book, resolve: resolveConflicts };
}
const exists = path => lstat(path).then(() => true, () => false);
/** The versions of the book that the remote has. */
async function versions() {
  const names = await readdir(remote, { recursive: true }).catch(() => []);
  return names.filter(name => /\/snapshots\/[^/]+\.json$/.test(name)).length;
}

const studio = new Mac('Studio'), laptop = new Mac('Laptop');
let agent;
try {
  await cp('sample/starter', studio.book, { recursive: true });
  await cp('sample/shared/photos', join(studio.book, 'photos'), { recursive: true });
  // The second one needs no book yet. The first start after a build takes long.
  await Promise.all([studio.start(studio.book), laptop.start()]);
  await until('the book is open', async () => (await studio.document())?.page, 90);

  await check('off until it is set up: nothing in the window, and the menu offers nothing', async () => {
    const { chosen, enabled } = await studio.settings();
    // Both options are on, and wait for a storage.
    assert.deepEqual(chosen, ['Off', 'Sync automatically', 'Keep originals on this Mac']);
    assert.ok(!enabled.includes('Sync automatically') && !enabled.includes('Manage Synced Books…'), enabled.join('|'));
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
      assert.deepEqual(now.chosen, ['Folder', 'Sync automatically', 'Keep originals on this Mac']);
      assert.ok(!now.enabled.includes('iCloud'), 'this build is not entitled to iCloud');
      const { sync, ...others } = JSON.parse(await readFile(join(mac.userData, 'native-settings.json'), 'utf8'));
      // The system has two names for its temporary folder.
      assert.deepEqual([sync.kind, await realpath(sync.path), others], ['folder', remote, {}]);
    }
    if (pictures) await studio.settings({ path: join(pictures, 'settings.png') });
    assert.equal(await versions(), 0, 'no book syncs by itself');
  });
  const source = join(work, 'Mapped'), site = 'https://tiles.example', code = await readFile('sample/typography/template/index.tsx', 'utf8');
  const version = async (number, label) => {
    await cp('sample/typography/template', source, { recursive: true });
    await writeFile(join(source, 'index.tsx'), code.replace(/version: '[^']+',/, `version: '${number}',`).replace("id: 'imageflow-typography',", `id: 'mapped', network: ['${site}'],`).replace("label: 'Typography',", `label: '${label}',`));
  };
  await check('a template that is imported on one Mac arrives on the other, which still asks before it may reach its sites', async () => {
    await version('7.0.0', 'Mapped');
    await studio.imports(source);
    await studio.templates({ allow: true, template: 'mapped' });
    const its = await laptop.template('mapped', '7.0.0');
    assert.deepEqual([its.network, (await laptop.templates()).trusted.includes('mapped'), await exists(join(laptop.userData, 'template-trust.json'))], [[site], false, false]);
    assert.ok((await studio.templates()).trusted.includes('mapped'));
    for (const mac of [studio, laptop]) assert.ok((await mac.settings()).texts.includes('Templates: Up to date'), (await mac.settings()).texts.join('|'));
    await version('7.1.0', 'Mapped anew');
    await laptop.imports(source);
    await studio.template('mapped', '7.1.0');
    assert.ok(!(await studio.templates()).trusted.includes('mapped'), 'what was allowed was allowed the other version');
    assert.equal((await readdir(join(studio.userData, 'Trash'))).length, 1, 'the version before is in the Trash');
    assert.match((await readdir(join(studio.userData, 'Trash')))[0], /^Mapped 7\.0\.0/);
    assert.ok((await studio.templates()).sync.some(text => text.includes('was changed on another Mac')));
    await studio.templates({ answer: 'OK' });
  });
  await check('the templates wait when the storage is another one, until the user has them synced there', async () => {
    await rename(remote, remote + ' before');
    await mkdir(remote);
    const paused = mac => until(mac.name + ' has paused', async () => (await mac.templates()).sync.some(text => text.startsWith('Template sync is paused')), 60);
    for (const mac of [studio, laptop]) await paused(mac);
    assert.deepEqual(await readdir(remote), [], 'nothing was written there');
    if (pictures) { await studio.templates({ path: join(pictures, 'templates-paused.png') }); await studio.settings({ path: join(pictures, 'settings-paused.png') }); }
    // The other Mac has another version by now, and nothing in common with this storage.
    await laptop.templates({ answer: 'Sync Templates Here' });
    await until('it is sent', async () => (await readdir(join(remote, 'templates/archives')).catch(() => [])).length === 1, 30);
    await version('7.2.0', 'Mapped otherwise');
    await studio.imports(source);
    await studio.settings({ choose: 'Sync Templates Here' });
    await until('the user is asked', async () => (await studio.templates()).sync.some(text => text.includes('differs from the one on your other Macs')), 30);
    assert.ok((await studio.settings()).texts.some(text => text.includes('Choose in Window → Templates')));
    assert.equal((await readdir(join(remote, 'templates/archives'))).length, 1);
    if (pictures) await studio.settings({ path: join(pictures, 'settings-asked.png') });
    await studio.templates({ answer: 'Use the Other' });
    await until('the other one', async () => (await studio.templates()).templates.find(one => one.id === 'mapped').label === 'Mapped anew', 30);
    assert.ok((await studio.templates()).sync.some(text => text.includes('was changed on another Mac')));
    await studio.templates({ answer: 'OK' });
    for (const mac of [studio, laptop]) await until('it goes on', async () => !(await mac.templates()).sync.length && (await mac.settings()).texts.includes('Templates: Up to date'), 30);
    // Removed on one Mac, it goes to the Trash on the other.
    await studio.templates({ action: 'Move to Trash', template: 'mapped' });
    await studio.request({ cmd: 'press', title: 'Move to Trash' });
    await until('it is gone', async () => !(await laptop.templates()).templates.some(one => one.id === 'mapped'), 60);
    assert.equal((await readdir(join(laptop.userData, 'Trash'))).length, 2);
    for (const mac of [studio, laptop]) assert.equal((await mac.templates()).templates.length, 3);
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
    await laptop.types('a word');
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

  await check('Sync automatically can be turned off', async () => {
    await laptop.settings({ choose: 'Sync automatically' });
    assert.ok(!(await laptop.settings()).chosen.includes('Sync automatically'));
    await studio.sends(['coast', 'One of the studio'], ['title', 'Two of the studio']);
    assert.equal((await laptop.headings()).coast, 'While it was not running');
  });
  await check('a conflict is decided one by one', async () => {
    const { texts, buttons } = await laptop.conflict(2, ['coast', 'One of the laptop'], ['title', 'Two of the laptop']);
    assert.ok(texts.some(text => text.includes('Non-conflicting edits from both Macs merge automatically.')), texts.join('|'));
    // The sheets are named as the sidebar does, not by their ids.
    assert.ok(texts.filter(text => /^Pages? \d.* → ./.test(text)).length === 2 && !texts.some(text => /“(coast|title)”|→ heading/.test(text)), texts.join('|'));
    if (pictures) await laptop.sheet(join(pictures, 'conflicts.png'));
    const side = (whose, value) => buttons.find(title => title.startsWith(whose + ': ') && title.includes(value));
    await laptop.request({ cmd: 'press', title: side('This Mac', 'One of the laptop') });
    await laptop.request({ cmd: 'press', title: side('Other Mac', 'Two of the studio') });
    const { chosen } = await laptop.sheet();
    assert.ok(chosen.includes(side('This Mac', 'One of the laptop')) && chosen.includes(side('Other Mac', 'Two of the studio')) && !chosen.some(title => title.includes('Everywhere')), chosen.join('|'));
    await laptop.request({ cmd: 'press', title: 'Merge & Sync' });
    await laptop.shows('In sync');
    for (const mac of [laptop, studio]) { await mac.has('coast', 'One of the laptop'); await mac.has('title', 'Two of the studio'); }
    await studio.draws('coast', 'One of the laptop');
  });
  await check('both versions are kept, this Mac’s as a book of its own', async () => {
    await studio.sends(['coast', 'Five of the studio']);
    await laptop.conflict(1, ['coast', 'Five of the laptop']);
    await laptop.request({ cmd: 'press', title: 'Keep Both' });
    await laptop.has('coast', 'Five of the studio');
    await laptop.shows('In sync');
    const copies = (await readdir(join(laptop.copies, 'books'))).filter(name => name.includes('(Conflict'));
    assert.equal(copies.length, 1);
    const copy = JSON.parse(await readFile(join(laptop.copies, 'books', copies[0], 'project.json'), 'utf8'));
    assert.equal(copy.spreads.find(one => one.id === 'coast').params.heading, 'Five of the laptop');
    assert.notEqual(copy.bookId, (await laptop.project()).bookId);
    assert.ok((await laptop.sync()).detail.includes(copies[0]));
  });

  await check('an agent decides conflicts that it was shown, but not while the user is asked', async () => {
    agent = await agentOn(laptop);
    assert.deepEqual([(await agent.book()).sync.state, (await agent.book()).sync.automatic], ['in-sync', false]);
    await studio.sends(['coast', 'Six of the studio'], ['title', 'Seven of the studio']);
    await laptop.conflict(2, ['coast', 'Six of the laptop'], ['title', 'Seven of the laptop']);
    const { sync } = await agent.book();
    assert.equal(sync.state, 'diverged');
    assert.match(sync.detail, /^Conflicting edits: /);
    assert.equal(sync.conflicts.length, 2);
    const summary = await agent.call('inspect_book', { project: (await agent.book()).project, view: 'summary' });
    assert.deepEqual(summary.sync, sync);
    // The sheet is open.
    assert.equal((await agent.resolve({ dryRun: false })).error.code, 'EDIT_IN_PROGRESS');
    const shown = await agent.resolve({ dryRun: true });
    assert.deepEqual([shown.action, shown.dryRun, shown.canMerge, shown.conflicts.length], ['preview', true, true, 2]);
    await laptop.request({ cmd: 'press', title: 'Cancel' });
    await until('the sheet is closed', async () => !(await laptop.document()).sheets.length, 20);
    assert.equal((await laptop.headings()).coast, 'Six of the laptop');
    const mine = shown.conflicts.find(one => one.localSummary.includes('Six of the laptop'));
    const merged = await agent.resolve({ dryRun: false, defaultSide: 'remote', choices: { [mine.id]: 'local' } });
    assert.deepEqual([merged.action, merged.changed, merged.pushed?.length, merged.sync?.state], ['merged', true, 1, 'in-sync'], JSON.stringify(merged));
    assert.deepEqual(merged.conflicts.map(one => one.winner).toSorted(), ['local', 'remote']);
    assert.match((await laptop.request({ cmd: 'editing', book: 'Coast' })).status, /^An agent has resolved the conflicts of this book\./);
    for (const mac of [laptop, studio]) { await mac.has('coast', 'Six of the laptop'); await mac.has('title', 'Seven of the studio'); }
    await studio.draws('coast', 'Six of the laptop');
    await laptop.draws('title', 'Seven of the studio');
    assert.equal((await laptop.document()).sheets.length, 0);
    await agent.client.close();
    await laptop.settings({ choose: 'Sync automatically' });
    await laptop.shows('In sync');
  });

  const bookId = (await studio.project()).bookId;
  await check('Synced Books lists the book, and deletes it from the storage after a warning', async () => {
    const row = await studio.listed('the book', one => one.id === bookId);
    assert.deepEqual([row.place, row.status, row.isOn], ['On this Mac', 'Up to date', true]);
    await until('the sizes', async () => /in “Shared”/.test((await studio.books()).storage), 30);
    if (pictures) await studio.books({ path: join(pictures, 'synced-books.png') });
    await studio.books({ action: 'Delete from Sync…', row: bookId });
    await studio.answerInList(/every Mac stops syncing it\. The copy on this Mac stays where it is\. This Mac has the latest version and all its originals\./, 'Cancel');
    await until('the question is gone', async () => !(await studio.books()).sheets.length, 20);
    assert.ok(await versions() > 0);
    await studio.books({ action: 'Delete from Sync…', row: bookId });
    await studio.answerInList(/Delete “.*” from sync\?/, 'Delete from Sync');
    await until('it is gone from the storage', async () => await versions() === 0, 40);
    await until('nothing is shown', async () => (await studio.sync()).label === null, 30);
    assert.ok(await exists(join(studio.book, 'project.json')));
  });
  await check('there is nothing to clean up in what was just written', async () => {
    await studio.books({ cleanUp: true });
    await until('the answer', async () => /^There is nothing to clean up\./.test((await studio.books()).storage), 60);
  });
  await check('the other Mac keeps the book, and then syncs it again as another one', async () => {
    await laptop.shows('Removed from sync');
    await laptop.sync(true);
    await laptop.answer('Keep Here Only');
    await until('nothing is shown', async () => (await laptop.sync()).label === null, 30);
    assert.equal((await laptop.project()).bookId, bookId);
    // The user trusts its template already, and is not asked again.
    await laptop.menu('startSyncing:');
    await laptop.shows('Removed from sync');
    await laptop.sync(true);
    await laptop.answer('Sync Again');
    await laptop.shows('In sync');
    assert.notEqual((await laptop.project()).bookId, bookId);
    assert.equal(await versions(), 1);
  });
  await check('a book that only the storage has is downloaded from the list', async () => {
    // Not among the copies, whose state the app keeps apart from that of all other books. The name is the one that the commands know the book by.
    const id = (await laptop.project()).bookId, place = join(studio.place, 'Downloads/Coast.imageflow');
    await mkdir(dirname(place));
    const row = await studio.listed('the new book', one => one.id === id);
    assert.deepEqual([row.place, row.isOn, row.actions], ['Only in “Shared”', null, ['Download…', 'Delete from Sync…']]);
    if (pictures) await studio.books({ path: join(pictures, 'only-in-storage.png') });
    await studio.books({ action: 'Download…', row: id, place });
    await until('the book is there', async () => await exists(join(place, 'project.json')), 60);
    const made = JSON.parse(await readFile(join(place, 'project.json'), 'utf8'));
    assert.deepEqual([made.bookId, made.spreads.map(one => [one.id, one.params.heading])], [id, (await laptop.project()).spreads.map(one => [one.id, one.params.heading])]);
    assert.equal((await studio.listed('it here', one => one.id === id && one.place === 'On this Mac')).isOn, true);
    // The Studio goes on with its own copy, as a book of its own again.
    await studio.books({ action: 'Stop Syncing on This Mac…', row: id });
    await studio.answerInList(/Stop syncing/, 'Stop Syncing');
    await studio.listed('it as stopped', one => one.id === id && one.isOn === false);
  });
  await check('both sync one book again', async () => {
    // The Studio opens what it has downloaded; what it had is another book by now.
    await studio.close();
    studio.book = join(studio.place, 'Downloads/Coast.imageflow');
    await studio.open();
    await until('Start Syncing is offered', async () => (await studio.offers('startSyncing:'))[0], 30);
    await studio.menu('startSyncing:');
    await studio.shows('In sync');
    await studio.sends(['coast', 'While it was not running']);
    await laptop.has('coast', 'While it was not running');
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
  await check('a book that a sync left unfinished asks what to do, and opens as a copy or once it is whole', async () => {
    const half = join(laptop.copies, 'books/Half.imageflow'), copy = join(laptop.copies, 'books/Rescued.imageflow'), sign = join(half, '.imageflow-sync-unfinished.json');
    const alert = () => until('the question', async () => (await laptop.request({ cmd: 'state' })).alert, 40);
    const opened = path => until(path + ' is open', async () => (await laptop.request({ cmd: 'state' })).documents.find(one => one.path === path), 60);
    await cp('sample/starter', half, { recursive: true });
    // What a Mac leaves in a folder while it puts a version in place; this one was cut off, and that Mac is not this one.
    await writeFile(sign, '{}');
    await laptop.request({ cmd: 'open', paths: [half], wait: false });
    const { texts, buttons } = await alert();
    assert.ok(texts.some(text => text.includes('“Half” cannot be opened: a sync of it was not finished.')), texts.join('|'));
    assert.deepEqual(buttons.toSorted(), ['Cancel', 'Open a Copy…', 'Try Again']);
    await laptop.request({ cmd: 'copyPlace', path: copy });
    await laptop.request({ cmd: 'press', title: 'Open a Copy…' });
    await opened(copy);
    assert.ok(await exists(sign), 'the book itself stays as it is');
    await laptop.request({ cmd: 'open', paths: [half], wait: false });
    await alert();
    await rm(sign);
    await laptop.request({ cmd: 'press', title: 'Try Again' });
    await opened(half);
  });
  await check('both quit', () => Promise.all([studio.quit(), laptop.quit()]));
} catch (error) {
  if (!failed) { failed += 1; console.log('FAIL ' + (error.stack ?? error)); }
} finally {
  await agent?.client.close().catch(() => {});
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
