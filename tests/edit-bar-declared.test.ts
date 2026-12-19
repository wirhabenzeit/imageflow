import assert from 'node:assert/strict';
import { test } from 'node:test';
import { z } from 'zod';
import { visibleControls } from '../src/controls';
import { declarationWarnings as check } from '../src/declaration-check';
import type { Schema } from '../src/declaration-check';
import { cropBar, editBarSchema, elementBar, popoverBar, resolveEditBarAction, settingsRow } from '../src/edit-bar';
import type { EditBar, EditBarItem } from '../src/edit-bar';
import { mm, printFormat } from '../src/format';
import { fieldsOf, inspectorModel } from '../src/inspector-model';
import type { InspectorNode } from '../src/inspector-model';
import { p } from '../src/parameters';
import { projectSchema } from '../src/project';
import { contract1Capabilities } from '../src/runtime-exports';
import { box, chooseFormat, templateInfo, templateSchema, unsupportedTemplate } from '../src/template';

// `bar` on a box or element (ADR 0017): which of its parameters show in the edit bar's row, and in which order.

const format = printFormat({
  label: 'Square', trim: { width: mm(200), height: mm(200) }, bleed: { all: mm(3), binding: mm(0) }, safe: mm(12),
  pageCount: { min: 2, max: 20, step: 2 }, ends: 'inside-covers',
});
const render = () => null;
const editor = { parameters: ['owned'], component: () => null, presentation: 'inline' as const };

const flag = (label: string) => p.boolean({ label, default: false });
const parameters = {
  a: flag('A'), b: flag('B'), c: flag('C'), d: flag('D'), e: flag('E'),
  size: p.number({ label: 'Size', default: 1, min: 0, max: 5 }),
  note: p.string({ label: 'Note', default: '' }),
  tracks: p.list({ label: 'Tracks', item: { name: p.string({ label: 'Name', default: '' }) } }),
};

const declare = (boxes: Record<string, unknown>, more: Record<string, unknown> = {}, elements: Record<string, unknown> = {}) =>
  ({ id: 'bar', version: '1', contract: 1, format, spreads: { main: { label: 'Main', render, boxes, elements } }, ...more });
const photo = (bar: unknown, extra: Record<string, unknown> = {}) => ({ type: 'photo', label: 'Photo', parameters, ...(bar === undefined ? {} : { bar }), ...extra });
const problems = (declared: unknown) => {
  const parsed = templateSchema.safeParse(declared);
  return parsed.success ? [] : parsed.error.issues.map(({ path, message }) => path.join('.') + ': ' + message);
};
const warnings = (declared: unknown) => check(declared, templateSchema as unknown as Schema).filter(({ code }) => code === 'declaration-bar-ignored');

const info = (declared: unknown) => {
  const parsed = templateSchema.safeParse(declared);
  assert.ok(parsed.success, problems(declared).join('\n'));
  return templateInfo(chooseFormat(parsed.data));
};
const book = (boxes: Record<string, unknown> = {}, sets?: Record<string, string[]>) => projectSchema.parse({
  schemaVersion: 7, title: 'Bar', params: {}, template: { id: 'bar', version: '1' }, texts: {}, files: {},
  spreads: [{ id: 's1', definition: 'main', params: {}, boxes, elements: {}, ...(sets ? { sets } : {}) }],
});

/** The nodes of one owner of the model, as a host shows them now. */
const shown = (declared: unknown, type: 'box' | 'element', id: string, project = book(), edits?: string[]) => {
  const model = inspectorModel(info(declared), project, { sheet: 's1', owner: { type, id }, ...(edits ? { edits } : {}) });
  const section = model.sections.find((held) => held.id === type + ':' + id);
  assert.ok(section, id);
  return visibleControls(section.nodes, section.values);
};

const keys = (items: readonly EditBarItem[]): unknown[] => items.map((item) => item.kind === 'parameter' ? item.field.target.key
  : item.kind === 'group' ? [item.label, keys(item.items)] : item.kind === 'flyout' ? { more: keys(item.items) } : item.id);
const row = (declared: unknown, project = book()) => keys(settingsRow('row', shown(declared, 'box', 'hero', project)));

