// When the document service ends by itself, the window starts a new one, opens the same book again and carries on. The
// app runs on a disposable copy of the starter book edited in place (so its writer lock and save journal are real), and
// the check ends the service by the pid the app itself reports (checked to be the app's own child), never by name.
//
//  1. Idle: the service is killed; the window shows it is reconnecting, then the book is usable again and a later
//     Inspector change reaches the disk. Undo and Redo are both off (the history died with the service).
//  2. Typing: the service is killed while the Heading's inline editor holds text that was never saved; the text is in
//     the book afterwards (the field was as the text started from) and its backup is forgotten.
//  3. A change waiting behind the live editor's save (an Inspector parameter, Duplicate Spread, a dropped import): the
//     service ends while the save is out. The parameter is applied again (the book still has the old value), the others
//     are named in the notice as not applied. A change killed at a varying moment leaves the old or the new value.
//  4. A loop: three deaths within a minute stop the restarts with a message, "Try Again" and "Close Book"; Try Again
//     starts a service that works.
//  5. A second death while the book opens again restarts (it is counted, not taken for a refused reopen).
//  6. Text typed into an Inspector field and not committed is applied after the restart; an open crop editor is named.
//  7. Quit: closing the window leaves no process behind, also while reconnecting after a death during a Book check; quitting with typed text saves it and
//     drops the app's copy of it; the app ended with text typed offers it again in the next run's editor.
//
// Usage: npm run build && bash mac/build.sh && node mac/checks/service-restart.mjs (opens windows; the Mac must be
// unlocked). `--webkit`, after `bash mac/build.sh --webkit`, runs the WebKit build and leaves out the two cases that type
// into the editor (the typed-text and crop scenarios). Not in the PR checks.
import assert from 'node:assert/strict';
import { execFile, execFileSync, spawn } from 'node:child_process';
import { cp, mkdir, mkdtemp, readFile, rm, stat, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';

const run = promisify(execFile);
const root = resolve(fileURLToPath(new URL('../..', import.meta.url)));
const dir = await mkdtemp(join(tmpdir(), 'imageflow-service-restart-'));
const verbose = !!process.env.VERBOSE;
// The WebKit build has no editor surface to type into: the two cases with typed text run on the CEF build only.
const webkit = process.argv.includes('--webkit');
const bundle = join(root, webkit ? '.build/mac-webkit/ImageFlow.app' : '.build/mac/ImageFlow.app');
const launched = [];

/** The app with a fresh copy of the starter book. Nothing here touches the account's own ImageFlow folder, and the app
 *  keeps its text backups under its own work folder because it runs under the test control. */
async function launch(label, { again = false } = {}) {
  const home = join(dir, label, 'home');
  await mkdir(join(home, 'tmp'), { recursive: true });
  const book = join(dir, label, 'Mine.imageflow');
  if (!again) await cp(join(root, 'tests/compat/books/starter'), book, { recursive: true });
  const env = { ...process.env, HOME: home, CFFIXED_USER_HOME: home, TMPDIR: join(home, 'tmp') + '/',
    IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, label, 'cache'),
    IMAGEFLOW_EDIT: book, IMAGEFLOW_EDIT_LAUNCH: '1' };
  delete env.IMAGEFLOW_BOOK;
  const child = spawn(join(bundle, 'Contents/MacOS/ImageFlow'),
    ['--work', join(dir, label, 'work'), '--document-service', '--node', process.execPath, '--service', join(root, 'mac/service/worker.mjs'),
      '--use-mock-keychain', '--disable-background-networking'],
    { env, stdio: ['pipe', 'ignore', 'pipe'], detached: true });
  const exited = new Promise((done) => child.once('exit', done));
  let log = '';
  let pending;
  createInterface({ input: child.stderr }).on('line', (line) => {
    if (line.startsWith('TEST ')) return pending?.(JSON.parse(line.slice(5)));
    log += line + '\n';
    if (verbose) console.error(line);
  });
  child.stdin.on('error', () => {});
  const request = (command, timeout = 60_000) => new Promise((done, fail) => {
    const timer = setTimeout(() => fail(new Error('No reply to ' + JSON.stringify(command))), timeout);
    pending = (result) => {
      clearTimeout(timer);
      pending = undefined;
      if (result.error) fail(new Error(result.error + ' (' + JSON.stringify(command) + ')'));
      else done(result);
    };
    child.stdin.write(JSON.stringify(command) + '\n');
  });
  // Every process of the app's own tree, remembered by pid, so what a quit leaves behind is known.
  const seen = new Map();
  let sampling = true;
  const sampler = (async () => {
    while (sampling) {
      try {
        const { stdout } = await run('/bin/ps', ['-axo', 'pid=,ppid=,state=,command='], { maxBuffer: 1 << 24 });
        const all = stdout.split('\n').map((line) => /^\s*(\d+)\s+(\d+)\s+(\S+)\s+(.*)$/.exec(line)).filter(Boolean)
          .map(([, pid, ppid, state, command]) => ({ pid: Number(pid), ppid: Number(ppid), state, command }));
        const tree = new Set([child.pid]);
        for (let grew = true; grew;) {
          grew = false;
          for (const { pid, ppid } of all) if (!tree.has(pid) && tree.has(ppid)) { tree.add(pid); grew = true; }
        }
        for (const found of all) if (tree.has(found.pid)) seen.set(found.pid, found);
      } catch { /* one sample missed */ }
      await sleep(100);
    }
  })();
  const app = {
    child, request, seen, book, label, log: () => log,
    running: () => child.exitCode === null && child.signalCode === null,
    async until(what, read, ok, timeout = 120_000) {
      const deadline = Date.now() + timeout;
      let value;
      do {
        value = await read();
        if (ok(value)) return value;
        assert.ok(app.running(), 'the app ended while waiting for ' + what + '\n' + log.slice(-3000));
        await sleep(100);
      } while (Date.now() < deadline);
      throw new Error('Timed out waiting for ' + what + ': ' + JSON.stringify(value?.summary ?? value)?.slice(0, 1500) + '\n' + log.slice(-3000));
    },
    sidebar: () => request({ cmd: 'sidebar', op: 'state' }),
    /** The kill ops of the test control: an edit starts and the service ends in the same turn of the app. */
    killWith: (op, args = {}) => request({ cmd: 'service', op, ...args }),
    service: (op = 'state') => request({ cmd: 'service', op }),
    inspector: (op, args) => request({ cmd: 'inspector', op, ...args }),
    async settled(what = 'the book to settle') {
      return app.until(what, async () => ({ book: await app.sidebar(), service: await app.service() }),
        ({ book, service }) => book.ready && book.rendered && book.aligned && service.phase === 'running' && service.acceptsEdits
          && !service.inspectorBusy && !service.sidebarBusy);
    },
    async project() { return JSON.parse(await readFile(join(book, 'project.json'), 'utf8')); },
    async heading(spread) { return (await app.project()).spreads.find((s) => s.id === spread)?.params?.heading; },
    /** Ends the service by the pid the app reports, after making sure it is the app's own child. */
    async kill() {
      const { pid } = await app.service();
      const own = (await run('/bin/ps', ['-o', 'ppid=,command=', '-p', String(pid)])).stdout.trim();
      assert.ok(own.startsWith(String(child.pid) + ' ') && own.includes('worker.mjs'), 'not the app\'s own service: ' + own);
      process.kill(pid, 'SIGKILL');
      return pid;
    },
    async finish() {
      sampling = false;
      await sampler;
      if (app.running()) { try { process.kill(-child.pid, 'SIGKILL'); } catch { /* gone */ } }
      for (const pid of seen.keys()) if (alive(pid)) { try { process.kill(pid, 'SIGKILL'); } catch { /* gone */ } }
    },
    /** Closes the window the way a user does and returns what was left of the app's tree. */
    async quit() {
      await request({ cmd: 'close' }, 10_000).catch(() => {});
      const ended = await Promise.race([exited.then(() => true), sleep(30_000, false)]);
      assert.ok(ended, 'the app did not quit\n' + log.slice(-2000));
      await sleep(1500);
      const left = [...seen.keys()].filter((pid) => alive(pid));
      sampling = false;
      await sampler;
      return left.map((pid) => seen.get(pid).command);
    },
  };
  launched.push(app);
  return app;
}
const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };

