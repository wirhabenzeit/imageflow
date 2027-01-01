import assert from 'node:assert/strict';
import { test } from 'node:test';
import { bookFormatOf, photoIndexSchema, projectSchema } from '../src/project';

test('a photos.json entry without a path is read only as a kind of this version, and makes a book format 4', () => {
  const unknown = photoIndexSchema.safeParse({ p: { memory: { asset: 'a1' } } });
  assert.equal(unknown.success, false, 'no kind of this version reads it');
  assert.match(unknown.error!.issues[0].message, /update ImageFlow/);
  const entry = { photos: { cloud: 'AAAA0001-0000-4000-8000-000000000000:001:AbCd1' } };
  const photos = photoIndexSchema.parse({ p: entry, q: { path: 'photos/q.jpg' } });
  assert.deepEqual(photos.p, entry, 'the locator is kept as the entry holds it');
  const project = projectSchema.parse({ schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, spreads: [] });
  assert.equal(bookFormatOf(project), 1);
  assert.equal(bookFormatOf(project, { q: { path: 'photos/q.jpg' } }), 1);
  assert.equal(bookFormatOf(project, photos), 4);
  assert.equal(bookFormatOf({ ...project, cover: {} }, photos), 4);
});