test('without bar, the row is the first four that fit, and the model says nothing of a bar', () => {
  const nodes = shown(declare({ hero: photo(undefined) }), 'box', 'hero');
  assert.ok(fieldsOf(nodes).every((field) => !('bar' in field)));
  assert.deepEqual(keys(settingsRow('row', nodes)), ['a', 'b', 'c', 'd', { more: ['e', 'size', 'note', 'tracks'] }]);
});

test('bar chooses and orders the row, and the rest wait under More settings in their usual order', () => {
  assert.deepEqual(row(declare({ hero: photo(['size', 'c']) })), ['size', 'c', { more: ['a', 'b', 'd', 'e', 'note', 'tracks'] }]);
  assert.deepEqual(row(declare({ hero: photo([]) })), [{ more: ['a', 'b', 'c', 'd', 'e', 'size', 'note', 'tracks'] }]);
  // The box helpers take it where they take `controls`.
  assert.deepEqual(row(declare({ hero: box.photo('Photo', parameters, { bar: ['e'] }) })).slice(0, 1), ['e']);
  assert.deepEqual(box.markdown('Text', { parameters, bar: ['e'] }).bar, ['e']);
  assert.deepEqual(box.photoSet('Set', { parameters, bar: [] }).bar, []);
});

test('a named parameter is lifted out of its controls group, and skipped while when hides it or its group', () => {
  const controls = ['a', { group: 'Frame', controls: ['b', { parameter: 'size', when: { b: true } }] }, { group: 'Extra', when: { a: true }, controls: ['c'] }, 'd'];
  const declared = declare({ hero: photo(['size', 'c', 'd'], { controls }) });
  assert.deepEqual(row(declared), ['d', { more: ['a', ['Frame', ['b']]] }]);
  assert.deepEqual(row(declared, book({ hero: { params: { a: true, b: true } } })), ['size', 'c', 'd', { more: ['a', ['Frame', ['b']]] }]);
});

test('a named parameter a row cannot draw stays under More settings, and no more than four show', () => {
  assert.deepEqual(row(declare({ hero: photo(['note', 'tracks', 'e']) })), ['e', { more: ['a', 'b', 'c', 'd', 'size', 'note', 'tracks'] }]);
  assert.deepEqual(row(declare({ hero: photo(['e', 'd', 'c', 'b', 'a']) })), ['e', 'd', 'c', 'b', { more: ['a', 'size', 'note', 'tracks'] }]);
});

test('crop and popover bars take the box\'s bar; parameters marked besides it keep their own rule', () => {
  const declared = { ...declare({ hero: photo(['size', 'a']), body: { type: 'markdown', label: 'Story', parameters, bar: ['size'] } }), parameters: { ink: flag('Ink') } };
  const nodes = shown(declared, 'box', 'hero');
  const cropped = cropBar({ box: 'hero', label: 'Photo', revision: 0, zoom: 1, maxZoom: 4, photoActions: true, assigned: true, cropValues: true, canTurn: true,
    settings: [{ id: 'box', nodes }] });
  const settings = cropped.groups.find(({ id }) => id === 'settings:box')!.items;
  assert.deepEqual(keys(settings), ['size', 'a', { more: ['b', 'c', 'd', 'e', 'note', 'tracks'] }]);

  // A popover holds the box's block and the marked parameters in one row: they fill what the box's bar leaves.
  const model = inspectorModel(info(declared), book(), { sheet: 's1', owner: { type: 'box', id: 'body' }, edits: ['boxes.body.size', 'boxes.body.a', 'document.ink'] });
  const blocks = model.sections.filter(({ id }) => id === 'box:body' || id === 'marked').flatMap(({ nodes: held }) => held);
  const popped = popoverBar({ id: 'x', revision: 0, nodes: blocks });
  assert.deepEqual(keys(popped.groups.find(({ id }) => id === 'settings')!.items), ['size', 'ink', { more: ['a'] }]);
});

