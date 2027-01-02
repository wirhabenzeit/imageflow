// What an editor's host holds of a finish it asked the frame for (#592): the request is noted before it is posted, so that no answer comes too early, and has one answer.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { flushRequests } from '../src/editor-frame';

test('an answer that comes while the request is being posted is the answer, once', () => {
  const requests = flushRequests(), taken: boolean[] = [];
  const post = (request: number) => { taken.push(requests.take(request), requests.take(request)); };
  post(requests.begin());
  assert.deepEqual(taken, [true, false]);
});

test('an answer after the time for it, or to a request before the last one, is none', () => {
  const requests = flushRequests();
  const first = requests.begin();
  requests.giveUp();
  assert.equal(requests.take(first), false);
  const second = requests.begin();
  // The first one's answer, late, does not finish what was typed since.
  assert.equal(requests.take(first), false);
  assert.equal(requests.take(second), true);
  const third = requests.begin(), fourth = requests.begin();
  assert.deepEqual([requests.take(third), requests.take(fourth), requests.take(fourth)], [false, true, false]);
});

test('an editor that replaced another does not take its answers', () => {
  const before = flushRequests(), after = flushRequests();
  before.begin();
  assert.equal(after.take(1), false);
});
