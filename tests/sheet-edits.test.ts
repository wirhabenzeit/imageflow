// What the native app's page of the sheet asks the app for (mac/web/sheet): the operations of what the user did and what
// each is meant for, in what order the edits go, and what a finish is told of those that failed.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { clearEdit, cropEdit, fieldEdit, resetCropEdit, storedValue, turnEdit } from '../mac/web/sheet/actions';
import type { SheetEdit } from '../mac/web/sheet/actions';
import { boxMenuEdit, boxMenuItems } from '../mac/web/sheet/boxMenu';
import { gutterSide } from '../mac/web/sheet/CropLayer';
import { createEditBar } from '../mac/web/sheet/editBar';
import { createEditQueue } from '../mac/web/sheet/edits';
import { sheetIds, sheetInPlace } from '../mac/web/sheet/facts';
import type { BookFacts } from '../mac/web/sheet/facts';
import { fieldTarget, isOwnClick } from '../mac/web/sheet/useEditors';
import type { ProjectSummary } from '../src/desktop';
import { finishEmbeddedEdits } from '../src/embedded-editor';
import type { Project, SpreadState } from '../src/project';

const hero = { spread: 'one', layout: 'photo', box: 'hero', kind: 'photo' as const, source: 'dunes' };
const expects = { sheet: 'one', layout: 'photo', box: { id: 'hero', kind: 'photo', source: 'dunes' } };

test('a crop says what the gesture left, for the photo and layout it was made in', () => {
  const photo = { width: 3000, height: 2000 };
  assert.deepEqual(cropEdit(hero, { centerX: 0.4, centerY: 0.5, zoom: 2 }, photo, 1.5),
    { label: 'Crop updated', operations: [{ op: 'set_crop', spread: 'one', box: 'hero', centerX: 0.4, centerY: 0.5, zoom: 2 }], expects });
  // At the smallest zoom a photo of the frame's shape has one crop, whatever its centre is said to be: the one of none.
  assert.deepEqual(cropEdit(hero, { centerX: 0.4, centerY: 0.5, zoom: 1 }, photo, 1.5), { ...resetCropEdit(hero), label: 'Crop updated' });
});

test('a turn, a reset and a removal are operations of their own, on a page and on the cover too', () => {
  assert.deepEqual(turnEdit({ ...hero, page: 'left' }, 'right'), { label: 'Photo rotated right',
    operations: [{ op: 'turn_photo', by: 'right', spread: 'one', page: 'left', box: 'hero' }], expects: { ...expects, page: 'left' } });
  assert.deepEqual(resetCropEdit({ ...hero, spread: '.cover' }), { label: 'Crop reset',
    operations: [{ op: 'set_crop', centerX: 0.5, centerY: 0.5, zoom: 1, cover: true, box: 'hero' }], expects: { ...expects, sheet: '.cover' } });
  assert.deepEqual(clearEdit(hero, 'Main photo'), { label: 'Photo removed from Main photo',
    operations: [{ op: 'clear_box', spread: 'one', box: 'hero' }], expects });
  assert.deepEqual(boxMenuEdit('box-flip-vertical', hero, 'Main photo'), turnEdit(hero, 'flip-vertical'));
  assert.equal(boxMenuEdit('asset-preview', hero, 'Main photo'), undefined);
});

test('a text names the value the book stores where typing started, or that there is none', () => {
  const sheet = { id: 'one', definition: 'photo', params: { heading: 'Coast' }, elements: { map: { params: { title: 'Map' } } }, boxes: {} } as SpreadState;
  const project = { params: { author: 'Ada' } } as unknown as Project;
  const param = { type: 'string', label: 'Text', default: '' } as const;
  const stored = (scope: 'spread' | 'document' | 'element' | 'box', key: string, owner?: string) => storedValue(project, sheet, { scope, key, owner, path: key, param });
  assert.deepEqual([stored('spread', 'heading'), stored('spread', 'subtitle'), stored('document', 'author'), stored('element', 'title', 'map'), stored('box', 'note', 'hero')],
    ['Coast', undefined, 'Ada', 'Map', undefined]);
  const operation = { op: 'set_parameter', scope: 'spread', spread: 'one', key: 'heading', value: 'Shore' };
  const edit = (value: unknown) => fieldEdit({ spread: 'one', layout: 'photo' }, [operation], 'heading', value, 'Heading updated');
  assert.deepEqual(edit('Coast'), { label: 'Heading updated', operations: [operation], expects: { sheet: 'one', layout: 'photo', values: [{ parameter: 'heading', value: 'Coast' }] } });
  assert.deepEqual((edit(undefined) as { expects: object }).expects, { sheet: 'one', layout: 'photo', values: [{ parameter: 'heading' }] });
});

