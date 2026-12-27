import assert from 'node:assert/strict';
import { test } from 'node:test';
import { readFile } from 'node:fs/promises';
import { join } from 'node:path';

// The native Mac app as a host (ADR 0016): it tells its embedded page which panel surfaces it lacks. What the app itself
// does without them (controls, choices, refusals) is in host-surfaces.test.ts and the Inspector fixtures of BookCoreTests.
test('the embedded page reports the list the app hands it', async () => {
  const read = (path: string) => readFile(join(process.cwd(), path), 'utf8');
  const source = await read('mac/web/editor-bridge.js');
  const told = (without?: string[]) => {
    const window: any = { __imageflowHost: { basePath: '/', without }, addEventListener: () => {},
      __imageflowChannel: { onEvent: () => {}, request: () => new Promise(() => {}), post: () => {} }, __imageflowHostEdits: () => ({ onStatus: () => {} }), __imageflowWindow: () => ({}) };
    // Enough of a page for the bridge to install `window.imageflow`: its requests never answer and its timers never fire.
    new Function('window', 'document', 'location', 'fetch', 'setInterval', source)(
      window, { readyState: 'complete', addEventListener: () => {} }, { search: '', origin: 'https://editor' }, () => new Promise(() => {}), () => 0);
    return window.imageflow.hostWithout();
  };
  assert.deepEqual(told(['picker-components']), ['picker-components']);
  assert.deepEqual(told(), []);
  // What the app hands it.
  assert.match(await read('mac/Sources/BookPages/EditorPage.swift'), /__imageflowHost=\{"basePath":"\/","without":\["picker-components"\]\}/);
});
