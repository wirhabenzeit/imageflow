import { spawn } from 'node:child_process';
import type { ChildProcess } from 'node:child_process';
import { mkdir, open, stat } from 'node:fs/promises';
import { join } from 'node:path';

// One writer per book across this app and the native one (1.2 and later), whichever opens the book first (#821).
//
// Both take a lock of the kernel (flock) on `<userData>/books/writers/<inode>-<birth>.lock` before they do anything else
// with a book they open for editing, and hold it until the book is closed. The kernel gives it to one process and drops it
// when that process ends, however it ends: there is no record to judge as stale and nobody to ask.
//
// Why a file of its own and not the native app's `books/<id>/writer.lock`: that one is in the native state folder, which
// is found by reading every `home.json`, is only there once the native app has opened the book, and is renamed and set
// aside as the native app settles whose a `bookId` is. A lock that both take first has to be there before either knows
// anything of the book. And why not the book folder itself: a lock in the app's folder is on the startup disk, which has
// locks, while books are on shares and on exFAT; and it keeps no disk from being ejected.
//
// The name is of the folder, not its path: its inode and the nanosecond it was made, as `sourceBookKey` ends and as the
// native `home.json` has them. So a rename or a move on the same volume keeps the lock, and a copy has its own. The volume
// is left out: each app finds its UUID in its own way and some volumes have none, and a device number is another one
// after the disk was connected again, which would give the two apps two names for one book. Two books on two volumes with
// the same inode and the same nanosecond would keep each other out while one is open, which loses nothing.
//
// Node has no flock. `/usr/bin/lockf` takes the lock and keeps it while a command runs: here `cat`, which reads this
// process's pipe until it closes, as it does when this process ends in any way. The form of `lockf` that locks a file a
// shell has open, which would need no process to wait, is not in the `lockf` of macOS 13 and 14.
//
// The lock is `lockf`'s own, so somebody who kills that process alone takes the lock from an app that still runs. Nothing
// does: it is in a session of its own, where no signal to the app's group reaches it. If it ends all the same, this app
// takes the lock again at once. Until it has it again, and for good if the native app took it meanwhile, the book counts as
// not locked (`lost`): nothing is saved to it (persistence.ts), and the app says so in its log.
//
// A copy of this app from before this lock (1.0.x) takes none and is not kept out by it; that is accepted.
//
// mac/Sources/Book/BridgeLock.swift is the other half; mac/README.md, "One writer across both apps".

/** The folder of these locks, in the native app's folder of states. */
export const writersFolder = (books: string) => join(books, 'writers');
/** The lock file's name for a book folder. mac/Sources/Book/BridgeLock.swift writes the same. */
export const writerLockName = (info: { ino: bigint; birthtimeNs: bigint }) => `${info.ino}-${info.birthtimeNs}.lock`;

const tool = '/usr/bin/lockf';
/** `lockf`'s answer for a lock that somebody else holds (EX_TEMPFAIL). */
const taken = 75;
const cannot = (why: string) => new Error('ImageFlow could not lock this book for editing, so it was not opened: ' + why);

/** The lock, to give back. `lost`: it is not held right now, because its holder ended and it has not been taken again. */
export type WriterLock = (() => Promise<void>) & { lost(): boolean };
type Holder = { child: ChildProcess; exited: Promise<number | null> };

/** Ends a holder, and with it its lock. */
async function stop({ child, exited }: Holder) {
  child.stdin!.destroy();
  const limit = setTimeout(() => { try { process.kill(-child.pid!, 'SIGKILL'); } catch { /* gone */ } }, 5000);
  // The lock is free once the holder is gone, and not before.
  if (child.pid !== undefined) await exited;
  clearTimeout(limit);
}

