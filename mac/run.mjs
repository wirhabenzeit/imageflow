// Builds and opens the native app on a disposable copy of the starter book.
// Usage: npm run build && node mac/run.mjs [--webkit] [--book PATH | --edit PATH]
// --book PATH opens a copy of that .imageflow book instead of the starter; the original is never written.
// --edit PATH opens that book where it is: edits are saved into it, under the writer lock the desktop app takes.
import { spawn, execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, rmSync } from 'node:fs';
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
let app;
let signal;
try {
  app = spawn(join(root, `.build/${webkit ? 'mac-webkit' : 'mac'}/ImageFlow.app/Contents/MacOS/ImageFlow`), [
    '--work', work, '--node', process.execPath, '--service', join(root, 'mac/service/worker.mjs'),
    ...(webkit ? [] : ['--use-mock-keychain', '--disable-background-networking']),
  ], { cwd: root, stdio: 'inherit', env });
  // Ctrl-C or `kill` stops the app first and still runs the temp-folder cleanup below: the child exit
  // settles the await, so the handler only has to ask the app to stop (escalating if it hangs).
  for (const received of ['SIGINT', 'SIGTERM']) {
    process.on(received, () => {
      if (signal) return;
      signal = received;
      if (app.exitCode === null && app.signalCode === null) app.kill(received);
      const escalate = setTimeout(() => {
        if (app.exitCode === null && app.signalCode === null) app.kill('SIGKILL');
      }, 5000);
      escalate.unref?.();
    });
  }
  await new Promise((done, fail) => {
    app.on('error', fail);
    app.on('exit', (code, exitedAs) => signal ? done() : code === 0 ? done() : fail(new Error('ImageFlow exited ' + (exitedAs ?? code))));
  });
} finally {
  rmSync(work, { recursive: true, force: true });
  if (signal) process.exit(signal === 'SIGINT' ? 130 : 143);
}
