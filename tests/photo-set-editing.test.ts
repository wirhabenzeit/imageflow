import assert from 'node:assert/strict';
import { test } from 'node:test';
import { describeLayoutChange, dragContent, keptOutside, planLayoutChange, shownBoxes, switchLayout } from '../src/layouts';
import type { Layout, Layouts } from '../src/layouts';
import { discardKeptContent, keepSets, keptItems } from '../src/page-editor';
import { swapSetItems, takePhotoOut } from '../src/photo-sets';
import { scopeSpread, spreadSchema, storesGatedSets } from '../src/project';
import type { SpreadState } from '../src/project';
import { applySourcePlan, placeImported, placementNotice, sourcePlacements, sourcePlan } from '../src/source-placement';
import type { SourceRef } from '../src/source-items';

// Photo sets (issue 423, step 3): editing. Dropping appends, removing a photo removes the item, dragging reorders or
// moves between a set and a fixed box, and switching, splitting and merging carry a set like a box ID.

const item = (photo: string, params: Record<string, string> = {}) => ({ photo, params });
const photos = (...ids: string[]): SourceRef[] => ids.map((id) => ({ kind: 'photo', id }));
const days: Layout = { label: 'Day by day', span: 'spread', parameters: {}, elements: {}, boxes: {
  hero: { type: 'photo', label: 'Hero', parameters: {} },
  phones: { type: 'photoSet', label: 'Phone photos', parameters: { caption: { type: 'string', label: 'Caption', default: '' } }, max: 3 },
  story: { type: 'markdown', label: 'Story', parameters: {} },
} };
const dayPage: Layout = { ...days, label: 'Day page', span: 'page' };
const plain: Layout = { label: 'Plain', span: 'spread', parameters: {}, elements: {}, boxes: { hero: { type: 'photo', label: 'Hero', parameters: {} } } };
const plainPage: Layout = { ...plain, label: 'Plain page', span: 'page' };
const layouts: Layouts = { days, dayPage, plain, plainPage };
const sheet = (extra: Record<string, unknown> = {}) => spreadSchema.parse({ id: 'one', definition: 'days', params: {}, elements: {},
  boxes: { hero: item('h'), 'phones-a': item('a', { caption: 'A' }), 'phones-b': item('b') }, sets: { phones: ['phones-a', 'phones-b'] }, ...extra }) as SpreadState;
const valid = (state: unknown) => assert.equal(spreadSchema.safeParse(state).error?.issues[0].message, undefined);

test('a drop on the sheet fills empty fixed boxes, then the first set with room, up to its max', () => {
  const state = sheet({ boxes: { 'phones-a': item('a') }, sets: { phones: ['phones-a'] } });
  const plan = sourcePlan(days, state, photos('p1', 'p2', 'p3', 'p4'));
  assert.deepEqual(plan.boxes.map(({ box, source }) => [box, source.id]), [['hero', 'p1']]);
  assert.deepEqual(plan.set, { id: 'phones', photos: ['p2', 'p3'] });
  assert.deepEqual(plan.full, { set: 'phones', label: 'Phone photos', max: 3 });
  assert.equal(placementNotice(plan, 4, false), 'Placed 3 of 4 assets; photo set Phone photos is full');
  applySourcePlan(state, plan, layouts, state);
  assert.equal(state.boxes.hero.photo, 'p1');
  assert.equal(state.sets!.phones.length, 3);
  assert.deepEqual(state.sets!.phones.slice(1).map((key) => state.boxes[key].photo), ['p2', 'p3']);
  // Keys of one batch are new and distinct.
  assert.equal(new Set(state.sets!.phones).size, 3);
  for (const key of state.sets!.phones.slice(1)) assert.match(key, /^phones-[0-9a-z]{8}$/);
  valid(state);
});

