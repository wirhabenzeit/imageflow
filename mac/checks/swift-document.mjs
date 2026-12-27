// Runs the app on copies of the starter book: edits from the window's
// controls and the page (swift-document-edits.mjs), the layout picker and the Inspector (swift-panels.mjs), what the sheets are called (swift-names.mjs), the template (swift-template.mjs), opening (launch argument, `open -a`, the same book twice), the dot, saving, Undo, also in a text field, printing, books that 1.0 has open, menu commands, moving, other programs, closing with each answer when a save fails, and quitting with two books.
// AppKit may never open, save, copy or revert a book itself: what it tries is refused and noted, and there must be no such note.
// Usage: npm run build && bash mac/build.sh && node mac/checks/swift-document.mjs [--book PATH] [--only edits|panels|names|template|documents] [--step WORDS]
// It opens windows; a locked screen is enough. --book uses copies of that book instead of the starter.
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { once } from 'node:events';
import { constants, createWriteStream, existsSync } from 'node:fs';
import { chmod, cp, mkdir, mkdtemp, readFile, readdir, realpath, rename, rm, stat, symlink, writeFile } from 'node:fs/promises';
import { homedir, tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { build } from 'esbuild';
import { checkEdits, checkEmptyBook } from './swift-document-edits.mjs';
import { checkNames } from './swift-names.mjs';
import { checkPanels } from './swift-panels.mjs';
import { checkTemplate } from './swift-template.mjs';

const source = process.argv.includes('--book') ? resolve(process.argv[process.argv.indexOf('--book') + 1]) : resolve('sample/starter');
/** Only the steps with these words in their names (`a|b` for several), and the first of all, while one is being written. */
const step = process.argv.includes('--step') ? process.argv[process.argv.indexOf('--step') + 1].split('|') : undefined;
/** `edits`, `panels` (with `names`), `names`, `template` or `documents`: only that part. */
const only = process.argv.includes('--only') ? process.argv[process.argv.indexOf('--only') + 1] : undefined;
const bundle = resolve('.build/mac/ImageFlow.app');
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-swift-document-')));
const copies = join(work, 'copies'), userData = join(work, 'home/Library/Application Support/ImageFlow');
await mkdir(join(copies, 'books'), { recursive: true });
// `open` brings the app to the front unless it is told not to (QuietChecks.swift).
const background = process.env.IMAGEFLOW_VISIBLE === '1' ? [] : ['-g'];
const environment = { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_USER_DATA: join(work, 'user') };
const reports = async () => (await readdir(join(homedir(), 'Library/Logs/DiagnosticReports')).catch(() => [])).filter(name => name.startsWith('ImageFlow'));
const reportsBefore = new Set(await reports());

let passed = 0, apps = 0;
const failures = [];
async function check(name, body) {
  if (step && !step.some(words => name.includes(words)) && !name.startsWith('edits: the window shows')) return;
  const began = Date.now();
  try { await body(); passed += 1; console.log('ok   ' + name + ' (' + ((Date.now() - began) / 1000).toFixed(1) + ' s)'); }
  catch (error) { failures.push(name); console.log('FAIL ' + name + '\n     ' + String(error.stack ?? error).split('\n').slice(0, 6).join('\n     ')); }
}
async function until(what, read, seconds = 15, pause = 50) {
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what);
    await sleep(pause);
  }
}
const alive = pid => { try { process.kill(pid, 0); return true; } catch { return false; } };

async function copyOf(name, from = source) {
  const folder = join(copies, 'books', name + '.imageflow');
  await rm(folder, { recursive: true, force: true });
  await cp(from, folder, { recursive: true, mode: constants.COPYFILE_FICLONE, filter: path => basename(path) !== 'node_modules' });
  await mkdir(join(folder, 'texts'), { recursive: true });
  // The starters of the repository share their photos.
  if (from === resolve('sample/starter')) await cp(resolve('sample/shared/photos'), join(folder, 'photos'), { recursive: true });
  return folder;
}
const has = async (folder, line) => JSON.parse(await readFile(join(folder, 'project.json'), 'utf8')).title.includes(line);
const block = async (folder, on) => { for (const path of [folder, join(folder, 'texts')]) await chmod(path, on ? 0o555 : 0o755); };

