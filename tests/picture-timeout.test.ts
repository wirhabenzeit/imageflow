import assert from 'node:assert/strict';
import test from 'node:test';
import { drawWithRetry, frameTimer, isTimeout } from '../src/rendered-image';

// Animation frames delivered by hand: `frames(...times)` runs the callbacks waiting at each time.
function animationFrames() {
  let waiting: ((now: number) => void)[] = [];
  const global = globalThis as unknown as { requestAnimationFrame: (callback: (now: number) => void) => number; cancelAnimationFrame: (id: number) => void };
  global.requestAnimationFrame = (callback) => waiting.push(callback);
  global.cancelAnimationFrame = () => { waiting = []; };
  return (...times: number[]) => {
    for (const now of times) { const run = waiting; waiting = []; for (const callback of run) callback(now); }
  };
}

test('a picture’s drawing time advances only while the window draws frames', () => {
  const frames = animationFrames();
  let expired = 0;
  const start = performance.now();
  frameTimer(() => expired++, 1000);
  // Frames every 100 ms for 0.7 s: not yet.
  frames(...Array.from({ length: 7 }, (_, i) => start + 100 * (i + 1)));
  assert.equal(expired, 0);
  // The window is hidden for ten minutes, so no frames come; when they resume, the gap counts as at most 250 ms.
  frames(start + 600_700);
  assert.equal(expired, 0, 'Time without frames, such as on another Space, is not held against the picture');
  frames(start + 600_800, start + 600_900);
  assert.equal(expired, 1, 'Drawing time that passed while visible expires the picture');
  frames(start + 601_000);
  assert.equal(expired, 1, 'It expires once');
});

test('a stopped drawing timer never expires', () => {
  const frames = animationFrames();
  let expired = false;
  const start = performance.now();
  const stop = frameTimer(() => { expired = true; }, 100);
  frames(start + 50);
  stop();
  frames(start + 200, start + 400);
  assert.equal(expired, false);
});

test('a drawing that timed out is tried once more, any other failure is not', async () => {
  const signal = new AbortController().signal;
  const run = async (...results: (string | Error)[]) => {
    let calls = 0;
    const outcome = await drawWithRetry(() => {
      const result = results[calls++];
      if (result instanceof Error) throw result;
      return result;
    }, signal).catch((error: Error) => error.message);
    return [outcome, calls];
  };
  const named = Object.assign(new Error('The map site is slow.'), { name: 'TimeoutError' });
  assert.deepEqual(await run(new Error('timed out'), 'map'), ['map', 2]);
  assert.deepEqual(await run(named, 'map'), ['map', 2]);
  assert.deepEqual(await run(named, new Error('timed out again'), 'map'), ['timed out again', 2], 'never a third time');
  assert.deepEqual(await run(new Error('Bad response: 404'), 'map'), ['Bad response: 404', 1]);
});

test('a drawing that is no longer wanted is not tried again', async () => {
  const controller = new AbortController();
  let calls = 0;
  await assert.rejects(drawWithRetry(() => { calls++; controller.abort(); throw new Error('timed out'); }, controller.signal));
  assert.equal(calls, 1);
});

test('a timeout is known by its name or its message', () => {
  assert.equal(isTimeout({ message: 'timed out' }), true, 'libraries reject with plain objects');
  assert.equal(isTimeout(new DOMException('signal timed out', 'TimeoutError')), true);
  assert.equal(isTimeout(new Error('504 Gateway Timeout')), true);
  for (const other of [undefined, null, 'aborted', new Error('Failed to fetch')]) assert.equal(isTimeout(other), false);
});
