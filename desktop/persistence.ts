import { constants } from 'node:fs';
import { createHash, randomUUID } from 'node:crypto';
import fs, { link, lstat, mkdir, mkdtemp, open, readdir, realpath, rm, stat, unlink, writeFile } from 'node:fs/promises';
import type { PullChanges } from '../src/pull-summary';
import type { FileHandle } from 'node:fs/promises';
import { dirname, isAbsolute, join, relative, sep } from 'node:path';
import { z } from 'zod';
import { bookFormatOf, photoIndexSchema, projectSchema } from '../src/project';
import { ownBookFolders } from './book-folders';
import { createLockOwner, isLockOwnerAlive } from './lock-owner';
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
// A file an import copied into the book, by its staging path and the name it gets once the save that refers to it
// commits. Both are relative to the book; the checks keep a damaged journal from moving anything else.
const stagingPattern = /^\.imageflow-write-import-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.tmp$/;
const plainName = (name: string) => !!name && name !== '.' && name !== '..' && !/[\\\0]/.test(name);
const stagedMoveSchema = z.object({ from: z.string(), to: z.string() }).strict().refine(({ from, to }) => {
  const [staging, file, ...extra] = from.split('/');
  const [folder, name, ...more] = to.split('/');
  return !extra.length && !more.length && stagingPattern.test(staging) && plainName(file) && ['photos', 'texts', 'files'].includes(folder) && plainName(name);
}, 'A staged import file must move from its staging folder to photos/, texts/ or files/.');
export type StagedMove = { from: string; to: string };
/** The name of a new staging folder for an import's copies, in the book root. Revision tracking ignores it, as it does
 * `.imageflow-write-*`; the writer sweeps it on open unless a pending save journal refers to it. */
export const importStagingName = () => '.imageflow-write-import-' + randomUUID() + '.tmp';
const journalSchema = z.discriminatedUnion('version', [
  z.object({ version: z.literal(1), transaction: z.string().uuid(),
    manifests: z.object({ 'project.json': entrySchema, 'photos.json': entrySchema }).strict() }).strict(),
  z.object({ version: z.literal(2), transaction: z.string().uuid(),
    manifests: z.object({ 'project.json': guardedEntrySchema, 'photos.json': guardedEntrySchema }).strict() }).strict(),
  // Version 3 also carries the ledger line this save appends, serialized once so recovery appends the same bytes.
  z.object({ version: z.literal(3), transaction: z.string().uuid(),
    manifests: z.object({ 'project.json': guardedEntrySchema, 'photos.json': guardedEntrySchema }).strict(),
    checkpoint: z.string().max(maximumCheckpointBytes) }).strict(),
  // Version 4 also names the files an import staged in the book: recovery moves them to their final names. Only a save
  // that has such files is written as version 4, so an ordinary interrupted save stays readable by a 1.0 build.
  z.object({ version: z.literal(4), transaction: z.string().uuid(),
    manifests: z.object({ 'project.json': guardedEntrySchema, 'photos.json': guardedEntrySchema }).strict(),
    checkpoint: z.string().max(maximumCheckpointBytes), moves: z.array(stagedMoveSchema).min(1).max(100000) }).strict(),
]);
const ownerFields = { pid: z.number().int().positive().max(2147483647), token: z.string().uuid() };
const ownerSchema = z.discriminatedUnion('version', [
  z.object({ version: z.literal(1), ...ownerFields }).strict(),
  z.object({ version: z.literal(2), ...ownerFields, endpoint: z.string().min(1).max(256),
    directory: z.object({ device: z.string(), inode: z.string() }).strict().optional() }).strict(),
]);
type ManifestEdit = { before: Buffer; after: Buffer } | { sha256: string };
type Journal = { transaction: string; manifests: Record<ManifestName, ManifestEdit>; checkpoint?: string; moves?: StagedMove[] };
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
export function configurePersistence(directory: string) { stateRoot = directory; }

