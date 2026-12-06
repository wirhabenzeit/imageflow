import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createElement, Fragment } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import type { ProjectSummary, TemplateInfo } from '../src/desktop';
import { coverPhotoSets, declarationWarnings, loadIssues } from '../src/declaration-check';
import type { Schema } from '../src/declaration-check';
import { resolveEditPath } from '../src/editing';
import { fixtureSpread } from '../src/fixtures';
import type { FixtureCase, FixtureCell, FixtureSourceIds } from '../src/fixtures';
import { mm, pageSequence, printFormat, resolveFormat } from '../src/format';
import { layoutPreviewKey } from '../src/layout-preview';
import { declarationConflicts, declaredInTemplate, layoutFootprint } from '../src/layouts';
import { p } from '../src/parameters';
import { expandedBoxes, setCountFindings } from '../src/photo-sets';
import { spreadSchema } from '../src/project';
import type { RenderProject, RenderView, SpreadState } from '../src/project';
import { capabilities, contract1Capabilities } from '../src/runtime-exports';
import { bookIndex, box, chooseFormat, normalizeTemplate, Spread, SpreadView, templateInfo, templateSchema } from '../src/template';
import type { CreditContext, PhotoBoxState, PhotoRender, RenderContext } from '../src/template';
import { textAssignments } from '../src/text-assignments';

// Photo sets (issue 423, step 2): a template declares a set with box.photoSet, reads its items from ctx.boxes, draws each
// with PhotoBox and Caption by the item's key, and offers PhotoSetTarget for more. The Book check counts a set's items.

const format = printFormat({ label: 'Book', trim: { width: mm(200), height: mm(240) }, bleed: { all: mm(3), binding: mm(0) },
  safe: { all: mm(10), binding: mm(18) }, pageCount: { min: 2, max: 100, step: 2 }, ends: 'inside-covers' });
const caption = { caption: p.string({ label: 'Caption', default: 'None' }) };
const showCaption = { showCaption: p.boolean({ label: 'Show caption', default: true, shows: 'caption' }) };
const rect = { x: 10, y: 10, width: 40, height: 30 };
// Drawn per test: what `render` saw, and what it draws for the set's items.
let seen: RenderContext | undefined;
let draw: (ctx: RenderContext) => ReturnType<typeof createElement> = (ctx) => createElement(Fragment, null,
  ...(ctx.boxes.phones.items ?? []).map((item) => createElement(Fragment, { key: item.id },
    createElement(ctx.PhotoBox, { id: 'phones', item: item.id, rect }),
    createElement(ctx.Caption, { box: 'phones', item: item.id }))),
  createElement(ctx.PhotoSetTarget, { id: 'phones', rect }));
