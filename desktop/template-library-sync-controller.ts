import { NewerTemplateLibrarySyncFormatError } from '../src/template-library-sync';
import type { TemplateLibraryOperation } from '../src/template-library-sync';
import type { TemplateLibrary } from './template-library';
import { syncTemplateLibrary, TemplateLibraryRemoteChangedError } from './template-library-sync';
import type { TemplateLibrarySyncFailure, TemplateLibrarySyncOptions, TemplateLibrarySyncResult } from './template-library-sync';
import type { SyncConnection } from './sync-service';

/**
 * Neither a connection nor every store call takes a signal, and a library import cannot stop half-way; quitting must
 * not wait for a stalled CloudKit answer. The work itself still checks the signal at its next step.
 */
function abortable<T>(running: Promise<T>, signal: AbortSignal): Promise<T> {
  return new Promise((resolve, reject) => {
    const stop = () => reject(signal.reason);
    if (signal.aborted) { reject(signal.reason); return; }
    signal.addEventListener('abort', stop, { once: true });
    running.then((value) => { signal.removeEventListener('abort', stop); resolve(value); },
      (error: unknown) => { signal.removeEventListener('abort', stop); reject(error); });
  });
}

export type TemplateLibrarySyncControllerOptions = {
  library: TemplateLibrary;
  connect: () => Promise<SyncConnection>;
  stateFile: string;
  scratchFolder?: string;
  /** JSON of the usable backend setting, or `null`; an explicit settings change may adopt another remote. */
  backendKey: () => string;
  automatic: () => boolean;
  onApplied?: TemplateLibrarySyncOptions['applied'];
  onError?: (error: unknown) => void;
  /** The status shown in the Sync window changed. */
  onStatus?: (status: TemplateLibrarySyncStatus) => void;
  timings?: { saved?: number; poll?: number; focus?: number; retry?: number; maxRetry?: number };
};

/**
 * What the Sync window says about the template library: a problem that stops it syncing, and templates it skipped.
 * `paused` means automatic sync waits: for this Mac to sync with another account or folder (`remote`, answered by Sync
 * Templates Here or by choosing the backend again), or for an ImageFlow that reads the remote's format (`format`).
 */
export type TemplateLibrarySyncStatus = { problem?: string; paused?: 'remote' | 'format'; templates: TemplateLibrarySyncFailure[] };

const isAbort = (error: unknown) => error instanceof Error
  && (error.name === 'AbortError' || error.message === 'The sync backend changed.' || error.message === 'ImageFlow is quitting.');

/**
 * App-wide scheduling for imported-template sync. Books own their AutoSync schedulers; this one also runs with no book
 * open. Calls are serialized per app, coalesced, and aborted on an explicit backend change or shutdown. A remote-applied
 * import emits the library's ordinary change event, which queues one quiet verification pass rather than an upload loop.
 */
export class TemplateLibrarySyncController {
  private timer?: NodeJS.Timeout;
  private poller?: NodeJS.Timeout;
  private running?: Promise<TemplateLibrarySyncResult | undefined>;
  /** The engine call of the last run. An aborted run is let go at once, but the next one waits for it to stop. */
  private inner?: Promise<unknown>;
  private current: TemplateLibrarySyncStatus = { templates: [] };
  private reported = '';
  private abort?: AbortController;
  private generation = 0;
  private queued = false;
  private closed = false;
  private key = '';
  private adoptNext = false;
  private lastFocus = 0;
  /** Consecutive failed runs, and until when automatic runs wait after them (as AutoSync backs off for books). */
  private failures = 0;
  private retryAt = 0;
  /** Immutable operation records already read from the current remote, so steady-state passes only list. */
  private operations = new Map<string, TemplateLibraryOperation>();
  private operationsRemote?: string;
  private readonly savedDelay: number;
  private readonly pollDelay: number;
  private readonly focusDelay: number;
  private readonly retryDelay: number;
  private readonly maxRetryDelay: number;

