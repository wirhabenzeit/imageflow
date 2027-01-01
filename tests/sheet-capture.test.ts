// The picture the app takes of the sheet (mac/web/sheet/capture.ts): what the editors draw over the sheet is hidden for it and always comes back, and a picture of a sheet that
// changed, or of a request that was followed by another, does not count.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { captureLimits, createCapture } from '../mac/web/sheet/capture';
import type { CaptureFrame } from '../mac/web/sheet/capture';

const frame = { getBoundingClientRect: () => ({ left: 20, top: 10, width: 400, height: 200 }) } as HTMLIFrameElement;
function page(first: CaptureFrame | undefined = { frame, spread: 'one', revision: 'r1' }) {
  let shown: CaptureFrame | undefined = first, hidden = false;
  const waiting: { check: () => boolean; resolve: () => void; reject: (error: Error) => void }[] = [];
  let pictures: Promise<'drawn' | 'drawing' | 'failed'> = Promise.resolve('drawn');
  const settle = () => { capture.look(); for (const one of waiting.splice(0)) if (one.check()) one.resolve(); else waiting.push(one); };
  const capture = createCapture({ shown: () => shown, hideOverlays: (next) => { hidden = next; },
    waitFor: (check) => check() ? Promise.resolve() : new Promise((resolve, reject) => waiting.push({ check, resolve, reject })) },
  { picturesOf: () => pictures, nextPaint: async () => {} });
  return { capture, settle, isHidden: () => hidden, show: (next: CaptureFrame | undefined) => { shown = next; settle(); },
    draw: (next: typeof pictures) => { pictures = next; }, giveUp: () => waiting.splice(0).forEach(({ reject }) => reject(new Error('Timed out'))) };
}
const at = (capture: string, more = {}) => ({ capture, spread: 'one', ...more });

test('a picture is of the sheet without what is drawn over it, which comes back with the end', async () => {
  const { capture, isHidden } = page();
  assert.deepEqual(await capture.prepare(at('a', { revision: 'r1' })), { x: 20, y: 10, width: 400, height: 200, pictures: 'drawn' });
  assert.equal(isHidden(), true);
  assert.deepEqual(capture.end({ capture: 'a' }), { valid: true });
  assert.equal(isHidden(), false);
  assert.deepEqual(capture.end({ capture: 'a' }), { valid: false }, 'it has one end');
});

test('the sheet is waited for until it shows the revision, and not for ever', async () => {
  const { capture, show, giveUp, isHidden } = page({ frame, spread: 'one', revision: 'r1' });
  const prepared = capture.prepare(at('a', { revision: 'r2' }));
  show(undefined);
  show({ frame, spread: 'one', revision: 'r2' });
  assert.equal((await prepared).width, 400);
  capture.end({ capture: 'a' });
  const never = capture.prepare(at('b', { revision: 'r3' }));
  giveUp();
  await assert.rejects(never, /Timed out/);
  assert.equal(isHidden(), false);
});

test('a picture of a sheet that changed, or on which an editor opened, does not count', async () => {
  for (const next of [undefined, { frame, spread: 'one', revision: 'r2' }, { frame, spread: 'two', revision: 'r1' }]) {
    const { capture, show, isHidden } = page();
    await capture.prepare(at('a'));
    show(next);
    // Nor if it is as before by the time the picture is there.
    show({ frame, spread: 'one', revision: 'r1' });
    assert.deepEqual(capture.end({ capture: 'a' }), { valid: false });
    assert.equal(isHidden(), false);
  }
  const { capture, show, draw, isHidden } = page();
  let answer = (_: 'drawn') => {};
  draw(new Promise((resolve) => { answer = resolve; }));
  const prepared = capture.prepare(at('a'));
  await new Promise((resolve) => setTimeout(resolve, 0));
  show({ frame, spread: 'one', revision: 'r2' });
  answer('drawn');
  await assert.rejects(prepared, /changed/);
  assert.equal(isHidden(), false);
});

test('another picture ends the one before, whose end then neither counts nor shows anything again', async () => {
  const { capture, isHidden } = page();
  await capture.prepare(at('a'));
  await capture.prepare(at('b'));
  assert.deepEqual(capture.end({ capture: 'a' }), { valid: false });
  assert.equal(isHidden(), true, 'the second one is still being taken');
  assert.deepEqual(capture.end({ capture: 'b' }), { valid: true });
  const { capture: waiting, show } = page(undefined);
  show(undefined);
  const first = waiting.prepare(at('a')), second = waiting.prepare(at('b'));
  show({ frame, spread: 'one', revision: 'r1' });
  await assert.rejects(first, /Another picture/);
  await second;
});

test('an app that never says that it is done leaves no sheet without its editors', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const { capture, isHidden } = page();
  await capture.prepare(at('a'));
  assert.equal(isHidden(), true);
  t.mock.timers.tick(captureLimits.takenMs);
  assert.equal(isHidden(), false);
  assert.deepEqual(capture.end({ capture: 'a' }), { valid: false });
});