const declared = {
  id: 'sets', version: '1', contract: 1, format,
  spreads: ({ spread, page }: { spread: <T>(x: T) => T; page: <T>(x: T) => T }) => ({
    days: spread({ label: 'Day by day', boxes: { hero: box.photo('Hero'), phones: box.photoSet('Phone photos', { min: 1, max: 2, parameters: { ...caption, ...showCaption } }) },
      render: (ctx: RenderContext) => { seen = ctx; return createElement(Spread, null, createElement(ctx.PhotoBox, { id: 'hero' }), draw(ctx)); },
      credits: (ctx: CreditContext) => (ctx.boxes.phones.items ?? []).map((item) => ({ id: item.id, text: item.photo?.credit ?? 'none' })) }),
    plain: spread({ label: 'Plain', boxes: { hero: box.photo('Hero') }, render: (ctx: RenderContext) => createElement(Spread, null, createElement(ctx.PhotoBox, { id: 'hero' })) }),
    single: page({ label: 'Single', boxes: { phones: box.photoSet('Phone photos', { parameters: caption }) }, render: () => null }),
  }),
};
const template = chooseFormat(templateSchema.parse(normalizeTemplate(declared)));
const photos = { a: { width: 300, height: 200, credit: 'Ann', caption: 'Lake', src: 'a.jpg' }, b: { width: 200, height: 300, src: 'b.jpg' }, c: { width: 100, height: 100, src: 'c.jpg' } };
const days = (sets: string[] = ['phones-a', 'phones-b', 'phones-c'], extra: Partial<SpreadState> = {}): SpreadState => ({
  id: 's', definition: 'days', params: {}, elements: {},
  boxes: { hero: { photo: 'a', params: {} }, 'phones-a': { photo: 'a', params: { caption: 'First' } }, 'phones-b': { photo: 'gone', params: {} },
    'phones-c': { photo: 'c', params: {} } },
  ...(sets.length ? { sets: { phones: sets } } : {}), ...extra,
});
// A render project built by hand: the format-7 gate still refuses a parsed book with sets.
const book = (spread: SpreadState, view?: RenderView, mode: RenderProject['mode'] = 'edit'): RenderProject => ({
  project: { schemaVersion: 7, title: 'Sets', template: { id: 'sets', version: '1' }, params: {}, texts: {}, files: {}, spreads: [spread] } as unknown as RenderProject['project'],
  mode, ...(view ? { view } : {}), template: { script: '', assets: {} }, texts: {}, files: {}, photos: structuredClone(photos),
});
const markup = (input: RenderProject) => {
  const sequence = pageSequence(input.project.spreads.map((spread) => layoutFootprint(spread, template.spreads)), format);
  return renderToStaticMarkup(createElement(SpreadView, { book: input, template, format: resolveFormat(format), spread: input.project.spreads[0],
    page: sequence.spreads[0].page, index: bookIndex(input, template, sequence), positions: textAssignments(input, template).positions, renderPhotos: false }));
};
const withDraw = (next: typeof draw, run: () => void) => {
  const before = draw;
  draw = next;
  try { run(); } finally { draw = before; }
};

test('box.photoSet declares a set that spread and page layouts accept, with sound min and max', () => {
  assert.deepEqual(box.photoSet('Phones', { max: 60, parameters: caption }), { type: 'photoSet', label: 'Phones', parameters: caption, max: 60 });
  assert.deepEqual(box.photoSet('Phones'), { type: 'photoSet', label: 'Phones', parameters: {} });
  assert.deepEqual(template.spreads.days.boxes.phones, { type: 'photoSet', label: 'Phone photos', parameters: { ...caption, ...showCaption }, min: 1, max: 2 });
  assert.equal(template.spreads.single.span, 'page');
  assert.deepEqual(templateInfo(template).spreads.days.boxes.phones, template.spreads.days.boxes.phones, 'the editor learns of the set');
  const parse = (phones: object) => templateSchema.safeParse({ id: 't', version: '1', contract: 1, format,
    spreads: { a: { label: 'A', boxes: { phones: { type: 'photoSet', label: 'Phones', ...phones } }, render: () => null } } });
  assert.equal(parse({ min: 0, max: 0 }).success, true);
  for (const bad of [{ min: -1 }, { max: 1.5 }, { max: '3' }]) assert.equal(parse(bad).success, false, JSON.stringify(bad));
  assert.match(parse({ min: 3, max: 2 }).error!.issues[0].message, /min must not exceed its max/);
});

