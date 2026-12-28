// Starts the built app on a copy of a book in a temporary folder, with a home and user data of its own, and sends it the test commands of
// mac/Sources/App/DocumentTestControl.swift. `withApp` is for the checks of one window.
import { execFileSync, spawn } from 'node:child_process';
import { constants } from 'node:fs';
import { cp, mkdir, mkdtemp, realpath, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

// Scripts for the page of the book's window, which has them in mac/web/sheet/testHook.ts.
/** A promise of the book the page has; none while it loads. */
export const pageBook = 'Promise.resolve(window.__imageflowSheetTest?.book())';
/** A function that opens the editor of a box or field, as the app's Inspector has the page do. */
export const pageSelect = 'window.__imageflowSheetTest.select';
/** A function that opens an editor by its name, or that of an element, as the app has the page do for its book settings. */
export const pageOpenEditor = 'window.__imageflowSheetTest.openEditor';
/** What the user edits on the page, as the page tells the app; empty for nothing. */
export const pageEditing = '(window.__imageflowSheetTest?.editing() ?? "")';

/** The processes an app has started for its pages. */
export function helpersOf({ pid }) {
  try { return execFileSync('/usr/bin/pgrep', ['-P', String(pid)], { encoding: 'utf8' }).trim().split('\n').map(Number); } catch { return []; }
}
/** Deletes the folder of an app that has ended. Its helpers (`helpersOf`, asked while it ran) can outlive it by a second and write their log there, so they go first. */
export async function clearAway(folder, helpers) {
  const isAlive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };
  for (const end = Date.now() + 10_000; helpers.some(isAlive) && Date.now() < end;) await sleep(20);
  await rm(folder, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}

/** `source`: the book, or null for the app without one. `prepare` gets the folders, and what the app is started with, before it starts. `bundle`: another build than that of mac/build.sh. */
export async function launch({ source = 'sample/starter', env = {}, args = [], prepare, bundle = '.build/mac/ImageFlow.app' } = {}) {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-app-')));
  const home = join(work, 'home'), copies = join(work, 'copies'), userData = join(home, 'Library/Application Support/ImageFlow'), book = join(copies, 'books/Book.imageflow');
  for (const folder of [userData, join(copies, 'books'), join(work, 'app')]) await mkdir(folder, { recursive: true });
  if (source) {
    await cp(source, book, { recursive: true, mode: constants.COPYFILE_FICLONE, filter: (path) => basename(path) !== 'node_modules' });
    if (source === 'sample/starter') await cp('sample/shared/photos', join(book, 'photos'), { recursive: true });
  }
  const given = ['--work', join(work, 'app'), '--user-data', userData, '--copies', copies,
    '--use-mock-keychain', '--disable-background-networking', ...source ? ['--book', book] : [], '-ApplePersistenceIgnoreState', 'YES', ...args];
  const variables = { IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_TEST_HOME: home, IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_USER_DATA: join(work, 'user') };
  await prepare?.({ work, home, userData, book, args: given, env: variables });
  const child = spawn(resolve(bundle, 'Contents/MacOS/ImageFlow'), given, {
    env: { ...process.env, ...variables, ...env },
    stdio: ['pipe', 'ignore', 'pipe'] });
  const app = { child, work, home, userData, book, log: '', ended: undefined }, waiting = new Map();
  let helpers = [];
  let last = 0;
  child.on('exit', (code, signal) => { app.ended = { code, signal }; for (const answer of waiting.values()) answer({ error: 'The app has ended' }); });
  createInterface({ input: child.stderr }).on('line', (line) => {
    if (!line.startsWith('TEST ')) { app.log += line + '\n'; return; }
    const reply = JSON.parse(line.slice(5));
    waiting.get(reply.id)?.(reply);
    waiting.delete(reply.id);
  });
  /** One command to the app; `inWindow` one to the book's window (TestControl.swift). */
  app.ask = (command, seconds = 30) => new Promise((done, failed) => {
    if (command.cmd === 'quit') helpers = helpersOf(child);
    const id = ++last, late = setTimeout(() => failed(new Error('No answer to ' + JSON.stringify(command))), seconds * 1000);
    waiting.set(id, (reply) => { clearTimeout(late); if (reply.error) failed(new Error(reply.error + ', for ' + JSON.stringify(command))); else done(reply); });
    child.stdin.write(JSON.stringify({ book: 'Book', ...command, id }) + '\n');
  });
  app.inWindow = (command) => app.ask({ cmd: 'window', command });
  app.until = async (what, read, seconds = 30) => {
    for (const end = Date.now() + seconds * 1000; ;) {
      if (app.ended) throw new Error('The app has ended (' + JSON.stringify(app.ended) + ')\n' + app.log.slice(-1500));
      const value = await read();
      if (value) return value;
      if (Date.now() > end) throw new Error('Not within ' + seconds + ' s: ' + what);
      await sleep(60);
    }
  };
  /** The book's document. A template that is not the app's own and wants to reach sites asks whether to trust it: the answer is no. */
  app.document = async () => {
    const [document] = (await app.ask({ cmd: 'state' })).documents;
    if (document?.sheets.some(({ buttons }) => buttons.includes('Not Now'))) await app.ask({ cmd: 'press', title: 'Not Now' });
    return document;
  };
  /** The book is open and its page runs. */
  app.opened = () => app.until('the book is open', async () => (await app.document())?.page, 60);
  app.stop = async () => {
    if (!app.ended) { helpers = helpersOf(child); child.kill('SIGKILL'); await app.until('the app has ended', () => app.ended, 5).catch(() => {}); }
    await clearAway(work, helpers);
  };
  return app;
}

/**
 * Opens a copy of the starter book, changed by `prepare(book)`, and gives `use` its window: `request` sends a command of TestControl.swift, and
 * `until` waits for a value that `done` accepts. The app and its folder go in the end.
 */
export async function withApp({ prepare, bundle } = {}, use) {
  const app = await launch({ bundle, prepare: ({ book }) => prepare?.(book) });
  try {
    const window = {
      child: app.child, book: app.book, ask: app.ask, request: app.inWindow, log: () => app.log,
      /** The value of an expression in the editor page. */
      evaluate: async (expression) => JSON.parse((await app.inWindow({ cmd: 'eval', script: `(async () => JSON.stringify(await (${expression}) ?? null))()` })).result),
      async until(what, read, done = Boolean, timeout = 60_000) {
        let last;
        try { return (await app.until(what, async () => { last = { value: await read() }; return done(last.value) && last; }, timeout / 1000)).value; }
        catch (error) { throw new Error(error.message + '\nLast: ' + JSON.stringify(last?.value)); }
      },
      settled: (more = () => true) => window.until('the app settling', () => app.inWindow({ cmd: 'sidebar', op: 'state' }),
        (now) => now.ready && now.rendered && now.aligned && more(now), 120_000),
      async quit() {
        // The app does not quit under a sheet, and a template that the check has changed asks for trust again.
        await app.until('no sheet on the window', async () => !(await app.document())?.sheets.length, 10);
        await app.ask({ cmd: 'quit' });
        for (const end = Date.now() + 15_000; !app.ended && Date.now() < end;) await sleep(50);
        if (app.ended?.code !== 0) throw new Error('The app did not quit: ' + JSON.stringify(app.ended ?? 'it runs'));
      },
    };
    await app.opened();
    return await use(window);
  } finally {
    await app.stop();
  }
}
