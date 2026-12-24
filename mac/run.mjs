// Builds and opens the native app on a disposable copy of the starter book.
// Usage: npm run build && node mac/run.mjs [--webkit | --swift-document] [--as-app] [--book PATH | --edit PATH [--state DIR]]
// --as-app starts the app through LaunchServices (`open`), as the Finder does: ImageFlow, not the terminal, is then the
// app macOS asks about Photos and about the folders the book and this checkout are in. Without it the app is a child of
// this shell and the terminal answers for it: Photos pictures then need a terminal that declares Photos use
// (NSPhotoLibraryUsageDescription), or macOS refuses the request or ends the app.
// --book PATH opens a copy of that .imageflow book instead of the starter; the original is never written.
// --edit PATH opens that book where it is: edits are saved into it, under the writer lock the desktop app takes.
// --swift-document runs the app that opens books as documents (mac/README.md). It has no edits in place through the service, so --book and the starter are
// copied into the work folder here, with a state folder of their own that goes with them. A book opened with --edit, or by File > Open, has its state in
// ImageFlow's folder in Application Support. --state DIR keeps it elsewhere, for tests.
import { spawn, execFileSync } from 'node:child_process';
import { constants, cpSync, createWriteStream, existsSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { basename, join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const webkit = process.argv.includes('--webkit');
const asApp = process.argv.includes('--as-app');
const swiftDocument = process.argv.includes('--swift-document');
// The WebKit build has no pages to read a template in; the app would say so too.
if (webkit && swiftDocument) { console.error('--swift-document needs the build with the CEF editor: leave out --webkit.'); process.exit(2); }
const usage = () => { console.error('Usage: node mac/run.mjs [--webkit | --swift-document] [--as-app] [--book PATH | --edit PATH [--state DIR]]'); process.exit(2); };
function pathArgument(flag) {
  const index = process.argv.indexOf(flag);
  if (index < 0) return undefined;
  const value = process.argv[index + 1];
  if (!value || value.startsWith('--')) usage();
  return resolve(value);
}
function bookArgument(flag) {
  const path = pathArgument(flag);
  if (!path) return undefined;
  if (!existsSync(path)) { console.error('No such book: ' + path); process.exit(2); }
  return path;
}
const bookPath = bookArgument('--book');
const editPath = bookArgument('--edit');
const statePath = pathArgument('--state');
if (bookPath && editPath || statePath && !(swiftDocument && editPath)) usage();
// The document service reads these (mac/service/backend.ts). A book is edited in place only when --edit asks for it,
// never because the variable was left in the shell.
const env = { ...process.env };
delete env.IMAGEFLOW_EDIT;
delete env.IMAGEFLOW_EDIT_LAUNCH;
if (bookPath) env.IMAGEFLOW_BOOK = bookPath;
// The marker beside the path is what makes the service believe it (backend.ts, editFromEnvironment).
if (editPath) { delete env.IMAGEFLOW_BOOK; env.IMAGEFLOW_EDIT = editPath; env.IMAGEFLOW_EDIT_LAUNCH = '1'; }
execFileSync('bash', ['mac/build.sh', ...(webkit ? ['--webkit'] : [])], { cwd: root, stdio: 'inherit' });
const work = mkdtempSync(join(tmpdir(), 'imageflow-native-'));
const appArguments = [
  '--work', work, '--node', process.execPath, '--service', join(root, 'mac/service/worker.mjs'),
  ...(webkit ? [] : ['--use-mock-keychain', '--disable-background-networking']),
];
if (swiftDocument) {
  for (const name of ['IMAGEFLOW_BOOK', 'IMAGEFLOW_EDIT', 'IMAGEFLOW_EDIT_LAUNCH']) delete env[name];
  appArguments.push('--swift-document');
  if (statePath) appArguments.push('--state', statePath);
  let book = editPath;
  if (!book) {
    appArguments.push('--copies', join(work, 'copies'));
    const source = bookPath ?? join(root, 'sample/starter');
    book = join(work, 'copies', basename(source).replace(/(\.imageflow)?$/, '.imageflow'));
    cpSync(source, book, { recursive: true, mode: constants.COPYFILE_FICLONE, filter: (path) => basename(path) !== 'node_modules' });
  }
  appArguments.push('--book', book);
}
if (!asApp) {
  let child;
  let stopped;
  try {
    child = spawn(join(root, `.build/${webkit ? 'mac-webkit' : 'mac'}/ImageFlow.app/Contents/MacOS/ImageFlow`), appArguments, { cwd: root, stdio: 'inherit', env });
    // Ctrl-C or `kill` stops the app first and still runs the temp-folder cleanup below: the child exit
    // settles the await, so the handler only has to ask the app to stop (escalating if it hangs).
    for (const received of ['SIGINT', 'SIGTERM']) {
      process.on(received, () => {
        if (stopped) return;
        stopped = received;
        if (child.exitCode === null && child.signalCode === null) child.kill(received);
        const escalate = setTimeout(() => {
          if (child.exitCode === null && child.signalCode === null) child.kill('SIGKILL');
        }, 5000);
        escalate.unref?.();
      });
    }
    await new Promise((done, fail) => {
      child.on('error', fail);
      child.on('exit', (code, exitedAs) => stopped ? done() : code === 0 ? done() : fail(new Error('ImageFlow exited ' + (exitedAs ?? code))));
    });
  } finally {
    rmSync(work, { recursive: true, force: true });
  }
  process.exit(stopped ? (stopped === 'SIGINT' ? 130 : 143) : 0);
}
// --as-app: started by LaunchServices (`open -n -W`), not as a child of this shell, so the app itself is the one macOS
// asks (spikes/apple-photos/README.md launches this way too).
// `open` hands over no environment of its own: what the app and its service read is passed with --env, and the
// app's output reaches this terminal through pipes (named pipes in the work folder).
const appBinary = join(root, `.build/${webkit ? 'mac-webkit' : 'mac'}/ImageFlow.app`);
const passed = Object.entries(env).filter(([name, value]) =>
  (name.startsWith('IMAGEFLOW_') || ['PATH', 'HOME', 'CFFIXED_USER_HOME', 'TMPDIR', 'LANG', 'LC_ALL'].includes(name)) && !/[\r\n]/.test(value));
const pipes = ['stdout', 'stderr'].map((name) => ({ name, path: join(work, name + '.pipe') }));
const stdinPipe = join(work, 'stdin.pipe');
for (const { path } of [...pipes, { path: stdinPipe }]) execFileSync('mkfifo', [path]);
const readers = pipes.map(({ name, path }) => {
  const reader = spawn('cat', [path], { stdio: ['ignore', 'pipe', 'inherit'] });
  reader.stdout.pipe(process[name], { end: false });
  return reader;
});
// What is typed here (or piped in) reaches the app's stdin, where the test control reads it; the write end opens when the
// app opens the read end, and is ignored when the app never does.
const input = createWriteStream(stdinPipe);
input.on('error', () => {});
process.stdin.pipe(input);
let app;
let signal;
// The app is found by its own unique work folder, so only the one started here is ever signalled.
const signalApp = (name) => { try { execFileSync('pkill', [`-${name}`, '-f', '--', `--work ${work}`], { stdio: 'ignore' }); } catch { /* none left */ } };
try {
  app = spawn('open', [
    '-n', '-W', appBinary, ...passed.flatMap(([name, value]) => ['--env', `${name}=${value}`]),
    '--stdin', stdinPipe, '--stdout', pipes[0].path, '--stderr', pipes[1].path, '--args', ...appArguments,
  ], { cwd: root, stdio: 'inherit' });
  // Ctrl-C or `kill` stops the app first and still runs the temp-folder cleanup below: `open -W` ends with the app,
  // so the handler only has to ask the app to stop (escalating if it hangs).
  for (const received of ['SIGINT', 'SIGTERM']) {
    process.on(received, () => {
      if (signal) return;
      signal = received;
      signalApp(received.slice(3));
      const escalate = setTimeout(() => signalApp('KILL'), 5000);
      escalate.unref?.();
    });
  }
  await new Promise((done, fail) => {
    app.on('error', fail);
    app.on('exit', (code) => code === 0 ? done() : fail(new Error('open could not start ImageFlow (exit ' + code + ')')));
  });
} finally {
  // What the app wrote last reaches the terminal before the pipes go (a reader ends when the app and its service close theirs).
  await Promise.race([
    Promise.all(readers.map((reader) => new Promise((done) => reader.once('close', done)))),
    new Promise((done) => setTimeout(done, 2000)),
  ]);
  for (const reader of readers) reader.kill();
  process.stdin.unpipe(input);
  input.destroy();
  rmSync(work, { recursive: true, force: true });
  if (signal) process.exit(signal === 'SIGINT' ? 130 : 143);
}