test('a cover layout that declares a photo set fails to load, saying photo sets are for spread and page layouts', () => {
  const exported = { ...normalizeTemplate(declared) as object, coverFormats: { default: { binding: 'hardcover' } },
    coverLayouts: { front: { label: 'Front', boxes: { hero: { type: 'photo', label: 'Hero' }, phones: { type: 'photoSet', label: 'Phones', max: 3 } }, render: () => null } } };
  const result = templateSchema.safeParse(exported);
  assert.equal(result.success, false);
  assert.match(result.error!.issues.find(({ path }) => path.join('.') === 'coverLayouts.front.boxes.phones.type')!.message, /Photo sets are for spread and page layouts/);
  // The load reports the set first and once, not its keys a cover box does not know.
  const retired = coverPhotoSets(exported);
  assert.deepEqual(retired, [{ path: 'coverLayouts.front.boxes.phones',
    message: 'Box phones is a photo set. Photo sets are for spread and page layouts; a cover layout cannot declare one. Declare photo boxes on the cover.' }]);
  const issues = loadIssues(retired, result.error!.issues.map((issue) => ({ path: issue.path.join('.'), message: issue.message })),
    declarationWarnings(exported, templateSchema as unknown as Schema));
  assert.deepEqual(issues[0], retired[0]);
  assert.equal(issues.filter(({ path }) => path.startsWith('coverLayouts.front.boxes.phones')).length, 1);
  assert.deepEqual(coverPhotoSets(normalizeTemplate(declared)), [], 'spread and page layouts may declare sets');
});

test('a photo set keeps its type in every layout, as a box does', () => {
  const layouts = {
    days: { label: 'Days', parameters: {}, elements: {}, boxes: { phones: { type: 'photoSet' as const, label: 'Phones', parameters: {} } } },
    grid: { label: 'Grid', parameters: {}, elements: {}, boxes: { phones: { type: 'photo' as const, label: 'Phone', parameters: {} } } },
    story: { label: 'Story', parameters: {}, elements: {}, boxes: { phones: { type: 'markdown' as const, label: 'Text', parameters: {} } } },
  };
  assert.deepEqual(declarationConflicts(layouts), [
    'Box phones is a photo set in Days but a photo box in Grid. A box keeps its type in every layout; use a different ID for a different box.',
    'Box phones is a photo set in Days but a Markdown box in Story. A box keeps its type in every layout; use a different ID for a different box.',
  ]);
  assert.deepEqual(declarationConflicts({ days: layouts.days, again: { ...layouts.days, label: 'Again' } }), []);
  assert.equal(templateSchema.safeParse({ id: 't', version: '1', contract: 1, format, spreads: {
    a: { label: 'A', boxes: { phones: { type: 'photoSet', label: 'Phones' } }, render: () => null },
    b: { label: 'B', boxes: { phones: { type: 'photo', label: 'Phone' } }, render: () => null },
  } }).success, false);
});

test('render reads a set as its items: the first max in saved order, each with its photo and parameters', () => {
  markup(book(days()));
  assert.deepEqual(seen!.boxes.phones, { items: [
    { id: 'phones-a', params: { caption: 'First', showCaption: true }, photo: { width: 300, height: 200, credit: 'Ann', caption: 'Lake' } },
    { id: 'phones-b', params: { caption: 'None', showCaption: true }, photo: null },
  ] });
  markup(book(days(['phones-c', 'phones-a'])));
  assert.deepEqual(seen!.boxes.phones.items?.map(({ id }) => id), ['phones-c', 'phones-a'], 'the saved order, whatever the keys');
  markup(book(days([])));
  assert.deepEqual(seen!.boxes.phones, { items: [] }, 'a set without an entry has no items');
  assert.deepEqual(seen!.boxes.hero, { params: {}, photo: { width: 300, height: 200, credit: 'Ann', caption: 'Lake' } }, 'a fixed box reads as before');
});

test('credits and the book index read a set’s shown items as photo boxes', () => {
  const input = book(days());
  const sequence = pageSequence([layoutFootprint(input.project.spreads[0], template.spreads)], format);
  const index = bookIndex(input, template, sequence);
  assert.deepEqual(index.credits?.map(({ id, text }) => [id, text]), [['phones-a', 'Ann'], ['phones-b', 'none']]);
  assert.deepEqual(index.spreads![0].photos, [
    { box: 'hero', photoId: 'a', photo: { width: 300, height: 200, credit: 'Ann', caption: 'Lake' } },
    { box: 'phones-a', photoId: 'a', photo: { width: 300, height: 200, credit: 'Ann', caption: 'Lake' } },
    { box: 'phones-b', photoId: 'gone', photo: null },
  ]);
});

