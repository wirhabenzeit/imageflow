// When the document service ends by itself, the window starts a new one, opens the same book again and carries on. The
// app runs on a disposable copy of the starter book edited in place (so its writer lock and save journal are real), and
// the check ends the service by the pid the app itself reports (checked to be the app's own child), never by name.
//
//  1. Idle: the service is killed; the window shows it is reconnecting, then the book is usable again and a later
//     Inspector change reaches the disk. Undo and Redo are both off (the history died with the service).
//  2. Typing: the service is killed while the Heading's inline editor holds text that was never saved; the text ends up
//     in the book (or, when the field changed meanwhile, offered by the editor's own recovery), never silently gone.
//  3. In flight: the service is killed right after an Inspector change; the book then holds the old or the new value,
//     the Inspector is not stuck, and the next change is saved.
//  4. A loop: three deaths within a minute stop the restarts with a message, "Try Again" and "Close Book"; Try Again
//     starts a service that works.
//  5. Quit: closing the window afterwards leaves no process of the app behind, also when it closes while reconnecting.
//  6. Relaunch: the app is ended with text typed; its next run's editor offers that text (the page's own backup died with
//     the browser cache, the app's copy of it did not).
//
// Usage: npm run build && bash mac/build.sh && node mac/checks/service-restart.mjs (opens windows; the Mac must be
// unlocked). `--webkit`, after `bash mac/build.sh --webkit`, runs the WebKit build and leaves out the two cases that type
// into the editor (2 and 6). Not in the PR checks.
import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { cp, mkdir, mkdtemp, readFile, rm } from 'node:fs/promises';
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

