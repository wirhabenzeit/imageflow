/**
 * Automatic sync of an open book (ADR 0012, section 2; #284), apart from Electron so it can be tested: when it looks at
 * the remote, when it syncs, what waits, and how failures back off.
 *
 * - **Open, focus and a push from iCloud** look at the remote (the sync status: one listing of the book's commits) and
 *   sync only when it shows something to do: a fast-forward to pull, or changes of this Mac to push. A status that shows
 *   nothing to do costs no sync.
 * - **Every `poll` (1 min) while the book is open** it looks too (API-025), so a book left open in the background, which
 *   an agent may be editing, does not wait for a focus to take another Mac's changes. Not while anything else waits or
 *   runs, a backoff lasts or a pull waits for the gate, and never for a book that does not sync by itself.
 * - **A save** pushes once the book has been idle for `idle` (30 s), when the book changed since its last sync. Reading
 *   that is local and sends no request.
 * - **A pull waits** while it would disturb the user (`AutoSyncHost.blocked`: edits in flight, an export, an agent, an
 *   open text or element editor), checked locally every `gate`, and runs once nothing blocks it. A push meanwhile goes
 *   ahead without changing the book (`pushOnly`).
 * - **Failures back off** from 30 s, doubling, up to 15 min, and every trigger waits until then. A network change and a
 *   manual Sync Now (`reset`) end the wait. A full remote is no failure to back off from; the next save or focus tries
 *   again. A book deleted from sync, or synced by a newer ImageFlow, stops the scheduler until `reset`.
 * - **Uploads of originals** that failed are tried again with the same backoff, on a counter of their own. One the
 *   remote has no room for is not: it waits for Sync Now or the next open (`SyncService.upload`).
 *
 * The sync itself is the host's: a fast-forward-only sync (`SyncOptions.fastForwardOnly`), which never keeps both.
 */

/** What a look at the remote found an automatic sync would do. */
export type AutoLook = 'pull' | 'push' | 'none' | 'stop';
/**
 * How the host reads a failed automatic sync: `stop` (the book was deleted from sync, or a newer ImageFlow synced it),
 * `full` (the remote is full: no backoff), `later` (the book was busy for a moment: again after `gate`), `interrupted`
 * (the user edited the book: nothing, the save starts the idle wait again), `retry` (back off).
 */
export type AutoFailure = 'stop' | 'full' | 'later' | 'retry' | 'interrupted';

export type AutoSyncHost = {
  /**
   * Whether the book syncs by itself now: the preference, a configured backend, a trusted, writable book that syncs on
   * this Mac and is not excluded, and nothing deleting it. Local, no request.
   */
  allowed(): Promise<boolean>;
  /** Why a pull may not change the book now, or undefined. Local, no request. */
  blocked(): string | undefined;
  /** The first sync by itself when the book opens (`FirstSync`), which decides on its own whether the book starts. */
  start(): Promise<void>;
  /** Reads the sync status (one listing of the book's commits) and says what an automatic sync would do. */
  look(): Promise<AutoLook>;
  /** Whether the book changed here since its last sync. Local, no request. */
  edited(): Promise<boolean>;
  /**
   * A fast-forward-only sync; with `pushOnly`, one that does not change the book. Resolves `deferred` when the sync
   * found it would have to change the book and did not, `stop` when it may not sync any more.
   */
  sync(options: { pushOnly: boolean; signal: AbortSignal }): Promise<'deferred' | 'stop' | void>;
  failure(error: unknown): AutoFailure;
  /**
   * Reads the sync status only, for a focus that does not look by itself now (the book does not sync by itself, the
   * scheduler stopped or waits for a backoff): a focus always ends with a current status.
   */
  refresh?(): Promise<void>;
  /** Uploads the book's pending originals again; rejects when the upload failed. */
  upload?(): Promise<void>;
  /** Told when the scheduler transitions between having pending/running sync work and being idle (to prevent App Nap). */
  active?(busy: boolean): void;
};

/** `poll`: how often an open book looks at the remote by itself; `foregroundPoll`: faster look while focused; `soon`: short coalesce for programmatic/MCP edits. */
export type AutoSyncTiming = { idle: number; soon?: number; gate: number; notified: number; poll?: number; foregroundPoll?: number; backoff: (failures: number) => number };
export const autoSyncTiming: AutoSyncTiming = { idle: 8_000, soon: 1_500, gate: 2_000, notified: 1_000, poll: 60_000, foregroundPoll: 15_000,
  backoff: (failures) => Math.min(15 * 60_000, 30_000 * 2 ** Math.max(0, failures - 1)) };

