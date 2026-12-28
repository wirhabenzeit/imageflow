import assert from 'node:assert/strict';
import { test } from 'node:test';
import type { TemplateInfo } from '../src/desktop';
import { formatSchema, mm } from '../src/format';
import { sheetTemplate } from '../src/cover-sheet';
import { keptEdit } from '../src/kept-edit';
import { keptItems } from '../src/page-editor';
import { coverInstance, photoIndexSchema, projectSchema } from '../src/project';
import type { ProjectFiles, SpreadState } from '../src/project';
import { applyProjectCommands, ProjectCommandError } from '../src/project-commands';
import type { ProjectCommandErrorCode } from '../src/project-commands';

// place_kept and discard_kept: content a layout change set aside, put into an empty box or dropped. That they agree with the
// Swift rules, Undo included, is replayed from the cases of mac/Tests/BookCoreTests/Generator/edits.

const format = formatSchema.parse({
  label: 'Test', trim: { width: mm(200), height: mm(200) },
  bleed: { top: mm(3), bottom: mm(3), outside: mm(3), binding: mm(0) },
  safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
  structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 200, step: 2 } },
  output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' },
});
const photo = { type: 'photo' as const, label: 'Photo', parameters: {} }, story = { type: 'markdown' as const, label: 'Story', parameters: {} };
const phones = { type: 'photoSet' as const, label: 'Phones', parameters: {} };
const template = {
  version: '1', format, formatId: 'standard', formats: { standard: 'Standard' }, parameters: {},
  spreads: {
    one: { label: 'One', span: 'spread', parameters: {}, elements: {}, boxes: { hero: photo, story } },
    set: { label: 'Set', span: 'spread', parameters: {}, elements: {}, boxes: { hero: photo, phones } },
    page: { label: 'Page', span: 'page', parameters: {}, elements: {}, boxes: { hero: photo } },
  },
  coverFormats: { standard: {} }, coverLayouts: { wrap: { label: 'Wrap', parameters: {}, elements: {}, boxes: { front: photo } } },
} as unknown as TemplateInfo;
const crops = { two: { centerX: .2, centerY: .3, zoom: 2 } }, focus = { centerX: .2, centerY: .3 };
const book = (): ProjectFiles => ({
  project: projectSchema.parse({ schemaVersion: 7, title: 'Kept', template: { id: 'test', version: '1' }, texts: { note: 'texts/note.md' }, spreads: [
    { id: 'a', definition: 'one', boxes: { hero: { params: { frame: 1 } }, second: { photo: 'p1', params: { wide: true }, crops, focus }, aside: { text: 'note' } } },
    { id: 'b', definition: 'set', boxes: { hero: { photo: 'p1' }, x: { photo: 'p2' }, y: { photo: 'p3' } }, sets: { phones: ['x'], others: ['y'] },
      displaced: [{ from: 'left', box: 'hero', state: { photo: 'p2' } }, { from: 'left', box: 'hero', state: { photo: 'p3' } }] },
    { id: 'c', split: true, definition: 'one', boxes: { hero: { photo: 'p3' } }, pages: { left: { definition: 'page', boxes: {} }, right: {} } },
  ], cover: { definition: 'wrap', params: {}, elements: {}, boxes: { back: { photo: 'p2', params: {} } } } }),
  photoIndex: photoIndexSchema.parse(Object.fromEntries(['p1', 'p2', 'p3'].map((id) => [id, { path: 'photos/' + id + '.jpg' }]))),
});
const run = (op: object, before = book()) => applyProjectCommands(before, template, [op]);
const spread = (result: { files: ProjectFiles }, id: string) => result.files.project.spreads.find((item) => item.id === id) as SpreadState;
function refused(op: object, code: ProjectCommandErrorCode, message: RegExp, before = book()) {
  const original = structuredClone(before);
  assert.throws(() => run(op, before), (error) => error instanceof ProjectCommandError && error.code === code && message.test(error.message));
  assert.deepEqual(before, original);
}
const second = { location: 'spread', box: 'second', source: 'p1' };

test('a photo set aside goes into an empty box; settings stay with their boxes', () => {
  const result = run({ op: 'place_kept', spread: 'a', item: second, to: { box: 'hero' } }), { boxes } = spread(result, 'a');
  assert.deepEqual(boxes.hero, { photo: 'p1', params: { frame: 1 }, focus });
  assert.deepEqual(boxes.second, { params: { wide: true } });
  assert.deepEqual(result.changes, ['Placed photo p1, which was set aside, in hero']);
  assert.deepEqual([result.affectedSpreads, result.reflow], [['a'], false]);
  assert.equal(run({ op: 'place_kept', spread: 'a', item: { location: 'spread', box: 'aside', source: 'note' }, to: { box: 'story' } }).reflow, true);
});

