import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { test } from 'node:test';

test('the editor page reports the panel surfaces the app says it lacks (ADR 0016)', async () => {
  const source = await readFile('mac/page/editor-bridge.js', 'utf8');
  const told = (without?: string[]) => {
    const window: any = { __imageflowHost: { basePath: '/', without }, addEventListener: () => {}, __imageflowChannel: { onEvent: () => {} },
      __imageflowHostEdits: () => ({ edits: {} }) };
    // Enough of a page for the bridge to install `window.imageflow`: its requests never answer and its timers never fire.
    new Function('window', 'document', 'location', 'fetch', 'setInterval', source)(
      window, { readyState: 'complete' }, { search: '', origin: 'https://editor' }, () => new Promise(() => {}), () => 0);
    return window.imageflow.hostWithout();
  };
  assert.deepEqual(told(['picker-components']), ['picker-components']);
  assert.deepEqual(told(), []);
});