test('a photo set\'s item carries the set\'s bar, and an element its own', () => {
  const declared = declare({ phones: { type: 'photoSet', label: 'Phones', parameters, bar: ['c'] } }, {}, { map: { label: 'Map', parameters, bar: ['note'] } });
  const item = shown(declared, 'box', 'k1', book({ k1: { params: {}, photo: 'one' } }, { phones: ['k1'] }));
  assert.deepEqual(keys(settingsRow('row', item))[0], 'c');
  const element = shown(declared, 'element', 'map');
  assert.deepEqual(fieldsOf(element).filter(({ bar }) => bar === 0).map(({ target }) => target.key), ['note']);
});

const elementOf = (more: Record<string, unknown>) => declare({}, {}, { map: { label: 'Map', parameters: { ...parameters, owned: flag('Owned') }, editor, ...more } });
const element = (nodes: readonly InspectorNode[], inspectorHosted = false, disabled = false) =>
  elementBar({ element: 'map', subject: 'Map', revision: 0, nodes, inspectorHosted, disabled, flushing: false });
const group = (bar: EditBar, id: string) => bar.groups.find((held) => held.id === id)?.items;

test('the element bar shows every field without bar, and with it the named ones, the rest under More settings', () => {
  const controlled = (more: Record<string, unknown>) => shown(elementOf(more), 'element', 'map').filter((node) => node.kind === 'group' || node.target.key !== 'owned');
  const plain = element(controlled({}));
  assert.deepEqual(keys(group(plain, 'fields')!), ['a', 'b', 'c', 'd', 'e', 'size', 'note', 'tracks']);
  assert.equal(group(plain, 'more'), undefined);
  assert.deepEqual(plain.groups.map(({ id }) => id), ['title', 'fields', 'done']);

  // Any kind and any number: the element bar draws strings and lists, and has no limit of four.
  const bar = element(controlled({ bar: ['tracks', 'note', 'e', 'd', 'c'] }));
  assert.deepEqual(keys(group(bar, 'fields')!), ['tracks', 'note', 'e', 'd', 'c']);
  assert.deepEqual(keys(group(bar, 'more')!), [{ more: ['a', 'b', 'size'] }]);
  assert.ok(group(bar, 'fields')!.every((item) => item.kind === 'parameter' && item.oneLine));
  assert.deepEqual(keys(group(element(controlled({ bar: [] })), 'more')!), [{ more: ['a', 'b', 'c', 'd', 'e', 'size', 'note', 'tracks'] }]);
  assert.equal(group(element(controlled({ bar: [] })), 'fields'), undefined);

  // With the Inspector docked, the bar holds only what it held before: the lists.
  const docked = element(controlled({ bar: ['note'] }), true);
  assert.equal(group(docked, 'fields'), undefined);
  assert.deepEqual(keys(group(docked, 'more')!), [{ more: ['tracks'] }]);

  // What is under More settings takes actions, and goes off with the bar.
  const copy = editBarSchema.parse(JSON.parse(JSON.stringify(bar)));
  assert.deepEqual(copy, bar);
  const a = 'param:elements.map.a';
  assert.equal(resolveEditBarAction(copy, { owner: copy.owner, revision: 0, itemId: a, value: true }).ok, true);
  const off = element(controlled({ bar: ['note'] }), false, true);
  assert.deepEqual(resolveEditBarAction(off, { owner: off.owner, revision: 0, itemId: a, value: true }), { ok: false, reason: 'disabled' });
});

test('the choice is plain data: it survives a JSON round trip from template info to the bar', () => {
  const declared = declare({ hero: photo(['size']) });
  const sent = JSON.parse(JSON.stringify(info(declared))) as ReturnType<typeof info>;
  assert.deepEqual((sent.spreads.main.boxes.hero as { bar?: string[] }).bar, ['size']);
  const model = inspectorModel(sent, book(), { sheet: 's1', owner: { type: 'box', id: 'hero' } });
  assert.deepEqual(JSON.parse(JSON.stringify(model)), model);
  const bar = popoverBar({ id: 'x', revision: 0, nodes: JSON.parse(JSON.stringify(model.sections[0].nodes)) });
  assert.deepEqual(editBarSchema.parse(JSON.parse(JSON.stringify(bar))), bar);
  assert.deepEqual(keys(bar.groups.find(({ id }) => id === 'settings')!.items).slice(0, 1), ['size']);
});