/** What a trigger asks for, in rising order: a later one of higher rank takes the place of a lower one that waits. */
type Intent = 'push' | 'poll' | 'look' | 'pull' | 'open';
const rank: Record<Intent, number> = { push: 1, poll: 2, look: 3, pull: 4, open: 5 };

export class AutoSync {
  private wanted?: Intent;
  private running?: Promise<void>;
  private job?: AbortController;
  private timer?: ReturnType<typeof setTimeout>;
  private idleTimer?: ReturnType<typeof setTimeout>;
  private notifyTimer?: ReturnType<typeof setTimeout>;
  private gateTimer?: ReturnType<typeof setTimeout>;
  private uploadTimer?: ReturnType<typeof setTimeout>;
  private pollTimer?: ReturnType<typeof setInterval>;
  private pollInterval?: number;
  private isFocused = false;
  /** A pull that waits for nothing to block it. */
  private waitingForGate = false;
  private failures = 0;
  private until = 0;
  private uploadFailures = 0;
  private isActive = false;
  /** Why the scheduler stopped: the book may not sync by itself any more (`removed`), or it closed. */
  stopped?: 'removed' | 'closed';

  constructor(private readonly host: AutoSyncHost, private readonly timing: AutoSyncTiming = autoSyncTiming, private readonly now: () => number = Date.now) {}

  private updateActive() {
    const busy = !this.stopped && (!!this.idleTimer || !!this.notifyTimer || !!this.running);
    if (busy === this.isActive) return;
    this.isActive = busy;
    this.host.active?.(busy);
  }

  /** The book opened: its first sync by itself, then a look at the remote. */
  opened() { this.startPolling(); this.want('open'); }
  /** Updates whether the book's window is focused, adapting the poll interval without triggering an immediate look. */
  setFocused(focused: boolean) {
    if (this.isFocused === focused) return;
    this.isFocused = focused;
    if (this.pollTimer) this.startPolling();
  }
  /**
   * The book's window came to the front (the caller throttles it). It looks at the remote; when it cannot now (stopped,
   * waiting for a backoff, or the book does not sync by itself, see `attempt`) it still reads the status.
   */
  focused() {
    if (this.stopped === 'closed') return;
    this.isFocused = true;
    this.startPolling();
    if (this.stopped || this.until > this.now()) void this.host.refresh?.().catch(() => {});
    this.want('look');
  }
  /**
   * The periodic look (API-025): like a focus, but only when nothing else waits or runs, no backoff lasts and no pull
   * waits for the gate, and without reading the status for a book that does not sync by itself.
   */
  polled() {
    if (this.stopped || this.wanted || this.running || this.waitingForGate || this.until > this.now()) return;
    this.want('poll');
  }
  private startPolling() {
    if (this.stopped === 'closed') return;
    const interval = this.isFocused && this.timing.foregroundPoll
      ? Math.min(this.timing.foregroundPoll, this.timing.poll ?? this.timing.foregroundPoll)
      : this.timing.poll;
    if (!interval) {
      if (this.pollTimer) { clearInterval(this.pollTimer); this.pollTimer = undefined; this.pollInterval = undefined; }
      return;
    }
    if (this.pollTimer && this.pollInterval === interval) return;
    if (this.pollTimer) clearInterval(this.pollTimer);
    this.pollInterval = interval;
    this.pollTimer = setInterval(() => this.polled(), interval);
    (this.pollTimer as { unref?: () => void }).unref?.();
  }
  /** The remote said something changed (an iCloud push); several at once count as one. */
  notified() {
    if (this.stopped || this.notifyTimer) return;
    this.notifyTimer = setTimeout(() => { this.notifyTimer = undefined; this.want('look'); this.updateActive(); }, this.timing.notified);
    this.updateActive();
  }
  /** The book was saved: it pushes once it has been idle for a while. */
  saved() {
    if (this.stopped) return;
    clearTimeout(this.idleTimer);
    this.idleTimer = setTimeout(() => { this.idleTimer = undefined; this.want('push'); this.updateActive(); }, this.timing.idle);
    this.updateActive();
  }
  /** A programmatic or external template edit finished: coalesce briefly and push without the full typing idle wait. */
  savedSoon() {
    if (this.stopped) return;
    const delay = Math.min(this.timing.soon ?? 1_500, this.timing.idle);
    clearTimeout(this.idleTimer);
    this.idleTimer = setTimeout(() => { this.idleTimer = undefined; this.want('push'); this.updateActive(); }, delay);
    this.updateActive();
  }
  /** The network changed: what waits for a backoff runs now, and so does a failed upload. */
  networkChanged() {
    this.failures = 0;
    this.until = 0;
    if (this.uploadFailures) { this.uploadFailures = 0; this.retryUpload(0); }
    this.kick();
  }
  /** The Mac woke from sleep, unlocked, or came back online: clear backoff, retry uploads, and check the remote now. */
  resumed() {
    this.failures = 0;
    this.until = 0;
    if (this.uploadFailures) { this.uploadFailures = 0; this.retryUpload(0); }
    if (!this.stopped && !this.waitingForGate) this.want('poll');
    else this.kick();
  }
  /** A manual sync (Sync Now, Sync Again, Keep Here Only): the backoff ends, and a stopped scheduler runs again. */
  reset() {
    if (this.stopped === 'closed') return;
    this.stopped = undefined;
    this.failures = 0;
    this.until = 0;
    this.uploadFailures = 0;
    clearTimeout(this.uploadTimer);
    this.kick();
  }
  /** Stops for good: what waits is dropped, and a sync that runs is aborted. Resolves once it has ended. */
  close() {
    this.stopped = 'closed';
    clearInterval(this.pollTimer);
    this.pollTimer = undefined;
    this.pollInterval = undefined;
    for (const timer of [this.timer, this.idleTimer, this.notifyTimer, this.gateTimer, this.uploadTimer]) clearTimeout(timer);
    this.idleTimer = undefined;
    this.notifyTimer = undefined;
    this.wanted = undefined;
    this.job?.abort(new Error('The book closed.'));
    this.updateActive();
    return this.running ?? Promise.resolve();
  }

