import { constants } from 'node:fs';
import { createHash, randomUUID } from 'node:crypto';
import fs, { link, lstat, mkdir, mkdtemp, open, readdir, realpath, rm, stat, unlink, writeFile } from 'node:fs/promises';
import type { PullChanges } from '../src/pull-summary';
import type { FileHandle } from 'node:fs/promises';
import { dirname, isAbsolute, join, relative, sep } from 'node:path';
import { z } from 'zod';
import { bookFormatOf, photoIndexSchema, projectSchema } from '../src/project';
import { createLockOwner, isLockOwnerAlive } from './lock-owner';
import { nativeAppHolds } from './native-lock';
import { holdWriterLock } from './shared-lock';
import type { WriterLock } from './shared-lock';
import { sourceBookKey } from './source-identity';

const names = ['project.json', 'photos.json'] as const;
type ManifestName = typeof names[number];
export type ProjectManifests = Record<ManifestName, Buffer>;
export type ProjectLock = (() => Promise<void>) & { tryRelocate(newFolder: string): Promise<boolean> };
export const maximumManifestBytes = 16 * 1024 * 1024;
const maximumJournalBytes = maximumManifestBytes * 6;
const entrySchema = z.object({
  before: z.string().max(Math.ceil(maximumManifestBytes / 3) * 4),
  after: z.string().max(Math.ceil(maximumManifestBytes / 3) * 4),
}).strict();
const guardedEntrySchema = z.union([entrySchema, z.object({ sha256: z.string().regex(/^[a-f0-9]{64}$/) }).strict()]);
const sha256 = z.string().regex(/^[a-f0-9]{64}$/);
// One committed save in .imageflow/history/ledger.jsonl. It holds metadata only, never manifest contents (#201).
const checkpointMcpSchema = z.object({
  // apply_project_changes is what apply_book_changes was called in the betas: their checkpoints keep that name.
  tool: z.enum(['apply_book_changes', 'apply_project_changes', 'import_sources', 'rename_source']),
  idempotencyKey: z.string().max(128),
  requestFingerprint: sha256,
  session: z.string().max(64),
  client: z.string().max(120).optional(),
  changes: z.array(z.string().max(300)).max(200).optional(),
  affectedSpreads: z.array(z.string().max(256)).max(200).optional(),
  affectedCover: z.literal(true).optional(),
  references: z.record(z.string().max(256), z.string().max(256)).optional(),
  sources: z.array(z.string().max(256)).max(20).optional(),
  truncated: z.literal(true).optional(),
}).strict();
const checkpointRecordSchema = z.object({
  version: z.literal(1),
  checkpoint: z.string().uuid(),
  time: z.string().datetime(),
  origin: z.enum(['app', 'mcp']),
  label: z.string().max(160),
  manifests: z.object({
    'project.json': z.object({ before: sha256, after: sha256 }).strict(),
    'photos.json': z.object({ before: sha256, after: sha256 }).strict(),
  }).strict(),
  mcp: checkpointMcpSchema.optional(),
  // A sync pull (API-015): its changes to spreads, and the template, text and other files it wrote or removed. The files are
  // named only: their contents are not recorded.
  pull: z.object({ spreads: z.object({ added: z.int(), removed: z.int(), changed: z.int() }).strict(),
    files: z.array(z.string().max(300)).max(50), truncated: z.literal(true).optional() }).strict().optional(),
}).strict();
export type CheckpointRecord = z.infer<typeof checkpointRecordSchema>;
export type CheckpointMcp = z.infer<typeof checkpointMcpSchema>;
/** What a save records about itself. persistProjectManifests sets `id` to the checkpoint ID once the save's
 * journal is published, so a caller can name the checkpoint even when finishing the save is interrupted. */
export type SaveCheckpoint = { origin: 'app' | 'mcp'; label: string; mcp?: CheckpointMcp; id?: string; pull?: PullChanges };
const maximumCheckpointBytes = 64 * 1024;
// The ledger is pruned to its newest records when an append would make it larger than `bytes`.
export const ledgerLimits = { bytes: 4 * 1024 * 1024, retainedBytes: 2 * 1024 * 1024 };
const journalSchema = z.discriminatedUnion('version', [
  z.object({ version: z.literal(1), transaction: z.string().uuid(),
    manifests: z.object({ 'project.json': entrySchema, 'photos.json': entrySchema }).strict() }).strict(),
  z.object({ version: z.literal(2), transaction: z.string().uuid(),
    manifests: z.object({ 'project.json': guardedEntrySchema, 'photos.json': guardedEntrySchema }).strict() }).strict(),
  // Version 3 also carries the ledger line this save appends, serialized once so recovery appends the same bytes.
  z.object({ version: z.literal(3), transaction: z.string().uuid(),
    manifests: z.object({ 'project.json': guardedEntrySchema, 'photos.json': guardedEntrySchema }).strict(),
    checkpoint: z.string().max(maximumCheckpointBytes) }).strict(),
]);
const ownerFields = { pid: z.number().int().positive().max(2147483647), token: z.string().uuid() };
const ownerSchema = z.discriminatedUnion('version', [
  z.object({ version: z.literal(1), ...ownerFields }).strict(),
  z.object({ version: z.literal(2), ...ownerFields, endpoint: z.string().min(1).max(256),
    directory: z.object({ device: z.string(), inode: z.string() }).strict().optional() }).strict(),
]);
type ManifestEdit = { before: Buffer; after: Buffer } | { sha256: string };
type Journal = { transaction: string; manifests: Record<ManifestName, ManifestEdit>; checkpoint?: string };
const digest = (bytes: Buffer) => createHash('sha256').update(bytes).digest('hex');

export class CommittedProjectSaveError extends Error {
  constructor(message: string, options?: ErrorOptions) {
    super(message, options);
    this.name = 'CommittedProjectSaveError';
  }
}

function code(error: unknown) {
  return (error as NodeJS.ErrnoException | undefined)?.code;
}

async function syncDirectory(path: string) {
  const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_DIRECTORY);
  try { await handle.sync(); }
  finally { await handle.close(); }
}

async function directory(path: string, parent: string, create: boolean) {
  let info = await lstat(path).catch((error: unknown) => {
    if (code(error) !== 'ENOENT') throw error;
    return undefined;
  });
  if (!info && create) {
    await mkdir(path, { mode: 0o700 }).catch((error: unknown) => { if (code(error) !== 'EEXIST') throw error; });
    await syncDirectory(parent);
    info = await lstat(path);
  }
  if (!info) return undefined;
  if (!info.isDirectory() || info.isSymbolicLink() || await realpath(path) !== path) {
    throw new Error(path + ' must be a real directory.');
  }
  return path;
}

// Machine-local runtime state (writer lock, pending-save journal, save ledger) lives in App Support, one folder per
// book keyed by its filesystem identity (ADR 0010), so a package in a synced folder never carries it to another Mac.
// A same-volume move keeps the inode and birth time and so the state; a Finder duplicate starts with its own.
let stateRoot: string | undefined;
/** The native app's states of books (`<userData>/books`), beside this app's. */
let nativeBooks: string | undefined;
export function configurePersistence(directory: string) { stateRoot = directory; nativeBooks = join(dirname(directory), 'books'); }