test('bar names are refused as controls names are: unknown, repeated, or owned by the custom editor', () => {
  assert.deepEqual(problems(declare({ hero: photo(['a', 'size']) })), []);
  assert.deepEqual(problems(declare({ hero: photo([]) })), []);
  assert.deepEqual(problems(declare({ hero: photo(['nope', 'a', 'a']) })), [
    'spreads.main.boxes.hero.bar: Bar item nope names a parameter this scope does not declare.',
    'spreads.main.boxes.hero.bar: Bar item a is listed twice.',
  ]);
  assert.deepEqual(problems(elementOf({ bar: ['owned'] })), ['spreads.main.elements.map.bar: Bar item owned is edited by the custom editor, so it has no generated control.']);
  assert.match(problems(declare({ set: { type: 'photoSet', label: 'S', parameters, bar: ['nope'] } }))[0], /^spreads\.main\.boxes\.set\.bar: /);
  assert.match(problems(declare({ hero: photo('a') }))[0], /^spreads\.main\.boxes\.hero\.bar: /);
});

test('the Book check warns of a name the bar cannot show, and of a bar on an element without one', () => {
  const found = (declared: unknown) => warnings(declared).map(({ path, details }) => [path, details.reason, details.parameter ?? details.parameters]);
  assert.deepEqual(found(declare({ hero: photo(['size', 'a', 'b', 'c']) })), []);
  assert.deepEqual(found(declare({ hero: photo(['note', 'tracks', 'a']) })), [
    ['spreads.main.boxes.hero.bar', 'not-inline', 'note'], ['spreads.main.boxes.hero.bar', 'not-inline', 'tracks'],
  ]);
  assert.deepEqual(found(declare({ hero: photo(['e', 'd', 'c', 'b', 'a', 'size']) })), [['spreads.main.boxes.hero.bar', 'too-many', 'a, size']]);
  assert.deepEqual(found(declare({ hero: photo(['b', 'a'], { controls: ['a'] }) })), [['spreads.main.boxes.hero.bar', 'no-control', 'b']]);
  assert.deepEqual(found(elementOf({ bar: ['note', 'tracks', 'a', 'b', 'c', 'd'] })), []);
  assert.deepEqual(found(elementOf({ bar: ['a'], controls: ['b'] })), [['spreads.main.elements.map.bar', 'no-control', 'a']]);
  // An element without an editor is edited in the popover, whose row has a box's limits.
  assert.deepEqual(found(declare({}, {}, { map: { label: 'Map', parameters, bar: ['a'] } })), []);
  assert.deepEqual(found(declare({}, {}, { map: { label: 'Map', parameters, bar: ['note', 'a'] } })), [['spreads.main.elements.map.bar', 'not-inline', 'note']]);
  assert.deepEqual(found(declare({}, {}, { map: { label: 'Map', parameters, bar: ['e', 'd', 'c', 'b', 'a'] } })), [['spreads.main.elements.map.bar', 'too-many', 'a']]);
  assert.deepEqual(found(elementOf({ bar: ['a'], editor: { ...editor, presentation: 'dialog' } })), [['spreads.main.elements.map.bar', 'no-bar', undefined]]);
  // Unknown names are the schema's to report.
  assert.deepEqual(found(declare({ hero: photo(['nope']) })), []);
});

