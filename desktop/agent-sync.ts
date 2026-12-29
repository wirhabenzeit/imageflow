import type { SyncStatus, SyncView } from '../src/desktop';
import type { SyncConflictPreview, SyncOptions, SyncOutcome } from './sync-engine';
import type { agentSyncStates } from '../src/mcp-results';
import { formatMergeConflicts } from '../src/sync-merge';
import type { MergeConflict, MergeConflictKind, MergeSide } from '../src/sync-merge';
import { AuthoringError } from './authoring-service';

/**
 * A book's sync between Macs as agents see it (API-025), apart from Electron so it can be tested: the compact state
 * `list_books` and `inspect_book` report, and what an agent's write does about a book that is behind.
 *
 * The states follow the app's own words (the status bar and the Sync window): `in-sync` "In sync", `to-fetch` "Changes
 * to fetch", `to-send` "Changes to send", `diverged` "Changed on two Macs", `arriving` "Still arriving", `interrupted`
 * "Sync stopped", `needs-update` "Needs an update" (or "Needs ImageFlow 1.2" on a Mac that cannot run it), `unavailable`
 * "Cannot sync now", `removed` "Removed on another Mac"; `syncing` while a sync runs, `unknown` before the status was
 * first read.
 */
export type AgentSyncStateName = typeof agentSyncStates[number];
export type AgentSyncConflict = {
  id: string;
  kind: MergeConflictKind;
  location: string;
  label: string;
  localSummary: string;
  remoteSummary: string;
  winner: MergeSide;
};
export type AgentSyncState = {
  state: AgentSyncStateName;
  /** Sync automatically is on: the book takes and sends changes by itself. */
  automatic: boolean;
  /** When the remote was last read for this status. */
  checked?: string;
  /** When this window last took changes from another Mac, and last sent its own. */
  lastPull?: string; lastPush?: string;
  /** Why the remote cannot be read (`unavailable`), a summary of conflicting edits (`diverged`), or why the book no longer syncs here (`needs-update`). */
  detail?: string;
  /** Structured conflicting edits when `state` is `diverged` and known from the last sync attempt. */
  conflicts?: AgentSyncConflict[];
};

export function toAgentConflict(conflict: MergeConflict, winner: MergeSide = conflict.winner): AgentSyncConflict {
  const { id, kind, location, label, localSummary, remoteSummary } = conflict;
  return { id, kind, location, label, localSummary, remoteSummary, winner };
}

const names: Record<SyncStatus['state'], AgentSyncStateName> = {
  'in-sync': 'in-sync', ahead: 'to-send', behind: 'to-fetch', diverged: 'diverged', 'remote-syncing': 'arriving',
  abandoned: 'interrupted', newer: 'needs-update', unavailable: 'unavailable', removed: 'removed',
};

/** The state of a book that syncs on this Mac (a `SyncView`), or undefined for one that does not. */
export function agentSyncState(view: SyncView | undefined, { automatic, checked, lastPull, lastPush, conflicts }:
  { automatic: boolean; checked?: number; lastPull?: string; lastPush?: string; conflicts?: readonly MergeConflict[] }): AgentSyncState | undefined {
  if (!view) return undefined;
  const state = view.syncing ? 'syncing' : view.status ? names[view.status.state] : 'unknown';
  // `needs-update` on a Mac that cannot run ImageFlow 1.2 has no update to take: the detail says so (src/newer-format.ts).
  const detail = state === 'unavailable' || state === 'diverged' || state === 'needs-update' ? view.status?.detail : undefined;
  const list = state === 'diverged' && conflicts?.length ? conflicts.map((conflict) => toAgentConflict(conflict)) : undefined;
  return { state, automatic, ...(checked ? { checked: new Date(checked).toISOString() } : {}),
    ...(lastPull ? { lastPull } : {}), ...(lastPush ? { lastPush } : {}),
    ...(detail ? { detail } : {}), ...(list ? { conflicts: list } : {}) };
}

/**
 * What an agent's write does first about the book's sync (API-025): `pull` the changes another Mac sent, as a focus
 * would, when the book has changes to fetch (or a divergence not yet known to have real conflicts, `mergeable`) and
 * syncs by itself; otherwise nothing, or a `warning` for the reply. A pull is not tried while the scheduler backs off
 * from failures (the remote could not be reached).
 */
