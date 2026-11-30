import assert from 'node:assert/strict';
import { test } from 'node:test';
import { findMatches, matchFrom, matchLimit } from '../src/text-search';

const starts = (text: string, query: string, caseSensitive = false) => findMatches(text, query, { caseSensitive }).matches.map(({ start }) => start);

test('finds every occurrence, ignoring case unless asked not to', () => {
  assert.deepEqual(starts('Sea, sea and SEA.', 'sea'), [0, 5, 13]);
  assert.deepEqual(starts('Sea, sea and SEA.', 'sea', true), [5]);
  assert.deepEqual(findMatches('anything', '').matches, []);
  assert.deepEqual(starts('aaaa', 'aa'), [0, 2], 'occurrences do not overlap');
});

test('the query is text, not a pattern', () => {
  assert.deepEqual(starts('Cost: $5.00 (approx.) [a|b] *bold* a/b \\n', '$5.00 (approx.)'), [6]);
  assert.deepEqual(starts('[a|b] *bold* a/b \\n', '[a|b]'), [0]);
  assert.deepEqual(starts('[a|b] *bold* a/b \\n', '*bold*'), [6]);
  assert.deepEqual(starts('[a|b] *bold* a/b \\n', 'a/b'), [13]);
  assert.deepEqual(starts('[a|b] *bold* a/b \\n', '\\n'), [17]);
  assert.deepEqual(starts('one-two', '-'), [3]);
});

test('offsets are those of the text where lowercasing would change its length', () => {
  const text = 'İstanbul und Straße, STRASSE';
  const { matches } = findMatches(text, 'straße');
  assert.deepEqual(matches, [{ start: 13, end: 19 }]);
  assert.equal(text.slice(matches[0]!.start, matches[0]!.end), 'Straße');
  assert.deepEqual(starts(text, 'bul'), [5]);
  assert.deepEqual(starts('café 😀 Café', 'CAFÉ'), [0, 8]);
});

test('stops listing at the limit', () => {
  const many = findMatches('x'.repeat(matchLimit + 5), 'x');
  assert.equal(many.matches.length, matchLimit);
  assert.equal(many.capped, true);
  assert.equal(findMatches('x'.repeat(matchLimit), 'x').capped, false);
});

test('steps from an offset in either direction and wraps around', () => {
  const matches = [{ start: 2, end: 4 }, { start: 10, end: 12 }, { start: 20, end: 22 }];
  assert.equal(matchFrom(matches, 0, 1), 0);
  assert.equal(matchFrom(matches, 2, 1), 0, 'a match at the offset is the next one');
  assert.equal(matchFrom(matches, 4, 1), 1);
  assert.equal(matchFrom(matches, 21, 1), 0, 'wraps to the first');
  assert.equal(matchFrom(matches, 10, -1), 0);
  assert.equal(matchFrom(matches, 11, -1), 1);
  assert.equal(matchFrom(matches, 2, -1), 2, 'wraps to the last');
  assert.equal(matchFrom([], 5, 1), -1);
});