  /** The background upload of originals failed: it is tried again after a backoff of its own. */
  uploadFailed() {
    if (this.stopped || !this.host.upload) return;
    this.uploadFailures++;
    this.retryUpload(this.timing.backoff(this.uploadFailures));
  }
  /** The background upload ended without failing (also full, which waits for Sync Now). */
  uploadEnded() {
    this.uploadFailures = 0;
    clearTimeout(this.uploadTimer);
  }
  private retryUpload(delay: number) {
    clearTimeout(this.uploadTimer);
    this.uploadTimer = setTimeout(() => {
      if (this.stopped) return;
      void this.host.upload?.().then(() => this.uploadEnded(), () => this.uploadFailed());
    }, delay);
  }

  /** For tests and the status: what waits, and until when. */
  get state() {
    return { polling: !!this.pollTimer, wanted: this.wanted, running: !!this.running, waitingForGate: this.waitingForGate, failures: this.failures,
      backoffUntil: this.until, uploadFailures: this.uploadFailures, stopped: this.stopped };
  }
  /** Resolves once nothing runs. */
  async settled() { while (this.running) await this.running; }

  private want(intent: Intent) {
    if (this.stopped) return;
    if (!this.wanted || rank[intent] > rank[this.wanted]) this.wanted = intent;
    this.kick();
  }
  private kick() {
    clearTimeout(this.timer);
    if (this.running || !this.wanted || this.stopped) { this.updateActive(); return; }
    const wait = this.until - this.now();
    if (wait > 0) { this.timer = setTimeout(() => this.kick(), wait); this.updateActive(); return; }
    const intent = this.wanted;
    this.wanted = undefined;
    const running = this.attempt(intent).finally(() => {
      if (this.running === running) this.running = undefined;
      this.kick();
    });
    this.running = running;
    this.updateActive();
  }
  /** Waits, without a request, until nothing blocks a pull, then pulls. */
  private awaitGate() {
    this.waitingForGate = true;
    clearTimeout(this.gateTimer);
    this.gateTimer = setTimeout(() => {
      this.gateTimer = undefined;
      if (this.stopped) return;
      if (this.host.blocked()) { this.awaitGate(); return; }
      this.waitingForGate = false;
      this.want('pull');
    }, this.timing.gate);
  }

