import assert from 'node:assert/strict';
import { test } from 'node:test';
import { DrawnSources } from '../mac/service/drawn-sources';
import { projectSchema } from '../src/project';

// Which sheets the native app draws again when its document service loads a book again by itself. Book data only.
type Book = ConstructorParameters<typeof DrawnSources>[0];
type Photo = { key?: string; width?: number; pending?: true };

/** Three sheets: `one` holds the photos a and b, `two` holds b, `three` none. Nothing holds c. */
function book(photos: Record<string, Photo>, { text = 'v1', template = 't1', params = {} }: { text?: string; template?: string; params?: Record<string, string> } = {}): Book {
  const all: Record<string, Photo> = { a: { key: 'a1' }, b: { key: 'b1' }, c: { key: 'c1' }, ...photos };
  const drawn = Object.entries(all).filter(([, { key }]) => key);
  return {
    project: projectSchema.parse({ schemaVersion: 1, title: 'Book', template: { id: 't', version: '1' }, params, texts: { story: 'texts/story.md' }, spreads: [
      { id: 'one', definition: 'x', boxes: { left: { photo: 'a' }, right: { photo: 'b' } } },
      { id: 'two', definition: 'x', boxes: { left: { photo: 'b' } } },
      { id: 'three', definition: 'x', boxes: { left: { text: 'story' } } }] }),
    photoIndex: Object.fromEntries(Object.keys(all).map((id) => [id, { path: 'photos/' + id + '.jpg' }])),
    photos: new Map(drawn.map(([id, { key, width = 300 }]) => [id, { id, key, width, height: 200 }])),
    texts: {},
    sources: { 'markdown:story': { kind: 'markdown', state: 'available', digest: text },
      ...Object.fromEntries(Object.entries(all).map(([id, { key, pending }]) => ['photo:' + id, { kind: 'photo', state: key ? 'offline' : 'unreadable', pending }])) },
    templateHash: template,
  } as unknown as Book;
}

test('a book loaded again as it was draws no sheet, also when a photo library is reached', () => {
  const drawn = new DrawnSources(book({}), []);
  const reached = book({});
  for (const [key, source] of Object.entries(reached.sources!)) if (key.startsWith('photo:')) source.state = 'available';
  assert.deepEqual(drawn.changed(reached, []), []);
});

test('another picture is drawn on the sheets that hold it, and once', () => {
  const drawn = new DrawnSources(book({}), []);
  assert.deepEqual(drawn.changed(book({ a: { key: 'a2' } }), []), ['one']);
  assert.deepEqual(drawn.changed(book({ a: { key: 'a2' } }), []), []);
  assert.deepEqual(drawn.changed(book({ a: { key: 'a2' }, b: { key: 'b2' } }), [])?.sort(), ['one', 'two']);
  // Nothing holds this one.
  assert.deepEqual(drawn.changed(book({ a: { key: 'a2' }, b: { key: 'b2' }, c: { key: 'c2', width: 900 } }), []), []);
});

test('pictures that come in several loads draw their sheets, and the sheets that may read their size once, with the last', () => {
  const drawn = new DrawnSources(book({ a: { pending: true }, b: { pending: true } }), []);
  assert.deepEqual(drawn.changed(book({ b: { pending: true } }), []), ['one']);
  assert.equal(drawn.changed(book({}), []), undefined);
  assert.deepEqual(drawn.changed(book({}), []), []);
});

test('a text, the template, the sites it may reach and a photo of the whole book draw every sheet', () => {
  const drawn = new DrawnSources(book({}), []);
  assert.equal(drawn.changed(book({}, { text: 'v2' }), []), undefined);
  assert.equal(drawn.changed(book({}, { text: 'v2', template: 't2' }), []), undefined);
  assert.equal(drawn.changed(book({}, { text: 'v2', template: 't2' }), ['https://tiles.example']), undefined);
  assert.deepEqual(drawn.changed(book({}, { text: 'v2', template: 't2' }), ['https://tiles.example']), []);
  const whole = new DrawnSources(book({}, { params: { background: 'c' } }), []);
  assert.equal(whole.changed(book({ c: { key: 'c2' } }, { params: { background: 'c' } }), []), undefined);
});

test('a photo an edit added is not drawn again by the next load', () => {
  const { c: _, ...photoIndex } = book({}).photoIndex;
  const drawn = new DrawnSources({ ...book({}, { params: { background: 'c' } }), photoIndex }, []);
  drawn.edited(book({}, { params: { background: 'c' } }));
  assert.deepEqual(drawn.changed(book({}, { params: { background: 'c' } }), []), []);
});
