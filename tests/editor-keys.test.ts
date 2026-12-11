import assert from 'node:assert/strict';
import { test } from 'node:test';
import { appliesOnReturn, composingKey } from '../src/editor-keys';

test('Return applies a single line and leaves a newline to a multiline field', () => {
  const enter = { key: 'Enter', metaKey: false, ctrlKey: false };
  assert.equal(appliesOnReturn(enter, false), true);
  assert.equal(appliesOnReturn(enter, true), false);
  assert.equal(appliesOnReturn({ ...enter, metaKey: true }, true), true);
  assert.equal(appliesOnReturn({ ...enter, ctrlKey: true }, true), true);
  assert.equal(appliesOnReturn({ ...enter, key: 'Escape', metaKey: true }, false), false);
});

test('the input method owns composing keys and the trailing process key', () => {
  assert.ok(composingKey({ isComposing: true, keyCode: 13 }));
  assert.ok(composingKey({ isComposing: false, keyCode: 229 }));
  assert.equal(composingKey({ isComposing: false, keyCode: 27 }), false);
});
