import { sourcePath, sourceLinked } from '../src/source-locations';
import { fileLocatorOf } from '../src/source-locator';
import { createHash } from 'node:crypto';
import { constants } from 'node:fs';
import type { BigIntStats } from 'node:fs';
import { access, open, readdir, readFile, realpath, stat } from 'node:fs/promises';
import { isAbsolute, join, relative, resolve, sep } from 'node:path';
import type { ProjectRevision, RevisionDiagnosticCode } from '../src/authoring';
import { photoIndexSchema, projectSchema } from '../src/project';
import { computeBookStateRevision, computeLegacyMergeRevision } from '../src/book-revision';
import { approvedSource } from './source-access';
import { AssetFacts, readAssetFacts } from './asset-facts';

const manifests = ['project.json', 'photos.json'] as const;
const contentFolders = ['template', 'texts', 'photos', 'files'] as const;
type ContentFolder = typeof contentFolders[number];
// `token` stands for a photo without a file (ADR 0011): the revision its provider last reported, in place of bytes.
type Input = { path: string; external?: string; folder?: ContentFolder; token?: string };
type ExistingInput = { kind: 'file' | 'directory'; actual: string; info: BigIntStats };
type InputState = { kind: 'missing' } | { kind: 'unavailable' } | { kind: 'provided'; token: string } | ExistingInput;
const isExisting = (state: InputState): state is ExistingInput => state.kind === 'file' || state.kind === 'directory';
type Entry = { input: Input; state: InputState; digest?: string; children?: string[] };
// `photoToken` answers for the photos that somebody else reads, those that are files included: what stands for the photo's content. Its file is not looked at.
type CaptureOptions = { signal?: AbortSignal; attempts?: 1 | 2 | 3; photoToken?: (id: string) => string | undefined };
export type ProjectInputCapture = { revision: ProjectRevision; observation: string; metadataObservation: string;
  /**
   * The book itself: the revision without the content of its linked texts, files and photos (#414). A linked text
   * typed in another app moves `revision`, as what the book shows changed, but not this: the book did not.
   */
  book: string;
  /** `observation` without the linked texts and files, which a loaded book holds as it read them. */
  ownObservation: string;
  /** Everything but the revisions of photos without a file: equal while nothing but those moved. */
  content: string;
  /**
   * The files a loaded book still reads or depends on: everything but the two manifests, the photos without a file and
   * the linked texts and files, which are read once when the book loads. While it is equal, a book loaded before is
   * drawn as it was loaded, whatever was saved to its manifests or typed in a linked text since.
   */
  files: string;
  /** Each input path with the digest of what the revision counts of it: which inputs differ between two revisions. */
  parts?: Map<string, string> };
export type InputIndexMetrics = { captures: number; filesHashed: number; bytesHashed: number; cacheHits: number;
  photoFilesHashed: number; photoBytesHashed: number };
type IndexedDigest = { state: ExistingInput; digest: string };
// `own` and `files` do not move for a linked text or file (`@markdown/…`, `@file/…`), which a loaded book holds.
type Generations = { all: number; content: number; files: number; own: number };
type IndexState = { entries: Map<string, IndexedDigest>; generation: Generations; closed: boolean; metrics: InputIndexMetrics };
const maximumIndexedFiles = 8192;

export const ignoredName = (name: string) => name === '.DS_Store' || name === '.imageflow' ||
  name === '.imageflow-sdk' ||
  // A Git repository an agent or user keeps for the template and texts; ImageFlow neither reads nor renders it.
  name === '.git' ||
  // Installed packages only feed the template dependency rebuild script; books use the saved bundle in template/vendor (ADR 0006).
  name === 'node_modules' ||
  name.startsWith('.imageflow-write-') || /(?:\.sw[opx]|\.tmp|~)$/.test(name);
const portable = (path: string) => path.split(sep).join('/');
// The input path of a linked text or file, as a capture names it and the watcher of linked sources reports it.
const linkedTextPath = (path: string) => path.startsWith('@markdown/') || path.startsWith('@file/');

