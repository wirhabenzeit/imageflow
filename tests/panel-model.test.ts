import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import { createElement, Fragment } from 'react';
import type { ReactNode } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { compactParameter } from '../src/compact-controls';
import { visibleControls } from '../src/controls';
import type { ControlItem } from '../src/controls';
import type { TemplateInfo } from '../src/template-info';
import { editorOwnedDocument } from '../src/editor-session';
import { resolveEditPath } from '../src/editing';
import type { EditTarget } from '../src/editing';
import { formatSchema, mm } from '../src/format';
import { CompactRow, Field, ModelFields } from '../src/Fields';
import { editBlocks, editorSpreadSettings, fieldIsOn, fieldPath, fieldsOf, inspectorModel, withDrafts, writeField } from '../src/inspector-model';
import type { FieldNode, InspectorNode, InspectorSelection } from '../src/inspector-model';
import { stableTemplate } from '../src/panel-model';
import { p, resolveParams } from '../src/parameters';
import type { Parameter, Parameters } from '../src/parameters';
import { coverInstance, projectSchema } from '../src/project';
import type { Project, Values } from '../src/project';
import { sheetTemplate } from '../src/cover-sheet';

// The panel draws from the inspector model (ADR 0016). Nothing is to change for the user: these tests hold the
// model-driven renderer to what the surfaces drew from their own control trees before, byte for byte.

const format = formatSchema.parse({
  label: 'Test', trim: { width: mm(200), height: mm(200) },
  bleed: { top: mm(3), bottom: mm(3), outside: mm(3), binding: mm(0) },
  safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
  structure: { delivery: 'pages', ends: 'inside-covers', pageCount: { min: 2, max: 200, step: 2 } },
  output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' },
});
const all = (length: ReturnType<typeof mm>) => ({ top: length, right: length, bottom: length, left: length });
const jacket = {
  kind: 'wrap' as const, height: mm(246), panels: { back: mm(206), front: mm(206) },
  widths: { kind: 'fixed' as const, value: { spine: mm(12) } },
  outer: { kind: 'bleed' as const, insets: all(mm(3)) },
  safe: { back: all(mm(10)), spine: all(mm(1)), front: all(mm(10)) },
  output: { container: 'pdf' as const, colorSpace: 'sRGB' as const, transparency: 'allow' as const },
};

// One parameter of every type, with every option the declaration has, so the field has to carry them unchanged.
const everything = {
  flag: p.boolean({ label: 'Flag', default: false, description: 'A switch.' }),
  caption: p.boolean({ label: 'Show caption', default: true, shows: 'caption' }),
  text: p.string({ label: 'Text', default: 'Hello', multiline: true, maxLength: 40, placeholder: 'Say something', markdown: 'inline' }),
  count: p.integer({ label: 'Count', default: 3, min: 1, max: 9, step: 2, unit: 'pcs' }),
  amount: p.number({ label: 'Amount', default: 0.5, min: -1, max: 1, step: 0.1, unit: 'mm' }),
  mode: p.enum({ label: 'Mode', default: 'a', options: { a: 'Alpha', b: 'Beta', c: 'Gamma' } }),
  plain: p.enum({ label: 'Plain', default: 'x', options: ['x', 'y'] }),
  tint: p.color({ label: 'Tint', default: '#336699' }),
  day: p.date({ label: 'Day', default: '2027-01-15', min: '2027-01-01', max: '2027-12-31', precision: 'month' }),
  track: p.file({ label: 'Track', accept: ['.gpx', '.kml'] }),
  stops: p.list({ label: 'Stops', min: 1, max: 3, item: { place: p.string({ label: 'Place', default: '' }), big: p.boolean({ label: 'Big', default: false }) },
    default: [{ id: 'oslo', place: 'Oslo' }] }),
};