export function beforeAgentWrite(state: AgentSyncStateName | undefined, { automatic, allowed, backoff, mergeable = false }:
  { automatic: boolean; allowed: boolean; backoff: boolean; mergeable?: boolean }): 'pull' | { warning: string } | undefined {
  if (state === 'diverged') {
    if (mergeable && automatic && allowed && !backoff) return 'pull';
    return { warning: divergedWarning };
  }
  if (state !== 'to-fetch') return undefined;
  if (!automatic) return { warning: fetchWarning + ' Sync automatically is off, so ImageFlow did not take them. Saving now makes the book differ on two Macs; ask the user to sync first (File → Sync → Sync Now).' };
  if (!allowed) return { warning: fetchWarning + ' This book does not sync by itself now, so ImageFlow did not take them. Ask the user to sync first (File → Sync → Sync Now).' };
  if (backoff) return { warning: fetchWarning + ' The remote could not be reached just now; ImageFlow takes them once it can.' };
  return 'pull';
}
const fetchWarning = 'This book has changes to fetch from another Mac.';
const divergedWarning = 'This book has conflicting edits on two Macs, so it does not sync by itself. Call resolve_sync_conflicts (start with dryRun: true) or ask the user to choose File → Sync → Sync Now to merge changes and resolve the conflicts.';

/** What the pull before a write did, for its reply. */
export type AgentWriteSync = { pulled?: true; warning?: string };
/**
 * What a pull before a write came to, for its reply: the status it acted on may be up to a minute old, so the sync's own
 * outcome decides. Changes taken are `pulled`; a sync that found nothing to take (`in-sync`, or only sent its own) says
 * nothing; a book that changed on both Macs meanwhile gets the diverged warning; only a sync that did not run, or was
 * deferred, leaves the changes to fetch.
 */
export function afterPullAttempt(outcome: Pick<SyncOutcome, 'action' | 'pulled' | 'changed'> | undefined, blocked?: string): AgentWriteSync | undefined {
  if (outcome?.pulled && outcome.changed) return { pulled: true };
  if (outcome?.action === 'diverged') return { warning: divergedWarning };
  if (outcome && outcome.action !== 'deferred') return undefined;
  return { warning: notPulledWarning(blocked) };
}

/** A pull before a write that did not change the book, in words: why the changes are still to be fetched. */
export const notPulledWarning = (reason?: string) => fetchWarning + ' ImageFlow could not take them now' + (reason ? ' (' + reason.replace(/\.$/, '') + ')' : '') + '; it takes them once it can.';

/**
 * Runs an agent's write after the sync step before it (`prior`): a REVISION_CONFLICT after a pull says that the pull
 * moved the book, and the reply carries `sync` (the state now, `pulled`, `notice`) whenever the step did anything.
 */
export async function afterSyncStep<T>(prior: AgentWriteSync | undefined, state: () => AgentSyncState | undefined, write: () => Promise<T>): Promise<T> {
  let result: T;
  try { result = await write(); }
  catch (error) {
    if (prior?.pulled && error instanceof AuthoringError && error.code === 'REVISION_CONFLICT') {
      throw new AuthoringError('REVISION_CONFLICT', 'A sync pull just brought changes from another Mac, so the book is at a new revision. Inspect or check it again before editing; nothing was saved.',
        { ...error.details, syncPulled: true });
    }
    throw error;
  }
  if (!prior || (!prior.pulled && !prior.warning) || !result || typeof result !== 'object' || (result as { state?: unknown }).state === 'error') return result;
  // In the reply the caution is a `notice`, as all advice in a result is.
  return { ...result, sync: { ...state(), ...(prior.pulled ? { pulled: true } : {}), ...(prior.warning ? { notice: prior.warning } : {}) } };
}

function validateConflictChoices(conflicts: readonly MergeConflict[], choices: Readonly<Record<string, MergeSide>> | undefined) {
  const keys = choices ? Object.keys(choices) : [];
  if (!keys.length) return;
  const known = new Set(conflicts.map((conflict) => conflict.id));
  const unknown = keys.filter((id) => !known.has(id));
  if (!unknown.length) return;
  const available = conflicts.length
    ? 'Current conflicts: ' + conflicts.map((conflict) => conflict.id).join(', ') + '.'
    : 'There are currently no merge conflicts.';
  throw new AuthoringError(
    'INVALID_TOOL_ARGUMENTS',
    'Unknown conflict ID ' + unknown.join(', ') + '. ' + available,
    { unknownIds: unknown, currentIds: conflicts.map((conflict) => conflict.id) },
  );
}

/**
 * Runs `resolve_sync_conflicts` for MCP (previewing or resolving with 3-way merge), apart from Electron so it can be
 * tested directly against `previewSyncConflicts` and `syncBook`.
 */
