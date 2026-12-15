import { createHash, randomUUID } from 'node:crypto';
import { constants } from 'node:fs';
import { copyFile, lstat, mkdir, open, readdir, readFile, realpath, rename, rm, rmdir, stat, unlink, writeFile } from 'node:fs/promises';
import { basename, dirname, extname, join } from 'node:path';
import sharp from './sharp-runtime';
import type { AssetFact } from '../src/asset-facts';
import { mirrorAhead, mirrorWinner, snapshotMirror } from '../src/mirror';
import type { MirrorEntry } from '../src/mirror';
import { adoptMirror, localMirror, mirrorKeys, uploadMirror } from './sync-mirror';
import { mirrored, readMirror } from './mirror';
import { parseDocument, photoIndexSchema, projectSchema, unsupportedBookMessage, withBookFormat } from '../src/project';
import type { PhotoIndex, Project } from '../src/project';
import { sourceEntries, sourceProvider } from '../src/source-locations';
import { declaredExtra, declaredProperties, withDeclaredExtra } from '../src/source-properties';
import { entryReach, isFileLocator, packagePath } from '../src/source-locator';
import type { LocatorFields } from '../src/source-locator';
import { computeBookStateRevision } from '../src/book-revision';
import { mergeLabel } from '../src/pull-summary';
import type { PullChanges } from '../src/pull-summary';
import { conflictingTextPaths, findCommonAncestor, isAncestor, isFileConflict, mergeBookStates } from '../src/sync-merge';
import type { MergeConflict, MergeManifestInput } from '../src/sync-merge';
import { capturedAhead, changedOriginals, changedProperties, commitHeaderSchema, commitHeaderVersion, contentBlobKey, coverBlobKey, decideSync, deriveTips, encodeStateBlob, factsAhead, newerStateBlob, NewerSyncFormatError, originalBlobKey, portableManifests, withCaptureOf,
  missingOwnedContent, projectManifests, proxyBlobKey, stateBlobSchema, verifiedStateRevision } from '../src/sync-snapshot';
import type { CommitHeader, StateBlob, SyncDecision, SyncedCommit } from '../src/sync-snapshot';
import type { SyncConflictPrompt, SyncConflictResolution, SyncStatus } from '../src/desktop';
import { AssetFacts, readAssetFacts } from './asset-facts';
import { documentPath } from './documents';
import { holdsProjectLock, persistProjectManifests } from './persistence';
import { trustBook } from './source-access';
import { photoDetails, photoFile } from './photos';
import { loadProject, observePhotos } from './project';
import type { OpenProject } from './project';
import { contentKey } from './provided-photos';
import { proxyStore } from './proxy-store';
import { captureBookState, captureBookStateRevision, ownedFileLimits } from './revisions';
import { saveDocumentCopy } from './source-actions';
import { SourceStore } from './source-store';
import { bookPath, copySource, finishPull, forgetOfferedCover, keptOriginals, offeredCover, preflightPull, readSyncState, recordOfferedCover, stagingFolder, SyncHalfPulledError, updateSyncState } from './sync-pull';
import type { PullMarker, SyncState } from './sync-pull';
import { abortableRemote, BookDeletedError, remoteCommits } from './sync-remote';
import type { SyncRemote } from './sync-remote';
import { StoreAccessError, StoreFullError, uploadClonePrefix } from './sync-store';
import type { StoreAccessReason } from './sync-store';
import { describeFailure, syncLogBook, syncPhase, traced } from './sync-log';

/**
 * The Milestone 1 sync engine (ADR 0010): fast-forward or keep both, over any `SyncRemote`.
 *
 * `syncBook` runs with the book's writer lock held and nothing else editing it (DocumentSession.sync runs it inside
 * `run`, with the folder watcher paused). It brings this Mac's derived facts up to date, decides from the derived
 * tips and this Mac's sync record what to do, and pushes, pulls, or keeps both versions. A pull downloads and verifies
 * every blob before it touches the book (`RemoteSyncingError` otherwise) and is finished at the next open if it is
 * interrupted (desktop/sync-pull.ts). Facts in assets-meta.json resolve per asset and never make a book diverge.
 *
 * Owned originals are not part of a sync (ADR 0012, section 2): a push sends the state blob, the previews and the
 * commit, which names every owned original here, and the originals follow in the background (`uploadOriginals`, run by
 * the app's sync service). What is still to upload is derived from the last synced snapshot and the remote's listing,
 * never recorded, so it survives a restart and a pull or push in between, and repairs an original the remote lost.
 */
export class RemoteSyncingError extends Error {
  readonly code = 'REMOTE_SYNCING';
  constructor(detail: string) {
    super('Remote still syncing: ' + detail + ' The book was not changed. Sync again once the remote has caught up.');
    this.name = 'RemoteSyncingError';
  }
}

/** A file in the book changed on disk while sync was preparing or waiting for input, so sync stopped before overwriting it. */
export class BookChangedDuringSyncError extends Error {
  readonly code = 'BOOK_CHANGED_DURING_SYNC';
  constructor(message = 'The book changed during sync. Sync again.') {
    super(message);
    this.name = 'BookChangedDuringSyncError';
  }
}

async function checkBookUnchanged(root: string, expectedRevision: string, conflictCopy?: string) {
  if (await captureBookStateRevision(root) === expectedRevision) return;
  if (conflictCopy) await rm(conflictCopy, { recursive: true, force: true }).catch(() => {});
  throw new BookChangedDuringSyncError();
}

export type SyncOptions = {
  remote: SyncRemote;
  /** The open, writable book. */
  book: OpenProject;
  /**
   * The per-Mac "keep originals" preference: after a successful sync, owned originals this Mac lacks are downloaded
   * (`downloadOriginals`), beside their targets and outside the pull. Otherwise only on demand.
   */
  fetchOriginals?: boolean;
  /** Asks which tip to continue from when the remote holds several; undefined leaves the book as it is. */
  chooseTip?: (tips: CommitHeader[]) => Promise<string | undefined>;
  /**
   * Asks the user how to resolve real field/file collisions during a manual 3-way merge; undefined cancels without
   * touching the book. When omitted (non-interactive callers), collisions take remote provisionally with a backup copy.
   */
  resolveConflicts?: (prompt: SyncConflictPrompt) => Promise<SyncConflictResolution | undefined>;
  /**
   * The book's cached 320 px JPEG cover (the app keeps it with the recent books, made in the background), for the
   * library on other Macs. It may be missing or older than the book (`CoverImage`); a push then carries its parent's
   * cover forward, and a current one that is new here is pushed even without an edit (`coverAhead`).
   */
  cover?: () => Promise<CoverImage | undefined>;
  /** The name of this Mac, recorded with the originals a push names first, for "never uploaded from …". */
  device?: string;
  now?: () => Date;
  /**
   * An automatic sync (#284): it applies fast-forwards, clean 3-way merges (zero real conflicts), and pushes. A
   * divergence with real conflicts, no common ancestor, or multiple remote tips is left as it is (`diverged` without
   * `pulled`): no conflict copy, no overwrite of the book and no commit that closes a fork. The user resolves it with
   * Sync Now.
   */
  fastForwardOnly?: boolean;
  /**
   * Never changes the book (an automatic push while an editor is open, the push when a book closes): a sync that would
   * pull, or finish an interrupted pull, or give the book its lineage ID, changes nothing (`deferred`), and no original
   * is downloaded or replaced. Implies `fastForwardOnly`.
   */
  pushOnly?: boolean;
  /**
   * Stops the sync (the bounded push when a book closes, an edit during an automatic sync): every request to the remote
   * that runs or would start rejects with the signal's reason at once, and the sync rejects at its next request or
   * local step. What a stopped push stored is harmless: blobs are content-addressed. A commit request that was sent is
   * the exception: it is waited for and recorded (`abortableRemote`), so a stopped push never leaves a commit of this
   * Mac that it does not know, which an edit after it would fork from.
   */
  signal?: AbortSignal;
  /**
   * Asked immediately before an automatic sync changes the book (#284): before a staged fast-forward is applied, before
   * an interrupted pull is finished, and before older originals a pull kept are replaced. False leaves the book as it
   * is (`deferred`): an editor opened while the sync read the remote. Everything is staged by then; nothing is lost.
   */
  beforeApply?: () => boolean | Promise<boolean>;
  /** The previews `uploadAhead` stored or checked for this remote; a push neither sends nor reads them again. */
  ahead?: UploadedPreviews;
};
/**
 * Previews known to be whole on a remote, as a snapshot records them, by book and digest of their original (`aheadKey`):
 * a book given a new lineage (Sync Again) stores them anew.
 */
export type UploadedPreviews = Map<string, { sha256: string; ext: '.jpg' | '.png' }>;
export const aheadKey = (bookId: string, digest: string) => bookId + '/' + digest;

/**
 * How many blobs go up or come down at once. Each iCloud request has over a second of fixed cost, so one at a time the
 * previews of a book of 1200 photos took more than half an hour to upload, hardly any of it spent sending (#304).
 */
const transfersAtOnce = 6;
/**
 * Runs `task` for every item, a few at once. After a failure, or a task that answers 'stop', no further one starts; it
 * ends (rejects, after a failure) once those running ended.
 */
async function eachAtOnce<T>(items: readonly T[], task: (item: T) => Promise<void | 'stop'>) {
  let next = 0;
  let failure: { error: unknown } | undefined;
  let stopped = false;
  await Promise.all(Array.from({ length: Math.min(transfersAtOnce, items.length) }, async () => {
    while (!failure && !stopped && next < items.length) {
      const item = items[next++];
      try { if (await task(item) === 'stop') stopped = true; } catch (error) { failure ??= { error }; }
    }
  }));
  if (failure) throw failure.error;
}
export type SyncOutcome = {
  /** `deferred`: with `pushOnly`, the sync needed to change the book and did nothing. */
  action: 'initial-push' | 'push' | 'in-sync' | 'adopt' | 'fast-forward' | 'merged' | 'diverged' | 'deferred';
  /** Commits written to the remote, oldest first: pushes, merge commits, and the commit that closed a fork. */
  pushed: string[];
  /** The commit pulled or merged into the book, if any. */
  pulled?: string;
  /** The sibling package holding this Mac's version when a conflict copy was saved. */
  conflictCopy?: string;
  /** Real field/file collisions found during a 3-way merge (resolved in the dialog, provisionally, or blocking auto-sync). */
  conflicts?: MergeConflict[];
  /** True when the user explicitly resolved conflicts through the resolution UI. */
  resolvedByUser?: true;
  /** True when the user cancelled the conflict resolution UI without changing the book. */
  cancelled?: true;
  /** The tips when the remote has several and none was chosen, or when auto-sync paused on conflicts. */
  tips?: CommitHeader[];
  /** Whether the book's files changed, so the host reloads it. */
  changed: boolean;
  /**
   * With `fetchOriginals`: the originals downloaded after the sync, how many the snapshot names that another Mac has
   * not uploaded yet (`notUploaded`), and why the rest are still pending. A failed download never fails the sync, which
   * had succeeded by then; the next sync or an explicit download retries.
   */
  originals?: { downloaded: string[]; notUploaded?: number; pending?: string };
};

const sha = (bytes: Uint8Array) => createHash('sha256').update(bytes).digest('hex');
async function fileDigest(path: string) {
  const hash = createHash('sha256');
  const handle = await open(path, constants.O_RDONLY | constants.O_NOFOLLOW | constants.O_NONBLOCK);
  try { for await (const chunk of handle.createReadStream()) hash.update(chunk); }
  finally { await handle.close(); }
  return hash.digest('hex');
}
const schemas = { project: projectSchema, photos: photoIndexSchema };

type Context = { root: string; remote: SyncRemote; book: OpenProject; stale: boolean; options: SyncOptions;
  /** When the sync started (`performance.now()`): a snapshot read since then is not read again (`fetchStateBytes`). */
  started?: number;
  /**
   * Photos this Mac can read now, with the verified digest of what it read: an original's file (`path`) and its
   * digest, or, for a photo without a file (ADR 0011), the digest of the preview stored for the fact its provider
   * reported and `key`, a key of the content the provider shows now. A photo has one of `path` and `key`.
   */
  here: Record<string, { path?: string; key?: string; digest: string }>;
  /**
   * The marks (ADR 0014) of every photo without a file that has a fact here and whose provider reported it available
   * with facts in this sync run, as the provider showed them then: its `provider`, the declared keys of its `extra` and the digest of its declared
   * properties (`SyncedCommit.localProps`). Kept apart from `here`, whatever preview is stored: a mark moves no content.
   */
  props: Record<string, { provider: string; declared: Record<string, unknown>; digest: string }>;
  /** This Mac's mirror of the book's linked texts and files, brought up to date in this sync run (`localMirror`, ADR 0015). */
  mirror: Record<string, MirrorEntry>;
  /** Ends what `SyncRemote.prepareSync` started for this sync. */
  endSync?: () => void;
  /** The book this one is a copy of, while it syncs with the same remote (`copySource`): its first push names its originals. */
  copiedFrom?: NonNullable<SyncState['copiedFrom']> };

/**
 * The path in the book of a photo whose original syncs (reach `book`, ADR 0012); undefined for any other photo, whose
 * original stays on its Mac or at its origin.
 */
const syncedOriginalPath = (photo: LocatorFields) => entryReach(photo) === 'book' ? packagePath(photo) : undefined;

/**
 * Brings assets-meta.json up to date with every original readable here, waiting for digests not yet known, and writes
 * it: a push right after an import then carries the new photo's facts and proxy.
 */
async function refreshFacts(context: Context) {
  const { root, book } = context;
  const facts = await AssetFacts.forBook(root);
  const store = await SourceStore.forBook(root, book.cache);
  const index = JSON.parse(await readFile(join(root, 'photos.json'), 'utf8')) as unknown;
  const photos = photoIndexSchema.parse(index);
  const proxies = await proxyStore();
  // An older original a pull kept is not this Mac's version of the photo: the fact stays the snapshot's, so the book
  // lays the photo out at the new version's size and draws it from its preview (`keptOriginals`, desktop/project.ts).
  const kept = await keptOriginals(root);
  context.here = {};
  context.props = {};
  const sources = sourceEntries({ project: book.project, photoIndex: photos }).filter((entry) => entry.kind === 'photo');
  // Photos that are not files are asked about once per provider, all at once (ADR 0011): a sync holds the book, and a
  // provider such as Lightroom Classic answers over a bridge.
  const provided = await observePhotos(root, sources.filter((source) => !isFileLocator(source.locator)), store, facts);
  for (const source of sources) {
    context.options.signal?.throwIfAborted();
    const reported = provided.get(source.id)?.observed;
    // A file its provider reports where it reported none before is read like any file, below.
    if (reported && !(reported.state === 'available' && reported.file !== undefined)) {
      // Its marks are what the provider shows now, read from this observation, not from the fact: the fact may be from
      // the book's last load or from another Mac's push, and a mark set right before this sync must go up with it. Nothing
      // is recorded in the fact; the session does that with its next look. A photo without a fact (its preview is still
      // to come) has nothing a push could carry its marks in: they are left out until it has one, or every sync would
      // push a commit that changes nothing.
      if (reported.state === 'available' && reported.facts && facts.get(source.id)) {
        const provider = sourceProvider(source);
        context.props[source.id] = { provider, declared: declaredExtra(provider, reported.facts.extra), digest: sha(Buffer.from(declaredProperties(provider, reported.facts.extra))) };
      }
      // A photo without a file, which its provider answers for now. What the provider reported was recorded with its
      // revisions and the digest of its preview when the book loaded or the provider reported a change
      // (desktop/provided-photos.ts). The fact is this Mac's observation of the photo only while it is of the content
      // the provider shows now (a pull may have put another Mac's fact in its place) and its preview is here. Whether
      // the photo changed here is then told by that content, not by the fact (`SyncedCommit.localKeys`).
      const fact = facts.get(source.id);
      if (reported.state !== 'available' || !fact?.revisions || contentKey(reported.revisions) !== contentKey(fact.revisions)) continue;
      if (await proxies?.path(fact.digest)) context.here[source.id] = { digest: fact.digest, key: sha(Buffer.from(contentKey(reported.revisions))) };
      continue;
    }
    let resolved = await store.resolve(root, source, reported ? { observed: reported } : {});
    if (resolved.status.state !== 'available' || !resolved.stored) continue;
    if (!resolved.status.digest) { await store.digested(); resolved = await store.resolve(root, source); }
    const digest = resolved.status.digest;
    if (resolved.status.state !== 'available' || !resolved.stored || !digest) continue;
    if (kept.get(source.id)?.kept !== digest) facts.note(source.id, resolved.stored.observation, await photoDetails(resolved.stored.snapshot, null), digest);
    context.here[source.id] = { path: resolved.stored.snapshot, digest };
  }
  await store.settled();
  await facts.flush();
  return { ...facts.all() };
}

/** Whether a fact here knows the time zone of a capture better than the snapshot `blob` has it (`capturedAhead`). */
const capturesAhead = (facts: Record<string, AssetFact>, blob: StateBlob | undefined) =>
  !!blob && Object.entries(facts).some(([id, fact]) => capturedAhead(fact, blob.assetsMeta.assets[id]));

const hereDigests = (context: Context) => Object.fromEntries(Object.entries(context.here).map(([id, { digest }]) => [id, digest]));
const hereKeys = (context: Context) => Object.fromEntries(Object.entries(context.here).flatMap(([id, { key }]) => key === undefined ? [] : [[id, key]]));
/**
 * What this Mac's providers show of the photos without a file, for the sync record: as now for those it can read, and
 * as at the sync before for the others, so a photo that cannot be read for a while is still compared with what it was.
 */
const syncedKeys = (context: Context, synced: SyncedCommit | undefined, photos: Record<string, unknown>, except: ReadonlySet<string> = new Set()) =>
  Object.fromEntries(Object.entries({ ...synced?.localKeys, ...Object.fromEntries(Object.entries(hereKeys(context)).filter(([id]) => !except.has(id))) }).filter(([id]) => photos[id]));
const hereProps = (context: Context) => Object.fromEntries(Object.entries(context.props).map(([id, { digest }]) => [id, digest]));
/** The same for the marks of the photos without a file (`SyncedCommit.localProps`). */
const syncedProps = (context: Context, synced: SyncedCommit | undefined, photos: Record<string, unknown>, except: ReadonlySet<string> = new Set()) =>
  Object.fromEntries(Object.entries({ ...synced?.localProps, ...Object.fromEntries(Object.entries(hereProps(context)).filter(([id]) => !except.has(id))) }).filter(([id]) => photos[id]));
/**
 * A fact with the marks this Mac's provider shows for its photo in place of its own (ADR 0014), and nothing else
 * changed: neither digest, size and revisions, which say which version of the photo it is, nor `verified`. Unchanged
 * for a photo whose provider did not answer.
 */
const withObservedMarks = (context: Context, id: string, fact: AssetFact): AssetFact => {
  const observed = context.props[id];
  if (!observed) return fact;
  const { extra: _, ...rest } = fact;
  const extra = withDeclaredExtra(fact.extra, observed.declared);
  return extra ? { ...rest, extra } : rest;
};
const photoFacts = (facts: Record<string, AssetFact>, photos: PhotoIndex) => Object.fromEntries(Object.entries(facts).filter(([id]) => photos[id]));
const digestsOf = (facts: Record<string, AssetFact>) => Object.fromEntries(Object.entries(facts).map(([id, fact]) => [id, fact.digest]));

/** A state blob from the remote, checked against its digest, its schema and, with a header, its revision. */
async function fetchState(remote: SyncRemote, bookId: string, stateDigest: string, header?: CommitHeader, options?: { cached?: boolean; since?: number }): Promise<StateBlob> {
  return (await fetchStateBytes(remote, bookId, stateDigest, header, options)).blob;
}
/**
 * State blobs read lately, by digest: they are immutable and checked against their digest, so a status read (every
 * automatic look, #284) does not download the snapshot it read the time before (`cached`). A few, by last use. A sync
 * always reads the remote, so one that lacks a snapshot is still found out, but only once (`since`: read in this sync).
 * A snapshot this Mac just pushed is kept too (`keepState`), so the status read after the push does not download it.
 */
const statesRead = new Map<string, { bytes: Uint8Array; at: number }>();
const statesKept = 8;
function keepState(key: string, bytes: Uint8Array) {
  statesRead.delete(key);
  statesRead.set(key, { bytes, at: performance.now() });
  for (const oldest of statesRead.keys()) { if (statesRead.size <= statesKept) break; statesRead.delete(oldest); }
}
/** Parses a snapshot already held in `statesRead`, without touching the remote. */
function cachedState(bookId: string, stateDigest: string): StateBlob | undefined {
  const entry = statesRead.get(contentBlobKey(bookId, stateDigest));
  if (!entry) return undefined;
  try {
    const parsed = stateBlobSchema.safeParse(JSON.parse(Buffer.from(entry.bytes).toString('utf8')));
    return parsed.success ? parsed.data : undefined;
  } catch { return undefined; }
}
/**
 * The snapshot a book last synced (or any this Mac has read): the copy kept here when the remote still lists it, which
 * over iCloud costs no request; else read from the remote (once since `since`). The snapshot after a push is the one
 * just sent, so the uploads of originals that follow never download it.
 */
