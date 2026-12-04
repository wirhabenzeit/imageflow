import assert from 'node:assert/strict';
import { test } from 'node:test';
import { commandRegistry, commandState, emptyMenuState, photoGroupRadios, photoGroupRests } from '../src/commands';
import type { BookMenuState } from '../src/desktop';

const book: BookMenuState = { ...emptyMenuState, document: true, writable: true,
  history: { undo: 'Move photo' }, canExport: true,
  enabled: { 'add-spread': true, 'duplicate-spread': true, 'delete-spread': true, 'move-spread-up': false, 'move-spread-down': true } };

test('document commands are unavailable without a document', () => {
  for (const id of Object.keys(commandRegistry) as (keyof typeof commandRegistry)[]) {
    if (/^(recent-|template-|issue-copy$)/.test(id)) continue;
    assert.equal(commandState(id, emptyMenuState).enabled, false, id);
  }
});
test('menus and toolbar share history labels and export restrictions', () => {
  assert.equal(commandState('undo', book).label, 'Undo Move photo');
  assert.equal(commandState('undo', book).enabled, true);
  assert.equal(commandState('redo', book).enabled, false);
  assert.equal(commandState('export', book).enabled, true);
  assert.equal('print' in commandRegistry, false, 'PDF export is the only export command');
  assert.equal(commandState('export', { ...book, canExport: false }).enabled, false);
  assert.equal(commandState('export', { ...book, busy: true }).enabled, false);
});
test('after a sync pull ended the history, Undo says why it is unavailable (LOG-089)', () => {
  const pulled = commandState('undo', { ...book, history: { reset: 'sync-pull' } });
  assert.deepEqual([pulled.label, pulled.enabled], ['Can’t Undo After Sync', false]);
  assert.equal(commandState('undo', { ...book, history: { reset: 'outside-change' } }).label, 'Undo');
});
test('typing, busy and read-only states protect spread operations', () => {
  for (const patch of [{ editing: true }, { busy: true }, { writable: false }]) {
    for (const id of ['delete-spread', 'duplicate-spread', 'add-spread'] as const) assert.equal(commandState(id, { ...book, ...patch }).enabled, false);
  }
  assert.equal(commandState('move-spread-up', book).enabled, false);
  assert.equal(commandState('move-spread-down', book).enabled, true);
  assert.equal(commandState('grid-columns', book).enabled, false);
  assert.equal(commandState('grid-columns', { ...book, layout: { mode: 'grid', columns: 2 } }).enabled, true);
});


test('Swap Pages requires one eligible page pair and protects editing states', () => {
  const pair = { ...book, canSwapPages: true };
  assert.equal(commandState('swap-pages', pair).enabled, true);
  for (const patch of [{ canSwapPages: false }, { selectionCount: 2 }, { editing: true }, { busy: true }, { writable: false }]) {
    assert.equal(commandState('swap-pages', { ...pair, ...patch }).enabled, false);
  }
});

test('View shows each provider\'s marks as checkboxes that follow the book\'s view and the properties\' defaults', () => {
  assert.equal(commandState('photos-show-lightroom-rating', book).label, 'Show Stars');
  assert.equal(commandState('photos-show-lightroom-flag', book).label, 'Show Flags');
  assert.equal(commandState('photos-show-lightroom-color', book).label, 'Show Color Labels');
  assert.equal(commandState('photos-show-photos-favorite', book).label, 'Show Favorites');
  assert.equal(commandState('photos-show-lightroom-rating', book).checked, true);
  assert.equal(commandState('photos-show-lightroom-color', book).checked, false);
  const view = { sort: 'capture', group: 'none', gapMinutes: 120, showTime: false, showSource: true, textSort: 'import', sourceProps: { 'lightroom:rating': false, 'lightroom:color': true } } as const;
  assert.equal(commandState('photos-show-lightroom-rating', { ...book, photoView: view }).checked, false);
  assert.equal(commandState('photos-show-lightroom-color', { ...book, photoView: view }).checked, true);
  assert.equal(commandState('photos-show-photos-favorite', { ...book, photoView: view }).checked, true);
  assert.equal(commandState('photos-show-photos-favorite', { ...book, busy: true }).enabled, false);
});

