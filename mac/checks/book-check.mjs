// The Book check that runs by itself: an edit while it runs ends it, and one of the new state follows; Undo and Redo to a state that was checked show its
// report without a check; one by hand runs all the same.
// Usage: npm run build && bash mac/build.sh && node mac/checks/book-check.mjs
//        node mac/checks/book-check.mjs --measure --book PATH [--previews PATH]    CPU of all processes while a copy of that book is edited
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { constants } from 'node:fs';
import { cp, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

const measuring = process.argv.includes('--measure');
const source = process.argv.includes('--book') ? resolve(process.argv[process.argv.indexOf('--book') + 1]) : resolve('sample/starter');
/** A folder of the app's state that has the previews of the book's photos: used as a copy. */
const previews = process.argv.includes('--previews') ? resolve(process.argv[process.argv.indexOf('--previews') + 1]) : undefined;
const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-book-check-')));

async function until(what, read, seconds = 60) {
  for (const end = Date.now() + seconds * 1000; ;) {
    const value = await read();
    if (value) return value;
    if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what);
    await sleep(20);
  }
}

const words = ({ findings }) => findings.map(({ severity, message, places }) => [severity, message, ...places].join(' | ')).join('\n');

/** A copy of the book. The starter gets many more spreads, so that its check takes long enough to be met while it runs. */
async function copyOf(name) {
  const folder = join(work, name, 'copies', name + '.imageflow');
  await mkdir(join(folder, '..'), { recursive: true });
  await cp(source, folder, { recursive: true, mode: constants.COPYFILE_FICLONE, filter: path => basename(path) !== 'node_modules' });
  if (source !== resolve('sample/starter')) return folder;
  await cp(resolve('sample/shared/photos'), join(folder, 'photos'), { recursive: true });
  const project = JSON.parse(await readFile(join(folder, 'project.json'), 'utf8')), middle = project.spreads.slice(3, 9);
  for (let copy = 0; copy < 4; copy += 1) project.spreads.splice(9, 0, ...middle.map(spread => ({ ...spread, id: spread.id + '-' + copy })));
  await writeFile(join(folder, 'project.json'), JSON.stringify(project, null, 2) + '\n');
  return folder;
}

class App {
  pending = new Map();
  next = 1;
  log = '';
  async start(name) {
    const folder = await copyOf(name), home = join(work, name);
    this.folder = folder;
    if (previews) await cp(previews, join(home, 'user'), { recursive: true, mode: constants.COPYFILE_FICLONE });
    // No access to Photos: the real library is never asked, nor the user for it.
    await writeFile(join(home, 'photos.json'), JSON.stringify({ status: 'denied', onRequest: 'denied', assets: [] }));
    const env = { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_FAKE_PHOTOS: join(home, 'photos.json'), IMAGEFLOW_PREVIEW_CACHE: join(home, 'cache'),
      IMAGEFLOW_USER_DATA: join(home, 'user') };
    this.child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'), ['--work', home,
      '--use-mock-keychain', '--disable-background-networking', '--user-data', join(home, 'data'), '--copies', join(home, 'copies'), '--book', folder,
      '-ApplePersistenceIgnoreState', 'YES'], { env, stdio: ['pipe', 'ignore', 'pipe'] });
    this.exited = new Promise(done => this.child.on('exit', done));
    createInterface({ input: this.child.stderr }).on('line', line => {
      this.log += line + '\n';
      if (!line.startsWith('TEST ')) return;
      const reply = JSON.parse(line.slice(5)), answer = this.pending.get(reply.id);
      this.pending.delete(reply.id);
      answer?.(reply);
    });
    this.tell = command => this.request({ cmd: 'window', book: name, command });
    await until('the window', async () => {
      const one = (await this.request({ cmd: 'state' })).documents.find(({ book }) => book === name);
      // A template that wants to reach sites asks first. The answer is no.
      if (one?.sheets.some(({ buttons }) => buttons.includes('Not Now'))) await this.request({ cmd: 'press', title: 'Not Now' });
      return one?.page;
    });
    return this;
  }
  request(command) {
    return new Promise((done, fail) => {
      const id = this.next++, timer = setTimeout(() => fail(new Error('No answer to ' + JSON.stringify(command) + '\n' + this.log.slice(-2000))), 40_000);
      this.pending.set(id, reply => { clearTimeout(timer); if (reply.error) fail(new Error(reply.error)); else done(reply); });
      this.child.stdin.write(JSON.stringify({ ...command, id }) + '\n');
    });
  }
  state() { return this.tell({ cmd: 'check', op: 'state' }); }
  sidebar(op, args) { return this.tell({ cmd: 'sidebar', op, ...args }); }
  settled() { return until('the window to settle', async () => { const now = await this.sidebar('state'); return now.ready && now.rendered && now; }, 180); }
  /** The hidden pages of the checks so far. One that was ended has no `value`. */
  async checks() {
    this.seen ??= new Map();
    for (const page of (await this.tell({ cmd: 'hiddenPages' })).pages) if (page.url.includes('view=check')) this.seen.set(page.page, page);
    return [...this.seen.values()];
  }
  /** The report, once `count` checks have begun and the last one has ended. */
  async report(count) {
    await until('check ' + count, async () => (await this.checks()).length >= count);
    const now = await until('the report', async () => { const now = await this.state(); return !now.checking && now.ready && now; });
    assert.equal((await this.checks()).length, count);
    return words(now);
  }
  async stop() {
    if (this.child.exitCode !== null || this.child.signalCode !== null) return;
    this.child.stdin.write(JSON.stringify({ cmd: 'quit', id: 0 }) + '\n');
    if (await Promise.race([this.exited.then(() => true), sleep(15_000, false, { ref: false })])) return;
    this.child.kill('SIGKILL');
    await this.exited;
  }
}