/** A host whose answers the test gives, and what the page said to it. */
function queueOf(answer: (label: string) => Promise<{ applied: boolean }>) {
  const said: string[] = [];
  const request = ({ label = '' }: { label?: string }) => { said.push('ask ' + label); return answer(label); };
  const queue = createEditQueue({ edits: { request, caption: request } as never,
    channel: { event: (_kind: string, value: { active: boolean }) => { said.push(value.active ? 'pending' : 'idle'); } } as never,
    hostWindow: { notice: (text, isError) => { said.push((isError ? 'error ' : 'notice ') + text); } } });
  return { queue, said };
}
const named = (label: string): SheetEdit => ({ ...clearEdit(hero, ''), label });

test('edits go one after the other, and the app is told while any is under way', async () => {
  let release = () => {};
  const { queue, said } = queueOf((label) => label === 'first' ? new Promise((resolve) => { release = () => resolve({ applied: true }); }) : Promise.resolve({ applied: false }));
  const first = queue.run(named('first')), second = queue.run(named('second'));
  await new Promise((resolve) => setTimeout(resolve, 5));
  assert.deepEqual(said, ['pending', 'ask first']);
  release();
  // The second left the book as it was, which is no failure and nothing to tell.
  assert.deepEqual(await Promise.all([first, second]), [true, true]);
  assert.deepEqual(said, ['pending', 'ask first', 'notice first', 'ask second', 'idle']);
});

test('a finish fails for an edit refused meanwhile, and not for one the user has been told of', async () => {
  const { queue, said } = queueOf(async (label) => { if (label === 'bad') throw Object.assign(new Error('Another photo is there now.'), { code: 'changed' }); return { applied: true }; });
  const finish = (run?: string) => {
    queue.forgetTold();
    return finishEmbeddedEdits({ flush: run ? [async () => { await queue.run(named(run)); }] : [], drain: queue.drain, takeFailures: queue.takeFailures,
      committed: () => ({ revision: 'r', spreadId: 'one', sheet: null }) });
  };
  assert.equal(await queue.run(named('bad')), false);
  assert.ok(said.includes('error Another photo is there now.'));
  assert.equal((await finish()).revision, 'r');
  await assert.rejects(finish('bad'), /Another photo is there now/);
  assert.equal((await finish('good')).revision, 'r');
});

test('a caption on its way is the one the field shows', async () => {
  const { queue } = queueOf(async () => ({ applied: true }));
  const caption = (text: string): SheetEdit => ({ label: 'Caption updated', caption: { photo: 'dunes', caption: text, before: '', spread: 'one', layout: 'photo', box: 'hero', ofPhoto: true } });
  const first = queue.run(caption('One')), second = queue.run(caption('Two'));
  assert.equal(queue.captionUnderWay('dunes'), 'Two');
  await first;
  assert.equal(queue.captionUnderWay('dunes'), 'Two');
  await second;
  assert.equal(queue.captionUnderWay('dunes'), undefined);
});

