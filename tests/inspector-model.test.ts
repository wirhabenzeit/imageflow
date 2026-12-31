import assert from 'node:assert/strict';
import { test } from 'node:test';
import { controlLayout, layoutFields, matches, visibleControls } from '../src/controls';
import type { ControlItem, ControlNode } from '../src/controls';
import { withDefaultCover } from '../src/default-cover';
import type { TemplateInfo } from '../src/desktop';
import { editorOwnedDocument } from '../src/editor-session';
import { resolveEditPath } from '../src/editing';
import type { EditTarget } from '../src/editing';
import { formatSchema, mm } from '../src/format';
import { arrange, attachedEditPaths, editorFallback, editorSpreadSettings, fieldIsOn, inspectorModel, markedSettings, ownerEditPaths, settingsOnPage, shownFields, writeField } from '../src/inspector-model';
import type { FieldNode, InspectorModel, InspectorNode, InspectorSelection, Section } from '../src/inspector-model';
import { axisOptions, pickerAxes } from '../src/layouts';
import { p, resolveParams } from '../src/parameters';
import type { Parameters } from '../src/parameters';
import { boxDeclaration } from '../src/photo-sets';
import { coverInstance, projectSchema } from '../src/project';
import type { PageSide, Project, SpreadState, Values } from '../src/project';
import { projectOperationSchema } from '../src/project-operations';
import { capabilitiesFor } from '../src/runtime-exports';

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

const fieldsOf = (nodes: InspectorNode[]): FieldNode[] => nodes.flatMap((node) => node.kind === 'field' ? [node] : fieldsOf(node.children));
const section = (model: InspectorModel, id: string): Section => model.sections.find((item) => item.id === id) ?? assert.fail('no section ' + id + ' in ' + model.sections.map((item) => item.id));
const keys = (nodes: InspectorNode[]) => fieldsOf(nodes).map(({ target }) => target.key);
const shapeOf = (nodes: InspectorNode[]): unknown[] => nodes.map((node) => node.kind === 'field' ? node.target.key : { [node.label]: shapeOf(node.children) });
const shape = (nodes: InspectorNode[], values = {}) => shapeOf(visibleControls(nodes, values as never));

test('every parameter type and option reaches its field unchanged', () => {
  const info: TemplateInfo = { ...base, parameters: everything, controls: undefined, editors: undefined };
  const model = inspectorModel(info, book(), select('missing'));
  const doc = section(model, 'document');
  assert.deepEqual(keys(doc.nodes), Object.keys(everything));
  for (const field of fieldsOf(doc.nodes)) {
    assert.deepEqual(field.param, everything[field.target.key as keyof typeof everything], field.target.key);
    assert.equal(field.label, field.param.label);
    assert.deepEqual(field.target, { scope: 'document', key: field.target.key });
  }
  const by = (key: string) => fieldsOf(doc.nodes).find((field) => field.target.key === key)!;
  assert.deepEqual(by('day').param, { ...everything.day, min: '2027-01-01', max: '2027-12-31', precision: 'month' });
  assert.deepEqual(by('stops').param, { ...everything.stops, min: 1, max: 3 });
  assert.deepEqual(by('track').param, { ...everything.track, accept: ['.gpx', '.kml'] });
  assert.deepEqual(by('text').param, { ...everything.text, maxLength: 40, placeholder: 'Say something', multiline: true, markdown: 'inline' });
  assert.deepEqual(by('count').param, { ...everything.count, min: 1, max: 9, step: 2, unit: 'pcs' });
  assert.deepEqual(by('mode').param, { ...everything.mode, options: ['a', 'b', 'c'], labels: { a: 'Alpha', b: 'Beta', c: 'Gamma' } });
  assert.deepEqual(by('caption').param, { ...everything.caption, shows: 'caption' });
  // Values are resolved, defaults applied, and lists carry their item IDs; `compact` is the bar rule.
  assert.deepEqual(Object.fromEntries(fieldsOf(doc.nodes).map(({ target, value }) => [target.key, value])), resolveParams(everything, {}));
  assert.deepEqual(by('stops').value, [{ id: 'oslo', place: 'Oslo', big: false }]);
  assert.deepEqual(fieldsOf(doc.nodes).filter(({ compact }) => compact).map(({ target }) => target.key), ['flag', 'caption', 'count', 'amount', 'mode', 'plain']);
  assert.equal(by('flag').param.description, 'A switch.');
});

test('a saved value shows, and one the template does not allow falls back to the default', () => {
  const project = book([story()]);
  project.params = { title: 'Mine', accent: 'red', credits: true };
  const doc = section(inspectorModel(base, project, select('s1')), 'document');
  assert.deepEqual(fieldsOf(doc.nodes).map(({ target, value }) => [target.key, value]), [['title', 'Mine'], ['accent', '#243b30'], ['creditLine', 'By me'], ['credits', true]]);
});

