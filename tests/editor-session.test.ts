import assert from 'node:assert/strict';
import { test } from 'node:test';
import { mm } from '../src/format';
import { editorChanges } from '../src/editor-changes';
import { changedValues, documentEditorFor, editingContext, editorOperations, editorOwnedDocument, editorState, editorTargetGone, queuedEditorSave } from '../src/editor-session';
import type { EditorTarget } from '../src/editor-session';
import { p } from '../src/parameters';
import { projectSchema } from '../src/project';
import type { Project, RenderProject } from '../src/project';
import { chooseFormat, editorContext, refreshedEditorContext, templateInfo, templateSchema, withEditorDraft, withEditorGeometry } from '../src/template';

// A calendar-like template: month pages declare an anchor, and a document editor owns the marked dates.
const format = {
  label: 'Editor test', trim: { width: mm(100), height: mm(100) },
  bleed: { top: mm(3), bottom: mm(3), outside: mm(3), binding: mm(0) },
  safe: { top: mm(5), bottom: mm(5), outside: mm(5), binding: mm(5) },
  structure: { delivery: 'pages', ends: 'single-pages', pageCount: { min: 2, max: 40, step: 2 } },
  output: { container: 'pdf', colorSpace: 'sRGB', transparency: 'allow' },
};
const render = () => null;
const component = () => null;
const declaration = (editors: object = { markedDays: { label: 'Marked days', parameters: ['markedDates'], component } }) => ({
  id: 'editors', version: '1', contract: 1, format,
  parameters: {
    firstMonth: p.date({ label: 'First month', default: '2027-01-01', precision: 'month' }),
    markedDates: p.string({ label: 'Marked days', default: '', maxLength: 600 }),
    accent: p.color({ label: 'Accent', default: '#243b30' }),
  },
  editors,
  spreads: {
    month: { label: 'Month', boxes: { hero: { type: 'photo', label: 'Photo' } }, render, anchors: () => [{ id: 'month', side: 'right' }],
      elements: { grid: { label: 'Grid', parameters: { size: p.integer({ label: 'Size', default: 3, min: 1, max: 9 }) },
        editor: { parameters: ['size'], component } } } },
    plain: { label: 'Plain', render },
  },
});
const template = chooseFormat(templateSchema.parse(declaration()));
const info = templateInfo(template);

function project(spreads: object[], params: Record<string, string> = {}): Project {
  return projectSchema.parse({ schemaVersion: 1, title: 'Editors', template: { id: 'editors', version: '1' }, params, spreads });
}
const months = () => [
  { id: 'jan', definition: 'month', boxes: { hero: { photo: 'shore' } } },
  { id: 'feb', definition: 'month' },
  { id: 'mar', definition: 'month' },
];
const photo = (caption: string) => ({ width: 1200, height: 800, caption, src: '/photo' });
const rendered = (state: Project, photos: RenderProject['photos'] = { shore: photo('Shore'), cliffs: photo('Cliffs') }) =>
  ({ project: state, photos, texts: {}, files: {}, mode: 'edit', template: { script: '', assets: {} } }) as RenderProject;
const markedDays: EditorTarget = { kind: 'document', spread: 'feb', layout: 'month', editor: 'markedDays' };
const key = (state: Project, target: EditorTarget) => editingContext(info, editorState(state, target.spread)!, target);

test('a node marked only with parameters a document editor owns opens that editor', () => {
  assert.equal(documentEditorFor(info, ['document.markedDates']), 'markedDays');
  // A node that also shows another parameter, or a document parameter no editor owns, keeps its popover.
  assert.equal(documentEditorFor(info, ['document.markedDates', 'document.accent']), undefined);
  assert.equal(documentEditorFor(info, ['document.accent']), undefined);
  assert.equal(documentEditorFor(info, ['markedDates']), undefined);
  assert.equal(documentEditorFor(info, []), undefined);
  // Owned document parameters get no control in template controls.
  assert.deepEqual(editorOwnedDocument(info), ['markedDates']);
});

