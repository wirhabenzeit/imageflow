import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import test from 'node:test';
import { bookOf, isNewer, readHeader, readState } from '../viewer/sync-format';

// The records are those the native app's reader is tested with.
const pairing = JSON.parse(readFileSync(join(process.cwd(), 'mac/Tests/BookCoreTests/Fixtures/sync/v3/pairing.json'), 'utf8')) as
  { cases: { what: string; header: string; blob: string }[] };
const records = (what: string) => {
  const found = pairing.cases.find((entry) => entry.what === what)!;
  return { header: JSON.parse(found.header), blob: JSON.parse(found.blob) };
};
const two = records('version 2 as it is'), three = records('version 3 as it is');
const log = () => {};

test('headers of versions 2 and 3 are read', () => {
  assert.deepEqual(readHeader(two.header), two.header);
  assert.deepEqual(readHeader(three.header), three.header);
  assert.ok(readHeader({ ...three.header, title: '🏔'.repeat(400) }));
  assert.equal(readHeader({ ...three.header, title: undefined }), undefined);
  assert.equal(readHeader('nothing'), undefined);
});

test('a header of a newer version is listed and marked, never left out', () => {
  for (const header of [{ ...three.header, version: 4 }, { ...three.header, bookFormat: 9 }, { ...three.header, more: 1 }, { ...two.header, more: 1 }]) {
    const read = readHeader(header);
    assert.ok(read && read !== 'newer' && isNewer(read));
    assert.equal(read.title, 'Summer');
  }
  assert.equal(readHeader({ version: 4, commit: 'something else' }), 'newer');
});

test('a book of format 8 comes to the renderer with its linked sources by name', () => {
  const state = readState(three.blob, assert.fail)!;
  const { project, photoIndex } = bookOf(state);
  assert.deepEqual(project.texts, { intro: 'texts/intro.md', notes: { path: 'notes.md', linked: true } });
  assert.deepEqual(photoIndex, { p1: { path: 'DSC_0042.jpg', linked: true, caption: 'Harbour' } });
  // The same book from before it was converted.
  const before = bookOf(readState(two.blob, assert.fail)!);
  assert.deepEqual({ ...project, schemaVersion: 1 }, before.project);
  assert.deepEqual(photoIndex, before.photoIndex);
});

test('a state blob of a newer version is refused', () => {
  assert.equal(readState({ ...three.blob, version: 3 }, log), undefined);
  assert.equal(readState({ ...three.blob, more: 1, project: { ...three.blob.project, schemaVersion: 9 } }, log), undefined);
  assert.ok(readState({ ...three.blob, more: 1 }, log));
});
