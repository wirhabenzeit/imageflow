import assert from 'node:assert/strict';
import { test } from 'node:test';
import { projectSchema } from '../src/project';
import { mergeBookStates } from '../src/sync-merge';
import type { MergeManifestInput, MergeSide } from '../src/sync-merge';

// Photo sets (issue 423, step 4): a 3-way sync merge of `sets`. Each set's order merges over the items whose box
// survived the box merge, so an item ends up in both `sets` and `boxes` or in neither.

type State = { boxes: Record<string, unknown>; sets?: Record<string, string[]>; pages?: Record<string, unknown> };
const item = (photo: string, extra: Record<string, unknown> = {}) => ({ photo, params: {}, ...extra });
const photos = Object.fromEntries(['a', 'b', 'c', 'd', 'e', 'f', 'h'].map((id) => [id, { path: 'photos/' + id + '.jpg' }]));
const state = (spread: Partial<State> = {}): State => ({
  boxes: { hero: item('h'), 'phones-a': item('a'), 'phones-b': item('b'), 'phones-c': item('c') }, sets: { phones: ['phones-a', 'phones-b', 'phones-c'] }, ...spread });
const book = (spread: State, photoIndex: Record<string, unknown> = photos): MergeManifestInput => ({
  project: { schemaVersion: 7, title: 'Sets', template: { id: 't', version: '1' }, params: {}, texts: {}, files: {},
    spreads: [{ id: 'one', definition: 'days', params: {}, elements: {}, ...structuredClone(spread) }] },
  photos: structuredClone(photoIndex), content: {} });
function merge(base: State, local: State, remote: State, options: { prefer?: MergeSide; byId?: Record<string, MergeSide>; localPhotos?: Record<string, unknown> } = {}) {
  const result = mergeBookStates({ base: book(base), local: book(local, options.localPhotos), remote: book(remote), prefer: options.prefer,
    ...(options.byId ? { choices: { byId: options.byId } } : {}) });
  assert.ok(result.ok, result.ok ? '' : result.reason);
  // Every merged book satisfies the schema, set rules included.
  assert.equal(projectSchema.safeParse(result.project).success, true);
  const [spread] = result.project.spreads;
  // An item is in both sets and boxes: every key of a set has a box with a photo.
  for (const states of [spread, spread.pages?.left, spread.pages?.right]) for (const key of Object.values(states?.sets ?? {}).flat()) assert.ok(states!.boxes[key]?.photo, key);
  return { spread, conflicts: result.conflicts, project: result.project };
}
const without = (record: Record<string, unknown>, ...keys: string[]) => Object.fromEntries(Object.entries(record).filter(([key]) => !keys.includes(key)));

test('an item removed on one Mac and edited on the other stays where it was exactly when its box does', () => {
  const base = state();
  const removed = state({ boxes: without(base.boxes, 'phones-b'), sets: { phones: ['phones-a', 'phones-c'] } });
  const edited = state({ boxes: { ...base.boxes, 'phones-b': item('b', { crops: { days: { centerX: .1, centerY: .2, zoom: 2 } }, params: { caption: 'B' } }) } });
  // By default the edited box is kept, and so is the item, in its place.
  const kept = merge(base, removed, edited);
  assert.deepEqual(kept.spread.sets, { phones: ['phones-a', 'phones-b', 'phones-c'] });
  assert.deepEqual(kept.spread.boxes['phones-b'].params, { caption: 'B' });
  const [conflict] = kept.conflicts;
  assert.equal(conflict.kind, 'box');
  assert.match(conflict.label, /box “phones-b” \(removed on one Mac, edited on the other; kept\)/);
  // Choosing Removed takes it out of both.
  const gone = merge(base, removed, edited, { byId: { [conflict.id]: 'local' } });
  assert.deepEqual(gone.spread.sets, { phones: ['phones-a', 'phones-c'] });
  assert.equal(gone.spread.boxes['phones-b'], undefined);
  // The other way round, the same.
  assert.deepEqual(merge(base, edited, removed).spread.sets, { phones: ['phones-a', 'phones-b', 'phones-c'] });
  // The last item of a set kept by its edit brings its set entry back.
  const one = state({ boxes: { 'phones-a': item('a') }, sets: { phones: ['phones-a'] } });
  const emptied = state({ boxes: {}, sets: undefined });
  const cropped = state({ boxes: { 'phones-a': item('a', { focus: { centerX: .3, centerY: .3 } }) }, sets: { phones: ['phones-a'] } });
  assert.deepEqual(merge(one, emptied, cropped).spread.sets, { phones: ['phones-a'] });
  const dropped = merge(one, emptied, cropped, { byId: { 'box:spreads/one/boxes/phones-a': 'local' } }).spread;
  assert.equal('sets' in dropped, false);
  assert.deepEqual(dropped.boxes, {});
});

