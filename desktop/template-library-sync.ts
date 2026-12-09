import { createHash, randomUUID } from 'node:crypto';
import { createReadStream } from 'node:fs';
import { mkdir, mkdtemp, readFile, rename, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { dirname, join } from 'node:path';
import { z } from 'zod';
import { canonicalJson } from '../src/canonical-json';
import { currentTemplateLibraryOperations, encodeTemplateLibraryOperation, readTemplateLibraryOperation,
  templateLibraryArchiveKey, templateLibraryIdSchema, templateLibraryOperationKey, templateLibraryOperationSchema,
  templateLibraryOperationsPrefix, templateLibrarySyncVersion } from '../src/template-library-sync';
import type { TemplateLibraryOperation, TemplateLibraryOperationEntry } from '../src/template-library-sync';
import { extractTemplateArchive } from './template-archive';
import { templateHash } from './template-library';
import type { ImportPlan, TemplateLibrary } from './template-library';
import type { SyncStore } from './sync-store';

/** What a Mac last reconciled for one remote: an imported template's source hash, or its removal. */
const syncedStateSchema = z.union([
  z.object({ hash: z.string().regex(/^[a-f0-9]{64}$/), revision: z.number().int().positive() }).strict(),
  z.object({ deleted: z.literal(true), revision: z.number().int().positive() }).strict(),
]);
type SyncedState = z.infer<typeof syncedStateSchema>;
const syncStateSchema = z.object({
  version: z.literal(templateLibrarySyncVersion),
  remotes: z.record(z.uuid(), z.record(templateLibraryIdSchema, syncedStateSchema)),
  /** The remote this Mac last reconciled with. Another one needs an explicit backend choice, as for books. */
  lastRemoteId: z.uuid().optional(),
}).strict();
type SyncState = z.infer<typeof syncStateSchema>;
type LocalState = { hash: string } | { deleted: true } | undefined;
type RemoteState = TemplateLibraryOperationEntry | undefined;

export type TemplateLibrarySyncOptions = {
  library: TemplateLibrary;
  store: SyncStore;
  remoteId: string;
  /** App-local, per-remote reconciliation state; not itself synced. */
  stateFile: string;
  /** Parent for short-lived archives and unpacked sources. Defaults to the system temporary folder. */
  scratchFolder?: string;
  signal?: AbortSignal;
  /** Rechecks the backend/account immediately before a write, as StoreRemote does for a book commit on iCloud. */
  beforeWrite?: () => Promise<void>;
  /** Set only by an explicit backend choice, never by an account-change notification or automatic reconnect. */
  adoptRemote?: boolean;
  /** Observes a validated remote import. Network trust is deliberately per Mac and is neither synced nor granted here. */
  review?: (plan: ImportPlan) => Promise<void>;
  /** A remote change was committed locally; previews are regenerated or invalidated by the app, not synced. */
  applied?: (id: string, kind: 'imported' | 'removed', hash: string) => void;
};

export class TemplateLibraryRemoteChangedError extends Error {
  readonly code = 'TEMPLATE_SYNC_REMOTE_CHANGED';
  constructor() {
    super('The template library last synced with another iCloud account or sync folder. Choose the backend again in Settings → Sync to sync this Mac’s library with it. Nothing was uploaded or changed.');
    this.name = 'TemplateLibraryRemoteChangedError';
  }
}

export type TemplateLibrarySyncResult = { uploaded: number; imported: number; removed: number };

const stateHash = (state: LocalState) => state && 'hash' in state ? state.hash : undefined;
// The local library has only present-or-absent states; a baseline tombstone and no local entry are the same state.
const sameState = (a: LocalState, b: LocalState) => stateHash(a) === stateHash(b);
const localStateOf = (entry: RemoteState): LocalState => {
  if (!entry) return undefined;
  return 'deleted' in entry.operation.state ? { deleted: true } : { hash: entry.operation.state.hash };
};
const operationState = (state: Exclude<LocalState, undefined>, archive?: string): TemplateLibraryOperation['state'] =>
  'deleted' in state ? { deleted: true } : { hash: state.hash, archive: archive! };
const syncedStateOf = (entry: TemplateLibraryOperationEntry): SyncedState => 'deleted' in entry.operation.state
  ? { deleted: true, revision: entry.operation.revision } : { hash: entry.operation.state.hash, revision: entry.operation.revision };

async function fileSha(file: string) {
  const hash = createHash('sha256');
  for await (const chunk of createReadStream(file)) hash.update(chunk as Buffer);
  return hash.digest('hex');
}

async function readState(file: string): Promise<SyncState> {
  let saved: unknown;
  try { saved = JSON.parse(await readFile(file, 'utf8')); }
  catch (error) {
    if ((error as NodeJS.ErrnoException).code === 'ENOENT') return { version: templateLibrarySyncVersion, remotes: {} };
    throw new Error('ImageFlow could not read its template-library sync state. The library was not changed.', { cause: error });
  }
  const parsed = syncStateSchema.safeParse(saved);
  if (!parsed.success) throw new Error('ImageFlow could not read its template-library sync state. The library was not changed.');
  return parsed.data;
}

async function writeState(file: string, state: SyncState) {
  await mkdir(dirname(file), { recursive: true });
  const partial = file + '.' + randomUUID() + '.tmp';
  try {
    await writeFile(partial, canonicalJson(state) + '\n');
    await rename(partial, file);
  } finally { await rm(partial, { force: true }); }
}

const operationKeyPattern = /^templates\/operations\/([a-zA-Z0-9][a-zA-Z0-9_-]{0,127})\/([1-9][0-9]*)-([0-9a-fA-F-]{36})\.json$/;

/** Lists first and reads only each template's winning operation, not its whole immutable history. */
async function readRemote(store: SyncStore, signal?: AbortSignal) {
  const listed = (await store.list(templateLibraryOperationsPrefix)).flatMap((entry) => {
    const match = operationKeyPattern.exec(entry.key);
    if (!match) return [];
    const revision = Number(match[2]);
    if (!Number.isSafeInteger(revision)) return [];
    const operationId = match[3];
    return [{ ...entry, operation: { operationId, templateId: match[1], revision } as TemplateLibraryOperation }];
  });
  // Only the key is known at this point; currentTemplateLibraryOperations needs just the ID and listing time to choose.
  const winners = currentTemplateLibraryOperations(listed);
  const current = new Map<string, TemplateLibraryOperationEntry>();
  for (const [id, listedWinner] of winners) {
    signal?.throwIfAborted();
    const bytes = await store.get(listedWinner.key, { signal });
    if (!bytes) continue;
    let raw: unknown;
    try { raw = JSON.parse(new TextDecoder().decode(bytes)); }
    catch (error) { throw new Error('The synced template “' + id + '” has a damaged sync record. It was not changed on this Mac.', { cause: error }); }
    const operation = readTemplateLibraryOperation(raw);
    if (!operation || templateLibraryOperationKey(operation.templateId, operation.operationId, operation.revision) !== listedWinner.key) {
      throw new Error('The synced template “' + id + '” has a damaged sync record. It was not changed on this Mac.');
    }
    current.set(id, { key: listedWinner.key, size: listedWinner.size, lastModified: listedWinner.lastModified, operation });
  }
  return current;
}

/**
 * Reconciles the imported library with one remote. A local state is compared with this Mac's baseline for the remote,
 * so a new, empty Mac downloads rather than deletes, while a removal made here uploads a tombstone. Concurrent changes
 * on two Macs are ordered by the store's modification time; the losing Mac takes the winner at its next reconciliation.
 */
export async function syncTemplateLibrary(options: TemplateLibrarySyncOptions): Promise<TemplateLibrarySyncResult> {
  const { library, store, remoteId, stateFile, signal } = options;
  signal?.throwIfAborted();
  const saved = await readState(stateFile);
  if (saved.lastRemoteId && saved.lastRemoteId !== remoteId && !options.adoptRemote) throw new TemplateLibraryRemoteChangedError();
  const baseline: Record<string, SyncedState | undefined> = { ...saved.remotes[remoteId] };
  const initialEntries = (await library.list()).filter((entry) => entry.source === 'imported');
  const initial = new Map(initialEntries.map((entry) => [entry.id, entry]));
  const remote = await readRemote(store, signal);
  const scratch = await mkdtemp(join(options.scratchFolder ?? tmpdir(), 'imageflow-template-sync-'));
  const result: TemplateLibrarySyncResult = { uploaded: 0, imported: 0, removed: 0 };
  try {
    const ids = new Set([...Object.keys(baseline), ...initial.keys(), ...remote.keys()]);
    for (const id of ids) {
      signal?.throwIfAborted();
      const local: LocalState = initial.has(id) ? { hash: initial.get(id)!.hash } : undefined;
      const before = baseline[id];
      // A remote operation deleted out of band is repaired by a Mac that still has the entry it last synced.
      const repair = !remote.has(id) && !!before && 'hash' in before && local?.hash === before.hash;
      if ((sameState(local, before) && !repair) || sameState(local, localStateOf(remote.get(id)))) continue;

      const operationId = randomUUID();
      // A local edit is based on what this Mac had actually reconciled, not on a newer remote state it has not taken.
      // With no baseline, revision 1 makes a pre-existing local entry concurrent with (never a successor of) the remote.
      const revision = (before?.revision ?? 0) + 1;
      const key = templateLibraryOperationKey(id, operationId, revision);
      let state: TemplateLibraryOperation['state'];
      if (!local) state = { deleted: true };
      else {
        const archive = join(scratch, operationId + '.imageflow-template');
        await library.exportImported(id, archive, local.hash);
        const archiveDigest = await fileSha(archive);
        await options.beforeWrite?.();
        await store.putIfAbsent(templateLibraryArchiveKey(archiveDigest), { file: archive }, { sha256: archiveDigest, signal });
        state = operationState(local, archiveDigest);
      }
      const operation = templateLibraryOperationSchema.parse({ version: templateLibrarySyncVersion, operationId, templateId: id, revision, state });
      await options.beforeWrite?.();
      await store.putIfAbsent(key, encodeTemplateLibraryOperation(operation), { signal });
      const stored = await store.head(key);
      if (!stored) throw new Error('The synced template “' + id + '” did not arrive in sync. Sync again.');
      const candidate = { key, ...stored, operation };
      const previous = remote.get(id);
      // A first-sync/offline operation may be concurrent with, or older than, the current remote winner. Uploading it
      // preserves the history but does not make it win locally merely because it was the object most recently written.
      remote.set(id, currentTemplateLibraryOperations(previous ? [previous, candidate] : [candidate]).get(id)!);
      result.uploaded++;
    }

    const nextBaseline: Record<string, SyncedState> = {};
    for (const [id, winner] of remote) {
      signal?.throwIfAborted();
      const desired = localStateOf(winner)!;
      const beforeApply = new Map((await library.list()).filter((entry) => entry.source === 'imported').map((entry) => [entry.id, entry.hash]));
      const current: LocalState = beforeApply.has(id) ? { hash: beforeApply.get(id)! } : undefined;
      // An import or removal made on this Mac while archives uploaded is a newer local intent. Leave it for the next
      // pass rather than overwriting it with the remote winner this pass started with.
      const initialNow: LocalState = initial.has(id) ? { hash: initial.get(id)!.hash } : undefined;
      if (!sameState(current, initialNow)) {
        // The local edit that won the race was based on the previous baseline, not on the remote state it never took.
        if (baseline[id]) nextBaseline[id] = baseline[id]!;
        continue;
      }
      if ('deleted' in desired) {
        if (current) {
          const outcome = await library.removeImported(id, stateHash(current)!);
          if (outcome === 'conflict') { // A local replacement won while the tombstone was being applied.
            if (baseline[id]) nextBaseline[id] = baseline[id]!;
            continue;
          }
          if (outcome === 'removed') {
            result.removed++;
            options.applied?.(id, 'removed', stateHash(current)!);
          }
        }
        nextBaseline[id] = syncedStateOf(winner);
        continue;
      }
      if (stateHash(current) === desired.hash) {
        nextBaseline[id] = syncedStateOf(winner);
        continue;
      }

      const winningState = winner.operation.state;
      if ('deleted' in winningState) throw new Error('Unreachable template sync state.');
      const archive = join(scratch, 'download-' + winner.operation.operationId + '.imageflow-template');
      if (!await store.download(templateLibraryArchiveKey(winningState.archive), archive, { signal })) {
        throw new Error('The synced template “' + id + '” is still uploading. Sync again to finish downloading it.');
      }
      if (await fileSha(archive) !== winningState.archive) throw new Error('The downloaded archive of “' + id + '” does not match its sync record.');
      const source = join(scratch, 'source-' + winner.operation.operationId);
      await extractTemplateArchive(archive, source);
      if (await templateHash(source) !== winningState.hash) throw new Error('The downloaded template “' + id + '” does not match its sync record.');
      const planned = await library.plan(source);
      if (planned.info.id !== id || planned.hash !== winningState.hash) throw new Error('The downloaded template “' + id + '” declares a different template. It was not imported.');
      const imported = await library.import(source, async () => true, async (plan) => {
        // Replanning after a raced local import must not let this older remote intent replace it. The library rechecks
        // the plan inside its write queue, so accepting only the state observed before the download is conditional.
        const currentHash = plan.current?.source === 'imported' ? plan.current.hash : undefined;
        if (plan.info.id !== id || plan.hash !== winningState.hash || currentHash !== stateHash(current)) return false;
        await options.review?.(plan);
        return true;
      });
      if (imported.status === 'cancelled') { // A local edit won; its change notification schedules another pass.
        if (baseline[id]) nextBaseline[id] = baseline[id]!;
        continue;
      }
      if (!['imported', 'replaced', 'unchanged'].includes(imported.status)) {
        throw new Error('The synced template “' + id + '” could not be imported. ' + (imported.message ?? imported.status));
      }
      if (imported.status !== 'unchanged') {
        result.imported++;
        options.applied?.(id, 'imported', winningState.hash);
      }
      nextBaseline[id] = syncedStateOf(winner);
    }

    saved.remotes[remoteId] = nextBaseline;
    saved.lastRemoteId = remoteId;
    // Do not commit an old backend's baseline after Settings moved to another one. A race during the write itself is
    // covered by the controller's generation check before it consumes adoption permission or reports success.
    signal?.throwIfAborted();
    await writeState(stateFile, saved);
    signal?.throwIfAborted();
    return result;
  } finally { await rm(scratch, { recursive: true, force: true }); }
}