async function stateFolder(folder: string, create: boolean) {
  const root = stateRoot;
  // Reading before configuration finds no state. Writing without it must fail rather than put state somewhere unscoped.
  if (!root) { if (create) throw new Error('Book persistence is not configured.'); return undefined; }
  const key = await sourceBookKey(await realpath(folder));
  if (create) await mkdir(root, { recursive: true, mode: 0o700 });
  else if (!await lstat(root).catch(() => undefined)) return undefined;
  return directory(join(await realpath(root), key), await realpath(root), create);
}

/** The book's App Support state folder (see above), for other machine-local state such as sync records; undefined
 * when reading finds none. */
export const bookStateFolder = (folder: string, create: boolean) => stateFolder(folder, create);

// Releases before ADR 0010 kept this state inside the package. It is only read for migration, never created.
async function legacyFolder(folder: string, ...names: string[]) {
  let path = await realpath(folder);
  for (const name of ['.imageflow', ...names]) {
    const next = await directory(join(path, name), path, false);
    if (!next) return undefined;
    path = next;
  }
  return path;
}

// A short-lived file in the book root, renamed into place. Staging beside the target avoids EXDEV when the book is
// on another volume than App Support. `.imageflow-write-*` is ignored by revision tracking.
const stagingName = () => '.imageflow-write-' + randomUUID() + '.tmp';

async function boundedFile(path: string, maximum: number) {
  const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try {
    const info = await handle.stat();
    if (!info.isFile() || info.size > maximum) throw new Error(path + ' is not a bounded regular file.');
    // Read at most the allowed bytes even if another process grows the file after stat().
    const bytes = Buffer.alloc(info.size + 1);
    let count = 0;
    while (count < bytes.length) {
      const result = await handle.read(bytes, count, bytes.length - count, count);
      if (!result.bytesRead) break;
      count += result.bytesRead;
    }
    const after = await handle.stat();
    if (count !== info.size || after.size !== info.size || after.mtimeMs !== info.mtimeMs || after.ctimeMs !== info.ctimeMs) {
      throw new Error(path + ' changed while it was being read.');
    }
    return { bytes: bytes.subarray(0, count), info };
  } finally { await handle.close(); }
}

async function manifest(folder: string, name: typeof names[number]) {
  const root = await realpath(folder);
  const actual = await realpath(join(root, name));
  const path = relative(root, actual);
  if (!path || path === '..' || path.startsWith('..' + sep) || isAbsolute(path)) {
    throw new Error(name + ' points outside the book folder.');
  }
  return (await boundedFile(actual, maximumManifestBytes)).bytes;
}

function validateManifest(name: typeof names[number], bytes: Buffer) {
  if (bytes.length > maximumManifestBytes) throw new Error(name + ' exceeds the 16 MB save limit.');
  let value: unknown;
  try { value = JSON.parse(bytes.toString('utf8')); }
  catch { throw new Error(name + ' contains invalid JSON in the pending save.'); }
  if (!(name === 'project.json' ? projectSchema : photoIndexSchema).safeParse(value).success) {
    throw new Error(name + ' contains invalid book data in the pending save.');
  }
}

// A photo index that holds a photo without a file needs a project.json of book format 4 beside it, so builds that cannot
// read such an entry refuse the book with a request to update instead of failing on photos.json (ADR 0011). Every
// writer sets it (`withBookFormat`); this is the check that none forgot.
function requireBookFormat(manifests: ProjectManifests) {
  const project = projectSchema.parse(JSON.parse(manifests['project.json'].toString('utf8')));
  const photos = photoIndexSchema.parse(JSON.parse(manifests['photos.json'].toString('utf8')));
  const written = (JSON.parse(manifests['project.json'].toString('utf8')) as { schemaVersion: number }).schemaVersion;
  const needed = bookFormatOf(project, photos);
  if (needed >= 4 && written < needed) throw new Error('project.json must be saved as book format ' + needed + (needed === 4 ? ' for photos.json' : '') + '. Nothing was saved.');
}

function decodeSource(name: typeof names[number], text: string) {
  const bytes = Buffer.from(text, 'base64');
  if (bytes.toString('base64') !== text) throw new Error('The pending save contains invalid base64 manifest data.');
  validateManifest(name, bytes);
  return bytes;
}

function decodeJournal(bytes: Buffer): Journal {
  let value: unknown;
  try { value = JSON.parse(bytes.toString('utf8')); }
  catch { throw new Error('The pending save journal contains invalid JSON. Preserve it and restore a valid journal before opening this book.'); }
  const parsed = journalSchema.safeParse(value);
  if (!parsed.success) throw new Error('The pending save journal has an unsupported version or invalid manifest entries. Preserve it before repairing this book.');
  const { transaction, manifests } = parsed.data;
  const checkpoint = parsed.data.version === 3 ? parsed.data.checkpoint : undefined;
  if (checkpoint !== undefined && parseCheckpoint(checkpoint)?.checkpoint !== transaction) {
    throw new Error('The pending save journal has an invalid history record. Preserve it before repairing this book.');
  }
  return {
    transaction, checkpoint,
    manifests: Object.fromEntries(names.map((name) => {
      const entry = manifests[name];
      return [name, 'sha256' in entry ? entry : { before: decodeSource(name, entry.before), after: decodeSource(name, entry.after) }];
    })) as Journal['manifests'],
  };
}

async function writeDurably(path: string, bytes: Buffer | string) {
  const handle = await open(path, constants.O_WRONLY | constants.O_CREAT | constants.O_EXCL | constants.O_NOFOLLOW, 0o600);
  try { await handle.writeFile(bytes); await handle.sync(); }
  finally { await handle.close(); }
}

function parseCheckpoint(line: string) {
  try {
    const parsed = checkpointRecordSchema.safeParse(JSON.parse(line));
    return parsed.success ? parsed.data : undefined;
  } catch { return undefined; }
}

/** The ledger line for a save, bounded so one record never dominates the ledger. Long change lists are cut. */
function checkpointLine(transaction: string, checkpoint: SaveCheckpoint, before: ProjectManifests, after: ProjectManifests) {
  const manifests = Object.fromEntries(names.map((name) => [name, { before: digest(before[name]), after: digest(after[name]) }]));
  const time = new Date().toISOString();
  const given = checkpoint.mcp;
  const pulled = checkpoint.pull?.files.filter((path) => path.length <= 300) ?? [];
  const pull = checkpoint.pull && { spreads: checkpoint.pull.spreads, files: pulled.slice(0, 50),
    ...(checkpoint.pull.files.length > Math.min(50, pulled.length) ? { truncated: true as const } : {}) };
  const lists = given && {
    changes: given.changes?.slice(0, 200).map((change) => change.slice(0, 300)),
    affectedSpreads: given.affectedSpreads?.slice(0, 200),
    references: given.references && Object.fromEntries(Object.entries(given.references).slice(0, 200)),
    sources: given.sources?.slice(0, 20),
  };
  let truncated = !!given && (given.changes?.length !== lists?.changes?.length || given.affectedSpreads?.length !== lists?.affectedSpreads?.length ||
    Object.keys(given.references ?? {}).length !== Object.keys(lists?.references ?? {}).length || given.sources?.length !== lists?.sources?.length);
  for (let keep = 200; ; keep = Math.floor(keep / 2)) {
    const mcp = given && lists && { ...given, changes: lists.changes?.slice(0, keep), affectedSpreads: lists.affectedSpreads?.slice(0, keep),
      references: lists.references && Object.fromEntries(Object.entries(lists.references).slice(0, keep)), sources: lists.sources, ...(truncated ? { truncated: true as const } : {}) };
    const line = JSON.stringify({ version: 1, checkpoint: transaction, time, origin: checkpoint.origin,
      label: checkpoint.label.slice(0, 160), manifests, ...(mcp ? { mcp } : {}),
      ...(pull ? { pull } : {}) });
    if (Buffer.byteLength(line) <= maximumCheckpointBytes && parseCheckpoint(line)) return line;
    if (!given || !keep) throw new Error('Could not record this save in the book history.');
    truncated = true;
  }
}

