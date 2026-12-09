export interface ThrottlingTarget {
  isDestroyed(): boolean;
  getBackgroundThrottling(): boolean;
  setBackgroundThrottling(allowed: boolean): void;
}

/**
 * Ref-counted guard that keeps a window unthrottled while background work needs full-speed layout and timers
 * (presentation covering the editor, file reload, new revision rendering, MCP call, or quit preparation), then
 * restores its baseline `backgroundThrottling` setting once every hold is released (#235).
 */
export class UnthrottledHolds {
  private count = 0;
  private baseline?: boolean;
  // `changed` is told when the first hold starts and the last one ends: the app holds off macOS App Nap meanwhile,
  // which throttles a covered app's timers on its own, beside Chromium's throttling of the window (#235).
  constructor(private readonly target: ThrottlingTarget, private readonly changed?: (active: boolean) => void) {}

  get active() { return this.count > 0; }

  acquire(): () => void {
    if (this.target.isDestroyed()) return () => {};
    const first = this.count === 0;
    if (first) {
      this.baseline = this.target.getBackgroundThrottling();
      if (this.baseline) this.target.setBackgroundThrottling(false);
    }
    this.count++;
    if (first) this.changed?.(true);
    let released = false;
    return () => {
      if (released) return;
      released = true;
      if (this.count > 0) this.count--;
      if (this.count === 0) {
        const restore = this.baseline;
        this.baseline = undefined;
        if (restore && !this.target.isDestroyed()) this.target.setBackgroundThrottling(true);
        this.changed?.(false);
      }
    };
  }
}

/**
 * Holds an editor window unthrottled from the start of a reload (`beginBuilding`) or newly activated revision
 * (`expectRevision`) until the renderer reports that revision settled (`noteRendered`), the reload fails (`clear`),
 * the session closes (`clear`), or a safety timeout expires (#235).
 */
export class RenderUnthrottler {
  private release?: () => void;
  private expectedId?: string;
  private timer?: ReturnType<typeof setTimeout>;
  constructor(private readonly holds: UnthrottledHolds, private readonly timeoutMs = 60_000) {}

  get pending() { return !!this.release; }
  get awaitingRevision() { return this.expectedId; }

  private arm(expectedId: string | undefined) {
    this.expectedId = expectedId;
    this.release ??= this.holds.acquire();
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => this.clear(), this.timeoutMs);
    this.timer.unref?.();
  }

  /** A reload started building on disk; wait until a new revision is activated or the build fails. */
  beginBuilding() { this.arm(undefined); }

  /** A new revision was activated for the editor; wait until the editor reports it rendered or failed. */
  expectRevision(id: string) { this.arm(id); }

  /** The editor finished rendering (or failed to render) `id`; release if this is the latest awaited revision. */
  noteRendered(id: string) {
    if (this.expectedId && id === this.expectedId) this.clear();
  }

  /** Release any pending hold (build error, watcher stopped, window closed, or safety timeout). */
  clear() {
    this.expectedId = undefined;
    if (this.timer) { clearTimeout(this.timer); this.timer = undefined; }
    const release = this.release;
    this.release = undefined;
    release?.();
  }
}
