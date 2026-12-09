import assert from 'node:assert/strict';
import test from 'node:test';
import { DownloadDockProgress, progressFraction, WindowProgressBar } from '../desktop/dock-progress';

function fakeWindow() {
  let destroyed = false;
  const values: number[] = [];
  return {
    target: {
      isDestroyed: () => destroyed,
      setProgressBar: (value: number) => { values.push(value); },
    },
    get values() { return values; },
    destroy() { destroyed = true; },
  };
}

test('progressFraction clamps finite counts and clears otherwise', () => {
  assert.equal(progressFraction(0, 10), 0);
  assert.equal(progressFraction(3, 10), 0.3);
  assert.equal(progressFraction(12, 10), 1);
  assert.equal(progressFraction(-2, 10), 0);
  assert.equal(progressFraction(1, 0), -1);
  assert.equal(progressFraction(undefined, 10), -1);
  assert.equal(progressFraction(1, undefined), -1);
  assert.equal(progressFraction(Number.NaN, 10), -1);
});

test('WindowProgressBar updates with totals, clears once, and ignores unshown tasks', () => {
  const win = fakeWindow();
  const bar = new WindowProgressBar(win.target);

  // Clearing a bar that was never shown does not disturb the Dock icon.
  bar.clear();
  bar.update(undefined, undefined);
  assert.deepEqual(win.values, []);

  bar.update(1, 4);
  bar.update(3, 4);
  // A stage without a total clears the bar; subsequent clear() is idempotent.
  bar.update(undefined, undefined);
  bar.clear();
  assert.deepEqual(win.values, [0.25, 0.75, -1]);

  // Destroyed window is never called after destruction.
  bar.update(2, 4);
  win.destroy();
  bar.clear();
  assert.deepEqual(win.values, [0.25, 0.75, -1, 0.5]);
});

test('DownloadDockProgress tracks active download and clears on another live window if host closes', () => {
  const start = fakeWindow();
  const sync = fakeWindow();
  const dock = new DownloadDockProgress();

  // Waiting-only or empty lists do nothing until a counted download starts.
  dock.update([{ bookId: 'b1', waiting: true }], () => [start.target, sync.target]);
  assert.deepEqual(start.values, []);

  dock.update([{ bookId: 'b1', done: 2, total: 10 }, { bookId: 'b2', waiting: true }], () => [start.target, sync.target]);
  dock.update([{ bookId: 'b1', done: 5, total: 10 }], () => [start.target, sync.target]);
  assert.deepEqual(start.values, [0.2, 0.5]);

  // If the Start window closes mid-download, finishing clears the Dock bar via another live window.
  start.destroy();
  dock.update([], () => [sync.target]);
  assert.deepEqual(sync.values, [-1]);
});