test('PhotoBox draws an item as a photo box under the item’s key, and Caption shows the item’s caption', () => {
  const html = markup(book(days()));
  assert.match(html, /<div data-box="phones-a" data-box-type="photo" data-set="phones" data-edit="boxes\.phones-a\.caption boxes\.phones-a\.showCaption"/);
  assert.match(html, /<div data-box="phones-b" data-box-type="photo" data-set="phones" data-empty=""[^>]*><span class="if-placeholder">Missing photo<\/span>/);
  assert.doesNotMatch(html, /data-box="phones-c"/, 'an item beyond max is not drawn');
  assert.doesNotMatch(html, /data-box="phones"/, 'nor the set itself');
  assert.match(html, /<p data-caption="phones-a"[^>]*>Lake<\/p>/);
  assert.doesNotMatch(html, /data-caption="phones-b"/, 'an item whose photo is missing has no caption to show');
  assert.match(html, /<div data-box="hero" data-box-type="photo" class="if-photo">/, 'a fixed box is marked as before');
  // The caption switch of an item is the item's own parameter.
  const off = days();
  off.boxes['phones-a'].params.showCaption = false;
  assert.doesNotMatch(markup(book(off)), /data-caption="phones-a"/);
});

test('a PhotoBox render callback receives the item’s key, parameters and photo', () => {
  const states: PhotoBoxState[] = [];
  withDraw((ctx) => createElement(ctx.PhotoBox, { id: 'phones', item: 'phones-a', rect,
    children: (_photo: PhotoRender, state: PhotoBoxState) => { states.push(state); return null; } }), () => {
    // A callback draws only where photos render; the state is what the box hands it.
    const input = book(days(), undefined, 'export');
    const sequence = pageSequence([layoutFootprint(input.project.spreads[0], template.spreads)], format);
    renderToStaticMarkup(createElement(SpreadView, { book: input, template, format: resolveFormat(format), spread: input.project.spreads[0],
      page: sequence.spreads[0].page, index: bookIndex(input, template, sequence), positions: {}, renderPhotos: true }));
  });
  assert.deepEqual(states.map(({ id, uid, params, photo }) => [id, uid, params, photo?.caption]),
    [['phones-a', 'if-1-s-phones-a', { caption: 'First', showCaption: true }, 'Lake']]);
});

test('a set needs item, a fixed box takes none, and an item must be one the set shows', () => {
  const fails = (drawn: (ctx: RenderContext) => ReturnType<typeof createElement>, message: RegExp) =>
    withDraw(drawn, () => assert.throws(() => markup(book(days())), message));
  fails((ctx) => createElement(ctx.PhotoBox, { id: 'phones' }), /PhotoBox phones is a photo set: pass item/);
  fails((ctx) => createElement(ctx.Caption, { box: 'phones' }), /Caption phones is a photo set: pass item/);
  fails((ctx) => createElement(ctx.PhotoBox, { id: 'hero', item: 'phones-a' }), /PhotoBox hero: item is for photo sets/);
  fails((ctx) => createElement(ctx.PhotoBox, { id: 'other', item: 'phones-a' }), /declares no photo set other/);
  fails((ctx) => createElement(ctx.PhotoBox, { id: 'phones', item: 'phones-c' }), /phones-c is not one of the items the set shows/);
  fails((ctx) => createElement(ctx.PhotoBox, { id: 'phones', item: 'hero' }), /hero is not one of the items the set shows/);
  fails((ctx) => createElement(ctx.Caption, { box: 'phones', item: 'nope' }), /nope is not one of the items/);
  fails((ctx) => createElement(ctx.PhotoSetTarget, { id: 'hero' }), /PhotoSetTarget hero: this layout declares no photo set hero/);
});