async function fetchListedState(remote: SyncRemote, bookId: string, stateDigest: string, since?: number) {
  return fetchState(remote, bookId, stateDigest, undefined, { cached: await remote.listsBlob(contentBlobKey(bookId, stateDigest)), since });
}
/** The same, with the bytes as stored, which a pull stages: re-encoding would drop fields a newer version added. */
async function fetchStateBytes(remote: SyncRemote, bookId: string, stateDigest: string, header?: CommitHeader,
  { cached = false, since, signal }: { cached?: boolean; since?: number; signal?: AbortSignal } = {}) {
  const key = contentBlobKey(bookId, stateDigest);
  const entry = statesRead.get(key);
  const kept = entry && (cached || (since !== undefined && entry.at >= since)) ? entry.bytes : undefined;
  const bytes = kept ?? await remote.getBlob(key, { signal });
  if (!bytes) throw new RemoteSyncingError('a snapshot of this book has not arrived yet.');
  if (!kept && sha(bytes) !== stateDigest) throw new RemoteSyncingError('a snapshot of this book is incomplete.');
  if (kept) { statesRead.delete(key); statesRead.set(key, entry!); } else keepState(key, bytes);
  let value: unknown;
  try { value = JSON.parse(Buffer.from(bytes).toString('utf8')); } catch { throw new RemoteSyncingError('a snapshot of this book is incomplete.'); }
  const parsed = stateBlobSchema.safeParse(value);
  // Whole (its digest matched) but unreadable here: written by a newer version, or not by ImageFlow at all.
  if (!parsed.success) throw newerStateBlob(value) ? new NewerSyncFormatError() : new Error('A snapshot of this book on the remote cannot be read. The book was not changed.');
  // A book in a format a newer version wrote (a turned photo makes one format 5) is whole too: it asks for an update,
  // not for a look at the remote.
  if (unsupportedBookMessage(parsed.data.project)) throw new NewerSyncFormatError();
  // With a header: the revision of the state it holds, which is what this Mac records as synced when it takes it. A
  // beta.32 merge commit names its book by another form of the same revision (`verifiedStateRevision`).
  const revision = header ? await verifiedStateRevision(parsed.data, header, schemas) : undefined;
  if (header && !revision) throw new Error('A snapshot of this book on the remote does not match its commit. The book was not changed.');
  return { blob: parsed.data, bytes, revision };
}

/**
 * Refuses to publish a commit that another Mac could not take, before anything of it is uploaded: the book state of its
 * snapshot (`state`, portable manifests and content digests) must give the revision its header will name (`revision`)
 * when read back, both as stored and as a Mac writes it that takes it with nothing of its own (a download), and it
 * must have every text and file it refers to that its parents had (`parents`, their content digests). Any difference between how a snapshot is built and how it is read (a
 * derived field computed two ways, a field a schema drops or defaults) would otherwise leave a commit on the remote that
 * every Mac refuses, and the book stuck as changed on two Macs.
 */
async function checkPublishable(state: Pick<StateBlob, 'project' | 'photos' | 'content'>, revision: string, parents: Record<string, string>[]) {
  // A text or file the book refers to that a parent had, and that could not be put back here (`restoreMissing`). One
  // no parent had is missing everywhere already (sent so by an earlier build, or never synced): refusing it would leave
  // the book unable to sync at all, and a Mac that still has such a file keeps it when it takes the commit.
  const missing = missingOwnedContent(state.project as Project, state.content).filter((path) => parents.some((content) => content[path]));
  if (missing.length) {
    throw new Error('“' + missing[0].split('/').at(-1) + '”' + (missing.length > 1 ? ' and ' + (missing.length - 1) + ' more' : '') +
      ' of this book ' + (missing.length > 1 ? 'are' : 'is') + ' missing on this Mac. Put ' + (missing.length > 1 ? 'them' : 'it') +
      ' back, or remove ' + (missing.length > 1 ? 'them' : 'it') + ' from the book, then sync again. Nothing was sent.');
  }
  const read = JSON.parse(JSON.stringify({ project: state.project, photos: state.photos, content: state.content })) as StateBlob;
  if (await verifiedStateRevision(read, { bookStateRevision: revision }, schemas) === revision) {
    const projected = projectManifests(read, {});
    const photos = photoIndexSchema.safeParse(projected.photos);
    const project = photos.success ? projectSchema.safeParse(projected.project) : undefined;
    if (photos.success && project?.success) {
      const written = withBookFormat(project.data, photos.data);
      const again = { project: projectSchema.safeParse(JSON.parse(JSON.stringify(written))), photos: photoIndexSchema.safeParse(JSON.parse(JSON.stringify(photos.data))) };
      if (again.project.success && again.photos.success &&
        await computeBookStateRevision({ project: again.project.data, photos: again.photos.data, contentDigests: read.content }) === revision) return;
    }
  }
  throw new Error('ImageFlow made a snapshot of this book that does not match its own commit, and did not send it. Nothing was changed on the remote.');
}

/**
 * The proxies a snapshot has that the proxy store lacks, for photos without an original here at the snapshot's digest:
 * one not here at all, or here at an older digest because another Mac re-exported or replaced it. `skip` names photos
 * that need none (their local fact wins).
 */
async function missingProxies(blob: StateBlob, photos: PhotoIndex, here: Record<string, string>, skip: ReadonlySet<string> = new Set()) {
  const store = await proxyStore();
  if (!store) return [];
  const missing = new Map<string, StateBlob['proxies'][string]>();
  for (const id of Object.keys(photos)) {
    const digest = blob.assetsMeta.assets[id]?.digest;
    const entry = digest && blob.proxies[digest];
    if (!digest || !entry || missing.has(digest) || skip.has(id) || here[id] === digest) continue;
    if (!await store.path(digest)) missing.set(digest, entry);
  }
  return [...missing];
}

/**
 * Downloads proxies, a few at once, and checks each against its own SHA-256 before any is stored; `each` is told after
 * every one.
 */
async function fetchProxies(remote: SyncRemote, bookId: string, wanted: Awaited<ReturnType<typeof missingProxies>>, { signal, each }: { signal?: AbortSignal; each?: () => void } = {}) {
  const fetched: { digest: string; bytes: Uint8Array }[] = [];
  await eachAtOnce(wanted, async ([digest, entry]) => {
    signal?.throwIfAborted();
    const bytes = await remote.getBlob(proxyBlobKey(bookId, digest, entry.ext), { signal });
    if (!bytes || sha(bytes) !== entry.sha256) throw new RemoteSyncingError('a photo preview has not fully arrived yet.');
    // One that ends after a cancel is not counted: the count stops where it was cancelled.
    signal?.throwIfAborted();
    fetched.push({ digest, bytes });
    each?.();
  });
  return fetched;
}
async function storeProxies(fetched: { digest: string; bytes: Uint8Array }[]) {
  const store = await proxyStore();
  for (const { digest, bytes } of fetched) {
    try { await store?.put(digest, bytes); }
    catch { throw new RemoteSyncingError('a photo preview cannot be read.'); }
  }
}

/** Fetches the proxies that were evicted from the proxy store, or never arrived, for photos without an original here. */
async function refetchProxies(context: Context, bookId: string, blob: StateBlob) {
  const photos = photoIndexSchema.parse(JSON.parse(await readFile(join(context.root, 'photos.json'), 'utf8')));
  await storeProxies(await fetchProxies(context.remote, bookId, await missingProxies(blob, photos, hereDigests(context))));
}

/** The open book as on disk now, for renditions of originals: reloaded after a pull or an import changed it. */
async function currentBook(context: Context) {
  // Only originals are rendered from the open book; a photo without a file is pushed from its stored preview.
  const stale = context.stale || Object.entries(context.here).some(([id, { path }]) => path !== undefined && (context.book.photos.get(id)?.original !== path ||
    context.book.sources?.['photo:' + id]?.state !== 'available' || context.book.sources?.['photo:' + id]?.cached));
  if (stale) { context.book = await loadProject(context.root, context.book.cache, true, false, { previews: 'none' }); context.stale = false; }
  return context.book;
}

/** Whether bytes are a whole still image of the proxy's type, pixels included. */
async function decodes(bytes: Uint8Array, ext: '.jpg' | '.png') {
  try {
    const metadata = await sharp(bytes).metadata();
    if (metadata.format !== (ext === '.png' ? 'png' : 'jpeg') || (metadata.pages ?? 1) > 1) return false;
    await sharp(bytes, { failOn: 'warning' }).resize({ width: 1, height: 1 }).toBuffer();
    return true;
  } catch { return false; }
}

/** A proxy's bytes on the remote: ours when it has none, theirs (with their digest) when another Mac stored one first. */
async function uploadProxy(remote: SyncRemote, bookId: string, digest: string, bytes: Uint8Array, ext: '.jpg' | '.png') {
  const key = proxyBlobKey(bookId, digest, ext);
  if (await remote.listsBlob(key) || (await remote.putBlob(key, bytes)).existed) {
    const existing = await remote.getBlob(key);
    // A proxy another Mac is still writing (a synced folder delivers files piecemeal) must not enter a snapshot.
    if (!existing || !await decodes(existing, ext)) throw new RemoteSyncingError('a photo preview has not fully arrived yet.');
    return { sha256: sha(existing), ext };
  }
  return { sha256: sha(bytes), ext };
}

/**
 * Pushes the book as it is now: its content and proxies the remote lacks, then the state blob, then the commit header.
 * The snapshot names every owned original here; the originals themselves go up after the commit, in the background
 * (`uploadOriginals`), so another Mac can open the book from its state and previews before they have arrived. Entries
 * for photos whose original is not on this Mac (not located, not downloaded) are carried forward from `base`, the last
 * synced snapshot, or taken from the local proxy store.
 */
async function push(context: Context, parents: string[], base: StateBlob | undefined, facts: Record<string, AssetFact>, synced: SyncedCommit | undefined,
  parentCover?: string, coverOnly?: false): Promise<{ header: CommitHeader; blob: StateBlob }>;
/** `coverOnly`: the push is for this Mac's cover alone (`coverAhead`), and makes no commit when the cover did not go up. */
async function push(context: Context, parents: string[], base: StateBlob | undefined, facts: Record<string, AssetFact>, synced: SyncedCommit | undefined,
  parentCover: string | undefined, coverOnly: boolean): Promise<{ header: CommitHeader; blob: StateBlob } | undefined>;
async function push(context: Context, parents: string[], base: StateBlob | undefined, facts: Record<string, AssetFact>, synced: SyncedCommit | undefined,
  parentCover?: string, coverOnly = false) {
  const { root, remote } = context;
  const { signal } = context.options;
  signal?.throwIfAborted();
  const state = await captureBookState(root);
  const bookId = state.project.bookId;
  if (!bookId) throw new Error('This book has no lineage ID yet. Make an edit, then sync.');
  // In the format a save writes, which counts the photos: a build that cannot read a photo without a file then asks
  // for an update instead of failing to read the snapshot. The revision does not depend on it.
  const portable = portableManifests(withBookFormat(state.project, state.photos), state.photos);
  await checkPublishable({ project: portable.project, photos: portable.photos, content: state.contentDigests }, state.revision, base ? [base.content] : []);
  await eachAtOnce(contentFiles(state), async ([path, digest]) => {
    signal?.throwIfAborted();
    const key = contentBlobKey(bookId, digest);
    if (await remote.listsBlob(key)) return;
    const bytes = await readFile(state.files[path]);
    if (sha(bytes) !== digest) throw new BookChangedDuringSyncError();
    await remote.putBlob(key, bytes, { sha256: digest });
  });
  // A photo's fact from here goes up only when its original changed here since the last sync (or the snapshot lacks
  // one); an original merely left at an older digest never pushes that digest back over another Mac's re-export.
  const changed = changedOriginals(hereDigests(context), synced, hereKeys(context));
  // The one exception is a photo without a file whose marks changed here (ADR 0014): its snapshot fact goes up with this
  // Mac's marks, and with nothing else of this Mac's, so the rule above still holds for its content. A fact from here
  // always carries the marks the provider showed in this run, which may be newer than those recorded in it.
  const marked = changedProperties(hereProps(context), synced);
  const remoteFacts = photoFacts(base?.assetsMeta.assets ?? {}, state.photos);
  const assets = Object.fromEntries(Object.keys(state.photos).flatMap((id): [string, AssetFact][] => {
    const remote = !changed.has(id) && remoteFacts[id] && withCaptureOf(remoteFacts[id], facts[id]);
    if (remote) return [[id, marked.has(id) ? withObservedMarks(context, id, remote) : remote]];
    const fact = facts[id] ? withObservedMarks(context, id, facts[id]) : remoteFacts[id];
    return fact ? [[id, fact]] : [];
  }));
  const originals: StateBlob['originals'] = {};
  const named: NonNullable<StateBlob['named']> = {};
  for (const [id, photo] of Object.entries(state.photos)) {
    // Only photos whose source reaches the book sync as originals (ADR 0012, Sync by reach).
    const owned = syncedOriginalPath(photo);
    if (owned === undefined) continue;
    const here = context.here[id];
    // Named, not uploaded: the original follows the commit (`uploadOriginals`), and until it has arrived another Mac
    // shows the photo's preview and says that it is still uploading.
    if (here?.path !== undefined && here.digest === assets[id]?.digest) originals[id] = { digest: here.digest, ext: extname(owned).toLowerCase() };
    else if (base?.originals[id]) originals[id] = base.originals[id];
    // The first push of a copy (Duplicate, Save a Copy) names the originals of the book it was copied from that are not
    // here (a Mac that keeps only previews), as that book's snapshot named them: they are copied inside the store, not
    // uploaded (`uploadOriginals`).
    else if (!base && context.copiedFrom?.originals[id] && context.copiedFrom.originals[id].digest === assets[id]?.digest) originals[id] = context.copiedFrom.originals[id];
    // The version the last snapshot named keeps when and where it was first named. A new one is named here, now, only
    // by the Mac that has its file; one carried forward without an earlier record stays without one (it then reads as
    // still uploading, never as "never uploaded from" a Mac that never had it).
    const earlier = base?.named?.[id];
    if (originals[id] && earlier?.digest === originals[id].digest) named[id] = earlier;
    else if (originals[id] && here?.path !== undefined && here.digest === originals[id].digest) {
      named[id] = { digest: originals[id].digest, at: (context.options.now?.() ?? new Date()).toISOString(), ...(context.options.device ? { by: context.options.device.slice(0, 100) } : {}) };
    }
  }
  const proxies: StateBlob['proxies'] = {};
  const local = await proxyStore();
  // Photos of one digest share a preview: they are tried in turn, until one gives it.
  const byDigest = new Map<string, string[]>();
  for (const [id, { digest }] of Object.entries(assets)) byDigest.set(digest, [...(byDigest.get(digest) ?? []), id]);
  // Loaded at most once, whichever photo needs it first.
  let opened: Promise<OpenProject> | undefined;
  const openBook = () => opened ??= currentBook(context);
  const addPreview = async (digest: string, id: string) => {
    signal?.throwIfAborted();
    // Unchanged photos keep the proxy the last snapshot recorded: nothing is read, decoded or downloaded again. It is
    // checked against what the remote has (the sync's listing over a store without a change feed, the key index over
    // iCloud, so no request for one that is there): one Clean Up removed is sent again, as it was where this Mac has those bytes.
    const carried = base?.proxies[digest];
    if (carried && (await remote.hasBlob(proxyBlobKey(bookId, digest, carried.ext)) || await restoreProxy(remote, bookId, digest, carried))) { proxies[digest] = carried; return; }
    // Sent before the sync held the book, and still listed: Clean Up may have removed it meanwhile.
    const ahead = context.options.ahead?.get(aheadKey(bookId, digest));
    if (ahead && await remote.listsBlob(proxyBlobKey(bookId, digest, ahead.ext))) { proxies[digest] = ahead; return; }
    const here = context.here[id];
    if (here?.path !== undefined && here.digest === digest) {
      const book = await openBook();
      const photo = book.photos.get(id);
      if (photo && photo.original === here.path) {
        const path = await photoFile(photo, 'preview');
        const bytes = await readFile(path);
        const ext = extname(path).toLowerCase() === '.png' ? '.png' : '.jpg';
        await local?.put(digest, bytes).catch((error) => console.warn('ImageFlow could not keep a sync proxy', error));
        proxies[digest] = await uploadProxy(remote, bookId, digest, bytes, ext);
        return;
      }
    }
    const stored = await local?.path(digest);
    if (stored) proxies[digest] = await uploadProxy(remote, bookId, digest, await readFile(stored), extname(stored) === '.png' ? '.png' : '.jpg');
    // Missing on the remote and nowhere here: the entry stays, and a Mac that has the preview sends it again.
    else if (carried) proxies[digest] = carried;
  };
  await eachAtOnce([...byDigest], async ([digest, ids]) => {
    for (const id of ids) { if (proxies[digest]) break; await addPreview(digest, id); }
  });
  signal?.throwIfAborted();
  // The mirror of linked texts and files: this Mac's reading where it is the later one, else the snapshot's before.
  const mirror = snapshotMirror(mirrorKeys(state.project), context.mirror, base?.mirror);
  if (mirror && (await uploadMirror(remote, bookId, root, mirror, context.mirror, signal)).length) throw new BookChangedDuringSyncError();
  const blob: StateBlob = { version: 1, project: portable.project, photos: portable.photos, assetsMeta: { version: 1, assets },
    content: state.contentDigests, originals, ...(Object.keys(named).length ? { named } : {}), proxies, ...(mirror ? { mirror } : {}) };
  const bytes = encodeStateBlob(blob);
  const stateDigest = sha(bytes);
  // Over iCloud the snapshot goes with the commit, both in one request (`putCommit`); elsewhere it is uploaded first,
  // so an edit can still stop the push while it uploads.
  const stateKey = contentBlobKey(bookId, stateDigest);
  const stateListed = await remote.listsBlob(stateKey);
  const together = !stateListed && !!remote.storesWithCommit?.();
  if (!stateListed && !together) await remote.putBlob(stateKey, bytes, { sha256: stateDigest });
  const cover = await uploadCover(context, bookId, parentCover, state.revision);
  const { digest: coverDigest } = cover;
  // A cover that could not go up leaves nothing to commit; the next sync tries again.
  if (coverOnly && coverDigest === parentCover) return undefined;
  syncPhase('upload');
  const header = commitHeaderSchema.parse({ version: commitHeaderVersion, commitId: randomUUID(), bookId, parents, bookStateRevision: state.revision,
    createdAt: (context.options.now?.() ?? new Date()).toISOString(), title: state.project.title.slice(0, 400), stateDigest, ...(coverDigest ? { coverDigest } : {}) });
  signal?.throwIfAborted();
  await remote.putCommit(header, together ? { state: { key: stateKey, bytes, sha256: stateDigest } } : {});
  await offered(context, cover.offered, state.revision);
  // Kept once it is on the remote: the cache holds only snapshots the remote has.
  keepState(stateKey, bytes);
  syncPhase('commit');
  await recordSynced(root, { commitId: header.commitId, bookId, bookStateRevision: header.bookStateRevision, stateDigest, photoDigests: digestsOf(assets),
    // What this Mac has: originals at the snapshot's digest, and older versions a pull kept until their new ones arrive.
    localDigests: Object.fromEntries(Object.entries(context.here).filter(([id, { path, digest }]) => path !== undefined &&
      (assets[id]?.digest === digest || synced?.localDigests?.[id] === digest)).map(([id, { digest }]) => [id, digest])),
    localKeys: syncedKeys(context, synced, state.photos),
    // Marks count as synced only for a photo this push carried a fact for; any other keeps what it had.
    localProps: syncedProps(context, synced, state.photos, new Set(Object.keys(context.props).filter((id) => !assets[id]))) });
  return { header, blob };
}

/** The content files of a book state, each digest once. */
const contentFiles = ({ contentDigests }: Pick<Awaited<ReturnType<typeof captureBookState>>, 'contentDigests'>) =>
  [...new Map(Object.entries(contentDigests).map(([path, digest]) => [digest, [path, digest] as const])).values()];

/**
 * Sends what a push will need, its content files and previews, before the sync holds the book (`DocumentSession`): a
 * first sync of a large book takes minutes of uploads, and meanwhile the book can be edited and agents can use it. Blobs
 * are content-addressed, so one an edit made useless is harmless (Clean Up removes it). It changes nothing in the book
 * and nothing in its sync record, and does nothing unless the sync would push: what it cannot read or does not find
 * as expected is left to the push, which checks everything again under the hold.
 *
 * `ahead` collects the previews known to be whole on the remote; the caller keeps it for this remote between tries, so
 * a sync that was stopped does not read them back.
 */
