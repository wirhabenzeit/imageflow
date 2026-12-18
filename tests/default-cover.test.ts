import assert from 'node:assert/strict';
import { test } from 'node:test';
import { blankCover, coverLayoutsOffered, defaultCoverLayout, storedCover, withDefaultCover } from '../src/default-cover';
import type { CoverOffer } from '../src/default-cover';
import type { CoverState } from '../src/project';

type Book = { format?: string; cover?: CoverState };

// A template like the starter's: three formats, two with an exterior cover, one cover layout for each kind.
const several: CoverOffer = {
  formatId: 'square',
  formats: { square: 'Square', landscape: 'Landscape', jacket: 'Jacket' },
  coverFormats: { square: {}, jacket: {} },
  coverLayouts: {
    wrap: {},
    jacket: { formats: ['jacket'] },
    plain: { formats: ['square', 'jacket'] },
  },
};
// A template with one fixed format: `formats` is empty and the format ID is the placeholder.
const fixed: CoverOffer = { formatId: 'default', formats: {}, coverFormats: { default: {} }, coverLayouts: { only: {} } };
const noCover: CoverOffer = { formatId: 'default', formats: {}, coverLayouts: {} };

test('a book whose format offers a cover gets an empty one in the first cover layout', () => {
  const project: Book = {};
  const completed = withDefaultCover(project, several);
  assert.deepEqual(completed.cover, blankCover('wrap'));
  assert.equal(project.cover, undefined, 'the project it was given is not changed');
});

test('the first layout is the one the template lists first among those the format offers', () => {
  assert.equal(defaultCoverLayout({ format: 'square' }, several), 'wrap');
  assert.equal(defaultCoverLayout({ format: 'jacket' }, several), 'wrap');
  assert.deepEqual(Object.keys(coverLayoutsOffered({ format: 'jacket' }, several)), ['wrap', 'jacket', 'plain']);
  assert.deepEqual(Object.keys(coverLayoutsOffered({ format: 'square' }, several)), ['wrap', 'plain']);
});

test('a book without a chosen format reads the template default', () => {
  assert.deepEqual(withDefaultCover<Book>({}, several).cover, blankCover('wrap'));
});

test('a format without a cover, an unknown format and a template without covers leave the project alone', () => {
  const landscape = { format: 'landscape' };
  assert.equal(withDefaultCover(landscape, several), landscape);
  const unknown = { format: 'poster' };
  assert.equal(withDefaultCover(unknown, several), unknown);
  const plain: Book = {};
  assert.equal(withDefaultCover(plain, noCover), plain);
});

test('a template with one fixed format offers its cover whatever the project names', () => {
  assert.deepEqual(withDefaultCover<Book>({}, fixed).cover, blankCover('only'));
});

test('a cover the format offers is kept as it is, and the same object comes back', () => {
  const project = { format: 'square', cover: { definition: 'plain', params: { title: 'Coast' }, boxes: {}, elements: {} } };
  assert.equal(withDefaultCover(project, several), project);
});

test('a cover in a layout the format no longer offers keeps its content in the default layout', () => {
  const cover: CoverState = { definition: 'jacket', params: { title: 'Coast' }, boxes: { hero: { params: {}, photo: 'a' } }, elements: {} };
  const completed = withDefaultCover({ format: 'square', cover }, several);
  assert.deepEqual(completed.cover, { ...cover, definition: 'wrap' });
});

test('a cover kept from another format stays in the project while its format has none', () => {
  const kept = { format: 'landscape', cover: blankCover('wrap') };
  assert.equal(withDefaultCover(kept, several), kept);
});

// What a save writes of an edit: the book as the app showed it, edited, against the book as it was saved.
const written = (edited: Book, saved: Book, template: CoverOffer = several) => storedCover(edited, saved, template);

test('an edit that leaves the completed cover as it was writes no cover', () => {
  const saved: Book & { title?: string } = { title: 'Coast' };
  const shown = withDefaultCover(saved, several);
  const edited = { ...shown, title: 'Coast 2' };
  const result = written(edited, saved);
  assert.equal(Object.hasOwn(result, 'cover'), false, 'the key is gone, not undefined');
  assert.deepEqual(result, { title: 'Coast 2' });
  assert.equal(Object.hasOwn(edited, 'cover'), true, 'the project it was given is not changed');
});

