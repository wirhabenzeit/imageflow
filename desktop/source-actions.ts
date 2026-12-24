import { constants } from 'node:fs';
import { randomUUID } from 'node:crypto';
import { copyFile, cp, lstat, mkdir, opendir, readFile, realpath, rename, rm, stat, writeFile } from 'node:fs/promises';
import { basename, dirname, extname, join, posix } from 'node:path';
import { coverInstance, storedBoxes, withBookFormat } from '../src/project';
import type { ProjectFiles } from '../src/project';
import { clearFileAssignments, fileAssigned } from '../src/asset-usage';
import { fileSourceOf, relocatedReference, sourceEntries, sourceFolder, storedFileName } from '../src/source-locations';
import type { FileSource, ImportMode, PhotoSourceEntry, SourceEntry } from '../src/source-locations';
import { fileNameOf, isFileLocator, locatorName, relocatedEntry } from '../src/source-locator';
import type { FileLocator } from '../src/source-locator';
import { providedFieldNames } from '../src/asset-facts';
import { createDocument } from './documents';
import { AssetFacts, readAssetFacts } from './asset-facts';
import { loadProject, observePhotos, updateProject } from './project';
import { removeFromBook } from '../src/source-removal';
import { materializePhotos } from './materialized-photos';
import type { MaterializeOptions } from './materialized-photos';
import type { OpenProject } from './project';
import { CommittedProjectSaveError } from './persistence';
import type { SaveCheckpoint } from './persistence';
import { captureProjectInputs } from './revisions';
import { digestBytes, originalPath, SourceStore, within } from './source-store';
import { mirrored, readMirror } from './mirror';
import { mirrorFile, mirrorFolder } from '../src/mirror';
import { approveSource, approvedExtensions, chosenFolders, forgetChosenFolder, rememberChosenFolder, transferSourceAccess, transferBookTrust } from './source-access';
import { carrySyncChoice, recordCopySource } from './sync-pull';

const filesOf = (book: OpenProject): ProjectFiles => structuredClone({ project: book.project, photoIndex: book.photoIndex });
/** Has `files` say that a source is somewhere else; what else they say of it stays. */
export function reference(files: ProjectFiles, source: Pick<SourceEntry, 'kind' | 'id'>, path: string, linked: boolean) {
  if (source.kind === 'photo') {
    files.photoIndex[source.id] = relocatedEntry(files.photoIndex[source.id], { provider: linked ? 'linked' : 'package', path } as FileLocator);
  } else {
    // A text keeps the dialect it is written in wherever its file goes (ADR 0015).
    const registry = files.project[source.kind === 'markdown' ? 'texts' : 'files'] as Record<string, unknown>;
    registry[source.id] = relocatedReference(registry[source.id], path, linked);
  }
}
async function managedCopy(folder: string, source: FileSource, snapshot: string | Buffer, copied: string[]) {
  const directory = join(folder, sourceFolder(source.kind));
  await mkdir(directory, { recursive: true });
  if (await realpath(directory) !== directory) throw new Error('Asset folder must be inside the book.');
  const name = storedFileName(basename(source.path));
  const relativeFolder = sourceFolder(source.kind) + '/' + source.id + '-' + randomUUID().slice(0, 8);
  await mkdir(join(folder, relativeFolder));
  const path = relativeFolder + '/' + name.replace(storedPrefix, '');
  if (typeof snapshot === 'string') await copyFile(snapshot, join(folder, path), constants.COPYFILE_EXCL);
  else await writeFile(join(folder, path), snapshot, { flag: 'wx' });
  copied.push(join(folder, path));
  return path;
}
/**
 * What a linked source is copied into a book from: the snapshot of what was just read of it, or, for a text or file
 * whose original cannot be read here, the bytes of its mirror in the book (ADR 0015), which are all of it. Undefined
 * when neither is at hand.
 */
async function copyContent(book: Pick<OpenProject, 'folder'>, source: SourceEntry, { status, stored }: Awaited<ReturnType<SourceStore['resolve']>>): Promise<string | Buffer | undefined> {
  if (status.state === 'available') return stored?.snapshot;
  if (source.kind === 'photo' || !source.linked) return undefined;
  return (await mirrored(book.folder, await readMirror(book.folder), source.key))?.bytes;
}

