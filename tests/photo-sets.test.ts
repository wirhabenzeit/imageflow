import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readFile, realpath, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { loadProject, updateProject } from '../desktop/project';
import { keptOutside, shownBoxes } from '../src/layouts';
import type { Layout, Layouts } from '../src/layouts';
import { boxDeclaration, expandedBoxes, itemSet, newSetItemKey, removeSetItem } from '../src/photo-sets';
import { bookFormatOf, photoSetsSupported, projectSchema, spreadSchema, unsupportedBookMessage } from '../src/project';
import type { SpreadState } from '../src/project';
import { removeFromBook } from '../src/source-removal';
import { stripDeletedReferences } from '../src/sync-merge';
import './persistence-root';

// Photo sets (issue 423, step 1): a layout's `photoSet` box holds an ordered list of photos. A state keeps each set's
// items in `sets` and each item as an ordinary box state in `boxes`; an item always holds a photo, and a set without
// items has no entry. Books that store a set are format 7, which this version reads and writes (the gate of steps 1–3
// is lifted, step 4).

const item = (photo: string) => ({ photo, params: {} });
const spread = (extra: Record<string, unknown> = {}) => ({ id: 'one', definition: 'days', params: {}, elements: {},
  boxes: { hero: item('h'), 'phones-a': item('a'), 'phones-b': item('b'), 'phones-c': item('c') },
  sets: { phones: ['phones-a', 'phones-b', 'phones-c'] }, ...extra });
const book = (spreads: unknown[]) => ({ schemaVersion: 1, title: 'Sets', template: { id: 't', version: '1' }, spreads });
const issue = (input: unknown) => spreadSchema.safeParse(input).error?.issues[0].message;

const days: Layout = { label: 'Day by day', span: 'spread', parameters: {}, elements: {}, boxes: {
  hero: { type: 'photo', label: 'Hero', parameters: {} },
  phones: { type: 'photoSet', label: 'Phone photos', parameters: {}, min: 0, max: 2 },
  story: { type: 'markdown', label: 'Story', parameters: {} },
} };
const plain: Layout = { label: 'Plain', span: 'spread', parameters: {}, elements: {}, boxes: { hero: { type: 'photo', label: 'Hero', parameters: {} } } };
const layouts: Layouts = { days, plain };

test('a state stores its sets in order, on the spread and on its pages', () => {
  assert.deepEqual(spreadSchema.parse(spread()).sets, { phones: ['phones-a', 'phones-b', 'phones-c'] });
  const page = { definition: 'days', boxes: { 'phones-x': item('x') }, sets: { phones: ['phones-x'] } };
  assert.deepEqual(spreadSchema.parse({ ...spread(), pages: { left: page } }).pages?.left?.sets, { phones: ['phones-x'] });
  // A state without sets has none after parsing: nothing is added.
  const { sets: _sets, ...unset } = spread();
  assert.equal('sets' in spreadSchema.parse(unset), false);
});

test('every set has items, every item a photo, and every key belongs to one set once', () => {
  assert.match(issue(spread({ sets: { phones: [] } }))!, /without items has no entry/);
  assert.match(issue(spread({ sets: { phones: ['phones-a', 'phones-z'] } }))!, /needs a box state with a photo/);
  assert.match(issue(spread({ boxes: { 'phones-a': { params: {} } }, sets: { phones: ['phones-a'] } }))!, /needs a box state with a photo/);
  assert.match(issue(spread({ boxes: { 'phones-a': { text: 't', params: {} } }, sets: { phones: ['phones-a'] } }))!, /needs a box state with a photo/);
  assert.match(issue(spread({ sets: { phones: ['phones-a', 'phones-a'] } }))!, /one photo set at most once/);
  assert.match(issue(spread({ sets: { phones: ['phones-a'], tablets: ['phones-a'] } }))!, /one photo set at most once/);
  // The same rules hold for a page's state.
  assert.match(issue({ ...spread(), pages: { right: { definition: 'days', boxes: {}, sets: { phones: ['phones-a'] } } } })!, /needs a box state with a photo/);
  assert.match(issue({ ...spread(), pages: { right: { definition: 'days', sets: { phones: [] } } } })!, /without items has no entry/);
  // A key that is an item in one state may be a fixed box, or another item, in another state.
  assert.equal(spreadSchema.safeParse({ ...spread(), pages: { left: { definition: 'days', boxes: { 'phones-a': item('q') }, sets: { phones: ['phones-a'] } } } }).success, true);
});

test('a stored set makes a book format 7; books without sets keep their format', () => {
  assert.equal(bookFormatOf({ spreads: [{}, { sets: { phones: ['k'] } } as never] }), 7);
  assert.equal(bookFormatOf({ spreads: [{ pages: { right: { sets: { phones: ['k'] } } } }] }), 7);
  assert.equal(bookFormatOf({ spreads: [{ sets: {} } as never] }), 1);
  assert.equal(bookFormatOf({ spreads: [{}] }), 1);
  assert.equal(bookFormatOf({ spreads: [{ pages: {} }] }), 2);
  assert.equal(projectSchema.parse(book([spread({ sets: undefined, boxes: {} })])).schemaVersion, 1);
});

