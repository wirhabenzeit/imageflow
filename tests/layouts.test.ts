import assert from 'node:assert/strict';
import { test } from 'node:test';
import { declarationConflicts, familyLayouts, pickerFamily, planLayoutChange } from '../src/layouts';
import type { Layout, Layouts } from '../src/layouts';
import { p } from '../src/parameters';
import type { Parameters } from '../src/parameters';
import type { SpreadState } from '../src/project';
import { placementIn, setPlacement } from '../src/spread';

const photo = (label: string, parameters: Parameters = {}) => ({ type: 'photo' as const, label, parameters });
const text = (label: string) => ({ type: 'markdown' as const, label, parameters: {} });
const layout = (label: string, boxes: Layout['boxes'], extra: Partial<Layout> = {}): Layout =>
  ({ label, span: 'spread', parameters: {}, boxes, elements: {}, ...extra });
const heading = p.string({ label: 'Heading', default: '', maxLength: 90 });

// A four-photo grid, a two-photo pair and a text spread that shares none of their photo boxes.
const layouts: Layouts = {
  grid: layout('Grid', { hero: photo('Upper left'), second: photo('Upper right'), third: photo('Lower left'), fourth: photo('Lower right') },
    { parameters: { heading } }),
  pair: layout('Pair', { hero: photo('Left'), second: photo('Right') },
    { parameters: { heading: p.string({ label: 'Title', default: '', maxLength: 20 }) } }),
  text: layout('Text', { body: text('Story') }),
  closing: layout('Closing', {}, { span: 'page', sides: ['left'] }),
};
const gridSpread = (): SpreadState => ({
  id: 's1', definition: 'grid', params: {}, elements: {},
  boxes: { hero: { photo: 'p1', params: {} }, second: { photo: 'p2', params: {} }, third: { photo: 'p3', params: {} }, fourth: { photo: 'p4', params: {} } },
});
const photos = (spread: SpreadState) => Object.fromEntries(Object.entries(spread.boxes).map(([id, box]) => [id, box.photo]));

test('an ID keeps its box type and parameter type across layouts; constraints may differ', () => {
  assert.deepEqual(declarationConflicts(layouts), []);
  const conflicting: Layouts = {
    a: layout('A', { hero: photo('Hero', { caption: p.boolean({ label: 'Caption', default: false }) }) },
      { parameters: { heading }, elements: { grid: { label: 'Grid', parameters: { month: p.date({ label: 'Month', default: '2027-01-01' }) } } } }),
    b: layout('B', { hero: text('Hero') }),
    c: layout('C', { hero: photo('Hero', { caption: p.string({ label: 'Caption', default: '' }) }) },
      { parameters: { heading: p.enum({ label: 'Heading', default: 'a', options: ['a'] }) },
        elements: { grid: { label: 'Grid', parameters: { month: p.string({ label: 'Month', default: '' }) } } } }),
  };
  assert.deepEqual(declarationConflicts(conflicting), [
    'Box hero is a photo box in A but a Markdown box in B. A box keeps its type in every layout; use a different ID for a different box.',
    'Parameter heading is a string in A but an enum in C. A parameter keeps its type in every layout; use a different ID for a different parameter.',
    'Parameter caption of box hero is a boolean in A but a string in C. A parameter keeps its type in every layout; use a different ID for a different parameter.',
    'Parameter month of element grid is a date in A but a string in C. A parameter keeps its type in every layout; use a different ID for a different parameter.',
  ]);
});

test('planning a switch changes nothing, and refuses a layout there is none of', () => {
  const spread = gridSpread();
  const before = structuredClone(spread);
  const change = planLayoutChange(spread, 'pair', layouts);
  assert.deepEqual(spread, before);
  assert.deepEqual(change.carried, { photo: 2, text: 0 });
  assert.deepEqual(change.kept, { photo: 2, text: 0 });
  assert.throws(() => planLayoutChange(spread, 'missing', layouts), /no layout missing/);
});

test('a family is its variants, and only one with a picker is picked from', () => {
  const variants: Layouts = {
    grid: layout('2×2', { hero: photo('1') }, { family: 'grid' }),
    grid9: layout('3×3', { hero: photo('1') }, { family: 'grid' }),
    wide: layout('Wide', {}, { family: 'banner' }),
  };
  const families = { grid: { label: 'Photo grid', picker: {} }, banner: { label: 'Banner' } };
  assert.deepEqual(familyLayouts(variants, 'grid'), ['grid', 'grid9']);
  assert.equal(pickerFamily(variants, 'grid9', families), 'grid');
  assert.equal(pickerFamily(variants, 'wide', families), undefined);
  assert.equal(pickerFamily(variants, 'missing', families), undefined);
});