// Imported copies are stored as "<id>-<name>", or as "<id>-<random>/<name>" when collected into the book.
const storedPrefix = /^(?:ph|tx|fl)-[a-f0-9-]{12}-/;

/** What Copy into Book and Save a Copy report and how they are cancelled, for photos materialized on the way. */
export type CopyOptions = MaterializeOptions & {
  /** A photo without a file its provider could not produce: its entry stays as it was, and the others are copied. */
  failed?: (source: PhotoSourceEntry, problem: string) => void;
  /** Duplicate: the copy keeps the book's title rather than taking its file name (#441). A move always keeps it. */
  keepTitle?: boolean;
  /** Added to a kept title, so a duplicate is told apart from its book in the library: " Copy". */
  titleSuffix?: string;
};
const isProvided = (source: SourceEntry): source is PhotoSourceEntry => source.kind === 'photo' && !isFileLocator(source.locator);

/**
 * Photos without a file, observed in one call per provider: those available with the revisions and titles they have now,
 * and those that are not, which a copy of all files refuses like a missing file.
 */
async function observeProvided(book: OpenProject, sources: readonly PhotoSourceEntry[]) {
  if (!sources.length) return { available: [], unavailable: [] };
  const store = await SourceStore.forBook(book.folder, book.cache);
  const facts = AssetFacts.registered(book.folder) ? await AssetFacts.forBook(book.folder) : await AssetFacts.readOnly(book.folder);
  const observed = await observePhotos(book.folder, sources, store, facts);
  const available: { source: PhotoSourceEntry; revisions: { revision: string; contentRevision?: string }; provided?: Record<string, string | undefined> }[] = [];
  const unavailable: PhotoSourceEntry[] = [];
  for (const source of sources) {
    const result = observed.get(source.id)?.observed;
    if (result?.state === 'available' && result.facts) available.push({ source, revisions: result.revisions, ...(result.facts.provided ? { provided: result.facts.provided } : {}) });
    else unavailable.push(source);
  }
  return { available, unavailable };
}

/**
 * Copy into Book of photos without a file (ADR 0011, §4.5): each is materialized (or its original found in the source
 * cache for its current revision), copied into `root`'s `photos/` and its entry rewritten into a `package` entry, the
 * same step that takes a linked file into the book. The titles its provider gave it become the book's own, since the
 * photo no longer follows its source; everything else of the fact is read from the copied file from then on, like any
 * owned photo's. A photo its provider cannot produce keeps its entry, and is reported to `failed`. Returns whether the
 * copy was cancelled; the caller then removes `copied`.
 */
async function copyProvided(book: OpenProject, root: string, files: ProjectFiles, requests: Awaited<ReturnType<typeof observeProvided>>['available'],
  copied: string[], { failed, ...options }: CopyOptions) {
  if (!requests.length) return false;
  const store = await SourceStore.forBook(book.folder, book.cache);
  const results = await materializePhotos(book.folder, store, requests, options);
  if (options.signal?.aborted) return true;
  for (const { source, provided } of requests) {
    const result = results.get(source.id)!;
    if (result.state !== 'available') { failed?.(source, result.problem); continue; }
    // Named after the photo's original where its locator names one, with the extension of what was materialized.
    const base = fileNameOf(locatorName(source.id, source.locator)).replace(/\.[^.]*$/, '') || source.id;
    const name = base + extname(result.stored.snapshot);
    const path = await managedCopy(root, { key: source.key, kind: 'photo', id: source.id, path: name, linked: true }, result.stored.snapshot, copied);
    const entry = relocatedEntry(files.photoIndex[source.id], { provider: 'package', path } as FileLocator);
    for (const field of providedFieldNames) if (!Object.hasOwn(entry, field) && provided?.[field] !== undefined) entry[field] = provided[field];
    files.photoIndex[source.id] = entry;
  }
  return false;
}

/**
 * Renames a text or file stored in the book (beta finding F-027): its copy is renamed in place, keeping its ID
 * prefix, folder and extension, and the book refers to the new path. Assignments refer to the ID, so they keep
 * working. Not undoable, like other changes of a source's location; Undo and Revert keep the current paths. A linked
 * original is never renamed, and a photo is named by its title.
 */
