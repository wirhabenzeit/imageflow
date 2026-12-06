import assert from 'node:assert/strict';
import { test } from 'node:test';
import type { TemplateInfo } from '../src/desktop';
import { formatSchema, mm } from '../src/format';
import { inspectedKept, inspectedSets } from '../src/page-editor';
import { p } from '../src/parameters';
import { photoIndexSchema, projectSchema } from '../src/project';
import type { ProjectFiles, SpreadState } from '../src/project';
import { applyProjectCommands, ProjectCommandError } from '../src/project-commands';
import type { ProjectCommandErrorCode } from '../src/project-commands';
import { keptOutside } from '../src/layouts';

// Photo sets (issue 423, step 4): the set item commands, the box commands on an item's key and on a set's ID, and what
// inspect_book reports of sets.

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
function apply(operations: unknown[], before = files()) {
  const result = applyProjectCommands(before, template, operations);
  // Every result is a book the app saves and Undo restores: it satisfies the set rules.
  assert.equal(projectSchema.safeParse(result.files.project).error?.issues[0].message, undefined);
  return { ...result, spread: result.files.project.spreads[0] as SpreadState };
}
function failure(operations: unknown[], code: ProjectCommandErrorCode, message?: RegExp, before = files()) {
  const original = structuredClone(before);
  assert.throws(() => applyProjectCommands(before, template, operations), (error) =>
    error instanceof ProjectCommandError && error.code === code && (!message || message.test(error.message)));
  assert.deepEqual(before, original);
}

test('add_set_items appends new items, or inserts them before an item, and names their keys', () => {
  const { spread, changes } = apply([{ op: 'add_set_items', spread: 'one', box: 'phones', sources: ['n1'] }]);
  const [, , added] = spread.sets!.phones;
  assert.match(added, /^phones-[0-9a-z]{8}$/);
  assert.deepEqual(spread.boxes[added], { params: {}, photo: 'n1' });
  assert.deepEqual(changes, ['Added photo n1 to photo set phones as ' + added]);
  const before = apply([{ op: 'add_set_items', spread: 'one', box: 'phones', sources: ['n1'], before: 'phones-a' }]).spread;
  assert.deepEqual(before.sets!.phones.slice(1), ['phones-a', 'phones-b']);
  // Into an empty set, on a page: a new entry in that page's sets.
  const pages = files({ split: true, pages: { left: { definition: 'dayPage', boxes: {} } } });
  const result = apply([{ op: 'add_set_items', spread: 'one', page: 'left', box: 'phones', sources: ['n1', 'n2'] }], pages);
  const keys = result.spread.pages!.left!.sets!.phones;
  assert.deepEqual(keys.map((key) => result.spread.pages!.left!.boxes[key].photo), ['n1', 'n2']);
  assert.deepEqual(result.changes, ['Added 2 photos to photo set phones: ' + keys[0] + ' (n1), ' + keys[1] + ' (n2)']);
  assert.equal(result.files.project.schemaVersion, 7);
});

test('add_set_items is refused as a whole when the set would hold more than its max', () => {
  failure([{ op: 'add_set_items', spread: 'one', box: 'phones', sources: ['n1', 'n2'] }], 'SET_FULL', /at most 3 photos and has 2, so only 1 photo more fits\./);
  // Items beyond max count: a set over its limit takes none.
  failure([{ op: 'add_set_items', spread: 'one', box: 'phones', sources: ['n1'] }], 'SET_FULL', /takes no more/, over());
  failure([{ op: 'add_set_items', spread: 'one', box: 'phones', sources: ['nothing'] }], 'SOURCE_NOT_FOUND');
  failure([{ op: 'add_set_items', spread: 'one', box: 'tablets', sources: ['n1'] }], 'BOX_NOT_FOUND', /has no photo set tablets/);
  failure([{ op: 'add_set_items', spread: 'one', box: 'hero', sources: ['n1'] }], 'BOX_TYPE_MISMATCH', /not a photo set/);
  failure([{ op: 'add_set_items', spread: 'one', box: 'phones', sources: ['n1'], before: 'phones-x' }], 'ITEM_NOT_FOUND', /Did you mean phones-a, phones-b\?/);
  // A set without max takes any number.
  const open = files({ definition: 'twoSets' });
  assert.equal(apply([{ op: 'add_set_items', spread: 'one', box: 'tablets', sources: ['n1', 'n2', 'n3', 'a', 'b'] }], open).spread.sets!.tablets.length, 5);
});

