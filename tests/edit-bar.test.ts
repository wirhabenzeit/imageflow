import assert from 'node:assert/strict';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { test } from 'node:test';
import { pathToFileURL } from 'node:url';
import { build } from 'esbuild';
import { createElement, Fragment } from 'react';
import { renderToStaticMarkup } from 'react-dom/server';
import { compactParameter, splitCompact } from '../src/compact-controls';
import { visibleControls } from '../src/controls';
import type { TemplateInfo } from '../src/desktop';
import { cropBar, editBarActionSchema, editBarSchema, elementBar, popoverBar, resolveEditBarAction, settingsRow, textBar, textSourceMenu } from '../src/edit-bar';
import type { EditBar, EditBarAction, EditBarItem } from '../src/edit-bar';
import { CompactRow } from '../src/Fields';
import { fieldPath, fieldsOf, inspectorModel } from '../src/inspector-model';
import type { FieldNode, InspectorNode } from '../src/inspector-model';
import { p } from '../src/parameters';
import type { Parameter } from '../src/parameters';
import { projectSchema } from '../src/project';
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
const item = (bar: EditBar, id: string): EditBarItem => {
  const all = bar.groups.flatMap(({ items }): EditBarItem[] => items.flatMap((entry): EditBarItem[] => entry.kind === 'flyout' ? [entry, ...entry.items] : [entry]));
  const found = all.find((entry) => entry.id === id);
  assert.ok(found, id);
  return found;
};
const roundTrips = (bar: EditBar) => {
  const copy = JSON.parse(JSON.stringify(bar));
  assert.deepEqual(copy, bar);
  assert.deepEqual(editBarSchema.parse(copy), bar);
};

const crop = {
  box: 'hero', revision: 3, zoom: 2, maxZoom: 20, assigned: true, cropValues: true, canTurn: true, caption: true,
};

test('the crop bar shows the zoom controls, Reset Crop, the photo actions, the settings, Caption… and Done, in that order', () => {
  const bar = cropBar({ ...crop, ppi: { value: 299.6, quality: '' }, settings: [{ id: 'box', nodes: compactSix.slice(0, 2) }] });
  assert.deepEqual(bar.owner, { kind: 'crop', id: 'hero' });
  assert.equal(bar.revision, 3);
  assert.deepEqual(shape(bar), [
    ['zoom', ['zoom-out', 'zoom', 'zoom-in', 'zoom-value', 'ppi']], ['crop', ['reset-crop']], ['photo', ['photo-actions']],
    ['settings:box', ['param:boxes.hero.a', 'param:boxes.hero.b']], ['caption', ['caption']], ['done', ['done']],
  ]);
  const slider = item(bar, 'zoom');
  assert.deepEqual(slider.kind === 'slider' && [slider.value, slider.min, slider.max, slider.step], [Math.log(2), 0, Math.log(20), 0.01]);
  assert.equal((item(bar, 'zoom-value') as { label: string }).label, '2.0×');
  assert.equal((item(bar, 'ppi') as { label: string }).label, '300 ppi');
  assert.equal((item(bar, 'zoom-out') as { hint?: string }).hint, 'Zoom Out (−)');
  assert.equal((item(bar, 'done') as { shortcut?: string }).shortcut, '↩');
  assert.ok(bar.groups.flatMap(({ items }) => items).every((entry) => entry.enabled));
  const menu = item(bar, 'photo-actions');
  assert.deepEqual(menu.kind === 'menu' && menu.options.map(({ id, enabled }) => [id, enabled]), [
    ['replace-photo', true], ['remove-photo', true], ['crop-values', true],
    ['rotate-left', true], ['rotate-right', true], ['flip-horizontal', true], ['flip-vertical', true],
  ]);
  assert.equal(menu.kind === 'menu' && menu.options.find(({ id }) => id === 'rotate-left')?.separatorBefore, true);
  roundTrips(bar);
});