async function check(app) {
  await app.settled();
  await until('the first report', async () => { const now = await app.state(); return now.ready && !now.checking; });
  // A look at whether a check is due must not make the window look again.
  const usage = cpu(app);
  await sleep(1500);
  const before = usage.total().app;
  await sleep(2000);
  const used = usage.total().app - before;
  usage.stop();
  assert.ok(used < 1, 'the app rests while nothing happens: ' + used.toFixed(1) + ' s of CPU in 2 s');
  const opened = (await app.checks()).length, first = await app.report(opened);
  const move = (sheet, target) => app.sidebar('move', { sheet, target });

  // The places of the findings go by the pages, so another order of the spreads makes another report.
  await move(3, 20);
  await until('a check of the edit', async () => (await app.checks()).length > opened && (await app.checks()).at(-1).open);
  const edited = Date.now();
  await move(4, 21);
  await until('the check to end', async () => !(await app.checks()).at(-1).open, 5);
  console.log('     ended ' + (Date.now() - edited) + ' ms after the edit was asked for');
  assert.ok(!(await app.checks()).at(-1).replies?.some(({ value }) => value), 'it had no report: this book is checked too fast for the test');
  const waiting = await app.state();
  assert.equal(waiting.checking, false);
  assert.equal(words(waiting), first, 'the last report stays until there is a new one');
  const second = await app.report(opened + 2);
  assert.ok(second !== first, 'another report');
  await sleep(1500);
  assert.equal(await app.report(opened + 2), second, 'one check of the new state');
  console.log('ok   an edit ends the check that runs, and one of the new state follows');

  let count = opened + 2;
  await app.sidebar('undo');
  await sleep(300);
  await app.sidebar('undo');
  await until('the first report again', async () => words(await app.state()) === first, 15);
  await app.sidebar('redo');
  await sleep(300);
  await app.sidebar('redo');
  await until('the second report again', async () => words(await app.state()) === second, 15);
  await sleep(1500);
  assert.equal(await app.report(count), second);
  console.log('ok   Undo and Redo to a state that was checked show its report without a check');
  await app.tell({ cmd: 'check', op: 'run' });
  await until('the check by hand', async () => (await app.checks()).at(-1).open && (await app.checks()).length === count + 1);
  const { ids } = await app.sidebar('state');
  await app.sidebar('undo');
  await until('the edit', async () => (await app.sidebar('state')).ids.join() !== ids.join(), 10);
  assert.ok((await app.checks()).at(-1).open, 'the edit came while the check by hand ran');
  await until('the check by hand to end', async () => !(await app.checks()).at(-1).open);
  count += 1;
  assert.ok((await app.checks()).at(-1).replies.some(({ value }) => value), 'an edit does not end a check by hand');
  await app.report(count + 1);
  console.log('ok   a check by hand runs, to its end, and one of the edit follows');
  await panel(app);
}

