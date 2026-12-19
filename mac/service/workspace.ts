// Isolated project workspaces for the native Mac document service.
//
// The service's work folder is disposable. A workspace is one service-owned folder under
// `<work>/workspaces/workspace-XXXX/`, holding the cache, save persistence and source cache for one open book. There
// are two modes:
//
// - `disposable`: the built-in starter (through desktop/sample-book.mjs, so shared sample photos come along), or with
//   `copyFolder` a copy of another book, is made inside the workspace. The workspace owns that copy and cleanup removes
//   it.
// - `persistent`: the user's book stays where it is and is never copied into the work folder. The workspace owns only
//   its scratch folder (cache, source cache); cleanup never touches `bookFolder`. The writer lock, save journal and
//   history of such a book live in the desktop app's persistence folder, not in the workspace.
//
// Cleanup checks both the workspace handle and the marker written at creation (token, mode, canonical work root,
// workspace root shape, and the recorded book), refuses anything that is not an ImageFlow-owned workspace described
// by the marker, and refuses to delete a folder that directly contains book manifests. It never removes `workRoot`
// itself, so other workspaces in a shared work folder survive.
//
// The workspace holds no lock. backend.ts takes the writer lock of a persistent book before loading it, and on close
// finishes queued writes, closes the ProjectSession, releases the lock and only then cleans the workspace.

import { randomUUID } from 'node:crypto';
import { constants } from 'node:fs';
import { cp, lstat, mkdir, mkdtemp, open, realpath, rm, stat, writeFile } from 'node:fs/promises';
import { basename, dirname, isAbsolute, join, relative, resolve, sep } from 'node:path';
import { fileURLToPath } from 'node:url';
import { documentIdentity } from '../../desktop/documents';
import { readProjectDocument } from '../../desktop/project';
import { copySample } from '../../desktop/sample-book.mjs';

export type WorkspaceMode = 'disposable' | 'persistent';

export interface ProjectWorkspace {
  /** `disposable` is a service-owned copy of a starter; `persistent` opens a user's book in place. */
  readonly mode: WorkspaceMode;
  /** Canonical per-service work folder (`--work`, or the backend's mkdtemp folder). Never removed by cleanup. */
  readonly workRoot: string;
  /** Service-owned folder under `<workRoot>/workspaces/`; the only directory cleanup removes. */
  readonly root: string;
  /** Folder passed to loadProject/ProjectSession: the starter copy, or the user's real book folder. */
  readonly bookFolder: string;
  /** Service-owned photo/cache directory for this workspace. */
  readonly cache: string;
  /** Service-owned configurePersistence directory, used by a disposable book only. */
  readonly persistence: string;
  /** Service-owned configureSourceStore directory for this workspace. */
  readonly sourceCache: string;
  /** True only for a disposable starter copy, never for a persistent project. */
  readonly ownsBook: boolean;
  /** Unguessable token recorded in the workspace marker and checked again by cleanup. */
  readonly token: string;
  /** Safe, idempotent cleanup of this workspace. */
  cleanup(): Promise<void>;
}

export interface CreateProjectWorkspaceOptions {
  /** The service's disposable work folder. Created if missing and canonicalized with realpath. */
  workRoot: string;
  /** A user's book folder to open in place. Omit to create a disposable copy of the starter. */
  projectFolder?: string;
  /** A book to copy into a disposable workspace in place of the starter. Its `.imageflow/` and `node_modules/` stay
   *  behind; the original is never written. */
  copyFolder?: string;
  /** Starter source copied for disposable workspaces (defaults to the checkout's `sample/starter`). */
  starterFolder?: string;
  /** Folder title for a disposable copy, before the `.imageflow` suffix (defaults to the starter's title). */
  bookName?: string;
}

const workspaceMarker = '.imageflow-workspace.json';
const markerVersion = 1;
const maximumMarkerBytes = 4096;
const defaultStarterFolder = fileURLToPath(new URL('../../sample/starter', import.meta.url));

type MarkerBase = {
  version: typeof markerVersion;
  token: string;
  workRoot: string;
};
type DisposableMarker = MarkerBase & {
  mode: 'disposable';
  ownsBook: true;
  bookName: string;
};
type PersistentMarker = MarkerBase & {
  mode: 'persistent';
  ownsBook: false;
  bookFolder: string;
};
type WorkspaceMarker = DisposableMarker | PersistentMarker;