class App {
  pending = new Map();
  next = 1;
  log = '';
  constructor(more = {}) {
    this.environment = { ...environment, ...more };
    this.arguments = ['--work', join(work, 'app-' + ++apps),
      '--user-data', userData, '--copies', copies, '--use-mock-keychain', '--disable-background-networking'];
    // After a crash macOS would ask about reopening windows, and the app would wait for the answer.
    this.quiet = ['-ApplePersistenceIgnoreState', 'YES'];
  }
  listen(stream) {
    createInterface({ input: stream }).on('line', line => {
      this.log += line + '\n';
      if (!line.startsWith('TEST ')) return;
      // The app without the flag answers in turn, and does not say what.
      const reply = JSON.parse(line.slice(5)), id = reply.id ?? this.pending.keys().next().value, answer = this.pending.get(id);
      this.pending.delete(id);
      answer?.(reply);
    });
  }
  async start(...books) {
    await mkdir(this.arguments[1], { recursive: true });
    const child = spawn(join(bundle, 'Contents/MacOS/ImageFlow'), [...this.arguments, ...books.flatMap(book => ['--book', book]), ...this.quiet],
      { env: this.environment, stdio: ['pipe', 'ignore', 'pipe'] });
    child.on('exit', (code, signal) => { this.ended = { code, signal }; });
    this.pid = child.pid;
    this.input = child.stdin;
    this.listen(child.stderr);
    return this;
  }
  /** As the Finder does: the book comes in an Apple event while the app launches. */
  async startByOpen(book) {
    await mkdir(this.arguments[1], { recursive: true });
    const [input, errors] = ['in', 'err'].map(name => join(this.arguments[1], name));
    execFileSync('mkfifo', [input, errors]);
    // A process of its own reads: node could not end while it waits for a pipe.
    this.reader = spawn('cat', [errors], { stdio: ['ignore', 'pipe', 'inherit'] });
    this.listen(this.reader.stdout);
    this.input = createWriteStream(input);
    execFileSync('open', [...background, '-n', '-a', bundle, book, '--stdin', input, '--stderr', errors,
      ...Object.entries(this.environment).filter(([name]) => name.startsWith('IMAGEFLOW_') || name === 'PATH').flatMap(([name, value]) => ['--env', `${name}=${value}`]),
      '--args', ...this.arguments, ...this.quiet]);
    this.pid = await until('the app runs', () => {
      const line = execFileSync('ps', ['-axo', 'pid=,command='], { encoding: 'utf8' }).split('\n').find(row => row.includes('MacOS/ImageFlow --work ' + this.arguments[1] + ' '));
      return line && Number(line.trim().split(' ')[0]);
    });
    return this;
  }
  request(command, seconds = 40) {
    return new Promise((done, fail) => {
      const id = this.next++;
      const timer = setTimeout(() => fail(new Error('No answer to ' + JSON.stringify(command) + '\n' + this.log.slice(-1500))), seconds * 1000);
      this.pending.set(id, reply => { clearTimeout(timer); if (reply.error) fail(new Error(reply.error)); else done(reply); });
      this.input.write(JSON.stringify({ ...command, id }) + '\n');
    });
  }
  state() { return this.request({ cmd: 'state' }); }
  async document(book) {
    const { documents } = await this.state();
    // A book whose template wants to reach sites asks first (--book). The answer is no.
    if (!documents.some(one => one.sheets.some(sheet => sheet.buttons.includes('Not Now')))) return documents.find(one => one.book === book);
    await this.request({ cmd: 'press', title: 'Not Now' });
    await sleep(300);
    return this.document(book);
  }
  /** Waits until what `test` says of the document holds; undefined when it is not open. */
  async when(book, what, test, seconds) {
    let last;
    try { return await until(what, async () => test(last = await this.document(book)) && (last ?? true), seconds); }
    catch (error) { throw new Error(error.message + ' ' + JSON.stringify(last)); }
  }
  open(...paths) { return this.request({ cmd: 'open', paths }).then(reply => reply.answers); }
  edit(book, line) { return this.request({ cmd: 'edit', book, append: line }); }
  close(book) { return this.request({ cmd: 'close', book }); }
  sheet(book, seconds) { return this.when(book, 'a sheet', one => one?.sheets.length === 1, seconds).then(one => one.sheets[0]); }
  async press(book, title) { await this.sheet(book); await this.request({ cmd: 'press', title }); }
  /** It shows the book. */
  page(book) { return this.when(book, 'the page', one => one?.page, 60); }
  gone(book) { return this.when(book, 'closed', one => !one); }
  saved(book) { return this.when(book, 'saved', one => one && !one.unsaved && !one.dot); }
  failing(book) { return this.when(book, 'a save that failed', one => one?.dot && one.problem); }
  exited(seconds = 20) { return until('the app has ended', () => !alive(this.pid), seconds); }
  async stop() {
    this.reader?.kill();
    if (!this.pid || !alive(this.pid)) return;
    console.log('     the app still runs and is ended: ' + this.pid);
    process.kill(this.pid, 'SIGKILL');
    await this.exited();
  }
}
const running = [];
const launched = app => { running.push(app); return app; };
const noRefusals = async app => assert.deepEqual((await app.state()).refusals, [], 'AppKit tried nothing itself');

