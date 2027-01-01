import assert from 'node:assert/strict';
import { test } from 'node:test';
import { editableSpread } from '../src/page-editor';
import type { Layouts } from '../src/layouts';
import { spreadSchema } from '../src/project';

const layouts: Layouts = {
  full: { label: 'Full', span: 'spread', parameters: {}, boxes: { hero: { label: 'Hero', type: 'photo', parameters: {} } }, elements: {} },
  page: { label: 'Page', span: 'page', parameters: {}, boxes: { hero: { label: 'Hero', type: 'photo', parameters: {} }, story: { label: 'Story', type: 'markdown', parameters: {} } }, elements: {} },
  restricted: { label: 'Left', span: 'page', sides: ['left'], parameters: {}, boxes: {}, elements: {} },
};
const sheet = () => spreadSchema.parse({ id: 'pair', definition: 'full', split: true,
  boxes: { hero: { photo: 'spread-photo', params: { fit: true } } }, pages: {
    left: { definition: 'page', boxes: { hero: { photo: 'left-photo' }, old: { photo: 'kept-photo' } } },
    right: { definition: 'page', boxes: { hero: { photo: 'right-photo' } } },
  }, displaced: [
    { from: 'left', box: 'hero', state: { photo: 'replaced-1' } },
    { from: 'left', box: 'hero', state: { photo: 'replaced-2' } },
  ] });

test('queued canvas edits cannot write a page or spread that became hidden', () => {
  const input = sheet();
  assert.equal(editableSpread(input), undefined);
  assert.equal(editableSpread(input, 'right')?.definition, 'page');
  delete input.split;
  assert.equal(editableSpread(input, 'right'), undefined);
  assert.equal(editableSpread(input)?.definition, 'full');
});