test('a drop on an item or on the set target appends and never replaces; a full set places nothing', () => {
  const state = sheet({ boxes: { 'phones-a': item('a') }, sets: { phones: ['phones-a'] } });
  for (const target of ['phones-a', 'phones']) {
    const plan = sourcePlan(days, state, [...photos('p1'), { kind: 'text', id: 't' }], target);
    assert.deepEqual(plan.set, { id: 'phones', photos: ['p1'] }, target);
    // The empty hero stays empty; a text still fills the empty Markdown box.
    assert.deepEqual(plan.boxes.map(({ box }) => box), ['story']);
  }
  const full = sheet({ boxes: { hero: item('h'), 'phones-a': item('a'), 'phones-b': item('b'), 'phones-c': item('c'), 'phones-d': item('d') },
    sets: { phones: ['phones-a', 'phones-b', 'phones-c', 'phones-d'] } });
  const plan = sourcePlan(days, full, photos('p1'), 'phones-a');
  assert.equal(plan.set, undefined);
  assert.equal(placementNotice(plan, 1, false), 'Photo set Phone photos is full: it holds at most 3 photos.');
  // On a set already over its max, a sheet drop finds no room either.
  assert.equal(placementNotice(sourcePlan(days, full, photos('p1')), 1, false), 'Photo set Phone photos is full: it holds at most 3 photos.');
});

test('a layout without sets places exactly as before', () => {
  const state = sheet({ definition: 'plain', boxes: {}, sets: undefined });
  for (const target of [undefined, 'hero']) {
    const plan = sourcePlan(plain, state, photos('p1', 'p2'), target);
    assert.deepEqual(plan, { boxes: sourcePlacements(plain.boxes, state.boxes, photos('p1', 'p2'), target) });
    assert.equal(placementNotice(plan, 2, false), 'Placed 1 of 2 assets');
  }
  assert.equal(placementNotice({ boxes: [] }, 1, true), 'There are no empty matching boxes on the cover.');
});

test('taking a photo out removes an item and empties a fixed box', () => {
  const state = sheet();
  takePhotoOut(state, 'phones-a');
  assert.deepEqual(state.sets, { phones: ['phones-b'] });
  assert.equal(state.boxes['phones-a'], undefined);
  takePhotoOut(state, 'hero');
  assert.deepEqual(state.boxes.hero, { params: {} });
  takePhotoOut(state, 'nothing');
  assert.equal('nothing' in state.boxes, false);
  takePhotoOut(state, 'phones-b');
  assert.equal('sets' in state, false);
  valid(state);
});

test('a page edited through its scoped view keeps the sets the view changed', () => {
  const spread = sheet({ split: true, pages: { left: { definition: 'dayPage', boxes: { 'phones-x': item('x') }, sets: { phones: ['phones-x'] } } } });
  const view = scopeSpread(spread, 'left')!;
  takePhotoOut(view, 'phones-x');
  keepSets(spread, 'left', view);
  assert.equal('sets' in spread.pages!.left!, false);
  const again = scopeSpread(spread, 'left')!;
  applySourcePlan(again, sourcePlan(dayPage, again, photos('p'), 'phones'), layouts, spread);
  keepSets(spread, 'left', again);
  assert.equal(spread.pages!.left!.sets!.phones.length, 1);
  valid(spread);
});

test('dragging an item onto another of its set swaps their places; box states stay with their keys', () => {
  const state = sheet();
  assert.equal(swapSetItems(state, 'phones-a', 'phones-b'), true);
  assert.deepEqual(state.sets!.phones, ['phones-b', 'phones-a']);
  assert.deepEqual(state.boxes['phones-a'], item('a', { caption: 'A' }));
  assert.equal(swapSetItems(state, 'phones-a', 'hero'), false);
  // The same through dragContent, and onto the set's own target: to the end.
  dragContent(state, 'phones-a', state, { box: 'phones-b' }, days, layouts, state);
  assert.deepEqual(state.sets!.phones, ['phones-a', 'phones-b']);
  dragContent(state, 'phones-a', state, { set: 'phones' }, days, layouts, state);
  assert.deepEqual(state.sets!.phones, ['phones-b', 'phones-a']);
  valid(state);
});