  private async attempt(intent: Intent) {
    const job = new AbortController();
    this.job = job;
    try {
      if (intent === 'open') await this.host.start();
      if (this.stopped) return;
      if (!await this.host.allowed()) {
        // A focus still ends with a current status, as before automatic sync.
        if (intent === 'look') await this.host.refresh?.();
        return;
      }
      let pull = intent === 'pull';
      if (intent === 'push') {
        if (!await this.host.edited()) return;
      } else if (!pull) {
        const look = await this.host.look();
        if (look === 'stop') { this.stop(); return; }
        if (look === 'none') { this.succeeded(); return; }
        pull = look === 'pull';
      }
      if (this.stopped) return;
      const blocked = !!this.host.blocked();
      // A pull that would disturb the user waits; a push goes ahead without changing the book.
      if (blocked && pull) { this.awaitGate(); return; }
      const result = await this.host.sync({ pushOnly: blocked, signal: job.signal });
      if (result === 'stop') { this.stop(); return; }
      if (result === 'deferred') this.awaitGate();
      this.succeeded();
    } catch (error) {
      if (job.signal.aborted || this.stopped) return;
      const kind = this.host.failure(error);
      if (kind === 'stop') { this.stop(); return; }
      // A full remote is shown by the status; trying again every few seconds would not make room. An edit that
      // interrupted the sync pushes after its own idle wait.
      if (kind === 'full' || kind === 'interrupted') return;
      if (kind === 'later') {
        setTimeout(() => this.want(intent === 'open' ? 'look' : intent), this.timing.gate);
        return;
      }
      this.failures++;
      this.until = this.now() + this.timing.backoff(this.failures);
      // Tried again once the backoff ends; a first sync that failed is tried again as such.
      this.want(intent);
    } finally {
      if (this.job === job) this.job = undefined;
    }
  }
  private succeeded() { this.failures = 0; this.until = 0; }
  private stop() {
    this.stopped = 'removed';
    this.wanted = undefined;
    this.waitingForGate = false;
    clearTimeout(this.gateTimer);
    clearTimeout(this.idleTimer);
    this.idleTimer = undefined;
    clearTimeout(this.notifyTimer);
    this.notifyTimer = undefined;
    this.updateActive();
  }
}

/**
 * Whether a remote notification is CloudKit's (#284): its payload carries a `ck` dictionary. Anything else the app may
 * receive is ignored.
 */
export function cloudKitPush(userInfo: unknown) {
  const ck = userInfo && typeof userInfo === 'object' ? (userInfo as { ck?: unknown }).ck : undefined;
  return !!ck && typeof ck === 'object';
}

/**
 * An automatic sync stopped because the user edited the book (#284): no failure, and the push that follows the edit
 * starts its idle wait again.
 */
export class SyncInterruptedError extends Error {
  constructor() { super('An edit interrupted the automatic sync.'); this.name = 'SyncInterruptedError'; }
}

/** One automatic sync of a book, as an edit sees it (`AutomaticRuns`). */
export type AutomaticRun = {
  /** Stops the sync at its next request, and keeps it from applying a pull. */
  readonly job: AbortController;
  /** Whether it has begun to apply a pull, which then finishes. */
  applying: boolean;
  /** Resolves once the sync let go of the book. */
  readonly done: Promise<void>;
};

/**
 * Edits come first (#284): an edit never fails because of a sync nobody asked for. The automatic sync of a book runs
 * as an `AutomaticRun`; an edit that finds the book held by it (`yieldTo`) stops it, unless it is already applying a
 * pull, and waits until it let go of the book. The sync asks `mayApply` immediately before it changes the book, which
 * says no once an edit stopped it or a pull would disturb the user (`blocked`).
 */
export class AutomaticRuns {
  current?: AutomaticRun;
  /** Starts a run, stopped also by `signal` (the scheduler's, when the book closes). `end` must be called once it let go of the book. */
  begin(signal?: AbortSignal) {
    let end = () => {};
    const run: AutomaticRun = { job: new AbortController(), applying: false, done: new Promise<void>((resolve) => { end = resolve; }) };
    if (signal?.aborted) run.job.abort(signal.reason);
    signal?.addEventListener('abort', () => run.job.abort(signal.reason), { once: true });
    this.current = run;
    const mayApply = (blocked: () => boolean) => {
      if (run.job.signal.aborted || blocked()) return false;
      run.applying = true;
      return true;
    };
    return { run, mayApply, end: () => { if (this.current === run) this.current = undefined; end(); } };
  }
  /**
   * For an edit: stops the automatic sync unless it is applying a pull, and waits while it holds the book (`held`).
   * Resolves whether it waited for one.
   */
  async yieldTo(held: () => boolean) {
    let waited = false;
    for (let run = this.current; run; run = this.current) {
      if (!run.applying) run.job.abort(new SyncInterruptedError());
      // Before it holds the book (it reads the remote's identity), a stopped sync gives way at once.
      if (!held()) break;
      waited = true;
      await run.done;
      if (this.current === run) break;
    }
    return waited;
  }
}

/**
 * Waits, checking locally every `gate` ms and sending no request, until nothing blocks a change of the book
 * (`blocked`), or until `stop` says to give up. Resolves true when the book may change, false when it stopped: originals
 * an automatic sync downloaded are placed only then (#284), and stay staged meanwhile.
 */
export async function whenUnblocked(blocked: () => unknown, stop: () => boolean, gate = autoSyncTiming.gate) {
  while (!stop() && blocked()) await new Promise((resolve) => setTimeout(resolve, gate));
  return !stop();
}
