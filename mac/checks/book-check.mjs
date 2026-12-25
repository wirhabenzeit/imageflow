// The Book check that runs by itself, in a window of the document service and in one whose book the app edits: an edit while it runs ends it, and one of
// the new state follows; where the app edits the book, Undo and Redo to a state that was checked show its report without a check; one by hand runs all the same. Checks cancelled while they start never end the service.
// A check is seen by its hidden page, so this is of the CEF build.
// Usage: npm run build && bash mac/build.sh && node mac/checks/book-check.mjs [--only cancel|document|service]    (opens windows; a locked screen is enough)
//        node mac/checks/book-check.mjs --measure --book PATH [--previews PATH]    CPU of all processes while a copy of that book is edited
import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { constants } from 'node:fs';
import { cp, mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { connect } from './service-client.mjs';

const measuring = process.argv.includes('--measure');
/** `document` or `service`: only that window; `cancel`: only the checks cancelled without a window. */
const only = process.argv.includes('--only') ? process.argv[process.argv.indexOf('--only') + 1] : measuring ? 'document' : undefined;
const source = process.argv.includes('--book') ? resolve(process.argv[process.argv.indexOf('--book') + 1]) : resolve('sample/starter');
/** A folder of the service's state that has the previews of the book's photos: used as a copy. */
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
  async start(name, swift) {
    const folder = await copyOf(name), home = join(work, name);
    if (previews) await cp(previews, join(home, 'user'), { recursive: true, mode: constants.COPYFILE_FICLONE });
    // No access to Photos: the real library is never asked, nor the user for it.
    await writeFile(join(home, 'photos.json'), JSON.stringify({ status: 'denied', onRequest: 'denied', assets: [] }));
    const env = { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_FAKE_PHOTOS: join(home, 'photos.json'), IMAGEFLOW_PREVIEW_CACHE: join(home, 'cache'),
      IMAGEFLOW_SERVICE_USER_DATA: join(home, 'user') };
    if (!swift) env.IMAGEFLOW_BOOK = folder;
    this.child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'), ['--work', home,
      '--use-mock-keychain', '--disable-background-networking', ...(swift ? ['--user-data', join(home, 'data'), '--copies', join(home, 'copies'), '--book', folder] : ['--document-service', '--node', process.execPath, '--service', resolve('mac/service/worker.mjs')]),
      '-ApplePersistenceIgnoreState', 'YES'], { env, stdio: ['pipe', 'ignore', 'pipe'] });
    this.exited = new Promise(done => this.child.on('exit', done));
    createInterface({ input: this.child.stderr }).on('line', line => {
      this.log += line + '\n';
      if (!line.startsWith('TEST ')) return;
      const reply = JSON.parse(line.slice(5)), answer = swift ? this.pending.get(reply.id) : this.pending.values().next().value;
      this.pending.delete(swift ? reply.id : this.pending.keys().next().value);
      answer?.(reply);
    });
    this.tell = command => this.request(swift ? { cmd: 'window', book: name, command } : command);
    this.swift = swift;
    if (swift) await until('the window', async () => {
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
    this.child.stdin.write(JSON.stringify({ cmd: this.swift ? 'quit' : 'close', id: 0 }) + '\n');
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
  if (app.swift) {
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
  }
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
      const kind = Number(pid) === app.child.pid ? 'app' : command.includes('worker.mjs') ? 'node' : command.includes('--type=renderer') ? 'pages' : 'other';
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

/** Checks cancelled at every moment of their start, while the book's files are read: each is answered, and the service stays. Without the app, whose
 *  own cancels cannot be timed this finely. No check gets as far as its page. */
async function cancelled() {
  const env = { ...process.env, IMAGEFLOW_BOOK: await copyOf('Cancelled'), IMAGEFLOW_PREVIEW_CACHE: join(work, 'cancelled-cache'), IMAGEFLOW_SERVICE_USER_DATA: join(work, 'cancelled-user') };
  delete env.IMAGEFLOW_EDIT;
  const worker = spawn(process.execPath, [resolve('mac/service/worker.mjs'), join(work, 'cancelled')], { env, stdio: ['pipe', 'pipe', 'pipe'] });
  const ended = new Promise(done => worker.on('exit', done));
  let log = '';
  worker.stderr.on('data', chunk => { log += chunk; });
  const service = connect(worker, { diagnostics: () => log.slice(-3000) });
  try {
    const opened = await service.open();
    assert.equal(opened.error, undefined, opened.error);
    let stopped = 0;
    for (let run = 0; run < 120; run += 1) {
      const cancel = new AbortController(), reply = service.request('checkBook', {}, 60000, cancel.signal);
      reply.catch(() => {});
      await sleep(run % 30);
      cancel.abort();
      const { error } = await reply;
      if (error === 'The Book check was stopped.') stopped += 1;
      else assert.equal(error, undefined);
    }
    assert.ok(stopped > 100, 'the checks were stopped: ' + stopped);
    assert.equal(worker.exitCode, null);
    console.log('ok   a check cancelled at any moment of its start is answered, and the service goes on (' + stopped + ' of 120 stopped)');
  } finally {
    worker.stdin.end();
    await ended;
  }
}

const apps = [];
try {
  if (!measuring && (!only || only === 'cancel')) await cancelled();
  for (const swift of [true, false]) {
    if (only && only !== (swift ? 'document' : 'service')) continue;
    const app = new App();
    apps.push(app);
    console.log(swift ? 'A window whose book the app edits' : 'A window of the document service');
    await app.start(swift ? 'Swift' : 'Service', swift);
    await (measuring ? measure : check)(app);
    await app.stop();
  }
} catch (error) {
  console.error(apps.at(-1)?.log.split('\n').filter(line => !line.startsWith('TEST ')).slice(-15).join('\n'));
  throw error;
} finally {
  for (const app of apps) await app.stop();
  await rm(work, { recursive: true, force: true, maxRetries: 5 });
}
if (!measuring) console.log('Book check passed.');
