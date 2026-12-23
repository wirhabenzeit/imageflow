import { randomUUID } from 'node:crypto';
import { mkdir, realpath, rename, writeFile } from 'node:fs/promises';
import { dirname, extname } from 'node:path';
import { ownBookFolders } from './book-folders';
import { sourceBookKey, readSourceRegistry } from './source-identity';
export { sourceBookKey } from './source-identity';
import { z } from 'zod';
import { fileSourceOf } from '../src/source-locations';
import type { SourceEntry, SourceKind } from '../src/source-locations';

type Target = { kind: SourceKind; path: string; linked: boolean; key?: string };
const grantsSchema = z.record(z.string(), z.object({ path: z.string(), accept: z.array(z.string()).optional(), hash: z.string().optional() }));
type Grants = z.infer<typeof grantsSchema>;
let root: string | undefined;
const books = new Map<string, Promise<{ grants: Grants; writes: Promise<void> }>>();
export function configureSourceAccess(directory: string) { root = directory; books.clear(); }
export class SourceAccessError extends Error { readonly code = 'SOURCE_NOT_APPROVED'; }
async function accessFor(folder: string) {
  const identity = await sourceBookKey(folder);
  const directory = (await ownBookFolders(folder))?.sourceAccess ?? root;
  const key = (directory ?? memory) + '/' + identity;
  if (!books.has(key)) books.set(key, (async () => {
    let grants: Grants = {};
    if (directory) {
      const registry = await readSourceRegistry(directory, folder, identity, (value) => grantsSchema.parse(value));
      grants = registry.entries;
      if (registry.migrated) await saveGrants(key, grants).catch(error => console.warn('Could not save migrated source approvals', error));
    }
    return { grants, writes: Promise.resolve() };
  })());
  return { key, book: await books.get(key)! };
}
// Without a configured folder, and none of the book's own, grants last as long as the process.
const memory = 'memory';
async function saveGrants(key: string, grants: Grants) {
  if (dirname(key) === memory) return;
  await mkdir(dirname(key), { recursive: true });
  const temporary = key + '.' + randomUUID() + '.tmp';
  await writeFile(temporary, JSON.stringify(grants), { flag: 'wx', mode: 0o600 });
  await rename(temporary, key + '.json');
}
export async function approvedSource(folder: string, source: Target) {
  if (!source.linked) return true;
  if (!source.key) return false;
  const { book } = await accessFor(folder);
  return grantApproves(book.grants, { ...source, key: source.key });
}
export async function requireSourceAccess(folder: string, source: Target) {
  if (!await approvedSource(folder, source)) throw new SourceAccessError('Locate this original to approve access on this Mac.');
}
export async function approvedExtensions(folder: string, key: string) {
  return (await accessFor(folder)).book.grants[key]?.accept;
}
/** Called only after an explicit file/folder selection, never while loading a manifest. */
export async function approveSource(folder: string, source: Target, accept?: string[]) {
  await approveSources(folder, [source], accept);
}
/** Approves the sources of one explicit selection together, so importing many files writes the registry once. */
export async function approveSources(folder: string, sources: readonly Target[], accept?: string[]) {
  const approved: Grants = {};
  for (const source of sources) {
    if (!source.linked || !source.key) throw new Error('Choose an external source to link.');
    const path = await realpath(source.path);
    if (source.kind === 'file' && !accept?.includes(extname(path).toLowerCase())) throw new Error('Choose a file with an extension accepted by the parameter.');
    approved[source.key] = { path, ...(source.kind === 'file' ? { accept } : {}) };
  }
  if (!sources.length) return;
  const { key, book } = await accessFor(folder);
  const task = book.writes.then(async () => {
    const grants = { ...book.grants, ...approved };
    await saveGrants(key, grants);
    book.grants = grants;
  });
  book.writes = task.catch(() => {});
  await task;
}
/** Whether `grants` approve this source: the link's path is the approved one, and a file parameter's extension is accepted. */
const grantApproves = (grants: Grants, source: Target & { key: string }) => {
  const grant = grants[source.key];
  return grant?.path === source.path && (source.kind !== 'file' || !!grant.accept?.includes(extname(source.path).toLowerCase()));
};
/** What the book's registry holds, without keeping it in memory or migrating an older record into it: the one read that
 * writes nothing, for a book that is only the source of a transfer. */
async function peekGrants(folder: string): Promise<Grants> {
  const identity = await sourceBookKey(folder);
  const directory = (await ownBookFolders(folder))?.sourceAccess ?? root;
  const open = books.get((directory ?? memory) + '/' + identity);
  if (open) return (await open).grants;
  return directory ? (await readSourceRegistry(directory, folder, identity, (value) => grantsSchema.parse(value))).entries : {};
}
/** An explicit Save a Copy may retain only this book's already approved links. The registry is written once, whatever
 * the number of links. With `readOnly`, the book `from` is read as stored and nothing is written for it (nor is an older
 * record of it migrated), as for the native app's disposable copy of a book that stays where it is. */
export async function transferSourceAccess(from: string, to: string, entries: SourceEntry[], options: { readOnly?: boolean } = {}) {
  const grants = options.readOnly ? await peekGrants(from) : (await accessFor(from)).book.grants;
  const carried: Grants = {};
  for (const entry of entries.map(fileSourceOf)) {
    if (entry?.linked && grantApproves(grants, entry)) carried[entry.key] = { path: entry.path, ...(grants[entry.key]?.accept ? { accept: grants[entry.key].accept } : {}) };
  }
  // The folders chosen for this book carry over with its links: the copy links the same originals in them.
  for (const [key, grant] of Object.entries(grants)) if (key.startsWith('folder:')) carried[key] = { path: grant.path };
  if (!Object.keys(carried).length) return;
  await changeGrants(to, (current) => ({ ...current, ...carried }));
}