  constructor(private readonly options: TemplateLibrarySyncControllerOptions) {
    this.savedDelay = options.timings?.saved ?? 500;
    this.pollDelay = options.timings?.poll ?? 60_000;
    this.focusDelay = options.timings?.focus ?? 5_000;
    this.retryDelay = options.timings?.retry ?? 30_000;
    this.maxRetryDelay = options.timings?.maxRetry ?? 15 * 60_000;
  }

  start() {
    if (this.closed) return;
    this.key = this.options.backendKey();
    this.poller ??= setInterval(() => this.background(), this.pollDelay);
    this.poller.unref();
    this.later(0);
  }

  /** Settings → Sync was saved. An explicit choice, including choosing the same backend again, may adopt its remote. */
  backendChanged() {
    if (this.closed) return;
    const next = this.options.backendKey();
    if (next !== this.key) {
      this.key = next;
      this.generation++;
      this.operations = new Map();
      this.abort?.abort(new Error('The sync backend changed.'));
    }
    this.adoptNext = true;
    // Choosing the backend again is the answer to a changed account: automatic sync resumes.
    this.clearProblems();
    this.later(0);
  }

  /**
   * Sync Templates Here in the Sync window: the answer to a changed account or folder when the backend setting itself
   * did not change (iCloud stays selected while its account changes). Merges this Mac's library with the remote now.
   */
  adopt() {
    if (this.closed || this.options.backendKey() === 'null') return Promise.resolve(undefined);
    this.adoptNext = true;
    this.clearProblems();
    return this.request(true);
  }

  /** A local import or removal. Coalesce a burst of agent/file changes into one reconciliation. */
  saved() { this.later(this.savedDelay); }
  /** The existing database-wide iCloud subscription also covers `templates/` in its index zone. */
  notified() { this.later(0); }
  /** Wake, unlock, network recovery, or automatic sync turned back on: a failing remote is tried again at once. */
  resumed() { this.resetBackoff(); this.later(0); }
  focused() {
    const now = Date.now();
    if (now - this.lastFocus < this.focusDelay) return;
    this.lastFocus = now;
    this.later(0);
  }

  /** Sync Now for a book also reconciles the account-level library when automatic sync is off. */
  async syncNow() { this.resetBackoff(); return this.request(true); }

  status(): TemplateLibrarySyncStatus { return this.current; }

  private automatic() {
    return !this.closed && !this.current.paused && this.options.automatic() && this.options.backendKey() !== 'null';
  }

  private resetBackoff() { this.failures = 0; this.retryAt = 0; }

  private clearProblems() {
    this.resetBackoff();
    if (this.current.paused || this.current.problem) this.setStatus({ templates: [] });
  }

  private later(delay: number) {
    if (!this.automatic()) return;
    if (this.running) { this.queued = true; return; }
    if (this.timer) clearTimeout(this.timer);
    // While backing off, focus, pushes and saves do not retry sooner; the retry runs when the wait is over.
    delay = Math.max(delay, this.retryAt - Date.now());
    this.timer = setTimeout(() => {
      this.timer = undefined;
      this.background();
    }, delay);
    this.timer.unref();
  }

  /** Errors are reported where the run fails (`perform`), once per run, so callers here only swallow them. */
  private background() { void this.request(false).catch(() => {}); }

  private setStatus(next: TemplateLibrarySyncStatus) {
    const before = JSON.stringify(this.current);
    this.current = next;
    if (JSON.stringify(next) !== before) this.options.onStatus?.(next);
  }

  /** Logs a problem when it is new, not again at every poll, focus and push while it lasts. */
  private report(error: unknown) {
    if (this.closed || isAbort(error)) return;
    // Neither of these is fixed by trying again; anything else (offline, CloudKit unavailable) is retried, later each time.
    const paused = error instanceof TemplateLibraryRemoteChangedError ? 'remote' as const
      : error instanceof NewerTemplateLibrarySyncFormatError ? 'format' as const : undefined;
    if (!paused) {
      this.failures++;
      this.retryAt = Date.now() + Math.min(this.retryDelay * 2 ** (this.failures - 1), this.maxRetryDelay);
    }
    const problem = error instanceof Error ? error.message : String(error);
    this.setStatus({ problem, ...(paused ? { paused } : {}), templates: [] });
    // The retry is scheduled for when the wait is over, not left to the next poll.
    if (!paused) this.later(0);
    if (problem === this.reported) return;
    this.reported = problem;
    (this.options.onError ?? ((reason) => console.warn('ImageFlow could not sync the template library', reason)))(error);
  }