async function stateFolder(folder: string, create: boolean) {
  const root = (await ownBookFolders(folder))?.persistence ?? stateRoot;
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
  const checkpoint = parsed.data.version === 3 || parsed.data.version === 4 ? parsed.data.checkpoint : undefined;
  const moves = parsed.data.version === 4 ? parsed.data.moves : undefined;
  if (checkpoint !== undefined && parseCheckpoint(checkpoint)?.checkpoint !== transaction) {
    throw new Error('The pending save journal has an invalid history record. Preserve it before repairing this book.');
  }
  return {
    transaction, checkpoint, ...(moves ? { moves } : {}),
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

// Moves what an import staged to its final names. It only ever renames a staged regular file to a name that is free, so
// running it again after a kill is harmless: a file already moved is skipped, and one that is gone from both places is
// left to the book's own report of a missing source. The staging folders go once their files have.
async function completeMoves(folder: string, moves: readonly StagedMove[]) {
  const absent = (error: unknown) => { if (code(error) !== 'ENOENT') throw error; return undefined; };
  const touched = new Set<string>();
  for (const { from, to } of moves) {
    const source = join(folder, from);
    const target = join(folder, to);
    if (await lstat(target).catch(absent)) continue;
    const info = await lstat(source).catch(absent);
    if (!info?.isFile()) continue;
    const parent = dirname(target);
    await mkdir(parent).catch((error: unknown) => { if (code(error) !== 'EEXIST') throw error; });
    if (await realpath(parent) !== parent) throw new Error(dirname(to) + '/ must be a folder inside the book.');
    await fs.rename(source, target);
    touched.add(parent);
  }
  for (const parent of touched) await syncDirectory(parent);
  const staging = new Set(moves.map(({ from }) => dirname(from)));
  await Promise.all([...staging].map((name) => rm(join(folder, name), { recursive: true, force: true })));
  if (staging.size) await syncDirectory(folder);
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
    // Before the manifests that refer to them are published, so no manifest anyone can read names a file that is not there.
    if (journal.moves) await completeMoves(folder, journal.moves);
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
}

/**
 * Saves the manifests. `moves` are files an import staged in the book (see `importStagingName`): they go to their
 * final names as part of this save, and a kill at any point leaves the save to be finished or not begun by the next
 * writable open. Before the journal is published nothing refers to them, and the writer's sweep removes them.
 */
export async function persistProjectManifests(folder: string, before: ProjectManifests, after: ProjectManifests,
  checkpoint: SaveCheckpoint = { origin: 'app', label: 'Book edit' }, moves: readonly StagedMove[] = []) {
  for (const move of moves) stagedMoveSchema.parse(move);
  const root = await realpath(folder);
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
  const bytes = Buffer.from(JSON.stringify({ version: moves.length ? 4 : 3, transaction, manifests: Object.fromEntries(names.map((name) => {
    const entry = edits[name];
    return [name, 'sha256' in entry ? entry : { before: entry.before.toString('base64'), after: entry.after.toString('base64') }];
  })), checkpoint: line, ...(moves.length ? { moves } : {}) }) + '\n');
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
    await finishSave(root, pending, { transaction, manifests: edits, checkpoint: line, ...(moves.length ? { moves: [...moves] } : {}) });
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
const heldLocks = new Set<{ folder: string }>();
export async function holdsProjectLock(folder: string) {
  const location = await realpath(folder).catch(() => undefined);
  return !!location && [...heldLocks].some((held) => held.folder === location);
}

// A live acquirer records itself in the gate within moments of making it, so a gate that has none (or only part of one,
// cut short by a kill) and has not been touched for this long was abandoned. A gate that does hold a record is judged by
// its owner alone, as `writer.lock` is, however old it is.
const gateGraceMs = 30_000;

/**
 * Makes way for a new acquirer when the `writer-lock-acquire` gate was left by an owner that is gone: one whose recorded
 * endpoint no longer answers for its token (`ownerLive`, the test `writer.lock` recovery uses), or one that never
 * finished recording itself and is older than `gateGraceMs`. A live owner's gate is never touched. Returns whether to
 * try the gate again; false means it belongs to someone who may still be using it.
 *
 * The takers race, so the gate is not deleted: it is renamed to a name made from its own identity, which only one of
 * them can ever do. A taker that read the same dead gate and acts late finds that name taken (a folder with the marker
 * in it) and loses, and it cannot move a newer gate away by mistake. The renamed folder stays as the record that this
 * gate was taken over, as `writer-stale-*.json` does for a lock.
 */
async function takeOverDeadGate(internal: string, gate: string, directoryIdentity: { device: string; inode: string }) {
  const missing = (error: unknown) => { if (code(error) !== 'ENOENT') throw error; return undefined; };
  const first = await lstat(gate, { bigint: true }).catch(missing);
  if (!first) return true;
  if (!first.isDirectory()) return false;
  const recordPath = join(gate, 'owner.json');
  const record = await readOwner(recordPath).then((value) => value.owner, () => undefined);
  let dead: boolean;
  if (record) dead = !await ownerLive(record, directoryIdentity);
  else {
    const written = await lstat(recordPath).catch(missing);
    dead = Date.now() - Math.max(Number(first.mtimeMs), written ? written.mtimeMs : 0) > gateGraceMs;
  }
  if (!dead) return false;
  const again = await lstat(gate, { bigint: true }).catch(missing);
  if (!again) return true;
  // Another taker has been and gone, and a new gate stands: judge that one afresh.
  if (again.ino !== first.ino || again.dev !== first.dev) return true;
  // A gate with nothing in it could be replaced by the rename, so it gets something to be refused by.
  try { await writeFile(join(gate, 'taken-over'), String(process.pid)); }
  catch (error) { if (code(error) === 'ENOENT') return true; throw error; }
  try { await fs.rename(gate, join(internal, 'writer-lock-acquire-dead-' + first.dev + '-' + first.ino + '-' + first.birthtimeNs)); }
  catch (error) { if (!['ENOENT', 'ENOTEMPTY', 'EEXIST'].includes(code(error) ?? '')) throw error; return true; }
  await syncDirectory(internal);
  return true;
}

export async function acquireProjectLock(folder: string): Promise<ProjectLock> {
  const location = await realpath(folder);
  const rootInfo = await stat(location, { bigint: true });
  const directoryIdentity = { device: String(rootInfo.dev), inode: String(rootInfo.ino) };
  const identity = await sourceBookKey(location);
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
  for (let attempt = 0; ; attempt++) {
    try { await mkdir(gate, { mode: 0o700 }); break; }
    catch (error) {
      if (code(error) !== 'EEXIST') throw error;
      if (attempt < 3 && await takeOverDeadGate(internal, gate, directoryIdentity)) continue;
      throw new Error('Book lock acquisition is in progress or was interrupted. Close other ImageFlow instances and inspect ' + gate + ' before retrying.');
    }
  }
  const token = randomUUID();
  const path = join(internal, 'writer.lock');
  let owned: Awaited<ReturnType<typeof readOwner>> | undefined;
  let proof: Awaited<ReturnType<typeof createLockOwner>> | undefined;
  try {
    try {
      const previous = await readOwner(path).catch((error: unknown) => {
        if (code(error) !== 'ENOENT') throw error;
        return undefined;
      });
      if (previous && await ownerLive(previous.owner, directoryIdentity)) throw new Error(liveMessage(previous.owner));
      proof = await createLockOwner(token);
      const owner = { version: 2 as const, pid: process.pid, token, endpoint: proof.endpoint, directory: directoryIdentity };
      await writeDurably(join(gate, 'owner.json'), JSON.stringify(owner));
      await syncDirectory(gate);
      await syncDirectory(internal);
      if (previous) {
        // Preserve a proven retired owner's record. The acquisition gate serializes competing stale-lock claims.
        await link(path, join(internal, 'writer-stale-' + previous.owner.token + '.json'));
        await unlink(path);
        await syncDirectory(internal);
      }
      await link(join(gate, 'owner.json'), path);
      await syncDirectory(internal);
      owned = await readOwner(path);
    } finally {
      await rm(gate, { recursive: true });
      await syncDirectory(internal);
    }
  } catch (error) {
    await proof?.close();
    throw error;
  }
  // Only the writer may sweep: a crash between staging and rename leaves a `.imageflow-write-<uuid>.tmp`, and any live
  // save of this book would hold the lock. Exact names and regular files only; failures never block opening.
  try {
    for (const name of await readdir(location)) {
      if (!/^\.imageflow-write-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.tmp$/.test(name)) continue;
      const file = join(location, name);
      if ((await lstat(file)).isFile()) await unlink(file);
    }
  } catch { /* best effort */ }
  // An import killed before its save was committed leaves its copies in a staging folder that nothing refers to. One a
  // pending save journal names is finished by the recovery that follows, so it is left alone while there is a journal.
  try {
    if (!await pendingJournal(location)) {
      for (const name of await readdir(location)) {
        if (!stagingPattern.test(name) || !(await lstat(join(location, name))).isDirectory()) continue;
        await rm(join(location, name), { recursive: true, force: true });
      }
    }
  } catch { /* best effort */ }
  let released = false;
  const held = { folder: location };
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
    }
  };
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