export async function renameSource(book: OpenProject, key: string, requested: unknown,
  checkpoint: SaveCheckpoint = { origin: 'app', label: 'Rename asset' }) {
  const source = sourceEntries(book).find((entry) => entry.key === key);
  if (!source) throw new Error('This asset is no longer in the book.');
  if (source.kind === 'photo') throw new Error('A photo is named by its title. Change the title in the Inspector.');
  if (source.linked) throw new Error('A linked file keeps the name of its original. Copy it into the book to rename it.');
  if (typeof requested !== 'string') throw new Error('Enter a name.');
  const stored = posix.basename(source.path);
  const prefix = stored.match(storedPrefix)?.[0] ?? '';
  const current = stored.slice(prefix.length);
  const extension = extname(current);
  let name = storedFileName(requested.trim()).replace(/^[.\s]+/, '');
  if (extension && extname(name).toLowerCase() !== extension.toLowerCase()) name += extension;
  if (!name || name === extension) throw new Error('Enter a name.');
  if (name.length > 200) throw new Error('Choose a shorter name.');
  if (name === current) return book;
  const relative = posix.join(posix.dirname(source.path), prefix + name);
  // Both names must stay inside the book's own folder for this kind of asset, also when a folder on the way has been
  // replaced by a link: the stored copy resolves there (originalPath), and so does the folder the manifest names.
  const resolved = await originalPath(book.folder, source);
  const root = await realpath(join(book.folder, sourceFolder(source.kind)));
  const folder = await realpath(join(book.folder, posix.dirname(source.path)));
  if (folder !== dirname(resolved) || (folder !== root && !within(root, folder))) throw new Error('This asset is not stored in the book’s own folder.');
  // The entry the manifest names is renamed, never what it points to: a registered link to another asset's file would
  // otherwise move that file and leave the link dangling.
  const from = join(folder, posix.basename(source.path));
  if (!(await lstat(from)).isFile() || await realpath(from) !== resolved) throw new Error('This asset is a link; it cannot be renamed here.');
  const to = join(folder, prefix + name);
  if (!within(root, to)) throw new Error('Choose another name.');
  // An existing name is free only when it is this very file, as a change of case is on a case-insensitive volume;
  // on a case-sensitive one, Notes.md and notes.md are two files.
  const [own, existing] = await Promise.all([stat(from), stat(to).catch(() => undefined)]);
  if (existing && (existing.ino !== own.ino || existing.dev !== own.dev)) throw new Error('Another asset already has this name.');
  await rename(from, to);
  const files = filesOf(book);
  reference(files, source, relative, false);
  try { return await updateProject(book, files, true, checkpoint); }
  catch (error) {
    if (!(error instanceof CommittedProjectSaveError)) await rename(to, from).catch(() => {});
    throw error;
  }
}

/** Source identity and book metadata survive changing location. External files are never modified. */
export async function relocateSource(book: OpenProject, key: string, selection?: string, copy = false, accept?: string[]) {
  const source = sourceEntries(book).find((source) => source.key === key);
  if (!source) throw new Error('This source is no longer registered.');
  // A photo that is not a file can only be located as a file chosen for it, which then links it.
  const own = fileSourceOf(source) ?? (selection ? { key: source.key, kind: source.kind, id: source.id, path: '', linked: true } : undefined);
  if (!own) throw new Error('This photo is not a file. Choose the file to use for it.');
  const file = selection ? { ...own, path: await realpath(selection), linked: true } : own;
  const chosen: SourceEntry = source.kind === 'photo' ? { ...source, locator: { provider: file.linked ? 'linked' : 'package', path: file.path } as FileLocator }
    : { ...source, path: file.path, linked: file.linked };
  if (selection) await approveSource(book.folder, file, accept ?? await approvedExtensions(book.folder, key));
  const store = await SourceStore.forBook(book.folder, book.cache);
  const resolved = await store.resolve(book.folder, chosen);
  // Copy into Book works from the mirror where the original is away; locating needs the file that was chosen.
  const content = copy && !selection ? await copyContent(book, chosen, resolved) : resolved.status.state === 'available' ? resolved.stored?.snapshot : undefined;
  if (content === undefined) throw new Error(resolved.status.problem ?? 'The selected source is unavailable.');
  const files = filesOf(book);
  const copied: string[] = [];
  try {
    const linked = !copy && file.linked;
    const path = linked ? file.path : await managedCopy(book.folder, file, content, copied);
    reference(files, source, path, linked);
    const next = await updateProject(book, files, true, { origin: 'app', label: 'Locate source' });
    await store.settled();
    return next === book ? await loadProject(book.folder, book.cache, book.readOnly) : next;
  } catch (error) {
    if (!(error instanceof CommittedProjectSaveError)) await Promise.all(copied.map((path) => rm(path, { force: true })));
    throw error;
  }
}

