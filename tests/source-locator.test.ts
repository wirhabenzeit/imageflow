import assert from 'node:assert/strict';
import { test } from 'node:test';
import { parseDocument, photoIndexSchema, projectSchema } from '../src/project';
import { sourceEntries } from '../src/source-locations';
import { lightroomLocator, linkedLocator, locatorOf, packageLocator, photosLocator, registerLocatorKind } from '../src/source-locator';
import type { LocatorFields, LocatorKind, Reach } from '../src/source-locator';

// The `package` and `linked` locators must describe today's photos.json entries exactly as the code that reads `path` and `linked`
// directly does, so that code can move behind it without a visible change (ADR 0011).
const photos = parseDocument(photoIndexSchema, {
  owned: { path: 'photos/ph-0123456789ab-Segla.jpg', title: 'Segla' },
  linked: { path: '/Volumes/Photos/Norway/DSC_0042.jpg', linked: true, caption: 'Fjord' },
}, 'photos.json');
const project = parseDocument(projectSchema, { schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, spreads: [] }, 'project.json');
// Exactly one of the two claims an entry.
const kindOf = (entry: LocatorFields) => {
  const [owned, linked] = [packageLocator.read(entry), linkedLocator.read(entry)];
  assert.equal(!owned, !!linked);
  // One shape for the assertions below; each kind only ever gets its own locators.
  return (linked ? { kind: linkedLocator, locator: linked } : { kind: packageLocator, locator: owned }) as { kind: typeof linkedLocator; locator: ReturnType<typeof linkedLocator.read> & {} };
};
const read = Object.fromEntries(Object.entries(photos).map(([id, entry]) => [id, kindOf(entry)]));

test('a photos.json entry reads as a package or a linked locator and writes back the same fields', () => {
  assert.deepEqual(read.owned.locator, { provider: 'package', path: 'photos/ph-0123456789ab-Segla.jpg' });
  assert.deepEqual(read.linked.locator, { provider: 'linked', path: '/Volumes/Photos/Norway/DSC_0042.jpg' });
  for (const [id, entry] of Object.entries(photos)) {
    const { title: _title, caption: _caption, ...own } = entry;
    const { kind, locator } = read[id];
    assert.deepEqual(kind.write(locator), own);
    assert.equal(Object.keys(own).every((key) => kind.fields.includes(key)), true);
  }
  for (const kind of [packageLocator, linkedLocator]) assert.equal(kind.read({ lightroom: { catalog: 'c', uuid: 'u' } }), undefined);
});

test('a Photos entry is read with both identifiers, and one that could become something else in a path is refused', () => {
  const cloud = 'AAAA0001-0000-4000-8000-000000000000:001:AbCd1', local = 'B0B00001-0000-4000-8000-000000000000/L0/001';
  assert.deepEqual(locatorOf({ photos: { cloud, local, name: 'IMG_1.HEIC' } }), { provider: 'photos', cloud, local, name: 'IMG_1.HEIC' });
  assert.equal(photosLocator.reach, 'mac');
  assert.equal(photosLocator.read({ photos: { cloud: '../../etc' } }), undefined);
  assert.deepEqual(photosLocator.read({ photos: { cloud, local: 'bad id\n', name: 'a/b' } }), { provider: 'photos', cloud });
});
