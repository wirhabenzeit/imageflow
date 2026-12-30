import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mirrorAhead, mirrorKey, mirrorWinner, snapshotMirror } from '../src/mirror';

test('the mirror of one source resolves by the later reading, the snapshot’s on a tie', () => {
  const entry = (digest: string, observed: string) => ({ digest: digest.repeat(64), ext: '.md', observed });
  const older = entry('a', '2026-12-01T10:00:00.000Z'), later = entry('b', '2026-12-02T10:00:00.000Z'), tied = entry('c', '2026-12-01T10:00:00.000Z');
  assert.equal(mirrorWinner(later, older), 'local');
  assert.equal(mirrorWinner(older, later), 'remote');
  assert.equal(mirrorWinner(older, tied), 'remote');
  assert.equal(mirrorWinner(older, { ...older, observed: later.observed }), undefined);
  assert.equal(mirrorWinner(older, undefined), 'local');
  assert.equal(mirrorWinner(undefined, older), 'remote');
  assert.ok(mirrorAhead({ 'markdown:a': later }, { 'markdown:a': older }) && mirrorAhead({ 'markdown:a': older }, undefined));
  assert.ok(!mirrorAhead({ 'markdown:a': older }, { 'markdown:a': later }) && !mirrorAhead({}, { 'markdown:a': later }));
  // A reading of a source the compared book no longer links is not ahead.
  assert.ok(mirrorAhead({ 'markdown:a': later }, undefined, ['markdown:a']) && !mirrorAhead({ 'markdown:a': later }, undefined, ['file:b']));
  // A snapshot names only sources that have a mirror file: the key of an ID that is no file name is refused.
  assert.ok(mirrorKey.test('markdown:tx-1.a') && mirrorKey.test('file:a') && !mirrorKey.test('markdown:a.') && !mirrorKey.test('photo:a') && !mirrorKey.test('file:' + 'a'.repeat(129)));
  // A snapshot keeps the entry of a source this Mac has no reading of, and drops that of one that is no longer linked.
  assert.deepEqual(snapshotMirror(['markdown:a', 'file:b'], { 'markdown:a': later }, { 'markdown:a': older, 'file:b': older, 'file:gone': older }), { 'markdown:a': later, 'file:b': older });
  assert.equal(snapshotMirror([], { 'markdown:a': later }, { 'markdown:a': older }), undefined);
});
