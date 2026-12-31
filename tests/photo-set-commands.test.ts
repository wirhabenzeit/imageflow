import assert from 'node:assert/strict';
import { test } from 'node:test';
import type { TemplateInfo } from '../src/desktop';
import { formatSchema, mm } from '../src/format';
import { inspectedKept, inspectedSets } from '../src/page-editor';
import { p } from '../src/parameters';
import { photoIndexSchema, projectSchema } from '../src/project';
import type { ProjectFiles, SpreadState } from '../src/project';
import { keptOutside } from '../src/layouts';

// Photo sets (issue 423, step 4): what inspect_book reports of them.

const format = formatSchema.parse({
  label: 'Test', trim: { width: mm(200), height: mm(200) },
  bleed: { top: mm(3), bottom: mm(3), outside: mm(3), binding: mm(0) },
  safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
  structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 200, step: 2 } },
  output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' },
});
const caption = p.string({ label: 'Caption', default: '' });
const photo = { type: 'photo' as const, label: 'Hero', parameters: {} };
const phones = { type: 'photoSet' as const, label: 'Phone photos', parameters: { caption }, min: 1, max: 3 };
const template: TemplateInfo = {
  version: '1', format, formatId: 'standard', formats: { standard: 'Standard' }, parameters: {},
  spreads: {
    days: { label: 'Day by day', span: 'spread', parameters: {}, elements: {}, boxes: { hero: photo, phones, story: { type: 'markdown', label: 'Story', parameters: {} } } },
    plain: { label: 'Plain', span: 'spread', parameters: {}, elements: {}, boxes: { hero: photo } },
    dayPage: { label: 'Day page', span: 'page', parameters: {}, elements: {}, boxes: { hero: photo, phones } },
    twoSets: { label: 'Two sets', span: 'spread', parameters: {}, elements: {}, boxes: { hero: photo, phones, tablets: { type: 'photoSet', label: 'Tablet photos', parameters: {} } } },
  },
};
const item = (photo: string, extra: Record<string, unknown> = {}) => ({ photo, params: {}, ...extra });
function files(spread: Record<string, unknown> = {}): ProjectFiles {
  return {
    project: projectSchema.parse({ schemaVersion: 7, title: 'Sets', template: { id: 'test', version: '1' }, texts: { note: 'texts/note.md' }, spreads: [
      { id: 'one', definition: 'days', boxes: { hero: item('h'), 'phones-a': item('a', { params: { caption: 'A' }, crops: { days: { centerX: .2, centerY: .3, zoom: 2 } } }),
        'phones-b': item('b'), story: { text: 'note', params: {} } }, sets: { phones: ['phones-a', 'phones-b'] }, ...spread },
      { id: 'two', definition: 'days', boxes: {} },
    ] }),
    photoIndex: photoIndexSchema.parse(Object.fromEntries(['a', 'b', 'c', 'd', 'h', 'n1', 'n2', 'n3'].map((id) => [id, { path: 'photos/' + id + '.jpg' }]))),
  };
}
// Four items of a set whose max is 3: the last one is beyond it.
const over = () => files({ boxes: { hero: { params: {} }, 'phones-a': item('a'), 'phones-b': item('b'), 'phones-c': item('c'), 'phones-d': item('d') },
  sets: { phones: ['phones-a', 'phones-b', 'phones-c', 'phones-d'] } });
test('inspect_book lists a shown layout\'s sets with their items in order, and a set no layout shows as one kept entry', () => {
  const spread = over().project.spreads[0];
  assert.deepEqual(inspectedSets(spread, template.spreads), [{ set: 'phones', label: 'Phone photos', min: 1, max: 3, items: [
    { box: 'phones-a', photo: 'a', params: {}, shown: true }, { box: 'phones-b', photo: 'b', params: {}, shown: true },
    { box: 'phones-c', photo: 'c', params: {}, shown: true }, { box: 'phones-d', photo: 'd', params: {}, shown: false }] }]);
  // The item beyond max is reported with its set, not as kept, though asset usage counts it set aside.
  assert.deepEqual(keptOutside(spread, template.spreads).map(({ id }) => id), ['phones-d']);
  assert.deepEqual(inspectedKept(spread, template.spreads), []);
  // In a layout without the set: none listed, and one kept entry for the whole set.
  const plain = { ...spread, definition: 'plain' };
  assert.deepEqual(inspectedSets(plain, template.spreads), []);
  assert.deepEqual(inspectedKept(plain, template.spreads), [{ id: 'phones', kind: 'photo', source: 'a', location: 'spread',
    items: ['phones-a', 'phones-b', 'phones-c', 'phones-d'], label: 'Phone photos' }]);
  // On a split sheet, per page; an empty set is listed too.
  const pages = files({ split: true, pages: { left: { definition: 'dayPage', boxes: { 'phones-l': item('a', { crops: { dayPage: { centerX: .5, centerY: .5, zoom: 2 } } }) }, sets: { phones: ['phones-l'] } },
    right: { definition: 'dayPage', boxes: {} } } }).project.spreads[0];
  assert.deepEqual(inspectedSets(pages, template.spreads).map(({ set, page, items }) => [set, page, items.map(({ box, crops }) => [box, crops?.dayPage?.zoom])]),
    [['phones', 'left', [['phones-l', 2]]], ['phones', 'right', []]]);
  // The spread's own set, not shown while the pages are, is kept as one entry.
  assert.deepEqual(inspectedKept(pages, template.spreads).filter(({ items }) => items).map(({ id, items }) => [id, items]), [['phones', ['phones-a', 'phones-b']]]);
  // A spread without sets reports exactly what it did.
  const fixed = { id: 'f', definition: 'plain', params: {}, elements: {}, boxes: { other: item('a') },
    displaced: [{ from: 'spread' as const, box: 'hero', state: item('b') }] } as SpreadState;
  assert.deepEqual(inspectedKept(fixed, template.spreads), keptOutside(fixed, template.spreads));
  assert.equal(JSON.stringify(inspectedKept(fixed, template.spreads)), JSON.stringify(keptOutside(fixed, template.spreads)));
});