test('remove_set_item removes an item, one beyond max too; the last one takes the set entry and format 7 with it', () => {
  const { spread, changes } = apply([{ op: 'remove_set_item', spread: 'one', box: 'phones', item: 'phones-d' }], over());
  assert.deepEqual(spread.sets!.phones, ['phones-a', 'phones-b', 'phones-c']);
  assert.equal(spread.boxes['phones-d'], undefined);
  assert.deepEqual(changes, ['Removed item phones-d (photo d) from photo set phones']);
  const emptied = apply([{ op: 'remove_set_item', spread: 'one', box: 'phones', item: 'phones-a' }, { op: 'remove_set_item', spread: 'one', box: 'phones', item: 'phones-b' }]);
  assert.equal('sets' in emptied.spread, false);
  assert.equal(projectSchema.parse(emptied.files.project).schemaVersion, 1);
  failure([{ op: 'remove_set_item', spread: 'one', box: 'phones', item: 'hero' }], 'ITEM_NOT_FOUND');
  failure([{ op: 'remove_set_item', spread: 'one', box: 'phones', item: 'phones-bb' }], 'ITEM_NOT_FOUND', /Did you mean phones-b/);
  // A set a layout change set aside can still be emptied.
  const aside = files({ definition: 'plain' });
  assert.deepEqual(apply([{ op: 'remove_set_item', spread: 'one', box: 'phones', item: 'phones-a' }], aside).spread.sets, { phones: ['phones-b'] });
});

test('move_set_item moves an item before another or to the end; items keep their box states', () => {
  const { spread } = apply([{ op: 'move_set_item', spread: 'one', box: 'phones', item: 'phones-d', before: 'phones-a' }], over());
  assert.deepEqual(spread.sets!.phones, ['phones-d', 'phones-a', 'phones-b', 'phones-c']);
  const end = apply([{ op: 'move_set_item', spread: 'one', box: 'phones', item: 'phones-a', before: null }]);
  assert.deepEqual(end.spread.sets!.phones, ['phones-b', 'phones-a']);
  assert.deepEqual(end.spread.boxes['phones-a'].params, { caption: 'A' });
  assert.deepEqual(end.changes, ['Moved item phones-a in photo set phones']);
  // Where it already is: nothing changes.
  assert.deepEqual(apply([{ op: 'move_set_item', spread: 'one', box: 'phones', item: 'phones-b', before: null }]).changes, []);
  failure([{ op: 'move_set_item', spread: 'one', box: 'phones', item: 'phones-a', before: 'phones-a' }], 'INVALID_POSITION');
  failure([{ op: 'move_set_item', spread: 'one', box: 'phones', item: 'phones-a', before: 'hero' }], 'ITEM_NOT_FOUND');
});

test('assign_source and set_crop take an item key, also beyond max; the set ID is no box', () => {
  const { spread } = apply([{ op: 'assign_source', spread: 'one', box: 'phones-a', kind: 'photo', source: 'n1' }]);
  // The photo is replaced; the item keeps its parameters and its place.
  assert.deepEqual(spread.boxes['phones-a'], { params: { caption: 'A' }, photo: 'n1' });
  assert.deepEqual(spread.sets!.phones, ['phones-a', 'phones-b']);
  assert.equal(apply([{ op: 'assign_source', spread: 'one', box: 'phones-d', kind: 'photo', source: 'n1' }], over()).spread.boxes['phones-d'].photo, 'n1');
  failure([{ op: 'assign_source', spread: 'one', box: 'phones-a', kind: 'text', source: 'note' }], 'BOX_TYPE_MISMATCH');
  failure([{ op: 'assign_source', spread: 'one', box: 'phones', kind: 'photo', source: 'n1' }], 'BOX_TYPE_MISMATCH', /add_set_items/);
  failure([{ op: 'assign_source', spread: 'one', box: 'phones-q', kind: 'photo', source: 'n1' }], 'BOX_NOT_FOUND', /has no box phones-q\. Did you mean phones-a, phones-b\?/);
  // A layout without sets says what it said before.
  failure([{ op: 'assign_source', spread: 'two', box: 'nothing', kind: 'photo', source: 'n1' }], 'BOX_NOT_FOUND', /^Layout days has no box nothing\.$/);
  const cropped = apply([{ op: 'set_crop', spread: 'one', box: 'phones-d', centerX: .4, centerY: .6, zoom: 1.5 }], over()).spread;
  assert.deepEqual(cropped.boxes['phones-d'].crops, { days: { centerX: .4, centerY: .6, zoom: 1.5 } });
  failure([{ op: 'set_crop', spread: 'one', box: 'phones', centerX: .5, centerY: .5, zoom: 1 }], 'BOX_TYPE_MISMATCH');
  // A parameter of the set, on one item.
  assert.equal(apply([{ op: 'set_parameter', scope: 'box', spread: 'one', owner: 'phones-d', key: 'caption', value: 'D' }], over()).spread.boxes['phones-d'].params.caption, 'D');
});

