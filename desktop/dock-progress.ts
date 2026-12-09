import type { BookDownload } from '../src/desktop';

export interface ProgressBarTarget {
  isDestroyed(): boolean;
  setProgressBar(progress: number): void;
}

/**
 * Normalizes a `(done, total)` count to a Dock progress fraction in `[0, 1]`, or `-1` to clear it when there is no
 * positive finite total (#305).
 */
export function progressFraction(done?: number, total?: number): number {
  if (typeof done !== 'number' || typeof total !== 'number' || !Number.isFinite(done) || !Number.isFinite(total) || total <= 0) return -1;
  return Math.max(0, Math.min(1, done / total));
}

/**
 * Drives a window's Dock progress bar for one task: updates it whenever the task reports a positive `total`, and
 * clears it (`-1`) on `clear()` — only when this tracker actually showed a bar, so unrelated tasks or windows are not
 * disturbed (#305).
 */
export class WindowProgressBar {
  private shown = false;
  constructor(private readonly target: ProgressBarTarget) {}

  update(done?: number, total?: number) {
    const value = progressFraction(done, total);
    if (value < 0) { this.clear(); return; }
    if (this.target.isDestroyed()) return;
    this.shown = true;
    this.target.setProgressBar(value);
  }

  clear() {
    if (!this.shown) return;
    this.shown = false;
    if (!this.target.isDestroyed()) this.target.setProgressBar(-1);
  }
}

/**
 * Reflects active synced-book downloads on the Dock icon (#305), tracking whichever live window last carried the bar
 * so closing the Start window mid-download still clears or continues updating the Dock tile cleanly.
 */
export class DownloadDockProgress {
  private host?: ProgressBarTarget;
  private shown = false;

  update(list: readonly BookDownload[], windows: () => readonly ProgressBarTarget[]) {
    const active = list.find((item) => !item.waiting && item.total !== undefined && item.total > 0);
    const value = active ? progressFraction(active.done, active.total) : -1;
    if (value < 0) {
      if (!this.shown) return;
      this.shown = false;
      const target = this.host && !this.host.isDestroyed() ? this.host : windows().find((window) => !window.isDestroyed());
      this.host = undefined;
      target?.setProgressBar(-1);
      return;
    }
    const target = this.host && !this.host.isDestroyed() ? this.host : windows().find((window) => !window.isDestroyed());
    if (!target) return;
    this.host = target;
    this.shown = true;
    target.setProgressBar(value);
  }
}
