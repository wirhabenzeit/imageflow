import assert from 'node:assert/strict';
import { test } from 'node:test';
import { bookFormatOf, boxBase, projectSchema, spreadSchema } from '../src/project';
import { getCrop, isUpright, orientationOf, orientedSize, orientedSource, orientationKey, placementIn } from '../src/spread';
import type { Turn } from '../src/spread';

// A box shows its photo mirrored left to right, then turned clockwise (#361). Crops and focus are in the turned
// photo's coordinates.

test('a quarter turn swaps the size the crop is measured on', () => {
  const photo = { width: 6000, height: 4000 };
  assert.deepEqual(orientedSize(photo, { rotation: 90 }), { width: 4000, height: 6000 });
  assert.deepEqual(orientedSize(photo, { rotation: 270, mirror: true }), { width: 4000, height: 6000 });
  assert.equal(orientedSize(photo, { rotation: 180 }), photo);
  assert.equal(orientedSize(photo, { mirror: true }), photo);
  // The landscape photo of the issue, turned for a portrait frame of its turned shape, shows whole.
  assert.deepEqual(getCrop(orientedSize(photo, { rotation: 90 }), { centerX: .5, centerY: .5, zoom: 1 }, 2 / 3), { x: 0, y: 0, width: 1, height: 1 });
});

const spread = (box: object) => ({ id: 'one', definition: 'story', params: {}, boxes: { hero: { params: {}, ...box } }, elements: {} });
const book = (spreads: unknown[], more: object = {}) => ({ schemaVersion: 1, title: 'Turned', template: { id: 't', version: '1' }, spreads, ...more });

test('only quarter turns of a photo are stored, and they leave with the photo', () => {
  assert.equal(spreadSchema.safeParse(spread({ photo: 'a', rotation: 270, mirror: true })).success, true);
  assert.equal(spreadSchema.safeParse(spread({ photo: 'a', rotation: 45 })).success, false);
  assert.equal(spreadSchema.safeParse(spread({ photo: 'a', rotation: 0 })).success, false);
  assert.equal(spreadSchema.safeParse(spread({ photo: 'a', mirror: false })).success, false);
  assert.equal(spreadSchema.safeParse(spread({ text: 'a', rotation: 90 })).success, false);
  assert.equal(spreadSchema.safeParse(spread({ mirror: true })).success, false);
  assert.deepEqual(boxBase({ photo: 'a', rotation: 90, mirror: true, focus: { centerX: .1, centerY: .2 }, params: { caption: true } }), { params: { caption: true } });
});
