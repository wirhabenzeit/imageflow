import assert from 'node:assert/strict';
import test from 'node:test';
import { DockProgress, progressFraction } from '../desktop/dock-progress';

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

test('DockProgress aggregates overlapping tasks across windows and clears only when all end', () => {
  const winA = fakeWindow();
  const winB = fakeWindow();
  const dock = new DockProgress(() => [winA.target, winB.target]);

  const exportTask = dock.begin(winA.target);
  const importTask = dock.begin(winB.target);
  const uncountedTask = dock.begin(winB.target);

  // Uncounted task finishing never touches the Dock bar.
  uncountedTask.update(undefined, undefined);
  uncountedTask.finish();
  assert.deepEqual(winA.values, []);
  assert.deepEqual(winB.values, []);

  // Book A export starts: 2/10 = 0.2.
  exportTask.update(2, 10);
  // Book B import overlaps: (2 + 1) / (10 + 10) = 0.15.
  importTask.update(1, 10);
  // Book B import finishes: Dock stays at Book A's 0.2 instead of clearing.
  importTask.finish();
  importTask.finish(); // idempotent
  // Uncounted stage during export (e.g. Saving PDF…) keeps the last fraction without blinking.
  exportTask.update(undefined, undefined);
  // Book A export advances to 8/10 = 0.8, then finishes and clears the Dock bar.
  exportTask.update(8, 10);
  exportTask.finish();

  assert.deepEqual(winA.values, [0.2, 0.15, 0.2, 0.8, -1]);
  assert.deepEqual(winB.values, []);
});

test('DockProgress sums multiple downloads and combines them with window tasks', () => {
  const start = fakeWindow();
  const sync = fakeWindow();
  const editor = fakeWindow();
  const dock = new DockProgress(() => [start.target, sync.target, editor.target]);

  // Waiting-only list does nothing.
  dock.updateDownloads([{ bookId: 'b1', waiting: true }], [start.target, sync.target]);
  assert.deepEqual(start.values, []);

  // Two counted downloads sum to (2 + 3) / (10 + 10) = 0.25.
  dock.updateDownloads([{ bookId: 'b1', done: 2, total: 10 }, { bookId: 'b2', done: 3, total: 10 }], [start.target, sync.target]);
  // Concurrent export adds (2 + 3 + 5) / (10 + 10 + 20) = 0.25, then 15/40 = 0.375.
  const exportTask = dock.begin(editor.target);
  exportTask.update(5, 20);
  exportTask.update(10, 20);

  // Downloads finish while export is still running: Dock stays at export's 10/20 = 0.5 (not cleared).
  dock.updateDownloads([], [start.target, sync.target]);
  assert.deepEqual(start.values, [0.25, 0.25, 0.375, 0.5]);

  // If Start closes while export runs, export finishing clears the Dock bar via another live window.
  start.destroy();
  exportTask.finish();
  assert.deepEqual(sync.values, [-1]);
});