test('controls give order, groups, labels, descriptions and nested conditions, kept as data', () => {
  const doc = section(inspectorModel(base, book([story()]), select('s1')), 'document');
  // The whole tree: the conditional group is there, with its condition, though credits is off.
  assert.deepEqual(shapeOf(doc.nodes), ['title', { Look: ['accent', { Credits: ['creditLine'] }] }, 'credits']);
  const look = doc.nodes[1];
  assert.ok(look.kind === 'group' && look.description === 'How it looks.' && look.when === undefined);
  const credits = look.kind === 'group' ? look.children[1] : undefined;
  assert.deepEqual(credits?.kind === 'group' && credits.when, { credits: true });
  const line = fieldsOf(doc.nodes).find(({ target }) => target.key === 'creditLine')!;
  assert.deepEqual([line.label, line.description, line.param.label], ['Line', 'Printed last.', 'Credit line']);
  // The saved values hide it, a draft that turns credits on shows it: the same tree, another evaluation.
  assert.deepEqual(shape(doc.nodes, doc.values), ['title', { Look: ['accent'] }, 'credits']);
  assert.deepEqual(shape(doc.nodes, { ...doc.values, credits: true }), ['title', { Look: ['accent', { Credits: ['creditLine'] }] }, 'credits']);
  // `hidden` is declared but not in controls, and markedDates belongs to the editor: neither has a generated control.
  assert.equal(keys(doc.nodes).includes('hidden'), false);
  assert.equal(keys(doc.nodes).includes('markedDates'), false);
  // A group left with no control at all, however the values are, is not in the tree.
  const empty = inspectorModel({ ...base, controls: [{ group: 'None', controls: ['markedDates'] }, 'title'] }, book(), select('s1'));
  assert.deepEqual(shapeOf(section(empty, 'document').nodes), ['title']);
});

test('the visible tree equals what controlLayout gives with today\'s exclusions, for every value of the conditions', () => {
  const project = book([story({ boxes: { hero: { params: {} } } })]);
  const model = inspectorModel(base, project, select('s1', { owner: { type: 'box', id: 'hero' } }));
  // Today's UI: Book settings leave out the editors' parameters, the layout's section those an element editor lists.
  const cases: [string, Parameters, ControlItem[] | undefined, readonly string[]][] = [
    ['document', document, documentControls, editorOwnedDocument(base)],
    ['layout', storyParameters, storyControls, editorSpreadSettings(base.spreads.story)],
    ['box:hero', heroParameters, heroControls, []],
  ];
  const flat = (nodes: { kind: string; key?: string; target?: { key: string }; label: string; description?: string; children?: unknown[] }[]): unknown[] =>
    nodes.map((node) => node.kind === 'field' ? [node.key ?? node.target!.key, node.label, node.description] : [node.label, node.description, flat(node.children as never)]);
  for (const [id, parameters, controls, exclude] of cases) {
    const { nodes } = section(model, id);
    for (const change of [{}, { credits: true }, { rule: true }, { fit: 'fit' }, { rule: true, style: 'bold', credits: true, fit: 'fit' }] as Values[]) {
      const values = { ...resolveParams(parameters, {}), ...change };
      const expected = controlLayout(parameters, controls, values, exclude);
      assert.deepEqual(flat(visibleControls(nodes, values)), flat(expected), id + ' ' + JSON.stringify(change));
      assert.deepEqual(fieldsOf(visibleControls(nodes, values)).map(({ target }) => target.key), layoutFields(expected).map(({ key }) => key));
    }
  }
  assert.equal(matches({ a: [1, 2] }, { a: 2 }), true);
});

test('a layout section holds the sheet\'s settings, less those the page edits and those an element editor lists', () => {
  const project = book([story({ params: { rule: true, columns: 3 } })]);
  const model = inspectorModel(base, project, select('s1'));
  assert.deepEqual(model.sheet, { id: 's1', cover: false, split: false, layout: 'story' });
  const layout = section(model, 'layout');
  assert.deepEqual([layout.kind, layout.title], ['layout', 'Spread settings']);
  // `gutter` is listed by the map element's editor (static); `heading` is edited on the page only if the host says so.
  assert.deepEqual(shapeOf(layout.nodes), ['style', 'columns', { Rules: ['rule', 'ruleWidth'] }, 'heading']);
  assert.deepEqual(layout.values, resolveParams(storyParameters, { rule: true, columns: 3 }));
  assert.deepEqual(shape(layout.nodes, layout.values), ['style', 'columns', { Rules: ['rule', 'ruleWidth'] }, 'heading']);
  assert.deepEqual(shape(layout.nodes, { ...layout.values, rule: false }), ['style', 'columns', { Rules: ['rule'] }, 'heading']);
  assert.deepEqual(shapeOf(section(inspectorModel(base, project, select('s1'), { onPage: ['heading'] }), 'layout').nodes), ['style', 'columns', { Rules: ['rule', 'ruleWidth'] }]);
  assert.deepEqual(inspectorModel(base, project, select('s1'), { onPage: ['heading', 'style', 'columns', 'rule', 'ruleWidth'] }).sections.map(({ id }) => id).includes('layout'), false);
  // Addresses: the spread, and on a page its page.
  assert.deepEqual(fieldsOf(layout.nodes)[0].target, { scope: 'spread', spread: 's1', key: 'style' });
});

