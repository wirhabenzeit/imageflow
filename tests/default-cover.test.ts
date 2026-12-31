import assert from 'node:assert/strict';
import { test } from 'node:test';
import { blankCover, coverLayoutsOffered, withDefaultCover } from '../src/default-cover';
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
