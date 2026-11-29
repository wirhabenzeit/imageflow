import assert from 'node:assert/strict';
import { test } from 'node:test';
import { bookFormatOf, boxBase, projectSchema, spreadSchema } from '../src/project';
import { getCrop, isUpright, orientationOf, orientedSize, orientedSource, parseOrientation, orientationKey, placementIn, turn } from '../src/spread';
import type { Turn } from '../src/spread';

// A box shows its photo mirrored left to right, then turned clockwise (#361). Crops and focus are in the turned
// photo's coordinates.

type Box = Parameters<typeof turn>[0];
const turned = (box: Box, ...turns: Turn[]) => { const copy = structuredClone(box); for (const by of turns) turn(copy, by); return copy; };

test('turns and flips compose to the eight orientations and store only what differs from the photo', () => {
  assert.deepEqual(turned({}, 'right'), { rotation: 90 });
  assert.deepEqual(turned({}, 'left'), { rotation: 270 });
  assert.deepEqual(turned({}, 'right', 'right', 'right', 'right'), {});
  assert.deepEqual(turned({}, 'flip-horizontal'), { mirror: true });
  // Top to bottom is left to right plus a half turn.
  assert.deepEqual(turned({}, 'flip-vertical'), { rotation: 180, mirror: true });
  assert.deepEqual(turned({}, 'flip-vertical', 'flip-horizontal'), { rotation: 180 });
  assert.deepEqual(turned({}, 'flip-horizontal', 'flip-horizontal'), {});
  // Flipping a turned photo flips what is on screen: the stored turn reverses.
  assert.deepEqual(turned({}, 'right', 'flip-horizontal'), { rotation: 270, mirror: true });
  assert.deepEqual(turned({}, 'right', 'flip-horizontal', 'left'), { rotation: 180, mirror: true });
  assert.deepEqual(turned({}, 'right', 'flip-vertical', 'flip-vertical', 'left'), {});
  assert.deepEqual(orientationOf({ rotation: 450 }), { rotation: 90, mirror: false });
  assert.equal(isUpright({}), true);
  assert.equal(isUpright({ mirror: true }), false);
});

test('the focus and every crop follow the picture', () => {
  const box = { focus: { centerX: .2, centerY: .3 }, crops: { grid: { centerX: .2, centerY: .3, zoom: 2 }, pair: { centerX: .9, centerY: .5, zoom: 1.5 } } };
  // The top-left of the picture is at the top right after a turn to the right.
  assert.deepEqual(turned(box, 'right'), { rotation: 90, focus: { centerX: .7, centerY: .2 },
    crops: { grid: { centerX: .7, centerY: .2, zoom: 2 }, pair: { centerX: .5, centerY: .9, zoom: 1.5 } } });
  assert.deepEqual(turned(box, 'left').focus, { centerX: .3, centerY: .8 });
  assert.deepEqual(turned(box, 'flip-horizontal').focus, { centerX: .8, centerY: .3 });
  assert.deepEqual(turned(box, 'flip-vertical').focus, { centerX: .2, centerY: .7 });
  for (const back of [['right', 'left'], ['left', 'left', 'left', 'left'], ['flip-vertical', 'flip-vertical'], ['right', 'flip-horizontal', 'right', 'flip-horizontal']] as Turn[][]) {
    assert.deepEqual(turned(box, ...back), box);
  }
  assert.deepEqual(placementIn(turned(box, 'right'), 'other'), { centerX: .7, centerY: .2, zoom: 1 });
});

test('a quarter turn swaps the size the crop is measured on', () => {
  const photo = { width: 6000, height: 4000 };
  assert.deepEqual(orientedSize(photo, { rotation: 90 }), { width: 4000, height: 6000 });
  assert.deepEqual(orientedSize(photo, { rotation: 270, mirror: true }), { width: 4000, height: 6000 });
  assert.equal(orientedSize(photo, { rotation: 180 }), photo);
  assert.equal(orientedSize(photo, { mirror: true }), photo);
  // The landscape photo of the issue, turned for a portrait frame of its turned shape, shows whole.
  assert.deepEqual(getCrop(orientedSize(photo, { rotation: 90 }), { centerX: .5, centerY: .5, zoom: 1 }, 2 / 3), { x: 0, y: 0, width: 1, height: 1 });
});