test('the crop bar of a box without a photo cannot remove or turn one, and drops what needs a photo', () => {
  const bar = cropBar({ ...crop, assigned: false, caption: false });
  assert.deepEqual(bar.groups.map(({ id }) => id), ['zoom', 'crop', 'photo', 'done']);
  const menu = item(bar, 'photo-actions');
  assert.deepEqual(menu.kind === 'menu' && menu.options.map(({ id, enabled }) => [id, enabled]), [['replace-photo', true], ['remove-photo', false]]);
  // A photo that cannot be turned or shown as numbers has neither entry.
  const plain = item(cropBar({ ...crop, cropValues: false, canTurn: false }), 'photo-actions');
  assert.deepEqual(plain.kind === 'menu' && plain.options.map(({ id }) => id), ['replace-photo', 'remove-photo']);
  roundTrips(bar);
});

test('the crop bar rates the print resolution and keeps the zoom label to one decimal', () => {
  const rated = (quality: '' | 'fair' | 'low') => item(cropBar({ ...crop, zoom: 1.04, ppi: { value: 120, quality, resolution: { min: 150, target: 300 } } }), 'ppi');
  assert.equal(rated('').kind === 'label' && (rated('') as { tone?: string }).tone, undefined);
  assert.equal((rated('fair') as { tone?: string }).tone, 'warning');
  assert.equal((rated('low') as { tone?: string }).tone, 'error');
  assert.equal((rated('low') as { hint?: string }).hint, 'Print resolution · minimum 150 ppi, target 300 ppi');
  assert.equal((item(cropBar({ ...crop, zoom: 1.04 }), 'zoom-value') as { label: string }).label, '1.0×');
  // No resolution known: the bar shows no ppi at all.
  assert.ok(!ids(cropBar(crop)).includes('ppi'));
});

test('the crop bar shows the first four settings that fit a row and the rest under More settings, once per row', () => {
  const bar = cropBar({ ...crop, settings: [{ id: 'box', nodes: [...compactSix, color('tint')] }, { id: 'marked', nodes: [number('gap')] }] });
  const [box, marked] = bar.groups.filter(({ id }) => id.startsWith('settings:'));
  assert.deepEqual(box.items.map(({ id }) => id), ['param:boxes.hero.a', 'param:boxes.hero.b', 'param:boxes.hero.c', 'param:boxes.hero.d', 'more-settings:box']);
  const more = box.items.at(-1)!;
  assert.deepEqual(more.kind === 'flyout' && more.items.map(({ id }) => id), ['param:boxes.hero.e', 'param:boxes.hero.f', 'param:boxes.hero.tint']);
  assert.deepEqual(marked.items.map(({ id }) => id), ['param:boxes.hero.gap']);
  // Docked in the Inspector, the bar holds none of them.
  assert.deepEqual(cropBar({ ...crop }).groups.map(({ id }) => id), ['zoom', 'crop', 'photo', 'caption', 'done']);
  roundTrips(bar);
});

const text = {
  field: 'heading', label: 'Heading', revision: 1, formatting: true, ready: true, disabled: false, finishing: false, flushing: false, saveKey: '↩' as const,
};

test('the text bar shows the title, the marks of inline Markdown, Discard and Done', () => {
  const bar = textBar({ ...text, marks: { bold: true } });
  assert.deepEqual(bar.owner, { kind: 'text', id: 'heading' });
  assert.deepEqual(shape(bar), [['title', ['title']], ['format', ['bold', 'italic', 'strike']], ['actions', ['discard', 'done']]]);
  assert.deepEqual(['bold', 'italic', 'strike'].map((id) => { const mark = item(bar, id); return mark.kind === 'toggle' && [mark.active, mark.enabled]; }),
    [[true, true], [false, true], [false, true]]);
  assert.deepEqual(['bold', 'italic', 'strike'].map((id) => (item(bar, id) as { hint?: string }).hint), ['Bold (⌘B)', 'Italic (⌘I)', 'Strikethrough (⇧⌘X)']);
  assert.equal((item(bar, 'done') as { shortcut?: string }).shortcut, '↩');
  roundTrips(bar);
  for (const marks of [{}, { bold: true, italic: true, strike: true }]) roundTrips(textBar({ ...text, marks }));
});