/** Waits for the window to be usable on a new service (not the one with pid `old`). */
async function recovered(app, old, restarts) {
  const { book, service } = await app.until('the window to recover', async () => {
    const [book, service] = [await app.sidebar(), await app.service()];
    return { book, service, summary: { ready: book.ready, rendered: book.rendered, aligned: book.aligned, selection: book.selection, ...service } };
  }, ({ book, service }) => service.phase === 'running' && service.restarts >= restarts && service.pid !== old && service.acceptsEdits
      && book.ready && book.rendered && book.aligned && !service.inspectorBusy && !service.sidebarBusy);
  assert.ok(!alive(old), 'the old service is gone');
  return { book, service };
}

/** Waits for the window to show it is reconnecting (the dead service is known, the new one not yet open). */
const reconnecting = (app) => app.until('the reconnecting state', () => app.service(),
  (service) => service.phase !== 'running' || !service.acceptsEdits, 20_000);

/** Waits for a page to be open in the full Chrome of the app's service, which only a Book check or an export starts. */
async function bookCheckPage(app) {
  const service = (await app.service()).pid;
  const deadline = Date.now() + 60_000;
  while (Date.now() < deadline) {
    const { stdout } = await run('/bin/ps', ['-axwwo', 'pid=,ppid=,command='], { maxBuffer: 1 << 24 });
    const all = stdout.split('\n').map((line) => /^\s*(\d+)\s+(\d+)\s+(.*)$/.exec(line)).filter(Boolean)
      .map(([, pid, ppid, command]) => ({ pid: Number(pid), ppid: Number(ppid), command }));
    const chrome = all.find(({ ppid, command }) => ppid === service && command.includes('Google Chrome for Testing'));
    if (chrome && all.some(({ ppid, command }) => ppid === chrome.pid && command.includes('--type=renderer'))) return;
    await sleep(10);
  }
  throw new Error('No Book check opened a page');
}