const coverFormats = { default: { kind: 'wrap', height: mm(246), panels: { back: mm(206), front: mm(206) },
  widths: { kind: 'fixed', value: { spine: mm(12) } }, outer: { kind: 'bleed', insets: { top: mm(3), right: mm(3), bottom: mm(3), left: mm(3) } },
  safe: Object.fromEntries(['back', 'spine', 'front'].map((panel) => [panel, { top: mm(5), right: mm(5), bottom: mm(5), left: mm(5) }])),
  output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' } } };
const covered = (hero: unknown, elements: Record<string, unknown> = {}, requires?: string[]) => ({ ...declare({ hero: photo(undefined) }), coverFormats,
  coverLayouts: { front: { label: 'Front', boxes: { hero }, elements, render } }, ...(requires ? { requires } : {}) });

test('a bar on a cover box needs cover-box-bar in requires; on a cover element it needs nothing', () => {
  assert.deepEqual(problems(covered(photo(['a']))), ['coverLayouts.front.boxes.hero.bar: Box hero of a cover layout has a bar, which older ImageFlow versions reject. Add \'cover-box-bar\' to the template\'s requires.']);
  assert.deepEqual(problems(covered(photo(['a']), {}, ['cover-box-bar'])), []);
  assert.match(problems(covered(photo(['nope']), {}, ['cover-box-bar']))[0], /^coverLayouts\.front\.boxes\.hero\.bar: Bar item nope/);
  assert.deepEqual(problems(covered(photo(undefined), { map: { label: 'Map', parameters, editor: { ...editor, parameters: ['a'] }, bar: ['b'] } })), []);
  assert.deepEqual(warnings(covered(photo(['note']), {}, ['cover-box-bar'])).map(({ path }) => path), ['coverLayouts.front.boxes.hero.bar']);
});

// ImageFlow 1.0, frozen (v1.0.0 src/template.tsx): `elements`, `boxSchema` and `photoSetSchema` are plain `z.object`,
// which drops a key it does not know; `coverLayout` and the boxes in it are `z.strictObject`, which refuses one.
const known = { label: z.string(), parameters: z.record(z.string(), z.unknown()), controls: z.unknown().optional() };
const elements10 = z.record(z.string(), z.object({ ...known, editor: z.unknown().optional() }));
const box10 = z.object({ ...known, type: z.enum(['photo', 'markdown']), flowOrder: z.number().optional(), composition: z.string().optional() });
const set10 = z.object({ ...known, type: z.literal('photoSet'), min: z.number().optional(), max: z.number().optional() });
const coverBox10 = z.strictObject({ ...known, type: z.enum(['photo', 'markdown']), composition: z.string().optional(), flowOrder: z.never().optional() });
const layout10 = z.object({ label: z.string(), boxes: z.record(z.string(), z.discriminatedUnion('type', [box10, set10])), elements: elements10 });
const cover10 = z.strictObject({ label: z.string(), formats: z.unknown().optional(), parameters: z.unknown().optional(), controls: z.unknown().optional(),
  boxes: z.record(z.string(), coverBox10), elements: elements10, render: z.unknown() });

test('ImageFlow 1.0 ignores bar on boxes, sets and elements with a warning, and refuses it on a cover box', () => {
  const held = { label: 'Photo', parameters: {}, bar: ['a'] };
  const layout = { label: 'Main', boxes: { hero: { type: 'photo', ...held }, body: { type: 'markdown', ...held }, set: { type: 'photoSet', ...held } }, elements: { map: held } };
  const loaded = layout10.parse(layout);
  for (const declared of [...Object.values(loaded.boxes), loaded.elements.map]) assert.equal('bar' in declared, false);
  // Its only finding is the unknown property, once for each, with no other key suggested.
  const unknown = check({ spreads: { main: layout } }, z.object({ spreads: z.record(z.string(), layout10) }) as unknown as Schema)
    .filter(({ code }) => code === 'declaration-unknown-property');
  assert.deepEqual(unknown.map(({ path, details }) => [path, details.didYouMean]),
    ['boxes.hero', 'boxes.body', 'boxes.set', 'elements.map'].map((path) => ['spreads.main.' + path + '.bar', undefined]));

  const cover = { label: 'Front', boxes: { hero: { type: 'photo', ...held } }, elements: {}, render };
  assert.equal(cover10.safeParse(cover).success, false);
  assert.equal(cover10.safeParse({ ...cover, boxes: {}, elements: { map: held } }).success, true);
  // A build without the capability, as every 1.0 build is, says the template is for a newer app.
  assert.equal((contract1Capabilities as readonly string[]).includes('cover-box-bar'), false);
  assert.match(unsupportedTemplate({ contract: 1, requires: ['cover-box-bar'] }, contract1Capabilities)!.message, /cover-box-bar.*Update ImageFlow/);
});