  private succeeded(result: TemplateLibrarySyncResult) {
    this.resetBackoff();
    this.setStatus({ templates: result.failed });
    const signature = JSON.stringify(result.failed);
    if (signature === this.reported) return;
    this.reported = result.failed.length ? signature : '';
    for (const { id, message } of result.failed) {
      (this.options.onError ?? ((reason) => console.warn('ImageFlow could not sync the template library', reason)))(
        new Error('The template “' + id + '” was not synced. ' + message));
    }
  }

  private request(force: boolean): Promise<TemplateLibrarySyncResult | undefined> {
    if (this.closed || this.options.backendKey() === 'null' || (!force && (!this.automatic() || Date.now() < this.retryAt))) {
      return Promise.resolve(undefined);
    }
    if (this.running) {
      if (force) {
        // Sync Now asks for a pass of its own and must await it, even if automatic sync was disabled meanwhile. The
        // finally below is registered before these continuations, so the old run has released `running` by then.
        const current = this.running;
        return current.then(() => this.request(true), () => this.request(true));
      }
      this.queued = true;
      return this.running;
    }
    if (this.timer) { clearTimeout(this.timer); this.timer = undefined; }
    const task = this.perform(force).catch((error: unknown) => { this.report(error); throw error; });
    this.running = task;
    void task.finally(() => {
      if (this.running !== task) return;
      this.running = undefined;
      // A backend change aborts the old run. Its queued request must start again under the new key, not be consumed by
      // the rejected old run. Successful runs drain their queue in perform and leave this false.
      if (this.queued) { this.queued = false; this.later(0); }
    }).catch(() => {});
    return task;
  }

  private async perform(force: boolean): Promise<TemplateLibrarySyncResult | undefined> {
    let last: TemplateLibrarySyncResult | undefined;
    do {
      this.queued = false;
      const generation = this.generation;
      const controller = new AbortController();
      this.abort = controller;
      // The engine of an aborted run may still be finishing a library write; two must never run at once.
      if (this.inner) await abortable(this.inner, controller.signal);
      const connection = await abortable(this.options.connect(), controller.signal);
      if (generation !== this.generation || this.closed) controller.signal.throwIfAborted();
      // Another iCloud account under the same setting is another remote; its records are read afresh.
      if (connection.remoteId !== this.operationsRemote) { this.operations = new Map(); this.operationsRemote = connection.remoteId; }
      const work = syncTemplateLibrary({
        library: this.options.library,
        store: connection.objects.store,
        beforeWrite: connection.objects.beforeWrite,
        remoteId: connection.remoteId,
        stateFile: this.options.stateFile,
        scratchFolder: this.options.scratchFolder,
        signal: controller.signal,
        adoptRemote: this.adoptNext,
        applied: this.options.onApplied,
        operations: this.operations,
      });
      const settled = work.then(() => {}, () => {});
      this.inner = settled;
      void settled.then(() => { if (this.inner === settled) this.inner = undefined; });
      last = await abortable(work, controller.signal);
      // Only a complete, still-current reconciliation adopts a newly chosen account/backend. An old run may have
      // reached its last local apply as Settings changed; it must not consume the new backend's adoption permission.
      if (generation !== this.generation || this.closed) controller.signal.throwIfAborted();
      this.adoptNext = false;
      this.succeeded(last);
    } while (this.queued && !this.closed && (force || this.options.automatic()));
    return last;
  }

  async shutdown() {
    this.closed = true;
    this.generation++;
    if (this.timer) clearTimeout(this.timer);
    this.timer = undefined;
    if (this.poller) clearInterval(this.poller);
    this.poller = undefined;
    this.abort?.abort(new Error('ImageFlow is quitting.'));
    await this.running?.catch(() => {});
  }
}