async function historyFolder(root: string, create: boolean) {
  const state = await stateFolder(root, create);
  return state && directory(join(state, 'history'), state, create);
}

async function readAt(handle: FileHandle, position: number, length: number) {
  const bytes = Buffer.alloc(length);
  let count = 0;
  while (count < length) {
    const { bytesRead } = await handle.read(bytes, count, length - count, position + count);
    if (!bytesRead) break;
    count += bytesRead;
  }
  return bytes.subarray(0, count);
}

/** Writes every byte. A short write, for example on a nearly full disk, continues where it stopped. */
async function writeAt(handle: FileHandle, bytes: Buffer, position: number) {
  let count = 0;
  while (count < bytes.length) {
    const { bytesWritten } = await handle.write(bytes, count, bytes.length - count, position + count);
    if (!bytesWritten) throw new Error('Could not write the book history.');
    count += bytesWritten;
  }
}

/**
 * The complete lines in the last `maximum` bytes of a file of `size` bytes. A record cut by the window start is
 * dropped, so memory stays bounded however large the file has grown.
 */
async function tailLines(handle: FileHandle, size: number, maximum: number) {
  const start = Math.max(0, size - maximum);
  // One byte more shows whether the first line in the window starts exactly at its boundary.
  const bytes = await readAt(handle, Math.max(0, start - 1), size - Math.max(0, start - 1));
  const text = (start > 0 ? bytes.subarray(bytes.indexOf(0x0a) + 1) : bytes).toString('utf8');
  return text.split('\n').filter(Boolean);
}

/**
 * Appends a save's ledger line exactly once. Only the pending save appends, under the writer lock, so an incomplete
 * final line can only be this save's interrupted append: it is cut and written again. A complete final line for this
 * transaction is kept. Any other unterminated tail is sealed as an unreadable line instead of blocking the save.
 */
async function appendCheckpoint(root: string, line: string, transaction: string) {
  const folder = await historyFolder(root, true);
  if (!folder) throw new Error('Could not create the book history directory.');
  const path = join(folder, 'ledger.jsonl');
  const record = Buffer.from(line + '\n');
  const handle = await open(path, constants.O_RDWR | constants.O_CREAT | constants.O_NOFOLLOW, 0o600);
  try {
    const info = await handle.stat();
    if (!info.isFile()) throw new Error(path + ' is not a regular file.');
    let size = info.size;
    if (!size) {
      // A first save in App Support imports the in-package ledger of an older release so history and idempotency continue.
      const legacy = await ledgerLines(await legacyFolder(root, 'history'), Math.max(0, ledgerLimits.retainedBytes - record.length));
      if (legacy?.length) {
        const seed = Buffer.from(legacy.map((entry) => entry + '\n').join(''));
        await writeAt(handle, seed, 0);
        size = seed.length;
      }
    }
    const window = 2 * record.length + 2;
    const tail = await readAt(handle, Math.max(0, size - window), Math.min(size, window));
    if (tail.length && tail.at(-1) !== 0x0a) {
      const start = tail.lastIndexOf(0x0a) + 1;
      const fragment = tail.subarray(start);
      const whole = start > 0 || tail.length === size;
      if (whole && record.subarray(0, fragment.length).equals(fragment)) {
        size -= fragment.length;
        await handle.truncate(size);
      } else {
        await writeAt(handle, Buffer.from('\n'), size);
        size += 1;
      }
    }
    const end = (await readAt(handle, Math.max(0, size - record.length - 1), Math.min(size, record.length + 1))).toString('utf8');
    const last = end.slice(0, -1).split('\n').at(-1) ?? '';
    if (parseCheckpoint(last)?.checkpoint === transaction) {
      await handle.sync();
    } else if (size + record.length <= ledgerLimits.bytes) {
      await writeAt(handle, record, size);
      await handle.sync();
    } else {
      // Rewrite the newest records into a new file and rename it over the ledger, so a crash keeps one or the other.
      // Only the retained window is read, even when the ledger grew far past its limit outside ImageFlow.
      const kept = await tailLines(handle, size, Math.max(0, ledgerLimits.retainedBytes - record.length));
      const temporary = join(folder, 'ledger-' + randomUUID() + '.tmp');
      await writeDurably(temporary, kept.map((entry) => entry + '\n').join('') + record.toString('utf8'));
      await fs.rename(temporary, path);
    }
  } finally { await handle.close(); }
  // Covers a newly created ledger and a pruning rename.
  await syncDirectory(folder);
}

export type SaveLedger = {
  records: CheckpointRecord[];
  // Lines that could not be read, such as a sealed interrupted write. They are skipped.
  unreadable: number;
  // SHA-256 of each manifest on disk now, or null when it is missing or unreadable.
  current: Record<ManifestName, string | null>;
};

/** The newest complete lines of a history folder's ledger, or undefined when there is none. */
async function ledgerLines(history: string | undefined, maximum = ledgerLimits.bytes + 2 * maximumCheckpointBytes) {
  if (!history) return undefined;
  const path = join(history, 'ledger.jsonl');
  const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK).catch((error: unknown) => {
    if (code(error) !== 'ENOENT') throw error;
    return undefined;
  });
  if (!handle) return undefined;
  try {
    const info = await handle.stat();
    if (!info.isFile()) throw new Error(path + ' is not a regular file.');
    // A ledger grown past its limit outside ImageFlow is read from its newest records; the next save prunes it.
    return await tailLines(handle, info.size, maximum);
  } finally { await handle.close(); }
}

/** The retained checkpoints of a book, oldest first. Reading never creates the history folder. */
export async function readSaveLedger(folder: string): Promise<SaveLedger> {
  const root = await realpath(folder);
  const current = Object.fromEntries(await Promise.all(names.map(async (name) =>
    [name, await manifest(root, name).then(digest, () => null)]))) as SaveLedger['current'];
  // A missing folder or ledger is an empty history. Any other failure is reported, because an empty answer would let
  // a retried request commit again. The in-package ledger of an older release is read until the first save imports it.
  const lines = await ledgerLines(await historyFolder(root, false)) ?? await ledgerLines(await legacyFolder(root, 'history')) ?? [];
  const records: CheckpointRecord[] = [];
  let unreadable = 0;
  for (const line of lines) {
    const record = parseCheckpoint(line);
    if (record) records.push(record); else unreadable++;
  }
  return { records, unreadable, current };
}

/** Manifests whose bytes differ between the end of one checkpoint and the start of the next: edits made outside
 * ImageFlow, or by a save the ledger no longer retains. The hashes say neither how many edits there were nor when. */
export function changedBetween(previous: CheckpointRecord['manifests'] | undefined, next: Record<ManifestName, string | null>) {
  if (!previous) return [];
  return names.filter((name) => previous[name].after !== next[name]);
}

