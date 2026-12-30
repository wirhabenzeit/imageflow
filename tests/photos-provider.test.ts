import assert from 'node:assert/strict';
import { test } from 'node:test';
import { awayOriginal } from '../src/away-originals';
import type { SourceStatus } from '../src/source-locations';
import { adoptedEntry, locatorOf, photosLocator, portableEntry, sharedEntry } from '../src/source-locator';
import { photoIndexSchema, bookFormatOf } from '../src/project';

// The Apple Photos provider (ADR 0013) against an in-memory stand-in for the PhotoKit addon. No Photos library is read.

const cloud = (n: number) => 'AAAA' + String(n).padStart(4, '0') + '-0000-4000-8000-000000000000:001:AbCd' + n;
const local = (n: number) => 'B0B0' + String(n).padStart(4, '0') + '-0000-4000-8000-000000000000/L0/001';

test('a Photos locator keeps its cloud identifier portable and its local identifier on this Mac', () => {
  const entry = { photos: { cloud: cloud(1), local: local(1), name: 'IMG_1.HEIC' }, caption: 'Kept' };
  assert.deepEqual(locatorOf(entry), { provider: 'photos', cloud: cloud(1), local: local(1), name: 'IMG_1.HEIC' });
  assert.deepEqual(portableEntry(entry), { caption: 'Kept', photos: { cloud: cloud(1) } });
  assert.deepEqual(sharedEntry(entry), { caption: 'Kept', photos: { cloud: cloud(1), name: 'IMG_1.HEIC' } });
  // A pull keeps this Mac's local identifier of the same photo, and takes none from another Mac.
  assert.deepEqual(adoptedEntry(sharedEntry(entry), entry), entry);
  assert.deepEqual(adoptedEntry(sharedEntry(entry), { photos: { cloud: cloud(2), local: local(2) } }), { caption: 'Kept', photos: { cloud: cloud(1), name: 'IMG_1.HEIC' } });
  assert.equal(photosLocator.key({ provider: 'photos', cloud: cloud(1) }), cloud(1));
  assert.equal(photosLocator.reach, 'mac');
  // Identifiers that could become something else in a path or a log are refused.
  assert.equal(photosLocator.read({ photos: { cloud: '../../etc' } }), undefined);
  assert.deepEqual(photosLocator.read({ photos: { cloud: cloud(1), local: 'bad id\n', name: 'a/b' } }), { provider: 'photos', cloud: cloud(1) });
  // A book holding one is format 4, which builds that cannot read such photos refuse.
  const index = photoIndexSchema.parse({ 'ph-0123456789ab': { photos: { cloud: cloud(1) } } });
  assert.equal(bookFormatOf({ spreads: [] }, index), 4);
});

test('a photo of Photos that cannot be read here is away, not an error of its own', () => {
  const status = (state: SourceStatus['state']) => ({ kind: 'photo', id: 'a', key: 'photo:a', locator: { provider: 'photos', cloud: cloud(1) }, state, cached: true }) as unknown as SourceStatus;
  assert.equal(awayOriginal(status('missing')), 'photos');
  assert.equal(awayOriginal(status('offline')), 'photos');
  assert.equal(awayOriginal(status('denied')), 'photos');
  assert.equal(awayOriginal(status('unreadable')), undefined);
});
