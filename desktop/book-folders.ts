import { realpath } from 'node:fs/promises';

// Each kind of machine-local book state has one folder for the whole process (configurePersistence,
// configureSourceAccess, configureSourceStore). A book may name folders of its own for some of them, which come first:
// the native app's document service (mac/service/backend.ts) keeps a disposable copy's state, and every book's source
// cache, in that book's temporary workspace, so that it goes with it. The desktop app names none.
export type BookFolders = { persistence?: string; sourceAccess?: string; sourceCache?: string };
const books = new Map<string, BookFolders>();
/** Kept until the same folder is named again: a write that outlives the book's close must not reach the process's
 * folders. */
export async function keepBookIn(folder: string, folders: BookFolders) { books.set(await realpath(folder), folders); }
export async function ownBookFolders(folder: string) {
  if (!books.size) return undefined;
  return books.get(await realpath(folder).catch(() => folder));
}
