import assert from 'node:assert/strict';
import { test } from 'node:test';
import { bookFormatOf, parseDocument, photoIndexSchema, projectSchema } from '../src/project';
import { photoName, sourceEntries, sourceProvider } from '../src/source-locations';
import { lightroomLocator, locatorOf, readLocator } from '../src/source-locator';

// The `lightroom` locator of ADR 0011, section 1: `{ lightroom: { catalog, uuid, name? } }` in photos.json. This build
// reads it everywhere (renderer, sync, MCP), not only where its provider runs.

const catalog = 'C0FFEE00-0000-4000-8000-000000000001';
const uuid = '6A0D2D52-0D4E-4B1E-9B9B-8F2E9C5E4D1A';
const project = parseDocument(projectSchema, { schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, spreads: [] }, 'project.json');

test('an entry reads as a Lightroom locator and writes back the same fields', () => {
  const entry = { lightroom: { catalog, uuid, name: 'DSC_0042.ARW' }, caption: 'Fjord' };
  const locator = readLocator(entry);
  assert.deepEqual(locator, { provider: 'lightroom', catalog, uuid, name: 'DSC_0042.ARW' });
  assert.deepEqual(lightroomLocator.write(locator as never), { lightroom: entry.lightroom });
  assert.deepEqual(lightroomLocator.write({ provider: 'lightroom', catalog, uuid }), { lightroom: { catalog, uuid } }, 'no name, no key');
  // A name that is not a plain file name is left out; identifiers that are not Lightroom's are not read at all.
  assert.deepEqual(readLocator({ lightroom: { catalog, uuid, name: '../../etc/passwd' } }), { provider: 'lightroom', catalog, uuid });
  for (const bad of [{ catalog: '../x', uuid }, { catalog, uuid: 'a b' }, { catalog, uuid: 7 }, { catalog }, null, 'x', { catalog: 'short', uuid }]) {
    assert.equal(readLocator({ lightroom: bad }), undefined, JSON.stringify(bad));
  }
  // A Lightroom entry is never a file, and a file entry never a Lightroom one.
  assert.equal(lightroomLocator.read({ path: 'photos/a.jpg' }), undefined);
  assert.equal(locatorOf({ path: 'photos/a.jpg', lightroom: { catalog, uuid } }).provider, 'package', 'a path wins: older builds read it');
  assert.equal(lightroomLocator.key({ provider: 'lightroom', catalog, uuid }), lightroomLocator.key({ provider: 'lightroom', catalog: catalog.toLowerCase(), uuid: uuid.toLowerCase() }));
});