// The book revision of each input revision captured lately, so an expectedRevision whose book is the current one is
// told from one the book moved on from. A revision determines its book revision, so the map holds no stale pairs.
const books = new Map<string, string>();
const rememberedBooks = 4096;
/** Whether two input revisions are of the same book, differing at most in the content of linked sources (#414). */
export function sameBook(a: unknown, b: string | null | undefined) {
  if (typeof a !== 'string' || !b) return false;
  if (a === b) return true;
  const book = books.get(a);
  return book !== undefined && book === books.get(b);
}

export function isProjectInputPath(path: string) {
  if (path === 'project.json' || path === 'photos.json') return true;
  const [folder, ...parts] = path.split(sep);
  return contentFolders.some((name) => name === folder) && parts.every((name) => name &&
    name !== '.' && name !== '..' && !ignoredName(name));
}

/**
 * A changed book input that leaves the book's settings, spreads and template alone (a text, photo or file): the editor
 * reloads it without greying out its controls. `'template'` also stands for a change the watcher could not name.
 */
export function quietReloadPath(path: string) {
  return path !== 'project.json' && path !== 'photos.json' && path.split(sep)[0] !== 'template';
}

export class ProjectRevisionError extends Error {
  constructor(readonly code: RevisionDiagnosticCode, readonly path?: string, options?: ErrorOptions) {
    const messages: Record<RevisionDiagnosticCode, string> = {
      'source-changed': 'Book inputs changed during revision capture.',
      'source-missing': 'A required book input is missing.',
      'source-outside-project': 'A book input points outside its folder.',
      'source-unreadable': 'A book input could not be read.',
    };
    super(path ? messages[code] + ' ' + path : messages[code], options);
    this.name = 'ProjectRevisionError';
  }
}

function isMissing(error: unknown) {
  const code = (error as NodeJS.ErrnoException).code;
  return code === 'ENOENT' || code === 'ENOTDIR';
}

function isInside(base: string, path: string) {
  const rel = relative(base, path);
  return rel !== '' && rel !== '..' && !rel.startsWith('..' + sep) && !isAbsolute(rel);
}

async function inspect(root: string, { path, folder, external, token }: Input): Promise<InputState> {
  if (token !== undefined) return token ? { kind: 'provided', token } : { kind: 'unavailable' };
  const base = folder ? join(root, folder) : root;
  const candidate = external ?? resolve(root, path);
  const isTemplateRoot = path === 'template' && folder === 'template';
  if (external && !await approvedSource(root, { key: path.slice(1).replace('/', ':'), kind: folder === 'photos' ? 'photo' : folder === 'texts' ? 'markdown' : 'file', path: external, linked: true })) return { kind: 'unavailable' };
  if (external ? !isAbsolute(external) : isAbsolute(path) || (!isTemplateRoot && !isInside(base, candidate))) {
    throw new ProjectRevisionError('source-outside-project', path);
  }
  try {
    const actual = await realpath(candidate);
    if (external && actual !== external) return { kind: 'unavailable' };
    if (!external && (isTemplateRoot ? actual !== base : !isInside(base, actual))) {
      throw new ProjectRevisionError('source-outside-project', path);
    }
    const info = await stat(actual, { bigint: true });
    if (info.isFile()) {
      if (folder && folder !== 'template') {
        const limit = folder === 'photos' ? external ? 50 : undefined : ownedFileLimits[folder === 'texts' ? 'texts' : 'files'] / (1024 * 1024);
        if (limit && info.size > BigInt(limit * 1024 * 1024)) return { kind: 'unavailable' };
        try { await access(actual, constants.R_OK); }
        catch { return { kind: 'unavailable' }; }
      }
      return { kind: 'file', actual, info };
    }
    if (info.isDirectory()) return { kind: 'directory', actual, info };
  } catch (error) {
    if (error instanceof ProjectRevisionError) throw error;
    if (isMissing(error)) return { kind: 'missing' };
    if (folder && folder !== 'template' && ['EACCES', 'EPERM'].includes((error as NodeJS.ErrnoException).code ?? '')) return { kind: 'unavailable' };
    throw new ProjectRevisionError('source-unreadable', path, { cause: error });
  }
  throw new ProjectRevisionError('source-unreadable', path);
}