const disposableMarkerKeys = 'bookName,mode,ownsBook,token,version,workRoot';
const persistentMarkerKeys = 'bookFolder,mode,ownsBook,token,version,workRoot';
const pendingCleanups = new WeakMap<ProjectWorkspace, Promise<void>>();

function errorCode(error: unknown) {
  return (error as NodeJS.ErrnoException | undefined)?.code;
}

function isInside(parent: string, child: string) {
  const rel = relative(parent, child);
  return rel !== '' && rel !== '..' && !rel.startsWith('..' + sep) && !isAbsolute(rel);
}

const isSameOrInside = (parent: string, child: string) => parent === child || isInside(parent, child);
const pathsOverlap = (a: string, b: string) => isSameOrInside(a, b) || isSameOrInside(b, a);

function canonicalPath(value: string, label: string) {
  if (typeof value !== 'string' || !value.trim()) throw new Error(label + ' is required.');
  const resolved = resolve(value);
  if (resolved !== value || !isAbsolute(value)) throw new Error('Refusing a non-canonical ' + label + ': ' + value);
  return value;
}

function disposableBookName(raw: string) {
  const cleaned = raw
    .replace(/[\\/\0]/g, ' ')
    .replace(/[\u0000-\u001f\u007f]/g, ' ')
    .replace(/^\.+/, '')
    .trim();
  const name = cleaned || 'Untitled';
  return name.toLowerCase().endsWith('.imageflow') ? name : name + '.imageflow';
}

function workspacePaths(root: string) {
  return {
    cache: join(root, 'cache'),
    persistence: join(root, 'persistence'),
    sourceCache: join(root, 'source-cache'),
  };
}

// Canonical path a folder would have when created, without creating it: resolve the nearest existing ancestor and
// append the missing segments. Used to reject an overlapping work folder before mkdir touches a book directory.
async function resolvePotentialPath(path: string) {
  const absolute = resolve(path);
  const missing: string[] = [];
  let current = absolute;
  for (;;) {
    try {
      const existing = await realpath(current);
      return join(existing, ...missing.reverse());
    } catch (error) {
      if (errorCode(error) !== 'ENOENT' && errorCode(error) !== 'ENOTDIR') throw error;
      const parent = dirname(current);
      if (parent === current) return absolute;
      missing.push(basename(current));
      current = parent;
    }
  }
}

async function ensureWorkRoot(workRoot: string) {
  if (typeof workRoot !== 'string' || !workRoot.trim()) throw new Error('A service work folder is required.');
  const input = resolve(workRoot);
  try { await mkdir(input, { recursive: true, mode: 0o700 }); }
  catch (error) {
    if (errorCode(error) === 'EEXIST' || errorCode(error) === 'ENOTDIR') {
      throw new Error('The service work folder is not a directory: ' + workRoot, { cause: error });
    }
    throw error;
  }
  const canonical = await realpath(input);
  const info = await stat(canonical);
  if (!info.isDirectory()) throw new Error('The service work folder is not a directory: ' + workRoot);
  return canonical;
}

async function createWorkspaceRoot(workRoot: string) {
  const workspaces = join(workRoot, 'workspaces');
  await mkdir(workspaces, { recursive: true, mode: 0o700 });
  const info = await lstat(workspaces);
  if (!info.isDirectory() || info.isSymbolicLink() || await realpath(workspaces) !== workspaces) {
    throw new Error('The service workspaces folder must be a real directory inside the work folder: ' + workspaces);
  }
  const created = await mkdtemp(join(workspaces, 'workspace-'));
  const root = await realpath(created);
  if (dirname(root) !== workspaces || !isInside(workRoot, root)) {
    throw new Error('The service created a workspace outside its work folder: ' + created);
  }
  return root;
}

async function createWorkspaceDirectories(paths: ReturnType<typeof workspacePaths>) {
  await Promise.all([
    mkdir(paths.cache, { mode: 0o700 }),
    mkdir(paths.persistence, { mode: 0o700 }),
    mkdir(paths.sourceCache, { mode: 0o700 }),
  ]);
}

async function writeMarker(root: string, marker: WorkspaceMarker) {
  await writeFile(join(root, workspaceMarker), JSON.stringify(marker) + '\n', { flag: 'wx', mode: 0o600 });
}