test('the cover is a sheet of its own, with its layout\'s settings', () => {
  const model = inspectorModel(base, book([story()]), select(coverInstance));
  assert.deepEqual(model.sheet, { id: coverInstance, cover: true, split: false, layout: 'wrap' });
  const cover = section(model, 'layout');
  assert.deepEqual([cover.kind, cover.title, keys(cover.nodes)], ['cover', 'Cover settings', ['tint', 'spine']]);
  assert.deepEqual(fieldsOf(cover.nodes).map(({ target, label }) => [target, label]), [[{ scope: 'cover', key: 'tint' }, 'Colour'], [{ scope: 'cover', key: 'spine' }, 'Spine text']]);
  // A cover's boxes and elements are addressed `cover: true`; it has no family picker.
  const seal = inspectorModel(base, book(), select(coverInstance, { owner: { type: 'element', id: 'seal' } }));
  assert.deepEqual(fieldsOf(section(seal, 'element:seal').nodes).map(({ target }) => target), [{ scope: 'element', cover: true, owner: 'seal', key: 'shape' }]);
  assert.equal(seal.family, undefined);
  // A book whose file holds no cover has the one its format offers, as every view and the commands see it: the first
  // cover layout, with defaults, and a field of it is a command the book accepts although nothing is saved yet.
  const unsaved = book([story()], null);
  const none = inspectorModel(base, unsaved, select(coverInstance));
  assert.deepEqual([none.sheet.layout, none.sheet.problem, keys(section(none, 'layout').nodes)], ['wrap', undefined, ['tint', 'spine']]);
  const field = fieldsOf(section(none, 'layout').nodes)[0];
  const written = withDefaultCover(structuredClone(unsaved), base);
  writeField(written, field.target, '#102030');
  assert.equal(fieldsOf(section(inspectorModel(base, written, select(coverInstance)), 'layout').nodes)[0].value, '#102030');
  assert.equal(Object.hasOwn(unsaved, 'cover'), false, 'the project it was given is not changed');
  // A page named with the cover is not the cover's: its settings are read from the cover itself.
  assert.deepEqual(inspectorModel(base, book([story()]), select(coverInstance, { page: 'left' })).sheet, { id: coverInstance, cover: true, split: false, layout: 'wrap' });
});

test('a box has its own section in the order controls give, a photo set item the set\'s parameters', () => {
  const project = book([story({ boxes: { hero: { params: { fit: 'fit', radius: 4 } }, 'phones-a1b2': { photo: 'one', params: { round: true } } }, sets: { phones: ['phones-a1b2'] } })]);
  const hero = section(inspectorModel(base, project, select('s1', { owner: { type: 'box', id: 'hero' } })), 'box:hero');
  assert.deepEqual([hero.kind, hero.title], ['box', 'Hero']);
  assert.deepEqual(shapeOf(hero.nodes), [{ Frame: ['fit', 'radius'] }, 'shows']);
  assert.deepEqual(fieldsOf(hero.nodes).map(({ target }) => target), ['fit', 'radius', 'shows'].map((key) => ({ scope: 'box', spread: 's1', owner: 'hero', key })));
  assert.deepEqual(hero.values, { fit: 'fit', shows: false, radius: 4, bleed: false });
  // `bleed` is a parameter the controls leave out: no control, no field.
  assert.equal(keys(hero.nodes).includes('bleed'), false);
  assert.deepEqual(shape(hero.nodes, { ...hero.values, fit: 'fill' }), [{ Frame: ['fit'] }, 'shows']);
  const item = inspectorModel(base, project, select('s1', { owner: { type: 'box', id: 'phones-a1b2' } }));
  assert.deepEqual([section(item, 'box:phones-a1b2').title, keys(section(item, 'box:phones-a1b2').nodes), fieldsOf(section(item, 'box:phones-a1b2').nodes)[0].value], ['Phone photos 1', ['round'], true]);
  // A box the layout does not declare has no section, and nothing else changes.
  assert.deepEqual(inspectorModel(base, project, select('s1', { owner: { type: 'box', id: 'nope' } })).sections.map(({ id }) => id), ['layout', 'document', 'document-editor:markedDays']);
});

test('only the parameters a node edits are in its section, and other marked ones are beside it', () => {
  const project = book([story({ boxes: { hero: { params: {} } } })]);
  const edits = ['boxes.hero.fit', 'heading', 'document.title', 'boxes.hero.shows', 'document.title'];
  const model = inspectorModel(base, project, select('s1', { owner: { type: 'box', id: 'hero' }, edits }));
  assert.deepEqual(model.sections.map(({ id }) => id).slice(0, 4), ['layout', 'box:hero', 'marked', 'document']);
  assert.deepEqual(shapeOf(section(model, 'box:hero').nodes), [{ Frame: ['fit'] }, 'shows']);
  const marked = fieldsOf(section(model, 'marked').nodes);
  assert.deepEqual(marked.map(({ target }) => target), [{ scope: 'spread', spread: 's1', key: 'heading' }, { scope: 'document', key: 'title' }]);
  // A node that marks only a spread heading: no owner, one marked field.
  const alone = inspectorModel(base, project, select('s1', { edits: ['heading'] }));
  assert.deepEqual(keys(section(alone, 'marked').nodes), ['heading']);
});