test('document editors must edit declared document parameters, each owned by one editor', () => {
  const problems = (editors: object) => {
    const result = templateSchema.safeParse(declaration(editors));
    return result.success ? [] : result.error.issues.map(({ message }) => message);
  };
  assert.deepEqual(problems({ dates: { parameters: ['holidays'], component } }),
    ["Document editor dates edits holidays, which the template's parameters do not declare."]);
  assert.deepEqual(problems({ a: { parameters: ['markedDates'], component }, b: { parameters: ['markedDates'], component } }),
    ['Document parameter markedDates is edited by both a and b. Give it to one editor.']);
  assert.match(problems({ empty: { parameters: [], component } }).join(), /at least one document parameter/);
  // Only labels and parameters reach the app; components stay in the render frame.
  assert.deepEqual(info.editors, { markedDays: { label: 'Marked days', parameters: ['markedDates'], presentation: 'dialog' } });
});

test('the editor context is what render reads, and follows reordering and photo changes', () => {
  const state = project(months());
  const opened = editorContext(rendered(state), template, 'feb')!;
  assert.equal(opened.context.spread, 'feb');
  assert.equal(opened.context.layout, 'month');
  assert.deepEqual(opened.context.pageNumbers, { left: 3, right: 4 });
  // The book's anchors tell the page which month it is: February is the second month page.
  assert.equal(opened.context.book.anchors('month').findIndex((anchor) => anchor.page === opened.context.pageNumbers.right), 1);
  assert.equal(opened.context.document.firstMonth, '2027-01-01');
  assert.equal(opened.context.boxes.hero.photo, null);

  // Moving February to the front makes it the first month page.
  const reordered = project([months()[1], months()[0], months()[2]]);
  const moved = editorContext(rendered(reordered), template, 'feb')!;
  assert.notEqual(moved.key, opened.key);
  assert.equal(moved.context.book.anchors('month').findIndex((anchor) => anchor.page === moved.context.pageNumbers.right), 0);

  // A photo assigned to the page shows in the context, with its metadata and without its file location.
  const withPhoto = project(months().map((spread) => spread.id === 'feb' ? { ...spread, boxes: { hero: { photo: 'cliffs' } } } : spread));
  const photographed = editorContext(rendered(withPhoto), template, 'feb')!;
  assert.notEqual(photographed.key, opened.key);
  assert.deepEqual(photographed.context.boxes.hero.photo, { width: 1200, height: 800, caption: 'Cliffs' });

  // A photo assigned elsewhere is visible through the book index (ctx.book.spreads), so it refreshes the context.
  const elsewhere = project(months().map((spread) => spread.id === 'jan' ? { ...spread, boxes: { hero: { photo: 'cliffs' } } } : spread));
  const indexed = editorContext(rendered(elsewhere), template, 'feb')!;
  assert.notEqual(indexed.key, opened.key);
  assert.equal(indexed.context.book.spreads[0].photos[0].photoId, 'cliffs');
  // A change elsewhere in the book that this page cannot see leaves the context as it was.
  const unseen = project(months().map((spread) => spread.id === 'jan' ? { ...spread, elements: { grid: { params: { size: 5 } } } } : spread));
  assert.equal(editorContext(rendered(unseen), template, 'feb')!.key, opened.key);
  // A deleted spread has no context; the app closes its editor.
  assert.equal(editorContext(rendered(project([months()[0]])), template, 'feb'), undefined);
});

