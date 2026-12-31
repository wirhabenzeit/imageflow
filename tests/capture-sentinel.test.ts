import assert from 'node:assert/strict';
import { test } from 'node:test';
import { parseSentinel } from '../src/capture-sentinel';

test('a sentinel is read from the render URL, and anything else is none', () => {
  assert.deepEqual(parseSentinel('0a141e-c8d2dc'), { first: [10, 20, 30], second: [200, 210, 220] });
  assert.equal(parseSentinel('nope'), undefined);
  assert.equal(parseSentinel(null), undefined);
});