test('an element editor\'s parameters are left out of the element and returned as a fallback, with the layout settings it lists', () => {
  const project = book([story({ params: { gutter: 9 }, elements: { map: { params: { zoom: 9, tracks: [{ id: 'a', place: 'x' }] } } } })]);
  const model = inspectorModel(base, project, select('s1', { owner: { type: 'element', id: 'map' } }));
  const generated = section(model, 'element:map');
  // The rest of the element: `tracks` is the editor's; `style` needs zoom 9, which is saved.
  assert.deepEqual(shape(generated.nodes, generated.values), ['zoom', 'style']);
  assert.deepEqual(keys(generated.nodes), ['zoom', 'style']);
  assert.equal(section(model, 'layout').nodes.some((node) => keys([node]).includes('gutter')), false);
  const fallback = section(model, 'element-editor:map');
  assert.deepEqual([fallback.kind, fallback.title, fallback.editor], ['editor-fallback', 'Map editor', { kind: 'element', id: 'map' }]);
  assert.deepEqual(fieldsOf(fallback.nodes).map(({ target, value }) => [target, value]), [
    [{ scope: 'element', spread: 's1', owner: 'map', key: 'tracks' }, [{ id: 'a', place: 'x', big: false }]],
    [{ scope: 'spread', spread: 's1', key: 'gutter' }, 9]]);
  // An element without an editor has no fallback; the selection does not matter to the document editors'.
  const badge = inspectorModel(base, project, select('s1', { owner: { type: 'element', id: 'badge' } }));
  assert.deepEqual(badge.sections.map(({ id }) => id), ['layout', 'element:badge', 'document', 'document-editor:markedDays']);
});

test('a document editor\'s parameters are out of the book\'s settings and returned as a fallback, whatever the host', () => {
  for (const sheet of ['s1', coverInstance, 'missing']) {
    const model = inspectorModel(base, book([story()]), select(sheet));
    assert.equal(keys(section(model, 'document').nodes).includes('markedDates'), false);
    const fallback = section(model, 'document-editor:markedDays');
    assert.deepEqual([fallback.kind, fallback.title, fallback.editor, keys(fallback.nodes)], ['editor-fallback', 'Marked days', { kind: 'document', id: 'markedDays' }, ['markedDates']]);
    assert.deepEqual(fieldsOf(fallback.nodes)[0].target, { scope: 'document', key: 'markedDates' });
  }
  // The model reads no capability: the same sections for a host without `panel-editors` (the option does not exist).
  assert.equal(capabilitiesFor({ without: ['panel-editors'] }).includes('panel-editors'), false);
  assert.deepEqual(editorOwnedDocument(base), ['markedDates']);
});

test('the fallback of an editor whose frame fails is its section: the selected element\'s, or the document editor\'s', () => {
  const project = book([story()]);
  const owned = inspectorModel(base, project, select('s1', { owner: { type: 'element', id: 'map' } }));
  assert.equal(editorFallback(owned, { kind: 'element', id: 'map' }), section(owned, 'element-editor:map'));
  assert.equal(editorFallback(owned, { kind: 'document', id: 'markedDays' }), section(owned, 'document-editor:markedDays'));
  // An element's section is in the model of a selection that has it as owner: none without, for an element without an editor, or another's.
  const none = inspectorModel(base, project, select('s1'));
  assert.equal(editorFallback(none, { kind: 'element', id: 'map' }), undefined);
  assert.equal(editorFallback(inspectorModel(base, project, select('s1', { owner: { type: 'element', id: 'badge' } })), { kind: 'element', id: 'badge' }), undefined);
  assert.equal(editorFallback(owned, { kind: 'element', id: 'badge' }), undefined);
  // The same id of the other kind is another editor; an editor the template does not have, or no model yet, has none.
  assert.equal(editorFallback(owned, { kind: 'document', id: 'map' }), undefined);
  assert.equal(editorFallback(owned, { kind: 'document', id: 'nothing' }), undefined);
  assert.equal(editorFallback(undefined, { kind: 'document', id: 'markedDays' }), undefined);
  // What it holds is what a write needs: each field's address writes the project where the editor's own save would.
  const [tracks, gutter] = fieldsOf(section(owned, 'element-editor:map').nodes);
  const files = structuredClone(project);
  writeField(files, tracks.target, [{ id: 'z', place: 'Rome', big: true }]);
  writeField(files, gutter.target, 4);
  assert.deepEqual(files.spreads[0].elements.map.params.tracks, [{ id: 'z', place: 'Rome', big: true }]);
  assert.equal(files.spreads[0].params.gutter, 4);
  writeField(files, fieldsOf(section(owned, 'document-editor:markedDays').nodes)[0].target, '2027-01-02');
  assert.equal(files.params.markedDates, '2027-01-02');
  // A sheet the book does not have is not written, and a field of another sheet or page is not this editor's (`fieldIsOn`).
  const before = JSON.stringify(files);
  writeField(files, { ...gutter.target, spread: 'missing' }, 1);
  assert.equal(JSON.stringify(files), before);
  assert.equal(fieldIsOn(gutter.target, 's1', undefined), true);
  assert.equal(fieldIsOn(gutter.target, 's2', undefined), false);
  assert.equal(fieldIsOn(gutter.target, 's1', 'left'), false);
});