const TITLE = 1;
const results = [];
const note = (message) => { results.push(message); console.log(message); };

const starterHeading = JSON.parse(await readFile(join(root, 'tests/compat/books/starter/project.json'), 'utf8'))
  .spreads.find((spread) => spread.id === 'coast').params.heading;

/** Selects the Chapter opener (the coast) and returns its sheet number. */
async function toCoast(app) {
  const first = await app.sidebar();
  const sheet = first.ids.indexOf('coast');
  await app.request({ cmd: 'sidebar', op: 'select', sheet });
  await app.settled('the coast sheet');
  return sheet;
}

/** Opens the Heading's inline editor on the coast sheet, puts the caret at its end and types `text`. The text sits in
 *  the editor, unsaved, once the app has copied the page's backup out. */
async function typeInHeading(app, sheet, text) {
  const state = await app.until('the coast inspector', () => app.inspector('state'),
    (form) => form.sheet === sheet && form.contents?.some((item) => item.kind === 'text' && item.label === 'Heading') && !form.busy);
  await app.inspector('selectContent', { id: state.contents.find((item) => item.kind === 'text' && item.label === 'Heading').id });
  // The editor is a frame of its own, so the page is asked for where it is and for the text the app's bar state carries.
  const field = () => app.request({ cmd: 'eval', script: `(() => {
    const box = document.querySelector('.inline-text-editor iframe')?.getBoundingClientRect();
    return JSON.stringify({ text: window.__imageflowEditBar?.getState().draft?.text,
      x: box && (box.x + box.width / 2) / innerWidth, y: box && (box.y + box.height / 2) / innerHeight });
  })()` }).then((reply) => JSON.parse(reply.result));
  const focus = await app.until('the Heading field', field, (value) => value.text !== undefined && value.x > 0, 30_000);
  await sleep(500);
  await app.request({ cmd: 'surface', click: true, x: focus.x, y: focus.y });
  await sleep(300);
  await app.request({ cmd: 'surface', text });
  await app.until('the typed text to be backed up', () => app.service('drafts'), (value) => value.drafts.includes(text), 30_000);
}