/**
 * Copy into Book: copies linked files and photos without a file (`keys`, or every source) into the book. Every one must
 * be readable now. A photo without a file is materialized first (`options`: progress, cancel, and the photos its
 * provider could not produce, which keep their entries); a cancelled copy changes nothing.
 */
export async function collectSources(book: OpenProject, keys?: readonly string[], options: CopyOptions = {}) {
  const before = await captureProjectInputs(book.folder);
  const store = await SourceStore.forBook(book.folder, book.cache);
  const chosen = sourceEntries(book).filter(({ key }) => !keys || keys.includes(key));
  const provided = await observeProvided(book, chosen.filter(isProvided));
  const originals = await Promise.all(chosen.filter((source) => !isProvided(source)).map(async (source) => {
    const resolved = await store.resolve(book.folder, source);
    return { source, resolved, content: await copyContent(book, source, resolved) };
  }));
  // A linked text or file whose original is away is copied from its mirror in the book (ADR 0015).
  const missing = [...originals.filter(({ resolved, content }) => resolved.status.state !== 'available' && content === undefined).map(({ source }) => source), ...provided.unavailable];
  if (missing.length) throw new Error('Cannot include all assets. Locate or restore: ' + missing.map((source) => source.name).join(', ') + '.');
  const files = filesOf(book);
  const copied: string[] = [];
  try {
    for (const { source, content } of originals) {
      const file = fileSourceOf(source);
      if (file?.linked) reference(files, source, await managedCopy(book.folder, file, content!, copied), false);
    }
    if (await copyProvided(book, book.folder, files, provided.available, copied, options)) {
      await Promise.all(copied.map((path) => rm(path, { force: true })));
      return book;
    }
    const after = await captureProjectInputs(book.folder);
    if (before.revision !== after.revision || before.observation !== after.observation) throw new Error('Assets changed while they were collected. Please retry.');
    files.project.importMode = 'copy';
    return await updateProject(book, files, true, { origin: 'app', label: 'Collect assets' });
  } catch (error) {
    if (!(error instanceof CommittedProjectSaveError)) await Promise.all(copied.map((path) => rm(path, { force: true })));
    throw error;
  }
}

/**
 * The regular files under `root` named one of `names`, without following links. With `limit`, undefined when the folder
 * holds more entries than that: a search cut short cannot tell that a match is the only one. A folder inside that
 * cannot be read (one of the system's on a drive, one without permission) is passed over: nothing in it could be linked.
 */
async function filesNamed(root: string, names: ReadonlySet<string>, limit = Infinity) {
  const found: string[] = [];
  let seen = 0;
  for (const folders = [root]; folders.length;) {
    const folder = folders.pop()!;
    try {
      for await (const entry of await opendir(folder)) {
        if (++seen > limit) return undefined;
        if (entry.isDirectory()) folders.push(join(folder, entry.name));
        else if (entry.isFile() && names.has(entry.name)) found.push(join(folder, entry.name));
      }
    } catch { /* unreadable, or gone while it was listed */ }
  }
  return found;
}

/**
 * Recover exact registered originals in a selected folder, or byte-identical relocated candidates. Chosen by the user
 * (Locate Folder…), the folder is remembered for this book on this Mac (`rememberChosenFolder`). `automatic` is a look
 * in the folders chosen earlier, by `locateInChosenFolders`: it remembers nothing, takes a file only by its content (never
 * for its recorded path alone), a match must be the only one in all of them, and a folder of more than
 * `chosenFolderEntries` entries allows none.
 */
