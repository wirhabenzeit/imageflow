import assert from 'node:assert/strict';
import { test } from 'node:test';
import { commandItems, createHostWindow, createPageMenus } from '../mac/web/page-menus';

/** A channel whose app answers a menu with the entry of that label. */
function app(choose?: string) {
  const asked: { kind: string; params: any }[] = [];
  const find = (items: any[]): any => items.flatMap((item) => item.submenu ?? [item]).find((item) => item.label === choose);
  const request = async (kind: string, params: any) => { asked.push({ kind, params }); return kind === 'showMenu' ? { id: find(params.items)?.id } : { ok: true }; };
  return { asked, menus: createPageMenus({ request } as any) };
}

test('a popup menu keeps its entries, and says which was chosen', async () => {
  const { asked, menus } = app('Second');
  const items = [{ type: 'separator' as const }, { id: 'a', label: 'First', enabled: false, checked: true, toolTip: 'Why', shortcut: 'Backspace' },
    { type: 'separator' as const }, { type: 'separator' as const }, { label: 'More', submenu: [{ id: 'b', label: 'Second' }] }, { type: 'separator' as const }];
  assert.equal(await menus.popupMenu(items, { x: 3, y: 4 }), 'b');
  assert.deepEqual(asked[0].params, { x: 3, y: 4, items: [{ id: 'a', label: 'First', enabled: false, checked: true, toolTip: 'Why', shortcut: 'Backspace' }, {},
    { label: 'More', enabled: true, submenu: [{ id: 'b', label: 'Second', enabled: true }] }] });
  assert.equal(await app().menus.popupMenu(items), null);
  assert.equal(await createPageMenus({ request: async () => { throw new Error('closed'); } } as any).popupMenu(items), null);
});

test('a context menu says what its commands do, and leaves out what the app cannot do for the page', async () => {
  const { items, results } = commandItems(['box-replace-photo', { type: 'separator' }, { command: 'box-reset-crop', enabled: false }, 'box-rotate-left',
    { type: 'separator' }, 'asset-preview', 'box-show-assets', 'book-check', { type: 'separator' }, 'box-remove-photo']);
  assert.deepEqual(items, [{ label: 'Reset Crop', enabled: false, id: '0' }, { label: 'Rotate Left', enabled: true, id: '1' }, {}, { label: 'Remove Photo', enabled: true, id: '2' }]);
  assert.deepEqual(results.map(({ command }) => command), ['box-reset-crop', 'box-rotate-left', 'box-remove-photo']);
  const layouts = { command: 'change-layout' as const, items: [{ command: 'change-layout' as const, value: 'one', label: 'One', checked: true }, { command: 'change-layout' as const, value: 'two', label: 'Two' }] };
  assert.deepEqual(await app('Two').menus.showContextMenu([layouts]), { command: 'change-layout', value: 'two' });
  assert.equal(await app().menus.showContextMenu([layouts]), null);
  // Nothing to choose from is no menu.
  const { asked, menus } = app();
  assert.equal(await menus.showContextMenu(['book-check', { type: 'separator' }]), null);
  assert.equal(asked.length, 0);
});

test('a window that edits the book itself also takes files for a box, and what is done with a text', async () => {
  const labels = commandItems(['box-replace-photo', 'box-edit-text', 'box-replace-text', 'asset-preview', 'box-show-assets'], undefined, true).items.map(({ label }) => label);
  assert.equal(labels.length, 5);
  const asked: [string, any][] = [];
  const window = createHostWindow({ request: async (kind: string, params: any) => { asked.push([kind, params]); return params.id === 'gone' ? { error: 'No such text.' } : { ok: true }; } } as any);
  assert.deepEqual(await window.showMarkdown({ id: 't1' }), { value: undefined });
  assert.deepEqual(await window.sourceAction({ action: 'reveal', key: 'markdown:gone' }), { error: 'No such text.' });
  assert.ok('error' in await window.sourceAction({ action: 'remove', key: 'markdown:t1' }));
  window.hostWindow.quickLook({ kind: 'text', id: 't1' });
  window.hostWindow.show({ kind: 'photo', id: 'p1' }, 'show-photos');
  window.hostWindow.chooseFiles('text', { spread: 's', box: 'b', page: 'right' });
  window.hostWindow.chooseLayout('s', 'grid', 'left');
  window.hostWindow.chooseLayout('s', 'opener');
  assert.deepEqual(asked, [['sourceAction', { action: 'edit', kind: 'text', id: 't1' }], ['sourceAction', { action: 'reveal', kind: 'text', id: 'gone' }],
    ['sourceAction', { action: 'quick-look', kind: 'text', id: 't1' }], ['sourceAction', { action: 'show-photos', kind: 'photo', id: 'p1' }], ['chooseFiles', { kind: 'text', spread: 's', box: 'b', page: 'right' }],
    ['chooseLayout', { spread: 's', layout: 'grid', page: 'left' }], ['chooseLayout', { spread: 's', layout: 'opener' }]]);
});

test('a command for a spread goes to the window', async () => {
  const { asked, menus } = app();
  await menus.spreadCommand('swap-pages', 's1');
  assert.deepEqual(asked, [{ kind: 'spreadCommand', params: { command: 'swap-pages', spread: 's1' } }]);
});
