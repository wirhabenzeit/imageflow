import assert from 'node:assert/strict';
import test from 'node:test';
import { waitForLayoutWidth } from '../src/laid-out';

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