export async function relinkFolder(book: OpenProject, directory: string | readonly string[], keys?: readonly string[], { automatic = false } = {}) {
  const roots = [...new Set(await Promise.all((typeof directory === 'string' ? [directory] : directory).map((path) => realpath(path))))];
  if (!automatic) for (const root of roots) await rememberChosenFolder(book.folder, root);
  const store = await SourceStore.forBook(book.folder, book.cache);
  // A folder holds files: a photo that is not one is not found in it.
  const wanted: { source: SourceEntry; file: FileSource; state: Awaited<ReturnType<SourceStore['resolve']>> }[] = [];
  for (const source of sourceEntries(book).filter(({ key }) => !keys || keys.includes(key))) {
    const file = fileSourceOf(source);
    if (!file) continue;
    const state = await store.resolve(book.folder, source);
    if (state.status.state !== 'available') wanted.push({ source, file, state });
  }
  if (!wanted.length) return { book, repaired: 0, ambiguous: [] as string[] };
  // Only files with the name of a source looked for are candidates, so a large folder costs one listing and no reads.
  const names = new Set(wanted.map(({ file }) => basename(file.path)));
  const found = await Promise.all(roots.map((root) => filesNamed(root, names, automatic ? chosenFolderEntries : undefined)));
  // A chosen folder too large to search through is forgotten, so it does not stand in the way of the others for good;
  // this look finds nothing by content, and the next one searches the folders that are left.
  if (automatic) for (const [index, files] of found.entries()) if (!files) await forgetChosenFolder(book.folder, roots[index]);
  const candidates = found.every((files) => files) ? found.flatMap((files) => files!) : undefined;
  const inside = (path: string) => roots.some((root) => within(root, path));
  const facts = readAssetFacts(book.folder);
  const mirror = readMirror(book.folder);
  let next = book;
  const ambiguous: string[] = [];
  let repaired = 0;
  for (const { source, file, state } of wanted) {
    // Explicit folder selection can reapprove the registered original even when its cache was lost.
    // A same-named file elsewhere still requires a known digest; never guess by filename.
    // Not by itself: there a file is taken for its content alone, so a book never has this Mac read, and then mirror
    // and sync, a file of a chosen folder merely by naming its path.
    if (!automatic && state.status.state === 'unapproved' && file.linked && inside(file.path) &&
        await lstat(file.path).then((info) => info.isFile(), () => false) && await realpath(file.path).then((actual) => actual === file.path, () => false)) {
      // A parameter file this Mac never approved, such as one of a synced or copied book, is accepted with its own extension.
      const own = source.kind === 'file' && !await approvedExtensions(next.folder, source.key) ? [extname(file.path).toLowerCase()] : undefined;
      next = await relocateSource(next, source.key, file.path, false, own); repaired++;
      continue;
    }
    if (!candidates) continue;
    // A linked photo that arrived from another Mac has no record here yet; its synced fact names its content (ADR 0010).
    // So has a linked text or file: its mirror in the book, which sync brings, names it (ADR 0015). Every one of these
    // is a content the original had: this Mac's last reading can be older than the mirror (a note edited after it
    // moved, and the edit synced), so a file with any of them is a match, not only one with the first known.
    const digests = new Set([state.status.digest, state.stored?.digest,
      source.kind === 'photo' ? (await facts)[source.id]?.digest : (await mirror).entries[source.key]?.digest].filter((digest): digest is string => !!digest));
    if (!digests.size) continue;
    // Nested folders list a file twice: it is one match.
    const matches = new Set<string>();
    for (const path of candidates) {
      if (basename(path) !== basename(file.path)) continue;
      const actual = await realpath(path).catch(() => undefined);
      // A candidate that went away or cannot be read is no match, and does not end the search for the others.
      const bytes = !actual || matches.has(actual) || !inside(actual) ? undefined
        : await stat(actual).then((info) => info.size > 50 * 1024 * 1024 ? undefined : readFile(actual)).catch(() => undefined);
      if (actual && bytes && digests.has(digestBytes(bytes))) matches.add(actual);
    }
    // A parameter file found by its content has the bytes the book already uses under the same name: on a Mac that
    // never approved it, such as one the book reached through sync, its own extension is what is accepted.
    const accept = source.kind === 'file' && !await approvedExtensions(next.folder, source.key) ? [extname(file.path).toLowerCase()] : undefined;
    if (matches.size === 1) { next = await relocateSource(next, source.key, [...matches][0], false, accept); repaired++; }
    else if (matches.size > 1) ambiguous.push(source.key);
  }
  return { book: next, repaired, ambiguous };
}

/** The most entries a folder chosen earlier is searched through without the user: a whole vault, not a whole disk. */
export const chosenFolderEntries = 200_000;