test('Presentation follows the toolbar: unavailable while an editor or Quick Look is open', () => {
  for (const id of ['presentation', 'presentation-start'] as const) {
    assert.equal(commandState(id, book).enabled, true);
    assert.equal(commandState(id, { ...book, canPresent: false }).enabled, false);
  }
});
test('Zoom to Fit has ⌘9 beside Actual Size on ⌘0, and is unavailable while the canvas fits', () => {
  assert.equal(commandState('zoom-fit', book).accelerator, 'CmdOrCtrl+9');
  assert.equal(commandState('zoom-actual', book).accelerator, 'CmdOrCtrl+0');
  assert.equal(commandState('zoom-fit', book).enabled, false);
  assert.equal(commandState('zoom-fit', { ...book, zoom: 1 }).enabled, false);
  assert.equal(commandState('zoom-fit', { ...book, zoom: 1.2 }).enabled, true);
  assert.equal(commandState('zoom-actual', { ...book, zoom: 1 }).enabled, true);
});
test('Move to Start and Move to End follow Move Up and Move Down', () => {
  assert.equal(commandState('move-spread-start', book).enabled, false);
  assert.equal(commandState('move-spread-end', book).enabled, true);
  assert.equal(commandState('move-spread-end', { ...book, editing: true }).enabled, false);
});
test('from a book’s other windows only the commands that make sense there are available', () => {
  const open = { ...book, zoom: 1.2, sidebar: true, canProof: true };
  const bookOnly = ['sidebar', 'inspector', 'sources', 'layout-vertical', 'layout-grid', 'guides', 'zoom-in', 'zoom-out', 'zoom-actual', 'zoom-fit',
    'import', 'import-lightroom', 'import-photos', 'copy-assets', 'save-copy', 'rename-book', 'move-book', 'revert-opened', 'reload', 'book-check',
    'presentation', 'presentation-start', 'export', 'export-proof'] as const;
  for (const id of bookOnly) {
    assert.equal(commandState(id, open).enabled, true, id);
    for (const window of ['assets', 'other'] as const) assert.equal(commandState(id, { ...open, window }).enabled, false, id + ' from ' + window);
  }
  for (const id of ['reveal-book', 'manage-sources'] as const) {
    for (const window of ['assets', 'other'] as const) assert.equal(commandState(id, { ...open, window }).enabled, true, id + ' from ' + window);
  }
  // The Assets window has the book's history and its own view of the photos; a Markdown editor and a presentation have neither.
  for (const id of ['undo', 'photos-sort-name', 'photos-show-time', 'photos-show-lightroom-rating'] as const) {
    assert.equal(commandState(id, { ...open, window: 'assets' }).enabled, true, id);
    assert.equal(commandState(id, { ...open, window: 'other' }).enabled, false, id);
  }
});

test('Group Photos checks exactly the items that say how the photos are grouped', () => {
  const view = { sort: 'capture', group: 'none', gapMinutes: 120, showTime: false, showSource: true } as NonNullable<BookMenuState['photoView']>;
  // Each radio group has exactly one item checked: one of its commands, or its hidden item when none applies.
  const checked = (photoView: typeof view) => (Object.keys(photoGroupRadios) as (keyof typeof photoGroupRadios)[]).flatMap((rest) => {
    const state = { ...book, photoView };
    const items = [...photoGroupRadios[rest].filter((id) => commandState(id, state).checked), ...(photoGroupRests(rest, state) ? [rest] : [])];
    assert.equal(items.length, 1, rest);
    return items;
  });
  assert.deepEqual(checked(view), ['photos-group-none', 'photos-gap-rest']);
  assert.deepEqual(checked({ ...view, group: 'day' }), ['photos-group-day', 'photos-gap-rest']);
  assert.deepEqual(checked({ ...view, group: 'gap' }), ['photos-group-rest', 'photos-gap-120']);
  // A custom gap is none of the presets.
  assert.deepEqual(checked({ ...view, group: 'gap', gapMinutes: 45 }), ['photos-group-rest', 'photos-gap-rest']);
});
test('the canvas menu names importing a photo file apart from choosing one of the book’s photos', () => {
  assert.equal(commandState('box-replace-photo', book).label, 'Choose Photo File…');
  assert.equal(commandState('box-replace-text', book).label, 'Choose Markdown File…');
});
