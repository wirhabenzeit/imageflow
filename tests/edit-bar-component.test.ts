import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createElement, isValidElement } from 'react';
import type { ReactNode } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { compactParameter } from '../src/compact-controls';
import { cropBar, elementBar, popoverBar, resolveEditBarAction, textBar, textSourceMenu } from '../src/edit-bar';
import type { EditBar as Bar, EditBarAction } from '../src/edit-bar';
import { EditBar } from '../src/EditBar';
import type { FieldNode, InspectorNode } from '../src/inspector-model';
import { p } from '../src/parameters';
import type { Parameter } from '../src/parameters';

// The component draws every kind of item a bar description holds with the controls and class names the bars have always
// had, and reports what is used as an `EditBarAction` the description accepts.

const field = (key: string, param: Parameter, owner = 'hero'): FieldNode => ({
  kind: 'field', target: { scope: 'box', spread: 's1', owner, key }, param, label: param.label, value: param.default as never, compact: compactParameter(param),
});
const flag = (key: string) => field(key, p.boolean({ label: key, default: false }));
const html = (bar: Bar, props: Partial<Parameters<typeof EditBar>[0]> = {}) =>
  renderToStaticMarkup(createElement(EditBar, { ...props, bar, onAction: () => {} }));

const crop = () => cropBar({
  box: 'hero', label: 'Main photo', revision: 2, zoom: 2, maxZoom: 20, photoActions: true, assigned: true, cropValues: true, canTurn: true, caption: { open: false },
  ppi: { value: 250, quality: 'fair', resolution: { min: 150, target: 300 } },
  settings: [{ id: 'box', nodes: [flag('a'), flag('b'), flag('c'), flag('d'), flag('e')] }],
});

test('the toolbar is named and hinted by the bar, and keeps the host\'s own attributes', () => {
  const markup = html({ ...crop(), hint: 'Busy' }, { className: 'item-controls editing-bar crop-toolbar' });
  assert.match(markup, /^<div class="item-controls editing-bar crop-toolbar" role="toolbar" aria-label="Edit Main photo" title="Busy">/);
});

test('buttons, the slider, labels and Done', () => {
  const markup = html(crop());
  assert.match(markup, /<button type="button" aria-label="Zoom out" title="Zoom Out \(−\)"><svg/);
  assert.match(markup, /<input type="range" class="pc-slider" min="0" max="2\.99\d*" style="--position:0\.23\d*" aria-label="Zoom" step="0\.01" value="0\.69\d*"\/>/);
  assert.match(markup, /<span class="crop-zoom">2\.0×<\/span>/);
  assert.match(markup, /<span class="crop-ppi fair" title="Print resolution · minimum 150 ppi, target 300 ppi">250 ppi<\/span>/);
  assert.match(markup, /<button type="button" title="Fit the photo[^"]*">Reset Crop<\/button>/);
  assert.match(markup, /<button type="button" class="primary" aria-label="Done" title="Done \(↩\)">Done <kbd class="bar-shortcut">↩<\/kbd><\/button><\/div>$/);
});

test('a menu is the three dots, a toggle that opens a panel holds it, and a settings row ends in More settings', () => {
  const markup = html(crop(), { panels: { caption: createElement('i', null, 'caption panel'), 'crop-values': createElement('b', null, 'values panel') } });
  assert.match(markup, /<div class="crop-actions"><div class="crop-more"><button type="button" class="action-menu-trigger" aria-haspopup="menu"><svg[^>]*>.*?<span class="visually-hidden">More photo actions<\/span><\/button><\/div><b>values panel<\/b><\/div>/);
  assert.match(markup, /<div class="crop-actions"><button type="button" aria-expanded="false">Caption…<\/button><i>caption panel<\/i><\/div>/);
  assert.match(markup, /<div class="crop-params"><div class="compact-fields"><div class="field compact-field" title="a">/);
  assert.match(markup, /<div class="bar-overflow"><button type="button" class="bar-overflow-trigger" aria-haspopup="dialog" aria-expanded="false" aria-label="More settings"/);
  // A panel of the host's own goes before the group it names.
  assert.match(html(crop(), { surfaces: { done: createElement('em', null, 'before Done') } }), /<em>before Done<\/em><button type="button" class="primary"/);
});