test('context changes do not make a document editor stale, outside edits to its own values do', () => {
  const state = project(months(), { markedDates: '25.12' });
  const opened = key(state, markedDays);
  // Reordering, another photo or another document parameter (even the first month) refresh the context instead.
  assert.equal(key(project([months()[1], months()[0], months()[2]], { markedDates: '25.12' }), markedDays), opened);
  assert.equal(key(project(months().map((spread) => ({ ...spread, boxes: { hero: { photo: 'cliffs' } } })), { markedDates: '25.12' }), markedDays), opened);
  assert.equal(key(project(months(), { markedDates: '25.12', firstMonth: '2027-06-01', accent: '#ff0000' }), markedDays), opened);
  // A change to the marked dates themselves (Undo, an agent, a reload) is a conflict: stop and reopen.
  assert.notEqual(key(project(months(), { markedDates: '25.12, 2027-02-14' }), markedDays), opened);
  // So is a changed declaration of an owned parameter, such as a new default.
  const changed = chooseFormat(templateSchema.parse({ ...declaration(), parameters: { ...declaration().parameters,
    markedDates: p.string({ label: 'Marked days', default: '01.01', maxLength: 600 }) } }));
  assert.notEqual(editingContext(templateInfo(changed), editorState(state, 'feb')!, markedDays), opened);
});

test('element editors keep their stale rule and ignore context changes', () => {
  const grid: EditorTarget = { kind: 'element', spread: 'feb', element: 'grid' };
  const opened = key(project(months()), grid);
  assert.equal(key(project([months()[2], months()[1], months()[0]], { markedDates: '25.12' }), grid), opened);
  assert.notEqual(key(project(months().map((spread) => spread.id === 'feb' ? { ...spread, elements: { grid: { params: { size: 5 } } } } : spread)), grid), opened);
});

test('an editor closes when what it was opened from is deleted, not when it moves', () => {
  const grid: EditorTarget = { kind: 'element', spread: 'feb', element: 'grid' };
  const spreads = project(months()).spreads;
  assert.equal(editorTargetGone({ spreads: spreads }, markedDays), false);
  assert.equal(editorTargetGone({ spreads: [spreads[1], spreads[0], spreads[2]] }, markedDays), false);
  assert.equal(editorTargetGone({ spreads: [spreads[0], spreads[2]] }, markedDays), true);
  assert.equal(editorTargetGone({ spreads: [spreads[0], spreads[2]] }, grid), true);
  // Switching the page's layout removes the node a document editor was opened from. An element editor reports
  // that its values changed instead, as before.
  const switched = [spreads[0], { ...spreads[1], definition: 'plain' }, spreads[2]];
  assert.equal(editorTargetGone({ spreads: switched }, markedDays), true);
  assert.equal(editorTargetGone({ spreads: switched }, grid), false);
});

test('a queued save applies only to the values it was based on', () => {
  const state = project(months(), { markedDates: '25.12' });
  const before = key(state, markedDays);
  const changes = changedValues(info, editorState(state, 'feb')!, markedDays, { values: { markedDates: '25.12, 2027-02-14' }, spread: {} })!;
  assert.deepEqual(changes, { values: { markedDates: '25.12, 2027-02-14' }, spread: {} });
  // An unchanged draft saves nothing.
  assert.equal(changedValues(info, editorState(state, 'feb')!, markedDays, { values: { markedDates: '25.12' }, spread: {} }), undefined);

  // Applied to the project it was based on, even after the page moved.
  const moved = project([months()[1], months()[0], months()[2]], { markedDates: '25.12' });
  assert.equal(queuedEditorSave(info, moved, markedDays, before, changes), true);
  assert.equal(moved.params.markedDates, '25.12, 2027-02-14');

  // Not applied when the marked dates changed while the save waited (Undo, an agent), so it cannot overwrite them.
  const newer = project(months(), { markedDates: '01.01' });
  assert.equal(queuedEditorSave(info, newer, markedDays, before, changes), false);
  assert.equal(newer.params.markedDates, '01.01');
  // Nor when the page it was opened from was deleted or switched layout.
  const deleted = project([months()[0]], { markedDates: '25.12' });
  assert.equal(queuedEditorSave(info, deleted, markedDays, before, changes), false);
  assert.equal(deleted.params.markedDates, '25.12');
  const switched = project(months().map((spread) => spread.id === 'feb' ? { ...spread, definition: 'plain' } : spread), { markedDates: '25.12' });
  assert.equal(queuedEditorSave(info, switched, markedDays, before, changes), false);
});