test('content of the whole spread goes onto a page, and content of the cover into a box of the cover', () => {
  const paged = spread(run({ op: 'place_kept', spread: 'c', item: { location: 'spread', box: 'hero', source: 'p3' }, to: { page: 'left', box: 'hero' } }), 'c');
  assert.deepEqual([paged.pages!.left!.boxes.hero.photo, paged.boxes.hero], ['p3', { params: {} }]);
  const cover = run({ op: 'place_kept', cover: true, item: { location: 'spread', box: 'back', source: 'p2' }, to: { box: 'front' } });
  assert.equal(cover.files.project.cover!.boxes.front.photo, 'p2');
  assert.equal(cover.affectedCover, true);
});

test('a filled box is refused unless the two are exchanged', () => {
  const place = { op: 'place_kept', spread: 'b', item: { location: 'left', box: 'hero', source: 'p3', displaced: 1 }, to: { box: 'hero' } };
  refused(place, 'BOX_NOT_EMPTY', /^Box hero holds photo p1\. Choose an empty box/);
  const swapped = run({ ...place, swap: true });
  assert.deepEqual(swapped.changes, ['Placed photo p3, which was set aside, in hero; photo p1 is set aside']);
  assert.deepEqual(spread(swapped, 'b').displaced!.map(({ from, box, state }) => [from, box, state.photo]), [['left', 'hero', 'p2'], ['spread', 'hero', 'p1']]);
  // Without content to exchange the item leaves the list, and the last one the key.
  const emptied = applyProjectCommands(book(), template, [{ op: 'clear_box', spread: 'b', box: 'hero' }, place, { op: 'discard_kept', spread: 'b', item: { location: 'left', box: 'hero', source: 'p2', displaced: 0 } }]);
  assert.equal(Object.hasOwn(spread(emptied, 'b'), 'displaced'), false);
});

test('what no longer is set aside, sets and boxes that do not fit are refused', () => {
  const to = { box: 'hero' };
  for (const op of ['place_kept', 'discard_kept']) {
    const more = op === 'place_kept' ? { to } : {};
    for (const item of [{ ...second, source: 'p2' }, { ...second, box: 'hero' }, { ...second, location: 'left' }, { ...second, displaced: 0 }]) refused({ op, spread: 'a', item, ...more }, 'ITEM_NOT_FOUND', /^Spread a has no p\d set aside from box/);
    refused({ op, cover: true, item: second, ...more }, 'ITEM_NOT_FOUND', /^The cover has no p1/);
    refused({ op, spread: 'none', item: second, ...more }, 'SPREAD_NOT_FOUND', /none/);
    refused({ op, spread: 'a', cover: true, item: second, ...more }, 'INVALID_OPERATION', /spread .*or cover/);
  }
  refused({ op: 'place_kept', spread: 'a', item: second, to: { box: 'story' } }, 'BOX_TYPE_MISMATCH', /story/);
  refused({ op: 'place_kept', spread: 'a', item: second, to: { box: 'none' } }, 'BOX_NOT_FOUND', /none/);
  refused({ op: 'place_kept', cover: true, item: second, to: { box: 'front', page: 'left' } }, 'INVALID_OPERATION', /The cover has no pages/);
  refused({ op: 'place_kept', spread: 'b', item: { location: 'spread', box: 'others', source: 'p3' }, to }, 'BOX_TYPE_MISMATCH', /set aside as a whole/);
  refused({ op: 'place_kept', spread: 'b', item: { location: 'left', box: 'hero', source: 'p2', displaced: 0 }, to: { box: 'x' } }, 'BOX_TYPE_MISMATCH', /item of photo set phones/);
});

test('discarding leaves the source in the book and the box its settings', () => {
  const result = run({ op: 'discard_kept', spread: 'a', item: second });
  assert.deepEqual(spread(result, 'a').boxes.second, { params: { wide: true } });
  assert.ok(result.files.photoIndex.p1);
  const set = run({ op: 'discard_kept', spread: 'b', item: { location: 'spread', box: 'others', source: 'p3' } });
  assert.deepEqual(set.changes, ['Discarded photo set others (1 photo), which was set aside']);
  assert.deepEqual([spread(set, 'b').sets, spread(set, 'b').boxes.y], [{ phones: ['x'] }, undefined]);
});

test('the editor makes its edits with the commands, and none if the item is gone', () => {
  const files = book(), [item] = keptItems(files.project.spreads[0], template.spreads);
  assert.notEqual(keptEdit(template, 'a', item, { box: 'hero' })(files), false);
  assert.equal(files.project.spreads[0].boxes.hero.photo, 'p1');
  const once = structuredClone(files);
  assert.equal(keptEdit(template, 'a', item, { box: 'hero' })(files), false);
  assert.equal(keptEdit(template, 'a', item)(files), false);
  assert.deepEqual(files, once);
  const [onCover] = keptItems({ ...files.project.cover!, id: coverInstance }, sheetTemplate(template, coverInstance).spreads);
  assert.notEqual(keptEdit(template, coverInstance, onCover)(files), false);
  assert.equal(files.project.cover!.boxes.back.photo, undefined);
});