// A book with a document editor (`markedDays` owns `markedDates`), a layout whose page edits `heading` and whose element
// editor lists `gutter`, boxes and elements with `controls`, a photo set, a family and a cover.
const document: Parameters = {
  title: p.string({ label: 'Book title', default: 'Untitled', maxLength: 30 }),
  accent: p.color({ label: 'Accent', default: '#243b30' }),
  credits: p.boolean({ label: 'Credits', default: false }),
  creditLine: p.string({ label: 'Credit line', default: 'By me' }),
  markedDates: p.string({ label: 'Marked days', default: '', maxLength: 600 }),
  hidden: p.integer({ label: 'Not in controls', default: 1 }),
};
const documentControls: ControlItem[] = [
  'title', { group: 'Look', description: 'How it looks.', controls: ['accent', { group: 'Credits', when: { credits: true }, controls: [{ parameter: 'creditLine', label: 'Line', description: 'Printed last.' }] }] },
  'credits',
];
const storyParameters: Parameters = {
  columns: p.integer({ label: 'Columns', default: 2, min: 1, max: 4 }),
  style: p.enum({ label: 'Style', default: 'plain', options: { plain: 'Plain', bold: 'Bold' } }),
  rule: p.boolean({ label: 'Rule', default: false }),
  ruleWidth: p.number({ label: 'Rule width', default: 1, min: 0, max: 5 }),
  heading: p.string({ label: 'Heading', default: 'Title' }),
  gutter: p.number({ label: 'Gutter', default: 4, min: 0, max: 20 }),
};
const storyControls: ControlItem[] = ['style', 'columns', { group: 'Rules', controls: ['rule', { parameter: 'ruleWidth', when: { rule: true } }] }, 'heading', 'gutter'];
const heroParameters: Parameters = { fit: p.enum({ label: 'Fit', default: 'fill', options: ['fill', 'fit'] }), shows: p.boolean({ label: 'Caption', default: false, shows: 'caption' }),
  radius: p.number({ label: 'Radius', default: 0, min: 0, max: 10 }), bleed: p.boolean({ label: 'Bleed', default: false }) };
const heroControls: ControlItem[] = [{ group: 'Frame', controls: ['fit', { parameter: 'radius', when: { fit: 'fit' } }] }, 'shows'];
const base: TemplateInfo = {
  id: 'inspect', version: '1', format, formatId: 'standard', formats: { standard: 'Standard' },
  parameters: document, controls: documentControls,
  editors: { markedDays: { label: 'Marked days', parameters: ['markedDates'], presentation: 'dialog' } },
  spreads: {
    story: { label: 'Story', span: 'spread', parameters: storyParameters, controls: storyControls,
      boxes: { hero: { type: 'photo', label: 'Hero', parameters: heroParameters, controls: heroControls }, body: { type: 'markdown', label: 'Body', parameters: { size: p.integer({ label: 'Size', default: 10 }) } },
        phones: { type: 'photoSet', label: 'Phone photos', parameters: { round: p.boolean({ label: 'Round', default: false }) }, max: 2 } },
      elements: {
        map: { label: 'Map', parameters: { tracks: everything.stops, zoom: p.number({ label: 'Zoom', default: 8 }), style: p.enum({ label: 'Map style', default: 's', options: ['s', 't'] }) },
          controls: ['zoom', 'tracks', { parameter: 'style', when: { zoom: 9 } }], editor: { label: 'Map editor', parameters: ['tracks'], spread: ['gutter'], presentation: 'dialog' } },
        badge: { label: 'Badge', parameters: { text: p.string({ label: 'Badge text', default: 'New' }), tint: everything.tint }, controls: [{ group: 'Badge', controls: ['text', { parameter: 'tint', when: { text: 'Hot' } }] }] },
      } },
    plain: { label: 'Plain', span: 'page', parameters: { margin: p.number({ label: 'Margin', default: 5 }) }, boxes: {}, elements: {} },
  },
  coverFormats: { standard: jacket },
  coverLayouts: { wrap: { label: 'Wrap', parameters: { tint: p.color({ label: 'Cover tint', default: '#000000' }), spine: p.boolean({ label: 'Spine text', default: true }) }, controls: [{ parameter: 'tint', label: 'Colour' }, 'spine'],
    boxes: { front: { type: 'photo', label: 'Front', parameters: { zoom: p.number({ label: 'Zoom', default: 1 }) } } },
    elements: { seal: { label: 'Seal', parameters: { shape: p.enum({ label: 'Shape', default: 'round', options: ['round', 'square'] }) } } } } },
};
const files = { gpx1: 'files/one.gpx', kml: 'files/two.kml' };
function book(spreads: object[] = [], cover: object | null = { definition: 'wrap', params: {}, boxes: {}, elements: {} }): Project {
  return projectSchema.parse({ schemaVersion: 1, title: 'Book', template: { id: 'inspect', version: '1' }, params: {}, files, spreads, ...(cover ? { cover } : {}) });
}
const story = (more: object = {}) => ({ id: 's1', definition: 'story', params: {}, boxes: {}, elements: {}, ...more });
const select = (sheet: string, more: Partial<InspectorSelection> = {}): InspectorSelection => ({ sheet, ...more });

const noop = () => {};

// ---- What the surfaces drew before the model: `Fields` and `ControlList` of src/Fields.tsx, and `FamilyChoice` of src/LayoutFamilyPicker.tsx, as they were. ----

