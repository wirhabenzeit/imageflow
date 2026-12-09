import assert from 'node:assert/strict';
import test from 'node:test';
import { RenderUnthrottler, UnthrottledHolds } from '../desktop/background-throttling';
import { waitForLayoutWidth } from '../src/laid-out';

function fakeTarget(initial = true) {
  let throttled = initial;
  let destroyed = false;
  const calls: boolean[] = [];
  return {
    target: {
      isDestroyed: () => destroyed,
      getBackgroundThrottling: () => throttled,
      setBackgroundThrottling: (allowed: boolean) => { throttled = allowed; calls.push(allowed); },
    },
    get throttled() { return throttled; },
    get calls() { return calls; },
    destroy() { destroyed = true; },
  };
}

test('UnthrottledHolds ref-counts overlapping holds and restores baseline', () => {
  const win = fakeTarget(true);
  const holds = new UnthrottledHolds(win.target);
  assert.equal(holds.active, false);

  const releasePresentation = holds.acquire();
  assert.equal(holds.active, true);
  assert.equal(win.throttled, false);
  assert.deepEqual(win.calls, [false]);

  const releaseReload = holds.acquire();
  assert.equal(win.throttled, false);
  assert.deepEqual(win.calls, [false]);

  // Releasing one hold keeps the window unthrottled; duplicate release is a no-op.
  releaseReload();
  releaseReload();
  assert.equal(holds.active, true);
  assert.equal(win.throttled, false);
  assert.deepEqual(win.calls, [false]);

  // Releasing the last hold restores background throttling.
  releasePresentation();
  assert.equal(holds.active, false);
  assert.equal(win.throttled, true);
  assert.deepEqual(win.calls, [false, true]);
});

test('UnthrottledHolds reports only the first hold and the last release (App Nap guard)', () => {
  const win = fakeTarget(true);
  const changes: boolean[] = [];
  const holds = new UnthrottledHolds(win.target, (active) => {
    assert.equal(holds.active, active);
    changes.push(active);
  });
  const first = holds.acquire();
  const second = holds.acquire();
  assert.deepEqual(changes, [true]);
  first();
  assert.deepEqual(changes, [true]);
  second();
  second();
  assert.deepEqual(changes, [true, false]);
  // A window destroyed while held still ends the hold, so the app stops holding off App Nap.
  const held = holds.acquire();
  win.destroy();
  held();
  assert.deepEqual(changes, [true, false, true, false]);
  holds.acquire()();
  assert.deepEqual(changes, [true, false, true, false]);
});

test('UnthrottledHolds preserves a baseline of false (hidden window)', () => {
  const win = fakeTarget(false);
  const holds = new UnthrottledHolds(win.target);
  const release = holds.acquire();
  assert.equal(holds.active, true);
  assert.equal(win.throttled, false);
  release();
  assert.equal(holds.active, false);
  assert.equal(win.throttled, false);
  assert.deepEqual(win.calls, []);
});

test('UnthrottledHolds ignores a destroyed window safely', () => {
  const win = fakeTarget(true);
  const holds = new UnthrottledHolds(win.target);
  const release = holds.acquire();
  assert.equal(win.throttled, false);
  win.destroy();
  release();
  assert.deepEqual(win.calls, [false]);
  const after = holds.acquire();
  after();
  assert.equal(holds.active, false);
});

test('RenderUnthrottler holds across build -> revision -> rendered and ignores stale revisions', () => {
  const win = fakeTarget(true);
  const holds = new UnthrottledHolds(win.target);
  const render = new RenderUnthrottler(holds, 5_000);

  render.beginBuilding();
  assert.equal(render.pending, true);
  assert.equal(win.throttled, false);

  // Stale rendered notification during build does not release.
  render.noteRendered('old');
  assert.equal(win.throttled, false);

  render.expectRevision('rev-1');
  assert.equal(render.awaitingRevision, 'rev-1');
  assert.deepEqual(win.calls, [false]);

  // Superseded by a newer revision before rev-1 finishes.
  render.expectRevision('rev-2');
  render.noteRendered('rev-1');
  assert.equal(win.throttled, false);

  // Matching revision releases and restores throttling.
  render.noteRendered('rev-2');
  assert.equal(render.pending, false);
  assert.equal(win.throttled, true);
  assert.deepEqual(win.calls, [false, true]);
});

test('RenderUnthrottler releases on clear (build error or close) and safety timeout', async () => {
  const win = fakeTarget(true);
  const holds = new UnthrottledHolds(win.target);
  const render = new RenderUnthrottler(holds, 40);

  render.beginBuilding();
  assert.equal(win.throttled, false);
  render.clear();
  assert.equal(win.throttled, true);

  render.expectRevision('never-finishes');
  assert.equal(win.throttled, false);
  await new Promise((resolve) => setTimeout(resolve, 80));
  assert.equal(render.pending, false);
  assert.equal(win.throttled, true);
});

test('waitForLayoutWidth waits while hidden without timing out, then resolves on resize or visibility', async () => {
  let width = 0;
  let hidden = true;
  const visibilityListeners = new Set<() => void>();
  const resizeListeners = new Set<() => void>();
  const host = {
    width: () => width,
    hidden: () => hidden,
    onVisibility: (fn: () => void) => { visibilityListeners.add(fn); return () => visibilityListeners.delete(fn); },
    onResize: (fn: () => void) => { resizeListeners.add(fn); return () => resizeListeners.delete(fn); },
  };

  // While hidden, a short timeout does NOT fire prematurely.
  let settled = false;
  const waiting = waitForLayoutWidth(host, 40, 10).then(() => { settled = true; });
  await new Promise((resolve) => setTimeout(resolve, 90));
  assert.equal(settled, false, 'does not time out while hidden');

  // Unthrottling lays out the frame while still hidden: resize resolves immediately.
  width = 800;
  for (const fn of resizeListeners) fn();
  await waiting;
  assert.equal(settled, true);
  assert.equal(visibilityListeners.size, 0);
  assert.equal(resizeListeners.size, 0);

  // Becoming visible with width still 0 arms the timeout and settles after it.
  width = 0;
  hidden = true;
  settled = false;
  const visibleWait = waitForLayoutWidth(host, 40, 10).then(() => { settled = true; });
  await new Promise((resolve) => setTimeout(resolve, 70));
  assert.equal(settled, false, 'still waiting while hidden');
  hidden = false;
  for (const fn of visibilityListeners) fn();
  await visibleWait;
  assert.equal(settled, true, 'settled once visible after timeout');
  assert.equal(visibilityListeners.size, 0);
  assert.equal(resizeListeners.size, 0);
});
