import assert from 'node:assert/strict';
import { test } from 'node:test';
import { bookFormatOf, photoIndexSchema, projectSchema } from '../src/project';
import { registerLocatorKind } from '../src/source-locator';
import type { LocatorKind } from '../src/source-locator';

// Photos without a file (ADR 0011): the host's side, built against a provider that keeps its photos in memory and
// exists only here. Nothing in it is Lightroom's.

type MemoryLocator = { provider: 'memory'; asset: string; name?: string };
const memoryLocator: LocatorKind<MemoryLocator> = {
  provider: 'memory',
  // An app on this Mac, like Lightroom Classic.
  reach: 'mac',
  fields: ['memory'],
  read: (entry) => {
    const value = entry.memory as Partial<MemoryLocator> | undefined;
    return typeof value?.asset === 'string' ? { provider: 'memory', asset: value.asset, ...(value.name ? { name: value.name } : {}) } : undefined;
  },
  write: ({ provider: _provider, ...memory }) => ({ memory }),
  portable: ({ asset }) => ({ memory: { asset } }),
  shared: (locator) => locator,
  adopt: (shared, here) => here ?? shared,
  key: ({ asset }) => asset,
  name: ({ name }) => name,
};

// --- Compatibility -----------------------------------------------------------------------------------------------

test('a photos.json entry without a path is read only through a registered locator kind, and makes a book format 4', () => {
  const entry = { memory: { asset: 'a1' } };
  assert.equal(photoIndexSchema.safeParse({ p: entry }).success, false, 'no kind of this version reads it');
  assert.match(photoIndexSchema.safeParse({ p: entry }).error!.issues[0].message, /update ImageFlow/);
  const unregister = registerLocatorKind(memoryLocator);
  try {
    const photos = photoIndexSchema.parse({ p: entry, q: { path: 'photos/q.jpg' } });
    assert.deepEqual(photos.p, entry, 'the locator is kept as the entry holds it');
    const project = projectSchema.parse({ schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, spreads: [] });
    assert.equal(bookFormatOf(project), 1);
    assert.equal(bookFormatOf(project, { q: { path: 'photos/q.jpg' } }), 1);
    assert.equal(bookFormatOf(project, photos), 4);
    assert.equal(bookFormatOf({ ...project, cover: {} }, photos), 4);
  } finally { unregister(); }
});