test('a book that stores a set opens, saves as format 7 and opens again unchanged: nothing refuses it any more', async () => {
  assert.equal(photoSetsSupported, true);
  assert.equal(unsupportedBookMessage(book([spread()])), undefined);
  assert.equal(unsupportedBookMessage(book([{ ...spread({ sets: undefined }), pages: { left: { sets: { phones: ['phones-a'] } } } }])), undefined);
  const parsed = projectSchema.parse(book([spread()]));
  assert.equal(parsed.schemaVersion, 7);
  assert.deepEqual(projectSchema.parse(JSON.parse(JSON.stringify(parsed))), parsed);
  // The set rules still hold for a whole book.
  assert.equal(projectSchema.safeParse(book([spread({ sets: { phones: ['phones-z'] } })])).success, false);
  const root = await realpath(await mkdtemp(join(tmpdir(), 'imageflow-photo-sets-')));
  const folder = join(root, 'Book');
  try {
    await mkdir(join(folder, 'template'), { recursive: true });
    await writeFile(join(folder, 'template/index.tsx'), 'export default {};\n');
    await writeFile(join(folder, 'photos.json'), '{}');
    await writeFile(join(folder, 'project.json'), JSON.stringify({ ...book([spread()]), schemaVersion: 7 }));
    const opened = await loadProject(folder, join(root, 'cache'));
    assert.deepEqual(opened.project.spreads[0].sets, { phones: ['phones-a', 'phones-b', 'phones-c'] });
    const saved = await updateProject(opened, { project: { ...opened.project, title: 'Saved' }, photoIndex: opened.photoIndex });
    assert.equal(JSON.parse(await readFile(join(folder, 'project.json'), 'utf8')).schemaVersion, 7);
    assert.deepEqual((await loadProject(folder, join(root, 'cache'))).project, saved.project);
    // Removing the last item lowers the format again.
    const emptied = structuredClone(saved.project);
    delete emptied.spreads[0].sets;
    await updateProject(saved, { project: emptied, photoIndex: saved.photoIndex });
    assert.equal(JSON.parse(await readFile(join(folder, 'project.json'), 'utf8')).schemaVersion, 1);
  } finally { await rm(root, { recursive: true }); }
});

test('expandedBoxes shows a set as one photo box per item, up to max; beyondMax reaches the rest', () => {
  const state = spreadSchema.parse(spread());
  const shown = expandedBoxes(days, state);
  assert.deepEqual(Object.keys(shown), ['hero', 'phones-a', 'phones-b', 'story']);
  assert.deepEqual(shown['phones-b'], { type: 'photo', label: 'Phone photos 2', parameters: {}, set: 'phones', index: 1 });
  assert.equal(shown.hero, days.boxes.hero);
  assert.deepEqual(Object.keys(expandedBoxes(days, state, { beyondMax: true })), ['hero', 'phones-a', 'phones-b', 'phones-c', 'story']);
  // A set without items shows nothing, and a layout without sets is returned as declared.
  assert.deepEqual(Object.keys(expandedBoxes(days, { sets: undefined })), ['hero', 'story']);
  assert.equal(expandedBoxes(plain, state), plain.boxes);
  // A layout without a max shows every item.
  const open: Layout = { ...days, boxes: { phones: { type: 'photoSet', label: 'Phone photos', parameters: {} } } };
  assert.deepEqual(Object.keys(expandedBoxes(open, state)), ['phones-a', 'phones-b', 'phones-c']);
});

test('boxDeclaration finds a fixed box or an item, never a set ID or an item of a set the layout lacks', () => {
  const state = spreadSchema.parse(spread());
  assert.equal(boxDeclaration(days, state, 'hero'), days.boxes.hero);
  assert.deepEqual(boxDeclaration(days, state, 'phones-a'), { type: 'photo', label: 'Phone photos 1', parameters: {}, set: 'phones', index: 0 });
  assert.equal(boxDeclaration(days, state, 'phones-c'), undefined, 'beyond max the layout does not show it');
  assert.equal(boxDeclaration(days, state, 'phones-c', { beyondMax: true })?.label, 'Phone photos 3');
  assert.equal(boxDeclaration(days, state, 'phones'), undefined);
  assert.equal(boxDeclaration(plain, state, 'phones-a'), undefined);
  assert.equal(boxDeclaration(undefined, state, 'hero'), undefined);
  assert.equal(itemSet(state, 'phones-b'), 'phones');
  assert.equal(itemSet(state, 'hero'), undefined);
});