test('the text bar: its title, the marks, what the host shows before the actions, and the key that saves', () => {
  const bar = textBar({ field: 'caption', label: 'Caption', revision: 0, formatting: true, ready: false, blocked: false, stale: false, finishing: false, flushing: false,
    saveKey: '⌘↩', elsewhere: 'Also on page 3' });
  const markup = html(bar, { surfaces: { actions: createElement('em', null, 'question') } });
  assert.match(markup, /<strong>Caption<\/strong><span class="inline-caption-elsewhere" title="The caption belongs to the photo, wherever it is placed.">Also on page 3<\/span>/);
  assert.match(markup, /<span class="inline-text-format" role="group" aria-label="Formatting"><button type="button" class="format-bold" title="Bold \(⌘B\)" aria-label="Bold \(⌘B\)" disabled="">B<\/button>/);
  assert.match(markup, /class="format-italic"[^>]*>I<\/button><button type="button" class="format-strike"[^>]*>S<\/button><\/span><em>question<\/em><button type="button">Discard<\/button>/);
  assert.match(markup, /title="Done \(⌘↩\)">Done <kbd class="bar-shortcut">⌘↩<\/kbd>/);
});

const nodes: InspectorNode[] = [
  field('tracks', p.list({ label: 'Tracks', item: { name: p.string({ label: 'Name', default: '' }) } })),
  { kind: 'group', label: 'Stroke', description: 'Of the line.', children: [field('width', p.number({ label: 'Width', default: 2, min: 0, max: 5 }))] },
];

test('the element bar: its status line, its title, and controls in one line that is off as a whole', () => {
  const element = (more: Partial<Parameters<typeof elementBar>[0]> = {}) => elementBar({ element: 'map', subject: 'Route', revision: 0, nodes, inspectorHosted: false,
    disabled: false, flushing: false, ...more });
  const markup = html(element({ status: { message: 'No track file.', error: false } }));
  assert.match(markup, /<p class="inline-editor-status" role="status" title="No track file.">No track file.<\/p><strong class="inline-editor-title">Route<\/strong>/);
  assert.match(markup, /<fieldset class="crop-params inline-editor-fields"><div class="field field-list">/);
  // A list is a button that opens it, and a template group stays a group.
  assert.match(markup, /<button type="button" class="pc-list-toggle" aria-haspopup="dialog" aria-expanded="false">Tracks \(0\)/);
  assert.match(markup, /<fieldset class="control-group"><legend>Stroke<\/legend><p class="control-description">Of the line.<\/p>/);
  assert.match(markup, /title="Done \(⌘↩\)"/);
  const off = html(element({ disabled: true, flushing: true, status: { message: 'Failed.', error: true } }));
  assert.match(off, /<p class="inline-editor-status error-text" role="alert" title="Failed.">/);
  assert.match(off, /<fieldset class="crop-params inline-editor-fields" disabled="">/);
  assert.match(off, /title="Done \(⌘↩\)" disabled="">/);
});

test('the element bar\'s More settings stands outside its one-line fields, and goes off with them', () => {
  const chosen = nodes.map((node, index): InspectorNode => node.kind === 'field' ? { ...node, bar: index ? false : 0 } : { ...node, children: node.children.map((child) => ({ ...child, bar: false as const })) });
  const element = (disabled = false) => elementBar({ element: 'map', subject: 'Route', revision: 0, nodes: chosen, inspectorHosted: false, disabled, flushing: false });
  assert.match(html(element()), /<\/fieldset><fieldset class="inline-editor-more"><div class="bar-overflow"><button type="button" class="bar-overflow-trigger"[^>]*aria-label="More settings"/);
  assert.match(html(element(true)), /<fieldset class="inline-editor-more" disabled="">/);
});

const source = textSourceMenu({ name: 'Arrival', assigned: true, readable: true, present: true, linked: false, quickLook: true, others: [], flow: { part: 1, parts: 2 } });
const popover = (blocked?: string) => popoverBar({ id: 'body', revision: 0, title: 'Story', nodes: [flag('a'), field('size', p.number({ label: 'Size', default: 1, min: 0, max: 5 }))],
  content: [source], actions: [{ kind: 'button', id: 'adjust-crop', label: 'Adjust Crop', enabled: true }],
  textFallback: { parameter: 'boxes.hero.size', text: 'Arrival', label: 'Title' }, ...(blocked ? { blocked } : {}) });