export async function uploadAhead({ remote: unbounded, book, ahead, signal, progress }: { remote: SyncRemote; book: OpenProject; ahead: UploadedPreviews;
  signal?: AbortSignal; progress?: (done: number, total: number) => void }) {
  return traced('sending', book.project.bookId, async () => {
    signal?.throwIfAborted();
    const root = await realpath(book.folder);
    const remote = abortableRemote(unbounded, signal);
    const record = await readSyncState(root);
    if (record.pull) return;
    // The book is not held: a save under way may be seen half-way. Read again then, and left to the push if that fails too.
    const state = await captureBookState(root).catch(() => new Promise((resolve) => setTimeout(resolve, 500)).then(() => captureBookState(root))).catch(() => undefined);
    const bookId = state?.project.bookId;
    syncLogBook(bookId);
    syncPhase('capture');
    if (!state || !bookId) return;
    // Nothing edited locally since the last sync: `decideSync(..., factsChanged: false)` can never push, so skip the remote listing.
    if (record.lastSynced && state.revision === record.lastSynced.bookStateRevision) return;
    // When the last-synced snapshot is cached in memory and every local content file and photo preview is already
    // accounted for in it (or `ahead` / `kept`), there is nothing to upload ahead of the hold.
    const cachedBase = record.lastSynced ? cachedState(bookId, record.lastSynced.stateDigest) : undefined;
    if (cachedBase) {
      const baseContent = new Set(Object.values(cachedBase.content));
      if (!contentFiles(state).some(([, digest]) => !baseContent.has(digest))) {
        const facts = photoFacts((await AssetFacts.forBook(root)).all(), state.photos);
        const kept = await keptOriginals(root);
        const needsPreview = sourceEntries({ project: state.project, photoIndex: state.photos }).some((source) => {
          if (source.kind !== 'photo' || kept.has(source.id)) return false;
          const known = facts[source.id]?.digest;
          return known === undefined || (!ahead.has(aheadKey(bookId, known)) && !cachedBase.proxies[known]);
        });
        if (!needsPreview) return;
      }
    }
    const endSync = await remote.prepareSync?.(bookId);
    try {
      const commits = await remoteCommits(remote, bookId);
      // A book deleted from sync gets nothing stored again; the sync itself says so.
      if (await deletedFromSync(remote, bookId, commits.length)) return;
      const decision = decideSync({ pullInProgress: false, tips: deriveTips(commits), commits, lastSynced: record.lastSynced, localRevision: state.revision, localLegacyRevision: state.legacyRevision, factsChanged: false });
      if (decision.action !== 'initial-push' && decision.action !== 'push') return;
      syncPhase('decide');
      const facts = photoFacts((await AssetFacts.forBook(root)).all(), state.photos);
      const base = record.lastSynced && decision.action === 'push' ? (await fetchState(remote, bookId, record.lastSynced.stateDigest, undefined, { cached: true })).proxies : {};
      const store = await SourceStore.forBook(root, book.cache);
      const local = await proxyStore();
      const kept = await keptOriginals(root);
      const jobs: { run: () => Promise<void>; count: number }[] = [];
      // Only a store that writes several objects in one request gains from batches: elsewhere a batch is put one by one,
      // in turn, which is slower than the individual puts a few at a time.
      const putBlobs = remote.storesWithCommit?.() ? remote.putBlobs?.bind(remote) : undefined;
      if (putBlobs) {
        // A starter has over a hundred tiny template files. Read at most about a megabyte for one job, which the iCloud
        // store can split further if a record or request is too large.
        type Pending = { path: string; digest: string; key: string };
        let batch: Pending[] = [];
        let batchBytes = 0;
        const flush = () => {
          const pending = batch;
          if (!pending.length) return;
          jobs.push({ count: pending.length, run: async () => {
            const uploads: { key: string; bytes: Uint8Array; sha256: string }[] = [];
            for (const { path, digest, key } of pending) {
              const bytes = await readFile(state.files[path]).catch(() => undefined);
              if (bytes && sha(bytes) === digest) uploads.push({ key, bytes, sha256: digest });
            }
            if (uploads.length) await putBlobs(uploads, { signal });
          } });
          batch = [];
          batchBytes = 0;
        };
        for (const [path, digest] of contentFiles(state)) {
          const key = contentBlobKey(bookId, digest);
          if (await remote.listsBlob(key)) continue;
          const size = await stat(state.files[path]).then(({ size }) => size).catch(() => 0);
          if (batchBytes + size > 1024 * 1024) flush();
          batch.push({ path, digest, key });
          batchBytes += size;
        }
        flush();
      } else {
        for (const [path, digest] of contentFiles(state)) {
          const key = contentBlobKey(bookId, digest);
          if (await remote.listsBlob(key)) continue;
          jobs.push({ count: 1, run: async () => {
            const bytes = await readFile(state.files[path]).catch(() => undefined);
            if (bytes && sha(bytes) === digest) await remote.putBlob(key, bytes, { sha256: digest });
          } });
        }
      }
      const started = new Set<string>();
      const sendPreview = async (digest: string, path: string) => {
        const bytes = await readFile(path).catch(() => undefined);
        if (!bytes) return;
        const ext = extname(path).toLowerCase() === '.png' ? '.png' : '.jpg';
        const { sha256 } = await uploadProxy(remote, bookId, digest, bytes, ext);
        ahead.set(aheadKey(bookId, digest), { sha256, ext });
      };
      for (const source of sourceEntries({ project: book.project, photoIndex: state.photos })) {
        if (source.kind !== 'photo' || kept.has(source.id)) continue;
        const known = facts[source.id]?.digest;
        if (known !== undefined && (ahead.has(aheadKey(bookId, known)) || base[known])) continue;
        jobs.push({ count: 1, run: async () => {
          let digest: string | undefined = known;
          let path = digest === undefined ? undefined : await local?.path(digest);
          if (!path && isFileLocator(source.locator)) {
            // The preview of a file is made only from the very snapshot its digest was read from.
            // A file moved or written meanwhile is left to the push, which looks at it under the hold.
            const look = () => store.resolve(root, source).catch(() => undefined);
            let resolved = await look();
            if (resolved?.status.state === 'available' && !resolved.status.digest) { await store.digested(); resolved = await look(); }
            const photo = book.photos.get(source.id);
            if (resolved?.status.state !== 'available' || !photo || resolved.stored?.snapshot !== photo.original) return;
            digest = resolved.status.digest;
            path = digest === undefined ? undefined : await photoFile(photo, 'preview').catch(() => undefined);
            // Kept for the sync that follows, as a push keeps it.
            if (digest && path) await local?.put(digest, path).catch((error) => console.warn('ImageFlow could not keep a sync proxy', error));
          }
          // Two photos of one digest share a preview.
          if (!digest || !path || started.has(digest) || ahead.has(aheadKey(bookId, digest)) || base[digest]) return;
          started.add(digest);
          await sendPreview(digest, path);
        } });
      }
      syncPhase('prepare');
      let done = 0;
      const total = jobs.reduce((sum, { count }) => sum + count, 0);
      if (total) progress?.(0, total);
      await eachAtOnce(jobs, async (job) => {
        signal?.throwIfAborted();
        await job.run();
        // Progress still counts files, not requests: a batch finishing advances it by every file that job carried.
        for (let count = 0; count < job.count; count++) progress?.(++done, total);
      });
    } finally { endSync?.(); }
  });
}

/**
 * Uploads a preview the remote lacks from this Mac's proxy store, when it holds the very bytes a snapshot records
 * (`entry.sha256`), so the snapshot stays as it is. False when it does not.
 */
async function restoreProxy(remote: SyncRemote, bookId: string, digest: string, entry: StateBlob['proxies'][string]) {
  const stored = await (await proxyStore())?.path(digest);
  if (!stored || (extname(stored) === '.png' ? '.png' : '.jpg') !== entry.ext) return false;
  const bytes = await readFile(stored).catch(() => undefined);
  if (!bytes || sha(bytes) !== entry.sha256) return false;
  await remote.putBlob(proxyBlobKey(bookId, digest, entry.ext), bytes, { sha256: entry.sha256 });
  return true;
}

/**
 * Sends the previews of a snapshot that the remote lacks (Clean Up removed one a moment before a push reused it) from
 * this Mac's proxy store, where it holds the bytes the snapshot records: otherwise every Mac that needs the preview could
 * not pull. Asked of the sync's listing over a store without a change feed and of the key index over iCloud, so it
 * costs no request while nothing is missing. Never fails the sync.
 */
async function restoreProxies(remote: SyncRemote, bookId: string, blob: StateBlob) {
  for (const [digest, entry] of Object.entries(blob.proxies)) {
    try { if (!await remote.hasBlob(proxyBlobKey(bookId, digest, entry.ext))) await restoreProxy(remote, bookId, digest, entry); }
    catch (error) {
      if (error instanceof BookDeletedError) throw error;
      console.warn('ImageFlow could not send a photo preview again', error);
    }
  }
}

/** The largest cover a push sends: the app keeps covers of at most 300,000 characters as data URLs. */
export const maximumCoverBytes = 240_000;
/** Whether bytes look like a whole JPEG of a cover's size (start and end markers); the library decodes it again before showing it. */
export const isCoverJpeg = (bytes: Uint8Array) => bytes.length > 4 && bytes.length <= maximumCoverBytes &&
  bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff && bytes[bytes.length - 2] === 0xff && bytes[bytes.length - 1] === 0xd9;

/**
 * A cached cover: its bytes, or its bytes with the book state revision it was made from. Without a revision the bytes
 * count as made from the book as it is now; with one, a cover made from another revision is stale.
 */
export type CoverImage = Uint8Array | { bytes: Uint8Array; revision?: string };

/** This Mac's cached cover, when it is a whole JPEG, and whether it was made from the book at `revision`. */
async function localCover(context: Context, revision: string) {
  const image = await context.options.cover?.().catch(() => undefined);
  if (!image) return undefined;
  const bytes = image instanceof Uint8Array ? image : image.bytes;
  if (!isCoverJpeg(bytes)) return undefined;
  return { bytes, digest: sha(bytes), current: image instanceof Uint8Array || image.revision === revision };
}

/**
 * The cover a commit of the book state `revision` records (#283): this Mac's cached cover, uploaded under its digest
 * unless the parent has the same one, or the parent's cover when there is none here (not made yet, or not readable). A
 * cover made from another revision of the book (it is made in the background, after the edit) only stands in for a
 * parent without one. A cover that cannot be uploaded never fails the push; the parent's is carried forward instead.
 * `offered` is this Mac's current cover when the commit carries it, for `recordOfferedCover` once the commit is made.
 */
async function uploadCover(context: Context, bookId: string, parentCover: string | undefined, revision: string): Promise<{ digest?: string; offered?: string }> {
  const cover = await localCover(context, revision);
  if (!cover || (!cover.current && parentCover)) return { digest: parentCover };
  const offered = cover.current ? cover.digest : undefined;
  if (cover.digest === parentCover) return { digest: parentCover, offered };
  const key = coverBlobKey(bookId, cover.digest);
  try {
    if (!await context.remote.listsBlob(key)) await context.remote.putBlob(key, cover.bytes, { sha256: cover.digest });
    return { digest: cover.digest, offered };
  } catch (error) {
    if (error instanceof BookDeletedError) throw error;
    console.warn('ImageFlow could not upload the book’s cover', error);
    return { digest: parentCover };
  }
}

/** Notes the cover a commit of `revision` carried as offered by this Mac (`offeredCover`); best effort, it only saves a push. */
async function offered(context: Context, digest: string | undefined, revision: string) {
  if (digest) await recordOfferedCover(context.root, digest, revision).catch((error) => console.warn('ImageFlow could not note the book’s cover', error));
}

/**
 * Whether this Mac's cover should go up on its own, in a commit of the same book state: it was made from the book as
 * it is (`revision`, the tip's state), the tip does not have it, and this Mac has not offered it before. A cover made
 * after the push of the edit it shows, or one that changed without an edit (a template update), reaches the library
 * this way. One the tip already has is noted as offered, so the app stops asking for a push (`coverToOffer`).
 */
async function coverAhead(context: Context, tip: CommitHeader, revision: string) {
  const cover = await localCover(context, revision);
  if (!cover?.current) return false;
  if (cover.digest === tip.coverDigest) { await offered(context, cover.digest, revision); return false; }
  const known = await offeredCover(context.root);
  return known?.digest !== cover.digest || known.revision !== revision;
}

/**
 * Whether the book has a cover this Mac has not offered yet (`coverAhead`), from the cover and this Mac's records
 * alone, without the remote: the app then asks for a push, which finds out whether the tip has it already.
 */
export async function coverToOffer(folder: string, cover: (() => Promise<CoverImage | undefined>) | undefined) {
  const image = await cover?.().catch(() => undefined);
  if (!image) return false;
  const bytes = image instanceof Uint8Array ? image : image.bytes;
  if (!isCoverJpeg(bytes)) return false;
  const revision = await captureBookStateRevision(folder).catch(() => undefined);
  if (!revision || (!(image instanceof Uint8Array) && image.revision !== revision)) return false;
  const known = await offeredCover(folder);
  return known?.digest !== sha(bytes) || known.revision !== revision;
}

/**
 * Whether a snapshot leaves out an owned original that is here at the digest the snapshot has for its photo. A push
 * from before originals went up after the commit left out what did not fit into a full iCloud; such a snapshot is
 * still read, and the next push names those originals, so a sync with nothing else to push makes one.
 */
async function unnamedOriginals(context: Context, blob: StateBlob) {
  const photos = (await captureBookState(context.root)).photos;
  return Object.entries(photos).some(([id, photo]) => {
    const here = context.here[id];
    return syncedOriginalPath(photo) !== undefined && here?.path !== undefined && !blob.originals[id] && blob.assetsMeta.assets[id]?.digest === here.digest;
  });
}

async function recordSynced(root: string, synced: SyncedCommit) {
  await updateSyncState(root, ({ abandoned: _, ...state }) => ({ ...state, lastSynced: synced }));
}

/**
 * Pulls a commit into the book: verifies the snapshot and stages every blob it needs (content and missing proxies)
 * before anything changes, then marks the pull and projects it. Owned originals are not part of it.
 */
async function pull(context: Context, tip: CommitHeader, localRevision: string) {
  const { blob, marker } = await stagePull(context, tip);
  // The last moment an automatic sync may leave the book as it is: from here on the pull is applied, which is local.
  context.options.signal?.throwIfAborted();
  if (!await mayApply(context)) return undefined;
  // The pull was decided for the book as it was read. A file changed on disk since, while the tip downloaded, would be
  // overwritten without a copy; the next sync sees that change and merges or keeps both.
  await checkBookUnchanged(context.root, localRevision);
  await applyPull(context, marker);
  return blob;
}
const mayApply = async (context: Context) => !context.options.beforeApply || await context.options.beforeApply();

/**
 * Puts back the owned texts and files the book refers to that are missing here, from the snapshot this Mac last synced
 * (`synced`), when it has them. Whether any was put back, or `deferred` when one is to be put back but the sync may not
 * change the book now (`pushOnly`, or an editor open): its push would be refused, so the sync waits instead. A download
 * that fails is retried with the next sync, like any file still arriving.
 */
async function restoreMissing(context: Context, bookId: string, synced: SyncedCommit, local: Awaited<ReturnType<typeof captureBookState>>) {
  const missing = missingOwnedContent(local.project, local.contentDigests);
  if (!missing.length) return false;
  const base = await fetchState(context.remote, synced.bookId ?? bookId, synced.stateDigest, undefined, { cached: true }).catch(() => undefined);
  const restorable = missing.filter((path) => base?.content[path]);
  if (!restorable.length) return false;
  if (context.options.pushOnly || !await mayApply(context)) return 'deferred';
  let restored = false;
  for (const path of restorable) {
    const target = await bookPath(context.root, path);
    if (await lstat(target).catch(() => undefined)) continue;
    const digest = base!.content[path];
    const staging = join(dirname(target), '.imageflow-write-' + randomUUID() + '.tmp');
    try {
      await mkdir(dirname(target), { recursive: true });
      if (!await context.remote.downloadBlob(contentBlobKey(synced.bookId ?? bookId, digest), staging) || await fileDigest(staging) !== digest) {
        throw new RemoteSyncingError('a file of this book has not fully arrived yet.');
      }
      // Never over a file that appeared meanwhile.
      if (await lstat(target).catch(() => undefined)) continue;
      await rename(staging, target);
      restored = true;
    } finally { await rm(staging, { force: true }); }
  }
  return restored;
}

/** Marks and projects a staged pull, then looks at the originals here again: stale ones went, downloaded ones came. */
async function applyPull(context: Context, marker: PullMarker, options?: { label?: (pull: PullChanges) => string }) {
  const seen = new Set(Object.keys(context.props));
  await markPull(context.root, marker);
  context.stale = true;
  const result = await finishPull(context.root, marker, options);
  await agreePulledMarks(context, await refreshFacts(context), seen);
  return result;
}

/**
 * Right after a pull, with the facts it wrote: counts the marks of photos the record has none for from what this Mac
 * shows of them now (ADR 0014). Those are the photos the pull brought (`seen` has the photos read before it; a photo
 * another Mac added, or one that only now has a fact), whose marks were pulled, not changed here, and the photos this
 * Mac shows as the snapshot has them. Without this the push that follows a pull would send the pulled marks back, or
 * an older state of this Mac's library over them. A mark changed here before the pull was read then and differs from
 * the snapshot's, so it stays without an entry and goes up. A pull finished after an interruption has no `seen`.
 */
async function agreePulledMarks(context: Context, facts: Record<string, AssetFact>, seen?: ReadonlySet<string>) {
  const synced = (await readSyncState(context.root)).lastSynced;
  if (!synced) return;
  const agreed = Object.entries(context.props).filter(([id, { provider, digest }]) => synced.localProps?.[id] === undefined && synced.photoDigests[id] !== undefined &&
    ((seen && !seen.has(id)) || digest === sha(Buffer.from(declaredProperties(provider, facts[id]?.extra)))));
  if (agreed.length) await updateSyncState(context.root, (state) => state.lastSynced?.commitId !== synced.commitId ? state
    : { ...state, lastSynced: { ...state.lastSynced, localProps: { ...state.lastSynced.localProps, ...Object.fromEntries(agreed.map(([id, { digest }]) => [id, digest])) } } });
}

/** The first half of a pull: everything is downloaded, verified and staged, and the pull is marked. The book is untouched. */
export async function stageSyncPull(remote: SyncRemote, book: OpenProject, tip: CommitHeader) {
  const root = await realpath(book.folder);
  const { marker } = await stagePull({ root, remote, book, stale: false, options: { remote, book }, here: {}, props: {}, mirror: {} }, tip);
  await markPull(root, marker);
  return marker;
}

/** From here on a crash leaves a pull that the next open finishes. */
const markPull = (root: string, marker: PullMarker) => updateSyncState(root, (state) => ({ ...state, pull: marker }));

/**
 * Copies a local original to a photos/ path of the book through a file beside it (a clone on APFS), checking its
 * digest; false when the bytes changed meanwhile. A file already there with those bytes counts as copied.
 */
async function copyBeside(root: string, path: string, source: string, digest: string) {
  const target = await bookPath(root, path);
  if (await fileDigest(target).catch(() => undefined) === digest) return true;
  const staging = join(dirname(target), '.imageflow-write-' + randomUUID() + '.tmp');
  try {
    await copyFile(source, staging, constants.COPYFILE_FICLONE | constants.COPYFILE_EXCL);
    if (await fileDigest(staging) !== digest) return false;
    await rename(staging, target);
    return true;
  } finally { await rm(staging, { force: true }); }
}

/**
 * Downloads, verifies and stages everything a pull of `tip` needs, and says what it will do. Changes nothing the book
 * refers to: the only writes into the book are copies of local bytes to photos/ paths that no manifest references yet
 * (a photo renamed, or copied into the book on another Mac), which change nothing and are harmless to repeat.
 */