test('clear_box removes an item, and on the set ID every item of the set', () => {
  const { spread, changes } = apply([{ op: 'clear_box', spread: 'one', box: 'phones-a' }]);
  assert.deepEqual(spread.sets, { phones: ['phones-b'] });
  assert.equal(spread.boxes['phones-a'], undefined);
  assert.deepEqual(changes, ['Removed item phones-a (photo a) from photo set phones']);
  const all = apply([{ op: 'clear_box', spread: 'one', box: 'phones' }], over());
  assert.equal('sets' in all.spread, false);
  assert.deepEqual(Object.keys(all.spread.boxes), ['hero']);
  assert.deepEqual(all.changes, ['Cleared photo set phones (4 photos)']);
  // An empty set: nothing to clear.
  assert.deepEqual(apply([{ op: 'clear_box', spread: 'two', box: 'phones' }]).changes, []);
  // A fixed box as before.
  assert.deepEqual(apply([{ op: 'clear_box', spread: 'one', box: 'hero' }]).spread.boxes.hero, { params: {} });
});

test('swap_content follows dragging: reorder within a set, swap with a filled box or another set, move into an empty box', () => {
  // Two items of one set change places; each keeps its parameters and crops.
  const reorder = apply([{ op: 'swap_content', from: { spread: 'one', box: 'phones-a' }, to: { spread: 'one', box: 'phones-b' } }]);
  assert.deepEqual(reorder.spread.sets!.phones, ['phones-b', 'phones-a']);
  assert.deepEqual(reorder.spread.boxes['phones-a'], files().project.spreads[0].boxes['phones-a']);
  assert.deepEqual(reorder.changes, ['Swapped the places of phones-a and phones-b in photo set phones']);
  // An item and a filled photo box exchange photos, either way round; the item keeps its parameters.
  for (const [from, to] of [['phones-a', 'hero'], ['hero', 'phones-a']]) {
    const swapped = apply([{ op: 'swap_content', from: { spread: 'one', box: from }, to: { spread: 'one', box: to } }]).spread;
    assert.equal(swapped.boxes.hero.photo, 'a');
    assert.deepEqual(swapped.boxes['phones-a'], { params: { caption: 'A' }, photo: 'h' });
    assert.deepEqual(swapped.sets!.phones, ['phones-a', 'phones-b']);
  }
  // An item onto an empty photo box moves there and leaves its set, on another spread too.
  const moved = apply([{ op: 'swap_content', from: { spread: 'one', box: 'phones-b' }, to: { spread: 'two', box: 'hero' } }]);
  assert.deepEqual(moved.spread.sets!.phones, ['phones-a']);
  assert.equal(moved.spread.boxes['phones-b'], undefined);
  assert.equal(moved.files.project.spreads[1].boxes.hero.photo, 'b');
  assert.deepEqual(moved.changes, ['Moved item phones-b of photo set phones to hero']);
  // The only item of a set into an empty box: the set entry goes.
  const last = apply([{ op: 'swap_content', from: { spread: 'one', box: 'phones-a' }, to: { spread: 'one', box: 'hero' } }],
    files({ boxes: { hero: { params: {} }, 'phones-a': item('a') }, sets: { phones: ['phones-a'] } }));
  assert.equal('sets' in last.spread, false);
  assert.equal(last.spread.boxes.hero.photo, 'a');
  // An empty box is no source, and the set ID no box.
  failure([{ op: 'swap_content', from: { spread: 'two', box: 'hero' }, to: { spread: 'one', box: 'phones-a' } }], 'EMPTY_BOX');
  failure([{ op: 'swap_content', from: { spread: 'one', box: 'phones-a' }, to: { spread: 'one', box: 'phones' } }], 'BOX_TYPE_MISMATCH');
  failure([{ op: 'swap_content', from: { spread: 'one', box: 'phones-a' }, to: { spread: 'one', box: 'story' } }], 'BOX_TYPE_MISMATCH');
  // Items of two sets exchange photos; an item beyond max is reached too.
  const two = files({ definition: 'twoSets', boxes: { 'phones-a': item('a'), 'tablets-t': item('t') }, sets: { phones: ['phones-a'], tablets: ['tablets-t'] } });
  two.photoIndex.t = { path: 'photos/t.jpg' };
  const sets = apply([{ op: 'swap_content', from: { spread: 'one', box: 'tablets-t' }, to: { spread: 'one', box: 'phones-a' } }], two).spread;
  assert.deepEqual([sets.boxes['phones-a'].photo, sets.boxes['tablets-t'].photo], ['t', 'a']);
  assert.deepEqual(apply([{ op: 'swap_content', from: { spread: 'one', box: 'phones-d' }, to: { spread: 'one', box: 'phones-a' } }], over()).spread.sets!.phones,
    ['phones-d', 'phones-b', 'phones-c', 'phones-a']);
});

