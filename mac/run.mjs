// Builds and opens the native app on a disposable copy of the starter book.
// Usage: npm run build && node mac/run.mjs [--webkit] [--book PATH | --edit PATH]
// The app is started by LaunchServices (`open`), so ImageFlow, not the terminal, is the app macOS asks for Photos access.
// --book PATH opens a copy of that .imageflow book instead of the starter; the original is never written.
// --edit PATH opens that book where it is: edits are saved into it, under the writer lock the desktop app takes.
import { spawn, execFileSync } from 'node:child_process';
import { createWriteStream, existsSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const webkit = process.argv.includes('--webkit');
const usage = () => { console.error('Usage: node mac/run.mjs [--webkit] [--book PATH | --edit PATH]'); process.exit(2); };
function bookArgument(flag) {
  const index = process.argv.indexOf(flag);
  if (index < 0) return undefined;
  const value = process.argv[index + 1];
  if (!value || value.startsWith('--')) usage();
  const path = resolve(value);
  if (!existsSync(path)) { console.error('No such book: ' + path); process.exit(2); }
  return path;
}
const bookPath = bookArgument('--book');
const editPath = bookArgument('--edit');
if (bookPath && editPath) usage();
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
// The app is started by LaunchServices (`open -n -W`), not as a child of this shell: macOS asks the responsible app
// for the privacy prompts (Photos), and for a child of node that is the terminal, which has no
// NSPhotoLibraryUsageDescription, so the request would be denied (spikes/apple-photos/README.md launches this way too).
// `open` hands over no environment of its own: what the app and its service read is passed with --env, and the
// app's output reaches this terminal through pipes (named pipes in the work folder).
const appBinary = join(root, `.build/${webkit ? 'mac-webkit' : 'mac'}/ImageFlow.app`);
const appArguments = [
  '--work', work, '--node', process.execPath, '--service', join(root, 'mac/service/worker.mjs'),
  ...(webkit ? [] : ['--use-mock-keychain', '--disable-background-networking']),
];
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