test('items both Macs add are all kept, the preferred side first; a reorder merges with an addition or a removal', () => {
  const base = state();
  const local = state({ boxes: { ...base.boxes, 'phones-l': item('d') }, sets: { phones: ['phones-a', 'phones-b', 'phones-c', 'phones-l'] } });
  const remote = state({ boxes: { ...base.boxes, 'phones-r': item('e') }, sets: { phones: ['phones-a', 'phones-b', 'phones-c', 'phones-r'] } });
  const both = merge(base, local, remote);
  assert.deepEqual(both.spread.sets, { phones: ['phones-a', 'phones-b', 'phones-c', 'phones-r', 'phones-l'] });
  assert.deepEqual(both.conflicts, []);
  assert.deepEqual(merge(base, local, remote, { prefer: 'local' }).spread.sets!.phones.slice(3), ['phones-l', 'phones-r']);
  // One Mac reorders, the other adds and removes.
  const reordered = state({ sets: { phones: ['phones-c', 'phones-a', 'phones-b'] } });
  const changed = state({ boxes: { ...without(base.boxes, 'phones-a'), 'phones-n': item('f') }, sets: { phones: ['phones-b', 'phones-n', 'phones-c'] } });
  const merged = merge(base, reordered, changed);
  assert.deepEqual(merged.spread.sets, { phones: ['phones-c', 'phones-b', 'phones-n'] });
  assert.equal(merged.spread.boxes['phones-a'], undefined);
  assert.deepEqual(merged.conflicts, []);
  // Both move the same item to different places: one order wins, and the conflict says so.
  const five = state({ boxes: { ...base.boxes, 'phones-d': item('d'), 'phones-e': item('e') }, sets: { phones: ['phones-a', 'phones-b', 'phones-c', 'phones-d', 'phones-e'] } });
  const first = { ...five, sets: { phones: ['phones-e', 'phones-a', 'phones-b', 'phones-c', 'phones-d'] } };
  const middle = { ...five, sets: { phones: ['phones-a', 'phones-b', 'phones-e', 'phones-c', 'phones-d'] } };
  const moved = merge(five, first, middle);
  assert.deepEqual(moved.spread.sets!.phones, ['phones-a', 'phones-b', 'phones-e', 'phones-c', 'phones-d']);
  assert.deepEqual(moved.conflicts.map(({ kind, label, winner }) => [kind, label, winner]), [['spread-field', 'Spread “one” → photo set “phones” order', 'remote']]);
});

test('a set on one side only, a set emptied on one side, and the same merge on a page', () => {
  const base = state({ boxes: { hero: item('h') }, sets: undefined });
  // A set the other Mac did not have yet, while it changed something else.
  const added = state({ boxes: { hero: item('h'), 'phones-n': item('a') }, sets: { phones: ['phones-n'] } });
  const titled = state({ boxes: { hero: item('h', { params: { caption: 'Hero' } }) }, sets: undefined });
  assert.deepEqual(merge(base, added, titled).spread.sets, { phones: ['phones-n'] });
  // One Mac empties the set, the other adds an item to it: the new item stays, the removed ones go.
  const full = state();
  const empty = state({ boxes: { hero: item('h') }, sets: undefined });
  const grown = state({ boxes: { ...full.boxes, 'phones-n': item('d') }, sets: { phones: ['phones-a', 'phones-b', 'phones-c', 'phones-n'] } });
  const merged = merge(full, empty, grown);
  assert.deepEqual(merged.spread.sets, { phones: ['phones-n'] });
  assert.deepEqual(Object.keys(merged.spread.boxes).sort(), ['hero', 'phones-n']);
  // Both empty it: no entry and no sets.
  assert.equal('sets' in merge(full, empty, state({ boxes: { hero: item('h', { params: { caption: 'x' } }) }, sets: undefined })).spread, false);
  // On a page, as on the spread.
  const page = (sets: State['sets'], boxes: Record<string, unknown>) => state({ boxes: { hero: item('h') }, sets: undefined, pages: { left: { definition: 'days', params: {}, elements: {}, boxes, sets } } });
  const pageBase = page({ phones: ['phones-a', 'phones-b'] }, { 'phones-a': item('a'), 'phones-b': item('b') });
  const pageRemoved = page({ phones: ['phones-b'] }, { 'phones-b': item('b') });
  const pageEdited = page({ phones: ['phones-a', 'phones-b'] }, { 'phones-a': item('a', { params: { caption: 'A' } }), 'phones-b': item('b') });
  const pageAdded = page({ phones: ['phones-a', 'phones-b', 'phones-n'] }, { 'phones-a': item('a'), 'phones-b': item('b'), 'phones-n': item('c') });
  assert.deepEqual(merge(pageBase, pageRemoved, pageEdited).spread.pages!.left!.sets, { phones: ['phones-a', 'phones-b'] });
  assert.deepEqual(merge(pageBase, pageRemoved, pageAdded).spread.pages!.left!.sets, { phones: ['phones-b', 'phones-n'] });
});

test('a photo removed on one Mac takes the items that held it, after the sets merged', () => {
  const base = state();
  // This Mac removed photo b from the book (and so its item); the other Mac moved that item to the front.
  const removed = state({ boxes: without(base.boxes, 'phones-b'), sets: { phones: ['phones-a', 'phones-c'] } });
  const moved = state({ sets: { phones: ['phones-b', 'phones-a', 'phones-c'] } });
  const merged = merge(base, removed, moved, { localPhotos: without(photos, 'b') });
  assert.deepEqual(merged.spread.sets, { phones: ['phones-a', 'phones-c'] });
  // The other Mac adds an item with the photo this Mac removed: the referenced photo is kept by default, or with
  // Removed chosen, the item goes and the set stays valid.
  const added = state({ boxes: { ...base.boxes, 'phones-n': item('b') }, sets: { phones: ['phones-a', 'phones-b', 'phones-c', 'phones-n'] } });
  const keptPhoto = merge(base, removed, added, { localPhotos: without(photos, 'b') });
  assert.deepEqual(keptPhoto.spread.sets, { phones: ['phones-a', 'phones-c', 'phones-n'] });
  assert.ok(keptPhoto.conflicts.some(({ kind }) => kind === 'photo'));
  const removedPhoto = merge(base, removed, added, { localPhotos: without(photos, 'b'), byId: { 'photo:photos/b/referenced': 'local' } });
  assert.deepEqual(removedPhoto.spread.sets, { phones: ['phones-a', 'phones-c'] });
  assert.equal(removedPhoto.spread.boxes['phones-n'], undefined);
});