async function stagePull(context: Context, tip: CommitHeader) {
  const { root, remote } = context;
  const { blob, bytes, revision } = await fetchStateBytes(remote, tip.bookId, tip.stateDigest, tip);
  const staging = await stagingFolder(root, true);
  await writeFile(join(staging, tip.stateDigest), bytes);
  // The texts, files and template files the book has here with the same bytes are copied, not downloaded: a pull of
  // one changed text downloads that text alone. The others download a few at a time.
  // A book that cannot be read whole here (a damaged manifest, a file too large) reuses nothing and downloads all. Only
  // photos/ is written before the pull is marked, so this reading also says what the template is now (`current`, for
  // `templateChanged`, which the marker records but nothing has read since #295).
  const current = await captureBookState(root).catch(() => undefined);
  const onDisk = new Map(Object.entries(current?.contentDigests ?? {}).map(([path, digest]) => [digest, current!.files[path]]));
  await eachAtOnce([...new Set(Object.values(blob.content))], async (digest) => {
    const path = join(staging, digest);
    const source = onDisk.get(digest);
    if (source && await copyFile(source, path, constants.COPYFILE_FICLONE).then(async () => await fileDigest(path) === digest, () => false)) return;
    // Changed since it was read, or unreadable: downloaded after all.
    await rm(path, { force: true });
    if (!await remote.downloadBlob(contentBlobKey(tip.bookId, digest), path) || await fileDigest(path) !== digest) {
      throw new RemoteSyncingError('a file of this book has not fully arrived yet.');
    }
  });
  const localPhotos = photoIndexSchema.safeParse(JSON.parse(await readFile(join(root, 'photos.json'), 'utf8'))).data;
  const localProject = projectSchema.safeParse(JSON.parse(await readFile(join(root, 'project.json'), 'utf8'))).data;
  const projected = photoIndexSchema.parse(projectManifests(blob, { project: localProject, photos: localPhotos }).photos);
  // Paths in photos/ the book refers to now: never written before the pull is marked.
  const referenced = new Set(Object.values(localPhotos ?? {}).flatMap((photo) => { const path = packagePath(photo); return path === undefined ? [] : [join(root, path)]; }));
  const synced = (await readSyncState(root)).lastSynced;
  const here = hereDigests(context);
  // Photos whose original changed here since the last sync keep their local fact; every other original here that
  // differs from the snapshot is stale.
  const keepLocal = new Set([...changedOriginals(here, synced, hereKeys(context))].filter((id) => projected[id]));
  // Marks that changed here are kept the same way (ADR 0014): the pull writes the snapshot's fact, marks included, but
  // what they were compared with stays as it was (`localProps` below), so they still count as changed afterwards and the
  // push that follows the pull carries them over the snapshot's. Every other photo's marks count from what this Mac's
  // provider shows now, whatever the snapshot has: they were pulled, not changed here.
  const keepProps = new Set([...changedProperties(hereProps(context), synced)].filter((id) => projected[id]));
  const proxies = await fetchProxies(remote, tip.bookId, await missingProxies(blob, projected, here, keepLocal));
  const staleOriginals: PullMarker['staleOriginals'] = {};
  const localDigests: PullMarker['localDigests'] = {};
  // The originals the remote has, listed only when an original here is replaced by the snapshot.
  let uploaded: Promise<Set<string>> | undefined;
  const onRemote = async (original: StateBlob['originals'][string]) =>
    (await (uploaded ??= remote.listBook(tip.bookId, 'originals').then((entries) => new Set(entries.map(({ key }) => key))))).has(originalBlobKey(tip.bookId, original.digest, original.ext));
  for (const [id, photo] of Object.entries(projected)) {
    const path = syncedOriginalPath(photo);
    const owned = !!path?.startsWith('photos/');
    const original = owned ? blob.originals[id] : undefined;
    const wanted = owned ? original?.digest ?? blob.assetsMeta.assets[id]?.digest : undefined;
    const local = context.here[id];
    // Only an owned photo has a path in the book; any other one is never written to it.
    const target = path === undefined ? undefined : join(root, path);
    if (path !== undefined && target && wanted && !keepLocal.has(id) && !(local?.path === target && local.digest === wanted)) {
      // The bytes are here under another path (the photo was renamed, or copied into the book on another Mac): copied
      // to the new path, so nothing is downloaded and the photo stays available.
      const reuse = Object.values(context.here).find((entry) => entry.digest === wanted && entry.path !== undefined && entry.path !== target)?.path;
      if (reuse && !referenced.has(target) && await copyBeside(root, path, reuse, wanted)) {
        localDigests[id] = wanted;
        continue;
      }
    }
    // A kept local fact stays unrecorded, so it counts as ahead until a push carries it.
    if (!local || keepLocal.has(id)) continue;
    // An owned original the snapshot replaced goes, so the photo shows the new proxy until its new original is downloaded.
    // An owned original the snapshot replaced goes, so the photo shows the new proxy until its new original is downloaded,
    // but only once the remote has the new one: a commit names its originals before they upload, and until then this
    // file may be the only copy of the photo besides the remote's old one. Kept, it is recorded as what this Mac has
    // (`localDigests`), so it is neither pushed back as a change made here nor uploaded as this Mac's own, and the new
    // one replaces it once it has arrived (`missingOriginals`, `replaces`).
    if (path !== undefined && original && original.digest !== local.digest && local.path === target && await onRemote(original)) { staleOriginals[path] = local.digest; continue; }
    // A photo without a file leaves no original behind: what this Mac saw of it is recorded as `localKeys`.
    if (local.path !== undefined) localDigests[id] = local.digest;
  }
  await storeProxies(proxies);
  const templates = (content: Record<string, string>) => JSON.stringify(Object.entries(content).filter(([path]) => path.startsWith('template/')).sort());
  const marker: PullMarker = { targetCommit: tip.commitId, ...(synced ? { previousCommit: synced.commitId } : {}), stateDigest: tip.stateDigest,
    bookStateRevision: revision!, templateChanged: !current || templates(current.contentDigests) !== templates(blob.content),
    staleOriginals, keepLocal: [...keepLocal], localDigests,
    // What a kept local fact was compared with stays as it is, so the fact counts as changed until a push carries it.
    localKeys: syncedKeys(context, synced, projected, keepLocal), localProps: syncedProps(context, synced, projected, keepProps) };
  await preflightPull(root, marker);
  return { blob, marker };
}

/** `<Book> (Conflict 2026-11-21 14.33.05).imageflow` beside the book, in this Mac's time, numbered when that name is taken. */
async function conflictDestination(root: string, now: Date) {
  const name = basename(root).replace(/\.imageflow$/i, '');
  const two = (value: number) => String(value).padStart(2, '0');
  const stamp = now.getFullYear() + '-' + two(now.getMonth() + 1) + '-' + two(now.getDate()) + ' ' + [now.getHours(), now.getMinutes(), now.getSeconds()].map(two).join('.');
  for (let index = 1; ; index++) {
    const candidate = join(dirname(root), name + ' (Conflict ' + stamp + (index > 1 ? ' ' + index : '') + ').imageflow');
    if (!await lstat(candidate).catch(() => undefined)) return candidate;
  }
}

/** Deterministic key for one or more remote tips (oldest first, matching `deriveTips`). */
export const tipsKey = (tips: readonly Pick<CommitHeader, 'commitId'>[]) => tips.map((tip) => tip.commitId).join(',');

/** Combines derived metadata (`assetsMeta`, `originals`, `named`, `proxies`, `mirror`) across multiple competing snapshots. */
function combineDerivedBlobs(blobs: readonly StateBlob[]) {
  const assets: Record<string, AssetFact> = {};
  const originals: StateBlob['originals'] = {};
  const named: NonNullable<StateBlob['named']> = {};
  const proxies: StateBlob['proxies'] = {};
  const mirror: Record<string, MirrorEntry> = {};
  for (const blob of blobs) {
    for (const [id, fact] of Object.entries(blob.assetsMeta.assets)) {
      const existing = assets[id];
      if (!existing) { assets[id] = fact; continue; }
      if (fact.digest === existing.digest) {
        assets[id] = withCaptureOf(fact.verified > existing.verified ? fact : existing, fact.verified > existing.verified ? existing : fact);
      } else if (fact.verified > existing.verified) {
        assets[id] = fact;
      }
    }
    for (const [digest, proxy] of Object.entries(blob.proxies)) {
      if (!proxies[digest]) proxies[digest] = proxy;
    }
    if (blob.mirror) {
      for (const [key, entry] of Object.entries(blob.mirror)) {
        if (!mirror[key] || mirrorWinner(entry, mirror[key]) === 'local') mirror[key] = entry;
      }
    }
  }
  for (const blob of blobs) {
    for (const [id, orig] of Object.entries(blob.originals)) {
      const winningDigest = assets[id]?.digest;
      if (!originals[id] && (!winningDigest || orig.digest === winningDigest)) originals[id] = orig;
    }
    if (blob.named) {
      for (const [id, entry] of Object.entries(blob.named)) {
        if (originals[id]?.digest === entry.digest && (!named[id] || entry.at < named[id].at)) named[id] = entry;
      }
    }
  }
  return { assets, originals, named, proxies, mirror: Object.keys(mirror).length ? mirror : undefined };
}

/**
 * Keep both (ADR 0010, Milestone 1): this Mac's version goes to a sibling package with a new lineage and no sync
 * record, then the book is fast-forwarded to the remote tip, or to the tip the user picks when there are several. Only
 * that choice writes the commit that closes the fork, naming every tip as a parent.
 */
async function keepBoth(context: Context, tips: CommitHeader[], localRevision: string, lastSynced: SyncedCommit | undefined, localLegacyRevision?: string): Promise<SyncOutcome> {
  let target = tips.length === 1 ? tips[0] : undefined;
  if (!target) {
    const chosen = await context.options.chooseTip?.(tips);
    target = tips.find((tip) => tip.commitId === chosen);
    if (!target) return { action: 'diverged', pushed: [], tips, changed: false };
  }
  // Only a version the remote does not hold needs keeping. A book left half-pulled by a pull that was given up holds
  // nothing unique while it is unchanged since: before an abandoned fast-forward this Mac's version was on the remote,
  // and an abandoned Keep Both made its copy before it started. It is pulled again without another copy.
  const { abandoned } = await readSyncState(context.root);
  const halfPulled = !!abandoned?.bookStateRevision && abandoned.bookStateRevision === localRevision;
  const unsynced = !halfPulled && localRevision !== lastSynced?.bookStateRevision &&
    !tips.some((tip) => tip.bookStateRevision === localRevision || (!!localLegacyRevision && tip.bookStateRevision === localLegacyRevision));
  // Everything is downloaded and verified first: a remote still syncing leaves neither a changed book nor a stray copy.
  const { blob: targetBlob, marker } = await stagePull(context, target);
  const conflictCopy = unsynced ? await saveDocumentCopy(context.book, await conflictDestination(context.root, context.options.now?.() ?? new Date()), false) : undefined;
  await checkBookUnchanged(context.root, localRevision, conflictCopy);
  await applyPull(context, conflictCopy ? { ...marker, conflictCopy } : marker);
  const pushed: string[] = [];
  if (tips.length > 1) {
    const synced = (await readSyncState(context.root)).lastSynced!;
    // Carry forward the newest derived mirror across all closed tips so other Macs do not bounce-push after fast-forwarding.
    const tipBlobs = await Promise.all(tips.map((tip) => tip.stateDigest === target.stateDigest
      ? Promise.resolve(targetBlob)
      : fetchState(context.remote, target.bookId, tip.stateDigest, tip, { cached: true }).catch(() => undefined)));
    const combined = combineDerivedBlobs(tipBlobs.filter((b): b is StateBlob => !!b));
    const parsedTargetProject = projectSchema.safeParse(targetBlob.project);
    const mergedMirror = parsedTargetProject.success
      ? snapshotMirror(mirrorKeys(parsedTargetProject.data), context.mirror, combined.mirror)
      : combined.mirror;
    let stateDigest = target.stateDigest;
    if (mergedMirror && JSON.stringify(mergedMirror) !== JSON.stringify(targetBlob.mirror)) {
      if ((await uploadMirror(context.remote, target.bookId, context.root, mergedMirror, context.mirror, context.options.signal)).length) {
        throw new BookChangedDuringSyncError();
      }
      const updatedBlob: StateBlob = { ...targetBlob, mirror: mergedMirror };
      const bytes = encodeStateBlob(updatedBlob);
      stateDigest = sha(bytes);
      const stateKey = contentBlobKey(target.bookId, stateDigest);
      if (!await context.remote.listsBlob(stateKey)) await context.remote.putBlob(stateKey, bytes, { sha256: stateDigest });
      keepState(stateKey, bytes);
    }
    const header = commitHeaderSchema.parse({ ...target, bookStateRevision: marker.bookStateRevision, stateDigest, commitId: randomUUID(), parents: tips.map((tip) => tip.commitId),
      createdAt: (context.options.now?.() ?? new Date()).toISOString() });
    await context.remote.putCommit(header);
    await recordSynced(context.root, { ...synced, commitId: header.commitId, stateDigest });
    pushed.push(header.commitId);
  }
  return { action: 'diverged', pushed, pulled: target.commitId, ...(conflictCopy ? { conflictCopy } : {}), ...(tips.length > 1 ? { tips } : {}), changed: true };
}