test('the edit bar is the open editor\'s: its state is told once a change, and its actions reach it', async () => {
  const told: unknown[] = [];
  const bar = createEditBar({ event: (_kind, state) => { told.push(state); } });
  assert.deepEqual([bar.getState(), bar.action('done')], [{ version: 0, kind: 'none' }, { ok: false }]);
  const done: string[] = [];
  const crop = (name: string) => { done.push(name); return name === 'done'; }, again = (name: string) => crop(name);
  bar.publish('crop', { kind: 'crop', zoom: 1 }, crop);
  // A new state comes as a new publication; the app hears of the two in one.
  bar.retract('crop', crop);
  bar.publish('crop', { kind: 'crop', zoom: 2 }, again);
  bar.retract('crop', crop);
  await Promise.resolve();
  assert.deepEqual(told, [{ version: 3, kind: 'crop', zoom: 2 }]);
  assert.deepEqual([bar.action('done'), bar.action('format')], [{ ok: true }, { ok: false }]);
  // A text typed over the photo comes first.
  bar.publish('text', { kind: 'text' }, () => { throw new Error('gone'); });
  assert.equal(bar.getState().kind, 'text');
  assert.deepEqual([bar.action('done'), done], [{ ok: false }, ['done', 'format']]);
});

test('the menu of a box has what is in it, and only what the window can show of it', () => {
  const summary = { photoIndex: { dunes: { path: 'photos/dunes.jpg' } }, project: { texts: {}, files: {} }, sources: { 'markdown:story': { openIn: { label: 'Obsidian' } } } } as unknown as ProjectSummary;
  const names = (kind: 'photo' | 'text', source?: string) => boxMenuItems(summary, kind, source, true).flatMap((item) =>
    typeof item === 'string' ? [item] : 'command' in item ? [item.command + (item.enabled === false ? ' off' : '')] : []);
  assert.deepEqual(names('photo'), ['box-replace-photo', 'box-adjust-crop off', 'box-reset-crop off', 'box-rotate-left off', 'box-rotate-right off', 'box-flip-horizontal off', 'box-flip-vertical off']);
  assert.ok(names('photo', 'dunes').includes('box-edit-caption'));
  assert.deepEqual(names('text'), ['box-replace-text']);
  assert.deepEqual(names('text', 'story'), ['box-edit-text', 'box-replace-text', 'asset-preview', 'box-show-assets', 'asset-open-app', 'box-remove-text']);
});

test('a box is clicked where nothing smaller over it edits something else, and a field is found by its occurrence', () => {
  const rect = { spread: 'one', x: 0, y: 0, width: 10, height: 10 };
  const top = { ...rect, id: 'hero', type: 'photo' as const, upright: true };
  const target = (edits: string[], occurrence = 0) => ({ ...rect, edits, occurrence });
  assert.equal(isOwnClick({ top }), true);
  assert.equal(isOwnClick({ top, target: target(['boxes.hero.frame']) }), true);
  assert.equal(isOwnClick({ top, target: target(['heading']) }), false);
  assert.equal(isOwnClick({ top, target: { ...target(['heading']), owner: { type: 'box', id: 'hero' } } }), true);
  const targets = [target(['heading']), target(['heading'], 1)];
  assert.equal(fieldTarget(targets, 'one', { edits: ['heading'], occurrence: 1 }), targets[1]);
  assert.equal(fieldTarget(targets, 'one', { edits: ['heading'], page: 'left' }), undefined);
});

test('the photo around a crop stays on its page, unless the crop is as wide as the page or on both', () => {
  const sheet = { x: 0, y: 0, width: 1000, height: 500 }, frame = (x: number, width: number) => ({ x, y: 0, width, height: 100 });
  assert.deepEqual([frame(100, 300), frame(600, 300), frame(400, 300), frame(0, 500)].map((one) => gutterSide(one, sheet)), ['left', 'right', undefined, undefined]);
});

test('a sheet that leaves the book makes way for the one now in its place, the last one at the end', () => {
  const facts = (spreads: string[], cover = false) => ({ ...(cover ? { coverGeometry: {} } : {}), summary: { project: { spreads: spreads.map((id) => ({ id })) } } }) as unknown as BookFacts;
  assert.deepEqual(sheetIds(facts(['one', 'two'], true)), ['.cover', 'one', 'two']);
  assert.deepEqual([sheetInPlace(facts(['one', 'three'], true), 2), sheetInPlace(facts(['one']), 1), sheetInPlace(facts([], true), 1), sheetInPlace(facts([]), 0)],
    ['three', 'one', '.cover', undefined]);
});
