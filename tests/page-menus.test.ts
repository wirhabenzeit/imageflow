import assert from 'node:assert/strict';
import { test } from 'node:test';
import { emptyMenuState } from '../src/commands';
import { commandItems, createHostWindow, createPageMenus } from '../mac/web/page-menus';

/** A channel whose app answers a menu with the entry of that label. */
function app(choose?: string) {
  const asked: { kind: string; params: any }[] = [];
  const find = (items: any[]): any => items.flatMap((item) => item.submenu ?? [item]).find((item) => item.label === choose);
  const request = async (kind: string, params: any) => { asked.push({ kind, params }); return kind === 'showMenu' ? { id: find(params.items)?.id } : { ok: true }; };
  return { asked, menus: createPageMenus({ request } as any) };
}

test('a context menu says what its commands do, and leaves out what the app cannot do for the page', async () => {
  const { items, results } = commandItems([{ type: 'separator' }, { command: 'box-reset-crop', enabled: false }, 'box-rotate-left',
    { type: 'separator' }, 'book-check', { type: 'separator' }, 'box-remove-photo']);
  assert.deepEqual(items, [{ label: 'Reset Crop', enabled: false, id: '0' }, { label: 'Rotate Left', enabled: true, id: '1' }, {}, { label: 'Remove Photo', enabled: true, id: '2' }]);
  assert.deepEqual(results.map(({ command }) => command), ['box-reset-crop', 'box-rotate-left', 'box-remove-photo']);
  const layouts = { command: 'change-layout' as const, items: [{ command: 'change-layout' as const, value: 'one', label: 'One', checked: true }, { command: 'change-layout' as const, value: 'two', label: 'Two' }] };
  assert.deepEqual(await app('Two').menus.showContextMenu([layouts]), { command: 'change-layout', value: 'two' });
  assert.equal(await app().menus.showContextMenu([layouts]), null);
  assert.equal(await createPageMenus({ request: async () => { throw new Error('closed'); } } as any).showContextMenu([layouts]), null);
  const sheet = app('Two');
  await sheet.menus.showContextMenu([layouts, 'delete-spread'], { ...emptyMenuState, writable: true });
  assert.equal(sheet.asked[0].params.sheet, true, 'the app adds to the menu of a sheet');
  // Nothing to choose from is no menu.
  const { asked, menus } = app();
  assert.equal(await menus.showContextMenu(['book-check', { type: 'separator' }]), null);
  assert.equal(asked.length, 0);
});

test('the window takes files for a box, and what is done with a text', async () => {
  const labels = commandItems(['box-replace-photo', 'box-edit-text', 'box-replace-text', 'asset-preview', 'box-show-assets']).items.map(({ label }) => label);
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