try {
  if (!only || only === 'edits') {
    const app = launched(new App()), folder = await copyOf('Edits');
    await app.start(folder);
    await app.page('Edits');
    await checkEdits({ app, book: 'Edits', folder, check, until, work });
    await checkEmptyBook({ app, copyOf, check, until });
    await noRefusals(app);
    await app.request({ cmd: 'quit' });
    await app.exited();
  }
  // It needs the starter's chapter opener and its family of photo pages.
  if ((!only || only === 'panels') && source === resolve('sample/starter')) {
    const app = launched(new App());
    await checkPanels({ app, launch: () => launched(new App()), copyOf, check, until });
    await noRefusals(app);
    await app.request({ cmd: 'quit' });
    await app.exited();
  }
  if (!only || only === 'panels' || only === 'names') {
    const app = launched(new App());
    await app.start();
    await checkNames({ app, copyOf, check, until });
    await noRefusals(app);
    await app.request({ cmd: 'quit' });
    await app.exited();
  }
  // It needs what the starter has: a colour of the paper in styles.css.
  if ((!only || only === 'template') && source === resolve('sample/starter')) {
    await checkTemplate({ launch: more => launched(new App(more)), copyOf, check, until, work, helper: join(bundle, 'Contents/Helpers/esbuild') });
  }
  if (!only || only === 'documents') await documents();
  await check('no crash report was written', async () => { assert.deepEqual((await reports()).filter(name => !reportsBefore.has(name)), []); });
} finally {
  for (const one of running) await one.stop();
  if (failures.length) await writeFile(join(tmpdir(), 'imageflow-swift-document.log'), running.map(one => one.log).join('\n----\n'));
  // LaunchServices has noted the bundle, as `open` launched it: a build of a checkout is not to be offered for books.
  try {
    execFileSync('/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister', ['-u', bundle], { stdio: 'ignore' });
  } catch { /* it was not noted */ }
  for (const name of await readdir(join(copies, 'books')).catch(() => [])) await block(join(copies, 'books', name), false).catch(() => {});
  await rm(work, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
console.log(`${passed} of ${passed + failures.length}`);
process.exit(failures.length ? 1 : 0);

async function documents() {
  const [alpha, beta] = [await copyOf('Alpha'), await copyOf('Beta')];
  let app = launched(new App());

  await check('a book that the app is launched with opens as a document', async () => {
    await app.startByOpen(alpha);
    const one = await app.when('Alpha', 'open', one => one?.visible, 40);
    assert.deepEqual([one.path, one.session, one.unsaved, one.dot, one.edited, one.restorable], [alpha, alpha, false, false, false, false]);
    assert.equal(one.title, JSON.parse(await readFile(join(alpha, 'project.json'), 'utf8')).title, 'the book’s title');
    assert.equal((await app.state()).windows, 1);
  });
  await check('another book opens in the running app, and the same one again does not', async () => {
    execFileSync('open', [...background, '-a', bundle, beta]);
    await app.when('Beta', 'open', one => one?.visible, 40);
    execFileSync('open', [...background, '-a', bundle, alpha]);
    await sleep(1000);
    const state = await app.state();
    assert.deepEqual([state.documents.length, state.sessions, state.windows], [2, 2, 2]);
  });
  await check('quitting with two saved books', async () => {
    await noRefusals(app);
    await app.request({ cmd: 'quit' });
    await app.exited();
    await until('none of its processes is left', () => !execFileSync('ps', ['-axo', 'command='], { encoding: 'utf8' }).includes(app.arguments[1]));
  });

  const link = join(work, 'link');
  await symlink(alpha, link);
  app = launched(new App());
  await check('launched with one book twice, by two paths', async () => {
    await app.start(beta, beta, link, alpha);
    await until('both are open', async () => (await app.state()).documents.length === 2, 40);
    await sleep(500);
    const state = await app.state();
    assert.deepEqual([state.documents.length, state.sessions, state.windows], [2, 2, 2]);
  });
  await check('a folder that is no book gives an error and no document; two requests for one book are one opening', async () => {
    const gamma = await copyOf('Gamma');
    const [none, first, second, open] = await app.open(join(copies, 'state'), gamma, gamma, alpha);
    assert.equal(none.opened, false);
    assert.match(none.error, /Missing book file/);
    assert.deepEqual([first.opened, first.wasOpen, second.opened, second.wasOpen, open.wasOpen], [true, false, true, true, true]);
    assert.equal((await app.state()).documents.length, 3);
    await app.close('Gamma');
    await app.gone('Gamma');
  });
  await check('the page shows', async () => { await app.page('Alpha'); await app.page('Beta'); });

  await check('an edit shows the dot, is saved, and AppKit knows the date of the folder', async () => {
    await app.edit('Alpha', 'first edit');
    const dirty = await app.document('Alpha');
    assert.deepEqual([dirty.unsaved, dirty.dot, dirty.edited], [true, true, false]);
    await app.saved('Alpha');
    assert.ok(await has(alpha, 'first edit'));
    await app.when('Alpha', 'the date', async one => Math.abs(one.modified - (await stat(alpha)).mtimeMs) < 1);
  });
  await check('Undo and Redo go to the document, with their names', async () => {
    const titles = async () => {
      const { offers } = await app.request({ cmd: 'validate', book: 'Alpha', actions: ['undoBook:', 'redoBook:'] });
      return ['undoBook:', 'redoBook:'].map(action => [offers[action].title, offers[action].enabled]);
    };
    assert.deepEqual(await titles(), [['Undo Add Line', true], ['Redo', false]]);
    assert.deepEqual(await app.request({ cmd: 'action', book: 'Alpha', action: 'undoBook:' }).then(({ enabled, done }) => [enabled, done]), [true, true]);
    await until('undone on disk', async () => !(await has(alpha, 'first edit')));
    await until('the menu follows', async () => JSON.stringify(await titles()) === JSON.stringify([['Undo', false], ['Redo Add Line', true]]));
    await app.request({ cmd: 'action', book: 'Alpha', action: 'redoBook:' });
    await until('done again on disk', () => has(alpha, 'first edit'));
  });
  await check('Undo and Redo while text is typed are about that text, and never take back an edit of the book', async () => {
    const send = action => app.request({ cmd: 'action', book: 'Alpha', action });
    const offer = async action => (await app.request({ cmd: 'validate', book: 'Alpha', actions: [action] })).offers[action];
    const typed = async () => (await app.request({ cmd: 'typed', book: 'Alpha' })).text;
    await app.request({ cmd: 'type', book: 'Alpha', text: '' });
    assert.equal((await offer('undoBook:')).enabled, false, 'nothing typed yet');
    await app.request({ cmd: 'type', book: 'Alpha', text: 'word' });
    const { enabled, title } = await offer('undoBook:');
    assert.ok(enabled && !title.includes('Add Line'), title);
    assert.equal((await send('undoBook:')).done, true);
    assert.equal(await typed(), '');
    assert.equal((await offer('undoBook:')).enabled, false);
    assert.equal((await send('redoBook:')).done, true);
    assert.equal(await typed(), 'word');
    await app.request({ cmd: 'endTyping', book: 'Alpha' });
    assert.equal((await offer('undoBook:')).title, 'Undo Add Line');
    assert.ok(await has(alpha, 'first edit'));
  });
  await check('printing from the Finder, also of a book that is not open, does nothing', async () => {
    const { documents } = await app.state();
    for (const path of [alpha, await copyOf('Printed')]) await app.request({ cmd: 'print', path });
    await until('both requests came', async () => (await app.state()).prints === 2);
    await sleep(500);
    assert.deepEqual((await app.state()).documents.map(one => one.book), documents.map(one => one.book));
  });
  await check('Save writes at once, and the commands AppKit would carry out itself are off', async () => {
    // After a save that failed the session tries again by itself in 2 s (BookSaving.retries).
    await block(alpha, true);
    await app.edit('Alpha', 'saved by hand');
    await app.failing('Alpha');
    await block(alpha, false);
    const asked = Date.now();
    assert.equal((await app.request({ cmd: 'action', book: 'Alpha', action: 'saveDocument:' })).done, true);
    await until('saved', () => has(alpha, 'saved by hand'));
    assert.ok(Date.now() - asked < 1500, 'saved after ' + (Date.now() - asked) + ' ms');
    await app.saved('Alpha');
    const off = ['lockDocument:', 'unlockDocument:', 'browseDocumentVersions:', 'duplicateDocument:', 'revertDocumentToSaved:', 'saveDocumentAs:', 'saveDocumentTo:',
      'moveDocumentToUbiquityContainer:', 'printDocument:', 'runPageLayout:', 'saveDocumentToPDF:', 'shareUbiquitousDocument:'];
    const on = ['saveDocument:', 'renameDocument:', 'moveDocument:', 'performClose:'];
    const { offers } = await app.request({ cmd: 'validate', book: 'Alpha', actions: [...off, ...on] });
    assert.deepEqual(Object.keys(offers).filter(action => offers[action].enabled).sort(), on.sort());
  });
  await check('a book that cannot be saved says so in its window until it can', async () => {
    const status = async () => (await app.request({ cmd: 'editing', book: 'Alpha' })).status;
    const file = join(alpha, 'project.json');
    await block(alpha, true);
    try {
      await app.edit('Alpha', 'edit on a locked disk');
      await app.failing('Alpha');
      assert.match(await status(), /not saved.*cannot be changed/i);
      await app.request({ cmd: 'window', book: 'Alpha', command: { cmd: 'sidebar', op: 'delete', sheet: 1 } });
      await app.edit('Alpha', 'another');
      assert.match(await status(), /not saved/i, 'still there after other messages');
      // The files themselves can be written: so another program changes one beside the edits.
      const before = await readFile(file);
      await writeFile(file, String(before).replace('"title"', '"title" '));
      await app.when('Alpha', 'the conflict', one => one?.problem?.includes('unresolvedConflict'));
      assert.match(await status(), /not saved.*changed outside/i);
      await writeFile(file, before);
    } finally { await block(alpha, false); }
    await app.saved('Alpha');
    await until('the message is gone', async () => !/not saved/i.test(await status()), 5);
    assert.ok(await has(alpha, 'another'));
  });
  await check('a move from the title bar and one by another program keep an edit that waits', async () => {
    const [renamed, elsewhere] = ['Renamed', 'Elsewhere'].map(name => join(copies, 'books', name + '.imageflow'));
    await app.edit('Alpha', 'edit before the move');
    await app.request({ cmd: 'move', book: 'Alpha', path: renamed });
    const one = await app.saved('Renamed');
    assert.deepEqual([one.path, one.session], [renamed, renamed]);
    assert.match(one.title, /edit before the move$/, 'the title is the book’s, not the file’s');
    assert.ok(await has(renamed, 'edit before the move') && !existsSync(alpha));
    await rename(renamed, elsewhere);
    await app.when('Elsewhere', 'followed', one => one?.session === elsewhere);
    await app.edit('Elsewhere', 'edit after the move');
    await app.saved('Elsewhere');
    assert.ok(await has(elsewhere, 'edit after the move'));
    await app.request({ cmd: 'move', book: 'Elsewhere', path: alpha });
    await app.when('Alpha', 'moved back', one => one?.session === alpha);
  });
  await check('another program that coordinates reads the edit that waits, and what it writes is taken in', async () => {
    await app.edit('Alpha', 'edit for a reader');
    const { texts } = await app.request({ cmd: 'coordinate', book: 'Alpha', for: 'read' });
    assert.ok(texts['project.json'].includes('edit for a reader'));
    await app.request({ cmd: 'coordinate', book: 'Alpha', for: 'write' });
    await app.edit('Alpha', 'edit beside another program');
    const one = await app.saved('Alpha');
    assert.deepEqual([one.problem, one.sheets], [null, []]);
    assert.match(await readFile(join(alpha, 'texts/notebook.md'), 'utf8'), /^Written by another program/);
    await noRefusals(app);
  });

  await check('a save fails: Cancel keeps the book, and a second close does nothing', async () => {
    await block(alpha, true);
    await app.edit('Alpha', 'edit that fails');
    await app.failing('Alpha');
    await app.close('Alpha');
    const sheet = await app.sheet('Alpha');
    assert.deepEqual(sheet.buttons.sort(), ['Cancel', 'Don’t Save', 'Save a Copy…', 'Try Again'].sort());
    assert.ok(sheet.texts.some(line => line.includes('“Alpha')), JSON.stringify(sheet.texts));
    await app.close('Alpha');
    await sleep(300);
    assert.equal((await app.document('Alpha')).sheets.length, 1);
    await app.press('Alpha', 'Cancel');
    const one = await app.when('Alpha', 'the sheet is gone', one => one.sheets.length === 0);
    assert.ok(one.dot);
    await app.edit('Alpha', 'edit after Cancel');
  });
  await check('Try Again asks again while it fails, and closes when it does not', async () => {
    await app.close('Alpha');
    await app.press('Alpha', 'Try Again');
    await sleep(500);
    await app.sheet('Alpha');
    await block(alpha, false);
    await app.press('Alpha', 'Try Again');
    await app.gone('Alpha');
    assert.ok(await has(alpha, 'edit that fails') && await has(alpha, 'edit after Cancel'));
  });
  await check('Save a Copy: the copy has the edit, the book does not', async () => {
    const copy = join(copies, 'books', 'Copy.imageflow');
    await app.open(alpha);
    await app.page('Alpha');
    await block(alpha, true);
    await app.edit('Alpha', 'edit for the copy');
    await app.failing('Alpha');
    await app.close('Alpha');
    await app.request({ cmd: 'copyPlace', path: beta });
    await app.press('Alpha', 'Save a Copy…');
    await app.when('Alpha', 'the reason why not', one => one?.sheets[0]?.texts.some(line => line.startsWith('The copy of')));
    await app.request({ cmd: 'copyPlace', path: copy });
    await app.press('Alpha', 'Save a Copy…');
    await app.gone('Alpha');
    await block(alpha, false);
    assert.deepEqual([await has(copy, 'edit for the copy'), await has(alpha, 'edit for the copy')], [true, false]);
  });
  await check('Don’t Save drops the edit', async () => {
    await app.open(alpha);
    await app.page('Alpha');
    await block(alpha, true);
    await app.edit('Alpha', 'edit to drop');
    await app.failing('Alpha');
    await app.close('Alpha');
    await app.press('Alpha', 'Don’t Save');
    await app.gone('Alpha');
    await block(alpha, false);
    await app.open(alpha);
    assert.equal(await has(alpha, 'edit to drop'), false);
    assert.equal((await app.document('Alpha')).unsaved, false);
  });
  await check('a book that is asked for while it is closing opens again', async () => {
    await app.open(alpha);
    await app.page('Alpha');
    await block(alpha, true);
    await app.edit('Alpha', 'edit before opening again');
    await app.failing('Alpha');
    await app.close('Alpha');
    await app.sheet('Alpha');
    execFileSync('open', [...background, '-a', bundle, alpha]);
    await sleep(500);
    assert.ok((await app.document('Alpha')).page);
    await block(alpha, false);
    await app.press('Alpha', 'Try Again');
    // Another window: its page has yet to come.
    await app.when('Alpha', 'open afresh', one => one?.visible && !one.page && !one.unsaved && !one.sheets.length);
    assert.ok(await has(alpha, 'edit before opening again'));
  });
  await check('a book that another program deletes stays open, and what is in memory can be saved', async () => {
    const delta = await copyOf('Delta'), rescued = join(copies, 'books', 'Rescued.imageflow');
    await app.open(delta);
    await app.page('Delta');
    await app.edit('Delta', 'edit of a lost book');
    await app.saved('Delta');
    await app.request({ cmd: 'coordinate', book: 'Delta', for: 'delete' });
    await app.when('Delta', 'missing', one => one?.dot && one.problem === 'missing');
    await app.close('Delta');
    await app.request({ cmd: 'copyPlace', path: rescued });
    await app.press('Delta', 'Save a Copy…');
    await app.press('Delta', 'OK');
    await app.gone('Delta');
    assert.ok(await has(rescued, 'edit of a lost book'));
  });

  await check('a colour that still waits for its pause is in the book before it is saved or closed', async () => {
    const colours = await copyOf('Colours', resolve('sample/typography'));
    await app.open(colours);
    await app.page('Colours');
    const inspector = command => app.request({ cmd: 'window', book: 'Colours', command: { cmd: 'inspector', ...command } });
    await until('the settings', async () => (await inspector({ op: 'state' })).documentValues?.accent, 30);
    const accent = async () => JSON.parse(await readFile(join(colours, 'project.json'), 'utf8')).params.accent;
    await inspector({ op: 'type', key: 'accent', text: '#0a5c36' });
    assert.equal((await app.request({ cmd: 'save', book: 'Colours' })).answer, 'saved');
    assert.equal(await accent(), '#0a5c36');
    await inspector({ op: 'type', key: 'accent', text: '#123456' });
    await app.close('Colours');
    await app.gone('Colours');
    assert.equal(await accent(), '#123456');
  });
  await check('quitting: Cancel keeps both books, and nothing is lost', async () => {
    await block(beta, true);
    await app.edit('Beta', 'edit that keeps the app open');
    await app.edit('Alpha', 'edit beside it');
    await app.request({ cmd: 'quit' });
    await app.press('Beta', 'Cancel');
    await until('the app goes on', async () => !(await app.state()).quitting);
    assert.equal((await app.state()).documents.length, 2);
    assert.ok((await app.document('Beta')).dot);
    await app.edit('Alpha', 'edit after a refused quit');
    await app.saved('Alpha');
  });
  await check('quitting is refused while a closing book asks; a book asked for while the app quits opens after a Cancel', async () => {
    await app.close('Beta');
    await app.sheet('Beta');
    await app.request({ cmd: 'quit' });
    await sleep(500);
    assert.equal((await app.state()).quitting, false);
    await app.press('Beta', 'Cancel');
    await until('no sheet', async () => !(await app.document('Beta')).sheets.length);
    await app.request({ cmd: 'quit' });
    await app.sheet('Beta');
    assert.equal((await app.state()).quitting, true);
    await app.request({ cmd: 'quit' });
    // Not awaited: commands are answered in turn, and this one waits for the end of quitting.
    execFileSync('open', [...background, '-a', bundle, join(copies, 'books', 'Copy.imageflow')]);
    await sleep(500);
    assert.equal((await app.state()).documents.length, 2);
    await app.press('Beta', 'Cancel');
    await until('the app goes on', async () => !(await app.state()).quitting);
    await app.when('Copy', 'a book asked for meanwhile opens afterwards', one => one?.visible, 40);
  });
  await check('quitting: Try Again once the book can be written, and the app ends', async () => {
    await noRefusals(app);
    assert.equal((await app.state()).recents, 0);
    await app.request({ cmd: 'quit' });
    await app.sheet('Beta');
    await block(beta, false);
    await app.press('Beta', 'Try Again');
    await app.exited();
    assert.ok(await has(beta, 'edit that keeps the app open'));
    assert.ok(await has(alpha, 'edit beside it') && await has(alpha, 'edit after a refused quit'));
  });

  app = launched(new App());
  await check('opened again the edits are there; quitting with Don’t Save', async () => {
    await app.start(alpha, beta);
    await app.page('Alpha');
    await app.page('Beta');
    await block(beta, true);
    await app.edit('Beta', 'edit dropped on quitting');
    await app.edit('Alpha', 'last edit');
    await app.request({ cmd: 'quit' });
    await app.press('Beta', 'Don’t Save');
    await app.exited();
    await block(beta, false);
    assert.deepEqual([await has(beta, 'edit dropped on quitting'), await has(beta, 'edit that keeps the app open'), await has(alpha, 'last edit')], [false, true, true]);
    assert.deepEqual([app.ended.code, app.ended.signal], [0, null]);
  });
  await check('in place: a book that ImageFlow 1.0 or another run has open is refused', async () => {
    const mine = join(work, 'Mine.imageflow');
    await cp(source, mine, { recursive: true, filter: path => basename(path) !== 'node_modules' });
    // ImageFlow 1.0's own lock, held by a process of its own until its input ends.
    const holder = join(work, 'holder.mjs');
    await build({ stdin: { resolveDir: resolve('.'), loader: 'ts', contents: `import { acquireProjectLock, configurePersistence } from './desktop/persistence';
      configurePersistence(process.argv[2]);
      const lock = await acquireProjectLock(process.argv[3]);
      console.log('held');
      process.stdin.resume().on('end', () => lock());` },
      outfile: holder, bundle: true, platform: 'node', format: 'esm', logLevel: 'silent', banner: { js: "import { createRequire } from 'node:module'; const require = createRequire(import.meta.url);" } });
    const electron = spawn(process.execPath, [holder, join(userData, 'persistence'), mine], { stdio: ['pipe', 'pipe', 'inherit'] });
    const ended = new Promise(done => electron.on('exit', done));
    try {
      const [said] = await Promise.race([once(electron.stdout, 'data'), ended.then(code => { throw new Error('The holder ended with ' + code); })]);
      assert.match(String(said), /held/);
      app = launched(new App());
      await app.start();
      assert.match((await app.open(mine))[0].error ?? '', /already open/);
    } finally { electron.stdin.end(); await ended; }
    assert.equal((await app.open(mine))[0].opened, true);
    assert.equal((await readdir(join(userData, 'books'))).filter(name => /^[0-9a-f-]{36}$/.test(name)).length, 1);
    const other = launched(new App());
    await other.start();
    assert.match((await other.open(mine))[0].error ?? '', /already open/);
    for (const one of [other, app]) { await one.request({ cmd: 'quit' }); await one.exited(); }
  });
  await check('state is only where the app was told to keep it, and no window left files behind', async () => {
    assert.ok((await readdir(join(copies, 'state'))).length >= 2);
    for (const name of await readdir(join(copies, 'books'))) assert.equal((await readdir(join(copies, 'books', name))).includes('.imageflow'), false, name);
  });
}
