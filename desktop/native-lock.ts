import { execFile } from 'node:child_process';
import { readdir, readFile } from 'node:fs/promises';
import { join } from 'node:path';

// The native app (1.2 and later) keeps what it knows of a book in `<userData>/books/<id>`: `home.json` names the folder by its
// volume, inode and birth time, as `sourceBookKey` does, and the app holds a lock of the kernel on `writer.lock` while it has
// the book open for editing (mac/Sources/Book/BookState.swift, `FileLock`). It knows this app's lock and refuses a book this app
// has open; this is the other direction, for a copy of this app that is started while the native one runs.

/** The key of the folder a `home.json` names, as `sourceBookKey` writes it; undefined for one without a volume's UUID. The birth
 * time has more digits than a number holds, so the text is read. */
function homeKey(text: string) {
  const folder = /"folder"\s*:\s*\{([^{}]*)\}/.exec(text)?.[1];
  const volume = folder && /"volume"\s*:\s*"([0-9A-Fa-f-]{36})"/.exec(folder)?.[1];
  const inode = folder && /"inode"\s*:\s*(\d+)/.exec(folder)?.[1], birth = folder && /"birth"\s*:\s*(-?\d+)/.exec(folder)?.[1];
  return volume && inode && birth ? `volume-${volume}-${inode}-${birth}`.toLowerCase() : undefined;
}

/** Whether another process holds the lock on this file. `lockf` takes it as the native app does (flock), for the time of `true`;
 * 75 is its answer for a lock that is taken. A file that is not there, or a Mac without the tool, says nobody holds it. */
const held = (file: string) => new Promise<boolean>((resolve) => {
  execFile('/usr/bin/lockf', ['-k', '-n', '-s', '-t', '0', file, '/usr/bin/true'], { timeout: 5000 }, (error) => resolve((error as { code?: unknown } | null)?.code === 75));
});

/** Whether the native app has the book with this key (`sourceBookKey`) open for editing. `books` is its folder of states. */
export async function nativeAppHolds(books: string, key: string): Promise<boolean> {
  const names = await readdir(books).catch(() => [] as string[]);
  for (const name of names) {
    const home = await readFile(join(books, name, 'home.json'), 'utf8').catch(() => undefined);
    if (home && homeKey(home) === key.toLowerCase() && await held(join(books, name, 'writer.lock'))) return true;
  }
  return false;
}