test('what the page edits is left out by the host\'s list and the static `editor.spread` is computed here', () => {
  const definition = base.spreads.story;
  assert.deepEqual(editorSpreadSettings(definition), ['gutter']);
  const targets = [
    { owner: undefined, edits: ['heading', 'document.title'] }, { owner: { type: 'element' as const, id: 'map' }, edits: ['columns', 'elements.map.zoom'] },
    { owner: { type: 'element' as const, id: 'badge' }, edits: ['style'] }, { owner: { type: 'box' as const, id: 'hero' }, edits: ['boxes.hero.fit', 'rule'] },
  ];
  // A marked node inside an element with its own editor opens that editor, so what it marks stays in the panel.
  assert.deepEqual(markedSettings(targets, definition), ['heading', 'style', 'rule']);
  assert.deepEqual([...settingsOnPage(targets, definition)].sort(), ['gutter', 'heading', 'rule', 'style']);
  assert.deepEqual([...settingsOnPage([], undefined)], []);
  assert.deepEqual(ownerEditPaths('element', 'map', definition.elements.map.parameters), ['elements.map.tracks', 'elements.map.zoom', 'elements.map.style']);
  assert.deepEqual(attachedEditPaths(['boxes.hero.fit', 'heading', 'boxes.heroine.x', 'elements.hero.y'], { type: 'box', id: 'hero' }), ['heading', 'boxes.heroine.x', 'elements.hero.y']);
  const model = inspectorModel(base, book([story()]), select('s1'), { onPage: [...markedSettings(targets, definition)] });
  assert.deepEqual(shapeOf(section(model, 'layout').nodes), ['columns', { Rules: ['ruleWidth'] }]);
});

test('arrange gives the popover what it showed: drafts decide the conditions, marked fields always show', () => {
  const project = book([story({ boxes: { hero: { params: {} } }, elements: { badge: { params: { text: 'Hot' } } } })]);
  const spread = project.spreads[0];
  const resolve = (...paths: string[]) => paths.map((path) => resolveEditPath(base, 'story', path)).filter((target) => !!target);
  const hero = resolve('boxes.hero.fit', 'boxes.hero.radius', 'boxes.hero.shows', 'heading');
  const names = (items: ReturnType<typeof arrange>): unknown[] => items.map((item) => item.kind === 'field' ? item.target.path : { [item.label]: names(item.children) });
  assert.deepEqual(names(arrange(hero, base, spread, {})), [{ Frame: ['boxes.hero.fit'] }, 'boxes.hero.shows', 'heading']);
  assert.deepEqual(names(arrange(hero, base, spread, { 'boxes.hero.fit': 'fit' })), [{ Frame: ['boxes.hero.fit', 'boxes.hero.radius'] }, 'boxes.hero.shows', 'heading']);
  const badge = resolve('elements.badge.text', 'elements.badge.tint');
  assert.deepEqual(names(arrange(badge, base, spread, {})), [{ Badge: ['elements.badge.text', 'elements.badge.tint'] }]);
  assert.deepEqual(names(arrange(badge, base, spread, { 'elements.badge.text': 'Cold' })), [{ Badge: ['elements.badge.text'] }]);
  assert.deepEqual(shownFields(arrange(hero, base, spread, {})).map(({ label }) => label), ['Fit', 'Caption', 'Heading']);
  // The model's tree for the same node evaluates to the same: saved values, then the same draft laid over them.
  const model = inspectorModel(base, project, select('s1', { owner: { type: 'box', id: 'hero' }, edits: hero.map(({ path }) => path) }));
  const box = section(model, 'box:hero');
  assert.deepEqual(shape(box.nodes, box.values), [{ Frame: ['fit'] }, 'shows']);
  assert.deepEqual(shape(box.nodes, { ...box.values, fit: 'fit' }), [{ Frame: ['fit', 'radius'] }, 'shows']);
});

// `arrange` as EditPopover had it before it moved here, to check the move changed nothing.
type LegacyShown = { kind: 'field'; target: EditTarget; label: string; description?: string } | { kind: 'group'; label: string; description?: string; children: LegacyShown[] };
function legacyArrange(targets: EditTarget[], template: TemplateInfo, spread: SpreadState, drafts: Record<string, Values[string]>): LegacyShown[] {
  const layout = template.spreads[spread.definition];
  const shown: LegacyShown[] = [];
  const done = new Set<string>();
  for (const target of targets) {
    if (done.has(target.path)) continue;
    const declaration = target.scope === 'box' ? boxDeclaration(layout, spread, target.owner!, { beyondMax: true }) : target.scope === 'element' ? layout?.elements[target.owner!] : undefined;
    if (!declaration) {
      done.add(target.path);
      shown.push({ kind: 'field', target, label: target.param.label });
      continue;
    }
    const same = targets.filter((item) => item.scope === target.scope && item.owner === target.owner);
    for (const item of same) done.add(item.path);
    const saved = (target.scope === 'box' ? spread.boxes : spread.elements)[target.owner!]?.params ?? {};
    const values = { ...resolveParams(declaration.parameters, saved),
      ...Object.fromEntries(same.filter(({ path }) => path in drafts).map(({ key, path }) => [key, drafts[path]])) };
    const byKey = new Map(same.map((item) => [item.key, item]));
    const prune = (nodes: ControlNode[]): LegacyShown[] => nodes.flatMap((node): LegacyShown[] => {
      if (node.kind === 'field') {
        const item = byKey.get(node.key);
        return item ? [{ kind: 'field', target: item, label: node.label, ...(node.description ? { description: node.description } : {}) }] : [];
      }
      const children = prune(node.children);
      return children.length ? [{ kind: 'group', label: node.label, ...(node.description ? { description: node.description } : {}), children }] : [];
    });
    shown.push(...prune(controlLayout(declaration.parameters, declaration.controls, values)));
  }
  return shown;
}