test('the popover bar: the box\'s own part and settings in one row, Done, then the actions', () => {
  const markup = html(popover(), { surfaces: { done: createElement('em', null, 'question') } });
  assert.match(markup, /^<div role="toolbar" aria-label="Edit Story"><fieldset class="ep-compact-row"><div class="text-source-menu"><button type="button" class="action-menu-trigger" aria-haspopup="menu">/);
  assert.match(markup, /<span title="Arrival">Arrival<\/span><small>1\/2<\/small><svg/);
  assert.match(markup, /<\/fieldset><em>question<\/em><button type="button" class="primary"[^>]*>Done <kbd class="bar-shortcut">↩<\/kbd><\/button><div class="ep-actions"><button type="button">Adjust Crop<\/button><\/div><\/div>$/);
  // Without a renderer of its own, the line after a parameter is drawn as a description.
  assert.match(markup, /<small class="field-description">Leave empty to use Title: Arrival<\/small>/);
  const blocked = html(popover('Paused.'));
  assert.match(blocked, /title="Paused."><fieldset class="ep-compact-row" disabled="">/);
  assert.doesNotMatch(blocked, /ep-actions/);
});

test('a host draws its parameters with the line that follows each', () => {
  const drawn: [string, string | undefined][] = [];
  const markup = html(popover(), { parameter: (item, _change, note) => { drawn.push([item.field.target.key, note?.label]); return createElement('u', null, item.field.target.key); } });
  assert.deepEqual(drawn, [['a', undefined], ['size', 'Leave empty to use Title: Arrival']]);
  assert.match(markup, /<u>a<\/u><u>size<\/u>/);
  assert.doesNotMatch(markup, /field-description/);
});

test('a toggle without a panel says whether it is on, and a flyout with a group keeps it', () => {
  const bar: Bar = { schema: 1, owner: { kind: 'crop', id: 'hero' }, revision: 0, label: 'Edit', groups: [{ id: 'x', items: [
    { kind: 'toggle', id: 'grid', label: 'Grid', enabled: true, active: true },
  ] }] };
  assert.match(html(bar), /<button type="button" aria-pressed="true">Grid<\/button>/);
});

/** Every handler and component prop of the drawn tree, by walking the elements the component returns (it holds no state). */
type Drawn = { type: unknown; props: Record<string, unknown> & { children?: ReactNode; label?: ReactNode } };
function elements(node: ReactNode, found: Drawn[] = []): Drawn[] {
  if (Array.isArray(node)) node.forEach((child) => elements(child, found));
  else if (isValidElement(node)) {
    const element = node as unknown as Drawn;
    found.push(element);
    elements(element.props.children, found);
  }
  return found;
}

test('what is used is sent as an action for this owner and revision, which the bar accepts', () => {
  const bar = crop();
  const sent: EditBarAction[] = [];
  const tree = elements(EditBar({ bar, onAction: (action) => sent.push(action) }) as ReactNode);
  const by = (test: (element: Drawn) => boolean) => { const found = tree.find(test); assert.ok(found); return found.props as Record<string, (value?: unknown) => void>; };
  by(({ props }) => props['aria-label'] === 'Zoom out').onClick();
  const slider = by(({ props }) => props['aria-label'] === 'Zoom' && 'step' in props);
  slider.onChange({ target: { valueAsNumber: 1.5 } });
  slider.onPointerUp();
  by(({ props }) => props.children === 'Caption…').onClick();
  // The parameter control reports its new value.
  by(({ props }) => (props.param as Parameter | undefined)?.label === 'a').change(true);
  by(({ props }) => typeof props.done === 'function').done();
  assert.deepEqual(sent.map(({ itemId, value, phase }) => [itemId, value, phase]), [
    ['zoom-out', undefined, undefined], ['zoom', 1.5, 'change'], ['zoom', undefined, 'commit'],
    ['caption', undefined, undefined], ['param:boxes.hero.a', true, undefined], ['done', undefined, undefined],
  ]);
  // The app draws the bar's menus from its description, and sends the choice.
  const menu = bar.groups.flatMap(({ items }) => items).find((item) => item.kind === 'menu')!;
  assert.equal(menu.kind === 'menu' && menu.options.some(({ id }) => id === 'remove-photo'), true);
  sent.push({ owner: bar.owner, revision: bar.revision, itemId: menu.id, value: 'remove-photo' });
  for (const action of sent) {
    assert.deepEqual([action.owner, action.revision], [bar.owner, 2]);
    assert.equal(resolveEditBarAction(bar, action).ok, true, action.itemId);
  }
});

test('what a host\'s own parameter control sends is an action for that parameter', () => {
  const bar = popover();
  const sent: EditBarAction[] = [];
  EditBar({ bar, onAction: (action) => sent.push(action), parameter: (item, change) => { if (item.field.target.key === 'size') change(3); return null; } });
  assert.deepEqual(sent, [{ owner: bar.owner, revision: 0, itemId: 'param:boxes.hero.size', value: 3 }]);
});
