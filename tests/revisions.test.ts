import assert from 'node:assert/strict';
import { test } from 'node:test';
import { computeBookStateRevision } from '../src/book-revision';

test('computeBookStateRevision does not depend on key order and drops only linked paths', async () => {
  const base = { schemaVersion: 1 as const, title: 'T', template: { id: 'sample', version: '1.0.0' }, spreads: [], texts: {}, files: {} };
  const inputs = (photos: object, contentDigests: Record<string, string>) => ({ project: base as never, photos: photos as never, contentDigests });
  const one = await computeBookStateRevision(inputs({ a: { path: 'photos/a.jpg', caption: 'x' }, b: { path: '/x/b.jpg', linked: true } }, { 'texts/a.md': '1', 'files/b': '2' }));
  const two = await computeBookStateRevision(inputs({ b: { linked: true, path: '/y/b.jpg' }, a: { caption: 'x', path: 'photos/a.jpg' } }, { 'files/b': '2', 'texts/a.md': '1' }));
  assert.equal(one, two);
  assert.notEqual(one, await computeBookStateRevision(inputs({ a: { path: 'photos/other.jpg', caption: 'x' }, b: { path: '/x/b.jpg', linked: true } }, { 'texts/a.md': '1', 'files/b': '2' })));
});