test('duplicating, clearing a page of and swapping the pages of a spread carry its sets', () => {
  const copy = apply([{ op: 'duplicate_spread', spread: 'one' }]);
  const [original, duplicate] = copy.files.project.spreads;
  // Keys are unique within a spread only (newSetItemKey), so the copy keeps them.
  assert.deepEqual(duplicate.sets, original.sets);
  assert.deepEqual(duplicate.boxes, original.boxes);
  const pages = files({ split: true, pages: { left: { definition: 'dayPage', boxes: { 'phones-l': item('a') }, sets: { phones: ['phones-l'] } },
    right: { definition: 'dayPage', boxes: {} } } });
  const swapped = apply([{ op: 'swap_pages', spread: 'one' }], pages).spread;
  assert.deepEqual(swapped.pages!.right!.sets, { phones: ['phones-l'] });
  const cleared = apply([{ op: 'clear_page', spread: 'one', page: 'right' }], files({ split: true, pages: { left: { definition: 'dayPage', boxes: {} },
    right: { definition: 'dayPage', boxes: { 'phones-r': item('a') }, sets: { phones: ['phones-r'] } } } })).spread;
  // The blank page keeps the set for its next layout.
  assert.deepEqual(cleared.pages!.right!.sets, { phones: ['phones-r'] });
  assert.equal(cleared.pages!.right!.definition, undefined);
  // A set kept on a blank page has no layout to look up, and is still reordered and emptied.
  const blank = () => files({ split: true, pages: { left: { definition: 'dayPage', boxes: {} },
    right: { boxes: { 'phones-r': item('a'), 'phones-s': item('b') }, sets: { phones: ['phones-r', 'phones-s'] } } } });
  assert.deepEqual(apply([{ op: 'move_set_item', spread: 'one', page: 'right', box: 'phones', item: 'phones-r', before: null }], blank()).spread.pages!.right!.sets,
    { phones: ['phones-s', 'phones-r'] });
  const emptiedBlank = apply([{ op: 'remove_set_item', spread: 'one', page: 'right', box: 'phones', item: 'phones-r' },
    { op: 'remove_set_item', spread: 'one', page: 'right', box: 'phones', item: 'phones-s' }], blank()).spread.pages!.right!;
  assert.equal(emptiedBlank.sets, undefined);
  assert.deepEqual(emptiedBlank.boxes, {});
  failure([{ op: 'add_set_items', spread: 'one', page: 'right', box: 'phones', sources: ['n1'] }], 'LAYOUT_NOT_FOUND', undefined, blank());
  // Removing a photo takes its items; replacing it keeps them.
  assert.deepEqual(apply([{ op: 'remove_sources', kind: 'photo', sources: ['a'] }]).spread.sets, { phones: ['phones-b'] });
  const replaced = apply([{ op: 'replace_source', source: 'a', with: 'n1' }]);
  assert.equal(replaced.spread.boxes['phones-a'].photo, 'n1');
  assert.match(replaced.changes[0], /1 box shown and 0 set aside/);
});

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
