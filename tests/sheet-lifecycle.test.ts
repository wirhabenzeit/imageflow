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