async function readMarker(root: string): Promise<WorkspaceMarker> {
  const path = join(root, workspaceMarker);
  let info;
  try { info = await lstat(path); }
  catch (error) {
    if (errorCode(error) === 'ENOENT') {
      throw new Error('Refusing to clean ' + root + ': it has no ImageFlow workspace marker.');
    }
    throw error;
  }
  if (!info.isFile() || info.isSymbolicLink()) {
    throw new Error('Refusing to clean ' + root + ': its workspace marker is not a regular file.');
  }
  const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW);
  try {
    const opened = await handle.stat();
    if (!opened.isFile() || opened.size > maximumMarkerBytes) {
      throw new Error('Refusing to clean ' + root + ': its workspace marker is invalid.');
    }
    const bytes = await handle.readFile();
    let value: unknown;
    try { value = JSON.parse(bytes.toString('utf8')); }
    catch { throw new Error('Refusing to clean ' + root + ': its workspace marker is not valid JSON.'); }
    return validateMarker(value, root);
  } finally {
    await handle.close();
  }
}

function validateMarker(value: unknown, root: string): WorkspaceMarker {
  const refuse = (why: string): never => { throw new Error('Refusing to clean ' + root + ': ' + why); };
  if (!value || typeof value !== 'object' || Array.isArray(value)) refuse('its workspace marker is invalid.');
  const record = value as Record<string, unknown>;
  const keys = Object.keys(record).sort().join(',');
  if (record.version !== markerVersion) refuse('its workspace marker has an unsupported version.');
  if (typeof record.token !== 'string' || !record.token) refuse('its workspace marker has no token.');
  if (typeof record.workRoot !== 'string' || !isAbsolute(record.workRoot) || resolve(record.workRoot) !== record.workRoot) {
    refuse('its workspace marker has an invalid work folder.');
  }
  if (record.mode === 'disposable') {
    if (keys !== disposableMarkerKeys) refuse('its disposable workspace marker has unexpected fields.');
    if (record.ownsBook !== true) refuse('its disposable workspace marker does not own its book.');
    const name = record.bookName;
    if (typeof name !== 'string' || !name || name.includes('/') || name.includes('\\') ||
      name === '.' || name === '..' || !name.toLowerCase().endsWith('.imageflow')) {
      refuse('its disposable workspace marker has an invalid book name.');
    }
    return record as unknown as DisposableMarker;
  }
  if (record.mode === 'persistent') {
    if (keys !== persistentMarkerKeys) refuse('its persistent workspace marker has unexpected fields.');
    if (record.ownsBook !== false) refuse('a persistent workspace marker cannot own a book.');
    const folder = record.bookFolder;
    if (typeof folder !== 'string' || !folder || !isAbsolute(folder) || resolve(folder) !== folder) {
      refuse('its persistent workspace marker has an invalid book folder.');
    }
    return record as unknown as PersistentMarker;
  }
  return refuse('its workspace marker has an unknown mode.');
}

async function validateStarter(starterFolder: string) {
  const input = resolve(starterFolder);
  let folder: string;
  try { folder = await realpath(input); }
  catch (error) { throw new Error('The starter book folder could not be read: ' + starterFolder, { cause: error }); }
  const info = await stat(folder);
  if (!info.isDirectory()) throw new Error('The starter book path is not a folder: ' + starterFolder);
  const { document: project } = await readProjectDocument(folder, 'project.json');
  await readProjectDocument(folder, 'photos.json');
  return { folder, project };
}

async function validatePersistentProject(projectFolder: string) {
  if (typeof projectFolder !== 'string' || !projectFolder.trim()) throw new Error('Choose a book folder to open.');
  let folder: string;
  try { folder = (await documentIdentity(projectFolder)).folder; }
  catch (error) { throw new Error('Could not open the book folder: ' + projectFolder, { cause: error }); }
  // Read both manifests with the production loader's parser before making any workspace, so a malformed or newer
  // book is refused without touching it or leaving a scratch folder behind.
  await Promise.all([
    readProjectDocument(folder, 'project.json'),
    readProjectDocument(folder, 'photos.json'),
  ]);
  return folder;
}

async function canonicalIfPresent(path: string) {
  const input = resolve(path);
  try { return await realpath(input); }
  catch { return input; }
}

