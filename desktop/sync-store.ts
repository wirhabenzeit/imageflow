import { constants } from 'node:fs';
import { copyFile, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { createHash, randomUUID } from 'node:crypto';
import { dirname, join } from 'node:path';

/**
 * The object store a sync remote is built on (ADR 0012, section 2). `StoreRemote` (desktop/sync-remote.ts) implements
 * everything sync needs over these few operations, so a transport implements only this: a folder and memory here, an
 * S3-compatible bucket and ImageFlow Cloud later.
 *
 * Keys are `/`-separated paths (`requireStoreKey`); a prefix is the start of a key, as in S3, and not a folder. The
 * conformance suite (tests/sync-store-conformance.ts) is the contract in executable form: every store runs it.
 */
export type StoreSource = Uint8Array | { file: string };
export type StoreObject = { size: number; lastModified: Date };
/** `etag`, where the store has one, changes whenever the object under the key is replaced (S3's ETag). */
export type StoreEntry = StoreObject & { key: string; etag?: string };
export type TransferOptions = {
  /** Stops the transfer, also one that is running; it then rejects with the signal's reason and leaves nothing behind:
   * no object, no file, no temporary file. A transfer that had finished by then stays. */
  signal?: AbortSignal;
  /** Bytes transferred so far and, when known, the object's size. Called at least once, when the transfer is done. */
  onProgress?: (transferred: number, total?: number) => void;
};
export type PutOptions = TransferOptions & {
  /** The SHA-256 of the object (lower-case hex) when the caller knows it, so a store that sends or checks one need not
   * read the source twice. A store that checks it rejects a source with other bytes and stores nothing. */
  sha256?: string;
};

export interface SyncStore {
  /** Stores an object unless the key exists; never replaces one. `existed` says whether it was there already. */
  putIfAbsent(key: string, source: StoreSource, options?: PutOptions): Promise<{ existed: boolean }>;
  /**
   * Stores small objects in one request, all or none: `created` is false when one of the keys existed, and then none
   * was stored. Undefined when this store cannot store these together (another store, keys in different books, objects
   * too large): the caller stores them one by one. Only iCloud has it, where each write costs most of a second.
   */
  putAllIfAbsent?(entries: { key: string; bytes: Uint8Array }[], options?: TransferOptions): Promise<{ created: boolean } | undefined>;
  /** A whole object in memory, or undefined when the store does not have it. For small objects. */
  get(key: string, options?: TransferOptions): Promise<Uint8Array | undefined>;
  /** Writes an object to `file`, replacing it whole (never a partial file there); false when the store does not have it. */
  download(key: string, file: string, options?: TransferOptions): Promise<boolean>;
  /** An object's size and time of its last change, or undefined when the store does not have it. */
  head(key: string): Promise<StoreObject | undefined>;
  /** Every object whose key starts with `prefix`, sorted by key. */
  list(prefix: string): Promise<StoreEntry[]>;
  /**
   * The immediate child prefixes of `prefix` that hold an object, sorted: `listPrefixes('books/')` gives
   * `books/<bookId>/` for every book without listing its objects (S3's `Delimiter=/`).
   */
  listPrefixes(prefix: string): Promise<string[]>;
  /** Deletes objects. Keys the store does not have are ignored. */
  delete(keys: readonly string[]): Promise<void>;
  /**
   * Copies an object inside the store without transferring it, replacing `to`; false when `from` is not there.
   * Optional: a store without a server-side copy leaves it out, and a caller then uploads instead.
   */
  copy?(from: string, to: string): Promise<boolean>;
  /**
   * What changed under a book's prefix since `token`, from a change feed the store keeps (CloudKit's zone change
   * tokens), so a Mac need not list a book in full at every sync. Without a token, every object: a full listing.
   * Covers the book's objects except its tombstone (`deleted.json`), which a caller reads on its own.
   *
   * Optional: a store without a feed leaves it out, and callers list. Undefined when the store holds nothing for the
   * book. Rejects with `ChangeTokenExpiredError` when the token is no longer accepted; the caller then starts over
   * without one.
   */
  changes?(bookId: string, token?: string): Promise<StoreChanges | undefined>;
  /**
   * Asks the store to tell this Mac when anything changes (iCloud: a database subscription with silent pushes, #284).
   * Optional: a bucket has no push, and its books sync on open, focus and idle alone.
   */
  subscribe?(): Promise<void>;
}

/** Objects added or replaced (`changed`) and keys removed (`deleted`) since a token, and the token to ask with next. */
export type StoreChanges = { changed: StoreEntry[]; deleted: string[]; token: string };

/** A change token the store no longer accepts: the caller lists the book in full once, without one. */
export class ChangeTokenExpiredError extends Error {
  constructor(message = 'The sync store no longer accepts this change token.') { super(message); this.name = 'ChangeTokenExpiredError'; }
}

/**
 * A store that cannot be used now, as opposed to one that answered: offline or timed out (`unavailable`), one that
 * refuses this Mac's credentials (`sign-in`), one whose settings name no bucket there (`settings`: a missing bucket, a
 * wrong region or endpoint), or a Mac whose clock is too far off for signed requests (`clock`). Settings → Sync fixes
 * `sign-in` and `settings`. The message says so in words for the status bar, and never carries a credential.
 */
export type StoreAccessReason = 'unavailable' | 'sign-in' | 'settings' | 'clock';
export class StoreAccessError extends Error {
  constructor(readonly reason: StoreAccessReason, message: string, options?: ErrorOptions) {
    super(message, options);
    this.name = 'StoreAccessError';
  }
}

/**
 * The store has no room for what was put (iCloud storage full). An ordinary state, not a failure of the store: a push
 * leaves originals that do not fit for a later sync, and fails only when the book's own state does not fit.
 */
export class StoreFullError extends Error {
  constructor(message: string, options?: ErrorOptions) { super(message, options); this.name = 'StoreFullError'; }
}

/**
 * The name a store gives the clone of a file it uploads when it clones beside the file (the iCloud store, for an
 * original in photos/): one of its own, so acquiring the writer lock, which sweeps `.imageflow-write-*.tmp` in the book's
 * root, never removes the clone of an upload running in the background without the lock. Revision tracking ignores it
 * (`.tmp`), and the uploader sweeps what a crash left (`uploadOriginals`).
 */
export const uploadClonePrefix = '.imageflow-upload-';

const segmentOk = (part: string) => !!part && !part.startsWith('.') && !/[\\\0]/.test(part);
/** Whether a string is a store key: `/`-separated parts that are not empty, not hidden (`.`, `..`, `.name`), without `\`. */
export const isStoreKey = (key: string) => typeof key === 'string' && key.length <= 1024 && key.split('/').every(segmentOk);
export function requireStoreKey(key: string) {
  if (!isStoreKey(key)) throw new Error('Not a sync store key: ' + key);
  return key;
}
/** A prefix is the start of a key: empty, or a key that may end in `/`. */
export function requireStorePrefix(prefix: string) {
  if (prefix !== '' && !isStoreKey(prefix.endsWith('/') ? prefix.slice(0, -1) : prefix)) throw new Error('Not a sync store prefix: ' + prefix);
  return prefix;
}
/** The child prefix of `prefix` that `key` lies under, or undefined when it is an object directly at `prefix`. */
export function childPrefix(prefix: string, key: string) {
  const end = key.indexOf('/', prefix.length);
  return end < 0 ? undefined : key.slice(0, end + 1);
}

const sha = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex');

/** A store held in memory: tests, and the reference for what a store has to do. */
export class MemoryStore implements SyncStore {
  readonly objects = new Map<string, { bytes: Uint8Array; lastModified: Date }>();

  async putIfAbsent(key: string, source: StoreSource, { sha256, signal, onProgress }: PutOptions = {}) {
    requireStoreKey(key);
    signal?.throwIfAborted();
    if (this.objects.has(key)) return { existed: true };
    const bytes = source instanceof Uint8Array ? new Uint8Array(source)
      : new Uint8Array(await readFile(source.file, { signal }).catch((error) => { signal?.throwIfAborted(); throw error; }));
    // Aborted while the file was read: nothing is stored.
    signal?.throwIfAborted();
    if (sha256 !== undefined && sha(bytes) !== sha256) throw new Error('An object does not have the SHA-256 it was stored with: ' + key);
    // Another put may have finished while the file was read.
    if (this.objects.has(key)) return { existed: true };
    this.objects.set(key, { bytes, lastModified: new Date() });
    onProgress?.(bytes.length, bytes.length);
    return { existed: false };
  }
  async get(key: string, { signal, onProgress }: TransferOptions = {}) {
    requireStoreKey(key);
    signal?.throwIfAborted();
    const bytes = this.objects.get(key)?.bytes;
    if (bytes) onProgress?.(bytes.length, bytes.length);
    return bytes && new Uint8Array(bytes);
  }
  async download(key: string, file: string, options: TransferOptions = {}) {
    const bytes = await this.get(key, options);
    if (!bytes) return false;
    options.signal?.throwIfAborted();
    await writeAtomically(file, bytes);
    return true;
  }
  async head(key: string) {
    const object = this.objects.get(requireStoreKey(key));
    return object && { size: object.bytes.length, lastModified: new Date(object.lastModified) };
  }
  async list(prefix: string) {
    requireStorePrefix(prefix);
    return [...this.objects].filter(([key]) => key.startsWith(prefix)).sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
      .map(([key, { bytes, lastModified }]) => ({ key, size: bytes.length, lastModified: new Date(lastModified) }));
  }
  async listPrefixes(prefix: string) {
    requireStorePrefix(prefix);
    const children = [...this.objects.keys()].filter((key) => key.startsWith(prefix)).map((key) => childPrefix(prefix, key));
    return [...new Set(children.filter((child) => child !== undefined))].sort();
  }
  async copy(from: string, to: string) {
    requireStoreKey(to);
    const object = this.objects.get(requireStoreKey(from));
    if (!object) return false;
    this.objects.set(to, { bytes: new Uint8Array(object.bytes), lastModified: new Date() });
    return true;
  }
  async delete(keys: readonly string[]) {
    for (const key of keys) this.objects.delete(requireStoreKey(key));
  }
}

/** Writes a file whole, replacing one that is there, by a rename from a staging file beside it. */
export async function writeAtomically(destination: string, source: StoreSource) {
  const staging = join(dirname(destination), '.sync-' + randomUUID() + '.tmp');
  try {
    if (source instanceof Uint8Array) await writeFile(staging, source, { flag: 'wx', mode: 0o644 });
    else await copyFile(source.file, staging, constants.COPYFILE_FICLONE | constants.COPYFILE_EXCL);
    await rename(staging, destination);
  } finally { await rm(staging, { force: true }); }
}