test('the text bar has no marks for plain text, turns them off until the frame is ready and while editing is blocked, and waits on a save', () => {
  assert.deepEqual(textBar({ ...text, formatting: false }).groups.map(({ id }) => id), ['title', 'actions']);
  for (const state of [{ ready: false }, { disabled: true }]) {
    assert.deepEqual(['bold', 'italic', 'strike'].map((id) => item(textBar({ ...text, ...state }), id).enabled), [false, false, false]);
  }
  const saving = textBar({ ...text, finishing: true, disabled: true, saveKey: '⌘↩' });
  assert.deepEqual([item(saving, 'discard').enabled, item(saving, 'done').enabled, (item(saving, 'done') as { shortcut?: string }).shortcut], [false, false, '⌘↩']);
  assert.equal(item(textBar({ ...text, flushing: true }), 'done').enabled, false);
  assert.equal(item(textBar({ ...text, flushing: true }), 'discard').enabled, true);
  // A caption's bar says where else it is placed.
  const caption = textBar({ ...text, elsewhere: 'Also in 2 other places' });
  assert.deepEqual(caption.groups[0].items.map(({ id }) => id), ['title', 'elsewhere']);
  assert.equal((item(caption, 'title') as { tone?: string }).tone, 'title');
});

const element = { element: 'route', subject: 'Route', revision: 7, inspectorHosted: false, disabled: false, flushing: false };

test('the element bar shows its title, every control it has (not four), and Done', () => {
  for (const count of [0, 3, 6]) {
    const nodes = compactSix.slice(0, count);
    const bar = elementBar({ ...element, nodes });
    assert.deepEqual(bar.owner, { kind: 'element', id: 'route' });
    assert.deepEqual(shape(bar), [['title', ['title']], ...count ? [['fields', nodes.map(({ target }) => 'param:' + fieldPath(target))] as const] : [], ['done', ['done']]]);
    assert.equal((item(bar, 'done') as { shortcut?: string }).shortcut, '⌘↩');
    roundTrips(bar);
  }
});

test('the element bar keeps only the lists beside a docked Inspector, titles template groups, and turns off with its editor', () => {
  const group: InspectorNode = { kind: 'group', label: 'Track', children: [flag('smooth'), list('points')] };
  const nodes = [flag('a'), list('stops'), group, number('b')];
  assert.deepEqual(ids(elementBar({ ...element, nodes, inspectorHosted: true })),
    ['title', 'param:boxes.hero.stops', 'group:1:Track', 'param:boxes.hero.smooth', 'param:boxes.hero.points', 'done']);
  assert.deepEqual(ids(elementBar({ ...element, nodes, inspectorHosted: false })),
    ['title', 'param:boxes.hero.a', 'param:boxes.hero.stops', 'group:2:Track', 'param:boxes.hero.smooth', 'param:boxes.hero.points', 'param:boxes.hero.b', 'done']);
  const stopped = elementBar({ ...element, nodes, disabled: true, flushing: true, status: { message: 'Route changed. Reopen the editor to continue.', error: true } });
  assert.deepEqual(stopped.groups.map(({ id }) => id), ['status', 'title', 'fields', 'done']);
  assert.deepEqual(stopped.groups.find(({ id }) => id === 'fields')!.items.filter(({ kind }) => kind === 'parameter').map(({ enabled }) => enabled), [false, false, false, false, false]);
  assert.equal(item(stopped, 'done').enabled, false);
  assert.equal((item(stopped, 'status') as { tone?: string }).tone, 'error');
  assert.equal((item(elementBar({ ...element, nodes, status: { message: '1 editor warnings: x', error: false } }), 'status') as { tone?: string }).tone, undefined);
  roundTrips(stopped);
});

const popover = { id: 'boxes.story.size', revision: 2, blocked: false };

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
    assert.equal((item(bar, 'done') as { shortcut?: string }).shortcut, '↩');
    roundTrips(bar);
  }
});