/**
 * Links the linked sources of a book that are not available on this Mac, such as a text another Mac linked and sync
 * brought, where they are in a folder the user chose with Locate Folder… for this book (ADR 0005, revised 2026-12-04):
 * by the rule of Locate Folder…, never by name alone and never one of several matches. Looks at nothing while every
 * linked source is available, or when no folder was chosen. A folder that is not there now (a drive away) is skipped and
 * kept. `skip`: keys looked for already, as the caller remembers them (`looked`); nothing is searched for those alone.
 * `searched`: the folders searched in this call. `present`: the chosen folders that are there, which the caller hands
 * back as `searchedBefore`: one that is there now and was not then (a drive plugged in) is searched for every source.
 */
export async function locateInChosenFolders(book: OpenProject, skip: ReadonlySet<string> = new Set(), searchedBefore: readonly string[] = []) {
  // Missing here, or never approved here (as one sync brought). One that is there but unreadable is not looked for elsewhere.
  const missing = (current: OpenProject) => sourceEntries(current).filter((source) => fileSourceOf(source)?.linked &&
    (current.sources?.[source.key]?.state === 'missing' || current.sources?.[source.key]?.state === 'unapproved')).map(({ key }) => key);
  const looked = missing(book);
  // Nothing searched: only what was looked for before still counts as looked for, in the folders searched then.
  const none = { book, located: [] as string[], looked: looked.filter((key) => skip.has(key)), searched: [] as string[], present: [...searchedBefore] };
  if (book.readOnly || !looked.length) return none;
  const folders = await chosenFolders(book.folder);
  if (!folders.length) return none;
  const there = (await Promise.all(folders.map(async (folder) => await stat(folder).then((info) => info.isDirectory(), () => false) ? folder : undefined)))
    .filter((folder): folder is string => !!folder);
  if (!there.length) return { ...none, present: there };
  // A folder that is there now and was not at the search before (a drive plugged in) is searched for every source.
  const same = there.length === searchedBefore.length && there.every((folder) => searchedBefore.includes(folder));
  if (same && !looked.some((key) => !skip.has(key))) return { ...none, looked };
  const next = (await relinkFolder(book, there, looked, { automatic: true })).book;
  const left = new Set(missing(next));
  return { book: next, located: looked.filter((key) => !left.has(key)), looked: [...left], searched: there, present: there };
}

export const fileIsAssigned = (book: OpenProject, id: string) => fileAssigned(book.project, id);

/** Removes assets from the book. Files still assigned to parameters are cleared from those parameters in the same
 * edit, so one Undo restores the registry entry and every assignment. Copied bytes stay in the book for Undo; a
 * linked original is never touched. */
export async function removeSources(book: OpenProject, keys: readonly string[]) {
  const sources = sourceEntries(book).filter(({ key }) => keys.includes(key));
  if (sources.length !== new Set(keys).size) throw new Error('An asset changed. Select it again.');
  const files = filesOf(book);
  removeFromBook(files, sources);
  return updateProject(book, files, true, { origin: 'app', label: 'Remove assets' });
}

/** Thrown by a Save a Copy cancelled while it materialized photos; nothing was created. */
export class CopyCancelled extends Error {
  constructor() { super('The copy was cancelled.'); this.name = 'CopyCancelled'; }
}