function conflict(name: string, journal: string) {
  return new Error(name + ' changed outside ImageFlow during an interrupted save. Preserve ' + journal + ' and restore this manifest to its recorded original or saved bytes before reopening.');
}

async function recoveryManifest(folder: string, name: typeof names[number], journal: string) {
  try { return await manifest(folder, name); }
  catch (error) {
    if (code(error) === 'ENOENT') throw conflict(name, journal);
    throw error;
  }
}

// The journal in App Support, else one an older release left inside the package (recovered, then removed).
async function pendingJournal(folder: string) {
  for (const internal of [await stateFolder(folder, false), await legacyFolder(folder, 'persistence')]) {
    if (!internal) continue;
    const path = join(internal, 'pending-save.json');
    const pending = await boundedFile(path, maximumJournalBytes).catch((error: unknown) => {
      if (code(error) !== 'ENOENT') throw error;
      return undefined;
    });
    if (pending) return { internal, path, ...pending };
  }
  return undefined;
}

async function finishSave(folder: string, pending: NonNullable<Awaited<ReturnType<typeof pendingJournal>>>, journal: Journal) {
  // Intended bytes are staged beside their target in the book root (cross-volume rename fails with EXDEV) and are
  // removed again whatever happens: the journal holds them for any later recovery.
  const staged = new Map<string, string>();
  try {
    // Validate every manifest before publishing any of them. Recheck each immediately before its rename as well.
    for (const name of names) {
      const bytes = await recoveryManifest(folder, name, pending.path);
      const entry = journal.manifests[name];
      if ('sha256' in entry) {
        if (digest(bytes) !== entry.sha256) throw conflict(name, pending.path);
        validateManifest(name, bytes);
      } else {
        if (!bytes.equals(entry.before) && !bytes.equals(entry.after)) throw conflict(name, pending.path);
        if (!bytes.equals(entry.after)) {
          const path = join(folder, stagingName());
          staged.set(name, path);
          await writeDurably(path, entry.after);
        }
      }
    }
    if (staged.size) await syncDirectory(folder);
    for (const name of names) {
      const bytes = await recoveryManifest(folder, name, pending.path);
      const entry = journal.manifests[name];
      if ('sha256' in entry) {
        if (digest(bytes) !== entry.sha256) throw conflict(name, pending.path);
        continue;
      }
      if (bytes.equals(entry.after)) continue;
      if (!bytes.equals(entry.before)) throw conflict(name, pending.path);
      // Both destinations are fixed names in the project root. rename() replaces a link rather than following it.
      await fs.rename(staged.get(name)!, join(folder, name));
      staged.delete(name);
      await syncDirectory(folder);
    }
  } finally {
    await Promise.all([...staged.values()].map((path) => rm(path, { force: true })));
  }
  const current = await boundedFile(pending.path, maximumJournalBytes);
  if (current.info.ino !== pending.info.ino || current.info.dev !== pending.info.dev || !current.bytes.equals(pending.bytes)) {
    throw new Error('The pending save journal changed during recovery. Preserve it and reopen the book after resolving the conflict.');
  }
  // The journal stays until the history record is durable, so recovery can finish recording this save.
  if (journal.checkpoint) await appendCheckpoint(folder, journal.checkpoint, journal.transaction);
  await unlink(pending.path);
  await syncDirectory(pending.internal);
}

export async function recoverProjectSave(folder: string, { readOnly = false }: { readOnly?: boolean } = {}) {
  // At most one journal per location. Loop in case a legacy journal sits beside one in App Support.
  for (let pending = await pendingJournal(folder); pending; pending = await pendingJournal(folder)) {
    if (readOnly) throw new Error('This book has an interrupted save. Open it as a writable book to recover ' + pending.path + ' before checking or previewing it.');
    await finishSave(await realpath(folder), pending, decodeJournal(pending.bytes));
  }
  // What an import killed before its save committed left behind, now that the book is as its manifests say.
  if (!readOnly) await settleImports(folder);
}

// --- Imports ---------------------------------------------------------------------------------------------------------
// An import copies its files into a staging folder in the book, then gives them their final names, and only then saves
// the manifests that refer to them, with the same journal as any save. So a kill leaves the book complete (the save is
// in its journal, which any build recovers) or leaves files nothing refers to. The staging folder and the final names
// are recorded first, in a record in the book's machine-local state folder, because that is the only place that is this
// Mac's own: the book folder may be synced, and another Mac's import, journal or lock must never be taken for ours.
// Whatever a record names and no manifest refers to is removed by the next writable open of the book on this Mac, and
// nothing else is ever removed. The copies are not synced to disk before the save: a power loss is not covered, a kill is.
const stagingPattern = /^\.imageflow-write-import-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.tmp$/;
const recordPattern = /^import-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.json$/;
const importTarget = (target: string) => {
  const [folder, name, ...more] = target.split('/');
  return !more.length && ['photos', 'texts', 'files'].includes(folder) && !!name && name !== '.' && name !== '..' && !/[\\\0]/.test(name);
};
const importRecordSchema = z.object({ version: z.literal(1), staging: z.string().regex(stagingPattern),
  targets: z.array(z.string().refine(importTarget)).max(100000) }).strict();
const linkless = ['EPERM', 'ENOTSUP', 'EOPNOTSUPP', 'EXDEV', 'EMLINK', 'EINVAL', 'ENOSYS'];
// Records of imports under way in this process: a load of the same book meanwhile must not settle them.
const activeImports = new Set<string>();

export type ImportStaging = Awaited<ReturnType<typeof beginImport>>;