test('an edit that changes the cover writes it, and so does one that picks another layout', () => {
  const saved: Book = {};
  const titled = { cover: { ...blankCover('wrap'), params: { title: 'Coast' } } };
  assert.deepEqual(written(titled, saved).cover, titled.cover);
  assert.deepEqual(written({ cover: blankCover('plain') }, saved).cover, blankCover('plain'));
});

test('choosing the default layout of an untouched cover writes nothing, whatever the order of the keys', () => {
  const reordered = { cover: { elements: {}, boxes: {}, params: {}, definition: 'wrap' } as CoverState };
  assert.equal(Object.hasOwn(written(reordered, {}), 'cover'), false);
});

test('a cover that was saved is written back exactly as it was saved, in its place among the keys', () => {
  const cover: CoverState = { definition: 'plain', params: { title: 'Coast' }, boxes: {}, elements: {} };
  const saved = { format: 'square', title: 'A', cover, spreads: [] };
  const edited = { ...saved, title: 'B', cover: structuredClone(cover) };
  const result = written(edited, saved);
  assert.equal(result.cover, cover);
  assert.deepEqual(Object.keys(result), Object.keys(saved));
  // An edit of the saved cover is kept.
  assert.deepEqual(written({ ...saved, cover: { ...cover, params: { title: 'Dunes' } } }, saved).cover?.params, { title: 'Dunes' });
});

test('a format switch is read in the new format: the blank cover it completes to stays unwritten', () => {
  // Saved without a cover in `landscape` (none offered); switching to `square` shows the empty one, which is not an edit.
  const saved: Book = { format: 'landscape' };
  assert.equal(Object.hasOwn(written(withDefaultCover({ format: 'square' }, several), saved), 'cover'), false);
  // Switching to a format with no cover leaves nothing to write either.
  assert.equal(Object.hasOwn(written({ format: 'landscape' }, { format: 'square' }), 'cover'), false);
  // As an edit makes that switch: it starts from the completed book, so the blank cover of the old format is still in it.
  assert.equal(Object.hasOwn(written({ ...withDefaultCover<Book>({ format: 'square' }, several), format: 'landscape' }, { format: 'square' }), 'cover'), false);
  assert.equal(Object.hasOwn(written({ ...withDefaultCover<Book>({}, several), format: 'landscape' }, {}), 'cover'), false);
  // From `jacket`, whose first layout is the same, to `square`: still the blank default.
  assert.equal(Object.hasOwn(written({ format: 'square', cover: blankCover('wrap') }, { format: 'jacket' }), 'cover'), false);
});

test('a cover saved in a layout the new format lacks keeps its saved layout until something changes it', () => {
  const cover: CoverState = { definition: 'jacket', params: { title: 'Coast' }, boxes: { hero: { params: {}, photo: 'a' } }, elements: {} };
  const saved = { format: 'jacket', cover };
  // The format switch shows the content in the default layout; that is what the saved cover completes to, so the file keeps `jacket`.
  const shown = withDefaultCover({ format: 'square', cover }, several);
  assert.equal(shown.cover?.definition, 'wrap');
  assert.equal(written({ format: 'square', cover: shown.cover }, saved).cover, cover);
  // Something on the cover changed as well: the cover is written, in the layout it shows.
  const edited = { format: 'square', cover: { ...shown.cover!, params: { title: 'Dunes' } } };
  assert.deepEqual(written(edited, saved).cover, edited.cover);
});

test('a cover kept from a format without one is neither completed nor dropped', () => {
  const kept = { format: 'landscape', cover: blankCover('wrap') };
  assert.equal(written({ ...kept }, kept).cover, kept.cover);
});

test('a template without covers has nothing to store', () => {
  const plain: Book = {};
  assert.equal(written(plain, plain, noCover), plain);
});
