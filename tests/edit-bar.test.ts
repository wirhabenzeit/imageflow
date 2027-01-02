import assert from 'node:assert/strict';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { join, resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import { createElement, Fragment } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { compactParameter, splitCompact } from '../src/compact-controls';
import { visibleControls } from '../src/controls';
import type { TemplateInfo } from '../src/template-info';
import { editBarActionSchema, editBarSchema, editBarSignature, elementBar, popoverBar, resolveEditBarAction, textSourceMenu } from '../src/edit-bar';
import type { EditBar, EditBarAction, EditBarItem, EditBarParameter } from '../src/edit-bar';
import { fieldPath, fieldsOf, inspectorModel } from '../src/inspector-model';
import type { FieldNode, InspectorNode } from '../src/inspector-model';
import { p } from '../src/parameters';
import type { Parameter } from '../src/parameters';
import { projectSchema } from '../src/project';
import { runtimeExports } from '../src/runtime-exports';
import { chooseFormat, templateInfo, templateSchema } from '../src/template';

// The edit bar is described once as data (ADR 0017). These tests hold each builder to the controls today's bar shows (CropEditor,
// InlineTextEditor, ElementEditor, EditPopover), and the actions to the rejections the schema promises.

const field = (key: string, param: Parameter, owner = 'hero'): FieldNode => ({
  kind: 'field', target: { scope: 'box', spread: 's1', owner, key }, param, label: param.label, value: param.default as never, compact: compactParameter(param),
});
const flag = (key: string) => field(key, p.boolean({ label: key, default: false }));
const number = (key: string) => field(key, p.number({ label: key, default: 1, min: 0, max: 5 }));
const color = (key: string) => field(key, p.color({ label: key, default: '#ffffff' }));
const list = (key: string) => field(key, p.list({ label: key, item: { name: p.string({ label: 'Name', default: '' }) } }));
const compactSix = ['a', 'b', 'c', 'd', 'e', 'f'].map(flag);
const shape = (bar: EditBar) => bar.groups.map(({ id, items }) => [id, items.map(({ id }) => id)] as const);
const ids = (bar: EditBar) => bar.groups.flatMap(({ items }) => items.map(({ id }) => id));
const deep = (items: readonly EditBarItem[]): EditBarItem[] =>
  items.flatMap((entry): EditBarItem[] => entry.kind === 'flyout' || entry.kind === 'group' ? [entry, ...deep(entry.items)] : [entry]);
const item = (bar: EditBar, id: string): EditBarItem => {
  const found = deep(bar.groups.flatMap(({ items }) => items)).find((entry) => entry.id === id);
  assert.ok(found, id);
  return found;
};
// Whether a control is on: a group has no such state.
const on = (bar: EditBar, id: string) => { const found = item(bar, id); assert.ok(found.kind !== 'group', id); return found.enabled; };
const parameterOf = (bar: EditBar, key: string): EditBarParameter => {
  const found = item(bar, 'param:boxes.hero.' + key);
  assert.ok(found.kind === 'parameter', key);
  return found;
};
/** How a control is drawn: its presentation, the name written above it, and whether it sits in a one-line place. */
const drawn = (bar: EditBar, key: string) => { const { presentation, label, oneLine } = parameterOf(bar, key); return [presentation, label, oneLine]; };
const roundTrips = (bar: EditBar) => {
  const copy = JSON.parse(JSON.stringify(bar));
  assert.deepEqual(copy, bar);
  assert.deepEqual(editBarSchema.parse(copy), bar);
};

/** A row of settings, as the popover's bar has it. */
const settingsRow = (nodes: readonly InspectorNode[]): EditBarItem[] => popoverBar({ id: 'x', revision: 0, nodes }).groups.find(({ id }) => id === 'settings')?.items ?? [];

test('a bar that shows one parameter twice numbers the later ids, in a row and in groups', () => {
  const group: InspectorNode = { kind: 'group', label: 'Margins', children: [color('tint')] };
  const bar = popoverBar({ id: 'x', revision: 1, nodes: [flag('a'), flag('a'), group, group] });
  assert.deepEqual(deep(bar.groups[0].items).map(({ id }) => id), ['param:boxes.hero.a', 'param:boxes.hero.a#2', 'more-settings:settings',
    'group:0:Margins', 'param:boxes.hero.tint', 'group:1:Margins', 'param:boxes.hero.tint#2']);
  roundTrips(bar);
  // A numbered control still writes the same field.
  const second = resolveEditBarAction(bar, { owner: bar.owner, revision: bar.revision, itemId: 'param:boxes.hero.a#2', value: true });
  assert.equal(second.ok && 'target' in second && second.target.key, 'a');
});

const element = { element: 'route', subject: 'Route', revision: 7, disabled: false, flushing: false };

test('the element bar shows its title, every control it has (not four), and Done', () => {
  for (const count of [0, 3, 6]) {
    const nodes = compactSix.slice(0, count);
    const bar = elementBar({ ...element, nodes });
    assert.deepEqual(bar.owner, { kind: 'element', id: 'route' });
    assert.equal(bar.label, 'Edit Route');
    assert.deepEqual(shape(bar), [['title', ['title']], ...count ? [['fields', nodes.map(({ target }) => 'param:' + fieldPath(target))] as const] : [], ['done', ['done']]]);
    assert.deepEqual((item(bar, 'done') as { shortcut?: object }).shortcut, { key: 'Enter', modifiers: ['meta'] });
    roundTrips(bar);
  }
});

test('the element bar keeps template groups, and turns off with its editor', () => {
  const group: InspectorNode = { kind: 'group', label: 'Track', description: 'The route drawn', children: [flag('smooth'), list('points')] };
  const nodes = [flag('a'), list('stops'), group, number('b')];
  const bar = elementBar({ ...element, nodes, title: 'Route editor' });
  assert.equal(bar.label, 'Route editor');
  assert.deepEqual(ids(bar), ['title', 'param:boxes.hero.a', 'param:boxes.hero.stops', 'group:2:Track', 'param:boxes.hero.b', 'done']);
  const track = item(bar, 'group:2:Track');
  assert.deepEqual(track.kind === 'group' && [track.label, track.description, track.items.map(({ id }) => id)],
    ['Track', 'The route drawn', ['param:boxes.hero.smooth', 'param:boxes.hero.points']]);
  // Full controls in a one-line place: a list is a button that names itself, as a switch does.
  assert.deepEqual(['a', 'stops', 'points', 'b'].map((key) => drawn(bar, key)),
    [['full', undefined, true], ['full', undefined, true], ['full', undefined, true], ['full', 'b', true]]);
  const set = resolveEditBarAction(bar, { owner: bar.owner, revision: bar.revision, itemId: 'param:boxes.hero.smooth', value: true });
  assert.equal(set.ok && 'target' in set && set.target.key, 'smooth');
  assert.deepEqual(resolveEditBarAction(bar, { owner: bar.owner, revision: bar.revision, itemId: 'group:2:Track' }), { ok: false, reason: 'unknown-item' });
  roundTrips(bar);
  const stopped = elementBar({ ...element, nodes, disabled: true, flushing: true, status: { message: 'Route changed. Reopen the editor to continue.', error: true } });
  assert.deepEqual(stopped.groups.map(({ id }) => id), ['status', 'title', 'fields', 'done']);
  assert.deepEqual(deep(stopped.groups.find(({ id }) => id === 'fields')!.items).flatMap((entry) => entry.kind === 'parameter' ? [entry.enabled] : []),
    [false, false, false, false, false]);
  assert.equal(on(stopped, 'done'), false);
  assert.equal((item(stopped, 'status') as { tone?: string }).tone, 'error');
  assert.equal((item(elementBar({ ...element, nodes, status: { message: '1 editor warnings: x', error: false } }), 'status') as { tone?: string }).tone, undefined);
  roundTrips(stopped);
});

const popover = { id: 'boxes.story.size', revision: 2 };

test('the popover bar shows the first four settings that fit a row, More settings for the rest, and Done', () => {
  for (const count of [0, 3, 6]) {
    const nodes = compactSix.slice(0, count);
    const bar = popoverBar({ ...popover, nodes });
    assert.deepEqual(bar.owner, { kind: 'popover', id: 'boxes.story.size' });
    const inline = nodes.slice(0, 4).map(({ target }) => 'param:' + fieldPath(target));
    assert.deepEqual(shape(bar), [...count ? [['settings', [...inline, ...count > 4 ? ['more-settings:settings'] : []]] as const] : [], ['done', ['done']]]);
    if (count > 4) {
      const more = item(bar, 'more-settings:settings');
      assert.deepEqual(more.kind === 'flyout' && [more.label, more.items.map(({ id }) => id)], ['More settings', ['param:boxes.hero.e', 'param:boxes.hero.f']]);
    }
    assert.deepEqual((item(bar, 'done') as { shortcut?: object }).shortcut, { key: 'Enter' });
    roundTrips(bar);
  }
});

test('the popover bar puts what does not fit a row under More settings in full, groups and all, and nothing inline for a node of lists', () => {
  const group: InspectorNode = { kind: 'group', label: 'Margins', description: 'Around the text', children: [number('top'), number('bottom')] };
  const bar = popoverBar({ ...popover, nodes: [group, color('tint'), list('rows'), flag('a')] });
  assert.deepEqual(shape(bar), [['settings', ['param:boxes.hero.a', 'more-settings:settings']], ['done', ['done']]]);
  const more = item(bar, 'more-settings:settings');
  assert.deepEqual(more.kind === 'flyout' && more.items.map(({ id }) => id), ['group:0:Margins', 'param:boxes.hero.tint', 'param:boxes.hero.rows']);
  const margins = item(bar, 'group:0:Margins');
  assert.deepEqual(margins.kind === 'group' && [margins.label, margins.description, margins.items.map(({ id }) => id)],
    ['Margins', 'Around the text', ['param:boxes.hero.top', 'param:boxes.hero.bottom']]);
  assert.deepEqual(shape(popoverBar({ ...popover, nodes: [color('tint'), list('rows')] })), [['settings', ['more-settings:settings']], ['done', ['done']]]);
  roundTrips(bar);
});

const inBook = (node: FieldNode): FieldNode => ({ ...node, target: { scope: 'document', key: node.target.key } });

test('the popover names what is under More settings, saying which is the book\'s, and leaves a lone control unnamed', () => {
  const bar = popoverBar({ ...popover, nodes: [inBook(color('ink')), color('tint'), inBook(flag('grid')), list('rows')] });
  assert.equal(bar.label, 'Edit ink, tint, grid, rows');
  assert.deepEqual(deep(bar.groups[0].items).flatMap((entry) => entry.kind === 'parameter' ? [[entry.presentation, entry.field.target.key, entry.label]] : []),
    [['inline', 'grid', undefined], ['full', 'ink', 'ink · Book'], ['full', 'tint', 'tint'], ['full', 'rows', 'rows']]);
  const lone = popoverBar({ ...popover, title: 'Story', nodes: [inBook(color('ink'))] });
  assert.equal(lone.label, 'Edit Story');
  assert.deepEqual(deep(lone.groups[0].items).flatMap((entry) => entry.kind === 'parameter' ? [entry.label] : []), [undefined]);
  // Two controls in one group are two controls.
  const grouped = popoverBar({ ...popover, nodes: [{ kind: 'group', label: 'Ink', children: [color('tint'), color('paper')] }] });
  assert.deepEqual(drawn(grouped, 'tint'), ['full', 'tint', undefined]);
  roundTrips(lone);
});

test('the popover says under a parameter what the box shows while it is left empty', () => {
  const textFallback = { parameter: 'boxes.hero.title', text: 'Summer', label: 'the folder name' };
  const note = (value: string) => {
    const title = { ...field('title', p.string({ label: 'Title', default: '' })), value };
    const bar = popoverBar({ ...popover, textFallback, nodes: [title, color('tint')] });
    const more = item(bar, 'more-settings:settings');
    assert.deepEqual(more.kind === 'flyout' && more.items.map(({ id }) => id), ['param:boxes.hero.title', 'note:boxes.hero.title', 'param:boxes.hero.tint']);
    roundTrips(bar);
    return (item(bar, 'note:boxes.hero.title') as { label: string }).label;
  };
  assert.equal(note('  '), 'Using the folder name: Summer');
  assert.equal(note('Winter'), 'Leave empty to use the folder name: Summer');
});

test('the popover bar turns its controls off while blocked and says why, keeps Done, and offers actions and the box\'s own part otherwise', () => {
  const source = textSourceMenu({ name: 'Story', flow: { part: 1, parts: 2 }, assigned: true, readable: true, present: true, linked: false, quickLook: true,
    others: [{ id: 'notes', title: 'Notes' }] });
  const act = { kind: 'button' as const, id: 'adjust-crop', label: 'Adjust Crop', enabled: true };
  const open = popoverBar({ ...popover, nodes: compactSix.slice(0, 2), content: [source], actions: [act] });
  assert.deepEqual(shape(open), [['content', ['text-source']], ['settings', ['param:boxes.hero.a', 'param:boxes.hero.b']], ['done', ['done']], ['actions', ['adjust-crop']]]);
  assert.equal(open.hint, undefined);
  const blocked = popoverBar({ ...popover, blocked: 'The book is busy.', nodes: compactSix.slice(0, 6), content: [source], actions: [act] });
  assert.equal(blocked.hint, 'The book is busy.');
  assert.deepEqual(shape(blocked).map(([id]) => id), ['content', 'settings', 'done']);
  assert.deepEqual(ids(blocked).map((id) => [id, on(blocked, id)]),
    [['text-source', false], ['param:boxes.hero.a', false], ['param:boxes.hero.b', false], ['param:boxes.hero.c', false], ['param:boxes.hero.d', false], ['more-settings:settings', false], ['done', true]]);
  roundTrips(open);
  roundTrips(blocked);
});

test('the text source menu offers what the Markdown box\'s menu does, enabled as it is', () => {
  const menu = (assigned: boolean, more: Partial<Parameters<typeof textSourceMenu>[0]> = {}) => textSourceMenu({
    name: assigned ? 'Story' : 'No text', assigned, readable: assigned, present: assigned, linked: false, quickLook: true, others: [{ id: 'notes', title: 'Notes' }], ...more });
  const list = (entry: ReturnType<typeof menu>) => entry.kind === 'menu' ? entry.options.map(({ id, enabled }) => [id, enabled]) : [];
  assert.deepEqual(list(menu(true)), [['edit-text', true], ['replace-text', true], ['reveal-file', true], ['remove-text', true]]);
  assert.deepEqual(list(menu(false)), [['replace-text', true], ['reveal-file', false], ['remove-text', false]]);
  const linked = menu(true, { linked: true, openIn: { label: 'Typora' } });
  assert.deepEqual(list(linked).map(([id]) => id), ['edit-text', 'replace-text', 'quick-look', 'open-in-app', 'reveal-file', 'remove-text']);
  assert.equal(linked.kind === 'menu' && linked.options.find(({ id }) => id === 'open-in-app')?.label, 'Open in Typora');
  assert.deepEqual(list(menu(true, { linked: true })).map(([id]) => id).slice(2, 4), ['quick-look', 'open-file']);
  const submenu = menu(true).kind === 'menu' ? (menu(true) as { options: { id: string; options?: { id: string }[] }[] }).options.find(({ id }) => id === 'replace-text') : undefined;
  assert.deepEqual(submenu?.options?.map(({ id }) => id), ['assign-text:notes', 'import-text']);
  // Which part of a flowing text the box shows is beside the name, and the name alone is the tooltip.
  const named = (entry: ReturnType<typeof menu>) => entry.kind === 'menu' && [entry.label, entry.detail, entry.hint];
  assert.deepEqual(named(menu(true, { flow: { part: 2, parts: 3 } })), ['Story', '2/3', 'Story']);
  assert.deepEqual(named(menu(true, { flow: { part: 1, parts: 1 } })), ['Story', undefined, 'Story']);
  // A linked text is told apart from one of the same name by its file, as a tooltip.
  const filed = menu(true, { others: [{ id: 'notes', title: 'Notes', file: '/texts/notes.md' }, { id: 'more', title: 'Notes' }] });
  assert.deepEqual(filed.kind === 'menu' && filed.options.find(({ id }) => id === 'replace-text')?.options?.map(({ hint }) => hint),
    ['/texts/notes.md', undefined, undefined]);
  roundTrips(popoverBar({ ...popover, nodes: [], content: [linked] }));
});

test('the schema accepts what a builder produces, and refuses unknown keys, a duplicate id and an owner it does not know', () => {
  const bar = popoverBar({ ...popover, nodes: compactSix });
  assert.equal(editBarSchema.safeParse(bar).success, true);
  assert.equal(editBarSchema.safeParse({ ...bar, extra: 1 }).success, false);
  assert.equal(editBarSchema.safeParse({ ...bar, schema: 2 }).success, false);
  assert.equal(editBarSchema.safeParse({ ...bar, owner: { kind: 'window', id: 'x' } }).success, false);
  assert.equal(editBarSchema.safeParse({ ...bar, revision: -1 }).success, false);
  assert.equal(editBarSchema.safeParse({ ...bar, groups: [...bar.groups, bar.groups.at(-1)] }).success, false);
  const first = bar.groups[0].items[0];
  assert.equal(editBarSchema.safeParse({ ...bar, groups: [{ id: 'x', items: [{ ...first, kind: 'parameter', field: { ...(first as { field: object }).field, param: { type: 'nope' } } }] }] }).success, false);
  assert.equal(editBarSchema.safeParse({ ...bar, groups: [{ id: 'x', items: [{ kind: 'button', id: 'b', label: 'B' }] }] }).success, false);
  assert.equal(editBarActionSchema.safeParse({ owner: bar.owner, revision: 2, itemId: 'done' }).success, true);
  assert.equal(editBarActionSchema.safeParse({ owner: bar.owner, itemId: 'done' }).success, false);
});

test('the schema refuses a repeated option id, a repeated id in a group, and kinds it does not have', () => {
  const parses = (...items: object[]) => editBarSchema.safeParse({ ...popoverBar({ ...popover, nodes: [] }), groups: [{ id: 'x', items }] }).success;
  const choice = (id: string, options?: object[]) => ({ id, label: id, enabled: true, ...(options ? { options } : {}) });
  const menu = (...options: object[]) => ({ kind: 'menu', id: 'm', label: 'M', enabled: true, options });
  assert.equal(parses(menu(choice('a'), choice('b', [choice('c')]))), true);
  assert.equal(parses(menu(choice('a'), choice('a'))), false);
  assert.equal(parses(menu(choice('a'), choice('b', [choice('a')]))), false);
  assert.equal(parses(menu(choice('a', [choice('c'), choice('c')]))), false);
  // One level of submenu.
  assert.equal(parses(menu(choice('a', [choice('b', [choice('c')])]))), false);
  const press = { kind: 'button', id: 'b', label: 'B', enabled: true };
  const held = { kind: 'group', id: 'g', label: 'G', items: [{ kind: 'label', id: 'b', label: 'B', enabled: true }] };
  assert.equal(parses(held), true);
  assert.equal(parses(press, held), false);
  assert.equal(parses({ kind: 'group', id: 'g', label: 'G', items: [press] }), false);
  assert.equal(parses({ kind: 'segmented', id: 'v', label: 'V', enabled: true, value: 'a', options: [] }), false);
  assert.equal(parses({ ...press, shortcut: '↩' }), false);
});

function actionable(): EditBar {
  const bar = popoverBar({ ...popover, nodes: [number('gap'), flag('shadow'), ...compactSix.slice(0, 3), color('tint')] });
  const choice = (id: string, enabled: boolean) => ({ id, label: id, enabled });
  // A menu with submenus, one of them off, a toggle and a disabled button: states the popover's bar does not have.
  return { ...bar, groups: [...bar.groups, { id: 'extra', items: [
    { kind: 'menu', id: 'mode', label: 'Mode', enabled: true, options: [
      { ...choice('open', true), options: [choice('a', true), choice('b', false)] },
      { ...choice('shut', false), options: [choice('c', true)] },
    ] },
    { kind: 'toggle', id: 'grid', label: 'Grid', enabled: true, active: false },
    { kind: 'button', id: 'reset', label: 'Reset', enabled: true },
    { kind: 'button', id: 'off', label: 'Off', enabled: false },
  ] }] };
}
const act = (bar: EditBar, itemId: string, value?: unknown, change: Partial<EditBarAction> = {}): EditBarAction =>
  ({ owner: bar.owner, revision: bar.revision, itemId, ...(value === undefined ? {} : { value }), ...change });

test('an action for another owner or an earlier revision of the bar is rejected, whatever it names', () => {
  const bar = actionable();
  assert.deepEqual(resolveEditBarAction(bar, act(bar, 'reset', undefined, { revision: 1 })), { ok: false, reason: 'stale' });
  assert.deepEqual(resolveEditBarAction(bar, act(bar, 'reset', undefined, { revision: 3 })), { ok: false, reason: 'stale' });
  assert.deepEqual(resolveEditBarAction(bar, act(bar, 'reset', undefined, { owner: { kind: 'popover', id: 'other' } })), { ok: false, reason: 'owner' });
  assert.deepEqual(resolveEditBarAction(bar, act(bar, 'reset', undefined, { owner: { kind: 'element', id: 'boxes.story.size' } })), { ok: false, reason: 'owner' });
  // The owner is checked before the revision.
  assert.deepEqual(resolveEditBarAction(bar, act(bar, 'reset', undefined, { owner: { kind: 'popover', id: 'other' }, revision: 1 })), { ok: false, reason: 'owner' });
});

test('a bar that differs only in values keeps its revision, so the next keystroke is not stale', () => {
  // The revision is the host's input: the same one for the same controls, whatever their values.
  const bar = (value: number) => popoverBar({ ...popover, nodes: [{ ...number('gap'), value }] });
  assert.notDeepEqual(bar(3), bar(2));
  assert.deepEqual(ids(bar(3)), ids(bar(2)));
  const next = resolveEditBarAction(bar(3), act(bar(2), 'param:boxes.hero.gap', 4));
  assert.equal(next.ok && 'target' in next && next.value, 4);
});

test('an action names a control the bar has and that is on, with a value it takes', () => {
  const bar = actionable();
  const reason = (action: EditBarAction) => { const result = resolveEditBarAction(bar, action); return result.ok ? 'ok' : result.reason; };
  assert.equal(reason(act(bar, 'nothing')), 'unknown-item');
  assert.equal(reason(act(bar, 'more-settings:settings')), 'unknown-item');
  assert.equal(reason(act(bar, 'off')), 'disabled');
  assert.equal(reason(act(bar, 'mode', 'b')), 'disabled');
  // A choice under a submenu that is off is off too; a submenu itself takes no action.
  assert.equal(reason(act(bar, 'mode', 'c')), 'disabled');
  assert.equal(reason(act(bar, 'mode', 'open')), 'invalid-value');
  assert.equal(reason(act(bar, 'mode', 'd')), 'invalid-value');
  assert.equal(reason(act(bar, 'mode', 'a')), 'ok');
  assert.equal(reason(act(bar, 'reset', 1)), 'invalid-value');
  assert.equal(reason(act(bar, 'grid', 'yes')), 'invalid-value');
  assert.equal(reason(act(bar, 'param:boxes.hero.gap', 'wide')), 'invalid-value');
  assert.equal(reason(act(bar, 'param:boxes.hero.gap', 9)), 'invalid-value');
  assert.equal(reason(act(bar, 'param:boxes.hero.tint', '#xyz')), 'invalid-value');
  assert.equal(reason(act(bar, 'param:boxes.hero.tint', '#102030')), 'ok');
  // A disabled parameter takes no action, before its value is looked at.
  const off = popoverBar({ ...popover, blocked: 'The book is busy.', nodes: [flag('a')] });
  assert.deepEqual(resolveEditBarAction(off, act(off, 'param:boxes.hero.a', true)), { ok: false, reason: 'disabled' });
});

test('a bar\'s signature follows its controls and what is on, never their values', () => {
  const nodes = [number('gap'), flag('shadow')];
  const signed = (more: Partial<Parameters<typeof popoverBar>[0]> = {}) => editBarSignature(popoverBar({ ...popover, nodes, ...more }));
  assert.equal(signed({ nodes: [{ ...nodes[0], value: 4 }, nodes[1]] }), signed());
  assert.equal(signed({ revision: 9 }), signed());
  assert.notEqual(signed({ blocked: 'The book is busy.' }), signed());
  assert.notEqual(signed({ nodes: nodes.slice(0, 1) }), signed());
  assert.notEqual(signed({ id: 'other' }), signed());
});

test('a command resolves to its item and value, and a parameter to the address of its field', () => {
  const bar = actionable();
  const reset = resolveEditBarAction(bar, act(bar, 'reset'));
  assert.ok(reset.ok && 'itemId' in reset);
  assert.deepEqual(reset.ok && 'itemId' in reset && [reset.itemId, reset.item.kind, reset.value], ['reset', 'button', undefined]);
  const chosen = resolveEditBarAction(bar, act(bar, 'mode', 'a'));
  assert.deepEqual(chosen.ok && 'itemId' in chosen && [chosen.itemId, chosen.value], ['mode', 'a']);
  // A toggle without a value flips.
  const flipped = resolveEditBarAction(bar, act(bar, 'grid'));
  assert.deepEqual(flipped.ok && 'itemId' in flipped && flipped.value, true);
  const gap = resolveEditBarAction(bar, act(bar, 'param:boxes.hero.gap', 3));
  assert.ok(gap.ok && 'target' in gap);
  assert.deepEqual(gap.ok && 'target' in gap && [gap.target, gap.value], [{ scope: 'box', spread: 's1', owner: 'hero', key: 'gap' }, 3]);
  // The same, for a parameter held under More settings.
  const tint = resolveEditBarAction(bar, act(bar, 'param:boxes.hero.tint', '#102030'));
  assert.deepEqual(tint.ok && 'target' in tint && [tint.target.key, tint.value, tint.item.field.label], ['tint', '#102030', 'tint']);
  // What a host receives as JSON resolves alike.
  const copy = JSON.parse(JSON.stringify(bar)) as EditBar;
  assert.deepEqual(resolveEditBarAction(copy, act(copy, 'param:boxes.hero.gap', 3)), gap);
});

test('the one rule for a bar\'s row: the first four items that fit, in order, and the rest in More settings', () => {
  const fits = (n: number) => n % 2 === 0;
  assert.deepEqual(splitCompact([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 12], fits), { inline: [2, 4, 6, 8], overflow: [1, 3, 5, 7, 9, 10, 12] });
  assert.deepEqual(splitCompact([1, 3], fits), { inline: [], overflow: [1, 3] });
  assert.deepEqual(splitCompact([], fits), { inline: [], overflow: [] });
});

// The sample templates, loaded from their source as the app does: the real declarations, not a copy of them.
async function load(name: 'starter' | 'calendar') {
  // Under .build, so that the bundle finds the app's packages.
  await mkdir(resolve('.build'), { recursive: true });
  const folder = await mkdtemp(join(resolve('.build'), 'edit-bar-'));
  try {
    const shim = join(folder, 'shim.ts'), maplibre = join(folder, 'maplibre.ts'), outfile = join(folder, name + '.mjs');
    await writeFile(shim, `import { runtime } from ${JSON.stringify(resolve('src/template.tsx'))};\nexport const { ${runtimeExports.join(', ')} } = runtime;\n`);
    await writeFile(maplibre, 'export default { DemSource: class { manager = {}; } }; export const drawMapSvg = () => ({}); export const projector = () => ({});\n');
    await build({
      entryPoints: [resolve('sample', name, 'template/index.tsx')], outfile, bundle: true, platform: 'node', format: 'esm', logLevel: 'error', packages: 'external', jsx: 'automatic',
      alias: { imageflow: shim, 'maplibre-svg': maplibre, 'maplibre-contour': maplibre },
      loader: { '.woff2': 'empty', '.woff': 'empty', '.ttf': 'empty', '.png': 'empty', '.jpg': 'empty', '.svg': 'empty' },
      // Style sheets are for the browser; a package's own (maplibre-gl) is not installed here.
      plugins: [{ name: 'css', setup: (setup) => { setup.onResolve({ filter: /\.css$/ }, () => ({ path: 'empty.css', namespace: 'empty' })); setup.onLoad({ filter: /.*/, namespace: 'empty' }, () => ({ contents: '', loader: 'css' })); } }],
    });
    return (await import(pathToFileURL(outfile).href)).default;
  } finally {
    await rm(folder, { recursive: true, force: true });
  }
}
async function sample(name: 'starter' | 'calendar') {
  // As the render frame reads it: the declaration parsed, a format chosen, and the declarations the editor gets.
  const declared = templateSchema.parse(await load(name));
  const project = projectSchema.parse(JSON.parse(await readFile(resolve('sample', name, 'project.json'), 'utf8')));
  const info = templateInfo(chooseFormat(declared, project.format)) as TemplateInfo;
  return { info, project };
}

for (const name of ['starter', 'calendar'] as const) {
  test('the ' + name + ' sample\'s settings rows hold every setting once, for every box and element of every sheet', async () => {
    const { info, project } = await sample(name);
    let rows = 0, overflowing = 0, shown = 0;
    for (const sheet of project.spreads) {
      const sides: { page: 'left' | 'right' | undefined; state: typeof sheet }[] = sheet.pages
        ? (['left', 'right'] as const).flatMap((page) => sheet.pages![page] ? [{ page, state: sheet.pages![page]! as typeof sheet }] : []) : [{ page: undefined, state: sheet }];
      for (const { page, state } of sides) {
        const layout = info.spreads[state.definition];
        if (!layout) continue;
        const owners = [...Object.keys(layout.boxes).map((id) => ({ type: 'box' as const, id })), ...Object.keys(layout.elements).map((id) => ({ type: 'element' as const, id }))];
        // What a box or element selects, and what a node marked on the page selects: its layout's and the document's settings.
        const selections = [...owners.map((owner) => ({ sheet: sheet.id, ...(page ? { page } : {}), owner })),
          { sheet: sheet.id, ...(page ? { page } : {}), edits: [...Object.keys(layout.parameters), ...Object.keys(info.parameters).map((key) => 'document.' + key)] }];
        for (const selection of selections) {
          const owner = 'owner' in selection ? selection.owner : { id: 'marked' };
          const model = inspectorModel(info, project, selection);
          for (const section of model.sections.filter(({ nodes }) => nodes.length > 0)) {
            const nodes = visibleControls(section.nodes, section.values);
            rows++;
            const { inline, overflow } = splitCompact<InspectorNode>(nodes, (node) => node.kind === 'field' && node.compact);
            const row = settingsRow(nodes);
            const chosen = row.flatMap((entry) => entry.kind === 'parameter' ? [entry.field] : []);
            assert.deepEqual(chosen, fieldsOf(inline), name + ' ' + sheet.id + ' ' + owner.id + ' ' + section.id);
            assert.deepEqual(chosen.map(({ target }) => fieldPath(target)), nodes.filter((node): node is FieldNode => node.kind === 'field' && node.compact).slice(0, 4).map(({ target }) => fieldPath(target)));
            const more = row.find((entry) => entry.kind === 'flyout');
            // Everything the row does not draw inline is under More settings, in full, and nothing is lost or repeated.
            assert.deepEqual(more?.kind === 'flyout' ? deep(more.items).flatMap((entry) => entry.kind === 'parameter' ? [entry.field] : []) : [],
              fieldsOf(overflow));
            assert.equal(!!more, nodes.length > chosen.length);
            shown += chosen.length;
            if (more) overflowing++;
            const bar = popoverBar({ id: 'x', revision: 0, nodes });
            roundTrips(bar);
            for (const entry of row) if (entry.kind === 'parameter') assert.deepEqual(resolveEditBarAction(bar, { owner: bar.owner, revision: 0, itemId: entry.id, value: entry.field.value }),
              { ok: true, item: entry, target: entry.field.target, value: entry.field.value });
          }
        }
      }
    }
    assert.ok(rows > 0, 'The ' + name + ' sample has owners to select.');
    assert.ok(shown > 0, 'The ' + name + ' sample has compact settings.');
  });
}