test('a layout shows the items of its sets up to max; the rest and sets it lacks are kept', () => {
  const state = spreadSchema.parse(spread()) as SpreadState;
  assert.deepEqual(shownBoxes(state, days), ['hero', 'phones-a', 'phones-b']);
  assert.deepEqual(shownBoxes(state, plain), ['hero']);
  assert.deepEqual(keptOutside(state, layouts).map(({ id }) => id), ['phones-c']);
  assert.deepEqual(keptOutside({ ...state, definition: 'plain' }, layouts).map(({ id }) => id), ['phones-a', 'phones-b', 'phones-c']);
});

test('a new item key collides with no declared box and no key of any state of the spread', () => {
  const state = { ...spreadSchema.parse(spread()), pages: { left: { params: {}, elements: {}, boxes: { 'phones-p': item('p') } } },
    displaced: [{ from: 'spread' as const, box: 'phones-d', state: item('d') }] };
  const keys = new Set<string>();
  for (let i = 0; i < 200; i++) {
    const key = newSetItemKey('phones', layouts, state, keys);
    assert.match(key, /^phones-[0-9a-z]{8}$/);
    assert.ok(!keys.has(key) && !Object.hasOwn(state.boxes, key) && !['hero', 'phones', 'story', 'phones-p', 'phones-d'].includes(key));
    keys.add(key);
  }
  // With the random part fixed, a taken key is skipped rather than returned.
  const random = crypto.getRandomValues;
  let calls = 0;
  crypto.getRandomValues = (<T extends ArrayBufferView>(array: T) => { (array as unknown as Uint8Array).fill(calls++ < 2 ? 0 : 1); return array; }) as typeof crypto.getRandomValues;
  try {
    assert.equal(newSetItemKey('phones', { days: { boxes: { 'phones-00000000': {} } } }, { boxes: {} }), 'phones-11111111');
    calls = 0;
    assert.equal(newSetItemKey('phones', {}, { boxes: {}, pages: { right: { boxes: { 'phones-00000000': {} } } } }), 'phones-11111111');
  } finally { crypto.getRandomValues = random; }
});

test('removing an item drops its box state, its key, an emptied set and an emptied sets', () => {
  const state = spreadSchema.parse(spread({ sets: { phones: ['phones-a', 'phones-b'], tablets: ['phones-c'] } }));
  assert.equal(removeSetItem(state, 'hero'), false, 'a fixed box is left to the caller');
  assert.ok(state.boxes.hero);
  assert.equal(removeSetItem(state, 'phones-a'), true);
  assert.deepEqual(state.sets, { phones: ['phones-b'], tablets: ['phones-c'] });
  assert.equal(state.boxes['phones-a'], undefined);
  removeSetItem(state, 'phones-b');
  assert.deepEqual(state.sets, { tablets: ['phones-c'] });
  removeSetItem(state, 'phones-c');
  assert.equal('sets' in state, false);
  assert.deepEqual(Object.keys(state.boxes), ['hero']);
  assert.equal(spreadSchema.safeParse(state).success, true);
});

test('removing a photo from the book removes the items that held it', () => {
  const parsed = spreadSchema.parse({ ...spread(), pages: { left: { definition: 'days', boxes: { 'phones-x': item('b') }, sets: { phones: ['phones-x'] } } } });
  const files = { project: { ...projectSchema.parse(book([])), spreads: [parsed] }, photoIndex: { a: { path: 'a.jpg' }, b: { path: 'b.jpg' }, h: { path: 'h.jpg' } } };
  removeFromBook(files, [{ kind: 'photo', id: 'b' }, { kind: 'photo', id: 'h' }]);
  const [after] = files.project.spreads;
  assert.deepEqual(after.sets, { phones: ['phones-a', 'phones-c'] });
  assert.deepEqual(Object.keys(after.boxes), ['hero', 'phones-a', 'phones-c']);
  // A fixed box is emptied as before; a page whose only item went has no sets left.
  assert.deepEqual(after.boxes.hero, { params: {} });
  assert.equal('sets' in after.pages!.left!, false);
  assert.deepEqual(after.pages!.left!.boxes, {});
  assert.equal(spreadSchema.safeParse(after).success, true);
});

test('a photo a sync merge removes takes the items that held it', () => {
  const raw = structuredClone({ ...book([{ ...spread(), pages: { right: { definition: 'days', boxes: { 'phones-x': item('a') }, sets: { phones: ['phones-x'] } } } }]),
    cover: { definition: 'c', params: {}, elements: {}, boxes: { hero: item('a') } } }) as Record<string, any>;
  stripDeletedReferences(raw, { photos: new Set(['a', 'h']), texts: new Set(), files: new Set() });
  const [after] = raw.spreads;
  assert.deepEqual(after.sets, { phones: ['phones-b', 'phones-c'] });
  assert.deepEqual(Object.keys(after.boxes), ['hero', 'phones-b', 'phones-c']);
  assert.deepEqual(after.boxes.hero, { params: {} });
  assert.equal('sets' in after.pages.right, false);
  assert.deepEqual(after.pages.right.boxes, {});
  assert.deepEqual(raw.cover.boxes.hero, { params: {} });
  assert.equal(spreadSchema.safeParse(after).success, true);
});
