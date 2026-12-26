// Starts the built app on a copy of a book in a temporary folder, with a home and user data of its own, and sends it the test commands of
// mac/Sources/App/DocumentTestControl.swift. For the checks that need nothing else (menus.mjs, settings.mjs).
import { spawn } from 'node:child_process';
import { constants } from 'node:fs';
import { cp, mkdir, mkdtemp, realpath, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as sleep } from 'node:timers/promises';

/** `source`: the book, or null for the app without one. `prepare` gets the folders before the app starts. */
export async function launch({ source = 'sample/starter', env = {}, prepare } = {}) {
  const work = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-app-')));
  const home = join(work, 'home'), copies = join(work, 'copies'), userData = join(home, 'Library/Application Support/ImageFlow'), book = join(copies, 'books/Book.imageflow');
  for (const folder of [userData, join(copies, 'books'), join(work, 'app')]) await mkdir(folder, { recursive: true });
  if (source) {
    await cp(source, book, { recursive: true, mode: constants.COPYFILE_FICLONE, filter: (path) => basename(path) !== 'node_modules' });
    if (source === 'sample/starter') await cp('sample/shared/photos', join(book, 'photos'), { recursive: true });
  }
  await prepare?.({ work, home, userData, book });
  const child = spawn(resolve('.build/mac/ImageFlow.app/Contents/MacOS/ImageFlow'), ['--work', join(work, 'app'), '--user-data', userData, '--copies', copies,
    '--use-mock-keychain', '--disable-background-networking', ...source ? ['--book', book] : [], '-ApplePersistenceIgnoreState', 'YES'], {
    env: { ...process.env, IMAGEFLOW_TEST_CONTROL: '1', IMAGEFLOW_TEST_HOME: home, IMAGEFLOW_PREVIEW_CACHE: join(work, 'cache'), IMAGEFLOW_SERVICE_USER_DATA: join(work, 'user'), ...env },
    stdio: ['pipe', 'ignore', 'pipe'] });
  const app = { work, home, userData, book, log: '', ended: undefined }, waiting = new Map();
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
  /** The book is open and its page runs. */
  app.opened = () => app.until('the book is open', async () => {
    const [document] = (await app.ask({ cmd: 'state' })).documents;
    if (document?.sheets.some(({ buttons }) => buttons.includes('Not Now'))) await app.ask({ cmd: 'press', title: 'Not Now' });
    return document?.page;
  }, 60);
  app.stop = async () => {
    if (!app.ended) { child.kill('SIGKILL'); await app.until('the app has ended', () => app.ended, 5).catch(() => {}); }
    await rm(work, { recursive: true, force: true, maxRetries: 5 });
  };
  return app;
}