test('a drag within a set of a page reorders it, also through two views of that page', () => {
  // The editor reads a page through scopeSpread, a copy made anew each time that shares the page's boxes and sets.
  const spread = spreadSchema.parse({ id: 'one', definition: 'plain', params: {}, elements: {}, boxes: {}, split: true, pages: { left: { definition: 'dayPage', params: {}, elements: {},
    boxes: { 'phones-a': { ...item('a', { caption: 'A' }), crops: { dayPage: { centerX: .2, centerY: .3, zoom: 2 } } }, 'phones-b': item('b') }, sets: { phones: ['phones-a', 'phones-b'] } } } });
  const page = () => scopeSpread(spread, 'left')!;
  const before = structuredClone(spread.pages!.left!.boxes);
  assert.deepEqual(dragContent(page(), 'phones-a', page(), { box: 'phones-b' }, dayPage, layouts, spread), {});
  assert.deepEqual(spread.pages!.left!.sets, { phones: ['phones-b', 'phones-a'] });
  assert.deepEqual(spread.pages!.left!.boxes, before, 'each item keeps its parameters and crops');
  assert.deepEqual(dragContent(page(), 'phones-b', page(), { set: 'phones' }, dayPage, layouts, spread), {});
  assert.deepEqual(spread.pages!.left!.sets, { phones: ['phones-a', 'phones-b'] });
  assert.deepEqual(spread.pages!.left!.boxes, before);
  valid(spread);
});

test('an item and a fixed box: swap with a filled box, move into an empty one, append from a fixed box', () => {
  const filled = sheet();
  filled.boxes['phones-a'].focus = { centerX: .2, centerY: .3 };
  assert.deepEqual(dragContent(filled, 'phones-a', filled, { box: 'hero' }, days, layouts, filled), { swapped: 'h' });
  assert.deepEqual(filled.boxes.hero, { photo: 'a', focus: { centerX: .2, centerY: .3 }, params: {} });
  assert.deepEqual(filled.boxes['phones-a'], { photo: 'h', params: { caption: 'A' } });
  valid(filled);

  const empty = sheet({ boxes: { hero: { params: { x: '1' } }, 'phones-a': { ...item('a', { caption: 'A' }), rotation: 90 }, 'phones-b': item('b') } });
  assert.deepEqual(dragContent(empty, 'phones-a', empty, { box: 'hero' }, days, layouts, empty), {});
  assert.deepEqual(empty.boxes.hero, { params: { x: '1' }, photo: 'a', rotation: 90 });
  assert.deepEqual(empty.sets, { phones: ['phones-b'] });
  assert.equal(empty.boxes['phones-a'], undefined);
  valid(empty);

  // A fixed box's photo onto an item or the target joins the set as a new item; the box is left empty.
  for (const target of [{ box: 'phones-b' }, { set: 'phones' }]) {
    const state = sheet();
    assert.deepEqual(dragContent(state, 'hero', state, target, days, layouts, state), {});
    assert.deepEqual(state.boxes.hero, { params: {} });
    assert.equal(state.sets!.phones.length, 3);
    assert.equal(state.boxes[state.sets!.phones[2]].photo, 'h');
    valid(state);
  }
  // Not into a full set: nothing changes.
  const full = sheet({ boxes: { hero: item('h'), 'phones-a': item('a'), 'phones-b': item('b'), 'phones-c': item('c') }, sets: { phones: ['phones-a', 'phones-b', 'phones-c'] } });
  const before = structuredClone(full);
  assert.deepEqual(dragContent(full, 'hero', full, { set: 'phones' }, days, layouts, full), { full: 'phones' });
  assert.deepEqual(full, before);
});