export async function executeResolveSyncConflicts(
  args: { defaultSide: MergeSide; choices?: Record<string, MergeSide>; keepBackup?: boolean; dryRun: boolean },
  hooks: {
    project: string;
    preview: () => Promise<SyncConflictPreview>;
    sync: (resolveConflicts: NonNullable<SyncOptions['resolveConflicts']>) => Promise<SyncOutcome | undefined>;
    revision: () => Promise<string | null>;
    syncState: () => AgentSyncState | undefined;
    history?: () => unknown;
  },
): Promise<Record<string, unknown>> {
  const sync = () => hooks.syncState();
  if (args.dryRun) {
    const preview = await hooks.preview();
    validateConflictChoices(preview.canMerge ? preview.conflicts : [], args.choices);
    const rev = await hooks.revision();
    const currentSync = sync();
    if (preview.canMerge) {
      const conflicts = preview.conflicts.map((conflict) => toAgentConflict(conflict, args.choices?.[conflict.id] ?? args.defaultSide));
      const notice = conflicts.length
        ? conflicts.length + (conflicts.length === 1 ? ' sync conflict can be resolved by 3-way merge: ' : ' sync conflicts can be resolved by 3-way merge: ') +
          formatMergeConflicts(preview.conflicts) + '. Call resolve_sync_conflicts with dryRun: false to merge and sync.'
        : 'Both Macs changed different parts of this book and can be merged cleanly with no conflicts. Call resolve_sync_conflicts with dryRun: false to merge and sync.';
      return {
        project: hooks.project,
        action: 'preview',
        dryRun: true,
        revision: rev,
        canMerge: true,
        conflicts,
        suggestBackup: preview.suggestBackup,
        remoteDate: preview.remoteDate,
        notice,
        ...(currentSync ? { sync: currentSync } : {}),
      };
    }
    const notice = 'reason' in preview
      ? preview.reason
      : preview.state === 'in-sync'
        ? 'This book is already in sync with the remote.'
        : preview.state === 'to-fetch'
          ? 'This book is behind the remote with no local divergence. Call resolve_sync_conflicts with dryRun: false to pull the remote changes.'
          : 'This book has local changes to send with no remote divergence. Call resolve_sync_conflicts with dryRun: false to push them.';
    return {
      project: hooks.project,
      action: 'preview',
      dryRun: true,
      revision: rev,
      canMerge: false,
      conflicts: [],
      notice,
      ...(currentSync ? { sync: currentSync } : {}),
    };
  }

  // Validate explicit per-conflict choices before syncing so stale or misspelled IDs fail even when no conflicts remain.
  if (args.choices && Object.keys(args.choices).length > 0) {
    const preview = await hooks.preview();
    validateConflictChoices(preview.canMerge ? preview.conflicts : [], args.choices);
  }

  const outcome = await hooks.sync(async (prompt) => {
    validateConflictChoices(prompt.conflicts, args.choices);
    const byId = Object.fromEntries(prompt.conflicts.map((conflict) => [conflict.id, args.choices?.[conflict.id] ?? args.defaultSide]));
    return { byId, defaultSide: args.defaultSide, keepBackup: args.keepBackup ?? prompt.suggestBackup };
  });

  const rev = await hooks.revision();
  const currentSync = sync();
  if (!outcome) {
    return {
      project: hooks.project,
      action: 'deferred',
      dryRun: false,
      revision: rev,
      conflicts: [],
      changed: false,
      notice: 'Sync was stopped before it finished.',
      ...(currentSync ? { sync: currentSync } : {}),
    };
  }

  const action = outcome.action === 'initial-push' || outcome.action === 'adopt'
    ? (outcome.pushed.length ? 'push' : 'in-sync')
    : outcome.action;
  const conflicts = (outcome.conflicts ?? []).map((conflict) => toAgentConflict(conflict));
  const copy = outcome.conflictCopy ? ' Saved a conflict copy at ' + outcome.conflictCopy + '.' : '';
  const notice = action === 'merged'
    ? conflicts.length
      ? 'Merged changes from both Macs and resolved ' + conflicts.length + (conflicts.length === 1 ? ' conflict (' : ' conflicts (') + formatMergeConflicts(outcome.conflicts!) + ').' + copy
      : 'Merged non-conflicting changes from both Macs.' + copy
    : action === 'in-sync'
      ? 'The book is already in sync.'
      : action === 'fast-forward'
        ? 'Pulled changes from another Mac.'
        : action === 'push'
          ? 'Pushed local changes to the remote.'
          : action === 'deferred'
            ? 'Sync was deferred because the book is busy.'
            : outcome.pulled
              ? 'The two versions could not be merged structurally; pulled the remote version.' + copy
              : outcome.tips && outcome.tips.length > 1
                ? 'The remote has ' + outcome.tips.length + ' competing versions. Ask the user to choose File → Sync → Sync Now in ImageFlow to pick which version to keep.'
                : 'The book remains diverged; no changes were made.';
  const history = outcome.changed ? hooks.history?.() : undefined;
  return {
    project: hooks.project,
    action,
    dryRun: false,
    revision: rev,
    ...(action === 'diverged' ? { canMerge: false } : {}),
    conflicts,
    ...(outcome.conflictCopy ? { conflictCopy: outcome.conflictCopy } : {}),
    pushed: outcome.pushed,
    ...(outcome.pulled ? { pulled: outcome.pulled } : {}),
    changed: outcome.changed,
    notice,
    ...(history ? { history } : {}),
    ...(currentSync ? { sync: currentSync } : {}),
  };
}