/** Starts a holder of the lock on `file`: the holder, `taken` when another process has the lock, or why it cannot be taken. */
async function take(lockf: string, file: string): Promise<Holder | 'taken' | Error> {
  // A session of its own, so that a signal to this app's group (Ctrl-C in a terminal) does not end the holder before the app.
  const child = spawn(lockf, ['-k', '-s', '-t', '0', file, '/bin/sh', '-c', 'echo held; exec /bin/cat >/dev/null'], { stdio: ['pipe', 'pipe', 'ignore'], detached: true });
  const holder = { child, exited: new Promise<number | null>((resolve) => child.once('exit', (code) => resolve(code))) };
  let said = '';
  const outcome = await new Promise<'held' | 'taken' | Error>((resolve) => {
    const limit = setTimeout(() => resolve(cannot(lockf + ' did not answer.')), 10_000);
    const done = (value: 'held' | 'taken' | Error) => { clearTimeout(limit); resolve(value); };
    child.on('error', (error) => done(cannot(lockf + ' did not start (' + error.message + ').')));
    child.stdout!.on('data', (chunk: Buffer) => { said += chunk.toString(); if (said.includes('held')) done('held'); });
    // After its output has ended, since the word may arrive after the exit is known.
    child.once('close', (code) => done(code === taken ? 'taken' : cannot(lockf + ' answered ' + code + ' for ' + file + '.')));
  });
  if (outcome !== 'held') { await stop(holder); return outcome; }
  // It does not keep a process alive that has nothing else to do.
  child.unref();
  (child.stdin as unknown as { unref?: () => void }).unref?.();
  (child.stdout as unknown as { unref?: () => void }).unref?.();
  child.stdin!.on('error', () => {});
  return holder;
}

/**
 * Takes the lock of the book folder for this process: a function that gives it back, or undefined when another process has
 * it. Throws when the lock cannot be taken at all (no `lockf` on this Mac, or the app's folder is on a volume without
 * locks): a book that cannot be locked is not opened for editing, since nothing else would keep the native app out.
 *
 * Only on the Mac. Elsewhere there is no native app, and the tests of this app run there too.
 */
export async function holdWriterLock(books: string, folder: string, platform = process.platform, lockf = tool): Promise<WriterLock | undefined> {
  if (platform !== 'darwin') return Object.assign(async () => {}, { lost: () => false });
  const directory = writersFolder(books);
  await mkdir(directory, { recursive: true, mode: 0o700 });
  const file = join(directory, writerLockName(await stat(folder, { bigint: true })));
  // Made here, so that it is the user's alone; `lockf` would make it for everyone to read. Never removed: a lock on a file
  // that is replaced is two locks.
  await (await open(file, 'a', 0o600)).close();
  const first = await take(lockf, file);
  if (first === 'taken') return undefined;
  if (first instanceof Error) throw first;
  let holder = first, held = true, ending = false;
  let retaking: Promise<void> | undefined;
  // A holder that ends while the book is open has let the lock go. It is taken again at once; between the two the native
  // app may have taken it, and then it is that app's book.
  const watch = (current: Holder) => void current.exited.then(() => {
    // What it ran still reads this process's pipe; closing it ends that too.
    current.child.stdin!.destroy();
    if (ending) return;
    held = false;
    console.warn('ImageFlow lost the lock that keeps the newer ImageFlow app out of a book it has open: ' + lockf + ' ended (' + file + '). Taking it again.');
    retaking = take(lockf, file).then(async (next) => {
      if (next === 'taken' || next instanceof Error) {
        console.warn('ImageFlow could not take the lock of its book again, and saves nothing more to it (' + file + '): ' + (next === 'taken' ? 'another app has it.' : next.message));
        return;
      }
      if (ending) { await stop(next); return; }
      holder = next;
      held = true;
      watch(next);
    });
  });
  watch(holder);
  let released: Promise<void> | undefined;
  return Object.assign(() => {
    ending = true;
    return released ??= (async () => { await retaking; await stop(holder); })();
  }, { lost: () => !held });
}
