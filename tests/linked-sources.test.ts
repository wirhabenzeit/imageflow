import assert from 'node:assert/strict';
import { test } from 'node:test';
import { isUnavailableSource } from '../src/source-diagnostics';

test('proof source warnings and page marking use diagnostic codes rather than unrelated wording', () => {
  assert.equal(isUnavailableSource({ code: 'template:missing-caption' }), false);
  assert.equal(isUnavailableSource({ code: 'layout-error' }), false);
  assert.equal(isUnavailableSource({}), false);
  assert.equal(isUnavailableSource({ code: 'source-unavailable' }), true);
  assert.equal(isUnavailableSource({ code: 'file-unreadable' }), true);
});