/** Starts an import: records its staging folder, then makes it in the book. */
export async function beginImport(folder: string) {
  const root = await realpath(folder);
  const internal = await stateFolder(root, true);
  if (!internal) throw new Error('Could not create the book save directory.');
  const id = randomUUID();
  const staging = '.imageflow-write-import-' + id + '.tmp';
  const recordPath = join(internal, 'import-' + id + '.json');
  activeImports.add(recordPath);
  const write = async (targets: readonly string[]) => {
    const temporary = join(internal, '.import-' + id + '.tmp');
    await rm(temporary, { force: true });
    await writeDurably(temporary, JSON.stringify({ version: 1, staging, targets }) + '\n');
    await fs.rename(temporary, recordPath);
    await syncDirectory(internal);
  };
  const moved: string[] = [];
  try {
    await write([]);
    await mkdir(join(root, staging), { mode: 0o700 });
  } catch (error) {
    activeImports.delete(recordPath);
    await rm(recordPath, { force: true });
    throw error;
  }
  const forget = async () => {
    await rm(join(root, staging), { recursive: true, force: true });
    await rm(recordPath, { force: true });
  };
  return {
    /** Where a file is copied to, under the staging folder. */
    path: (name: string) => join(root, staging, name),
    /**
     * Gives the staged files their final names (`to`, as `photos/<name>`), one by one. A name that exists already, or a
     * file that is not in the staging folder any more, is an error: nothing is replaced and nothing is skipped.
     */
    async moveIn(moves: readonly { from: string; to: string }[]) {
      for (const { to } of moves) if (!importTarget(to)) throw new Error(to + ' is not a place an import may put a file.');
      await write(moves.map(({ to }) => to));
      for (const { from, to } of moves) {
        const source = join(root, staging, from);
        const target = join(root, to);
        if (!(await lstat(source).catch(() => undefined))?.isFile()) throw new Error('The staged copy of ' + to + ' is missing. The import was not saved.');
        let linked = false;
        try { await link(source, target); linked = true; }
        catch (error) {
          // A hard link never replaces a file that is already there. Volumes that cannot link (exFAT, some network
          // shares) get a rename after looking, as the folder sync store does (sync-store-folder.ts).
          if (!linkless.includes(code(error) ?? '')) throw error;
          if (await lstat(target).catch(() => undefined)) throw Object.assign(new Error('EEXIST: ' + to + ' exists already.'), { code: 'EEXIST' });
          await fs.rename(source, target);
        }
        moved.push(target);
        if (linked) await unlink(source);
      }
      for (const parent of new Set(moves.map(({ to }) => dirname(join(root, to))))) await syncDirectory(parent);
    },
    /** The save failed before its journal was published: the import leaves nothing behind. */
    async abort() {
      activeImports.delete(recordPath);
      for (const target of moved) await rm(target, { force: true });
      await forget();
    },
    /** The save is done and the files are in place. A failure here leaves the record, which the next open settles. */
    async finish() {
      activeImports.delete(recordPath);
      // The record stops naming the files first: whatever happens to the staging folder, a later open cannot take the
      // files the book refers to now (and Redo may need after an Undo) for leftovers.
      await write([]).catch(() => rm(recordPath, { force: true }));
      await rm(join(root, staging), { recursive: true, force: true }).then(() => rm(recordPath, { force: true })).catch(() => {});
    },
    /** The save's journal was published and it needs recovery: the files stay, and the next writable open settles them. */
    release() { activeImports.delete(recordPath); },
  };
}

function manifestStrings(bytes: Buffer, into: Set<string>) {
  const collect = (value: unknown): void => {
    if (typeof value === 'string') into.add(value);
    else if (Array.isArray(value)) value.forEach(collect);
    else if (value && typeof value === 'object') Object.values(value).forEach(collect);
  };
  collect(JSON.parse(bytes.toString('utf8')));
}

/**
 * Removes what this Mac's records of imports name and no manifest refers to: the final names of a copy that was never
 * saved, and the staging folder, and then the record. Only by the writer, only for records no import of this process is
 * still using, and only once for each time this process takes the lock: a book that is loaded again while it is open has
 * files an Undo took out that Redo needs. If a manifest cannot be read, nothing is removed, and a record whose cleanup
 * fails is kept for the next open, which goes on meanwhile.
 */
async function settleImports(folder: string) {
  const location = await realpath(folder).catch(() => undefined);
  const lock = location ? [...heldLocks].find((held) => held.folder === location) : undefined;
  if (!lock) return;
  // On a later load under the same lock only records with nothing left to decide go: every file they name is referred to
  // (a save that was interrupted has been finished since). No file is removed then.
  const first = !lock.settled;
  lock.settled = true;
  try {
    const root = await realpath(folder);
    const internal = await stateFolder(root, false);
    if (!internal) return;
    const records = (await readdir(internal)).filter((name) => recordPattern.test(name) && !activeImports.has(join(internal, name)));
    if (!records.length) return;
    const mentioned = new Set<string>();
    for (const name of names) manifestStrings(await manifest(root, name), mentioned);
    for (const name of records) {
      const path = join(internal, name);
      try {
        const record = importRecordSchema.parse(JSON.parse((await boundedFile(path, 16 * 1024 * 1024)).bytes.toString('utf8')));
        if (!first && !record.targets.every((target) => mentioned.has(target))) continue;
        let done = true;
        for (const target of record.targets) {
          if (mentioned.has(target)) continue;
          const file = join(root, target);
          try { if ((await lstat(file).catch(() => undefined))?.isFile()) await rm(file, { force: true }); } catch { done = false; }
        }
        await rm(join(root, record.staging), { recursive: true, force: true });
        if (done) await rm(path, { force: true });
      } catch { /* this record stays for the next open */ }
    }
  } catch { /* the book opens regardless; the records stay */ }
}

/** Why nothing is saved to a book whose lock across both apps this app no longer holds. */
export const lostLockMessage = 'ImageFlow no longer holds the lock on this book, so the edit was not saved: the newer ImageFlow app may have opened it. Close the book and open it again.';

export async function persistProjectManifests(folder: string, before: ProjectManifests, after: ProjectManifests,
  checkpoint: SaveCheckpoint = { origin: 'app', label: 'Book edit' }) {
  const root = await realpath(folder);
  if ([...heldLocks].some((held) => held.folder === root && held.lost())) throw new Error(lostLockMessage);
  for (const name of names) {
    validateManifest(name, before[name]);
    if (!before[name].equals(after[name])) validateManifest(name, after[name]);
  }
  requireBookFormat(after);
  const internal = await stateFolder(root, true);
  if (!internal) throw new Error('Could not create the book save directory.');
  if (await pendingJournal(root)) throw new Error('A previous book save needs recovery. Reload this book before making another edit.');
  for (const name of names) if (!(await manifest(root, name)).equals(before[name])) throw new Error('The book changed on disk. Reload before making more edits.');
  const transaction = randomUUID();
  const line = checkpointLine(transaction, checkpoint, before, after);
  const edits = Object.fromEntries(names.map((name) => [name, before[name].equals(after[name])
    ? { sha256: digest(before[name]) } : { before: before[name], after: after[name] }])) as Journal['manifests'];
  const bytes = Buffer.from(JSON.stringify({ version: 3, transaction, manifests: Object.fromEntries(names.map((name) => {
    const entry = edits[name];
    return [name, 'sha256' in entry ? entry : { before: entry.before.toString('base64'), after: entry.after.toString('base64') }];
  })), checkpoint: line }) + '\n');
  // The journal is staged in its own folder next to its final name, so the hard link publishing it stays on one volume.
  const staging = await mkdtemp(join(internal, 'save-'));
  let published = false;
  let complete = false;
  try {
    const source = join(staging, 'journal.json');
    await writeDurably(source, bytes);
    await syncDirectory(staging);
    const path = join(internal, 'pending-save.json');
    await link(source, path);
    published = true;
    checkpoint.id = transaction;
    await syncDirectory(internal);
    const pending = { internal, path, ...await boundedFile(path, maximumJournalBytes) };
    await finishSave(root, pending, { transaction, manifests: edits, checkpoint: line });
    complete = true;
  } catch (error) {
    if (published) throw new CommittedProjectSaveError('The save was interrupted after its recovery journal was committed. Reload this book to finish saving before making more edits.', { cause: error });
    throw error;
  } finally {
    if (!published || complete) {
      try { await rm(staging, { recursive: true }); }
      catch (error) {
        if (published) throw new CommittedProjectSaveError('The book was saved, but its internal staging folder could not be removed. Reload the book before making more edits.', { cause: error });
        throw error;
      }
    }
  }
}

function processAlive(pid: number) {
  try { process.kill(pid, 0); return true; }
  catch (error) {
    if (code(error) === 'ESRCH') return false;
    if (code(error) === 'EPERM') return true;
    throw error;
  }
}