/** Save a consistent copy. Collection is prepared before publishing any destination document. */
export async function saveDocumentCopy(source: OpenProject, destination: string, includeAssets: boolean, importMode?: ImportMode, keepLineage = false,
  options: CopyOptions = {}) {
  const before = await captureProjectInputs(source.folder);
  // A copy takes the files of the book and draws nothing: it needs no previews of photos without a file.
  const book = await loadProject(source.folder, source.cache, true, false, { previews: 'none' });
  const result = await createDocument(destination, async (stage) => {
    await cp(book.folder, stage, { recursive: true, dereference: true, filter: async (path) => {
      // Installed packages are not part of the book; it uses the saved bundle in template/vendor (ADR 0006).
      // A Git repository, at any depth, can hold deleted captions and metadata, as .imageflow/ can.
      if (basename(path) === '.imageflow' || basename(path) === 'node_modules' || basename(path) === '.git' || basename(path).startsWith('.imageflow-write-') || basename(path).startsWith('.imageflow-upload-')) return false;
      // A copy with all files included links nothing, so it has nothing mirrored (ADR 0015).
      if (includeAssets && dirname(path) === book.folder && (basename(path) === mirrorFolder || basename(path) === mirrorFile)) return false;
      const actual = await realpath(path);
      if (actual !== book.folder && !within(book.folder, actual)) throw new Error('The package contains a link outside the book: ' + path);
      return true;
    } });
    const files = filesOf(book);
    const store = await SourceStore.forBook(book.folder, book.cache);
    // With all files included, a photo without a file is copied into the new book too, as Copy into Book would.
    const provided = includeAssets ? await observeProvided(book, sourceEntries(book).filter(isProvided)) : undefined;
    if (provided?.unavailable.length) throw new Error('Cannot include all assets. Locate or restore ' + provided.unavailable[0].name + '.');
    if (options.signal?.aborted) throw new CopyCancelled();
    for (const entry of sourceEntries(book)) {
      // Cancel stops between files too, not only between the originals a source renders.
      if (options.signal?.aborted) throw new CopyCancelled();
      if (provided && isProvided(entry)) continue;
      const resolved = await store.resolve(book.folder, entry);
      const content = includeAssets ? await copyContent(book, entry, resolved) : undefined;
      if (includeAssets && resolved.status.state !== 'available' && content === undefined) throw new Error('Cannot include all assets. Locate or restore ' + entry.name + '.');
      const file = fileSourceOf(entry);
      if (includeAssets && file?.linked && content !== undefined) {
        reference(files, entry, await managedCopy(stage, file, content, []), false);
      }
    }
    // A cancelled copy is never published: createDocument removes its stage.
    if (provided && await copyProvided(book, stage, files, provided.available, [], options)) throw new CopyCancelled();
    if (includeAssets) files.project.importMode = 'copy'; else if (importMode) files.project.importMode = importMode;
    // The format follows the photo index: a copy whose photos all became files opens in older builds again.
    files.project = withBookFormat(files.project, files.photoIndex);
    await writeFile(join(stage, 'project.json'), JSON.stringify(files.project, null, 2) + '\n');
    await writeFile(join(stage, 'photos.json'), JSON.stringify(files.photoIndex, null, 2) + '\n');
    const after = await captureProjectInputs(source.folder);
    // Without all files included, a photo without a file is copied as its entry: that it changed in its source, or that a
    // preview of it came, changes nothing of the copy.
    if (includeAssets ? before.revision !== after.revision || before.observation !== after.observation : before.content !== after.content) throw new Error('Assets changed while preparing the saved copy. Retry after the external save finishes.');
  }, { keepLineage, keepTitle: keepLineage || options.keepTitle, titleSuffix: keepLineage ? '' : options.titleSuffix });
  if (!includeAssets) await transferSourceAccess(book.folder, result, sourceEntries(book));
  // A copy of the user's own book is theirs too (ADR 0006).
  await transferBookTrust(book.folder, result);
  await carrySyncChoice(book.folder, result, { moved: keepLineage });
  // A copy with a new lineage copies its originals inside the sync store at its first sync instead of uploading them (#285).
  if (!keepLineage) await recordCopySource(book.folder, result);
  return result;
}

/** Create an ordinary in-book source; the stable source ID is independent of its filename. */
export async function createMarkdownSource(book: OpenProject, title: string) {
  if (book.readOnly) throw new Error('Create an editable book before adding text.');
  const name = title.trim().replace(/\.md$/i, '');
  if (!name || name.length > 100 || /[\/\\\x00-\x1f]/.test(name) || name === '.' || name === '..') throw new Error('Choose a text name of 1–100 characters without slashes.');
  const directory = join(book.folder, 'texts');
  await mkdir(directory, { recursive: true });
  if (await realpath(directory) !== directory) throw new Error('Texts must be a real folder inside the book.');
  const id = 'tx-' + randomUUID().slice(0, 12);
  const path = 'texts/' + id + '-' + name + '.md';
  const files = filesOf(book);
  files.project.texts[id] = path;
  await writeFile(join(book.folder, path), '', { flag: 'wx' });
  try { return { id, book: await updateProject(book, files, true, { origin: 'app', label: 'New text' }) }; }
  catch (error) {
    if (!(error instanceof CommittedProjectSaveError)) await rm(join(book.folder, path), { force: true });
    throw error;
  }
}