test('ctx.Text and ctx.edit name an item’s parameters by its key', () => {
  let html = '';
  withDraw((ctx) => createElement(Fragment, null, ...(ctx.boxes.phones.items ?? []).map((item) =>
    createElement(ctx.Text, { key: item.id, parameter: 'boxes.' + item.id + '.caption' }))), () => { html = markup(book(days())); });
  assert.match(html, /<p data-edit="boxes\.phones-a\.caption">First<\/p><p data-edit="boxes\.phones-b\.caption">None<\/p>/);
  withDraw((ctx) => createElement(ctx.Text, { parameter: 'boxes.phones.caption' }), () =>
    assert.throws(() => markup(book(days())), /boxes\.phones\.caption, which this layout does not declare/, 'a set has no parameters of its own'));
  const info = templateInfo(template);
  const state = days();
  assert.deepEqual(resolveEditPath(info, 'days', 'boxes.phones-a.caption', undefined, state),
    { path: 'boxes.phones-a.caption', scope: 'box', owner: 'phones-a', key: 'caption', param: info.spreads.days.boxes.phones.parameters.caption });
  assert.equal(resolveEditPath(info, 'days', 'boxes.phones-c.caption', 'left', state)?.page, 'left', 'items beyond max stay addressable');
  assert.equal(resolveEditPath(info, 'days', 'boxes.phones-a.caption'), undefined, 'an item is known by the state that holds it');
  assert.equal(resolveEditPath(info, 'days', 'boxes.phones.caption', undefined, state), undefined);
  assert.equal(resolveEditPath(info, 'plain', 'boxes.phones-a.caption', undefined, state), undefined, 'a layout without the set');
  assert.equal(resolveEditPath(info, 'days', 'boxes.hero.caption', undefined, state), undefined);
});

test('PhotoSetTarget invites photos on the canvas, shows a glyph in a layout preview, and prints nothing', () => {
  const canvas = markup(book(days()));
  assert.match(canvas, /<div data-set-target="phones" data-empty="" class="if-photo if-set-target" style="[^"]*"><span class="if-placeholder">Drop photos<\/span><\/div>/);
  assert.match(markup(book(days(), 'layout-preview')), /<div data-set-target="phones"[^>]*><span class="if-placeholder if-layout-glyph" data-glyph="photo"/);
  for (const [view, mode] of [['thumbnail', 'edit'], [undefined, 'export']] as const) {
    assert.doesNotMatch(markup(book(days(), view, mode)), /data-set-target/, (view ?? mode) + ' draws no target');
  }
});

test('the Book check counts a set’s items against its min and max, items beyond max included', () => {
  const layout = template.spreads.days;
  assert.deepEqual(setCountFindings(layout, days(['phones-a']), 'on s'), []);
  assert.deepEqual(setCountFindings(layout, days([]), 'on s'), [{ code: 'photo-set-below-min', box: 'phones',
    message: 'Photo set Phone photos has 0 photos, fewer than the 1 it needs.', details: { set: 'phones', count: 0, min: 1 },
    suggestion: 'Add 1 photo to photo set phones on s, or choose a layout without it.' }]);
  assert.deepEqual(setCountFindings(layout, days(), 'on s'), [{ code: 'photo-set-over-max', box: 'phones',
    message: 'Photo set Phone photos has 3 photos, but the layout shows only the first 2.', details: { set: 'phones', count: 3, max: 2 },
    suggestion: 'Remove 1 photo from photo set phones on s, or choose a layout that shows more.' }]);
  assert.deepEqual(setCountFindings(template.spreads.single, days(), 'on s'), [], 'a set without limits is never off');
  assert.deepEqual(setCountFindings(template.spreads.plain, days(), 'on s'), [], 'a layout without the set says nothing of it');
  // A set is no empty photo box: its shown items are the photo boxes the check and the drawn layout expect.
  assert.deepEqual(Object.keys(expandedBoxes(layout, days())), ['hero', 'phones-a', 'phones-b']);
  assert.deepEqual(Object.keys(expandedBoxes(layout, days([]))), ['hero']);
});