async function readOwner(path: string) {
  const file = await boundedFile(path, 2048);
  let value: unknown;
  try { value = JSON.parse(file.bytes.toString('utf8')); }
  catch { throw new Error('The book writer lock is invalid. Preserve ' + path + ' and resolve its ownership before opening the book.'); }
  const result = ownerSchema.safeParse(value);
  if (!result.success) throw new Error('The book writer lock is invalid. Preserve ' + path + ' and resolve its ownership before opening the book.');
  return { ...file, owner: result.data };
}

type Owner = Awaited<ReturnType<typeof readOwner>>['owner'];
const liveMessage = (owner: Owner) => owner.version === 1
  ? 'This book has a legacy writer lock for a live or reused process ID. Close other ImageFlow sessions and resolve the recorded ownership before reopening.'
  : 'This book is already open for editing in another ImageFlow session.';
// Whether a recorded owner is a live writer. `directory` is the identity of the folder the lock is being claimed for.
async function ownerLive(owner: Owner, directory: { device: string; inode: string }) {
  if (owner.version === 1) return processAlive(owner.pid);
  return (!owner.directory || owner.directory.device === directory.device && owner.directory.inode === directory.inode) &&
    await isLockOwnerAlive(owner.endpoint, owner.token);
}

// Call before opening a writable project and keep the returned release function for that editor's lifetime.
// Books this process holds the writer lock for, by their current folder. Derived files such as assets-meta.json are
// written only while the lock is held (ADR 0010).
// `lost`: the lock of the kernel that the native app takes too is not held right now (shared-lock.ts). The book then counts
// as not locked, and nothing is saved to it: the native app may have it.
const heldLocks = new Set<{ folder: string; settled?: boolean; lost(): boolean }>();
export async function holdsProjectLock(folder: string) {
  const location = await realpath(folder).catch(() => undefined);
  return !!location && [...heldLocks].some((held) => held.folder === location && !held.lost());
}

// The gate keeps acquirers from stepping on each other's work in the common case, and a dead owner's gate is taken over
// below. It is not what makes the lock exclusive: that is the exclusive links to `writer.lock` (and to the claim of a
// stale one), so an acquirer whose gate was taken over, however long it stalled, cannot end up holding a second lock.
// A live acquirer records itself in the gate within moments of making it, so a gate that has none (or only part of one,
// cut short by a kill) and has not been touched for this long was abandoned. A gate that does hold a record is judged by
// its owner alone, as `writer.lock` is, however old it is. A time this far ahead of the clock (the clock was set back)
// counts as old too, or the gate would block until the clock caught up.
const gateGraceMs = 30_000;

// What a gate's owner.json says: its owner; nothing yet; or the start of a JSON text that was cut short. Anything else
// (a read that failed, a record of a newer version, a file that is not a plain record) is not for this build to judge.
async function readGateRecord(path: string) {
  let file: Awaited<ReturnType<typeof boundedFile>>;
  try { file = await boundedFile(path, 2048); }
  catch (error) {
    if (code(error) === 'ENOENT') return 'absent' as const;
    // EACCES, EMFILE, EIO and the like: the record exists and cannot be judged, so the gate is kept and the error shown.
    if (code(error) !== undefined) throw error;
    return 'unusable' as const;
  }
  let value: unknown;
  try { value = JSON.parse(file.bytes.toString('utf8')); }
  catch { return 'incomplete' as const; }
  const result = ownerSchema.safeParse(value);
  return result.success ? { owner: result.data } : 'unusable' as const;
}

/**
 * Makes way for a new acquirer when the `writer-lock-acquire` gate was left by an owner that is gone: one whose recorded
 * endpoint no longer answers for its token (`ownerLive`, the test `writer.lock` recovery uses), or one that never
 * finished recording itself and is old (`gateGraceMs`). A gate whose recorded owner answers is not taken over. Returns whether to try the
 * gate again; false means it belongs to someone who may still be using it.
 *
 * The takers race, so the gate is not deleted: it is renamed to a name made from its own identity, which only one of
 * them can ever do. A taker that read the same dead gate and acts late finds that name taken (a folder with the marker
 * in it) and loses. The renamed folder stays as the record that this gate was taken over, as `writer-stale-*.json` does
 * for a lock. Taking the gate over does not decide who gets the lock: that is the exclusive `link` to `writer.lock`.
 */
async function takeOverDeadGate(internal: string, gate: string, directoryIdentity: { device: string; inode: string }) {
  const missing = (error: unknown) => { if (code(error) !== 'ENOENT') throw error; return undefined; };
  const first = await lstat(gate, { bigint: true }).catch(missing);
  if (!first) return true;
  if (!first.isDirectory()) return false;
  const recordPath = join(gate, 'owner.json');
  const record = await readGateRecord(recordPath);
  if (record === 'unusable') return false;
  let dead: boolean;
  if (typeof record === 'object') dead = !await ownerLive(record.owner, directoryIdentity);
  else {
    const abandoned = (time: number) => Math.abs(Date.now() - time) > gateGraceMs;
    const written = await lstat(recordPath).catch(missing);
    dead = abandoned(Number(first.mtimeMs)) && (!written || abandoned(written.mtimeMs));
  }
  if (!dead) return false;
  const same = (info: Awaited<ReturnType<typeof lstat>> | undefined) => !!info && info.ino === first.ino && info.dev === first.dev;
  const again = await lstat(gate, { bigint: true }).catch(missing);
  if (!again) return true;
  // Another taker has been and gone, and a new gate stands: judge that one afresh.
  if (!same(again)) return true;
  // A gate with nothing in it could be replaced by the rename, so it gets something to be refused by. A taker that is
  // late can still put this file into a newer gate; its owner removes the gate with whatever is in it.
  try { await writeFile(join(gate, 'taken-over'), String(process.pid)); }
  catch (error) { if (code(error) === 'ENOENT') return true; throw error; }
  try { await fs.rename(gate, join(internal, 'writer-lock-acquire-dead-' + first.dev + '-' + first.ino + '-' + first.birthtimeNs)); }
  catch (error) { if (!['ENOENT', 'ENOTEMPTY', 'EEXIST'].includes(code(error) ?? '')) throw error; return true; }
  if (typeof record === 'object') await rm(join(internal, 'writer-' + record.owner.token + '.json'), { force: true });
  await syncDirectory(internal);
  return true;
}

const ownGate = async (gate: string, made: { dev: bigint; ino: bigint } | undefined) => {
  const now = await lstat(gate, { bigint: true }).catch(() => undefined);
  return !!now && !!made && now.dev === made.dev && now.ino === made.ino;
};

// Removes the gate this process made, and only that one: a gate that was taken over from a stalled acquirer, and made
// again by another, is not ours to remove.
async function removeOwnGate(gate: string, made: { dev: bigint; ino: bigint } | undefined) {
  for (let attempt = 0; ; attempt++) {
    const now = await lstat(gate, { bigint: true }).catch((error: unknown) => { if (code(error) !== 'ENOENT') throw error; return undefined; });
    if (!now || !made || now.dev !== made.dev || now.ino !== made.ino) return;
    try { await rm(gate, { recursive: true }); return; }
    catch (error) {
      // A taker that was late wrote its marker while this removed the folder: once more.
      if (code(error) === 'ENOENT') return;
      if (code(error) !== 'ENOTEMPTY' || attempt >= 3) throw error;
    }
  }
}

