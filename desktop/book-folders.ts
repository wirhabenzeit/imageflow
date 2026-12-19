import { realpath } from 'node:fs/promises';

// Each kind of machine-local book state has one folder for the whole process (configurePersistence,
// configureSourceAccess, configureSourceStore). A book may name folders of its own for some of them, which come first:
// the native app's document service (mac/service/backend.ts) keeps a disposable copy's state, and every book's source
// cache, in that book's temporary workspace, so that it goes with it. The desktop app names none.
export type BookFolders = { persistence?: string; sourceAccess?: string; sourceCache?: string };
const books = new Map<string, BookFolders>();
/** Kept until the same folder is named again: a write that outlives the book's close must not reach the process's
 * folders. The returned function says that the book is closed: asking for one of the folders it named then throws, so
 * that a late write does not create it again. The kinds it did not name stay the process's. */
export async function keepBookIn(folder: string, folders: BookFolders) {
  const key = await realpath(folder);
  books.set(key, folders);
  return () => {
    // A book opened again in the same folder has named its own since.
    if (books.get(key) !== folders) return;
    const closed: BookFolders = {};
    for (const kind of Object.keys(folders)) {
      Object.defineProperty(closed, kind, { get(): never { throw new Error('The book is closed.'); } });
    }
    books.set(key, closed);
  };
}
export async function ownBookFolders(folder: string) {
  if (!books.size) return undefined;
  return books.get(await realpath(folder).catch(() => folder));
}