test('arrange is what EditPopover computed before it moved, for every mix of targets and drafts', () => {
  const project = book([story({ boxes: { hero: { params: { fit: 'fit' } }, 'phones-a1b2': { photo: 'one', params: {} } }, sets: { phones: ['phones-a1b2'] },
    elements: { badge: { params: { text: 'Hot' } }, map: { params: { zoom: 9 } } } })]);
  const spread = project.spreads[0];
  const paths = ['boxes.hero.fit', 'boxes.hero.radius', 'boxes.hero.shows', 'boxes.hero.bleed', 'heading', 'document.title', 'boxes.phones-a1b2.round', 'boxes.body.size',
    'elements.badge.text', 'elements.badge.tint', 'elements.map.zoom', 'elements.map.style', 'elements.map.tracks', 'columns'];
  const targets = paths.map((path) => resolveEditPath(base, 'story', path, undefined, spread)!);
  assert.ok(targets.every((target) => !!target));
  const drafts: Record<string, Values[string]>[] = [{}, { 'boxes.hero.fit': 'fill' }, { 'elements.badge.text': 'Cold', 'elements.map.zoom': 3 }, { 'boxes.hero.radius': 2, heading: 'x' }];
  const orders = [targets, [...targets].reverse(), targets.filter((_, i) => i % 2 === 0), [targets[4], targets[0], targets[1], targets[0]]];
  for (const order of orders) for (const draft of drafts) assert.deepEqual(arrange(order, base, spread, draft), legacyArrange(order, base, spread, draft), JSON.stringify(draft));
});

test('a split sheet is addressed by page, and each page has its own layout and values', () => {
  const split = { id: 'sp', definition: 'story', params: {}, boxes: {}, elements: {}, split: true,
    pages: { left: { definition: 'plain', params: { margin: 8 }, boxes: {}, elements: {} }, right: { definition: 'story', params: { columns: 4 }, boxes: { hero: { params: {} } }, elements: {} } } };
  const project = book([split]);
  const left = inspectorModel(base, project, select('sp', { page: 'left' }));
  assert.deepEqual(left.sheet, { id: 'sp', page: 'left', cover: false, split: true, layout: 'plain' });
  assert.deepEqual(fieldsOf(section(left, 'layout').nodes).map(({ target, value, ...rest }) => [target, value, rest.label]), [[{ scope: 'spread', spread: 'sp', page: 'left', key: 'margin' }, 8, 'Margin']]);
  assert.equal(section(left, 'layout').title, 'Page settings');
  const right = inspectorModel(base, project, select('sp', { page: 'right', owner: { type: 'box', id: 'hero' } }));
  assert.equal(fieldsOf(section(right, 'layout').nodes).find(({ target }) => target.key === 'columns')?.value, 4);
  assert.deepEqual(fieldsOf(section(right, 'box:hero').nodes)[0].target, { scope: 'box', spread: 'sp', page: 'right', owner: 'hero', key: 'fit' });
  // Without a page, a split sheet has no layout of its own to show.
  const none = inspectorModel(base, project, select('sp'));
  assert.deepEqual([none.sheet.problem, none.sections.map(({ id }) => id)], ['page-required', ['document', 'document-editor:markedDays']]);
  // A page that is blank, and a page of a sheet that is not split.
  const blank = { ...split, pages: { right: split.pages.right } };
  assert.equal(inspectorModel(base, book([blank]), select('sp', { page: 'left' })).sheet.problem, 'no-layout');
  assert.equal(inspectorModel(base, book([story()]), select('s1', { page: 'left' as PageSide })).sheet.problem, 'no-such-page');
});

test('a sheet that is missing, or whose layout the template no longer has, is described, not an error', () => {
  const gone = inspectorModel(base, book([story({ definition: 'retired', params: { a: 1 } })]), select('s1', { owner: { type: 'box', id: 'hero' }, edits: ['heading'] }));
  assert.deepEqual([gone.sheet.problem, gone.sheet.layout, gone.family, gone.sections.map(({ id }) => id)], ['unknown-layout', 'retired', undefined, ['document', 'document-editor:markedDays']]);
  assert.equal(inspectorModel(base, book([story()]), select('nowhere')).sheet.problem, 'missing-sheet');
  assert.equal(inspectorModel(base, book([story({ definition: 'story' })]), select('s1')).sheet.problem, undefined);
  // A read-only book has the same sections; the host disables them.
  const writable = inspectorModel(base, book([story()]), select('s1'));
  const readOnly = inspectorModel(base, book([story()]), select('s1'), { readOnly: true });
  assert.deepEqual([writable.readOnly, readOnly.readOnly], [false, true]);
  assert.deepEqual({ ...readOnly, readOnly: false }, writable);
});

// Families: one control per axis (`choice` or `choices`), and the component flag.
const variantLayout = (variant: Record<string, string>) => ({ label: 'V ' + Object.values(variant).join('/'), span: 'spread' as const, parameters: {}, boxes: {}, elements: {}, family: 'fam', variant });
const familyInfo = (picker: NonNullable<TemplateInfo['layoutFamilies']>[string]['picker']): TemplateInfo => ({
  ...base, editors: undefined, controls: undefined, parameters: {},
  layoutFamilies: { fam: { label: 'Family', ...(picker ? { picker } : {}) } },
  spreads: { 'w-l': variantLayout({ width: 'wide', tone: 'light' }), 'w-d': variantLayout({ width: 'wide', tone: 'dark' }),
    'n-l': variantLayout({ width: 'narrow', tone: 'light' }), 'n-d': variantLayout({ width: 'narrow', tone: 'dark' }), other: { label: 'Other', span: 'spread', parameters: {}, boxes: {}, elements: {} } },
});
const widthChoice = { tag: 'width', options: { wide: 'Wide', narrow: 'Narrow' } };
const toneAxis = { tag: 'tone', label: 'Tone', options: { light: 'Light', dark: 'Dark' } };
const onFamily = (info: TemplateInfo, definition = 'w-d') => inspectorModel(info, book([story({ definition })], null), select('s1')).family;