function formatTipLabel(iso: string) {
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return 'Other version';
  return 'Version from ' + date.toLocaleString(undefined, { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit', second: '2-digit' });
}

async function loadConflictingTexts(
  remote: SyncRemote,
  bookId: string,
  baseContent: Record<string, string>,
  localContent: Record<string, string>,
  remoteContent: Record<string, string>,
  sources: {
    localFiles?: Record<string, string>;
    inlineBytes?: ReadonlyMap<string, Uint8Array>;
    signal?: AbortSignal;
  },
) {
  const { localFiles, inlineBytes, signal } = sources;
  const readText = async (digest: string, label: string, localPath?: string) => {
    signal?.throwIfAborted();
    if (localPath) {
      const bytes = await readFile(localPath);
      if (sha(bytes) !== digest) throw new BookChangedDuringSyncError();
      return bytes.toString('utf8');
    }
    const inline = inlineBytes?.get(digest);
    if (inline) return Buffer.from(inline).toString('utf8');
    const bytes = await remote.getBlob(contentBlobKey(bookId, digest), { signal });
    if (!bytes || sha(bytes) !== digest) throw new RemoteSyncingError(label);
    return Buffer.from(bytes).toString('utf8');
  };
  const texts: Record<string, { base?: string; local: string; remote: string }> = {};
  for (const path of conflictingTextPaths(baseContent, localContent, remoteContent)) {
    const localText = await readText(localContent[path], 'a text file of this book has not fully arrived yet.', localFiles?.[path]);
    const remoteText = await readText(remoteContent[path], 'a text file of this book has not fully arrived yet.');
    const baseText = baseContent[path]
      ? await readText(baseContent[path], 'an earlier text file of this book has not fully arrived yet.')
      : undefined;
    texts[path] = { ...(baseText !== undefined ? { base: baseText } : {}), local: localText, remote: remoteText };
  }
  return texts;
}

type DivergedMergePlan =
  | { ok: false; reason: string }
  | {
      ok: true;
      base: MergeManifestInput;
      local: MergeManifestInput;
      remote: MergeManifestInput;
      texts: Record<string, { base?: string; local: string; remote: string }>;
      /** True when `local` comes from this Mac's working files on disk; false when comparing two remote tips. */
      localIsDisk: boolean;
      /** Merged Markdown bytes synthesized while folding multiple remote tips, keyed by SHA-256 digest. */
      inlineBytes: Map<string, Uint8Array>;
      /** Derived metadata combined across all remote tips. */
      combinedRemote: ReturnType<typeof combineDerivedBlobs>;
      /** Primary remote tip (newest) for metadata such as `remoteDate` and `coverDigest`. */
      primaryTip: CommitHeader;
      primaryRemoteRevision: string;
      /** Base snapshot blob (if loaded) for fallback derived metadata. */
      baseBlob?: StateBlob;
      /** All remote tip blobs, for `checkPublishable` parent content checks. */
      tipBlobs: StateBlob[];
      localLabel?: string;
      remoteLabel?: string;
    };

/**
 * Plans a 3-way merge across single-tip divergence OR multi-tip remote forks.
 *
 * - Identical-book-state remote tips (e.g. concurrent mirror or photo-fact pushes) collapse with zero conflicts.
 * - Distinct remote tips with a common ancestor are fold-merged via `mergeBookStates`; if clean, local edits
 *   (when any) are merged on top of the unified remote state.
 * - If 2 tips exist and this Mac is at one of them (plus any local edits), merges directly against their LCA.
 * - If 2 remote tips conflict with each other and this Mac has no local edits, exposes their exact conflicts
 *   so the user can resolve them per item instead of blindly picking a timestamp.
 */
async function planDivergedMerge(
  remote: SyncRemote,
  bookId: string,
  commits: readonly CommitHeader[],
  tips: readonly CommitHeader[],
  local: Awaited<ReturnType<typeof captureBookState>>,
  synced: SyncedCommit | undefined,
  signal?: AbortSignal,
): Promise<DivergedMergePlan> {
  const localPortable = portableManifests(local.project, local.photos);
  const localManifest: MergeManifestInput = { project: localPortable.project, photos: localPortable.photos, content: local.contentDigests };

  // Fetch every tip's state blob (deduplicating identical stateDigests).
  const fetchedByDigest = new Map<string, { blob: StateBlob; revision: string }>();
  const tipEntries: { tip: CommitHeader; blob: StateBlob; revision: string }[] = [];
  for (const tip of tips) {
    signal?.throwIfAborted();
    let entry = fetchedByDigest.get(tip.stateDigest);
    if (!entry) {
      try {
        const cached = tips.length > 1 && await remote.listsBlob(contentBlobKey(bookId, tip.stateDigest));
        const { blob, revision } = await fetchStateBytes(remote, bookId, tip.stateDigest, tip, { cached, signal });
        entry = { blob, revision: revision! };
      } catch (error) {
        if (tips.length > 1 && !(error instanceof RemoteSyncingError) && !(error instanceof NewerSyncFormatError) && !signal?.aborted) {
          return { ok: false, reason: error instanceof Error ? error.message : 'A remote version could not be read.' };
        }
        throw error;
      }
      fetchedByDigest.set(tip.stateDigest, entry);
    } else if (entry.revision !== tip.bookStateRevision) {
      // Same stateDigest, but this commit header claims a different bookStateRevision.
      const verified = await verifiedStateRevision(entry.blob, tip, schemas);
      if (!verified) {
        if (tips.length > 1) return { ok: false, reason: 'A snapshot of this book on the remote does not match its commit. The book was not changed.' };
        throw new Error('A snapshot of this book on the remote does not match its commit. The book was not changed.');
      }
    }
    tipEntries.push({ tip, blob: entry.blob, revision: entry.revision });
  }
  const tipBlobs = tipEntries.map((entry) => entry.blob);
  const combinedRemote = combineDerivedBlobs(tipBlobs);
  const primary = tipEntries.at(-1)!;

  // Single-tip divergence: standard 3-way merge against `synced`.
  if (tipEntries.length === 1) {
    if (!synced || !isAncestor(commits, synced.commitId, primary.tip.commitId)) {
      return { ok: false, reason: 'The two versions have no common synced ancestor, so a 3-way merge is not possible. Syncing will save a conflict copy of this Mac\'s book and pull the remote version.' };
    }
    const baseBlob = await fetchState(remote, bookId, synced.stateDigest, undefined, { cached: true });
    const texts = await loadConflictingTexts(remote, bookId, baseBlob.content, local.contentDigests, primary.blob.content, { localFiles: local.files, signal });
    return {
      ok: true,
      base: { project: baseBlob.project, photos: baseBlob.photos, content: baseBlob.content },
      local: localManifest,
      remote: { project: primary.blob.project, photos: primary.blob.photos, content: primary.blob.content },
      texts,
      localIsDisk: true,
      inlineBytes: new Map(),
      combinedRemote,
      primaryTip: primary.tip,
      primaryRemoteRevision: primary.revision,
      baseBlob,
      tipBlobs,
    };
  }

  // Multi-tip fork: deduplicate tips that share the exact same book-state revision (keeping newest of each).
  const byRevision = new Map<string, { tip: CommitHeader; blob: StateBlob; revision: string }>();
  for (const entry of tipEntries) byRevision.set(entry.revision, entry);
  const uniqueTips = [...byRevision.values()];
  const localEdited = !synced || local.revision !== synced.bookStateRevision;
  const syncedIsAncestorOfAny = !!synced && tips.some((tip) => isAncestor(commits, synced.commitId, tip.commitId));

  // Case 1: All remote tips have the exact same book state (e.g. concurrent mirror or photo-fact saves).
  if (uniqueTips.length === 1) {
    const rep = uniqueTips[0];
    if (local.revision === rep.revision) {
      // Zero book-state diff anywhere: base = local = remote -> clean collapse with combined derived metadata.
      const manifest: MergeManifestInput = { project: rep.blob.project, photos: rep.blob.photos, content: rep.blob.content };
      return {
        ok: true,
        base: manifest,
        local: localManifest,
        remote: manifest,
        texts: {},
        localIsDisk: true,
        inlineBytes: new Map(),
        combinedRemote,
        primaryTip: primary.tip,
        primaryRemoteRevision: primary.revision,
        baseBlob: rep.blob,
        tipBlobs,
      };
    }
    if (synced && (syncedIsAncestorOfAny || synced.bookStateRevision === rep.revision)) {
      const baseBlob = await fetchState(remote, bookId, synced.stateDigest, undefined, { cached: true });
      const texts = await loadConflictingTexts(remote, bookId, baseBlob.content, local.contentDigests, rep.blob.content, { localFiles: local.files, signal });
      return {
        ok: true,
        base: { project: baseBlob.project, photos: baseBlob.photos, content: baseBlob.content },
        local: localManifest,
        remote: { project: rep.blob.project, photos: rep.blob.photos, content: rep.blob.content },
        texts,
        localIsDisk: true,
        inlineBytes: new Map(),
        combinedRemote,
        primaryTip: primary.tip,
        primaryRemoteRevision: primary.revision,
        baseBlob,
        tipBlobs,
      };
    }
    return { ok: false, reason: 'The local book and remote versions have no common synced ancestor, so a 3-way merge is not possible.' };
  }

  // Case 2: Exactly 2 distinct remote revisions and this Mac's `synced` commit is one of the tips (possibly with more local edits on top).
  if (uniqueTips.length === 2 && synced) {
    const mineIdx = uniqueTips.findIndex((entry) => entry.tip.commitId === synced.commitId ||
      tipEntries.some((t) => t.revision === entry.revision && t.tip.commitId === synced.commitId));
    if (mineIdx !== -1) {
      const mine = uniqueTips[mineIdx];
      const theirs = uniqueTips[1 - mineIdx];
      const lca = findCommonAncestor(commits, mine.tip.commitId, theirs.tip.commitId);
      if (lca) {
        const baseBlob = await fetchState(remote, bookId, lca.stateDigest, undefined, { cached: true });
        const texts = await loadConflictingTexts(remote, bookId, baseBlob.content, local.contentDigests, theirs.blob.content, { localFiles: local.files, signal });
        return {
          ok: true,
          base: { project: baseBlob.project, photos: baseBlob.photos, content: baseBlob.content },
          local: localManifest,
          remote: { project: theirs.blob.project, photos: theirs.blob.photos, content: theirs.blob.content },
          texts,
          localIsDisk: true,
          inlineBytes: new Map(),
          combinedRemote,
          primaryTip: theirs.tip,
          primaryRemoteRevision: theirs.revision,
          baseBlob,
          tipBlobs,
        };
      }
    }
  }

  // Case 3: Fold-merge the distinct remote tips chronologically against their LCAs.
  const inlineBytes = new Map<string, Uint8Array>();
  let acc: MergeManifestInput = { project: uniqueTips[0].blob.project, photos: uniqueTips[0].blob.photos, content: uniqueTips[0].blob.content };
  let accTipId = uniqueTips[0].tip.commitId;
  for (let i = 1; i < uniqueTips.length; i++) {
    const next = uniqueTips[i];
    const lca = findCommonAncestor(commits, accTipId, next.tip.commitId);
    if (!lca) {
      return { ok: false, reason: 'The competing remote versions have no common ancestor, so a 3-way merge is not possible.' };
    }
    const lcaBlob = await fetchState(remote, bookId, lca.stateDigest, undefined, { cached: true });
    const foldTexts = await loadConflictingTexts(remote, bookId, lcaBlob.content, acc.content, next.blob.content, { inlineBytes, signal });
    const folded = mergeBookStates({
      base: { project: lcaBlob.project, photos: lcaBlob.photos, content: lcaBlob.content },
      local: acc,
      remote: { project: next.blob.project, photos: next.blob.photos, content: next.blob.content },
      texts: foldTexts,
      prefer: 'remote',
    });
    if (!folded.ok) {
      return { ok: false, reason: 'The competing remote versions cannot be merged structurally (' + folded.reason + ').' };
    }
    if (folded.conflicts.length > 0) {
      // If there are 2 conflicting remote tips and no unpushed local edits, expose their exact conflicts to the user.
      if (uniqueTips.length === 2 && !localEdited && syncedIsAncestorOfAny) {
        return {
          ok: true,
          base: { project: lcaBlob.project, photos: lcaBlob.photos, content: lcaBlob.content },
          local: acc,
          remote: { project: next.blob.project, photos: next.blob.photos, content: next.blob.content },
          texts: foldTexts,
          localIsDisk: false,
          inlineBytes,
          combinedRemote,
          primaryTip: next.tip,
          primaryRemoteRevision: next.revision,
          baseBlob: lcaBlob,
          tipBlobs,
          localLabel: formatTipLabel(uniqueTips[0].tip.createdAt),
          remoteLabel: formatTipLabel(next.tip.createdAt),
        };
      }
      return { ok: false, reason: 'The remote has ' + tips.length + ' competing versions with overlapping edits. Choose File → Sync → Sync Now to pick which version to continue with.' };
    }
    const nextContent: Record<string, string> = {};
    for (const [path, entry] of Object.entries(folded.content)) {
      if (entry.source === 'merged') {
        const bytes = Buffer.from(entry.text, 'utf8');
        const digest = sha(bytes);
        nextContent[path] = digest;
        inlineBytes.set(digest, bytes);
      } else {
        nextContent[path] = entry.digest;
      }
    }
    const portable = portableManifests(folded.project, folded.photos);
    acc = { project: portable.project, photos: portable.photos, content: nextContent };
    accTipId = next.tip.commitId;
  }

  // All remote tips folded cleanly into `acc` with zero conflicts!
  const foldedRevision = await computeBookStateRevision({
    project: projectSchema.parse(acc.project),
    photos: photoIndexSchema.parse(acc.photos),
    contentDigests: acc.content,
  });

  if (!localEdited && syncedIsAncestorOfAny) {
    // Local has no unpushed edits: take the cleanly merged remote state `acc` directly.
    return {
      ok: true,
      base: acc,
      local: acc,
      remote: acc,
      texts: {},
      localIsDisk: false,
      inlineBytes,
      combinedRemote,
      primaryTip: primary.tip,
      primaryRemoteRevision: foldedRevision,
      baseBlob: primary.blob,
      tipBlobs,
    };
  }
  if (local.revision === foldedRevision) {
    return {
      ok: true,
      base: acc,
      local: localManifest,
      remote: acc,
      texts: {},
      localIsDisk: true,
      inlineBytes,
      combinedRemote,
      primaryTip: primary.tip,
      primaryRemoteRevision: foldedRevision,
      baseBlob: primary.blob,
      tipBlobs,
    };
  }
  if (synced && syncedIsAncestorOfAny) {
    // Replay/merge local edits on top of the cleanly folded remote state `acc`.
    const baseBlob = await fetchState(remote, bookId, synced.stateDigest, undefined, { cached: true });
    const texts = await loadConflictingTexts(remote, bookId, baseBlob.content, local.contentDigests, acc.content, { localFiles: local.files, inlineBytes, signal });
    return {
      ok: true,
      base: { project: baseBlob.project, photos: baseBlob.photos, content: baseBlob.content },
      local: localManifest,
      remote: acc,
      texts,
      localIsDisk: true,
      inlineBytes,
      combinedRemote,
      primaryTip: primary.tip,
      primaryRemoteRevision: foldedRevision,
      baseBlob,
      tipBlobs,
    };
  }
  return { ok: false, reason: 'The local book and remote versions have no common synced ancestor, so a 3-way merge is not possible.' };
}

export type SyncConflictPreview =
  | { state: 'in-sync' | 'to-fetch' | 'to-send'; canMerge: false; conflicts: [] }
  | { state: 'diverged'; canMerge: true; conflicts: MergeConflict[]; suggestBackup: boolean; remoteDate: string; tipId: string }
  | { state: 'diverged'; canMerge: false; reason: string; conflicts: []; tips?: number }
  | { state: 'arriving' | 'interrupted' | 'needs-update' | 'removed'; canMerge: false; reason: string; conflicts: [] };

/**
 * Inspects whether a syncing book has diverged from the remote and, when a 3-way merge is possible, computes the
 * structured conflicts in memory without changing the book or pushing anything.
 */
export async function previewSyncConflicts({ remote, book, signal }: { remote: SyncRemote; book: OpenProject; signal?: AbortSignal }): Promise<SyncConflictPreview> {
  const root = await realpath(book.folder);
  signal?.throwIfAborted();
  const abortable = abortableRemote(remote, signal);
  const state = await readSyncState(root);
  if (state.pull) return { state: 'interrupted', canMerge: false, reason: 'An earlier sync was interrupted. Sync again to finish it.', conflicts: [] };
  const local = await captureBookState(root);
  const bookId = local.project.bookId;
  if (!bookId) return { state: 'to-send', canMerge: false, conflicts: [] };
  let commits: CommitHeader[];
  try { commits = await remoteCommits(abortable, bookId); }
  catch (error) {
    if (error instanceof NewerSyncFormatError) return { state: 'needs-update', canMerge: false, reason: error.message, conflicts: [] };
    throw error;
  }
  const tombstone = await deletedFromSync(abortable, bookId, commits.length);
  if (tombstone) return { state: 'removed', canMerge: false, reason: 'This book was deleted from sync on another Mac.', conflicts: [] };
  const tips = deriveTips(commits);
  const synced = state.lastSynced;
  const decision = decideSync({ pullInProgress: false, tips, commits, lastSynced: synced, localRevision: local.revision, localLegacyRevision: local.legacyRevision, factsChanged: false });
  if (decision.action === 'in-sync' || decision.action === 'adopt') return { state: 'in-sync', canMerge: false, conflicts: [] };
  if (decision.action === 'push' || decision.action === 'initial-push') return { state: 'to-send', canMerge: false, conflicts: [] };
  if (decision.action === 'fast-forward') return { state: 'to-fetch', canMerge: false, conflicts: [] };
  if (decision.action === 'remote-behind') return { state: 'arriving', canMerge: false, reason: 'The version this Mac last synced is not on the remote yet.', conflicts: [] };
  if (decision.action !== 'diverged') return { state: 'interrupted', canMerge: false, reason: 'The interrupted sync could not be finished.', conflicts: [] };
  const halfPulled = !!state.abandoned?.bookStateRevision && state.abandoned.bookStateRevision === local.revision;
  if (halfPulled) {
    return { state: 'diverged', canMerge: false, reason: 'An earlier sync was abandoned mid-pull. Run Sync Now to finish pulling the remote version.', conflicts: [] };
  }
  const plan = await planDivergedMerge(abortable, bookId, commits, decision.tips, local, synced, signal);
  if (!plan.ok) {
    return {
      state: 'diverged',
      canMerge: false,
      reason: plan.reason,
      conflicts: [],
      ...(decision.tips.length > 1 ? { tips: decision.tips.length } : {}),
    };
  }
  const merged = mergeBookStates({
    base: plan.base,
    local: plan.local,
    remote: plan.remote,
    texts: plan.texts,
    prefer: 'remote',
  });
  if (!merged.ok) {
    return {
      state: 'diverged',
      canMerge: false,
      reason: 'The two versions cannot be merged structurally (' + merged.reason + '). Syncing will save a conflict copy of this Mac\'s book and pull the remote version.',
      conflicts: [],
      ...(decision.tips.length > 1 ? { tips: decision.tips.length } : {}),
    };
  }
  return {
    state: 'diverged',
    canMerge: true,
    conflicts: merged.conflicts,
    suggestBackup: plan.localIsDisk && merged.conflicts.some(isFileConflict),
    remoteDate: plan.primaryTip.createdAt,
    tipId: tipsKey(decision.tips),
  };
}

/**
 * 3-way merge of a diverged book against its last common synced commit (ADR 0010, Milestone 2), supporting both
 * single-tip divergence and multi-tip remote forks: merges non-conflicting files, spreads, boxes, parameters, texts
 * and photos automatically, and combines derived facts/mirrors across all closed tips.
 *
 * - Under `fastForwardOnly` (automatic sync): applies and pushes only when the merge is completely clean (zero real
 *   conflicts); any real collision leaves the book untouched and returns `diverged` with `conflicts`.
 * - Under manual sync (Sync Now): merges all non-conflicting changes, prompts per conflict (or picks remote
 *   provisionally for non-interactive callers), saves a sibling conflict copy when requested, publishes a single merge
 *   commit closing all remote tips (`parents: tips.map(t => t.commitId)`), and applies it via the crash-safe pull path.
 */
async function mergeAndSync(
  context: Context,
  commits: readonly CommitHeader[],
  tips: CommitHeader[],
  local: Awaited<ReturnType<typeof captureBookState>>,
  facts: Record<string, AssetFact>,
  synced: SyncedCommit | undefined,
): Promise<SyncOutcome | undefined> {
  const { root, remote, options } = context;
  const { signal } = options;
  const bookId = local.project.bookId!;
  const plan = await planDivergedMerge(remote, bookId, commits, tips, local, synced, signal);
  if (!plan.ok) return undefined;

  let merged = mergeBookStates({
    base: plan.base,
    local: plan.local,
    remote: plan.remote,
    texts: plan.texts,
    prefer: 'remote',
  });
  if (!merged.ok) return undefined;
  // A merged text larger than a book reads could be taken by no Mac: the versions are kept apart, before anyone is
  // asked which side of a conflict to take.
  const oversized = (result: typeof merged) => result.ok && Object.entries(result.content).some(([path, entry]) =>
    entry.source === 'merged' && Buffer.byteLength(entry.text, 'utf8') > ownedFileLimits[path.startsWith('texts/') ? 'texts' : 'files']);
  if (oversized(merged)) return undefined;

  // Automatic sync never overwrites a real collision or writes a conflict copy.
  if (options.fastForwardOnly && merged.conflicts.length > 0) {
    return { action: 'diverged', pushed: [], tips, conflicts: merged.conflicts, changed: false };
  }

  // Prevent auto-collapse ping-pong: when multiple remote tips appear within seconds of each other and merge cleanly,
  // let the Mac that authored the newest tip collapse the fork first; other Macs defer briefly (15 s) before taking over.
  if (options.fastForwardOnly && tips.length > 1) {
    const newest = tips.at(-1)!;
    if (synced?.commitId !== newest.commitId) {
      const nowMs = (options.now?.() ?? new Date()).getTime();
      const newestMs = Date.parse(newest.createdAt);
      if (!Number.isNaN(newestMs) && nowMs - newestMs < 15_000) {
        return { action: 'deferred', pushed: [], changed: false };
      }
    }
  }

  let keepBackup = plan.localIsDisk && merged.conflicts.length > 0;
  let resolvedByUser = false;
  if (!options.fastForwardOnly && merged.conflicts.length > 0 && options.resolveConflicts) {
    const resolution = await options.resolveConflicts({
      bookTitle: local.project.title,
      remoteDate: plan.primaryTip.createdAt,
      conflicts: merged.conflicts,
      suggestBackup: plan.localIsDisk && merged.conflicts.some(isFileConflict),
      ...(plan.localLabel ? { localLabel: plan.localLabel } : {}),
      ...(plan.remoteLabel ? { remoteLabel: plan.remoteLabel } : {}),
    });
    if (!resolution) {
      return { action: 'diverged', pushed: [], tips, conflicts: merged.conflicts, cancelled: true, changed: false };
    }
    const resolved = mergeBookStates({
      base: plan.base,
      local: plan.local,
      remote: plan.remote,
      texts: plan.texts,
      choices: { defaultSide: resolution.defaultSide ?? 'remote', byId: resolution.byId },
    });
    if (!resolved.ok) return undefined;
    if (oversized(resolved)) throw new Error('Merging the two versions makes a text larger than a book can hold. Nothing was changed.');
    merged = resolved;
    keepBackup = resolution.keepBackup;
    resolvedByUser = true;
  }

  // A text or file the merged book refers to that neither side's content has (one side sent a snapshot while it was
  // missing there): this Mac's copy (when `local` is on disk), or the remote side's / base's copy, goes with it.
  for (const path of missingOwnedContent(merged.project, merged.content)) {
    if (plan.localIsDisk && local.contentDigests[path]) merged.content[path] = { source: 'local', digest: local.contentDigests[path] };
    else if (!plan.localIsDisk && plan.local.content[path]) merged.content[path] = { source: 'local', digest: plan.local.content[path] };
    else if (plan.baseBlob?.content[path]) merged.content[path] = { source: 'base', digest: plan.baseBlob.content[path] };
  }

  // Finalize content digests and inline merged Markdown bytes.
  const contentDigests: Record<string, string> = {};
  const mergedBytesByDigest = new Map<string, Uint8Array>(plan.inlineBytes);
  for (const [path, entry] of Object.entries(merged.content)) {
    if (entry.source === 'merged') {
      const bytes = Buffer.from(entry.text, 'utf8');
      const digest = sha(bytes);
      contentDigests[path] = digest;
      mergedBytesByDigest.set(digest, bytes);
    } else {
      contentDigests[path] = entry.digest;
    }
  }
  const mergedRevision = await computeBookStateRevision({ project: merged.project, photos: merged.photos, contentDigests });
  // Before anything is uploaded or written.
  const parentContents = [...plan.tipBlobs.map((blob) => blob.content), ...(plan.baseBlob ? [plan.baseBlob.content] : [])];
  await checkPublishable({ ...portableManifests(merged.project, merged.photos), content: contentDigests }, mergedRevision, parentContents);

  // Merge derived photo facts, owned originals and names across all remote tips and this Mac.
  const localChanged = changedOriginals(hereDigests(context), synced, hereKeys(context));
  const localMarked = changedProperties(hereProps(context), synced);
  const assets: Record<string, AssetFact> = {};
  for (const id of Object.keys(merged.photos)) {
    const remoteFact = plan.combinedRemote.assets[id];
    const baseFact = plan.baseBlob?.assetsMeta.assets[id];
    if ((localChanged.has(id) || !remoteFact) && facts[id]) {
      assets[id] = withObservedMarks(context, id, facts[id]);
    } else if (remoteFact) {
      const mergedFact = withCaptureOf(remoteFact, facts[id]);
      assets[id] = localMarked.has(id) ? withObservedMarks(context, id, mergedFact) : mergedFact;
    } else if (baseFact) {
      assets[id] = baseFact;
    }
  }

  const now = options.now?.() ?? new Date();
  const originals: StateBlob['originals'] = {};
  const named: NonNullable<StateBlob['named']> = {};
  for (const [id, photo] of Object.entries(merged.photos)) {
    const owned = syncedOriginalPath(photo);
    if (owned === undefined) continue;
    const here = context.here[id];
    if (here?.path !== undefined && here.digest === assets[id]?.digest) {
      originals[id] = { digest: here.digest, ext: extname(owned).toLowerCase() };
    } else if (plan.combinedRemote.originals[id] && (!assets[id] || plan.combinedRemote.originals[id].digest === assets[id].digest)) {
      originals[id] = plan.combinedRemote.originals[id];
    } else if (plan.baseBlob?.originals[id] && (!assets[id] || plan.baseBlob.originals[id].digest === assets[id].digest)) {
      originals[id] = plan.baseBlob.originals[id];
    }
    const earlier = plan.combinedRemote.named[id] ?? plan.baseBlob?.named?.[id];
    if (originals[id] && earlier?.digest === originals[id].digest) {
      named[id] = earlier;
    } else if (originals[id] && here?.path !== undefined && here.digest === originals[id].digest) {
      named[id] = { digest: originals[id].digest, at: now.toISOString(), ...(options.device ? { by: options.device.slice(0, 100) } : {}) };
    }
  }

  // If there is only a single remote tip and the merged state is byte-for-byte identical to it (e.g. every local change
  // lost a conflict to remote) with no local facts/mirrors to push, pull the tip directly without a duplicate commit.
  // When closing multiple remote tips (`tips.length > 1`), always publish one merge commit with all tips as parents.
  const hasFactsToPush = Object.entries(assets).some(([id, fact]) => !plan.combinedRemote.assets[id] ||
    plan.combinedRemote.assets[id].digest !== fact.digest ||
    capturedAhead(fact, plan.combinedRemote.assets[id]) ||
    localMarked.has(id)) ||
    Object.keys(originals).some((id) => !plan.combinedRemote.originals[id]) ||
    mirrorAhead(context.mirror, plan.combinedRemote.mirror, mirrorKeys(merged.project));

  if (tips.length === 1 && mergedRevision === plan.primaryRemoteRevision && !hasFactsToPush) {
    const { marker } = await stagePull(context, plan.primaryTip);
    signal?.throwIfAborted();
    if (!await mayApply(context)) return { action: 'deferred', pushed: [], changed: false };
    const conflictCopy = keepBackup
      ? await saveDocumentCopy(context.book, await conflictDestination(root, now), false)
      : undefined;
    await checkBookUnchanged(root, local.revision, conflictCopy);
    const { wrote } = await applyPull(context, conflictCopy ? { ...marker, conflictCopy } : marker, { label: (pull) => mergeLabel(pull, merged.conflicts) });
    return { action: 'merged', pushed: [], pulled: plan.primaryTip.commitId, ...(merged.conflicts.length ? { conflicts: merged.conflicts } : {}),
      ...(resolvedByUser ? { resolvedByUser: true } : {}), ...(conflictCopy ? { conflictCopy } : {}), changed: wrote };
  }

  // Stage every content blob the merged snapshot needs and upload local/merged content blobs to the remote.
  const staging = await stagingFolder(root, true);
  const stagedDigests = new Set<string>();
  const uploadJobs: (() => Promise<void>)[] = [];
  const downloadJobs: (() => Promise<void>)[] = [];
  for (const [path, entry] of Object.entries(merged.content)) {
    const digest = contentDigests[path];
    if (stagedDigests.has(digest)) continue;
    stagedDigests.add(digest);
    const dest = join(staging, digest);
    const inline = mergedBytesByDigest.get(digest);
    if (entry.source === 'merged' || inline) {
      const bytes = inline!;
      await writeFile(dest, bytes);
      uploadJobs.push(async () => {
        signal?.throwIfAborted();
        const key = contentBlobKey(bookId, digest);
        if (!await remote.listsBlob(key)) await remote.putBlob(key, bytes, { sha256: digest });
      });
    } else if (entry.source === 'local' && plan.localIsDisk && local.files[path]) {
      const bytes = await readFile(local.files[path]);
      if (sha(bytes) !== digest) throw new BookChangedDuringSyncError();
      await writeFile(dest, bytes);
      uploadJobs.push(async () => {
        signal?.throwIfAborted();
        const key = contentBlobKey(bookId, digest);
        if (!await remote.listsBlob(key)) await remote.putBlob(key, bytes, { sha256: digest });
      });
    } else {
      downloadJobs.push(async () => {
        signal?.throwIfAborted();
        if (!await remote.downloadBlob(contentBlobKey(bookId, digest), dest, { signal }) || await fileDigest(dest) !== digest) {
          throw new RemoteSyncingError('a file of this book has not fully arrived yet.');
        }
      });
    }
  }
  await eachAtOnce(downloadJobs, (job) => job());
  await eachAtOnce(uploadJobs, (job) => job());

  // Build proxies map for the merged snapshot (reusing remote/base proxies and uploading any new local previews).
  const proxies: StateBlob['proxies'] = {};
  const localProxyStore = await proxyStore();
  const byDigest = new Map<string, string[]>();
  for (const [id, { digest }] of Object.entries(assets)) byDigest.set(digest, [...(byDigest.get(digest) ?? []), id]);
  let opened: Promise<OpenProject> | undefined;
  const openBook = () => opened ??= currentBook(context);
  const addPreview = async (digest: string, id: string) => {
    signal?.throwIfAborted();
    const carried = plan.combinedRemote.proxies[digest] ?? plan.baseBlob?.proxies[digest];
    if (carried && (await remote.hasBlob(proxyBlobKey(bookId, digest, carried.ext)) || await restoreProxy(remote, bookId, digest, carried))) {
      proxies[digest] = carried;
      return;
    }
    const ahead = options.ahead?.get(aheadKey(bookId, digest));
    if (ahead && await remote.listsBlob(proxyBlobKey(bookId, digest, ahead.ext))) { proxies[digest] = ahead; return; }
    const here = context.here[id];
    if (here?.path !== undefined && here.digest === digest) {
      const book = await openBook();
      const photo = book.photos.get(id);
      if (photo && photo.original === here.path) {
        const path = await photoFile(photo, 'preview');
        const bytes = await readFile(path);
        const ext = extname(path).toLowerCase() === '.png' ? '.png' : '.jpg';
        await localProxyStore?.put(digest, bytes).catch((error) => console.warn('ImageFlow could not keep a sync proxy', error));
        proxies[digest] = await uploadProxy(remote, bookId, digest, bytes, ext);
        return;
      }
    }
    const stored = await localProxyStore?.path(digest);
    if (stored) proxies[digest] = await uploadProxy(remote, bookId, digest, await readFile(stored), extname(stored) === '.png' ? '.png' : '.jpg');
    else if (carried) proxies[digest] = carried;
  };
  await eachAtOnce([...byDigest], async ([digest, ids]) => {
    for (const id of ids) { if (proxies[digest]) break; await addPreview(digest, id); }
  });
  signal?.throwIfAborted();

  // Assemble, stage and upload the merged state blob.
  const mergedPortable = portableManifests(merged.project, merged.photos);
  const mergedMirror = snapshotMirror(mirrorKeys(merged.project), context.mirror, plan.combinedRemote.mirror);
  if (mergedMirror && (await uploadMirror(remote, bookId, root, mergedMirror, context.mirror, signal)).length) throw new BookChangedDuringSyncError();
  const mergedBlob: StateBlob = {
    version: 1,
    project: mergedPortable.project,
    photos: mergedPortable.photos,
    assetsMeta: { version: 1, assets },
    content: contentDigests,
    originals,
    ...(Object.keys(named).length ? { named } : {}),
    proxies,
    ...(mergedMirror ? { mirror: mergedMirror } : {}),
  };
  const mergedBytes = encodeStateBlob(mergedBlob);
  const mergedStateDigest = sha(mergedBytes);
  await writeFile(join(staging, mergedStateDigest), mergedBytes);
  const stateKey = contentBlobKey(bookId, mergedStateDigest);
  const stateListed = await remote.listsBlob(stateKey);
  const together = !stateListed && !!remote.storesWithCommit?.();
  if (!stateListed && !together) {
    await remote.putBlob(stateKey, mergedBytes, { sha256: mergedStateDigest });
    keepState(stateKey, mergedBytes);
  }

  // Fetch proxies this Mac lacks for remote photos now present in the merged book.
  const projectedPhotos = photoIndexSchema.parse(projectManifests(mergedBlob, { project: local.project, photos: local.photos }).photos);
  const here = hereDigests(context);
  const fetchedProxies = await fetchProxies(remote, bookId, await missingProxies(mergedBlob, projectedPhotos, here));
  await storeProxies(fetchedProxies);

  // Reconcile local owned originals with the merged snapshot (reuse renamed bytes, flag replaced stale originals).
  const referenced = new Set(Object.values(local.photos).flatMap((photo) => { const p = packagePath(photo); return p === undefined ? [] : [join(root, p)]; }));
  const staleOriginals: PullMarker['staleOriginals'] = {};
  const localDigests: PullMarker['localDigests'] = {};
  let uploaded: Promise<Set<string>> | undefined;
  const onRemote = async (original: StateBlob['originals'][string]) =>
    (await (uploaded ??= remote.listBook(bookId, 'originals').then((entries) => new Set(entries.map(({ key }) => key))))).has(originalBlobKey(bookId, original.digest, original.ext));
  for (const [id, photo] of Object.entries(projectedPhotos)) {
    const path = syncedOriginalPath(photo);
    const owned = !!path?.startsWith('photos/');
    const original = owned ? mergedBlob.originals[id] : undefined;
    const wanted = owned ? original?.digest ?? mergedBlob.assetsMeta.assets[id]?.digest : undefined;
    const entry = context.here[id];
    const target = path === undefined ? undefined : join(root, path);
    if (path !== undefined && target && wanted && !localChanged.has(id) && !(entry?.path === target && entry.digest === wanted)) {
      const reuse = Object.values(context.here).find((item) => item.digest === wanted && item.path !== undefined && item.path !== target)?.path;
      if (reuse && !referenced.has(target) && await copyBeside(root, path, reuse, wanted)) {
        localDigests[id] = wanted;
        continue;
      }
    }
    if (!entry) continue;
    if (!localChanged.has(id) && path !== undefined && original && original.digest !== entry.digest && entry.path === target && await onRemote(original)) {
      staleOriginals[path] = entry.digest;
      continue;
    }
    if (entry.path !== undefined) localDigests[id] = entry.digest;
  }

  // Made from the book before the merge, this Mac's cover only stands in for a tip without one.
  const { digest: coverDigest } = await uploadCover(context, bookId, plan.primaryTip.coverDigest, mergedRevision);
  const mergeHeader = commitHeaderSchema.parse({
    version: commitHeaderVersion,
    commitId: randomUUID(),
    bookId,
    parents: tips.map((t) => t.commitId),
    bookStateRevision: mergedRevision,
    createdAt: now.toISOString(),
    title: merged.project.title.slice(0, 400),
    stateDigest: mergedStateDigest,
    ...(coverDigest ? { coverDigest } : {}),
  });

  const templates = (content: Record<string, string>) => JSON.stringify(Object.entries(content).filter(([path]) => path.startsWith('template/')).sort());
  const marker: PullMarker = {
    targetCommit: mergeHeader.commitId,
    ...(synced ? { previousCommit: synced.commitId } : {}),
    stateDigest: mergedStateDigest,
    bookStateRevision: mergedRevision,
    templateChanged: templates(local.contentDigests) !== templates(mergedBlob.content),
    staleOriginals,
    keepLocal: [],
    localDigests,
    localKeys: syncedKeys(context, synced, projectedPhotos),
    localProps: syncedProps(context, synced, projectedPhotos, new Set(Object.keys(context.props).filter((id) => !assets[id]))),
  };
  await preflightPull(root, marker);

  // Last moment an automatic sync may defer before publishing the merge commit and applying it locally.
  signal?.throwIfAborted();
  if (!await mayApply(context)) return { action: 'deferred', pushed: [], changed: false };

  const conflictCopy = keepBackup
    ? await saveDocumentCopy(context.book, await conflictDestination(root, now), false)
    : undefined;
  await checkBookUnchanged(root, local.revision, conflictCopy);
  await remote.putCommit(mergeHeader, together ? { state: { key: stateKey, bytes: mergedBytes, sha256: mergedStateDigest }, signal } : { signal });
  keepState(stateKey, mergedBytes);
  const { wrote } = await applyPull(context, conflictCopy ? { ...marker, conflictCopy } : marker, { label: (pull) => mergeLabel(pull, merged.conflicts) });
  return {
    action: 'merged',
    pushed: [mergeHeader.commitId],
    pulled: plan.primaryTip.commitId,
    ...(merged.conflicts.length ? { conflicts: merged.conflicts } : {}),
    ...(resolvedByUser ? { resolvedByUser: true } : {}),
    ...(conflictCopy ? { conflictCopy } : {}),
    changed: wrote,
  };
}

/** Gives a book from before lineage IDs its `bookId` (ADR 0010), the key of its commits on a remote. */
/** Gives a book its lineage ID, with the book held; whether it had none. */
export async function ensureBookId(root: string) {
  const before = { 'project.json': await readFile(join(root, 'project.json')), 'photos.json': await readFile(join(root, 'photos.json')) };
  const project = parseDocument(projectSchema, JSON.parse(before['project.json'].toString('utf8')), 'project.json');
  if (project.bookId) return false;
  const photos = parseDocument(photoIndexSchema, JSON.parse(before['photos.json'].toString('utf8')), 'photos.json');
  const after = { ...before, 'project.json': Buffer.from(JSON.stringify(withBookFormat(parseDocument(projectSchema, { ...project, bookId: randomUUID() }, 'project.json'), photos), null, 2) + '\n') };
  await persistProjectManifests(root, before, after, { origin: 'app', label: 'Prepare sync' });
  return true;
}

/**
 * Makes a copy of a synced book a separate book (`SyncService.copyOfSyncedBook`): a new lineage in project.json, as
 * Duplicate gives a copy, so it never pushes into the history of the book it was copied from. Its sync record is left as
 * it is (it has none here): the book syncs once it is started. Needs the writer lock, held by the open book's session.
 */
export async function newLineage(folder: string) {
  const root = await realpath(folder);
  if (!await holdsProjectLock(root)) throw new Error('Open the book for editing to make it a separate book.');
  const before = { 'project.json': await readFile(join(root, 'project.json')), 'photos.json': await readFile(join(root, 'photos.json')) };
  const project = parseDocument(projectSchema, JSON.parse(before['project.json'].toString('utf8')), 'project.json');
  const photos = parseDocument(photoIndexSchema, JSON.parse(before['photos.json'].toString('utf8')), 'photos.json');
  const bookId = randomUUID();
  const after = { ...before, 'project.json': Buffer.from(JSON.stringify(withBookFormat(parseDocument(projectSchema, { ...project, bookId }, 'project.json'), photos), null, 2) + '\n') };
  await persistProjectManifests(root, before, after, { origin: 'app', label: 'Make separate book' });
  return bookId;
}

/** What a sync did, for the sync log. */
const syncLogged = (outcome: SyncOutcome) => outcome.action + (outcome.pushed.length > 1 ? ' (' + outcome.pushed.length + ' commits)' : '') + (outcome.changed ? ', changed the book' : '');
export function syncBook(options: SyncOptions): Promise<SyncOutcome> {
  return traced('sync', options.book.project.bookId, () => runSync(options), syncLogged);
}
async function runSync(options: SyncOptions): Promise<SyncOutcome> {
  const root = await realpath(options.book.folder);
  if (options.book.readOnly || !await holdsProjectLock(root)) throw new Error('Open the book for editing to sync it.');
  const registered = AssetFacts.registered(root);
  options.signal?.throwIfAborted();
  const remote = abortableRemote(options.remote, options.signal);
  const context: Context = { root, remote, book: options.book, stale: false, options: { ...options, remote }, here: {}, props: {}, mirror: {}, started: performance.now() };
  try {
    const synced = await decideAndSync(context);
    // A push that must not change the book downloads and replaces nothing either.
    if (options.pushOnly || synced.action === 'deferred') return synced;
    // The mirror of linked texts and files this Mac cannot read comes from the snapshot it is at now (ADR 0015). Never
    // fails the sync, which has succeeded by then: the next one takes what this one could not.
    const mirrored = (synced.action === 'diverged' && !synced.pulled) || !await mayApply(context) ? false : await adoptSyncedMirror(root, options.remote, options.signal)
      .catch((error) => { console.warn('ImageFlow could not take the copies of linked texts and files from sync', error); return false; });
    const decided = mirrored ? { ...synced, changed: true } : synced;
    // Older originals a pull kept until their new versions arrived are replaced once they have, whether or not this Mac
    // keeps originals: the book had the file. Never fails the sync, which has succeeded by then.
    // Looked for only when the sync record says one was kept (a digest here other than the snapshot's), so a book that
    // never kept one reads nothing more.
    const replaced = (decided.action === 'diverged' && !decided.pulled) || !await keepsOlderOriginal(root) || !await mayApply(context) ? [] : await fetchOriginals(root, options.remote, undefined, { keptOnly: true })
      .then(({ downloaded }) => downloaded, (error) => { console.warn('ImageFlow could not replace an original that changed on another Mac', error); return [] as string[]; });
    const outcome = replaced.length ? { ...decided, changed: true } : decided;
    // The sync has succeeded; originals kept on this Mac come after it and never fail it.
    if (!options.fetchOriginals || (outcome.action === 'diverged' && !outcome.pulled)) return outcome;
    try {
      const { downloaded, notUploaded } = await fetchOriginals(root, options.remote);
      return { ...outcome, changed: outcome.changed || downloaded.length > 0, originals: { downloaded, ...(notUploaded ? { notUploaded } : {}) } };
    } catch (error) {
      return { ...outcome, originals: { downloaded: [], pending: error instanceof Error ? error.message : String(error) } };
    }
  } finally {
    context.endSync?.();
    // Facts this sync loaded for a book no session holds are written and dropped again.
    if (!registered) await AssetFacts.release(root).catch(() => {});
  }
}

async function decideAndSync(context: Context): Promise<SyncOutcome> {
  const { root, options } = context;
  // An interrupted pull is finished first; it was decided on before anything else changed.
  const interrupted = (await readSyncState(root)).pull;
  const deferred: SyncOutcome = { action: 'deferred', pushed: [], changed: false };
  if (interrupted && !options.pushOnly && !await mayApply(context)) return deferred;
  if (options.pushOnly && (interrupted || !(JSON.parse(await readFile(join(root, 'project.json'), 'utf8')) as { bookId?: unknown }).bookId)) return deferred;
  // One that cannot be finished is given up (`abandonPull`), and the decision below keeps both versions.
  if (interrupted) await finishPull(root, interrupted).catch((error) => console.warn('ImageFlow gave up an interrupted sync', error));
  const assigned = await ensureBookId(root);
  let changed = !!interrupted || assigned;
  context.stale = changed;
  const state = await readSyncState(root);
  if (state.pull) throw new Error('The interrupted sync could not be finished.');
  context.copiedFrom = copySource(state);
  const facts = await refreshFacts(context);
  if (interrupted) await agreePulledMarks(context, facts);
  let local = await captureBookState(root);
  const bookId = local.project.bookId;
  if (!bookId) throw new Error('This book has no lineage ID yet. Make an edit, then sync.');
  context.mirror = await localMirror(root, context.book.cache, local.project);
  // A text or file the book refers to and does not have here is unknown here, not removed: the version this Mac last
  // synced is put back, so it is neither sent as missing nor merged as deleted. A sync that must not change the book
  // waits for one that may.
  const restored = state.lastSynced ? await restoreMissing(context, bookId, state.lastSynced, local) : false;
  if (restored === 'deferred') return { ...deferred, changed };
  if (restored) {
    local = await captureBookState(root);
    changed = context.stale = true;
  }
  // Over a store without a change feed, one listing of the book answers this sync's questions: its commits, the content
  // files and previews a push would ask about, and the originals. It ends with the sync (`syncBook`).
  syncLogBook(bookId);
  syncPhase('local');
  context.endSync = await options.remote.prepareSync?.(bookId);
  const commits = await remoteCommits(options.remote, bookId);
  // A book deleted from sync is never pushed back, nor pulled (ADR 0012, section 4): the Mac that still has it asks.
  // Asked after the commits were listed, so that listing answers it without a request of its own.
  const tombstone = await deletedFromSync(options.remote, bookId, commits.length);
  if (tombstone) throw new BookDeletedError(tombstone);
  const tips = deriveTips(commits);
  const synced = state.lastSynced;
  // A capture time corrected here changes no digest: it is told from the snapshot this Mac last synced (read once).
  // Nor does a linked text or file this Mac read later than that snapshot (ADR 0015): the same snapshot tells.
  const lastBlob = synced && await fetchState(options.remote, bookId, synced.stateDigest, undefined, { cached: true }).catch(() => undefined);
  const factsChanged = !!synced && (factsAhead(hereDigests(context), synced, hereKeys(context), hereProps(context)) ||
    capturesAhead(facts, lastBlob) || (!!lastBlob && mirrorAhead(context.mirror, lastBlob.mirror)));
  const decision = decideSync({ pullInProgress: false, tips, commits, lastSynced: synced, localRevision: local.revision, localLegacyRevision: local.legacyRevision, factsChanged });
  syncPhase('remote');
  // Without changing the book, only a push goes ahead: a pull waits (`deferred`), and a divergence is left as it is.
  if (options.pushOnly && decision.action === 'fast-forward') return deferred;
  if (options.pushOnly && decision.action === 'diverged') return { action: 'diverged', pushed: [], tips: decision.tips, changed };
  switch (decision.action) {
    case 'resume': throw new Error('The interrupted sync could not be finished.');
    case 'remote-behind': throw new RemoteSyncingError('the version this Mac last synced is not on the remote yet.');
    case 'initial-push': {
      const { header } = await push(context, [], undefined, facts, undefined);
      return { action: 'initial-push', pushed: [header.commitId], changed };
    }
    case 'push': {
      // The snapshot this Mac last synced: kept from that sync when the remote still lists it (snapshots are immutable and
      // checked against their digest when read), else read from the remote, once in this sync.
      const base = await fetchListedState(options.remote, bookId, synced!.stateDigest, context.started);
      const { header } = await push(context, [decision.tip.commitId], base, facts, synced, decision.tip.coverDigest);
      return { action: 'push', pushed: [header.commitId], changed };
    }
    case 'in-sync': {
      const blob = await fetchListedState(options.remote, bookId, decision.tip.stateDigest, context.started).catch(() => undefined);
      if (blob) await refetchProxies(context, bookId, blob);
      if (blob) await restoreProxies(context.remote, bookId, blob);
      // Originals here that an older push left out (it found iCloud full) are named now; they upload after the commit.
      // So does a cover made here since that the tip lacks: the library on other Macs shows the book as it is.
      const ahead = blob && (await unnamedOriginals(context, blob) || mirrorAhead(context.mirror, blob.mirror));
      if (blob && (ahead || await coverAhead(context, decision.tip, local.revision))) {
        const pushed = await push(context, [decision.tip.commitId], blob, facts, synced, decision.tip.coverDigest, !ahead);
        if (pushed) return { action: 'push', pushed: [pushed.header.commitId], changed };
      }
      // A photo without a file is compared from here on with what this Mac sees of it now, where it reads the photo
      // for the first time or sees it as the snapshot has it.
      const agreed = Object.entries(context.here).filter(([id, { key, digest }]) => key !== undefined && key !== synced!.localKeys?.[id] &&
        (synced!.localKeys?.[id] === undefined || synced!.photoDigests[id] === digest));
      // Marks are counted from what this Mac shows of a photo the record has none for: here, with nothing ahead, a photo
      // without marks (one with marks would have been pushed), so that removing a mark later counts as a change.
      const first = Object.entries(hereProps(context)).filter(([id]) => synced!.localProps?.[id] === undefined);
      if (agreed.length || first.length) {
        await recordSynced(root, { ...synced!, localKeys: { ...synced!.localKeys, ...Object.fromEntries(agreed.map(([id, { key }]) => [id, key!])) },
          ...(first.length ? { localProps: { ...synced!.localProps, ...Object.fromEntries(first) } } : {}) });
      }
      return { action: 'in-sync', pushed: [], changed };
    }
    case 'adopt': {
      const { blob, revision } = await fetchStateBytes(options.remote, bookId, decision.tip.stateDigest, decision.tip);
      const photoDigests = digestsOf(photoFacts(blob.assetsMeta.assets, local.photos));
      // Without a record of its own, every original here that differs from the snapshot counts as newer.
      // Marks this Mac shows as the snapshot has them count from there. Others are left without an entry, so the photos
      // that have marks here push them once (`changedProperties`), as on a book synced before marks were.
      const localProps = Object.fromEntries(Object.entries(context.props).filter(([id, { provider, digest }]) => photoDigests[id] &&
        digest === sha(Buffer.from(declaredProperties(provider, blob.assetsMeta.assets[id]?.extra)))).map(([id, { digest }]) => [id, digest]));
      const adopted = { commitId: decision.tip.commitId, bookId, bookStateRevision: revision!, stateDigest: decision.tip.stateDigest, photoDigests, localProps };
      const same = Object.entries(context.here).filter(([id, { digest }]) => photoDigests[id] === digest);
      await recordSynced(root, { ...adopted, localDigests: Object.fromEntries(same.filter(([, { path }]) => path !== undefined).map(([id, { digest }]) => [id, digest])),
        localKeys: Object.fromEntries(Object.entries(hereKeys(context)).filter(([id]) => photoDigests[id])) });
      await refetchProxies(context, bookId, blob);
      await restoreProxies(context.remote, bookId, blob);
      // Facts this Mac knows better than the snapshot go back with a commit of the same book state, and so do
      // originals here that it does not name.
      const ahead = factsAhead(hereDigests(context), adopted, hereKeys(context), hereProps(context)) || capturesAhead(facts, blob) || await unnamedOriginals(context, blob) || mirrorAhead(context.mirror, blob.mirror);
      if (ahead || await coverAhead(context, decision.tip, local.revision)) {
        const pushed = await push(context, [decision.tip.commitId], blob, facts, adopted, decision.tip.coverDigest, !ahead);
        if (pushed) return { action: 'adopt', pushed: [pushed.header.commitId], changed };
      }
      return { action: 'adopt', pushed: [], changed };
    }
    case 'fast-forward': {
      let blob: Awaited<ReturnType<typeof pull>>;
      try { blob = await pull(context, decision.tip, local.revision); }
      catch (error) {
        if (error instanceof BookChangedDuringSyncError && options.fastForwardOnly) return { ...deferred, changed };
        throw error;
      }
      if (!blob) return { ...deferred, changed };
      // The book is another state now: a cover offered for an earlier one says nothing about the next cover made here.
      await forgetOfferedCover(root).catch(() => {});
      const now = (await readSyncState(root)).lastSynced!;
      // The merge kept the facts of originals that changed here, and capture times known better here; they go back,
      // never stale ones.
      const merged = await readAssetFacts(root);
      if (factsAhead(hereDigests(context), now, hereKeys(context), hereProps(context)) || capturesAhead(merged, blob) || await unnamedOriginals(context, blob) ||
          // The book is the pulled one now: a text or file it no longer links has no reading to send.
          mirrorAhead(context.mirror, blob.mirror, mirrorKeys(await diskProject(root)))) {
        const { header } = await push(context, [decision.tip.commitId], blob, merged, now, decision.tip.coverDigest);
        return { action: 'fast-forward', pushed: [header.commitId], pulled: decision.tip.commitId, changed: true };
      }
      return { action: 'fast-forward', pushed: [], pulled: decision.tip.commitId, changed: true };
    }
    case 'diverged': {
      const halfPulled = !!state.abandoned?.bookStateRevision && state.abandoned.bookStateRevision === local.revision;
      if (!halfPulled) {
        let merged: SyncOutcome | undefined;
        try { merged = await mergeAndSync(context, commits, decision.tips, local, facts, synced); }
        catch (error) {
          if (error instanceof BookChangedDuringSyncError && options.fastForwardOnly) return { action: 'deferred', pushed: [], changed };
          throw error;
        }
        if (merged) {
          if (merged.changed) await forgetOfferedCover(root).catch(() => {});
          return { ...merged, changed: merged.changed || changed };
        }
      }
      if (options.fastForwardOnly) return { action: 'diverged', pushed: [], tips: decision.tips, changed };
      const outcome = await keepBoth(context, decision.tips, local.revision, synced, local.legacyRevision);
      return { ...outcome, changed: outcome.changed || changed };
    }
  }
  throw new Error('Unknown sync decision.');
}

/** Takes the mirror of the snapshot this Mac last synced, for the linked texts and files it cannot read (`adoptMirror`). */
async function adoptSyncedMirror(root: string, remote: SyncRemote, signal?: AbortSignal) {
  const synced = (await readSyncState(root)).lastSynced;
  if (!synced) return false;
  const bookId = await syncedBookId(root, synced);
  const blob = await fetchState(remote, bookId, synced.stateDigest, undefined, { cached: true });
  syncedMirrors.set(root, { stateDigest: synced.stateDigest, mirror: blob.mirror });
  if (!blob.mirror) return false;
  return adoptMirror(root, remote, bookId, await diskProject(root), blob.mirror, { signal });
}
const diskProject = async (root: string) => projectSchema.parse(JSON.parse(await readFile(join(root, 'project.json'), 'utf8')));
/**
 * What the snapshot each book last synced mirrors, as this process last read it: a look at the book alone, without the
 * remote, then tells a reading made here since (`mirrorEditedSinceSync`). Not kept across launches: the first status
 * read of a book fills it.
 */
const syncedMirrors = new Map<string, { stateDigest: string; mirror: Readonly<Record<string, MirrorEntry>> | undefined }>();
/**
 * Whether this Mac's mirror has a reading, whole in its file, that wins over the snapshot's (`mirrorWinner`): a linked
 * text or file was read here later than any Mac that synced had it. Only a whole one goes up (`localMirror`), so any
 * other would read as ahead for good.
 */
async function mirrorReadingAhead(root: string, project: Project, snapshot: Readonly<Record<string, MirrorEntry>> | undefined) {
  const keys = mirrorKeys(project);
  if (!keys.length) return false;
  const index = await readMirror(root);
  for (const key of keys) if (index.entries[key] && mirrorWinner(index.entries[key], snapshot?.[key]) === 'local' && await mirrored(root, index, key)) return true;
  return false;
}
/**
 * Whether a linked text or file was read here since the book last synced, from the package and what this process knows
 * of that snapshot: an edit of a note in its own app counts as an edit of the book for the push after an idle wait,
 * the push at close and the status (ADR 0015). False where the snapshot was not read yet in this launch.
 */
export async function mirrorEditedSinceSync(root: string): Promise<boolean> {
  try {
    const synced = (await readSyncState(root)).lastSynced;
    const known = syncedMirrors.get(root);
    if (!synced || known?.stateDigest !== synced.stateDigest) return false;
    return await mirrorReadingAhead(root, await diskProject(root), known.mirror);
  } catch { return false; }
}

/**
 * Downloads owned originals that are only proxies on this Mac (all of them, or those of `ids`) from the last synced
 * snapshot, checking each digest, into photos/: before printing, or when asked. Returns the IDs downloaded.
 */
export async function downloadOriginals({ remote, book, ids }: { remote: SyncRemote; book: OpenProject; ids?: readonly string[] }) {
  const root = await realpath(book.folder);
  if (book.readOnly || !await holdsProjectLock(root)) throw new Error('Open the book for editing to download its originals.');
  return (await fetchOriginals(root, remote, ids)).downloaded;
}

/**
 * An original a pull kept because the snapshot replaced it while the new one was not on the remote yet: the sync
 * record names the old digest as what this Mac has (`localDigests`), and the snapshot another.
 */
const keptDigest = (synced: SyncedCommit | undefined, id: string, original: StateBlob['originals'][string]) => {
  const kept = synced?.localDigests?.[id];
  return kept !== undefined && kept !== original.digest ? kept : undefined;
};

/** Whether the sync record names, for some photo, a digest this Mac has other than the snapshot's: a kept older original. */
async function keepsOlderOriginal(root: string) {
  const synced = (await readSyncState(root)).lastSynced;
  return !!synced?.localDigests && Object.entries(synced.localDigests).some(([id, digest]) => synced.photoDigests[id] !== undefined && synced.photoDigests[id] !== digest);
}

/**
 * The owned originals of the last synced snapshot that are not on this Mac, each with whether the remote has it
 * (`uploaded`): a commit names its originals before they upload (`uploadOriginals`), so one the remote lacks is still
 * uploading from another Mac, which is no error. Those photos/ lacks, and those a pull kept at an older version
 * (`replaces`, the digest it has: the new one replaces it once it is there). Any other file at the path is never
 * replaced: it is this Mac's own original, and its fact wins until it syncs.
 */
async function missingOriginals(root: string, remote: SyncRemote, bookId: string, blob: StateBlob, ids?: readonly string[], synced?: SyncedCommit) {
  const photos = photoIndexSchema.parse(JSON.parse(await readFile(join(root, 'photos.json'), 'utf8')));
  const missing: { id: string; path: string; original: StateBlob['originals'][string]; uploaded: boolean; replaces?: string }[] = [];
  for (const [id, original] of Object.entries(blob.originals)) {
    const photo = photos[id];
    const path = photo && syncedOriginalPath(photo);
    if ((ids && !ids.includes(id)) || !path?.startsWith('photos/')) continue;
    if (await lstat(await bookPath(root, path, { checking: true })).catch(() => undefined)) {
      const replaces = keptDigest(synced, id, original);
      if (replaces) missing.push({ id, path, original, uploaded: false, replaces });
      continue;
    }
    missing.push({ id, path, original, uploaded: false });
  }
  if (!missing.length) return missing;
  const there = new Set((await remote.listBook(bookId, 'originals')).map(({ key }) => key));
  return missing.map((entry) => ({ ...entry, uploaded: there.has(originalBlobKey(bookId, entry.original.digest, entry.original.ext)) }));
}

/**
 * The book a synced commit's blobs are stored under: the one its sync record names, whatever project.json says by now
 * (a book that syncs again as a new history gets a new ID there). Records from before the ID was kept fall back to it.
 */
async function syncedBookId(root: string, synced: SyncedCommit) {
  if (synced.bookId) return synced.bookId;
  const { bookId } = JSON.parse(await readFile(join(root, 'project.json'), 'utf8')) as { bookId?: unknown };
  if (typeof bookId !== 'string') throw new Error('This book has no lineage ID yet. Make an edit, then sync.');
  return bookId;
}

/** An original downloaded into the book's root and checked, waiting to go to its place in photos/. */
export type StagedOriginal = { id: string; path: string; staging: string; digest?: string;
  /** The digest of the kept older version this one replaces (`missingOriginals`). */
  replaces?: string };

/**
 * The first half of a download that leaves the book usable: the owned originals photos/ lacks are downloaded a few at a
 * time into `.imageflow-write-*.tmp` files in the book's root (which revision tracking ignores) and checked against their
 * digests, without holding the book. Originals another Mac has not uploaded yet are left for later, and `notUploaded`
 * is told how many. `signal` stops between files; what was downloaded by then is returned, whole. `placeOriginals`
 * then moves them into place while the session holds the book.
 */
export async function stageOriginals({ remote, folder, signal, progress, notUploaded }: { remote: SyncRemote; folder: string; signal?: AbortSignal;
  progress?: (done: number, total: number) => void; notUploaded?: (count: number) => void }): Promise<StagedOriginal[]> {
  const root = await realpath(folder);
  const synced = (await readSyncState(root)).lastSynced;
  if (!synced) return [];
  const bookId = await syncedBookId(root, synced);
  const all = await missingOriginals(root, remote, bookId, await fetchListedState(remote, bookId, synced.stateDigest), undefined, synced);
  const missing = all.filter(({ uploaded }) => uploaded);
  // A kept older version whose new one is not there yet is no original away: the photo has its file.
  let away = all.filter(({ uploaded, replaces }) => !uploaded && !replaces).length;
  const staged: StagedOriginal[] = [];
  progress?.(0, missing.length);
  try {
    // A few at once; one that fails ends the others first, so none is left behind staged.
    await eachAtOnce(missing, async ({ id, path, original, replaces }) => {
      if (signal?.aborted) return 'stop';
      const staging = join(root, '.imageflow-write-' + randomUUID() + '.tmp');
      const downloaded = await remote.downloadBlob(originalBlobKey(bookId, original.digest, original.ext), staging).catch(async (error) => {
        await rm(staging, { force: true });
        throw error;
      });
      // Gone since it was listed: the remote lost it, and the Mac that has it uploads it again.
      if (!downloaded) { away++; return; }
      if (await fileDigest(staging) !== original.digest) {
        await rm(staging, { force: true });
        throw new RemoteSyncingError('an original photo has not fully arrived yet.');
      }
      staged.push({ id, path, staging, digest: original.digest, ...(replaces ? { replaces } : {}) });
      progress?.(staged.length, missing.length);
    });
    notUploaded?.(away);
    return staged;
  } catch (error) {
    await Promise.all(staged.map(({ staging }) => rm(staging, { force: true })));
    throw error;
  }
}

/**
 * The second half: each staged original goes to its path, unless the book has a file there by now (this Mac's own,
 * which wins) or no longer names it. Staged files that are not placed are removed. Returns the photos placed.
 */
export async function placeOriginals(folder: string, staged: readonly StagedOriginal[]) {
  const root = await realpath(folder);
  const photos = photoIndexSchema.parse(JSON.parse(await readFile(join(root, 'photos.json'), 'utf8')));
  const placed: string[] = [];
  const replaced: Record<string, string> = {};
  for (const { id, path, staging, digest, replaces } of staged) {
    try {
      const photo = photos[id];
      if (!photo || packagePath(photo) !== path) continue;
      const target = await bookPath(root, path, { checking: true });
      if (await lstat(target).catch(() => undefined)) {
        // Only the kept older version is replaced, as it still is: a file changed here since is this Mac's own.
        if (!replaces || !digest || await fileDigest(target).catch(() => undefined) !== replaces) continue;
        replaced[id] = digest;
      }
      await rename(staging, await bookPath(root, path));
      placed.push(id);
    } finally { await rm(staging, { force: true }); }
  }
  await recordReplaced(root, replaced);
  return placed;
}

/**
 * Records that kept older originals were replaced by the versions the last synced snapshot names, so they count as what
 * this Mac has, unchanged here, from now on.
 */
async function recordReplaced(root: string, replaced: Record<string, string>) {
  if (!Object.keys(replaced).length) return;
  await updateSyncState(root, (state) => {
    const synced = state.lastSynced;
    if (!synced) return state;
    const localDigests = { ...synced.localDigests };
    for (const [id, digest] of Object.entries(replaced)) if (synced.photoDigests[id] === digest) localDigests[id] = digest;
    return { ...state, lastSynced: { ...synced, localDigests } };
  });
}

/**
 * The owned originals of the last synced snapshot that are not on this Mac, without hashing anything, and those of
 * them that another Mac has not uploaded yet (`notUploaded`).
 */
export async function originalsNotHere(folder: string, remote: SyncRemote, now = new Date()): Promise<{ ids: string[]; notUploaded: string[]; neverUploaded?: NeverUploaded[] }> {
  const root = await realpath(folder);
  const synced = (await readSyncState(root)).lastSynced;
  if (!synced) return { ids: [], notUploaded: [] };
  const bookId = await syncedBookId(root, synced).catch(() => undefined);
  const blob = bookId && await fetchState(remote, bookId, synced.stateDigest, undefined, { cached: true }).catch(() => undefined);
  if (!bookId || !blob) return { ids: [], notUploaded: [] };
  const all = await missingOriginals(root, remote, bookId, blob);
  // A kept older version is here: the photo has its file, which the new one replaces once it is there.
  const missing = all.filter(({ replaces }) => !replaces);
  // Named long ago and still not on the remote: the Mac that had it never uploaded it (it is gone, or never synced
  // again). Also for a kept older version, whose photo then stays on its old file.
  const namedOf = (id: string, digest: string) => (blob.named?.[id]?.digest === digest ? blob.named[id] : undefined);
  const neverUploaded = all.flatMap(({ id, uploaded, original }) => {
    const named = namedOf(id, original.digest);
    return !uploaded && named && now.getTime() - Date.parse(named.at) > neverUploadedAfter ? [{ id, namedAt: named.at, ...(named.by ? { by: named.by } : {}) }] : [];
  });
  return { ids: missing.map(({ id }) => id), notUploaded: missing.filter(({ uploaded }) => !uploaded).map(({ id }) => id), ...(neverUploaded.length ? { neverUploaded } : {}) };
}

/** How long an original a commit named may take to arrive before it counts as never uploaded: a week. */
export const neverUploadedAfter = 7 * 24 * 60 * 60 * 1000;
/** An original a commit named a week or more ago that never arrived on the remote, with the Mac that named it. */
export type NeverUploaded = { id: string; namedAt: string; by?: string };

/** What the status and the asset say about originals that never arrived: from which Mac, when it is known. */
export function neverUploadedText(lost: readonly NeverUploaded[]) {
  const macs = [...new Set(lost.map(({ by }) => by).filter((by): by is string => !!by))];
  const from = macs.length === 1 ? ' from “' + macs[0] + '”' : macs.length ? ' from ' + macs.map((mac) => '“' + mac + '”').join(', ') : ' from the Mac that added ' + (lost.length === 1 ? 'it' : 'them');
  return (lost.length === 1 ? '1 original was' : lost.length + ' originals were') + ' never uploaded' + from + '. Open the book on that Mac to upload ' + (lost.length === 1 ? 'it' : 'them') + '.';
}

/** The owned originals of the last synced snapshot that are not on this Mac, without hashing anything. */
export async function pendingOriginals(folder: string, remote: SyncRemote) {
  return (await originalsNotHere(folder, remote).catch(() => ({ ids: [] as string[] }))).ids;
}

async function fetchOriginals(root: string, remote: SyncRemote, ids?: readonly string[], { keptOnly = false }: { keptOnly?: boolean } = {}) {
  const synced = (await readSyncState(root)).lastSynced;
  if (!synced) return { downloaded: [], notUploaded: 0 };
  const bookId = await syncedBookId(root, synced);
  const blob = await fetchListedState(remote, bookId, synced.stateDigest);
  const downloaded: string[] = [];
  const replaced: Record<string, string> = {};
  let notUploaded = 0;
  // A few at once. One that fails ends the others first; those already in place stay, and are recorded.
  const failed = await eachAtOnce(await missingOriginals(root, remote, bookId, blob, ids, synced), async ({ id, path, original, uploaded, replaces }) => {
    if (keptOnly && !replaces) return;
    // Still uploading from another Mac: downloaded once it has arrived. A kept older version stays until then.
    if (!uploaded) { if (!replaces) notUploaded++; return; }
    const target = await bookPath(root, path);
    // Staged beside its target, so a transport on the same volume can clone it, and removed whatever happens.
    const staging = join(dirname(target), '.imageflow-write-' + randomUUID() + '.tmp');
    try {
      if (!await remote.downloadBlob(originalBlobKey(bookId, original.digest, original.ext), staging)) { if (!replaces) notUploaded++; return; }
      if (await fileDigest(staging) !== original.digest) throw new RemoteSyncingError('an original photo has not fully arrived yet.');
      // Only the kept older version is replaced, as it still is: a file changed here since is this Mac's own.
      if (replaces && await fileDigest(target).catch(() => undefined) !== replaces) return;
      await rename(staging, target);
      if (replaces) replaced[id] = original.digest;
    } finally { await rm(staging, { force: true }); }
    downloaded.push(id);
  }).then(() => undefined, (error: unknown) => ({ error }));
  await recordReplaced(root, replaced);
  if (failed) throw failed.error;
  return { downloaded, notUploaded };
}

/**
 * How many of a book's owned originals are not on this Mac, from its own files alone: owned photos whose file photos/
 * lacks, and those a pull kept at an older version (their new version is elsewhere). For the question Delete from Sync
 * asks; reads photos.json, the sync record and the files' presence, nothing else.
 */
export async function originalsAway(folder: string) {
  const root = await realpath(folder);
  const photos = photoIndexSchema.parse(JSON.parse(await readFile(join(root, 'photos.json'), 'utf8')));
  const kept = await keptOriginals(root);
  let away = 0;
  for (const [id, photo] of Object.entries(photos)) {
    const path = syncedOriginalPath(photo);
    if (!path?.startsWith('photos/')) continue;
    const info = await lstat(await bookPath(root, path, { checking: true })).catch(() => undefined);
    if (!info?.isFile() || kept.has(id)) away++;
  }
  return away;
}

/**
 * An owned original the last synced snapshot names that the remote lacks: still to upload, from its file here (`path`),
 * or, for a copy of a synced book (`copySource`), copied inside the store from that book's key (`from`), with the file
 * here as the fallback where there is one.
 */
export type PendingUpload = { id: string; path?: string; key: string; digest: string; from?: string };

/**
 * What is still to upload of a book (ADR 0012, section 2), derived rather than recorded: the owned originals that the
 * snapshot this Mac last synced names, whose file is here, and that the remote's listing of the book's originals
 * lacks. It survives a restart and a pull or push in between (a later snapshot carries the entry forward), and it
 * repairs an original the remote lost, from any Mac that holds the file. Over a store with a change feed the listing
 * comes from the key index, so this is not a full listing of the book's records.
 */
export async function pendingUploads(folder: string, remote: SyncRemote): Promise<PendingUpload[]> {
  const root = await realpath(folder);
  const state = await readSyncState(root);
  const synced = state.lastSynced;
  if (!synced) return [];
  const bookId = await syncedBookId(root, synced);
  const source = copySource(state);
  // Only the originals the book it was copied from had: a photo added to the copy later is uploaded, never asked for there.
  const fromSource = new Set(source && source.bookId !== bookId ? Object.values(source.originals).map(({ digest, ext }) => digest + ext) : []);
  const copiedFrom = (original: StateBlob['originals'][string]) => (source && fromSource.has(original.digest + original.ext) ? source.bookId : undefined);
  const blob = await fetchListedState(remote, bookId, synced.stateDigest);
  const photos = photoIndexSchema.parse(JSON.parse(await readFile(join(root, 'photos.json'), 'utf8')));
  const named = Object.entries(blob.originals).flatMap(([id, original]) => {
    const photo = photos[id];
    const path = photo && syncedOriginalPath(photo);
    // An older version a pull kept is not the original the snapshot names: another Mac uploads that one.
    if (keptDigest(synced, id, original)) return [];
    return path?.startsWith('photos/') ? [{ id, path, key: originalBlobKey(bookId, original.digest, original.ext), digest: original.digest,
      ...(copiedFrom(original) ? { from: originalBlobKey(copiedFrom(original)!, original.digest, original.ext) } : {}) }] : [];
  });
  if (!named.length) return [];
  const there = new Set((await remote.listBook(bookId, 'originals')).map(({ key }) => key));
  const pending = new Map<string, PendingUpload>();
  for (const { id, path, key, digest, from } of named) {
    if (there.has(key) || pending.has(key)) continue;
    const file = await bookPath(root, path, { checking: true }).catch(() => undefined);
    const here = file && (await lstat(file).catch(() => undefined))?.isFile();
    if (here || from) pending.set(key, { id, ...(here ? { path: file } : {}), key, digest, ...(from ? { from } : {}) });
  }
  return [...pending.values()];
}

/**
 * Whether a book was deleted from sync, given how many commits a listing just found for it (ADR 0012, section 4): its
 * tombstone, or, for a book without commits, its deletion marker. A deletion writes the marker, removes the commits, then
 * writes the tombstone, so a deletion that stopped after its commits still reads as one on every Mac, and a copy without
 * a sync record (a Finder duplicate) never pushes the book back; a marker over a book that still has commits (a deletion
 * that stopped right after it) reads as not deleted. The marker is read only when there are no commits.
 */
export async function deletedFromSync(remote: SyncRemote, bookId: string, commits: number, options?: { fresh?: boolean; listedOnly?: boolean }) {
  if (commits === 0) return remote.deletionMarker(bookId);
  return remote.bookTombstone(bookId, options);
}

/** An upload clone (`uploadClonePrefix`) a store made beside an original. */
const uploadClone = /^\.imageflow-upload-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.tmp$/;

/** Removes the upload clones a crash left in photos/. Only while no upload of the book runs. Never fails. */
async function sweepUploadClones(root: string) {
  try {
    for (const entry of await readdir(join(root, 'photos'), { recursive: true, withFileTypes: true })) {
      if (!entry.isFile() || !uploadClone.test(entry.name)) continue;
      await unlink(join(entry.parentPath, entry.name)).catch(() => {});
    }
  } catch { /* best effort */ }
}

/** The remote a book's background upload uses, with its identity, from the app's sync service at each use. */
export type UploadConnection = { remote: SyncRemote; remoteId: string };
/**
 * How a background upload ended: what went up, what is left, originals that changed here since the commit named them
 * (`changed`; the next sync names their new version), and why it stopped early: the remote is full (`full`, the queue
 * pauses), the book no longer syncs with the remote it was asked about (`elsewhere`: another Apple ID or sync folder,
 * or Stop Syncing), it was cancelled, or the book was deleted from sync (`deleted`).
 */
export type UploadOutcome = { uploaded: number; left: number; changed: number; full?: StoreFullError; stopped?: 'elsewhere' | 'cancelled' | 'deleted' };

/**
 * Uploads a book's pending originals (`pendingUploads`) in the background, after the commit that named them, without
 * the writer lock. For each photo the remote is taken anew from `connect` (the app's sync service) and its identity
 * compared with the one the book syncs with, so an Apple ID change or a changed sync folder never receives another remote's
 * originals. Each file's SHA-256 is checked before the upload and the store checks it while it uploads, so an edit
 * after the commit never puts other bytes under the digest. A full remote stops the queue at the first original that
 * does not fit (`full`), instead of failing each in turn. `progress` gets the originals uploaded of those pending.
 */
export function uploadOriginals(options: Parameters<typeof runUploadOriginals>[0]): Promise<UploadOutcome> {
  return traced('originals', undefined, () => runUploadOriginals(options), (outcome) => outcome.uploaded || outcome.left || outcome.stopped || outcome.full
    // A full remote is why the rest is left: the log says so, as it would for an upload that failed.
    ? outcome.uploaded + ' uploaded, ' + outcome.left + ' left' + (outcome.stopped ? ', ' + outcome.stopped : '') + (outcome.full ? ', ' + describeFailure(outcome.full) : '') : undefined);
}
async function runUploadOriginals({ folder, connect, signal, progress }: { folder: string; connect: () => Promise<UploadConnection>;
  signal?: AbortSignal; progress?: (done: number, total: number) => void }): Promise<UploadOutcome> {
  const root = await realpath(folder);
  /** The remote the book syncs with on this Mac, or undefined when it does not sync (any more) or never synced. */
  const syncsWith = async () => {
    const state = await readSyncState(root);
    return state.enabled !== false && state.lastSynced ? state.remoteId : undefined;
  };
  const expected = await syncsWith();
  const outcome: UploadOutcome = { uploaded: 0, left: 0, changed: 0 };
  if (!expected) return outcome;
  const synced = (await readSyncState(root)).lastSynced;
  const lineage = synced && await syncedBookId(root, synced);
  syncLogBook(lineage || undefined);
  // Fast path: when the last-synced snapshot is cached in memory and names no package-owned originals on this Mac,
  // nothing can be pending, so skip contacting the remote.
  if (synced && lineage) {
    const blob = cachedState(lineage, synced.stateDigest);
    if (blob) {
      const photos = photoIndexSchema.parse(JSON.parse(await readFile(join(root, 'photos.json'), 'utf8')));
      const hasNamed = Object.entries(blob.originals).some(([id, original]) => {
        const photo = photos[id];
        const path = photo && syncedOriginalPath(photo);
        return !keptDigest(synced, id, original) && !!path?.startsWith('photos/');
      });
      if (!hasNamed) return outcome;
    }
  }
  const first = await connect();
  if (first.remoteId !== expected) return { ...outcome, stopped: 'elsewhere' };
  // A book deleted from sync uploads nothing: on iCloud an upload would make its zone again.
  // Over a store without a change feed, one listing of the book answers its commits, its tombstone and what is to upload.
  const end = lineage ? await first.remote.prepareSync?.(lineage) : undefined;
  let pending: PendingUpload[];
  try {
    if (lineage && await deletedFromSync(first.remote, lineage, (await first.remote.listBook(lineage, 'snapshots')).length)) return { ...outcome, stopped: 'deleted' };
    await sweepUploadClones(root);
    pending = await pendingUploads(root, first.remote);
  } finally { end?.(); }
  // Looked at again while the upload runs (at most every 30 s), so a deletion on another Mac stops it soon.
  let looked = Date.now();
  let looking: Promise<boolean> | undefined;
  // Originals of a copy still to copy from the book it was made from, which that book does not have (yet).
  let waiting = 0;
  progress?.(0, pending.length);
  // The first alone, so a remote that is full or another account costs one try; then a few at once, each with the
  // remote taken anew. The first that finds a reason to stop (cancelled, another remote, deleted, full) keeps the others
  // from starting; those already sending finish. `left` is what did not get done.
  let started = 0;
  let done = 0;
  let stop: Pick<UploadOutcome, 'stopped' | 'full'> | undefined;
  const stopWith = (reason: NonNullable<typeof stop>) => { stop ??= reason; return 'stop' as const; };
  const uploadOne = async ({ path, key, digest, from }: PendingUpload) => {
    if (stop) return 'stop';
    if (signal?.aborted) return stopWith({ stopped: 'cancelled' });
    // The remote anew for each photo: the account or sync backend may have changed since the commit, or since the last one.
    const connection = started++ > 0 ? await connect() : first;
    if (connection.remoteId !== expected || await syncsWith() !== expected) return stopWith({ stopped: 'elsewhere' });
    // One look at a time, which every upload waits for, so none starts before a deletion it would have shown.
    if (lineage && Date.now() - looked > 30_000 && !looking) {
      const { remote } = connection;
      looking = Promise.resolve().then(async () => !!(await remote.bookTombstone(lineage, { fresh: true }) || await remote.deletionMarker(lineage).then((marker) => marker && remote.listBook(lineage, 'snapshots')
        .then((commits) => !commits.length)))).finally(() => { looked = Date.now(); looking = undefined; });
    }
    if (looking && await looking) return stopWith({ stopped: 'deleted' });
    try {
      // A copy's original is copied from the book it was copied from, inside the store, without uploading it (#285).
      // Another upload may have found a reason to stop while this one got ready (hashing a large original takes a while).
      if (stop) return 'stop';
      const copied = from !== undefined && await connection.remote.copyBlob(from, key);
      if (!copied) {
        if (path === undefined) {
          // Not here (a Mac that keeps only previews), and the store cannot copy (iCloud): downloaded from the book it was
          // copied from and uploaded again. One that book does not have yet waits for a later sync.
          if (!from || !await reupload(root, connection.remote, from, key, digest, signal)) { waiting++; done++; return; }
        } else {
          if (await fileDigest(path).catch(() => undefined) !== digest) { outcome.changed++; done++; return; }
          if (stop) return 'stop';
          try { await connection.remote.putBlob(key, { file: path }, { sha256: digest, signal }); }
          catch (error) {
            // Changed while it uploaded: the store refused bytes without the digest, and the next sync names the new version.
            if (!signal?.aborted && !(error instanceof BookDeletedError) && !(error instanceof StoreFullError) && await fileDigest(path).catch(() => undefined) !== digest) { outcome.changed++; done++; return; }
            throw error;
          }
        }
      }
    } catch (error) {
      if (signal?.aborted) return stopWith({ stopped: 'cancelled' });
      if (error instanceof BookDeletedError) return stopWith({ stopped: 'deleted' });
      if (error instanceof StoreFullError) return stopWith({ full: error });
      throw error;
    }
    done++;
    outcome.uploaded++;
    progress?.(outcome.uploaded, pending.length);
  };
  await eachAtOnce(pending.slice(0, 1), uploadOne);
  if (!stop) await eachAtOnce(pending.slice(1), uploadOne);
  if (stop) return { ...outcome, left: pending.length - done, ...stop };
  // A copy that has every original its first push took from the book it was made from needs the hint no more: from here
  // on its originals upload as any book's, with no copy request first.
  if (!waiting) await forgetCopySource(root);
  return outcome;
}

/** Drops a copy's hint (`copiedFrom`) once its first push named what it took, and none of those originals is left to copy. */
async function forgetCopySource(root: string) {
  await updateSyncState(root, (state) => {
    if (!state.copiedFrom || !state.lastSynced) return state;
    const { copiedFrom: _, ...rest } = state;
    return rest;
  }).catch(() => {});
}

/**
 * Downloads an original from another book's key into an upload clone in photos/ (`uploadClonePrefix`, which the writer
 * lock leaves alone and a crash leaves for `sweepUploadClones`), checks its digest and uploads it under `key`. False when
 * the other book does not have it.
 */
async function reupload(root: string, remote: SyncRemote, from: string, key: string, digest: string, signal?: AbortSignal) {
  await mkdir(join(root, 'photos'), { recursive: true });
  const staging = join(root, 'photos', uploadClonePrefix + randomUUID() + '.tmp');
  try {
    if (!await remote.downloadBlob(from, staging, { signal })) return false;
    if (await fileDigest(staging) !== digest) return false;
    await remote.putBlob(key, { file: staging }, { sha256: digest, signal });
    return true;
  } finally { await rm(staging, { force: true }); }
}

/**
 * A name for a downloaded book made from its title: what Finder allows, without a leading dot or dash, at most 100 characters,
 * and "Untitled" for one that leaves nothing.
 */
export function downloadName(title: string) {
  const name = title.normalize('NFC').replace(/[\u0000-\u001f\u007f/:\\]/g, '-').replace(/^[\s.-]+/, '').trim().slice(0, 100).trim();
  return name || 'Untitled';
}

/**
 * Download from the library (#283; Open Synced Book in #251): makes a new local book at `destination` from a commit on
 * the remote, for a Mac that has no copy of it yet. Content, the manifests (linked sources unlocated, as on any Mac that
 * has not located them) and the snapshot's facts are written into a staging folder and checked against the commit's
 * revision before the book appears under its name; proxies go to the proxy store, and owned originals stay on the
 * remote until downloaded. The new book records the commit as synced and, with `remoteId`, syncs on this Mac with that
 * remote. A name that is taken (a book, or any file) is refused: nothing that is there is ever replaced. A book deleted
 * from sync is refused (`BookDeletedError`).
 *
 * The book arrives trusted (ADR 0012, section 2): the configured backend lies inside the user's trust boundary, so the
 * book is one of their own. Returns the folder it made.
 */
export async function cloneFromRemote({ remote, tip, destination, remoteId, progress, signal }: { remote: SyncRemote; tip: CommitHeader; destination: string; remoteId?: string;
  /** Told how many of the book's files and previews are here, of how many; previews this Mac already has are not counted. */
  progress?: (done: number, total: number) => void;
  /**
   * Cancels the download: the transfer that runs stops, the staging folder goes and no book is made. Once the book is
   * put under its name it is there and stays; a cancel after that does nothing.
   */
  signal?: AbortSignal }) {
  const parent = await realpath(dirname(destination));
  const folder = join(parent, basename(documentPath(destination)));
  const taken = 'A book named “' + basename(folder) + '” already exists there. Choose another name.';
  // Refused before anything is downloaded; the name is reserved below, in case it is taken meanwhile.
  if (await lstat(folder).catch(() => undefined)) throw new Error(taken);
  signal?.throwIfAborted();
  const tombstone = await remote.bookTombstone(tip.bookId);
  if (tombstone) throw new BookDeletedError(tombstone);
  const { blob, revision } = await fetchStateBytes(remote, tip.bookId, tip.stateDigest, tip, { signal });
  signal?.throwIfAborted();
  // Known before the first file comes down, so the count has its total from the start.
  const projected = projectManifests(blob, {});
  const photos = parseDocument(photoIndexSchema, projected.photos, 'photos.json');
  const project = withBookFormat(parseDocument(projectSchema, projected.project, 'project.json'), photos);
  const previews = await missingProxies(blob, photos, {});
  const total = Object.keys(blob.content).length + previews.length;
  let done = 0;
  const each = () => progress?.(++done, total);
  progress?.(0, total);
  const staging = join(parent, '.imageflow-create-' + randomUUID());
  let reserved = false;
  let facts: Record<string, AssetFact> = {};
  try {
    await mkdir(staging);
    await mkdir(join(staging, 'photos'));
    // Folders are made one file after the other, so two downloads never make the same one; the files then come down
    // a few at once. A failed or cancelled download lets the others end before the staging folder goes, so none of
    // them writes into it afterwards.
    signal?.throwIfAborted();
    const files: [target: string, digest: string][] = [];
    for (const [path, digest] of Object.entries(blob.content)) files.push([await bookPath(staging, path), digest]);
    await eachAtOnce(files, async ([target, digest]) => {
      signal?.throwIfAborted();
      if (!await remote.downloadBlob(contentBlobKey(tip.bookId, digest), target, { signal }) || await fileDigest(target) !== digest) {
        throw new RemoteSyncingError('a file of this book has not fully arrived yet.');
      }
      signal?.throwIfAborted();
      each();
    });
    await writeFile(join(staging, 'project.json'), JSON.stringify(project, null, 2) + '\n', { flag: 'wx' });
    await writeFile(join(staging, 'photos.json'), JSON.stringify(photos, null, 2) + '\n', { flag: 'wx' });
    facts = photoFacts(blob.assetsMeta.assets, photos);
    await AssetFacts.adoptSynced(staging, facts);
    // The linked texts and files of the book as the snapshot mirrors them: this Mac has no original of any yet.
    await adoptMirror(staging, remote, tip.bookId, project, blob.mirror, { signal, always: true });
    await storeProxies(await fetchProxies(remote, tip.bookId, previews, { signal, each }));
    if (await captureBookState(staging).then((state) => state.revision) !== revision) {
      throw new Error('The book on the remote does not match its commit. Nothing was created.');
    }
    signal?.throwIfAborted();
    // Reserve the name exclusively: never replace a book or file that is already there, even an empty package.
    try { await mkdir(folder); reserved = true; }
    catch (error) { throw (error as NodeJS.ErrnoException).code === 'EEXIST' ? new Error(taken, { cause: error }) : error; }
    await rename(staging, folder);
    reserved = false;
  } finally {
    await rm(staging, { recursive: true, force: true });
    if (reserved) await rmdir(folder).catch(() => {});
  }
  await updateSyncState(folder, () => ({ version: 1, ...(remoteId ? { remoteId, enabled: true } : {}),
    lastSynced: { commitId: tip.commitId, bookId: tip.bookId, bookStateRevision: revision!, stateDigest: tip.stateDigest, photoDigests: digestsOf(facts), localDigests: {} } }));
  await trustBook(folder);
  return folder;
}

/**
 * Sync Again (#283), for a book that was deleted from sync on another Mac and is kept here: it becomes a new book on
 * the remote, with a new lineage in project.json (`bookId`) and a fresh history, so the tombstone of the old one stays.
 * Its sync record forgets what it last synced and syncs with `remoteId` from its next sync on. Needs the writer lock,
 * held by the open book's session or taken for a closed one. A pull that was interrupted is finished first; one that
 * could not be finished (the book may be half-pulled) starts nothing (`SyncHalfPulledError`), as for any new history.
 */
export async function newBookHistory(folder: string, remoteId: string) {
  const root = await realpath(folder);
  if (!await holdsProjectLock(root)) throw new Error('Open the book for editing to sync it again.');
  const before = await readSyncState(root);
  if (before.pull) {
    try { await finishPull(root, before.pull); }
    catch (error) { throw new SyncHalfPulledError(error instanceof Error ? error.message : String(error)); }
  }
  const { abandoned } = await readSyncState(root);
  if (abandoned) throw new SyncHalfPulledError(abandoned.error);
  // Older originals a pull kept were waiting for versions that were only in the deleted book: the files here are what
  // the new book has of those photos, so their facts become the files' (the book shows them as files again).
  const kept = await keptOriginals(root);
  // The record first: a crash after it leaves the book with its old lineage and no record of the deleted history, so
  // its next sync finds the deleted book (its marker, as it has no commits) and asks again; Sync Again then finishes.
  await updateSyncState(root, ({ lastSynced: _, pull: __, abandoned: ___, ...state }) => ({ ...state, remoteId, enabled: true }));
  if (kept.size) {
    const facts = await readAssetFacts(root);
    await AssetFacts.adoptSynced(root, Object.fromEntries(Object.entries(facts).filter(([id]) => !kept.has(id))));
  }
  const manifests = { 'project.json': await readFile(join(root, 'project.json')), 'photos.json': await readFile(join(root, 'photos.json')) };
  const project = parseDocument(projectSchema, JSON.parse(manifests['project.json'].toString('utf8')), 'project.json');
  const photos = parseDocument(photoIndexSchema, JSON.parse(manifests['photos.json'].toString('utf8')), 'photos.json');
  const bookId = randomUUID();
  const after = { ...manifests, 'project.json': Buffer.from(JSON.stringify(withBookFormat(parseDocument(projectSchema, { ...project, bookId }, 'project.json'), photos), null, 2) + '\n') };
  await persistProjectManifests(root, manifests, after, { origin: 'app', label: 'Sync again' });
  return { bookId, reverted: kept.size };
}

/**
 * A book's sync status without changing anything (#251), for the status bar: what Sync would do now, from the remote's
 * tips, this Mac's sync record and the book's revision. Photo facts are left out (a fact this Mac knows better is
 * pushed by the next sync, but does not count as ahead here), and so is anything a sync would find still arriving.
 */
export function describeSync(folder: string, remote: SyncRemote): Promise<SyncStatus> {
  return traced('status', undefined, () => readSyncStatus(folder, remote), (status) => status.state);
}
async function readSyncStatus(folder: string, remote: SyncRemote): Promise<SyncStatus> {
  try {
    const root = await realpath(folder);
    const state = await readSyncState(root);
    const away = await originalsNotHere(root, remote).catch(() => ({ ids: [], notUploaded: [] as string[], neverUploaded: undefined }));
    const base = { pendingOriginals: away.ids.length, ...(away.notUploaded.length ? { notUploaded: away.notUploaded.length } : {}),
      ...(away.neverUploaded?.length ? { neverUploaded: neverUploadedText(away.neverUploaded) } : {}) };
    // A pull given up stays the status until a sync succeeds: the book may be half-pulled.
    if (state.abandoned) return { ...base, state: 'abandoned', detail: state.abandoned.error };
    const local = await captureBookState(root);
    const bookId = local.project.bookId;
    syncLogBook(bookId);
    if (!bookId) return { ...base, state: 'ahead' };
    const commits = await remoteCommits(remote, bookId);
    // Deleted from sync on another Mac: the book asks to be kept here only or synced again, and pushes nothing. As cheap
    // as the listing of commits: the marker is read only for a book without commits, and the tombstone of one with
    // commits only where a listing answers it (see `deletedFromSync`).
    if (await deletedFromSync(remote, bookId, commits.length, { listedOnly: true })) return { state: 'removed', pendingOriginals: 0 };
    const tips = deriveTips(commits);
    const decision = decideSync({ pullInProgress: !!state.pull, tips, commits, lastSynced: state.lastSynced, localRevision: local.revision, localLegacyRevision: local.legacyRevision, factsChanged: false });
    const states: Record<SyncDecision['action'], SyncStatus['state']> = { 'resume': 'behind', 'remote-behind': 'remote-syncing', 'initial-push': 'ahead',
      'push': 'ahead', 'in-sync': 'in-sync', 'adopt': 'in-sync', 'fast-forward': 'behind', 'diverged': 'diverged' };
    const synced = state.lastSynced;
    // A linked text or file read here later than the snapshot has it goes up as an edit does (ADR 0015), so it counts
    // as ahead: an edit of a note in its own app then reaches the other Macs by itself. Told from mirror.json as the
    // last load of the book left it, and the snapshot this Mac last synced, which is kept from then.
    if (decision.action === 'in-sync' && synced) {
      const last = mirrorKeys(local.project).length ? await fetchState(remote, bookId, synced.stateDigest, undefined, { cached: true }).catch(() => undefined) : undefined;
      if (last) syncedMirrors.set(root, { stateDigest: synced.stateDigest, mirror: last.mirror });
      if (last && await mirrorReadingAhead(root, local.project, last.mirror)) return { ...base, state: 'ahead', ...(tips.length === 1 ? { tipId: tips[0].commitId } : {}), remote: 'same' };
    }
    const remoteState = !synced || state.pull || decision.action === 'remote-behind' ? undefined
      : tips.length > 1 ? 'forked' as const : tips[0]?.commitId === synced.commitId ? 'same' as const : 'moved' as const;
    return { ...base, state: states[decision.action], ...(decision.action === 'diverged' ? { tips: decision.tips.length } : {}),
      // Deterministic key for the remote's current tip(s), whatever the state: holds until the remote moves.
      ...(tips.length > 0 ? { tipId: tipsKey(tips) } : {}),
      ...(remoteState ? { remote: remoteState } : {}) };
  } catch (error) {
    if (error instanceof NewerSyncFormatError) return { state: 'newer', detail: error.message, pendingOriginals: 0 };
    if (error instanceof StoreAccessError) return unavailableStatus(error.message, error.reason);
    return { state: 'unavailable', detail: error instanceof Error ? error.message : String(error), pendingOriginals: 0 };
  }
}

/**
 * The status of a remote that cannot be used. A sign-in failure (`sign-in`, such as being signed out of iCloud) and
 * unusable sync settings (`settings`) are fixed in Settings → Sync, so the status bar points there; a clock that is off
 * and a remote out of reach only say why.
 */
export function unavailableStatus(detail: string, access?: StoreAccessReason): SyncStatus {
  return { state: 'unavailable', detail, pendingOriginals: 0, ...(access === 'sign-in' ? { signIn: true as const } : access === 'settings' ? { checkSettings: true as const } : {}) };
}

/**
 * The status after an edit here, without reading the remote (#251): the remote as `previous` last saw it, against
 * the book's revision now. Statuses that depend on the remote alone stay as they were.
 */
export async function describeLocalChange(folder: string, previous: SyncStatus): Promise<SyncStatus> {
  if (!previous.remote) return previous;
  const state = await readSyncState(folder);
  if (!state.lastSynced || state.abandoned || state.pull) return previous;
  const edited = await captureBookStateRevision(folder) !== state.lastSynced.bookStateRevision;
  // A linked text or file read here since goes up without ever making the book diverge (ADR 0015).
  const next: SyncStatus['state'] = previous.remote === 'forked' ? 'diverged' : previous.remote === 'moved' ? (edited ? 'diverged' : 'behind')
    : edited || await mirrorEditedSinceSync(folder) ? 'ahead' : 'in-sync';
  const { tips: _, ...rest } = previous;
  return { ...rest, state: next, ...(next === 'diverged' && previous.tips ? { tips: previous.tips } : {}) };
}