// Replaces the lock of an owner that is gone. Several things can happen to the acquirer on the way, so each step can be
// found half done by the next: the claim names its claimant, and one whose claimant is gone is claimed again.
//  1. The claim: this acquirer's own record, exclusively linked to `writer-claim-<P>-<n>.json`. A name that exists was
//     claimed by an acquirer that is live (this open is refused: someone is replacing the lock) or dead (the next n).
//     A `writer-stale-<P>.json` that exists decides nothing: a 1.0 build writes it before it removes the lock, but only
//     while it holds the gate, and a gate whose recorded owner answers is not taken over, so by the time this acquirer holds the
//     gate, whoever wrote it is gone or finished.
//  2. The lock is linked to a name of this acquirer, so that what is retired is the record it read, and removed only
//     while it still is that record.
//  3. Its evidence is kept as `writer-stale-<P>.json`, as before.
async function replaceStaleLock(internal: string, path: string, mine: string, previous: Awaited<ReturnType<typeof readOwner>>,
  directoryIdentity: { device: string; inode: string }, taken: Error, stillAtTheGate: () => Promise<boolean>) {
  const token = previous.owner.token;
  let claim: string | undefined;
  for (let n = 0; n < 4096 && !claim; n++) {
    const name = join(internal, 'writer-claim-' + token + '-' + n + '.json');
    try { await link(mine, name); claim = name; }
    catch (error) {
      if (code(error) !== 'EEXIST') throw error;
      // Only a claim that is gone or whose claimant is gone is passed; one that cannot be read refuses the open.
      const claimant = await readOwner(name).catch((problem: unknown) => { if (code(problem) !== 'ENOENT') throw problem; return undefined; });
      if (claimant && await ownerLive(claimant.owner, directoryIdentity)) throw taken;
    }
  }
  if (!claim) throw taken;
  try { await retireStaleLock(internal, path, token, taken, stillAtTheGate); }
  // An acquirer that fails takes its claim with it: it removes no lock any more, and left behind it would count for ever.
  catch (error) { await rm(claim, { force: true }).catch(() => {}); throw error; }
  // The claims for this lock are done with.
  for (const name of await readdir(internal)) if (name.startsWith('writer-claim-' + token + '-')) await rm(join(internal, name), { force: true });
}

async function retireStaleLock(internal: string, path: string, token: string, taken: Error, stillAtTheGate: () => Promise<boolean>) {
  const retiring = join(internal, 'writer-retiring-' + token + '-' + randomUUID() + '.json');
  try { await link(path, retiring); }
  catch (error) { if (code(error) === 'ENOENT') throw taken; throw error; }
  try {
    const held = await readOwner(retiring);
    const [current, linked] = await Promise.all([lstat(path, { bigint: true }), lstat(retiring, { bigint: true })]);
    // Still the record that was found dead, the same file, or a newer lock is not ours to remove.
    if (held.owner.token !== token || current.ino !== linked.ino || current.dev !== linked.dev) throw taken;
    // And only by the acquirer at the gate: one whose gate was taken over meanwhile may be looking at the lock of a
    // build that reads no claims.
    if (!await stillAtTheGate()) throw taken;
    await unlink(path);
    await syncDirectory(internal);
    await link(retiring, join(internal, 'writer-stale-' + token + '.json')).catch((error: unknown) => { if (code(error) !== 'EEXIST') throw error; });
  } catch (error) {
    if (code(error) === 'ENOENT') throw taken;
    throw error;
  } finally { await rm(retiring, { force: true }); }
}

// Records and files an acquirer killed on the way leaves in the state folder. The writer clears what no owner can still
// need: its own owner is gone, or it is old. Best effort: they never block an open.
async function sweepAcquisitionLeftovers(internal: string, directoryIdentity: { device: string; inode: string }) {
  const old = (time: number) => Math.abs(Date.now() - time) > gateGraceMs;
  for (const name of await readdir(internal)) {
    const file = join(internal, name);
    try {
      if (/^writer-[0-9a-f-]{36}\.json$/.test(name)) {
        // An acquirer's own record: gone when it is cut short and old, or its owner no longer answers.
        const info = await lstat(file);
        const record = await readOwner(file).then((value) => value.owner, () => undefined);
        if (record ? !await ownerLive(record, directoryIdentity) : old(info.mtimeMs)) await rm(file, { force: true });
      } else if (/^writer-retiring-[0-9a-f-]{36}-[0-9a-f-]{36}\.json$/.test(name)) {
        // The retired lock of an acquirer killed before it kept the evidence: keep it now.
        const retired = await readOwner(file);
        // Only the record the name says: a late claimant may have linked a newer lock here.
        if (name.startsWith('writer-retiring-' + retired.owner.token + '-')) await link(file, join(internal, 'writer-stale-' + retired.owner.token + '.json')).catch((error: unknown) => { if (code(error) !== 'EEXIST') throw error; });
        await rm(file, { force: true });
      } else if (/^\.import-[0-9a-f-]{36}\.tmp$/.test(name)) {
        if (old((await lstat(file)).mtimeMs)) await rm(file, { force: true });
      }
    } catch { /* left for the next open */ }
  }
}

const nativeMessage = 'This book is open for editing in the newer ImageFlow app. Close it there first.';

/** `lockf`: another tool than the system's, for the tests of a lock that is lost. */
export async function acquireProjectLock(folder: string, lockf?: string): Promise<ProjectLock> {
  const location = await realpath(folder);
  // Reading before configuration finds no state, and a lock must not be put somewhere unscoped.
  if (!nativeBooks) throw new Error('Book persistence is not configured.');
  // First of all, and held until the book is closed: the lock of the kernel that the native app takes too (shared-lock.ts).
  // Whoever has it is the one writer, in either order and when both open at once. Nothing of the book or of its state is
  // read for recovery, swept or replaced before it is held, since the other app may be in the middle of just that.
  const shared = await holdWriterLock(nativeBooks, location, process.platform, lockf);
  if (!shared) {
    throw new Error(await nativeAppHolds(nativeBooks, await sourceBookKey(location)).catch(() => false) ? nativeMessage
      : 'This book is already open for editing in another ImageFlow session.');
  }
  try { return await acquireRecordedLock(location, shared); }
  catch (error) { await shared(); throw error; }
}

/** This app's own lock without the shared one, as a 1.0 takes it. For the tests of what keeps such copies apart: they race
 * acquirers that the shared lock would have decided between before they met. */
export const acquireRecordedLockAlone = async (folder: string) => acquireRecordedLock(await realpath(folder), Object.assign(async () => {}, { lost: () => false }));