test('items of two different sets swap content; between fixed boxes it is swapContent', () => {
  const twoSets: Layout = { ...days, boxes: { ...days.boxes, tablets: { type: 'photoSet', label: 'Tablet photos', parameters: {} } } };
  const state = sheet({ boxes: { 'phones-a': item('a'), 'tablets-t': item('t') }, sets: { phones: ['phones-a'], tablets: ['tablets-t'] } });
  assert.deepEqual(dragContent(state, 'phones-a', state, { box: 'tablets-t' }, twoSets, { twoSets }, state), { swapped: 't' });
  assert.equal(state.boxes['phones-a'].photo, 't');
  assert.equal(state.boxes['tablets-t'].photo, 'a');
  // An item of one page onto the same set's item on the other page: two sets, so they swap.
  const spread = sheet({ split: true, pages: { left: { definition: 'dayPage', boxes: { 'phones-l': item('l') }, sets: { phones: ['phones-l'] } },
    right: { definition: 'dayPage', boxes: { 'phones-r': item('r') }, sets: { phones: ['phones-r'] } } } });
  const left = spread.pages!.left!, right = spread.pages!.right!;
  assert.deepEqual(dragContent(left, 'phones-l', right, { box: 'phones-r' }, dayPage, layouts, spread), { swapped: 'r' });
  assert.equal(right.boxes['phones-r'].photo, 'l');
  const fixed = { params: {}, elements: {}, definition: 'plain', boxes: { hero: item('h'), other: item('o') } } as never as SpreadState;
  assert.deepEqual(dragContent(fixed, 'hero', fixed, { box: 'other' }, plain, layouts, fixed), { swapped: 'o' });
  assert.deepEqual(fixed.boxes, { hero: item('o'), other: item('h') });
});

test('an import onto a set appends every photo up to max; onto an item it replaces that item', () => {
  const declared = { days: { boxes: { hero: { type: 'photo' }, phones: { type: 'photoSet', max: 3 } } } };
  const state = sheet();
  assert.deepEqual(placeImported(state, undefined, 'phones', 'photo', ['p1', 'p2'], declared), { placed: 1, set: 'phones' });
  assert.equal(state.sets!.phones.length, 3);
  assert.deepEqual(placeImported(state, undefined, 'phones-a', 'photo', ['p9'], declared), { placed: 1 });
  assert.deepEqual(state.boxes['phones-a'], item('p9', { caption: 'A' }));
  assert.deepEqual(state.sets!.phones.slice(0, 2), ['phones-a', 'phones-b']);
  valid(state);
  // A page target, and its first set.
  const spread = sheet({ split: true, pages: { right: { definition: 'days', boxes: {} } } });
  assert.deepEqual(placeImported(spread, 'right', 'phones', 'photo', ['p1'], declared), { placed: 1, set: 'phones' });
  assert.equal(spread.pages!.right!.sets!.phones.length, 1);
  valid(spread);
  assert.equal(placeImported(spread, 'left', 'hero', 'photo', ['p'], declared), undefined);
  // While sets are gated the save refuses such a book, and the editor and import say so first.
  assert.equal(storesGatedSets({ spreads: [spread] }), true);
});

test('switching to a layout without the set sets it aside as one entry, and switching back shows it again', () => {
  const state = sheet();
  const change = switchLayout(state, 'plain', layouts);
  assert.deepEqual(change.kept, { photo: 2, text: 0 });
  assert.equal(describeLayoutChange(change), '2 photos set aside');
  assert.deepEqual(state.sets, { phones: ['phones-a', 'phones-b'] });
  const kept = keptItems(state, layouts);
  assert.equal(kept.length, 1);
  assert.deepEqual({ id: kept[0].id, items: kept[0].items, label: kept[0].label, source: kept[0].source }, { id: 'phones', items: ['phones-a', 'phones-b'], label: 'Phone photos', source: 'a' });
  // Asset usage still reports each item's photo as set aside.
  assert.deepEqual(keptOutside(state, layouts).map(({ id }) => id), ['phones-a', 'phones-b']);
  const back = switchLayout(state, 'days', layouts);
  assert.deepEqual(back.restored, { photo: 2, text: 0 });
  assert.deepEqual(shownBoxes(state, days), ['hero', 'phones-a', 'phones-b']);
  valid(state);
});

