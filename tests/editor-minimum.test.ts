import assert from 'node:assert/strict';
import test from 'node:test';
import { editorMinimumSize } from '../src/panels';

const open = { left: 232, right: 276, bottom: 170, settings: 260, leftHidden: false, rightHidden: false, bottomHidden: false };
const chrome = 72;
// A hidden panel keeps a 5 px track beside the canvas for its reveal handle.
const track = 5;

test('the editor minimum fits the shown side panels, which shrink with a narrow window, beside the Assets bar', () => {
  // Below 1100 px the panels show at most 24 % and 29 % of the width: 962 px leaves 440 px for the canvas column.
  assert.equal(editorMinimumSize({ ...open, left: 420, right: 520 }, chrome).width, 962);
  // At 958 px the default Inspector (276 px) is narrower than its share and keeps its width.
  assert.deepEqual(editorMinimumSize(open, chrome), { width: 958, height: chrome + 200 + 176 });
  // Narrower panels than their share need only their own width.
  assert.equal(editorMinimumSize({ ...open, leftHidden: true }, chrome).width, Math.ceil((440 + track + 6) / 0.71));
});

test('collapsing panels lowers the editor minimum, down to what the toolbar needs', () => {
  assert.equal(editorMinimumSize({ ...open, leftHidden: true, rightHidden: true }, chrome).width, 440 + 2 * track);
  assert.deepEqual(editorMinimumSize({ ...open, leftHidden: true, rightHidden: true, bottomHidden: true }, chrome), { width: 300, height: chrome + 200 + track });
  assert.equal(editorMinimumSize({ ...open, bottomHidden: true }, chrome).width, Math.ceil((240 + 12) / 0.47));
});

test('compact side panels contribute their fixed widths without dividers', () => {
  assert.equal(editorMinimumSize({ ...open, leftCompact: true, rightHidden: true }, chrome).width, 440 + 72 + track);
  assert.equal(editorMinimumSize({ ...open, leftHidden: true, rightCompact: true }, chrome).width, 440 + 36 + track);
});

test('compact Assets needs 72 px of height and only the canvas width', () => {
  assert.deepEqual(editorMinimumSize({ ...open, leftCompact: true, rightCompact: true, bottomCompact: true }, chrome), {
    width: 240 + 72 + 36,
    height: chrome + 200 + 72,
  });
  assert.equal(editorMinimumSize({ ...open, leftHidden: true, rightHidden: true, bottomCompact: true }, chrome).width, 300);
});

test('hidden panels take precedence over compact panels', () => {
  assert.equal(editorMinimumSize({ ...open, leftHidden: true, leftCompact: true, rightCompact: true }, chrome).width, 440 + 36 + track);
  assert.equal(editorMinimumSize({ ...open, rightHidden: true, leftCompact: true, rightCompact: true }, chrome).width, 440 + 72 + track);
  assert.deepEqual(editorMinimumSize({
    ...open,
    leftHidden: true,
    rightHidden: true,
    bottomHidden: true,
    leftCompact: true,
    rightCompact: true,
    bottomCompact: true,
  }, chrome), { width: 300, height: chrome + 200 + track });
});
