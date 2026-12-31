import assert from 'node:assert/strict';
import { test } from 'node:test';
import { planLayoutChange, shownBoxes } from '../src/layouts';
import type { Layout, Layouts } from '../src/layouts';
import { takePhotoOut } from '../src/photo-sets';
import { scopeSpread, spreadSchema } from '../src/project';
import type { SpreadState } from '../src/project';
import { placementNotice } from '../src/source-placement';
import type { SourceRef } from '../src/source-items';

// Photo sets (issue 423, step 3): editing. Dropping appends, removing a photo removes the item, dragging reorders or
// moves between a set and a fixed box, and switching, splitting and merging carry a set like a box ID.

const item = (photo: string, params: Record<string, string> = {}) => ({ photo, params });
const photos = (...ids: string[]): SourceRef[] => ids.map((id) => ({ kind: 'photo', id }));
const days: Layout = { label: 'Day by day', span: 'spread', parameters: {}, elements: {}, boxes: {
  hero: { type: 'photo', label: 'Hero', parameters: {} },
  phones: { type: 'photoSet', label: 'Phone photos', parameters: { caption: { type: 'string', label: 'Caption', default: '' } }, max: 3 },
  story: { type: 'markdown', label: 'Story', parameters: {} },
} };
const dayPage: Layout = { ...days, label: 'Day page', span: 'page' };
const plain: Layout = { label: 'Plain', span: 'spread', parameters: {}, elements: {}, boxes: { hero: { type: 'photo', label: 'Hero', parameters: {} } } };
const plainPage: Layout = { ...plain, label: 'Plain page', span: 'page' };
const layouts: Layouts = { days, dayPage, plain, plainPage };
const sheet = (extra: Record<string, unknown> = {}) => spreadSchema.parse({ id: 'one', definition: 'days', params: {}, elements: {},
  boxes: { hero: item('h'), 'phones-a': item('a', { caption: 'A' }), 'phones-b': item('b') }, sets: { phones: ['phones-a', 'phones-b'] }, ...extra }) as SpreadState;
const valid = (state: unknown) => assert.equal(spreadSchema.safeParse(state).error?.issues[0].message, undefined);

test('taking a photo out removes an item and empties a fixed box', () => {
  const state = sheet();
  takePhotoOut(state, 'phones-a');
  assert.deepEqual(state.sets, { phones: ['phones-b'] });
  assert.equal(state.boxes['phones-a'], undefined);
  takePhotoOut(state, 'hero');
  assert.deepEqual(state.boxes.hero, { params: {} });
  takePhotoOut(state, 'nothing');
  assert.equal('nothing' in state.boxes, false);
  takePhotoOut(state, 'phones-b');
  assert.equal('sets' in state, false);
  valid(state);
});
