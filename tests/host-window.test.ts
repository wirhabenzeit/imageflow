// What the page of the sheet leaves to its window: which key was pressed, where a menu was asked for, and what it says when the app does not answer.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createHostWindow } from '../mac/web/host-window';
import { canvasKey } from '../mac/web/sheet/useSheetKeys';
import { appAsks } from '../src/page-protocol';

function app(answer: () => unknown = () => ({ ok: true })) {
  const asked: { kind: string; params: any }[] = [];
  const request = async (kind: string, params: unknown) => {
    assert.equal(appAsks[kind as keyof typeof appAsks].params.safeParse(params).success, true, kind);
    asked.push({ kind, params });
    return answer();
  };
  return { asked, ...createHostWindow({ request } as never) };
}

test('the page says where a menu was asked for and which key was pressed, and not what follows from it', async () => {
  const { hostWindow, asked } = app();
  hostWindow.contextMenu({ spread: 'one', page: 'left', isEditing: false, box: { id: 'hero', kind: 'photo', canCrop: true } });
  hostWindow.canvasKey('delete', 'one');
  hostWindow.editCaption({ spread: 'one', page: 'left', box: 'hero' });
  hostWindow.chooseFiles('photo', { spread: 'one', box: 'hero' });
  await Promise.resolve();
  assert.deepEqual(asked, [
    { kind: 'contextMenu', params: { spread: 'one', page: 'left', isEditing: false, box: { id: 'hero', kind: 'photo', canCrop: true } } },
    { kind: 'canvasKey', params: { key: 'delete', spread: 'one' } },
    { kind: 'editCaption', params: { spread: 'one', page: 'left', box: 'hero' } },
    { kind: 'chooseFiles', params: { kind: 'photo', spread: 'one', box: 'hero' } },
  ]);
});

test('what the app could not do is told, and its silence too, but not for a menu or a key', async () => {
  const notices = ({ asked }: ReturnType<typeof app>) => asked.filter(({ kind }) => kind === 'showNotice').map(({ params }) => params.text);
  const settled = () => new Promise((resolve) => setTimeout(resolve, 0));
  const refusing = app(() => ({ error: 'The photo is not in Lightroom.' }));
  refusing.hostWindow.show({ kind: 'photo', id: 'dunes' }, 'show-lightroom');
  await settled();
  assert.deepEqual(notices(refusing), ['The photo is not in Lightroom.']);
  let silent = true;
  const gone = app(() => { if (silent) throw new Error('timeout'); return { ok: true }; });
  gone.hostWindow.contextMenu({ spread: 'one', isEditing: false });
  gone.hostWindow.canvasKey('up', 'one');
  await settled();
  assert.deepEqual(notices(gone), []);
  gone.hostWindow.editCaption({ spread: 'one', box: 'hero' });
  await settled();
  silent = false;
  assert.deepEqual(notices(gone), ['ImageFlow did not answer. Try again.']);
  assert.deepEqual(await gone.showMarkdown({ id: 'story' } as never), { value: undefined });
});

test('the canvas has the arrows, Delete and the keys of the presentation, and no other', () => {
  const pressed = (key: string, more: Partial<KeyboardEvent> = {}) =>
    canvasKey({ key, code: key, repeat: false, metaKey: false, ctrlKey: false, altKey: false, shiftKey: false, ...more });
  assert.deepEqual(['ArrowUp', 'ArrowDown', 'ArrowLeft', 'ArrowRight', 'Delete', 'Backspace', 'a', 'Enter'].map((key) => pressed(key)),
    ['up', 'down', 'left', 'right', 'delete', 'delete', undefined, undefined]);
  // A key held down steps on, but removes one spread only.
  assert.deepEqual([pressed('ArrowDown', { repeat: true }), pressed('Delete', { repeat: true })], ['down', undefined]);
  assert.deepEqual([pressed('W', { code: 'KeyW', shiftKey: true }), pressed('„', { code: 'KeyW', shiftKey: true, altKey: true }), pressed('w', { code: 'KeyW' })],
    ['present', 'present-from-start', undefined]);
  for (const held of ['metaKey', 'ctrlKey', 'altKey']) assert.equal(pressed('Delete', { [held]: true }), undefined, held);
});
