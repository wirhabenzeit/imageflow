// Hit testing on the one sheet the native app's page shows (mac/web/sheet/geometry.ts): what a pointer is on, in the
// order the Electron canvas picks it — the box drawn on top, the smallest marked node, and a photo set's target.
import assert from 'node:assert/strict';
import { test } from 'node:test';
import { dropAt, locate } from '../mac/web/sheet/geometry';
import type { BookGeometry } from '../src/desktop';

const geometry: BookGeometry = {
  type: 'geometry', width: 1000, height: 500, fitWidth: 1000,
  sheets: [{ spread: 'one', x: 0, y: 0, width: 1000, height: 500, zoom: 1 }],
  boxes: [
    { spread: 'one', id: 'hero', type: 'photo', upright: true, x: 100, y: 100, width: 300, height: 200 },
    { spread: 'one', id: 'inset', type: 'photo', upright: true, x: 150, y: 150, width: 60, height: 40 },
    { spread: 'one', id: 'map', type: 'element', upright: true, x: 400, y: 50, width: 100, height: 100 },
  ],
  targets: [
    { spread: 'one', edits: ['heading'], occurrence: 0, x: 600, y: 60, width: 200, height: 30 },
    { spread: 'one', edits: ['caption'], occurrence: 0, x: 120, y: 120, width: 30, height: 20 },
  ],
  setTargets: [{ spread: 'one', set: 'strip', x: 700, y: 300, width: 200, height: 100 }],
};
const pages = { left: 2, right: 3 };

test('the box drawn on top is the one a click opens its editor on', () => {
  // The inset sits on the hero; the later of the two in the document wins.
  const overBoth = locate(geometry, { x: 160, y: 160 }, pages, true);
  assert.equal(overBoth.sheet, 'one');
  assert.equal(overBoth.top?.id, 'inset');
  assert.equal(overBoth.target, undefined);
  // A pointer on the hero alone finds the hero.
  assert.equal(locate(geometry, { x: 350, y: 280 }, pages, true).top?.id, 'hero');
});

test('a marked node smaller than the box over it wins; a bigger one does not', () => {
  // The caption node sits on the hero and is smaller than it.
  const caption = locate(geometry, { x: 130, y: 130 }, pages, true);
  assert.deepEqual(caption.target?.edits, ['caption']);
  assert.equal(caption.top?.id, 'hero');
  // The heading, larger than nothing around it, is a target of its own.
  const heading = locate(geometry, { x: 700, y: 75 }, pages, true);
  assert.deepEqual(heading.target?.edits, ['heading']);
});

test('a photo set takes dropped photos where a smaller box does not sit on it', () => {
  // The strip is under the pointer, and no box covers it there.
  const strip = locate(geometry, { x: 800, y: 350 }, pages, true);
  assert.equal(strip.setTarget?.set, 'strip');
  assert.equal(strip.top, undefined);
  // The inset, smaller than the strip, still wins where the two overlap.
  const overlap = { x: 180, y: 180 };
  geometry.setTargets?.push({ spread: 'one', set: 'wide', x: 0, y: 0, width: 1000, height: 500 });
  const overSet = locate(geometry, overlap, pages, true);
  assert.equal(overSet.top?.id, 'inset');
  assert.equal(overSet.setTarget, undefined);
  geometry.setTargets?.pop();
});

test('the page of a split sheet follows the pointer; a sheet still drawing says only that much', () => {
  assert.equal(locate(geometry, { x: 250, y: 250 }, pages, true).side, 'left');
  assert.equal(locate(geometry, { x: 750, y: 250 }, pages, true).side, 'right');
  // Nothing is picked out of a sheet that is not ready to be edited.
  const notReady = locate(geometry, { x: 160, y: 160 }, pages, false);
  assert.deepEqual(notReady, { sheet: 'one', side: 'left' });
  assert.equal(locate(undefined, { x: 10, y: 10 }, pages, true).sheet, undefined);
});

test('the page of a whole sheet, printed as one, is none of the two', () => {
  assert.equal(locate(geometry, { x: 250, y: 250 }, { number: 1 }, true).side, undefined);
});

test('what is dragged lands on the box of its kind on top, and a photo on a set where no smaller box is', () => {
  assert.equal(dropAt(geometry, { x: 160, y: 160 }, 'photo').box?.id, 'inset');
  assert.deepEqual(dropAt(geometry, { x: 160, y: 160 }, 'text'), { box: undefined });
  // An element takes nothing, and hides nothing under it.
  assert.deepEqual(dropAt(geometry, { x: 450, y: 60 }, 'photo'), { box: undefined });
  assert.equal(dropAt(geometry, { x: 800, y: 350 }, 'photo').setTarget?.set, 'strip');
  assert.deepEqual(dropAt(geometry, { x: 800, y: 350 }, 'text'), { box: undefined });
  // Let go far outside, as the app ends a drag it took over.
  assert.deepEqual(dropAt(geometry, { x: -10000, y: -10000 }, 'photo'), { box: undefined });
});