test('a turned rendition is addressed before the photo, so sizes and readers of the address end stay as they are', () => {
  assert.equal(orientedSource('if://x/render/s/photo/p-1', {}), 'if://x/render/s/photo/p-1');
  assert.equal(orientedSource('if://x/render/s/photo/p-1', { rotation: 90 }), 'if://x/render/s/turned/90/photo/p-1');
  assert.equal(orientedSource('if://x/render/s/proof-photo/p-1/1024', { rotation: 180, mirror: true }), 'if://x/render/s/turned/180m/proof-photo/p-1/1024');
  assert.equal(orientedSource('if://x/render/s/thumb/p-1', { mirror: true }), 'if://x/render/s/turned/0m/thumb/p-1');
  for (const orientation of [{ rotation: 0, mirror: true }, { rotation: 270, mirror: false }, { rotation: 90, mirror: true }] as const) {
    assert.deepEqual(parseOrientation(orientationKey(orientation)), orientation);
  }
  assert.equal(parseOrientation('45'), undefined);
  assert.equal(parseOrientation('90x'), undefined);
});

const spread = (box: object) => ({ id: 'one', definition: 'story', params: {}, boxes: { hero: { params: {}, ...box } }, elements: {} });
const book = (spreads: unknown[], more: object = {}) => ({ schemaVersion: 1, title: 'Turned', template: { id: 't', version: '1' }, spreads, ...more });

test('a turned or mirrored photo makes a book format 5, wherever the box is stored', () => {
  assert.equal(projectSchema.parse(book([spread({ photo: 'a' })])).schemaVersion, 1);
  assert.equal(projectSchema.parse(book([spread({ photo: 'a', rotation: 90 })])).schemaVersion, 5);
  assert.equal(projectSchema.parse(book([spread({ photo: 'a', mirror: true })])).schemaVersion, 5);
  assert.equal(projectSchema.parse(book([spread({ photo: 'a' })], { cover: { definition: 'cover', params: {}, boxes: { front: { photo: 'a', rotation: 180, params: {} } }, elements: {} } })).schemaVersion, 5);
  assert.equal(bookFormatOf({ spreads: [{ pages: { left: { boxes: { hero: { photo: 'a', rotation: 270 } } } } }] }), 5);
  assert.equal(bookFormatOf({ spreads: [{ displaced: [{ from: 'left', box: 'hero', state: { photo: 'a', mirror: true } }] }] }), 5);
  assert.equal(bookFormatOf({ spreads: [{ pages: { left: { boxes: { hero: { photo: 'a' } } } } }] }), 2);
  // Turned back, the book is written in its lower format again, so older apps open it.
  const state = projectSchema.parse(book([spread({ photo: 'a', rotation: 90 })]));
  turn(state.spreads[0].boxes.hero, 'left');
  assert.equal(projectSchema.parse(state).schemaVersion, 1);
});

test('only quarter turns of a photo are stored, and they leave with the photo', () => {
  assert.equal(spreadSchema.safeParse(spread({ photo: 'a', rotation: 270, mirror: true })).success, true);
  assert.equal(spreadSchema.safeParse(spread({ photo: 'a', rotation: 45 })).success, false);
  assert.equal(spreadSchema.safeParse(spread({ photo: 'a', rotation: 0 })).success, false);
  assert.equal(spreadSchema.safeParse(spread({ photo: 'a', mirror: false })).success, false);
  assert.equal(spreadSchema.safeParse(spread({ text: 'a', rotation: 90 })).success, false);
  assert.equal(spreadSchema.safeParse(spread({ mirror: true })).success, false);
  assert.deepEqual(boxBase({ photo: 'a', rotation: 90, mirror: true, focus: { centerX: .1, centerY: .2 }, params: { caption: true } }), { params: { caption: true } });
});
