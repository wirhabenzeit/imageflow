import assert from 'node:assert/strict';
import test from 'node:test';
import type { SourceStatus } from '../src/source-locations';
import { sourceWarnings, withoutReported } from '../src/away-originals';
import type { Issue } from '../src/render-status';

// What Book check makes of these findings is tested in mac/Tests/BookCheckTests.
const elsewhere = (id: string, extra: Partial<SourceStatus> = {}) => ({ key: 'photo:' + id, kind: 'photo', id, name: id + '.jpg', locator: { provider: 'linked', path: '/imageflow-unlocated/' + id + '.jpg' },
  state: 'unapproved', cached: true, away: 'other-mac', problem: 'Original on another Mac', ...extra }) as SourceStatus;

test('each unavailable source is a warning that says where its original is, if that is known', () => {
  const [away, gone, ...rest] = sourceWarnings({ 'photo:b': elsewhere('b', { away: undefined, state: 'missing', problem: 'Original missing: /b.jpg' }), 'photo:a': elsewhere('a'),
    'photo:c': elsewhere('c', { pending: true }), 'photo:d': elsewhere('d', { problem: undefined }), 'file:e': elsewhere('e', { kind: 'file', away: undefined }) });
  assert.deepEqual(rest, [], 'not a preview that still loads, a source that is there, or a file, which its parameter reports');
  assert.deepEqual(away, { message: 'Photo a.jpg · Original on another Mac', code: 'project-input', source: 'a', sourceKind: 'photo', state: 'unapproved', problem: 'Original on another Mac', away: 'other-mac' });
  assert.deepEqual([gone.source, gone.away], ['b', undefined]);
});

test('a source that a page reports is not reported again as an asset, whatever is wrong with it', () => {
  const warnings = sourceWarnings({ 'photo:a': elsewhere('a', { away: undefined, state: 'missing', problem: 'Original missing: /a.jpg' }), 'photo:b': elsewhere('b', { away: undefined, problem: 'Missing' }),
    'photo:c': elsewhere('c', { away: undefined, cached: false, problem: 'Missing' }) });
  const errors: Issue[] = [{ message: 'x', code: 'source-unavailable', source: 'a', sourceKind: 'photo', spread: 's' }, { message: 'x', code: 'photo-missing', source: 'c', sourceKind: 'photo', spread: 's' },
    // A finding of another kind about a photo, or about a text of that ID, reports nothing of its original.
    { message: 'low', code: 'photo-resolution-low', source: 'b', spread: 's' }, { message: 'x', code: 'text-source-missing', source: 'b', sourceKind: 'markdown', spread: 's' }];
  assert.deepEqual(withoutReported(warnings, errors).map(({ source }) => source), ['b']);
});