test('the popover bar puts what does not fit a row under More settings in full, groups with their titles, and nothing inline for a node of lists', () => {
  const group: InspectorNode = { kind: 'group', label: 'Margins', description: 'Around the text', children: [number('top'), number('bottom')] };
  const bar = popoverBar({ ...popover, nodes: [group, color('tint'), list('rows'), flag('a')] });
  assert.deepEqual(shape(bar), [['settings', ['param:boxes.hero.a', 'more-settings:settings']], ['done', ['done']]]);
  const more = item(bar, 'more-settings:settings');
  assert.deepEqual(more.kind === 'flyout' && more.items.map(({ id }) => id),
    ['group:0:Margins', 'param:boxes.hero.top', 'param:boxes.hero.bottom', 'param:boxes.hero.tint', 'param:boxes.hero.rows']);
  assert.deepEqual(shape(popoverBar({ ...popover, nodes: [color('tint'), list('rows')] })), [['settings', ['more-settings:settings']], ['done', ['done']]]);
});

test('the popover bar turns its controls off while blocked, keeps Done, and offers actions and the box\'s own part otherwise', () => {
  const source = textSourceMenu({ name: 'Story', flow: { part: 1, parts: 2 }, assigned: true, readable: true, present: true, linked: false, quickLook: true,
    others: [{ id: 'notes', title: 'Notes' }] });
  const act = { kind: 'button' as const, id: 'adjust-crop', label: 'Adjust Crop', enabled: true };
  const open = popoverBar({ ...popover, nodes: compactSix.slice(0, 2), content: [source], actions: [act] });
  assert.deepEqual(shape(open), [['content', ['text-source']], ['settings', ['param:boxes.hero.a', 'param:boxes.hero.b']], ['done', ['done']], ['actions', ['adjust-crop']]]);
  const blocked = popoverBar({ ...popover, blocked: true, nodes: compactSix.slice(0, 6), content: [source], actions: [act] });
  assert.deepEqual(shape(blocked).map(([id]) => id), ['content', 'settings', 'done']);
  assert.deepEqual(blocked.groups.flatMap(({ items }) => items).map(({ id, enabled }) => [id, enabled]),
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
  assert.equal(menu(true, { flow: { part: 2, parts: 3 } }).label, 'Story 2/3');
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

function actionable(): EditBar {
  const bar = cropBar({ ...crop, settings: [{ id: 'box', nodes: [number('gap'), flag('shadow'), ...compactSix.slice(0, 3), color('tint')] }] });
  const [zoom, ...rest] = bar.groups;
  const photo = bar.groups.find(({ id }) => id === 'photo')!;
  // A segmented control, a toggle and a disabled button: not in the crop bar, but part of the vocabulary.
  return { ...bar, groups: [zoom, ...rest, { id: 'extra', items: [
    { kind: 'segmented', id: 'mode', label: 'Mode', enabled: true, value: 'a', options: [{ id: 'a', label: 'A', enabled: true }, { id: 'b', label: 'B', enabled: false }] },
    { kind: 'toggle', id: 'on', label: 'On', enabled: true, active: false },
    { kind: 'button', id: 'off', label: 'Off', enabled: false },
  ] }, { ...photo, id: 'photo-again', items: [] }] };
}
const act = (bar: EditBar, itemId: string, value?: unknown, change: Partial<EditBarAction> = {}): EditBarAction =>
  ({ owner: bar.owner, revision: bar.revision, itemId, ...(value === undefined ? {} : { value }), ...change });

test('an action for another owner or an earlier revision of the bar is rejected, whatever it names', () => {
  const bar = actionable();
  assert.deepEqual(resolveEditBarAction(bar, act(bar, 'reset-crop', undefined, { revision: 2 })), { ok: false, reason: 'stale' });
  assert.deepEqual(resolveEditBarAction(bar, act(bar, 'reset-crop', undefined, { revision: 4 })), { ok: false, reason: 'stale' });
  assert.deepEqual(resolveEditBarAction(bar, act(bar, 'reset-crop', undefined, { owner: { kind: 'crop', id: 'other' } })), { ok: false, reason: 'owner' });
  assert.deepEqual(resolveEditBarAction(bar, act(bar, 'reset-crop', undefined, { owner: { kind: 'text', id: 'hero' } })), { ok: false, reason: 'owner' });
  // The owner is checked before the revision.
  assert.deepEqual(resolveEditBarAction(bar, act(bar, 'reset-crop', undefined, { owner: { kind: 'crop', id: 'other' }, revision: 1 })), { ok: false, reason: 'owner' });
});

test('an action names a control the bar has and that is on, with a value it takes', () => {
  const bar = actionable();
  const reason = (action: EditBarAction) => { const result = resolveEditBarAction(bar, action); return result.ok ? 'ok' : result.reason; };
  assert.equal(reason(act(bar, 'nothing')), 'unknown-item');
  assert.equal(reason(act(bar, 'zoom-value')), 'unknown-item');
  assert.equal(reason(act(bar, 'more-settings:box')), 'unknown-item');
  assert.equal(reason(act(bar, 'off')), 'disabled');
  assert.equal(reason(act(bar, 'mode', 'b')), 'disabled');
  assert.equal(reason(act(bar, 'mode', 'c')), 'invalid-value');
  assert.equal(reason(act(bar, 'mode', 'a')), 'ok');
  assert.equal(reason(act(bar, 'reset-crop', 1)), 'invalid-value');
  assert.equal(reason(act(bar, 'on', 'yes')), 'invalid-value');
  assert.equal(reason(act(bar, 'zoom', 99)), 'invalid-value');
  assert.equal(reason(act(bar, 'zoom', -1)), 'invalid-value');
  assert.equal(reason(act(bar, 'zoom', Number.NaN)), 'invalid-value');
  assert.equal(reason(act(bar, 'zoom', '1')), 'invalid-value');
  assert.equal(reason(act(bar, 'photo-actions', 'nothing')), 'invalid-value');
  assert.equal(reason(act(bar, 'photo-actions')), 'invalid-value');
  assert.equal(reason(act(bar, 'param:boxes.hero.gap', 'wide')), 'invalid-value');
  assert.equal(reason(act(bar, 'param:boxes.hero.gap', 9)), 'invalid-value');
  assert.equal(reason(act(bar, 'param:boxes.hero.tint', '#xyz')), 'invalid-value');
  assert.equal(reason(act(bar, 'param:boxes.hero.tint', '#102030')), 'ok');
  // A disabled parameter takes no action, before its value is looked at.
  const off = popoverBar({ ...popover, blocked: true, nodes: [flag('a')] });
  assert.deepEqual(resolveEditBarAction(off, act(off, 'param:boxes.hero.a', true)), { ok: false, reason: 'disabled' });
});

test('a command resolves to its item and value, and a parameter to the address of its field', () => {
  const bar = actionable();
  const reset = resolveEditBarAction(bar, act(bar, 'reset-crop'));
  assert.ok(reset.ok && 'itemId' in reset);
  assert.deepEqual(reset.ok && 'itemId' in reset && [reset.itemId, reset.item.kind, reset.value], ['reset-crop', 'button', undefined]);
  const slid = resolveEditBarAction(bar, act(bar, 'zoom', 1.5));
  assert.deepEqual(slid.ok && 'itemId' in slid && [slid.itemId, slid.value], ['zoom', 1.5]);
  const turned = resolveEditBarAction(bar, act(bar, 'photo-actions', 'rotate-left'));
  assert.deepEqual(turned.ok && 'itemId' in turned && [turned.itemId, turned.value], ['photo-actions', 'rotate-left']);
  // A toggle without a value flips.
  const flipped = resolveEditBarAction(bar, act(bar, 'on'));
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
  // The same split is what the row draws: CompactRow gives its draw callback the inline items, then the overflow.
  const drawn: [boolean, number[]][] = [];
  renderToStaticMarkup(createElement(CompactRow<number>, { items: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10], fits, draw: (items, inline) => { drawn.push([inline, items]); return null; } }));
  assert.deepEqual(drawn, [[true, [2, 4, 6, 8]], [false, [1, 3, 5, 7, 9, 10]]]);
});

// The sample templates, loaded from their source as the app does: the real declarations, not a copy of them.
const stubs = resolve('.build/edit-bar-samples');
async function sample(name: 'starter' | 'calendar') {
  await mkdir(stubs, { recursive: true });
  await writeFile(resolve(stubs, 'shim.ts'), `import { runtime } from ${JSON.stringify(resolve('src/template.tsx'))};\nexport const { defineTemplate, spreadFor, p, mm, pt, inch, printFormat, Spread, Page, PhotoBox, MarkdownBox, Element, asset, file, geometry, box, issue, capabilities, RenderedImage, FormattedText, plainText, Choice, fonts, memoize } = runtime;\n`);
  await writeFile(resolve(stubs, 'maplibre.ts'), 'export default { DemSource: class { manager = {}; } }; export const drawMapSvg = () => ({}); export const projector = () => ({});\n');
  const outfile = resolve(stubs, name + '.mjs');
  await build({
    entryPoints: [resolve('sample', name, 'template/index.tsx')], outfile, bundle: true, platform: 'node', format: 'esm', logLevel: 'error', packages: 'external', jsx: 'automatic',
    alias: { imageflow: resolve(stubs, 'shim.ts'), 'maplibre-svg': resolve(stubs, 'maplibre.ts'), 'maplibre-contour': resolve(stubs, 'maplibre.ts') },
    loader: { '.woff2': 'empty', '.woff': 'empty', '.ttf': 'empty', '.png': 'empty', '.jpg': 'empty', '.svg': 'empty' },
    // Style sheets are for the browser; a package's own (maplibre-gl) is not installed here.
    plugins: [{ name: 'css', setup: (setup) => { setup.onResolve({ filter: /\.css$/ }, () => ({ path: 'empty.css', namespace: 'empty' })); setup.onLoad({ filter: /.*/, namespace: 'empty' }, () => ({ contents: '', loader: 'css' })); } }],
  });
  // As the render frame reads it: the declaration parsed, a format chosen, and the declarations the editor gets.
  const declared = templateSchema.parse((await import(pathToFileURL(outfile).href)).default);
  const project = projectSchema.parse(JSON.parse(await readFile(resolve('sample', name, 'project.json'), 'utf8')));
  const info = templateInfo(chooseFormat(declared, project.format)) as TemplateInfo;
  return { info, project };
}

for (const name of ['starter', 'calendar'] as const) {
  test('the ' + name + ' sample\'s settings rows pick what CompactRow picks, for every box and element of every sheet', async () => {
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
            // What CompactRow draws inline and in More settings, as the bars call it.
            const drawn: InspectorNode[][] = [];
            renderToStaticMarkup(createElement(Fragment, null, createElement(CompactRow<InspectorNode>, { items: nodes, fits: (node) => node.kind === 'field' && node.compact,
              draw: (items) => { drawn.push(items); return null; } })));
            const [inline, flyout] = drawn;
            const row = settingsRow('row', nodes);
            const chosen = row.flatMap((entry) => entry.kind === 'parameter' ? [entry.field] : []);
            assert.deepEqual(chosen, fieldsOf(inline), name + ' ' + sheet.id + ' ' + owner.id + ' ' + section.id);
            assert.deepEqual(chosen.map(({ target }) => fieldPath(target)), nodes.filter((node): node is FieldNode => node.kind === 'field' && node.compact).slice(0, 4).map(({ target }) => fieldPath(target)));
            const more = row.find((entry) => entry.kind === 'flyout');
            // Everything the row does not draw inline is under More settings, in full, and nothing is lost or repeated.
            assert.deepEqual(more?.kind === 'flyout' ? more.items.flatMap((entry) => entry.kind === 'parameter' ? [entry.field] : []) : [],
              fieldsOf(flyout ?? []));
            assert.equal(!!more, nodes.length > chosen.length);
            shown += chosen.length;
            if (more) overflowing++;
            // A popover bar and a crop bar built from the same nodes carry the same items.
            const bar = popoverBar({ id: 'x', revision: 0, blocked: false, nodes });
            assert.deepEqual(bar.groups.find(({ id }) => id === 'settings')?.items ?? [], settingsRow('settings', nodes));
            assert.deepEqual(cropBar({ ...crop, settings: [{ id: 'row', nodes }] }).groups.find(({ id }) => id === 'settings:row')?.items ?? [], row);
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