test('items beyond max belong to the set, not to Set aside, though asset usage reports them; Discard drops a whole set', () => {
  const over = sheet({ boxes: { 'phones-a': item('a'), 'phones-b': item('b'), 'phones-c': item('c'), 'phones-d': item('d') },
    sets: { phones: ['phones-a', 'phones-b', 'phones-c', 'phones-d'] } });
  assert.deepEqual(keptOutside(over, layouts).map(({ id }) => id), ['phones-d']);
  assert.deepEqual(keptItems(over, layouts), []);
  over.definition = 'plain';
  const [entry] = keptItems(over, layouts);
  assert.deepEqual(entry.items, ['phones-a', 'phones-b', 'phones-c', 'phones-d']);
  assert.equal(discardKeptContent(over, entry), true);
  assert.equal('sets' in over, false);
  assert.deepEqual(over.boxes, {});
  valid(over);
});

test('merging two pages with the same set concatenates them, the selected side first, replacing nothing', () => {
  const pages = () => sheet({ boxes: { 'phones-s': item('s') }, sets: { phones: ['phones-s'] }, split: true, pages: {
    left: { definition: 'dayPage', boxes: { 'phones-l': item('l') }, sets: { phones: ['phones-l'] } },
    right: { definition: 'dayPage', boxes: { 'phones-r': item('r'), 'phones-q': item('q') }, sets: { phones: ['phones-r', 'phones-q'] } } } });
  const right = pages();
  const change = switchLayout(right, { definition: 'days', side: 'right' }, layouts);
  // The spread's own remembered items follow the moved ones, as on a split.
  assert.deepEqual(right.sets, { phones: ['phones-r', 'phones-q', 'phones-l', 'phones-s'] });
  assert.equal(right.displaced, undefined);
  assert.equal('sets' in right.pages!.left!, false);
  assert.equal('sets' in right.pages!.right!, false);
  assert.deepEqual(change.replaced, []);
  assert.deepEqual(change.carried, { photo: 3, text: 0 });
  valid(right);
  const left = pages();
  switchLayout(left, 'days', layouts);
  assert.deepEqual(left.sets!.phones, ['phones-l', 'phones-r', 'phones-q', 'phones-s']);
  valid(left);
});

test('splitting gives the set to the chosen side, in front of what that page remembers', () => {
  const spread = sheet({ pages: { left: { definition: 'plainPage', boxes: { 'phones-m': item('m') }, sets: { phones: ['phones-m'] } } } });
  const change = switchLayout(spread, { definition: 'dayPage', page: 'left' }, layouts);
  assert.deepEqual(spread.pages!.left!.sets, { phones: ['phones-a', 'phones-b', 'phones-m'] });
  assert.deepEqual(spread.pages!.left!.boxes['phones-a'], item('a', { caption: 'A' }));
  assert.equal('sets' in spread, false);
  assert.equal(spread.displaced?.some(({ box }) => box.startsWith('phones')) ?? false, false);
  assert.ok(change.moves.some(({ label, to }) => label === 'Phone photos' && to === 'left'));
  valid(spread);
  // The other side, without the set in its layout, takes none; merging back returns them to the spread.
  switchLayout(spread, 'days', layouts);
  assert.deepEqual(spread.sets, { phones: ['phones-a', 'phones-b', 'phones-m'] });
  valid(spread);
});

test('concatenation re-keys an item whose key the target state holds already', () => {
  // A key may be an item in two states (generation avoids it, but a book may hold it).
  const spread = sheet({ boxes: { 'phones-a': item('a') }, sets: { phones: ['phones-a'] }, split: true, pages: {
    left: { definition: 'dayPage', boxes: { 'phones-a': item('x') }, sets: { phones: ['phones-a'] } } } });
  switchLayout(spread, 'days', layouts);
  const [moved, kept] = spread.sets!.phones;
  assert.equal(kept, 'phones-a');
  assert.match(moved, /^phones-[0-9a-z]{8}$/);
  assert.equal(spread.boxes[moved].photo, 'x');
  assert.equal(spread.boxes['phones-a'].photo, 'a');
  valid(spread);
});

test('planning a change does not touch the spread, and counts items as photos', () => {
  const state = sheet();
  const before = structuredClone(state);
  assert.equal(describeLayoutChange(planLayoutChange(state, { definition: 'dayPage', page: 'right' }, layouts)), 'Hero and Phone photos move to the right page · left page becomes blank');
  assert.deepEqual(state, before);
});
