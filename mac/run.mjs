// Builds and opens the native app on a disposable copy of the starter book.
// Usage: npm run build && node mac/run.mjs [--webkit] [--book PATH]
// --book PATH opens a copy of that .imageflow book instead of the starter; the original is never written.
import { spawn, execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const webkit = process.argv.includes('--webkit');
const bookFlag = process.argv.indexOf('--book');
const book = bookFlag >= 0 ? process.argv[bookFlag + 1] : undefined;
if (bookFlag >= 0 && (!book || book.startsWith('--'))) { console.error('Usage: node mac/run.mjs [--webkit] [--book PATH]'); process.exit(2); }
// The document service copies the book into the disposable work folder, like the starter.
const bookPath = book ? resolve(book) : undefined;
if (bookPath && !existsSync(bookPath)) { console.error('No such book: ' + bookPath); process.exit(2); }
execFileSync('bash', ['mac/build.sh', ...(webkit ? ['--webkit'] : [])], { cwd: root, stdio: 'inherit' });
const work = mkdtempSync(join(tmpdir(), 'imageflow-native-'));
let app;
let signal;
try {
  app = spawn(join(root, `.build/${webkit ? 'mac-webkit' : 'mac'}/ImageFlow.app/Contents/MacOS/ImageFlow`), [
    '--work', work, '--node', process.execPath, '--service', join(root, 'mac/service/worker.mjs'),
    ...(webkit ? [] : ['--use-mock-keychain', '--disable-background-networking']),
  ], { cwd: root, stdio: 'inherit', env: bookPath ? { ...process.env, IMAGEFLOW_BOOK: bookPath } : process.env });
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
