// What the native app's page of the sheet answers when the app has it open a sheet (mac/web/sheet/lifecycle.ts).
import assert from 'node:assert/strict';
import test from 'node:test';
import { createSheetLifecycle } from '../mac/web/sheet/lifecycle';
import type { LifecycleView } from '../mac/web/sheet/lifecycle';

test('a sheet is not opened while the template cannot be read, and the app hears why at once', async () => {
  const opened: string[] = [];
  const view = {
    facts: { summary: { id: 'r2', project: { spreads: [{ id: 'a' }, { id: 'b' }] } } },
    sheet: { spread: 'a' }, ready: { project: 'r1', spread: 'a' }, held: 'Template → version: Required',
    open: (spread: string) => { opened.push(spread); }, showFinding: () => undefined,
    editors: { flush: () => [], isAt: () => false, selectOwner: () => ({ opened: false }), openEditor: () => false },
  } as unknown as LifecycleView;
  const lifecycle = createSheetLifecycle(() => view, { drain: async () => undefined, forgetTold: () => undefined, takeFailures: () => [] });
  await assert.rejects(lifecycle.openSheet('b'), /version: Required/);
  assert.deepEqual(opened, []);
});

test('a sheet that cannot be drawn ends the wait for it at once, with the reason', async () => {
  const view = {
    facts: { summary: { id: 'r2', project: { spreads: [{ id: 'a' }, { id: 'b' }] } } },
    sheet: { spread: 'a' }, ready: undefined, failed: undefined, held: undefined,
    open: (spread: string) => { view.sheet = { spread }; }, showFinding: () => undefined,
    editors: { flush: () => [], isAt: () => false, selectOwner: () => ({ opened: false }), openEditor: () => false },
  } as unknown as LifecycleView;
  const lifecycle = createSheetLifecycle(() => view, { drain: async () => undefined, forgetTold: () => undefined, takeFailures: () => [] });
  const opened = lifecycle.openSheet('b');
  let ended = false;
  opened.catch(() => { ended = true; });
  await new Promise((resolve) => setTimeout(resolve, 0));
  // Of an earlier revision: the frame of this one has not answered yet.
  view.failed = { project: 'r1', spread: 'b', message: 'Old.' };
  lifecycle.settle();
  await new Promise((resolve) => setTimeout(resolve, 0));
  assert.equal(ended, false);
  view.failed = { project: 'r2', spread: 'b', message: 'It cannot be drawn.' };
  lifecycle.settle();
  await assert.rejects(opened, /It cannot be drawn/);
});