// Folders the user chose with Locate Folder… for this book on this Mac (ADR 0005, revised 2026-12-04). A linked source
// that arrives later, from sync, and is not available here is looked for in them: as the one file of the same name with
// the content the book knows, never for a path the book names alone. Kept with the
// grants: app-owned, outside the book, never synced, bound to the book's filesystem identity.
const folderKey = (path: string) => 'folder:' + path;
export async function chosenFolders(folder: string) {
  const { book } = await accessFor(folder);
  return Object.entries(book.grants).filter(([key]) => key.startsWith('folder:')).map(([, grant]) => grant.path);
}
/** Called only after the user chose this folder with Locate Folder… for this book. `path` is its real path. */
export async function rememberChosenFolder(folder: string, path: string) {
  // Already the latest one: nothing to write.
  if (Object.keys((await accessFor(folder)).book.grants).filter((key) => key.startsWith('folder:')).at(-1) === folderKey(path)) return;
  // The latest few: each is listed when a source is looked for. One chosen long ago is forgotten first, and one chosen
  // again counts as chosen now.
  await changeGrants(folder, (grants) => {
    delete grants[folderKey(path)];
    const older = Object.keys(grants).filter((key) => key.startsWith('folder:'));
    for (const key of older.slice(0, Math.max(0, older.length - chosenFoldersKept + 1))) delete grants[key];
    return { ...grants, [folderKey(path)]: { path } };
  });
}
/** Forgets a chosen folder, such as one found too large to search through by itself. */
export async function forgetChosenFolder(folder: string, path: string) {
  if (!(await accessFor(folder)).book.grants[folderKey(path)]) return;
  await changeGrants(folder, (grants) => { delete grants[folderKey(path)]; return grants; });
}
const chosenFoldersKept = 8;

// Network origins the user allowed this book's template to reach (ADR 0006), kept with the source grants: app-owned,
// outside the book and bound to the book's filesystem identity. They belong to the book, not to one version of its
// template: editing the template keeps them, and only an origin the template newly declares needs a question. The
// template hash recorded with older grants is informational only.
const networkKey = (origin: string) => 'network:' + origin;
export async function approvedNetwork(folder: string) {
  const { book } = await accessFor(folder);
  return Object.keys(book.grants).filter((key) => key.startsWith('network:')).map((key) => key.slice('network:'.length));
}
/** Called only after the user allowed these origins for this book, or the book's template was trusted for them. */
export async function approveNetwork(folder: string, origins: readonly string[], hash?: string) {
  const { key, book } = await accessFor(folder);
  const task = book.writes.then(async () => {
    const added = origins.filter((origin) => !book.grants[networkKey(origin)]);
    if (!added.length) return;
    const grants = { ...book.grants, ...Object.fromEntries(added.map((origin) => [networkKey(origin), { path: origin, ...(hash ? { hash } : {}) }])) };
    await saveGrants(key, grants);
    book.grants = grants;
  });
  book.writes = task.catch(() => {});
  await task;
}

// Whether this book is the user's own (ADR 0006): made with New Book on this Mac from a template whose sites were
// already trusted, saved as a copy of such a book, or trusted once when it came from elsewhere. Its template may then
// reach every site it declares without asking, including sites added later by the user or their agent. The mark is
// app-owned and bound to the book's filesystem identity, so a book received from someone else cannot claim it. A book
// that already had sites allowed before the mark existed counts as trusted: the user decided for it then.
const trustKey = 'trust:book';
export async function bookTrusted(folder: string) {
  const { book } = await accessFor(folder);
  return !!book.grants[trustKey] || Object.keys(book.grants).some((key) => key.startsWith('network:'));
}
async function changeGrants(folder: string, change: (grants: Grants) => Grants) {
  const { key, book } = await accessFor(folder);
  const task = book.writes.then(async () => {
    const grants = change({ ...book.grants });
    await saveGrants(key, grants);
    book.grants = grants;
  });
  book.writes = task.catch(() => {});
  await task;
}
/** Replaces everything the book's own folder (book-folders.ts) says was allowed with `registry`, a grants record as
 * another process keeps it for this very book, and answers with what it replaced, to hand back should that fail. One
 * that cannot be read is refused, and changes nothing. */
export async function replaceSourceAccess(folder: string, registry: string | undefined): Promise<string> {
  if (!(await ownBookFolders(folder))?.sourceAccess) throw new Error('Only a book with approvals of its own can take them from elsewhere.');
  let grants: Grants = {};
  try { if (registry !== undefined) grants = grantsSchema.parse(JSON.parse(registry)); }
  catch { throw new Error('The approvals handed over are not those of a book (approvals.json).'); }
  let before: Grants = {};
  await changeGrants(folder, (current) => { before = current; return grants; });
  return JSON.stringify(before);
}
/** Called when the user made this book here, or chose to trust it. */
export async function trustBook(folder: string) {
  if ((await accessFor(folder)).book.grants[trustKey]) return;
  await changeGrants(folder, (grants) => ({ ...grants, [trustKey]: { path: 'trusted' } }));
}
/** Withdraws the mark and every site allowed for the book; its template asks again. */
export async function distrustBook(folder: string) {
  await changeGrants(folder, (grants) => Object.fromEntries(Object.entries(grants).filter(([key]) => key !== trustKey && !key.startsWith('network:'))));
}
/** A saved copy of the user's own book is theirs too, with the sites already allowed for it. */
export async function transferBookTrust(from: string, to: string) {
  if (!await bookTrusted(from)) return;
  await approveNetwork(to, await approvedNetwork(from));
  await trustBook(to);
}
