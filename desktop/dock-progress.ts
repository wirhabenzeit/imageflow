import type { BookDownload } from '../src/desktop';

export interface ProgressBarTarget {
  isDestroyed(): boolean;
  setProgressBar(progress: number): void;
}

export interface DockTask {
  /** Updates this task's progress when a positive finite `total` is given; uncounted stages keep the last value. */
  update(done?: number, total?: number): void;
  /** Removes this task from the Dock bar; clears the bar once no counted tasks remain. */
  finish(): void;
}

/**
 * Normalizes a `(done, total)` count to a Dock progress fraction in `[0, 1]`, or `-1` when there is no positive finite
 * total (#305).
 */
export function progressFraction(done?: number, total?: number): number {
  if (typeof done !== 'number' || typeof total !== 'number' || !Number.isFinite(done) || !Number.isFinite(total) || total <= 0) return -1;
  return Math.max(0, Math.min(1, done / total));
}

/**
 * App-wide Dock progress aggregator (#305).
 *
 * On macOS, `BrowserWindow.setProgressBar` writes to the single app-wide `NSApp.dockTile`, whichever window calls it.
 * Every long-running counted task (exports, proofs, imports, copies, synced-book downloads) registers here so
 * concurrent tasks combine (`Σdone / Σtotal`) instead of overwriting or clearing each other's bar, and uncounted
 * stages between counted ones keep the last fraction without blinking.
 */
export class DockProgress {
  private readonly tasks = new Map<symbol, { done: number; total: number; target?: ProgressBarTarget }>();
  private readonly downloadsId = Symbol('dock-downloads');
  private host?: ProgressBarTarget;
  private shown = false;

  constructor(private readonly windows: () => readonly ProgressBarTarget[]) {}

  /** Registers one task; calling `finish()` removes it and clears the Dock bar once no tasks remain. */
  begin(target?: ProgressBarTarget): DockTask {
    const id = Symbol('dock-progress');
    let ended = false;
    return {
      update: (done?: number, total?: number) => {
        if (ended) return;
        const fraction = progressFraction(done, total);
        if (fraction < 0) return;
        this.tasks.set(id, { done: Math.max(0, Math.min(total!, done!)), total: total!, target });
        this.sync();
      },
      finish: () => {
        if (ended) return;
        ended = true;
        if (this.tasks.delete(id)) this.sync();
      },
    };
  }

  /** Mirrors all active synced-book downloads (summed across every download with a total) as one entry. */
  updateDownloads(list: readonly BookDownload[], preferred?: readonly ProgressBarTarget[]) {
    let done = 0;
    let total = 0;
    for (const item of list) {
      if (typeof item.done === 'number' && typeof item.total === 'number' && Number.isFinite(item.done) && Number.isFinite(item.total) && item.total > 0) {
        done += Math.max(0, Math.min(item.total, item.done));
        total += item.total;
      }
    }
    if (total > 0) {
      const target = preferred?.find((window) => !window.isDestroyed());
      this.tasks.set(this.downloadsId, { done, total, target });
      this.sync(preferred);
    } else if (this.tasks.delete(this.downloadsId)) {
      this.sync(preferred);
    }
  }

  private pickTarget(preferred?: readonly ProgressBarTarget[]): ProgressBarTarget | undefined {
    if (this.host && !this.host.isDestroyed()) return this.host;
    for (const candidate of preferred ?? []) if (!candidate.isDestroyed()) return candidate;
    for (const { target } of this.tasks.values()) if (target && !target.isDestroyed()) return target;
    return this.windows().find((window) => !window.isDestroyed());
  }

  private sync(preferred?: readonly ProgressBarTarget[]) {
    if (!this.tasks.size) {
      if (!this.shown) return;
      this.shown = false;
      const target = this.pickTarget(preferred);
      this.host = undefined;
      target?.setProgressBar(-1);
      return;
    }
    let done = 0;
    let total = 0;
    for (const entry of this.tasks.values()) {
      done += entry.done;
      total += entry.total;
    }
    const target = this.pickTarget(preferred);
    if (!target) return;
    this.host = target;
    this.shown = true;
    target.setProgressBar(progressFraction(done, total));
  }
}