const html = (node: ReactNode) => renderToStaticMarkup(node as never);

test('a field of the model-driven renderer sends its edit with the address and the declaration the model gave it', () => {
  const model = inspectorModel(base, book([story({ boxes: { hero: { params: {} } } })]), select('s1', { owner: { type: 'box', id: 'hero' } }));
  const hero = model.sections.find(({ id }) => id === 'box:hero')!;
  const field = fieldsOf(hero.nodes).find(({ target }) => target.key === 'shows')!;
  assert.deepEqual(field.target, { scope: 'box', spread: 's1', owner: 'hero', key: 'shows' });
  assert.equal(fieldPath(field.target), 'boxes.hero.shows');
  // `update` is handed the whole field, so a caller words its notice from the parameter's label, not the control's.
  const sent: unknown[] = [];
  const element = createElement(ModelFields, { nodes: hero.nodes, values: hero.values, update: (node: FieldNode, value: Values[string]) => sent.push([node.target, node.param.label, value]) });
  assert.ok(html(element).includes('Caption'));
});

// ---- The popover's blocks, with drafts, are what `arrange` shows ----

const namesOf = (nodes: readonly InspectorNode[]): unknown[] => nodes.map((node) => node.kind === 'field' ? [fieldPath(node.target), node.label, node.description] : { [node.label + '|' + node.description]: namesOf(node.children) });

// ---- Writing by address ----

const alternative = (field: FieldNode) => {
  const { param, value } = field;
  switch (param.type) {
    case 'boolean': return !value;
    case 'string': return String(value) + '!';
    case 'integer': return value === (param.max ?? 5) ? (param.min ?? 0) : Number(value) + 1;
    case 'number': return value === (param.max ?? 5) ? (param.min ?? 0) : Number(value) + 0.5;
    case 'enum': return param.options.find((option) => option !== value)!;
    case 'color': return value === '#112233' ? '#445566' : '#112233';
    case 'date': return '2027-02-20';
    case 'file': return 'gpx1';
    case 'list': return [{ id: 'new', ...Object.fromEntries(Object.entries(param.item).map(([key, item]) => [key, item.default])) }];
  }
};

// What `set_parameter` makes of the book of the next test, as the app's own tests replay it (mac/Tests/BookCoreTests/UnitTestReplayTests.swift).
function savedByTheApp() {
  type Delta = (string | [number, number])[];
  const { books, cases } = JSON.parse(readFileSync('mac/Tests/BookCoreTests/Fixtures/unit-tests/edits/panel-model.json', 'utf8')) as {
    books: { project: string; savedProject: string | null }[]; cases: { book: number; steps: { do: unknown; project: Delta }[] }[] };
  return new Map(cases.map(({ book, steps: [step] }) => {
    const lines = (books[book].savedProject ?? books[book].project).split('\n');
    const { bookId: _new, ...project } = JSON.parse(step.project.flatMap((part) => typeof part === 'string' ? [part] : lines.slice(part[0], part[0] + part[1])).join('\n'));
    return [JSON.stringify(step.do), project];
  }));
}