test('a family\'s axes come from its picker: choice, choices, a component beside them, or a component alone', () => {
  const choice = familyInfo({ label: 'Width', choice: widthChoice });
  assert.deepEqual(onFamily(choice), { id: 'fam', label: 'Family', component: false, axes: [{ family: 'fam', label: 'Width', tag: 'width', current: 'wide',
    // One axis: the other tag (tone) decides nothing, so the first declared variant of each width is the target.
    options: [{ value: 'wide', label: 'Wide', definition: 'w-l' }, { value: 'narrow', label: 'Narrow', definition: 'n-l' }] }] });
  const choices = familyInfo({ choices: [{ tag: 'width', label: 'Width', options: widthChoice.options }, toneAxis] });
  const found = onFamily(choices, 'n-l')!;
  assert.deepEqual(found.axes.map(({ label, tag, current }) => [label, tag, current]), [['Width', 'width', 'narrow'], ['Tone', 'tone', 'light']]);
  // Each option leads to the variant that has it and the other axis's current value.
  assert.deepEqual(found.axes[0].options, [{ value: 'wide', label: 'Wide', definition: 'w-l' }, { value: 'narrow', label: 'Narrow', definition: 'n-l' }]);
  assert.deepEqual(found.axes[1].options, [{ value: 'light', label: 'Light', definition: 'n-l' }, { value: 'dark', label: 'Dark', definition: 'n-d' }]);
  assert.equal(found.component, false);
  const both = onFamily(familyInfo({ choices: [toneAxis], component: true }))!;
  assert.deepEqual([both.component, both.axes.length, both.axes[0].current], [true, 1, 'dark']);
  const component = onFamily(familyInfo({ component: true }))!;
  assert.deepEqual([component.component, component.axes], [true, []]);
  // A layout in no family, or in a family without a picker, has none.
  assert.equal(onFamily(choice, 'other'), undefined);
  assert.equal(onFamily(familyInfo(undefined)), undefined);
  // The same options as the editor's own control computes.
  const axes = pickerAxes(choices.layoutFamilies!.fam);
  const { options, shown } = axisOptions(choices.spreads, 'fam', 'n-l', axes[1], axes);
  assert.deepEqual(options.map(({ value }) => value), found.axes[1].options.map(({ definition }) => definition));
  assert.equal(shown, 'n-l');
});

// Every field's address is that of a command: change the value through it, rebuild, and the field shows it.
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

test('every field target is a set_parameter address, and leads to the value the field shows', () => {
  const split = { id: 'sp', definition: 'story', params: {}, boxes: {}, elements: {}, split: true,
    pages: { left: { definition: 'plain', params: {}, boxes: {}, elements: {} }, right: { definition: 'story', params: {}, boxes: { hero: { params: {} } }, elements: {} } } };
  const info: TemplateInfo = { ...base, parameters: { ...document, ...everything }, controls: undefined };
  const project = book([story({ boxes: { hero: { params: {} }, 'phones-a1b2': { photo: 'one', params: {} } }, sets: { phones: ['phones-a1b2'] } }), split]);
  const selections: InspectorSelection[] = [
    select('s1', { owner: { type: 'box', id: 'hero' } }), select('s1', { owner: { type: 'box', id: 'phones-a1b2' } }), select('s1', { owner: { type: 'element', id: 'map' } }),
    select('s1', { owner: { type: 'element', id: 'badge' }, edits: ['elements.badge.text', 'heading'] }), select('sp', { page: 'left' }), select('sp', { page: 'right', owner: { type: 'box', id: 'hero' } }),
    select(coverInstance, { owner: { type: 'box', id: 'front' } }), select(coverInstance, { owner: { type: 'element', id: 'seal' } }),
  ];
  let checked = 0;
  const scopes = new Set<string>();
  for (const selection of selections) {
    const model = inspectorModel(info, project, selection);
    for (const { id, nodes } of model.sections) {
      for (const field of fieldsOf(nodes)) {
        const value = alternative(field);
        const operation = { op: 'set_parameter', ...field.target, value };
        assert.equal(projectOperationSchema.safeParse(operation).error?.issues[0].message, undefined, JSON.stringify(operation));
        const written = structuredClone(project);
        writeField(written, field.target, value);
        const rebuilt = inspectorModel(info, written, selection);
        const again = fieldsOf(section(rebuilt, id).nodes).find(({ target }) => JSON.stringify(target) === JSON.stringify(field.target));
        assert.ok(again, id + ' ' + JSON.stringify(field.target));
        assert.deepEqual(again.value, value, JSON.stringify(operation));
        scopes.add(field.target.scope);
        checked++;
      }
    }
  }
  assert.ok(checked > 40, 'checked ' + checked);
  assert.deepEqual([...scopes].sort(), ['box', 'cover', 'document', 'element', 'spread']);
});