/** The panel over a window whose book the app edits: its rows, the stepper, one sheet's findings, and a layout that throws. */
async function panel(app) {
  const settled = () => until('the report', async () => { const now = await app.state(); return !now.checking && now.ready && now; }, 180);
  const before = await settled();
  const opened = await app.tell({ cmd: 'check', op: 'open' });
  assert.equal(opened.panel, true);
  assert.equal(opened.heading, opened.badge, 'the panel counts as the badge does');
  assert.equal(opened.rows.reduce((sum, row) => sum + (row.level === 'info' ? 0 : row.count), 0), before.errors + before.warnings, 'what is only good to know is not counted');
  assert.ok(opened.rows.length > 0 && opened.rows.every(row => row.title), 'every problem has a title');
  assert.ok(opened.stops.length >= 2, 'places to step through');

  const first = await app.tell({ cmd: 'check', op: 'next' });
  assert.equal(first.position, '1 of ' + first.stepCount);
  await until('the first place', async () => (await app.state()).selected === first.stops[0].sheet);
  // The finding stays the current one while the book is checked again.
  await app.tell({ cmd: 'check', op: 'run' });
  const again = await settled();
  assert.equal(again.panel, true, 'the panel stays open');
  assert.equal(again.position, first.position, 'and keeps the finding');

  const stop = first.stops.find(({ sheet }) => typeof sheet === 'number');
  const scoped = await app.tell({ cmd: 'check', op: 'open', sheet: stop.spread });
  assert.equal(scoped.heading, stop.spread === '.cover' ? 'This cover' : 'This spread');
  assert.ok(scoped.stops.length > 0 && scoped.stops.every(({ spread }) => spread === stop.spread), 'only that sheet');
  assert.equal(scoped.position, '', 'asked for anew, it looks at no finding yet');
  console.log('ok   the panel counts as the badge does, stays open and keeps its finding, and lists one sheet');

  // The cover is a page of its own, and the report has its findings too.
  assert.ok(first.stops.some(({ spread }) => spread === '.cover'), 'the whole report lists the cover: ' + JSON.stringify(first.rows.map(row => [row.title, row.places])));
  const cover = await app.tell({ cmd: 'check', op: 'open', sheet: '.cover' });
  assert.equal(cover.heading, 'This cover');
  assert.ok(cover.stops.length > 0 && cover.stops.every(({ spread }) => spread === '.cover'), 'the findings of the cover alone');
  console.log('ok   the cover is checked, and its findings are listed as its own');

  // A layout that throws: the row names the line of the template.
  const template = join(app.folder, 'template', 'index.tsx'), code = await readFile(template, 'utf8');
  const anchor = /label: 'Photo title',[\s\S]*?render: \(ctx\) => \{/.exec(code);
  assert.ok(anchor, 'the layout of the first spread of the starter');
  const at = anchor.index + anchor[0].length, line = code.slice(0, at).split('\n').length + 1;
  await writeFile(template, code.slice(0, at) + "\n        if (Object.keys(ctx).length) throw new Error('Broken on purpose');" + code.slice(at));
  await app.tell({ cmd: 'check', op: 'close' });
  await app.tell({ cmd: 'check', op: 'open' });
  const broken = await until('the report of the broken layout', async () => {
    const now = await app.tell({ cmd: 'check', op: 'run' }) && await settled();
    return now.rows.some(row => row.places.some(([, , note]) => note.includes('template/index.tsx'))) && now;
  }, 180);
  assert.ok(broken.rows.some(row => row.places.some(([name, , note]) => (name + ' ' + note).includes('template/index.tsx:' + line + ':'))),
    'the line that threw, ' + line + ': ' + JSON.stringify(broken.rows.map(row => [row.title, row.places])));
  console.log('ok   a layout that throws is listed with its template line');
  await app.tell({ cmd: 'check', op: 'close' });
}

/** CPU seconds of the app and all it started, by kind. A process that has ended keeps what it was last seen with. */
function cpu(app) {
  const processes = new Map();
  const look = () => {
    const rows = execFileSync('ps', ['-axo', 'pid=,ppid=,time=,command='], { encoding: 'utf8', maxBuffer: 1 << 26 }).split('\n').map(row => /^\s*(\d+)\s+(\d+)\s+([\d:.]+)\s+(.*)$/.exec(row)).filter(Boolean);
    const ours = new Set([app.child.pid]);
    for (let size = 0; size !== ours.size;) { size = ours.size; for (const [, pid, parent] of rows) if (ours.has(Number(parent))) ours.add(Number(pid)); }
    for (const [, pid, , time, command] of rows) {
      if (!ours.has(Number(pid))) continue;
      const seconds = time.split(':').reduce((sum, part) => sum * 60 + Number(part), 0);
      const kind = Number(pid) === app.child.pid ? 'app' : command.includes('--type=renderer') ? 'pages' : 'other';
      processes.set(pid, { kind, seconds });
    }
  };
  const timer = setInterval(look, 200);
  const total = () => { look(); const sums = { all: 0 }; for (const { kind, seconds } of processes.values()) { sums[kind] = (sums[kind] ?? 0) + seconds; sums.all += seconds; } return sums; };
  return { total, stop: () => clearInterval(timer) };
}

async function measure(app) {
  const { ids } = await app.settled();
  await until('the first report', async () => { const now = await app.state(); return now.ready && !now.checking; }, 120);
  const inspector = (op, args) => app.tell({ cmd: 'inspector', op, ...args });
  let field;
  for (let sheet = 1; sheet < ids.length && !field; sheet += 1) {
    await app.sidebar('select', { sheet });
    await until('the sheet', async () => (await app.sidebar('state')).ready && (await inspector('state')).spreadId === ids[sheet]);
    const { visibleFieldKeys, values } = await inspector('state');
    const key = visibleFieldKeys.find(one => typeof values[one] === 'string' || typeof values[one] === 'boolean');
    if (key) field = { key, value: values[key] };
  }
  const codes = {};
  for (const { code } of (await app.state()).findings) codes[code] = (codes[code] ?? 0) + 1;
  console.log('findings: ' + JSON.stringify(codes));
  const usage = cpu(app);
  // Nothing of the opening or the choice of the sheet is counted.
  const quiet = async () => { await sleep(5500); await until('quiet', async () => !(await app.state()).checking, 120); await sleep(500); };
  await quiet();
  let edits = 0;
  const edit = () => inspector('set', { key: field.key, value: typeof field.value === 'boolean' ? !field.value : field.value + ' ' + ++edits });
  const undo = () => app.sidebar('undo'), redo = () => app.sidebar('redo');
  const run = async (what, act) => {
    const before = usage.total(), checks = (await app.checks()).length, start = Date.now();
    await act();
    const after = usage.total(), parts = Object.keys(after).map(kind => kind + ' ' + (after[kind] - (before[kind] ?? 0)).toFixed(1));
    console.log(what + ': CPU s ' + parts.join(', ') + '; checks begun ' + ((await app.checks()).length - checks) + '; ' + ((Date.now() - start) / 1000).toFixed(0) + ' s');
  };
  await run('nothing for 6 s', () => sleep(6000));
  await run('six edits and undos 2.5 s apart', async () => { for (let step = 0; step < 6; step += 1) { await (step % 2 ? undo() : edit()); await sleep(2500); } await quiet(); });
  await run('edit, wait, undo, wait, redo, wait', async () => { for (const act of [edit, undo, redo]) { await act(); await quiet(); } });
  await run('an edit, and another 1 s into its check', async () => { await edit(); const count = (await app.checks()).length; await until('a check', async () => (await app.checks()).length > count); await sleep(1000); await edit(); await quiet(); });
  usage.stop();
}

const app = new App();
try {
  await app.start('Swift');
  await (measuring ? measure : check)(app);
  await app.stop();
} catch (error) {
  console.error(app.log.split('\n').filter(line => !line.startsWith('TEST ')).slice(-15).join('\n'));
  throw error;
} finally {
  if (app.child) await app.stop();
  await rm(work, { recursive: true, force: true, maxRetries: 5 });
}
if (!measuring) console.log('Book check passed.');