test('content saved for a set’s items is declared wherever some layout declares the set', () => {
  const declared = declaredInTemplate(templateInfo(template).spreads);
  const state = days();
  assert.equal(declared.box('phones-a', 'photo', state), true);
  assert.equal(declared.box('phones-c', 'photo', state), true, 'beyond max too');
  assert.equal(declared.set('phones-a', state), 'phones');
  assert.equal(declared.box('phones-a', 'photo'), false, 'without the state that holds it, a key is no item');
  assert.equal(declared.box('phones-a', 'photo', { sets: { tablets: ['phones-a'] } }), false, 'nor in a set no layout declares');
  assert.equal(declared.box('phones-a', 'text', state), false);
  assert.equal(declared.box('hero', 'photo', state), true);
  assert.equal(declared.param('box phones', 'caption'), true, 'an item’s parameters are its set’s');
  const plainOnly = declaredInTemplate({ plain: templateInfo(template).spreads.plain });
  assert.equal(plainOnly.box('phones-a', 'photo', state), false);
});

test('fixtures give a declared set sample items that satisfy the saved-state rules', () => {
  const ids: FixtureSourceIds = { photo: { landscape: 'land', portrait: 'port' }, file: (extension) => 'bad' + extension };
  const cell = (fixture: FixtureCase): FixtureCell => ({ layout: 'days', case: fixture, spread: 'f-' + fixture, label: fixture });
  const info = templateInfo(template).spreads;
  const typical = fixtureSpread(cell('typical'), info.days, ids, 'text');
  assert.deepEqual(typical.sets, { phones: ['phones-fixture1', 'phones-fixture2'] }, 'three where max allows; here max is 2');
  assert.deepEqual(typical.boxes['phones-fixture1'], { params: { caption: 'None' }, photo: 'land' });
  assert.equal(spreadSchema.safeParse(typical).success, true);
  assert.deepEqual(fixtureSpread(cell('portrait-photos'), info.days, ids, 'text').boxes['phones-fixture2'].photo, 'port');
  const empty = fixtureSpread(cell('empty'), info.days, ids, 'text');
  assert.equal('sets' in empty, false, 'an empty set stores no entry');
  assert.deepEqual(Object.keys(empty.boxes), ['hero']);
  assert.equal(spreadSchema.safeParse(empty).success, true);
  const many = { ...info.single, boxes: { phones: { type: 'photoSet' as const, label: 'Phones', parameters: {}, min: 5 } } };
  assert.equal(fixtureSpread(cell('typical'), many, ids, 'text').sets?.phones.length, 5, 'at least min');
  assert.equal(fixtureSpread(cell('typical'), info.single, ids, 'text').sets?.phones.length, 3);
});

test('a reorder of a set’s items invalidates layout previews', () => {
  const summary = { id: 'r', folder: 'Book.imageflow', network: [], project: { params: {}, files: {}, spreads: [
    { id: 'one', definition: 'plain', params: {}, boxes: {}, elements: {} }, days(),
  ] }, photoIndex: {}, photos: {}, photoSizes: {}, texts: {}, sources: {} } as unknown as ProjectSummary;
  const info = { format: { label: 'Book' }, spreads: { plain: { span: 'spread' }, days: { span: 'spread' } } } as unknown as TemplateInfo;
  const key = () => layoutPreviewKey(summary, info, summary.project.spreads[0]);
  const before = key();
  summary.project.spreads[1].sets = { phones: ['phones-b', 'phones-a', 'phones-c'] };
  assert.notEqual(key(), before);
});

test('photo sets are part of the contract-1 baseline', () => {
  assert.ok((contract1Capabilities as readonly string[]).includes('photo-sets'));
  assert.ok((capabilities as readonly string[]).includes('photo-sets'));
  assert.equal(templateSchema.safeParse({ ...normalizeTemplate(declared) as object, requires: ['photo-sets'] }).success, true);
});