test('a document editor sets only its own document parameters', () => {
  const { allowed, rejected } = editorChanges(template.parameters, ['markedDates'], { markedDates: '25.12', accent: '#000000', holidays: 'x' }, 'element', 'document');
  assert.deepEqual(allowed, { markedDates: '25.12' });
  assert.deepEqual(rejected.map(({ message }) => message), [
    "set() ignored accent: it is not one of this editor's parameters, so it is edited in template controls. This editor edits markedDates.",
    'set() ignored holidays: the document has no such parameter. This editor edits markedDates.',
  ]);
});

test('an editor tells its changes as commands: the document’s, or the element’s and those of its layout', () => {
  assert.deepEqual(editorOperations({ kind: 'document', spread: 'feb', layout: 'month', editor: 'markedDays' }, { values: { markedDates: '1.1' }, spread: {} }),
    [{ op: 'set_parameter', scope: 'document', key: 'markedDates', value: '1.1' }]);
  assert.deepEqual(editorOperations({ kind: 'element', spread: 'feb', page: 'left', element: 'grid' }, { values: { size: 2 }, spread: { wide: true } }), [
    { op: 'set_parameter', scope: 'element', spread: 'feb', page: 'left', owner: 'grid', key: 'size', value: 2 },
    { op: 'set_parameter', scope: 'spread', spread: 'feb', page: 'left', key: 'wide', value: true }]);
  assert.deepEqual(editorOperations({ kind: 'element', spread: '.cover', element: 'grid' }, { values: { size: 2 }, spread: { wide: true } }),
    [{ op: 'set_parameter', scope: 'element', cover: true, owner: 'grid', key: 'size', value: 2 }, { op: 'set_parameter', scope: 'cover', key: 'wide', value: true }]);
});

test('a refreshed context follows the format the newer book chose', () => {
  const large = { ...format, label: 'Large', trim: { width: mm(200), height: mm(200) } };
  const both = chooseFormat(templateSchema.parse({ ...declaration(), format: undefined, formats: { small: format, large }, defaultFormat: 'small' }));
  const state = project(months());
  const opened = refreshedEditorContext(rendered(state), both, 'feb')!;
  assert.equal(opened.context.formatId, 'small');
  const switched = refreshedEditorContext(rendered({ ...state, format: 'large' }), both, 'feb')!;
  assert.notEqual(switched.key, opened.key);
  assert.equal(switched.context.formatId, 'large');
  assert.equal(switched.context.format.trim.width, opened.context.format.trim.width * 2);
});

test('the context shows the editor draft: document values, or element values and owned layout values', () => {
  const { context } = editorContext(rendered(project(months(), { markedDates: '25.12' })), template, 'feb')!;
  const documentDraft = withEditorDraft(context, { document: { markedDates: '25.12, 2027-02-14' } });
  assert.equal(documentDraft.document.markedDates, '25.12, 2027-02-14');
  assert.equal(documentDraft.document.firstMonth, '2027-01-01');
  const elementDraft = withEditorDraft(context, { element: 'grid', values: { size: 2 }, spread: {} });
  assert.equal(context.elements.grid.params.size, 3);
  assert.equal(elementDraft.elements.grid.params.size, 2);
  assert.equal(elementDraft.document.markedDates, '25.12');
});

test('editor geometry uses measured rectangles, survives draft overlays and clears missing or invalid measurements', () => {
  const { context } = editorContext(rendered(project(months())), template, 'feb')!;
  assert.equal(context.elements.grid.rect, null);
  const rect = { x: 12, y: 30, width: 80, height: 50 };
  const measured = withEditorGeometry(context, { grid: rect, undeclared: rect });
  assert.deepEqual(measured.elements.grid.rect, rect);
  assert.equal(measured.elements.undeclared, undefined);
  assert.deepEqual(withEditorDraft(measured, { element: 'grid', values: { size: 2 }, spread: {} }).elements.grid.rect, rect);
  assert.equal(withEditorGeometry(measured, {}).elements.grid.rect, null);
  assert.equal(withEditorGeometry(measured, { grid: { ...rect, width: NaN } }).elements.grid.rect, null);
});