/**
 * Creates an isolated workspace for one open book. With no `projectFolder`, copies the starter into a disposable
 * workspace. With `projectFolder`, opens that existing book in place and creates only a scratch workspace beside the
 * other workspaces. Persistent selection refuses a book inside the work folder (which is disposable), a work folder
 * inside the book, and the built-in starter source.
 */
export async function createProjectWorkspace(options: CreateProjectWorkspaceOptions): Promise<ProjectWorkspace> {
  if (typeof options.workRoot !== 'string' || !options.workRoot.trim()) throw new Error('A service work folder is required.');
  const starterSource = await canonicalIfPresent(options.starterFolder ?? defaultStarterFolder);
  const workCandidate = await resolvePotentialPath(options.workRoot);

  if (options.projectFolder !== undefined) {
    const bookFolder = await validatePersistentProject(options.projectFolder);
    const rejectOverlap = (candidate: string) => {
      if (!pathsOverlap(candidate, bookFolder)) return;
      if (isSameOrInside(candidate, bookFolder)) {
        throw new Error('The chosen book is inside the disposable service work folder and could be removed when the app closes. Open it from its own folder instead.');
      }
      throw new Error('The service work folder must be outside the book folder; a workspace is never created inside a book.');
    };
    rejectOverlap(workCandidate);
    if (pathsOverlap(bookFolder, starterSource) ||
        (options.starterFolder !== undefined && pathsOverlap(bookFolder, await canonicalIfPresent(defaultStarterFolder)))) {
      throw new Error('The built-in starter source is not a persistent book. Open a disposable copy of the starter instead.');
    }
    const workRoot = await ensureWorkRoot(options.workRoot);
    rejectOverlap(workRoot);
    const root = await createWorkspaceRoot(workRoot);
    try {
      const paths = workspacePaths(root);
      await createWorkspaceDirectories(paths);
      const token = randomUUID();
      const marker: PersistentMarker = {
        version: markerVersion, token, mode: 'persistent', workRoot, ownsBook: false, bookFolder,
      };
      await writeMarker(root, marker);
      const workspace: ProjectWorkspace = {
        mode: 'persistent', workRoot, root, bookFolder, ...paths, ownsBook: false, token,
        cleanup: () => cleanupProjectWorkspace(workspace),
      };
      return workspace;
    } catch (error) {
      await rm(root, { recursive: true, force: true }).catch(() => {});
      throw error;
    }
  }

  const copying = options.copyFolder !== undefined;
  const starter = await validateStarter(options.copyFolder ?? options.starterFolder ?? defaultStarterFolder);
  const overlapError = 'The service work folder and the ' + (copying ? 'book to copy' : 'starter source') +
    ' must be separate folders; the work folder is disposable and copying would overlap the source.';
  if (pathsOverlap(workCandidate, starter.folder)) throw new Error(overlapError);
  const workRoot = await ensureWorkRoot(options.workRoot);
  if (pathsOverlap(workRoot, starter.folder)) throw new Error(overlapError);
  const root = await createWorkspaceRoot(workRoot);
  try {
    const paths = workspacePaths(root);
    await createWorkspaceDirectories(paths);
    const title = options.bookName ?? (copying ? basename(starter.folder) : starter.project.title);
    const bookName = disposableBookName(title);
    const bookFolder = join(root, bookName);
    if (copying) {
      await cp(starter.folder, bookFolder, { recursive: true,
        filter: (path) => !['.imageflow', 'node_modules'].includes(basename(path)) });
    } else await copySample(starter.folder, bookFolder);
    const token = randomUUID();
    const marker: DisposableMarker = {
      version: markerVersion, token, mode: 'disposable', workRoot, ownsBook: true, bookName,
    };
    await writeMarker(root, marker);
    const workspace: ProjectWorkspace = {
      mode: 'disposable', workRoot, root, bookFolder, ...paths, ownsBook: true, token,
      cleanup: () => cleanupProjectWorkspace(workspace),
    };
    return workspace;
  } catch (error) {
    await rm(root, { recursive: true, force: true }).catch(() => {});
    throw error;
  }
}