function sameFile(a: BigIntStats, b: BigIntStats) {
  return b.isFile() && a.dev === b.dev && a.ino === b.ino && a.size === b.size &&
    a.mtimeNs === b.mtimeNs && a.ctimeNs === b.ctimeNs;
}

function sameState(a: InputState, b: InputState) {
  if (a.kind === 'provided' || b.kind === 'provided') return a.kind === 'provided' && b.kind === 'provided' && a.token === b.token;
  if (!isExisting(a) || !isExisting(b)) return a.kind === b.kind;
  return a.kind === b.kind && a.actual === b.actual && (a.kind === 'file'
    ? sameFile(a.info, b.info)
    : a.info.dev === b.info.dev && a.info.ino === b.info.ino);
}

async function readInput(root: string, input: Input, state: ExistingInput,
  signal: AbortSignal | undefined, keepBytes: boolean, metrics?: InputIndexMetrics) {
  const changed = () => new ProjectRevisionError('source-changed', input.path);
  try {
    const handle = await open(state.actual, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
    try {
      if (!sameFile(state.info, await handle.stat({ bigint: true })) ||
          !sameState(state, await inspect(root, input))) throw changed();
      const hash = createHash('sha256');
      if (metrics) {
        metrics.filesHashed++;
        if (input.folder === 'photos') metrics.photoFilesHashed++;
      }
      const hashBytes = (bytes: Buffer | string) => {
        hash.update(bytes);
        if (metrics) {
          const length = typeof bytes === 'string' ? Buffer.byteLength(bytes) : bytes.length;
          metrics.bytesHashed += length;
          if (input.folder === 'photos') metrics.photoBytesHashed += length;
        }
      };
      const bytes = keepBytes ? await handle.readFile({ signal }) : undefined;
      if (bytes) hashBytes(bytes);
      else {
        // Asked before each chunk instead of given to the stream: a stream made with a signal that is already aborted fails
        // before the loop listens, as an error nobody handles, which ends the process.
        signal?.throwIfAborted();
        for await (const chunk of handle.createReadStream({ autoClose: false })) {
          signal?.throwIfAborted();
          hashBytes(chunk);
        }
      }
      if (!sameFile(state.info, await handle.stat({ bigint: true }))) throw changed();
      return { digest: hash.digest('hex'), bytes };
    } finally {
      await handle.close();
    }
  } catch (error) {
    if (signal?.aborted) throw error;
    if (error instanceof ProjectRevisionError) throw error;
    if (isMissing(error) || (error as NodeJS.ErrnoException).code === 'ELOOP') throw changed();
    throw new ProjectRevisionError('source-unreadable', input.path, { cause: error });
  }
}

async function directoryNames(state: ExistingInput, path: string) {
  try {
    return (await readdir(state.actual)).filter((name) => !ignoredName(name)).sort();
  } catch (error) {
    throw new ProjectRevisionError(isMissing(error) ? 'source-changed' : 'source-unreadable', path, { cause: error });
  }
}

function readManifest(bytes: Buffer): unknown {
  try {
    return JSON.parse(bytes.toString('utf8'));
  } catch {
    // The project loader reports the JSON error. The broken document still has a content revision.
    return undefined;
  }
}

async function capture(folder: string, signal?: AbortSignal, index?: IndexState, photoToken?: CaptureOptions['photoToken']): Promise<ProjectInputCapture> {
  signal?.throwIfAborted();
  // Photos without a file that change in their source (`all` alone moves) disturb no capture: none of its files changed.
  const generation = index && { ...index.generation };
  if (index) {
    if (index.closed) throw new ProjectRevisionError('source-changed');
    index.metrics.captures++;
  }
  let root: string;
  try {
    root = await realpath(folder);
  } catch (error) {
    throw new ProjectRevisionError(isMissing(error) ? 'source-missing' : 'source-unreadable', undefined, { cause: error });
  }
  const entries = new Map<string, Entry>();
  const visitedDirectories = new Set<string>();

  async function record(input: Input, keepBytes = false) {
    signal?.throwIfAborted();
    const state = await inspect(root, input);
    if (keepBytes && state.kind !== 'file') {
      throw new ProjectRevisionError(state.kind === 'missing' ? 'source-missing' : 'source-unreadable', input.path);
    }
    // Reuse content only after fresh path containment and metadata checks; manifests still supply their bytes.
    const cached = !keepBytes && index?.entries.get(input.path);
    let result: { digest: string; bytes?: Buffer } | undefined;
    if (state.kind === 'file') {
      if (cached && sameState(cached.state, state)) {
        result = { digest: cached.digest };
        index!.metrics.cacheHits++;
        index!.entries.delete(input.path);
        index!.entries.set(input.path, cached);
      } else {
        result = await readInput(root, input, state, signal, keepBytes, index?.metrics);
        if (index && (index.closed || index.generation.content !== generation!.content)) throw new ProjectRevisionError('source-changed', input.path);
        if (index && !keepBytes) {
          index.entries.set(input.path, { state, digest: result.digest });
          while (index.entries.size > maximumIndexedFiles) index.entries.delete(index.entries.keys().next().value!);
        }
      }
    }
    const entry: Entry = { input, state, digest: result?.digest };
    entries.set(input.path, entry);
    return { entry, bytes: result?.bytes };
  }

  const project = projectSchema.safeParse(readManifest((await record({ path: manifests[0] }, true)).bytes!));
  const photos = photoIndexSchema.safeParse(readManifest((await record({ path: manifests[1] }, true)).bytes!));
  const sources: (Input & { folder: ContentFolder })[] = [];
  if (project.success) {
    for (const [id, ref] of Object.entries(project.data.texts)) sources.push(sourceLinked(ref)
      ? { path: '@markdown/' + id, external: sourcePath(ref), folder: 'texts' } : { path: sourcePath(ref), folder: 'texts' });
    for (const [id, ref] of Object.entries(project.data.files)) sources.push(sourceLinked(ref)
      ? { path: '@file/' + id, external: sourcePath(ref), folder: 'files' } : { path: sourcePath(ref), folder: 'files' });
  }
  if (photos.success) {
    // The revisions the host stored for photos without a file: in memory while a session holds the book's facts, which
    // is newer than the file it writes a moment later.
    let provided: Record<string, { revisions?: { revision: string } }> | undefined;
    for (const [id, photo] of Object.entries(photos.data)) {
      const locator = fileLocatorOf(photo), token = photoToken?.(id);
      if (token !== undefined) sources.push({ path: '@photo/' + id, folder: 'photos', token });
      else if (!locator) {
        provided ??= AssetFacts.registered(root) ? (await AssetFacts.forBook(root)).all() : await readAssetFacts(root);
        sources.push({ path: '@photo/' + id, folder: 'photos', token: provided?.[id]?.revisions?.revision ?? '' });
      } else sources.push(locator.provider === 'linked' ? { path: '@photo/' + id, external: locator.path, folder: 'photos' } : { path: locator.path, folder: 'photos' });
    }
  }
  for (const input of sources) {
    // Inspect each registry entry even if another registry has already used the same path.
    if (entries.get(input.path)?.input.folder !== input.folder) await record(input);
  }

  async function walkTemplate(path: string) {
    const { entry } = await record({ path, folder: 'template' });
    const { state } = entry;
    if (state.kind === 'missing' && path !== 'template') throw new ProjectRevisionError('source-changed', path);
    if (state.kind !== 'directory' || visitedDirectories.has(state.actual)) return;
    visitedDirectories.add(state.actual);
    entry.children = await directoryNames(state, path);
    for (const child of entry.children) await walkTemplate(join(path, child));
  }
  await walkTemplate('template');

  const hash = createHash('sha256').update('imageflow-project-revision-1\n');
  const book = createHash('sha256').update('imageflow-book-revision-1\n');
  const observation = createHash('sha256').update('imageflow-project-observation-1\n');
  const own = createHash('sha256').update('imageflow-project-observation-1\n');
  const content = createHash('sha256'), files = createHash('sha256');
  const parts = new Map<string, string>();
  for (const { input, state, digest, children } of [...entries.values()].sort((a, b) => a.input.path < b.input.path ? -1 : 1)) {
    signal?.throwIfAborted();
    const { path } = input;
    const current = await inspect(root, input);
    if (!sameState(state, current) || (children && current.kind === 'directory' &&
        JSON.stringify(children) !== JSON.stringify(await directoryNames(current, path)))) {
      throw new ProjectRevisionError('source-changed', path);
    }
    const actual = isExisting(state) ? portable(relative(root, state.actual)) : null;
    const line = JSON.stringify([portable(path), input.external ?? null, state.kind, actual, state.kind === 'provided' ? state.token : digest ?? null]) + '\n';
    hash.update(line);
    // Linked content is what the book shows, not what it is: a linked text, file or photo, or a photo without a file.
    if (input.external === undefined && input.token === undefined) book.update(line);
    const linkedText = input.external !== undefined && (input.folder === 'texts' || input.folder === 'files');
    parts.set(portable(path), createHash('sha256').update(line).digest('hex').slice(0, 16));
    let stamp: string | null = null;
    if (isExisting(current)) {
      const { dev, ino, size, mtimeNs, ctimeNs } = current.info;
      stamp = [dev, ino, size, mtimeNs, ctimeNs].join(':');
      observation.update(JSON.stringify([portable(path), stamp]) + '\n');
      if (!linkedText) own.update(JSON.stringify([portable(path), stamp]) + '\n');
    }
    const provided = input.token !== undefined;
    const record = JSON.stringify([portable(path), input.external ?? null, provided ? null : state.kind, actual, digest ?? null, stamp]) + '\n';
    content.update(record);
    if (!provided && input.folder && !linkedText) files.update(record);
  }
  if (await realpath(folder).catch(() => undefined) !== root) throw new ProjectRevisionError('source-changed');
  signal?.throwIfAborted();
  const metadataObservation = observation.copy().digest('hex');
  if (index) {
    if (index.closed || index.generation.content !== generation!.content) throw new ProjectRevisionError('source-changed');
    // Even a reverted edit observed by the watcher invalidates an in-flight result.
    observation.update('generation:' + generation!.all);
    own.update('generation:' + generation!.own);
    content.update('generation:' + generation!.content);
    files.update('generation:' + generation!.files);
    for (const path of index.entries.keys()) if (!entries.has(path)) index.entries.delete(path);
  }
  const revision = hash.digest('hex'), bookRevision = book.digest('hex');
  books.delete(revision);
  books.set(revision, bookRevision);
  while (books.size > rememberedBooks) books.delete(books.keys().next().value!);
  return { revision, book: bookRevision, observation: observation.digest('hex'), ownObservation: own.digest('hex'), metadataObservation,
    content: content.digest('hex'), files: files.digest('hex'), parts };
}

/** One bounded digest index per open project. Watchers invalidate it immediately, while every capture
 * also reconciles metadata and directory membership so missed events cannot silently reuse changed files. */
export class ProjectInputIndex {
  private readonly state: IndexState = { entries: new Map(), generation: { all: 0, content: 0, files: 0, own: 0 }, closed: false,
    metrics: { captures: 0, filesHashed: 0, bytesHashed: 0, cacheHits: 0, photoFilesHashed: 0, photoBytesHashed: 0 } };
  private pending: Promise<unknown> = Promise.resolve();
  // Recent watcher events, newest last, so a check that gave up can say what kept changing (API-007).
  private changes: { at: number; path?: string }[] = [];
  // The inputs of the last revisions captured, oldest first, so a stale revision can say what changed since (27 Nov).
  private recent = new Map<string, Map<string, string>>();
  constructor(readonly folder: string) {}

  get metrics(): InputIndexMetrics { return { ...this.state.metrics }; }

  /**
   * A change of an input: a path in the book folder, a linked source by its input path (`@markdown/<id>`, `@file/<id>`,
   * `@photo/<id>`), or, without a path, anything.
   */
  invalidate(path?: string) {
    if (this.state.closed || (path !== undefined && !path.startsWith('@') && !isProjectInputPath(path))) return;
    this.changes.push({ at: Date.now(), path: path === undefined ? undefined : portable(path) });
    if (this.changes.length > 64) this.changes.splice(0, this.changes.length - 64);
    this.state.generation.all++;
    this.state.generation.content++;
    const linkedText = path !== undefined && linkedTextPath(path);
    if (!linkedText) this.state.generation.own++;
    if (!linkedText && !manifests.some((name) => name === path)) this.state.generation.files++;
    for (const name of this.state.entries.keys()) {
      if (path === undefined || name === path || name.startsWith(path + sep)) this.state.entries.delete(name);
    }
  }

  /** Photos without a file changed in their source: no file did, so nothing is read again. */
  providedChanged() {
    if (this.state.closed) return;
    this.changes.push({ at: Date.now(), path: '(photos from Lightroom Classic or Apple Photos)' });
    if (this.changes.length > 64) this.changes.splice(0, this.changes.length - 64);
    this.state.generation.all++;
    this.state.generation.own++;
  }

  capture({ signal, attempts = 2 }: CaptureOptions = {}): Promise<ProjectInputCapture> {
    // Concurrent UI/MCP checks share completed digests instead of each starting a cold multi-GB scan.
    const task = this.pending.then(async () => {
      for (let attempt = 1; ; attempt++) {
        try {
          const result = await capture(this.folder, signal, this.state);
          if (result.parts) {
            this.recent.delete(result.revision);
            this.recent.set(result.revision, result.parts);
            while (this.recent.size > 8) this.recent.delete(this.recent.keys().next().value!);
          }
          return result;
        }
        catch (error) {
          if (this.state.closed || !(error instanceof ProjectRevisionError) || error.code !== 'source-changed' || attempt >= attempts) throw error;
        }
      }
    });
    this.pending = task.catch(() => {});
    return task;
  }

  /**
   * The input paths that differ between two revisions this index captured lately, added and removed ones included, in
   * path order; undefined where it no longer knows one of them.
   */
  changedBetween(from: string, to: string) {
    const before = this.recent.get(from), after = this.recent.get(to);
    if (!before || !after) return undefined;
    return [...new Set([...before.keys(), ...after.keys()])].filter((path) => before.get(path) !== after.get(path)).sort();
  }

  /** Input paths the watcher reported changed since `time`, at most `limit`. An unnamed change is the project folder. */
  changedSince(time: number, limit = 8) {
    const paths = [...new Set(this.changes.filter(({ at }) => at >= time).map(({ path }) => path ?? '(book folder)'))];
    return paths.slice(-limit);
  }

  /** Waits until no input has changed for `quietMs`, at most `maxMs`. */
  async settle(quietMs: number, maxMs: number, signal?: AbortSignal) {
    const deadline = Date.now() + maxMs;
    for (;;) {
      signal?.throwIfAborted();
      const last = this.changes.at(-1)?.at ?? 0;
      const wait = Math.min(last + quietMs - Date.now(), deadline - Date.now());
      if (wait <= 0) return;
      await new Promise<void>((resolve, reject) => {
        const timer = setTimeout(() => { signal?.removeEventListener('abort', abort); resolve(); }, wait);
        const abort = () => { clearTimeout(timer); reject(signal!.reason); };
        signal?.addEventListener('abort', abort, { once: true });
      });
    }
  }

  close() {
    this.invalidate();
    this.state.closed = true;
    this.state.entries.clear();
  }
}

// Compare both values around an operation. The revision identifies content, and the local observation also detects
// edits that were reverted to identical bytes before the second scan.
export async function captureProjectInputs(folder: string, { signal, attempts = 2, photoToken }: CaptureOptions = {}): Promise<ProjectInputCapture> {
  for (let attempt = 1; ; attempt++) {
    try {
      return await capture(folder, signal, undefined, photoToken);
    } catch (error) {
      if (!(error instanceof ProjectRevisionError) || error.code !== 'source-changed' || attempt >= attempts) throw error;
    }
  }
}

export async function captureProjectRevision(folder: string, options?: CaptureOptions): Promise<ProjectRevision> {
  return (await captureProjectInputs(folder, options)).revision;
}

/** The largest owned text and file, in bytes, that a book reads (and a revision covers); a larger one is unavailable. */
export const ownedFileLimits = { texts: 5 * 1024 * 1024, files: 20 * 1024 * 1024 } as const;

/**
 * The portable book-state revision of a book folder (ADR 0010; see src/book-revision.ts), for sync. Unlike the local
 * render-input revision above it ignores machine-local linked paths, local availability, original photo bytes and
 * `assets-meta.json`, so two Macs agree on it. Reads the manifests and hashes the owned texts and files the manifest references and every file of
 * `template/`; a link leaving the book throws. An invalid manifest throws.
 */
export async function captureBookStateRevision(folder: string): Promise<string> {
  return (await captureBookState(folder)).revision;
}

/** The portable book state of a folder: its parsed manifests, the content digests the revision covers with the file
 * each was read from (for sync, which uploads them), and the revision itself. */
export async function captureBookState(folder: string) {
  const root = await realpath(folder);
  const parse = async (name: typeof manifests[number]) => JSON.parse(await readFile(join(root, name), 'utf8')) as unknown;
  const project = projectSchema.parse(await parse('project.json'));
  const photos = photoIndexSchema.parse(await parse('photos.json'));
  const contentDigests: Record<string, string> = {};
  const files: Record<string, string> = {};
  const digestOf = async (path: string, folder: ContentFolder) => {
    // Containment is checked like in `capture`: a link leaving the book throws instead of being skipped.
    const state = await inspect(root, { path, folder });
    if (state.kind === 'missing') return state;
    if (state.kind === 'file') {
      contentDigests[portable(path)] = createHash('sha256').update(await readFile(state.actual)).digest('hex');
      files[portable(path)] = state.actual;
    }
    else if (state.kind !== 'directory') throw new ProjectRevisionError('source-unreadable', path);
    return state;
  };
  // Owned texts and files that the manifest references; orphaned bytes that Undo may bring back do not count, and
  // linked ones are machine-local.
  for (const [folder, references] of [['texts', project.texts], ['files', project.files]] as const) {
    for (const reference of Object.values(references)) {
      if (!sourceLinked(reference)) await digestOf(sourcePath(reference), folder);
    }
  }
  const visited = new Set<string>();
  const walk = async (relativePath: string) => {
    const state = await digestOf(relativePath, 'template');
    if (state.kind !== 'directory' || visited.has(state.actual)) return;
    visited.add(state.actual);
    let names: string[];
    try { names = (await readdir(state.actual)).filter((name) => !ignoredName(name)).sort(); }
    catch (error) { if (isMissing(error)) return; throw error; }
    for (const name of names) await walk(join(relativePath, name));
  };
  await walk('template');
  return { project, photos, contentDigests, files, revision: await computeBookStateRevision({ project, photos, contentDigests }),
    // The same state as a merge commit of 1.0.0-beta.32 named it in its header, which some still do on the remote.
    legacyRevision: await computeLegacyMergeRevision({ project, photos, contentDigests }) };
}
