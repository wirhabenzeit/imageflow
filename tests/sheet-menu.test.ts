// The menu of the sheet the native app's page shows (mac/web/sheet/sheetMenu.ts): the window's own commands for the
// spread, the layouts its place in the book offers, and nothing of the cover, whose menu is the canvas's own. The
// items are read as the app reads them (commandItems of page-menus.ts), labels and checkmarks included.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import type { ContextMenuItem } from '../src/commands';
import type { TemplateInfo } from '../src/template-info';
import type { AppAsks } from '../src/page-protocol';
import { mm, pageSequence, printFormat } from '../src/format';
import { layoutFootprint } from '../src/layouts';
import { coverInstance, type SpreadState } from '../src/project';
import { commandItems } from '../mac/web/page-menus';
import { sheetCommands, sheetMenuItems, takeSheetMenu } from '../mac/web/sheet/sheetMenu';
import type { SheetHost } from '../mac/web/sheet/host';

const format = printFormat({ label: 'Book', trim: { width: mm(200), height: mm(200) }, bleed: mm(3), safe: mm(5),
  ends: 'single-pages', pageCount: { min: 4, max: 100, step: 2 } });
const template: TemplateInfo = {
  version: '1', parameters: {},
  spreads: {
    full: { label: 'Full spread', span: 'spread', parameters: {}, boxes: {}, elements: {} },
    photo: { label: 'Photo page', span: 'page', parameters: {}, boxes: {}, elements: {} },
    text: { label: 'Text page', span: 'page', parameters: {}, boxes: {}, elements: {} },
  },
  format, formatId: 'default', formats: {},
};
const spreads: SpreadState[] = [
  { id: 'first', definition: 'photo', params: {}, boxes: {}, elements: {} },
  { id: 'middle', definition: 'full', params: {}, boxes: {}, elements: {} },
  { id: 'last', definition: 'text', params: {}, boxes: {}, elements: {} },
];
const book = { spreads, template, sequence: pageSequence(spreads.map((spread) => layoutFootprint(spread, template.spreads)), format) };

/** The menu as the app shows it: the page's items with their words, as `showContextMenu` hands them over. */
const shown = (items: ContextMenuItem[], state: ReturnType<typeof sheetCommands>) => commandItems(items, state).items;
type Shown = AppAsks['showMenu']['params']['items'];
/** An entry's word, a group's with its choices, and a separator as a dash; a group holds titles again. */
type Title = string | Title[];
const titles = (items: Shown): Title[] => items.map((item) =>
  Object.keys(item).length === 0 ? '—' : item.submenu ? [item.label ?? '', ...titles(item.submenu)] : item.label ?? '');

const menuOf = (sheet: SpreadState, side?: 'left' | 'right') => {
  const state = sheetCommands(book, sheet);
  return { state, menu: sheetMenuItems(template, sheet.id, sheet, book.spreads.findIndex(({ id }) => id === sheet.id),
    book.spreads.length, state, side) };
};

test('the sheet\'s menu carries the spread commands and its layouts', () => {
  const { state, menu } = menuOf(spreads[1]);
  assert.ok(menu);
  assert.deepEqual(titles(shown(menu.items, state)), ['New Spread', 'Duplicate Spread', '—', 'Move Up', 'Move Down',
    'Move to Start', 'Move to End', '—', ['Change Layout', 'Full spread', 'Photo page', 'Text page'], '—', 'Delete Spread']);
  // The layout the sheet has is the one checked, and each choice names the page it would be for.
  const group = shown(menu.items, state).find((item) => item.submenu);
  assert.ok(group?.submenu?.some((item) => item.checked === true));
  assert.deepEqual(menu.layouts, [{ value: 'full' }, { value: 'photo', page: 'left' }, { value: 'text', page: 'left' }]);
  assert.ok(state['delete-spread'] && state['duplicate-spread']);
  // The opening page is a single right page, so nothing moves the middle spread over it.
  assert.equal(state['move-spread-up'], false);
});

test('the first spread cannot move up, and its layouts are for the page it prints', () => {
  const { state, menu } = menuOf(spreads[0], 'right');
  assert.ok(menu);
  assert.equal(state['move-spread-up'], false);
  // The first page of a book is a right page: a layout for it needs no page named, the sheet has only that one.
  assert.deepEqual(menu.layouts, [{ value: 'photo' }, { value: 'text' }]);
  // A single layout to choose from is no choice: the menu leaves the group out.
  const one: TemplateInfo = { ...template, spreads: { photo: template.spreads.photo } };
  const stateOf = sheetCommands({ ...book, template: one }, spreads[1]);
  const single = sheetMenuItems(one, spreads[1].id, spreads[1], 1, 3, stateOf);
  assert.ok(single);
  assert.ok(!titles(shown(single.items, stateOf)).some((title) => title instanceof Array && title[0] === 'Change Layout'));
});

test('the cover has no menu of the page; its commands are the canvas\'s own', () => {
  const cover = { ...spreads[1], id: coverInstance };
  const state = sheetCommands(book, cover, { isCover: true });
  assert.equal(sheetMenuItems(template, coverInstance, cover, 1, 3, state), undefined);
  assert.equal(state['delete-spread'], false);
  assert.equal(state['add-spread'], false);
  // An open editor has the keys: nothing happens to its spread meanwhile.
  assert.ok(!Object.values(sheetCommands(book, spreads[1], { isEditing: true })).some(Boolean));
});

test('what the menu\'s answer does: the window carries out the command, or switches the layout', () => {
  const done: string[] = [];
  const host = {
    hostWindow: { chooseLayout: (spread: string, layout: string, page?: string) => void done.push('layout ' + spread + ' ' + layout + ' ' + (page ?? '')) },
    spreadCommand: async (command: string, spread: string) => { done.push(command + ' ' + spread); },
  } as unknown as SheetHost;
  takeSheetMenu(host, 'middle', [{ value: 'photo', page: 'right' }], { command: 'change-layout', value: 'photo' });
  takeSheetMenu(host, 'middle', [], { command: 'delete-spread' });
  takeSheetMenu(host, 'middle', [{ value: 'photo', page: 'right' }], { command: 'change-layout', value: 'gone' });
  takeSheetMenu(host, 'middle', [], null);
  assert.deepEqual(done, ['layout middle photo right', 'delete-spread middle']);
});