test('the whole model survives JSON unchanged, with nothing but plain data in it', () => {
  const project = book([story({ boxes: { hero: { params: {} } }, elements: { map: { params: {} } } })]);
  for (const selection of [select('s1'), select('s1', { owner: { type: 'box', id: 'hero' }, edits: ['boxes.hero.fit', 'heading'] }), select('s1', { owner: { type: 'element', id: 'map' } }), select(coverInstance), select('none')]) {
    const model = inspectorModel({ ...base, parameters: { ...document, ...everything }, controls: undefined }, project, selection, { onPage: ['heading'], readOnly: true });
    assert.deepEqual(JSON.parse(JSON.stringify(model)), model);
  }
  const family = inspectorModel(familyInfo({ choices: [toneAxis], component: true }), book([story({ definition: 'w-d' })]), select('s1'));
  assert.deepEqual(JSON.parse(JSON.stringify(family)), family);
});

test('the model reads the project and template without changing them', () => {
  const project = book([story({ boxes: { hero: { params: { fit: 'fit' } } } })]);
  const before = structuredClone({ project, base });
  inspectorModel(base, project, select('s1', { owner: { type: 'box', id: 'hero' } }));
  assert.deepEqual({ project, base }, before);
});

// `controlLayout` as it was before it was defined through `controlTree` and `visibleControls`, word for word: the
// panel's controls must come out the same from both for every declaration and every value of the conditions.
function controlLayoutBefore(parameters: Parameters, controls: ControlItem[] | undefined, values: Values, exclude: readonly string[] = []): ControlNode[] {
  const field = (key: string, label?: string, description?: string): ControlNode[] => {
    const param = Object.hasOwn(parameters, key) && !exclude.includes(key) ? parameters[key] : undefined;
    return param ? [{ kind: 'field', key, param, label: label ?? param.label, ...(description ? { description } : {}) }] : [];
  };
  const walk = (items: ControlItem[]): ControlNode[] => items.flatMap((item): ControlNode[] => {
    if (typeof item === 'string') return field(item);
    if (!matches(item.when, values)) return [];
    if ('group' in item) {
      const children = walk(item.controls);
      return children.length ? [{ kind: 'group', label: item.group, ...(item.description ? { description: item.description } : {}), children }] : [];
    }
    return field(item.parameter, item.label, item.description);
  });
  return controls ? walk(controls) : Object.keys(parameters).flatMap((key) => field(key));
}

test('controlLayout gives what it gave before the tree and its conditions were separated', () => {
  const parameters: Parameters = {
    mode: p.enum({ label: 'Mode', options: ['a', 'b', 'c'], default: 'a' }), on: p.boolean({ label: 'On', default: false }),
    size: p.number({ label: 'Size', default: 1 }), note: p.string({ label: 'Note', default: '' }), owned: p.string({ label: 'Owned', default: '' }),
    constructor: p.string({ label: 'Constructor', default: '' }),
  };
  const declarations: (ControlItem[] | undefined)[] = [
    undefined,
    [],
    ['mode', 'missing', 'owned', 'constructor'],
    [{ parameter: 'mode', label: 'Kind', description: 'Which one' }, { parameter: 'size', when: { mode: ['b', 'c'] } }, { parameter: 'missing', when: { on: true } }],
    // A group whose condition hides it, one whose children are all hidden or owned, and groups in groups.
    [{ group: 'Outer', description: 'All of it', when: { on: true }, controls: ['mode', { group: 'Inner', when: { mode: 'b' }, controls: ['size', { parameter: 'note', when: { size: 2 } }] }] },
      { group: 'Owned only', controls: ['owned'] }, { group: 'Hidden children', controls: [{ parameter: 'note', when: { mode: 'c' } }] },
      { group: 'Empty', controls: [] }, 'on'],
    // A condition on a parameter that does not exist, and one on a value no option has.
    [{ parameter: 'note', when: { nowhere: 1 } }, { group: 'Never', when: { mode: 'z' }, controls: ['size'] }, { parameter: 'on', when: {} }],
  ];
  const values: Values[] = (['a', 'b', 'c'] as const).flatMap((mode) => [false, true].flatMap((on) => [1, 2].map((size) => ({ mode, on, size, note: '', owned: '', constructor: '' }))));
  let compared = 0;
  for (const controls of declarations) for (const exclude of [[], ['owned'], ['owned', 'mode']]) for (const value of values) {
    assert.deepEqual(controlLayout(parameters, controls, value, exclude), controlLayoutBefore(parameters, controls, value, exclude),
      JSON.stringify({ controls, exclude, value }));
    compared += 1;
  }
  assert.equal(compared, declarations.length * 3 * values.length);
});

test('a family variant without an axis\'s tag shows nothing as chosen on that axis', () => {
  const axis = { tag: 'size', options: { s: 'Small', l: 'Large' } };
  const layout = (variant: Record<string, string>) => ({ ...base.spreads.story, family: 'sizes', variant });
  const info: TemplateInfo = { ...base, layoutFamilies: { sizes: { label: 'Sizes', picker: { choice: axis } } },
    spreads: { ...base.spreads, small: layout({ size: 's' }), large: layout({ size: 'l' }), odd: layout({}) } };
  const chosen = inspectorModel(info, book([story({ definition: 'large' })]), select('s1')).family;
  assert.deepEqual(chosen?.axes.map(({ current }) => current), ['l']);
  const odd = inspectorModel(info, book([story({ definition: 'odd' })]), select('s1')).family;
  assert.equal(odd === undefined || odd.axes.every((item) => !Object.hasOwn(item, 'current')), true);
});