async function performCleanup(workspace: ProjectWorkspace) {
  if (!workspace || typeof workspace !== 'object') throw new Error('Refusing to clean an invalid project workspace.');
  const { mode, token, ownsBook } = workspace;
  if (mode !== 'disposable' && mode !== 'persistent') throw new Error('Refusing to clean an unknown project workspace mode.');
  if (typeof token !== 'string' || !token) throw new Error('Refusing to clean a project workspace without a token.');
  if (typeof ownsBook !== 'boolean' || ownsBook !== (mode === 'disposable')) {
    throw new Error('Refusing to clean a project workspace whose ownership does not match its mode.');
  }
  const root = canonicalPath(workspace.root, 'workspace root');
  const workRoot = canonicalPath(workspace.workRoot, 'work folder');
  const bookFolder = canonicalPath(workspace.bookFolder, 'book folder');

  let rootInfo;
  try { rootInfo = await lstat(root); }
  catch (error) {
    if (errorCode(error) === 'ENOENT') return;
    throw error;
  }
  if (!rootInfo.isDirectory() || rootInfo.isSymbolicLink()) {
    throw new Error('Refusing to clean ' + root + ': the workspace root is not a real directory.');
  }
  const canonicalWorkRoot = await realpath(workRoot).catch(() => {
    throw new Error('Refusing to clean ' + root + ': its work folder cannot be resolved.');
  });
  if (canonicalWorkRoot !== workRoot) throw new Error('Refusing to clean ' + root + ': its work folder moved or is not canonical.');
  const canonicalRoot = await realpath(root);
  const workspaces = join(canonicalWorkRoot, 'workspaces');
  if (canonicalRoot !== root || dirname(canonicalRoot) !== workspaces || !isInside(canonicalWorkRoot, canonicalRoot)) {
    throw new Error('Refusing to clean ' + root + ': it is not a workspace directly inside the work folder.');
  }
  const marker = await readMarker(canonicalRoot);
  if (marker.token !== token) throw new Error('Refusing to clean ' + root + ': the workspace marker token does not match.');
  if (marker.workRoot !== canonicalWorkRoot) throw new Error('Refusing to clean ' + root + ': the workspace marker names another work folder.');
  if (marker.mode !== mode || marker.ownsBook !== ownsBook) {
    throw new Error('Refusing to clean ' + root + ': the workspace marker mode does not match.');
  }
  // A workspace root only holds the marker and service scratch folders. Finding book manifests here means this is a
  // book package (or a bad path), so never remove it.
  for (const manifest of ['project.json', 'photos.json']) {
    const present = await lstat(join(canonicalRoot, manifest)).then(() => true, (error) => {
      if (errorCode(error) === 'ENOENT') return false;
      throw error;
    });
    if (present) throw new Error('Refusing to clean ' + root + ': it directly contains ' + manifest + ', so it may be a book.');
  }

  if (mode === 'disposable') {
    const disposable = marker as DisposableMarker;
    const expectedBook = join(canonicalRoot, disposable.bookName);
    if (bookFolder !== expectedBook || dirname(bookFolder) !== canonicalRoot || !isInside(canonicalRoot, bookFolder)) {
      throw new Error('Refusing to clean ' + root + ': the disposable book path does not match the workspace marker.');
    }
  } else {
    const persistent = marker as PersistentMarker;
    if (persistent.bookFolder !== bookFolder) {
      throw new Error('Refusing to clean ' + root + ': the persistent book path does not match the workspace marker.');
    }
    if (pathsOverlap(canonicalRoot, bookFolder)) {
      throw new Error('Refusing to clean ' + root + ': the workspace and the persistent book overlap.');
    }
  }

  // Node's recursive rm removes symlinks themselves and never traverses into their targets, so even a link placed
  // inside a disposable workspace cannot make this remove a user's book outside the workspace. Only the workspace
  // root is removed; workRoot and any sibling workspaces stay. The retries cover a background photo digest that is
  // still recording into the source cache while it goes.
  await rm(canonicalRoot, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 });
}

/** Idempotently removes a workspace's owned folder, after verifying its marker and containment. Never removes a
 * persistent workspace's book folder or the shared work root. */
export function cleanupProjectWorkspace(workspace: ProjectWorkspace): Promise<void> {
  const pending = pendingCleanups.get(workspace);
  if (pending) return pending;
  const task = performCleanup(workspace).catch((error) => {
    pendingCleanups.delete(workspace);
    throw error;
  });
  pendingCleanups.set(workspace, task);
  return task;
}