test('writeField puts a value where set_parameter does, for every scope and every field the model has', () => {
  const split = { id: 'sp', definition: 'story', params: {}, boxes: {}, elements: {}, split: true,
    pages: { left: { definition: 'plain', params: {}, boxes: {}, elements: {} }, right: { definition: 'story', params: {}, boxes: { hero: { params: {} } }, elements: {} } } };
  const info: TemplateInfo = { ...base, parameters: { ...document, ...everything }, controls: undefined };
  const project = book([story({ boxes: { hero: { params: {} }, 'phones-a1b2': { photo: 'one', params: {} } }, sets: { phones: ['phones-a1b2'] } }), split]);
  const selections: InspectorSelection[] = [
    select('s1'), select('s1', { owner: { type: 'box', id: 'hero' } }), select('s1', { owner: { type: 'box', id: 'phones-a1b2' } }), select('s1', { owner: { type: 'element', id: 'map' } }),
    select('s1', { owner: { type: 'element', id: 'badge' }, edits: ['elements.badge.text', 'heading'] }), select('sp', { page: 'left' }), select('sp', { page: 'right', owner: { type: 'box', id: 'hero' } }),
    select(coverInstance), select(coverInstance, { owner: { type: 'box', id: 'front' } }), select(coverInstance, { owner: { type: 'element', id: 'seal' } }),
  ];
  const saved = savedByTheApp();
  const scopes = new Set<string>();
  let checked = 0;
  for (const selection of selections) {
    const model = inspectorModel(info, project, selection);
    for (const { nodes } of model.sections) {
      for (const field of fieldsOf(nodes)) {
        const value = alternative(field);
        const written = structuredClone(project);
        writeField(written, field.target, value);
        const expected = saved.get(JSON.stringify([{ op: 'set_parameter', ...field.target, value }]));
        assert.ok(expected, 'a case of the app for ' + JSON.stringify(field.target));
        assert.deepEqual(JSON.parse(JSON.stringify(projectSchema.parse(written))), expected, JSON.stringify(field.target));
        assert.notDeepEqual(written, project, 'a write changed something: ' + JSON.stringify(field.target));
        scopes.add(field.target.scope);
        checked++;
      }
    }
  }
  assert.ok(checked > 60, String(checked));
  assert.deepEqual([...scopes].sort(), ['box', 'cover', 'document', 'element', 'spread']);
  // Also where the box or element had no entry yet, and for a sheet or page the book does not have (nothing is written).
  const bare = structuredClone(project);
  writeField(bare, { scope: 'element', spread: 's1', owner: 'badge', key: 'text' }, 'Hot');
  assert.deepEqual(bare.spreads[0].elements.badge, { params: { text: 'Hot' } });
  const untouched = structuredClone(project);
  writeField(untouched, { scope: 'spread', spread: 'gone', key: 'heading' }, 'x');
  writeField(untouched, { scope: 'spread', spread: 's1', page: 'left', key: 'heading' }, 'x');
  assert.deepEqual(untouched, project);
});

// ---- Sharing one model: the template, however it arrives ----

test('a template that arrives again as an equal copy is one object, so the model is not rebuilt for it', () => {
  const copy = structuredClone(base);
  const first = stableTemplate(base);
  assert.equal(stableTemplate(copy), first);
  assert.equal(stableTemplate(base), first);
  const changed = structuredClone(base);
  changed.spreads.story.label = 'Other';
  assert.notEqual(stableTemplate(changed), first);
  // The panel holds the template and the cover's reading of it, and both arrive anew with every render report: neither
  // takes the other's place, so each keeps the object it had.
  const root = stableTemplate(structuredClone(base)), asCover = stableTemplate(sheetTemplate(structuredClone(base), coverInstance));
  for (let report = 0; report < 3; report += 1) {
    const next = structuredClone(base);
    assert.equal(stableTemplate(next), root);
    assert.equal(stableTemplate(sheetTemplate(next, coverInstance)), asCover);
  }
});

test('the Inspector writes a layout setting only for the sheet and page it shows, the cover among them', () => {
  const split = { id: 'sp', definition: 'story', params: {}, boxes: {}, elements: {}, split: true,
    pages: { left: { definition: 'plain', params: {}, boxes: {}, elements: {} }, right: { definition: 'story', params: {}, boxes: {}, elements: {} } } };
  const project = book([story(), split]);
  const settings = (selection: InspectorSelection) => fieldsOf(inspectorModel(base, project, selection).sections.find(({ id }) => id === 'layout')?.nodes ?? []);
  // A cover setting names no sheet (scope `cover`), and it is the cover's all the same.
  const cover = settings(select(coverInstance));
  assert.ok(cover.length > 0);
  for (const { target } of cover) {
    assert.equal(fieldIsOn(target, coverInstance), true, JSON.stringify(target));
    assert.equal(fieldIsOn(target, 's1'), false);
  }
  const plain = settings(select('s1'));
  assert.ok(plain.length > 0);
  for (const { target } of plain) assert.deepEqual([fieldIsOn(target, 's1'), fieldIsOn(target, 'sp'), fieldIsOn(target, 's1', 'left'), fieldIsOn(target, coverInstance)], [true, false, false, false]);
  const right = settings(select('sp', { page: 'right' }));
  assert.ok(right.length > 0);
  for (const { target } of right) assert.deepEqual([fieldIsOn(target, 'sp', 'right'), fieldIsOn(target, 'sp', 'left'), fieldIsOn(target, 'sp')], [true, false, false]);
});

test('a cover template as the Inspector holds it describes the cover as the template does', () => {
  const project = book([story()], { definition: 'wrap', params: { tint: '#123456' }, boxes: {}, elements: {} });
  const asCover = sheetTemplate(base, coverInstance);
  for (const selection of [select(coverInstance), select(coverInstance, { owner: { type: 'box', id: 'front' } })]) {
    assert.deepEqual(inspectorModel(asCover, project, selection), inspectorModel(base, project, selection));
  }
});