/** The app with a fresh copy of the starter book. Nothing here touches the account's own ImageFlow folder. */
async function launch(label, { again = false } = {}) {
  const home = join(dir, label, 'home');
  await mkdir(join(home, 'tmp'), { recursive: true });
  const book = join(dir, label, 'Mine.imageflow');
  if (!again) await cp(join(root, 'tests/compat/books/starter'), book, { recursive: true });
  const env = { ...process.env, HOME: home, CFFIXED_USER_HOME: home, TMPDIR: join(home, 'tmp') + '/',
    IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_PREVIEW_CACHE: join(dir, label, 'cache'),
    IMAGEFLOW_DRAFT_STORE: join(dir, label, 'inline-drafts.json'), IMAGEFLOW_EDIT: book, IMAGEFLOW_EDIT_LAUNCH: '1' };
  delete env.IMAGEFLOW_BOOK;
  const child = spawn(join(bundle, 'Contents/MacOS/ImageFlow'),
    ['--work', join(dir, label, 'work'), '--node', process.execPath, '--service', join(root, 'mac/service/worker.mjs'),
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

const TITLE = 1;
const results = [];
const note = (message) => { results.push(message); console.log(message); };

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
  assert.equal(back.service.undo, false, 'Undo is off, the history died with the service');
  assert.equal(back.service.redo, false);
  assert.equal(await a.heading('title'), 'Along the coast', 'the book is unchanged by the restart');
  await a.inspector('set', { key: 'heading', value: 'After the restart' });
  await a.until('the change to be saved', () => a.heading('title'), (value) => value === 'After the restart');
  const edited = await a.settled('the edit to settle');
  assert.equal(edited.service.undo, true, 'the edit made after the restart can be undone');
  note('1. idle kill: reconnected, the same sheet, a later edit reached the disk');

  if (!webkit) {
    // 2. Text in an inline editor ----------------------------------------------------------------------------------------
    await a.request({ cmd: 'sidebar', op: 'select', sheet: COAST });
    await a.settled('the coast sheet');
    const coast = await a.until('the coast inspector', () => a.inspector('state'),
      (state) => state.sheet === COAST && state.contents?.some((item) => item.kind === 'text' && item.label === 'Heading') && !state.busy);
    const startedWith = await a.heading('coast');
    const heading = coast.contents.find((item) => item.kind === 'text' && item.label === 'Heading');
    await a.inspector('selectContent', { id: heading.id });
    await a.until('the Heading editor', () => a.request({ cmd: 'eval', script: `document.querySelector('.inline-text-editor') ? 'open' : 'none'` }),
      (value) => value.result === 'open', 30_000);
    const typed = 'Typed before the service died';
    // The editor is a frame of its own, so the page is asked for where it is and for the text the app's bar state carries.
    const field = () => a.request({ cmd: 'eval', script: `(() => {
      const box = document.querySelector('.inline-text-editor iframe')?.getBoundingClientRect();
      return JSON.stringify({ text: window.__imageflowEditBar?.getState().draft?.text,
        x: box && (box.x + box.width / 2) / innerWidth, y: box && (box.y + box.height / 2) / innerHeight });
    })()` }).then((reply) => JSON.parse(reply.result));
    const focus = await a.until('the Heading field', field, (state) => state.text !== undefined && state.x > 0, 30_000);
    await sleep(500);
    await a.request({ cmd: 'surface', click: true, x: focus.x, y: focus.y });
    await sleep(300);
    await a.request({ cmd: 'surface', text: typed });
    // The app copies the page's backup out while the editor is open; wait for it to have the text.
    await a.until('the typed text to be backed up', () => a.service('drafts'), (value) => value.drafts.includes(typed), 30_000).catch(async (error) => {
      const page = await a.request({ cmd: 'eval', script: `JSON.stringify({ bar: window.__imageflowEditBar?.getState?.(), store: localStorage.getItem('imageflow.inline-text-drafts'),
        editor: document.querySelector('.inline-text-editor')?.outerHTML.slice(0, 600), active: document.activeElement?.outerHTML.slice(0, 200) })` });
      throw new Error(error.message.slice(0, 300) + '\nPAGE ' + page.result);
    });
    // The click put the caret at the end of the heading, so the field now reads what it did plus what was typed.
    const expected = startedWith + typed;
    const pid2 = await a.kill();
    await reconnecting(a);
    const back2 = await recovered(a, pid2, 2);
    // The text is in the book, or the editor offers it.
    const outcome = await a.until('the typed text to be saved or offered', async () => {
      const saved = await a.heading('coast');
      const offered = (await a.request({ cmd: 'eval', script: `document.querySelector('.inline-text-restore') ? document.querySelector('.inline-text-restore').textContent : ''` })).result;
      const kept = (await a.service('drafts')).drafts.includes(typed);
      return { saved, offered, kept };
    }, ({ saved, offered, kept }) => saved === expected || offered.includes(typed) || kept, 60_000);
    assert.ok(outcome.saved === expected || outcome.offered || outcome.kept, 'the typed text is gone: ' + JSON.stringify(outcome));
    note('2. text typed in the Heading editor: ' + (outcome.saved === expected ? 'saved into the book' : 'offered by the editor')
      + ' (field was "' + startedWith + '"); banner: ' + JSON.stringify(back2.service.banner));
    await a.service('dismiss');
  }
  assert.deepEqual(await a.quit(), [], 'quitting leaves no process behind');
  note('5a. quit after two restarts left no process behind');

  // 3. An Inspector change in flight -----------------------------------------------------------------------------------
  const b = await launch('b');
  const openedB = await b.settled('the second book to open');
  const COASTB = openedB.book.ids.indexOf('coast');
  await b.request({ cmd: 'sidebar', op: 'select', sheet: COASTB });
  await b.settled('the coast sheet');
  const oldHeading = await b.heading('coast');
  const pidB = openedB.service.pid;
  await b.inspector('state');
  await b.inspector('set', { key: 'heading', value: 'In flight' });
  // Where in the change's round trip the service dies varies from run to run, and every one of them must end well.
  const delay = Math.floor(Math.random() * 150);
  await sleep(delay);
  assert.equal(await b.kill(), pidB);
  const backB = await recovered(b, pidB, 1);
  assert.equal(backB.service.inspectorBusy, false, 'the Inspector is not stuck busy');
  const onDisk = await b.heading('coast');
  assert.ok(onDisk === oldHeading || onDisk === 'In flight', 'the book holds the old or the new value: ' + onDisk);
  await b.inspector('set', { key: 'heading', value: 'After the kill' });
  await b.until('the following change to be saved', () => b.heading('coast'), (value) => value === 'After the kill');
  await b.settled('the following change to settle');
  note('3. change in flight (killed ' + delay + ' ms after it): the book held ' + JSON.stringify(onDisk) + ' (old ' + JSON.stringify(oldHeading) + '), notice '
    + JSON.stringify(backB.service.banner) + '; the Inspector worked and the next change was saved');

  // 4. A loop (the kill of case 3 is the first of the three deaths within the minute) ---------------------------------------------------------------------------------------------------------
  let pid = (await b.service()).pid;
  await b.service('dismiss');
  assert.equal(await b.kill(), pid);
  await recovered(b, pid, 2);
  pid = (await b.service()).pid;
  assert.equal(await b.kill(), pid, 'the third death in a minute');
  const stopped = await b.until('the window to give up', () => b.service(), (service) => service.phase === 'stopped', 60_000);
  assert.equal(stopped.acceptsEdits, false);
  assert.ok(stopped.buttons.includes('Try Again') && stopped.buttons.includes('Close Book'), JSON.stringify(stopped.buttons));
  assert.ok(stopped.reason && stopped.banner.includes(stopped.reason.slice(0, 30)), 'the stop message gives the reason: ' + JSON.stringify(stopped));
  await sleep(2500);
  assert.equal((await b.service()).phase, 'stopped', 'it does not start again by itself');
  assert.equal((await b.service()).restarts, stopped.restarts, 'no restart loop');
  const diskStopped = await b.heading('coast');
  assert.equal(diskStopped, 'After the kill', 'the book on disk is what was saved');
  await b.service('retry');
  const retried = await recovered(b, pid, stopped.restarts + 1);
  await b.inspector('set', { key: 'heading', value: 'After Try Again' });
  await b.until('a change after Try Again to be saved', () => b.heading('coast'), (value) => value === 'After Try Again');
  note('4. three deaths in a minute: stopped with ' + JSON.stringify(stopped.reason) + ' and ' + JSON.stringify(stopped.buttons)
    + '; Try Again works (restarts ' + retried.service.restarts + ')');

  // 5. Close while reconnecting ----------------------------------------------------------------------------------------
  await b.settled('the window after Try Again');
  const pidClose = (await b.service()).pid;
  await b.kill();
  await reconnecting(b);
  assert.deepEqual(await b.quit(), [], 'closing while reconnecting leaves no process behind');
  assert.ok(!alive(pidClose));
  note('5b. closing the window while it reconnects left no process behind');

  if (!webkit) {
    // 6. Unsaved text across a relaunch -----------------------------------------------------------------------------------
    // The page's own backup died with the app's browser cache; the app's copy brings it back to a field of the next run.
    const c = await launch('c');
    const openedC = await c.settled('the third book to open');
    const COASTC = openedC.book.ids.indexOf('coast');
    await c.request({ cmd: 'sidebar', op: 'select', sheet: COASTC });
    await c.settled('the coast sheet');
    const coastC = await c.until('the coast inspector', () => c.inspector('state'),
      (state) => state.sheet === COASTC && state.contents?.some((item) => item.kind === 'text' && item.label === 'Heading') && !state.busy);
    await c.inspector('selectContent', { id: coastC.contents.find((item) => item.kind === 'text' && item.label === 'Heading').id });
    const fieldC = () => c.request({ cmd: 'eval', script: `(() => {
      const box = document.querySelector('.inline-text-editor iframe')?.getBoundingClientRect();
      return JSON.stringify({ text: window.__imageflowEditBar?.getState().draft?.text,
        x: box && (box.x + box.width / 2) / innerWidth, y: box && (box.y + box.height / 2) / innerHeight });
    })()` }).then((reply) => JSON.parse(reply.result));
    const focusC = await c.until('the Heading field', fieldC, (state) => state.text !== undefined && state.x > 0, 30_000);
    await sleep(500);
    await c.request({ cmd: 'surface', click: true, x: focusC.x, y: focusC.y });
    await sleep(300);
    const lastWords = 'Typed before the app was killed';
    await c.request({ cmd: 'surface', text: lastWords });
    await c.until('the text to be backed up', () => c.service('drafts'), (value) => value.drafts.includes(lastWords), 30_000);
    // The whole app is ended, by the pid this run started (and its own service, found by the pid it reports).
    const servicePid = (await c.service()).pid;
    process.kill(c.child.pid, 'SIGKILL');
    await sleep(500);
    try { process.kill(servicePid, 'SIGKILL'); } catch { /* it ended with the app */ }
    await c.finish();
    const diskDrafts = await readFile(join(dir, 'c', 'inline-drafts.json'), 'utf8');
    assert.ok(diskDrafts.includes(lastWords), 'the app kept the text in its own file: ' + diskDrafts.slice(0, 300));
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
    note('6. text typed before the whole app was killed: kept in the app\'s file, put into the next run\'s page, and the editor offered it: '
      + JSON.stringify(offered.result.slice(0, 120)));
    assert.deepEqual(await d.quit(), [], 'quitting leaves no process behind');

  }
  console.log('\nservice-restart: all ' + results.length + ' checks passed');
} catch (error) {
  for (const app of launched) console.error('--- app ' + app.label + ' log (tail) ---\n' + app.log().slice(-3000));
  throw error;
} finally {
  for (const app of launched) await app.finish();
  await rm(dir, { recursive: true, force: true });
}