// This app's own lock, a record whose owner answers on a socket: what keeps two copies of this app apart, with the
// messages that say which, and what a native app from before the shared lock (1.2.0-beta.1) looks for. `shared` is the
// lock of the kernel, given back with this one.
async function acquireRecordedLock(location: string, shared: WriterLock): Promise<ProjectLock> {
  const rootInfo = await stat(location, { bigint: true });
  const directoryIdentity = { device: String(rootInfo.dev), inode: String(rootInfo.ino) };
  const identity = await sourceBookKey(location);
  // A native app from before the shared lock holds only its own. It would not know of this app's edits while it has the
  // book, and both would save it.
  if (nativeBooks && await nativeAppHolds(nativeBooks, identity)) throw new Error(nativeMessage);
  // A writer from a release before ADR 0010 recorded its lock in the package. Honor a live one, but never write there.
  const legacy = await legacyFolder(location);
  const legacyOwner = legacy && await readOwner(join(legacy, 'writer.lock')).catch((error: unknown) => {
    if (code(error) !== 'ENOENT') throw error;
    return undefined;
  });
  if (legacyOwner && await ownerLive(legacyOwner.owner, directoryIdentity)) throw new Error(liveMessage(legacyOwner.owner));
  const internal = await stateFolder(location, true);
  if (!internal) throw new Error('Could not create the book lock directory.');
  const gate = join(internal, 'writer-lock-acquire');
  const gateMessage = 'Book lock acquisition is in progress or was interrupted. Close other ImageFlow instances and inspect ' + gate + ' before retrying.';
  for (let attempt = 0; ; attempt++) {
    try { await mkdir(gate, { mode: 0o700 }); break; }
    catch (error) {
      if (code(error) !== 'EEXIST') throw error;
      if (attempt < 3 && await takeOverDeadGate(internal, gate, directoryIdentity)) continue;
      throw new Error(gateMessage);
    }
  }
  // The gate as this process made it. A gate is fresh when its acquirer looks at it, so no taker has judged it dead yet.
  const made = await lstat(gate, { bigint: true }).catch(() => undefined);
  const token = randomUUID();
  const path = join(internal, 'writer.lock');
  // The lock is linked from a file of its own, not through the gate: a stalled acquirer whose gate was taken over would
  // otherwise link whatever record the gate holds by then. The exclusive `link` to `writer.lock` decides the winner.
  const mine = join(internal, 'writer-' + token + '.json');
  const taken = new Error('This book is already open for editing in another ImageFlow session.');
  let owned: Awaited<ReturnType<typeof readOwner>> | undefined;
  let proof: Awaited<ReturnType<typeof createLockOwner>> | undefined;
  let displaced = false;
  try {
    try {
      const previous = await readOwner(path).catch((error: unknown) => {
        if (code(error) !== 'ENOENT') throw error;
        return undefined;
      });
      if (previous && await ownerLive(previous.owner, directoryIdentity)) throw new Error(liveMessage(previous.owner));
      proof = await createLockOwner(token);
      const owner = { version: 2 as const, pid: process.pid, token, endpoint: proof.endpoint, directory: directoryIdentity };
      await writeDurably(mine, JSON.stringify(owner));
      await syncDirectory(internal);
      // What anyone who finds the gate reads: the same file, there whole or not at all.
      try { await link(mine, join(gate, 'owner.json')); }
      catch (error) { if (code(error) === 'EEXIST' || code(error) === 'ENOENT') throw new Error(gateMessage); throw error; }
      await syncDirectory(gate);
      // The record may have gone into a gate another acquirer made after taking this one's over while it stalled.
      if (!await ownGate(gate, made)) {
        // It is taken out again, so that the gate's own acquirer can record itself, and this open is refused.
        const [there, own] = await Promise.all([lstat(join(gate, 'owner.json'), { bigint: true }), lstat(mine, { bigint: true })]).catch(() => []);
        if (there && own && there.ino === own.ino && there.dev === own.dev) await rm(join(gate, 'owner.json'), { force: true });
        throw new Error(gateMessage);
      }
      if (previous) await replaceStaleLock(internal, path, mine, previous, directoryIdentity, taken, () => ownGate(gate, made));
      try { await link(mine, path); }
      catch (error) { if (code(error) === 'EEXIST') throw taken; throw error; }
      await syncDirectory(internal);
      owned = await readOwner(path);
      if (owned.owner.version !== 2 || owned.owner.token !== token) throw taken;
    } finally {
      displaced = !await ownGate(gate, made);
      await rm(mine, { force: true });
      await removeOwnGate(gate, made);
      await syncDirectory(internal);
    }
  } catch (error) {
    await proof?.close();
    // A contender that lost a race meets files that are gone or taken, whichever call it was in.
    if (displaced && ['ENOENT', 'EEXIST', 'EINVAL', 'ENOTEMPTY'].includes(code(error) ?? '') && (error as NodeJS.ErrnoException).syscall) throw new Error(gateMessage);
    throw error;
  }
  await sweepAcquisitionLeftovers(internal, directoryIdentity).catch(() => {});
  // Only the writer may sweep: a crash between staging and rename leaves a `.imageflow-write-<uuid>.tmp`, and any live
  // save of this book would hold the lock. Exact names and regular files only; failures never block opening.
  try {
    for (const name of await readdir(location)) {
      if (!/^\.imageflow-write-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.tmp$/.test(name)) continue;
      const file = join(location, name);
      if ((await lstat(file)).isFile()) await unlink(file);
    }
  } catch { /* best effort */ }
  let released = false;
  const held: { folder: string; settled?: boolean; lost(): boolean } = { folder: location, lost: shared.lost };
  heldLocks.add(held);
  const matchesOwner = (current: Awaited<ReturnType<typeof readOwner>>) => current.owner.version === 2 && current.owner.token === token &&
    current.owner.endpoint === proof!.endpoint && current.info.ino === owned!.info.ino && current.info.dev === owned!.info.dev;
  const release = async () => {
    if (released) return;
    try {
      // A state folder replaced by a link is not ours to write through; this reports it instead.
      if (await directory(internal, dirname(internal), false) === internal) {
        const current = await readOwner(path).catch((error: unknown) => {
          if (code(error) !== 'ENOENT') throw error;
          return undefined;
        });
        if (current && matchesOwner(current)) {
          await unlink(path);
          await syncDirectory(internal);
        }
      }
    } catch (error) {
      if (code(error) !== 'ENOENT') {
        throw new Error('Book ownership was retired, but its writer record could not be checked or removed. Preserve the remaining lock evidence in ' + internal + ' before repairing this book.', { cause: error });
      }
    } finally {
      // Releasing this capability always retires its proof, even when disk metadata needs manual repair.
      released = true;
      heldLocks.delete(held);
      await proof!.close();
      // Last: until here this app was still at the book's state.
      await shared();
    }
  };
  // Again, now that this lock is there to see, for a native app from before the shared lock: it looks for this one after
  // taking its own, so of two opens at once at least one is refused.
  if (nativeBooks && await nativeAppHolds(nativeBooks, identity)) {
    await release();
    throw new Error(nativeMessage);
  }
  let current = location;
  return Object.assign(release, {
    // The lock is keyed by the book's identity, not its path, so a same-volume move leaves it where it is. Only confirm
    // that the new location is this same folder and that our lock record is still the one on disk.
    async tryRelocate(newFolder: string) {
      if (released) return false;
      try {
        const candidate = await realpath(newFolder);
        const candidateInfo = await stat(candidate, { bigint: true });
        if (String(candidateInfo.dev) !== directoryIdentity.device || String(candidateInfo.ino) !== directoryIdentity.inode) return false;
        if (await sourceBookKey(candidate) !== identity) return false;
        if (!matchesOwner(await readOwner(path))) return false;
        const previousExists = await lstat(current).catch((error: unknown) => {
          if (code(error) !== 'ENOENT') throw error;
          return undefined;
        });
        if (previousExists && await realpath(current) !== candidate) return false;
        if (released) return false;
        current = candidate;
        held.folder = candidate;
        return true;
      } catch {
        // An unrelated candidate is validated by its own writable-open attempt. Keep our current proof intact.
        return false;
      }
    },
  });
}