/** The banner's text once the window runs again on a service. */
const bannerOf = async (app) => (await app.service()).banner;

try {
  // 1. Idle ------------------------------------------------------------------------------------------------------------
  const a = await launch('a');
  const opened = await a.settled('the book to open');
  const COAST = opened.book.ids.indexOf('coast');
  assert.ok(COAST > 0 && opened.book.selection === TITLE, 'the starter opens on its title spread: ' + JSON.stringify(opened.book.ids));
  const before = opened.service.pid;
  assert.equal(opened.service.restarts, 0);
  assert.equal(await a.kill(), before);
  const during = await reconnecting(a);
  assert.equal(during.acceptsEdits, false, 'no edit is accepted while reconnecting: ' + JSON.stringify(during));
  const back = await recovered(a, before, 1);
  assert.equal(back.book.selection, TITLE, 'the same sheet is selected again');
  assert.equal(back.book.ids.length, opened.book.ids.length, 'the same book');
  assert.match(back.service.banner, /restart/i, 'the window says it restarted: ' + back.service.banner);
  assert.doesNotMatch(back.service.banner, /sav(e|ed|ing)/i, 'an idle kill, with nothing edited, shows no warning about a save: ' + back.service.banner);
  assert.equal(back.service.undo, false, 'Undo is off, the history died with the service');
  assert.equal(back.service.redo, false);
  assert.equal(await a.heading('title'), 'Along the coast', 'the book is unchanged by the restart');
  await a.inspector('set', { key: 'heading', value: 'After the restart' });
  await a.until('the change to be saved', () => a.heading('title'), (value) => value === 'After the restart');
  const edited = await a.settled('the edit to settle');
  assert.equal(edited.service.undo, true, 'the edit made after the restart can be undone');
  note('idle kill: reconnected, the same sheet, Undo off, a later edit reached the disk');

  // 2. Text in an inline editor -----------------------------------------------------------------------------------------
  if (!webkit) {
    const coast = await toCoast(a);
    const startedWith = await a.heading('coast');
    const typed = 'Typed before the service died';
    await typeInHeading(a, coast, typed);
    // The click put the caret at the end of the heading, so the field now reads what it did plus what was typed.
    const pid2 = await a.kill();
    await reconnecting(a);
    const back2 = await recovered(a, pid2, 2);
    // The field was as the text started from: the text is in the book itself, not only kept for the editor to offer.
    await a.until('the typed text to be saved', () => a.heading('coast'), (value) => value === startedWith + typed, 60_000);
    assert.match(back2.service.banner, /Your text in “Heading” was saved/, back2.service.banner);
    assert.ok(!(await a.service('drafts')).drafts.includes(typed), 'the saved text is not kept as unsaved');
    await a.service('dismiss');
    note('text typed in the Heading editor: saved into the book, and its backup forgotten');
  }
  assert.deepEqual(await a.quit(), [], 'quitting leaves no process behind');
  note('quit after two restarts left no process behind');

  // 3. An Inspector change waiting behind the live editor's save ---------------------------------------------------------
  const b = await launch('b');
  const openedB = await b.settled('the second book to open');
  const COASTB = await toCoast(b);
  const oldHeading = await b.heading('coast');
  const pidB = openedB.service.pid;
  // The change queues behind the save of the live sheet; the service ends while that save is out. The edit was never
  // sent, so the book has the old value and the window applies it.
  assert.equal((await b.killWith('setAndKill', { key: 'heading', value: 'Waiting' })).killed, pidB);
  const backB = await recovered(b, pidB, 1);
  assert.equal(backB.service.inspectorBusy, false, 'the Inspector is not stuck busy');
  await b.until('the waiting change to be applied', () => b.heading('coast'), (value) => value === 'Waiting');
  assert.match(backB.service.banner, /Your change to “Heading” had not been saved\. It is saved now\./, backB.service.banner);
  assert.doesNotMatch(backB.service.banner, /being saved|heading/, 'no warning about a save nothing was edited in, and the label, not the key: ' + backB.service.banner);
  assert.equal(oldHeading, starterHeading);
  await b.settled('the book after the waiting change');
  note('inspector change waiting behind the live editor\'s save: applied after the restart, and the notice says so');

  // 3b. The same, killed at a varying moment: whichever side of the save it lands on, the book holds the old or the new
  const delay = Math.floor(Math.random() * 150);
  await b.inspector('set', { key: 'heading', value: 'In flight' });
  await sleep(delay);
  const pidB2 = (await b.service()).pid;
  assert.equal(await b.kill(), pidB2);
  const backB2 = await recovered(b, pidB2, 2);
  const onDisk = await b.heading('coast');
  assert.ok(onDisk === 'Waiting' || onDisk === 'In flight', 'the book holds the old or the new value: ' + onDisk);
  assert.equal(backB2.service.inspectorBusy, false);
  await b.inspector('set', { key: 'heading', value: 'After the kill' });
  await b.until('the following change to be saved', () => b.heading('coast'), (value) => value === 'After the kill');
  await b.settled('the following change to settle');
  note('change in flight (killed ' + delay + ' ms after it): the book held ' + JSON.stringify(onDisk) + '; notice '
    + JSON.stringify(backB2.service.banner.split('\n').slice(1)) + '; the next change was saved');

  // 4. A loop ---------------------------------------------------------------------------------------------------------
  // Two deaths have been counted in this minute: the third stops.
  let pid = (await b.service()).pid;
  await b.service('dismiss');
  assert.equal(await b.kill(), pid, 'the third death in a minute');
  const stopped = await b.until('the window to give up', () => b.service(), (service) => service.phase === 'stopped', 60_000);
  assert.equal(stopped.acceptsEdits, false);
  assert.ok(stopped.buttons.includes('Try Again') && stopped.buttons.includes('Close Book'), JSON.stringify(stopped.buttons));
  assert.ok(stopped.reason && stopped.banner.includes(stopped.reason.slice(0, 30)), 'the stop message gives the reason: ' + JSON.stringify(stopped));
  await sleep(2500);
  assert.equal((await b.service()).phase, 'stopped', 'it does not start again by itself');
  assert.equal((await b.service()).restarts, stopped.restarts, 'no restart loop');
  assert.equal(await b.heading('coast'), 'After the kill', 'the book on disk is what was saved');
  await b.service('retry');
  const retried = await recovered(b, pid, stopped.restarts + 1);
  await b.inspector('set', { key: 'heading', value: 'After Try Again' });
  await b.until('a change after Try Again to be saved', () => b.heading('coast'), (value) => value === 'After Try Again');
  note('three deaths in a minute: stopped with ' + JSON.stringify(stopped.reason) + ' and ' + JSON.stringify(stopped.buttons)
    + '; Try Again works (restarts ' + retried.service.restarts + ')');

  // 5. Close while reconnecting ----------------------------------------------------------------------------------------
  await b.settled('the window after Try Again');
  // In the WebKit build the Book check is a page in a Chrome of the service's own, which does not end by itself when
  // the service dies with that page open (chromium.ts): the service is killed exactly then.
  if (webkit) {
    await b.inspector('set', { key: 'heading', value: 'Checked' });
    await bookCheckPage(b);
  }
  const pidClose = (await b.service()).pid;
  await b.kill();
  await reconnecting(b);
  assert.deepEqual(await b.quit(), [], 'closing while reconnecting leaves no process behind');
  assert.ok(!alive(pidClose));
  note('closing the window while it reconnects left no process behind');

  // 6. Edits waiting behind the save: a structural edit, and a dropped import ------------------------------------------
  const g = await launch('g');
  const openedG = await g.settled('the book to open');
  const sheetsBefore = openedG.book.ids.length;
  const pidG = openedG.service.pid;
  assert.equal((await g.killWith('duplicateAndKill', { sheet: TITLE })).killed, pidG);
  const backG = await recovered(g, pidG, 1);
  assert.equal(backG.book.ids.length, sheetsBefore, 'the duplicate was not made');
  assert.match(backG.service.banner, /Duplicate Spread was not applied, because the document service stopped first/, backG.service.banner);
  assert.doesNotMatch(backG.service.banner.split('\n').find((line) => line.includes('Duplicate Spread')), /may not have been/,
    'an edit that was never sent is not "maybe": ' + backG.service.banner);
  assert.doesNotMatch(backG.service.banner, /being saved|during the save/, 'no warning about a save nothing was edited in: ' + backG.service.banner);
  note('Duplicate Spread waiting behind the save: not applied, and the notice names it');

  const photosBefore = Object.keys(JSON.parse(await readFile(join(g.book, 'photos.json'), 'utf8'))).length;
  const incoming = join(dir, 'incoming');
  await mkdir(incoming, { recursive: true });
  await cp(join(root, 'tests/compat/books/starter/photos/aurora.jpg'), join(incoming, 'extra-aurora.jpg'));
  await g.service('dismiss');
  assert.equal((await g.killWith('importAndKill', { paths: [join(incoming, 'extra-aurora.jpg')] })).killed, backG.service.pid);
  const backG2 = await recovered(g, backG.service.pid, 2);
  assert.match(backG2.service.banner, /The import was not applied, because the document service stopped first/, backG2.service.banner);
  const photosAfter = Object.keys(JSON.parse(await readFile(join(g.book, 'photos.json'), 'utf8'))).length;
  assert.equal(photosAfter, photosBefore, 'no photo came in');
  note('dropped import waiting behind the save: not applied, and the notice names it');
  assert.deepEqual(await g.quit(), [], 'quitting leaves no process behind');

  // 7. A second death while the book opens again --------------------------------------------------------------------------
  const h = await launch('h');
  const openedH = await h.settled('the book to open');
  const pidH = openedH.service.pid;
  await h.kill();
  const second = await h.until('a new service to start', () => h.service(), (service) => service.pid !== pidH && service.pid > 0 && !service.acceptsEdits, 30_000);
  const phases = new Set();
  assert.equal(await h.kill(), second.pid, 'the new service dies before it opens the book');
  const backH = await h.until('the window to recover from two deaths', async () => {
    const [book, service] = [await h.sidebar(), await h.service()];
    phases.add(service.phase);
    return { book, service, summary: service };
  }, ({ book, service }) => service.phase === 'running' && service.restarts >= 2 && service.acceptsEdits && book.ready && book.rendered && book.aligned
    && service.pid !== second.pid);
  assert.ok(!phases.has('stopped'), 'the window never stopped: ' + [...phases]);
  assert.ok(backH.service.restarts >= 2);
  note('second death while the book opens again: restarted, never stopped (restarts ' + backH.service.restarts + ')');
  assert.deepEqual(await h.quit(), []);

  // 8. Text typed into an Inspector field -----------------------------------------------------------------------------------
  // (The title spread is selected: its Heading is a field of the Inspector's form.)
  const m = await launch('m');
  const idleM = await m.settled('the book to open');
  const titleHeading = await m.heading('title');
  await m.inspector('type', { key: 'heading', text: ' and more' });
  await sleep(300);
  const pidM = idleM.service.pid;
  assert.equal((await m.killWith('kill')).killed, pidM);
  const backH2 = await recovered(m, pidM, 1);
  await m.until('the typed Inspector text to be applied', () => m.heading('title'), (value) => value === titleHeading + ' and more', 60_000)
    .catch((error) => { throw new Error(error.message + '\nbanner: ' + backH2.service.banner); });
  assert.match(backH2.service.banner, /Your change to “Heading” had not been saved\. It is saved now\./, backH2.service.banner);
  assert.equal(backH2.service.inspectorBusy, false);
  note('text typed in an Inspector field, uncommitted: applied after the restart (' + JSON.stringify(backH2.service.banner.split('\n').slice(1)) + ')');
  assert.deepEqual(await m.quit(), []);

  // 8b. A resend the service refuses, and a long text whose field changed outside ----------------------------------------
  const n = await launch('n');
  const openedN = await n.settled('the book to open');
  const headingN = await n.heading('title');
  const tooLong = 'x'.repeat(100);
  assert.equal((await n.killWith('setAndKill', { key: 'heading', value: tooLong })).killed, openedN.service.pid);
  const backN = await recovered(n, openedN.service.pid, 1);
  assert.equal(await n.heading('title'), headingN, 'the book did not take the text');
  assert.match(backN.service.banner, /Your change to “Heading” was not saved: \S/, 'the service\'s own reason is given: ' + backN.service.banner);
  assert.doesNotMatch(backN.service.banner, /because the document service stopped first/, 'it did reach the service: ' + backN.service.banner);
  assert.ok(backN.service.banner.includes(tooLong.slice(0, 40)), 'the text is shown: ' + backN.service.banner);
  assert.ok(backN.service.buttons.includes('Copy Text'), JSON.stringify(backN.service.buttons));
  note('a resend the service refuses: its own reason is in the notice, with the text and Copy Text');

  await n.service('dismiss');
  const longText = 'y'.repeat(350);
  await n.settled('the window to settle again');
  await n.inspector('type', { key: 'heading', text: longText });
  await sleep(300);
  const pidN = (await n.service()).pid;
  assert.equal((await n.killWith('kill')).killed, pidN);
  // The book changes while no service runs: the field holds something that is neither the old text nor the typed one.
  const projectFile = join(n.book, 'project.json');
  const project = JSON.parse(await readFile(projectFile, 'utf8'));
  project.spreads.find((spread) => spread.id === 'title').params.heading = 'Changed outside';
  await writeFile(projectFile, JSON.stringify(project, null, 2) + '\n');
  const backN2 = await recovered(n, pidN, 2);
  assert.equal(await n.heading('title'), 'Changed outside', 'the outside change stays');
  assert.match(backN2.service.banner, /Your change to “Heading” was not saved, because the field holds something else now/, backN2.service.banner);
  assert.ok(backN2.service.buttons.includes('Copy Text'), JSON.stringify(backN2.service.buttons));
  assert.ok(!backN2.service.banner.includes(longText), 'the banner shows it shortened');
  const kept = (await n.service('drafts')).drafts;
  assert.ok(kept.includes(longText), 'the whole text is kept as a draft of the field');
  const clipboard = execFileSync('pbpaste', { encoding: 'utf8' });
  try {
    assert.equal((await n.service('copy')).pressed, true);
    assert.equal(execFileSync('pbpaste', { encoding: 'utf8' }), headingN + longText, 'Copy Text puts the whole text on the pasteboard');
  } finally {
    execFileSync('pbcopy', { input: clipboard });
  }
  note('a 350-character text whose field changed outside: kept whole as a draft, shortened in the notice, whole through Copy Text');
  assert.deepEqual(await n.quit(), []);

  // 9. A crop editor that was open ----------------------------------------------------------------------------------------
  if (!webkit) {
    const j = await launch('j');
    const openedJ = await j.settled('the book to open');
    await j.request({ cmd: 'surface', click: true, x: 0.73, y: 0.32 });
    await j.until('the crop editor', () => j.request({ cmd: 'eval', script: `window.__imageflowEditBar?.getState().kind ?? ''` }),
      (value) => value.result === 'crop', 15_000);
    const pidJ = openedJ.service.pid;
    assert.equal(await j.kill(), pidJ);
    const backJ = await recovered(j, pidJ, 1);
    assert.match(backJ.service.banner, /The crop editor was open: anything you changed in it was not saved/, backJ.service.banner);
    note('crop editor open: the notice says its changes were not saved');
    assert.deepEqual(await j.quit(), []);

    // 10. Saved text leaves the app's copy --------------------------------------------------------------------------------
    const k = await launch('k');
    await k.settled('the book to open');
    const sheetK = await toCoast(k);
    const startedK = await k.heading('coast');
    const lastWordsK = 'Saved by quitting';
    await typeInHeading(k, sheetK, lastWordsK);
    const fileK = (await k.service('drafts')).file;
    assert.ok(fileK.startsWith(join(dir, 'k', 'work')), 'the backups of a test run stay under its work folder: ' + fileK);
    await readFile(fileK, 'utf8').then((text) => assert.ok(text.includes(lastWordsK), 'the app copied the text out while it was typed'));
    assert.equal((await stat(fileK)).mode & 0o777, 0o600, 'the file is private');
    assert.deepEqual(await k.quit(), []);
    assert.equal((await readFile(join(dir, 'k', 'Mine.imageflow/project.json'), 'utf8')).includes(startedK + lastWordsK), true, 'quitting saved the text');
    // The last draft gone, the file goes with it.
    assert.equal(await stat(fileK).then(() => true, () => false), false, 'no draft is kept as unsaved, so no file is: ' + fileK);
    note('text saved by quitting: the app\'s copy of it, and its file, are gone');

    // 11. Unsaved text across a relaunch -----------------------------------------------------------------------------------
    // The page's own backup died with the app's browser cache; the app's copy of it did not.
    const c = await launch('c');
    await c.settled('the book to open');
    const sheetC = await toCoast(c);
    const lastWords = 'Typed before the app was killed';
    await typeInHeading(c, sheetC, lastWords);
    const servicePid = (await c.service()).pid;
    const fileC = (await c.service('drafts')).file;
    process.kill(c.child.pid, 'SIGKILL');
    await sleep(500);
    try { process.kill(servicePid, 'SIGKILL'); } catch { /* it ended with the app */ }
    await c.finish();
    assert.ok((await readFile(fileC, 'utf8')).includes(lastWords), 'the app kept the text in its own file');
    const d = await launch('c', { again: true });
    const openedD = await d.settled('the book to open again');
    await d.request({ cmd: 'sidebar', op: 'select', sheet: openedD.book.ids.indexOf('coast') });
    await d.settled('the coast sheet');
    const stored = await d.request({ cmd: 'eval', script: `localStorage.getItem('imageflow.inline-text-drafts') ?? ''` });
    assert.ok(stored.result.includes(lastWords), 'the new editor page holds the text before any field opens: ' + stored.result.slice(0, 300));
    const coastD = await d.until('the coast inspector', () => d.inspector('state'),
      (state) => state.contents?.some((item) => item.kind === 'text' && item.label === 'Heading') && !state.busy);
    await d.inspector('selectContent', { id: coastD.contents.find((item) => item.kind === 'text' && item.label === 'Heading').id });
    // The editor (not its frame, which only draws the field) is part of the page, and so is the offer it makes.
    const offered = await d.until('the editor to offer the text', () => d.request({ cmd: 'eval',
      script: `document.querySelector('.inline-text-restore')?.textContent ?? ''` }), (value) => value.result.includes(lastWords), 30_000);
    note('text typed before the whole app was killed: kept in the app\'s file, put into the next run\'s page, and the editor offered it: '
      + JSON.stringify(offered.result.slice(0, 120)));
    assert.deepEqual(await d.quit(), [], 'quitting leaves no process behind');
  }

  console.log('\nservice-restart: ' + results.length + ' scenarios passed' + (webkit ? ' (WebKit: without the typed-text and crop scenarios)' : ''));
} catch (error) {
  for (const app of launched) console.error('--- app ' + app.label + ' log (tail) ---\n' + app.log().slice(-3000));
  throw error;
} finally {
  for (const app of launched) await app.finish();
  await rm(dir, { recursive: true, force: true });
}
