// The app's document service: one plain Node process, started by the app, that owns the open book and serves
// the editor to the app's embedded browser. It exchanges the messages of src/service-protocol.ts with the app, one JSON
// line each, on stdin and stdout; session.ts does what they ask. This file starts it and ends it.
//
// Usage: node mac/service/worker.mjs OUTPUT_DIRECTORY
//   The app sends `hello`, then `openBook`. A start that fails (such as a book another session holds the writer lock
//   for) answers `openBook` with why and exits 1. The process ends when stdin closes or on SIGINT, SIGTERM or SIGHUP:
//   it finishes a live editor, closes the book and releases its writer lock (IMAGEFLOW_EDIT; see backend.ts).
import { spawnSync } from 'node:child_process';
import { mkdir, open, readFile, rm } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { backendBundle, isBuilt, pageHostBundle } from '../web/build.mjs';

function usage(message) {
  if (message) console.error(message);
  console.error('Usage: node mac/service/worker.mjs OUTPUT_DIRECTORY');
  process.exit(2);
}

const args = process.argv.slice(2);
if (args.length !== 1 || !args[0] || args[0].startsWith('-')) usage();
const outputDirectory = resolve(args[0]);

// stdout is the JSON-lines protocol and nothing else may ever write there: one stray console.log from the
// backend or a dependency would interleave with a reply and corrupt the stream. Keep the real writer for
// protocol lines, route every other stdout write to stderr, and send log/info/debug to stderr as well.
const protocolWrite = process.stdout.write.bind(process.stdout);
process.stdout.write = (chunk, encoding, callback) => {
  if (typeof encoding === 'function') return process.stderr.write(chunk, encoding);
  return process.stderr.write(chunk, callback);
};
console.log = console.error;
console.info = console.error;
console.debug = console.error;

// The bundles are made by mac/build.sh. Those of an older checkout are made again here, which takes a second, so
// a change of the service needs no build of the app. Concurrent launches take turns with a machine-local lock
// keyed to this checkout; build.mjs replaces each file whole, so one that is being imported stays as it was.
const serviceDirectory = fileURLToPath(new URL('./', import.meta.url));
const buildScript = join(serviceDirectory, '../web/build.mjs');
const buildLockPath = join(tmpdir(), 'imageflow-backend-build-' +
  createHash('sha256').update(serviceDirectory).digest('hex').slice(0, 16) + '.lock');

function processIsAlive(pid) {
  try { process.kill(pid, 0); return true; }
  catch (error) { return error?.code !== 'ESRCH'; }
}

async function buildBundles() {
  // The launch that held the lock before may have made them.
  if (await isBuilt()) return;
  const built = spawnSync(process.execPath, [buildScript], { stdio: ['ignore', 'ignore', 'inherit'] });
  if (built.error) {
    throw new Error(built.error instanceof Error ? built.error.message : String(built.error));
  }
  if (built.status !== 0) {
    throw new Error('Building the document service backend failed with exit code ' + (built.status ?? 1) + '.');
  }
}

async function withBuildLock(task) {
  const sleep = (ms) => new Promise((wake) => setTimeout(wake, ms));
  for (let attempt = 0; ; attempt++) {
    let handle;
    try {
      handle = await open(buildLockPath, 'wx');
    } catch (error) {
      if (error?.code !== 'EEXIST') throw error;
      // Somebody else holds the lock. Steal it only once its holder is gone (or its file has been unreadable
      // for a long while); otherwise wait, and after a generous grace period build without the lock rather
      // than refuse to launch the app.
      let stale = false;
      try {
        const pid = Number((await readFile(buildLockPath, 'utf8')).trim());
        stale = !Number.isInteger(pid) || pid <= 0 || !processIsAlive(pid);
      } catch { stale = attempt >= 40; }
      if (stale) await rm(buildLockPath, { force: true }).catch(() => {});
      else if (attempt >= 120) {
        console.error('ImageFlow document service waited too long for the backend build lock; building without it.');
        return await task();
      } else await sleep(250);
      continue;
    }
    try {
      await handle.writeFile(process.pid + '\n');
    } catch (error) {
      await handle.close().catch(() => {});
      await rm(buildLockPath, { force: true }).catch(() => {});
      throw error;
    }
    await handle.close();
    try {
      return await task();
    } finally {
      await rm(buildLockPath, { force: true }).catch(() => {});
    }
  }
}

try {
  if (!await isBuilt()) await withBuildLock(buildBundles);
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(1);
}
const { createNodeBackend, createSession, readLines } = await import(pathToFileURL(backendBundle).href);
const { startEditor } = await import('./editor-server.mjs');

const session = createSession((line) => protocolWrite(line), {
  async openBackend(app, trust, photos, follow) {
    await mkdir(outputDirectory, { recursive: true });
    // A window check keeps the service's state (its caches, the Lightroom bridge file) out of the real user's folder.
    const userData = process.env.IMAGEFLOW_TEST_CONTROL === '1' && process.env.IMAGEFLOW_SERVICE_USER_DATA
      ? resolve(process.env.IMAGEFLOW_SERVICE_USER_DATA) : undefined;
    return await createNodeBackend({ app, trust, photos, ...(follow ? { follow } : {}), ...(userData ? { userData } : {}) });
  },
  startEditor: async (backend) => await startEditor(backend, { channelSource: await readFile(pageHostBundle, 'utf8') }),
  // A start that fails says why to the app, which shows it: the reason goes out first, while the cleanup, which can
  // wait for a stalled close, still runs.
  openFailed() {
    setImmediate(async () => {
      await new Promise((written) => protocolWrite('', () => written()));
      await stop(1);
    });
  },
});

// One close for every way out; a second caller (a signal during a close) waits for the same one.
async function cleanup() {
  await session.close();
}

// Closing the editor server and the book session should take milliseconds; bound it anyway so a stalled
// close can never wedge the shutdown into a zombie that ignores further signals with temp folders behind. The
// limit is longer than every wait of the backend's own close together (backend.ts: 5 + 10 + 5 + 5 s), so the
// backend decides whether a write still runs and the lock stays. A writer lock left by giving up here belongs to
// a dead process, which the next open recognizes.
async function boundedCleanup() {
  await Promise.race([
    cleanup(),
    new Promise((resolve) => { const timer = setTimeout(resolve, 30_000); timer.unref?.(); }),
  ]);
}

let stopping = false;
async function stop(exitCode) {
  if (stopping) return;
  stopping = true;
  await boundedCleanup();
  process.exit(exitCode);
}
process.on('SIGINT', () => { void stop(130); });
process.on('SIGTERM', () => { void stop(143); });
process.on('SIGHUP', () => { void stop(129); });
// Any escape from the protocol's own error paths still cleans up temp state instead of leaking it.
process.on('unhandledRejection', (error) => {
  console.error('ImageFlow document service unhandled rejection:', error);
  void stop(1);
});
process.on('uncaughtException', (error) => {
  console.error('ImageFlow document service uncaught exception:', error);
  void stop(1);
});
process.stdout.on('error', () => {});
// Whoever read the app's stderr may be gone (the app crashed, or a check that piped it ended). Without this, the
// failed write is itself an uncaught exception, whose report fails the same way: a loop at full CPU that also kept
// the clean-up from ever finishing.
process.stderr.on('error', () => {});

await readLines(process.stdin, (line) => session.receive(line));
// The app is gone once stdin ends. A command still running (a finish waiting for a page that no longer answers)
// gets a moment, then must not keep the book locked.
const timer = setTimeout(() => { void stop(0); }, 10_000);
timer.unref?.();
session.disconnect();
await session.idle();
await boundedCleanup();
