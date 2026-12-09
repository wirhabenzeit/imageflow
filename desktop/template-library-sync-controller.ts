import type { TemplateLibrary } from './template-library';
import { syncTemplateLibrary } from './template-library-sync';
import type { TemplateLibrarySyncOptions, TemplateLibrarySyncResult } from './template-library-sync';
import type { SyncConnection } from './sync-service';

/** A connection has no cancellation contract of its own; quitting must not wait for a stalled CloudKit answer. */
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
  timings?: { saved?: number; poll?: number; focus?: number };
};

/**
 * App-wide scheduling for imported-template sync. Books own their AutoSync schedulers; this one also runs with no book
 * open. Calls are serialized per app, coalesced, and aborted on an explicit backend change or shutdown. A remote-applied
 * import emits the library's ordinary change event, which queues one quiet verification pass rather than an upload loop.
 */
export class TemplateLibrarySyncController {
  private timer?: NodeJS.Timeout;
  private poller?: NodeJS.Timeout;
  private running?: Promise<TemplateLibrarySyncResult | undefined>;
  private abort?: AbortController;
  private generation = 0;
  private queued = false;
  private closed = false;
  private key = '';
  private adoptNext = false;
  private lastFocus = 0;
  private readonly savedDelay: number;
  private readonly pollDelay: number;
  private readonly focusDelay: number;

  constructor(private readonly options: TemplateLibrarySyncControllerOptions) {
    this.savedDelay = options.timings?.saved ?? 500;
    this.pollDelay = options.timings?.poll ?? 60_000;
    this.focusDelay = options.timings?.focus ?? 5_000;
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
      this.abort?.abort(new Error('The sync backend changed.'));
    }
    this.adoptNext = true;
    this.later(0);
  }

  /** A local import or removal. Coalesce a burst of agent/file changes into one reconciliation. */
  saved() { this.later(this.savedDelay); }
  /** The existing database-wide iCloud subscription also covers `templates/` in its index zone. */
  notified() { this.later(0); }
  /** Wake, unlock or network recovery. */
  resumed() { this.later(0); }
  focused() {
    const now = Date.now();
    if (now - this.lastFocus < this.focusDelay) return;
    this.lastFocus = now;
    this.later(0);
  }

  /** Sync Now for a book also reconciles the account-level library when automatic sync is off. */
  async syncNow() { return this.request(true); }

  private automatic() { return !this.closed && this.options.automatic() && this.options.backendKey() !== 'null'; }

  private later(delay: number) {
    if (!this.automatic()) return;
    if (this.running) { this.queued = true; return; }
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => {
      this.timer = undefined;
      this.background();
    }, delay);
    this.timer.unref();
  }

  private background() { void this.request(false).catch((error) => this.report(error)); }
  private report(error: unknown) {
    if (this.closed || (error instanceof Error && /backend changed|aborted|AbortError/.test(error.message + error.name))) return;
    (this.options.onError ?? ((reason) => console.warn('ImageFlow could not sync the template library', reason)))(error);
  }

  private request(force: boolean): Promise<TemplateLibrarySyncResult | undefined> {
    if (this.closed || this.options.backendKey() === 'null' || (!force && !this.options.automatic())) return Promise.resolve(undefined);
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
    const task = this.perform(force);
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
      const connection = await abortable(this.options.connect(), controller.signal);
      if (generation !== this.generation || this.closed) controller.signal.throwIfAborted();
      last = await syncTemplateLibrary({
        library: this.options.library,
        store: connection.objects.store,
        beforeWrite: connection.objects.beforeWrite,
        remoteId: connection.remoteId,
        stateFile: this.options.stateFile,
        scratchFolder: this.options.scratchFolder,
        signal: controller.signal,
        adoptRemote: this.adoptNext,
        applied: this.options.onApplied,
      });
      // Only a complete, still-current reconciliation adopts a newly chosen account/backend. An old run may have
      // reached its last local apply as Settings changed; it must not consume the new backend's adoption permission.
      if (generation !== this.generation || this.closed) controller.signal.throwIfAborted();
      this.adoptNext = false;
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
