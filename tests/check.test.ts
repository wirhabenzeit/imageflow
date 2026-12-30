import assert from 'node:assert/strict';
import { test } from 'node:test';
import { emptyBoxes } from '../src/check-report';

test('several empty photo boxes are one finding with their places', () => {
  const empty = (spread: string, box: string) => ({ code: 'photo-box-empty', stage: 'render' as const, severity: 'warning' as const,
    message: 'Photo box ' + box + ' is empty, so it prints nothing.', location: { spread, page: 'right' as const, box, where: 'Pages 16–17' } });
  const other = { code: 'text-overflow', stage: 'render' as const, severity: 'warning' as const, message: 'Does not fit.' };
  const one = [empty('details', 'third')];
  assert.equal(emptyBoxes(one), one);
  const merged = emptyBoxes([other, empty('details', 'third'), empty('details', 'fourth')]);
  assert.deepEqual(merged.map(({ code }) => code), ['text-overflow', 'photo-box-empty']);
  assert.equal(merged[1].message, '2 photo boxes are empty, so they print nothing.');
  assert.deepEqual(merged[1].occurrences, [{ spread: 'details', page: 'right', box: 'third', where: 'Pages 16–17' },
    { spread: 'details', page: 'right', box: 'fourth', where: 'Pages 16–17' }]);
});
