import assert from 'node:assert/strict';
import { test } from 'node:test';
import { pageSelectionSide, pageSideAt } from '../src/page-selection';
const sheet = { x: 20, y: 40, width: 200, height: 120 };

test('canvas selection distinguishes halves, labels, single ends and non-facing pages', () => {
  assert.equal(pageSideAt(sheet, { left: 2, right: 3 }, 30, 50), 'left');
  assert.equal(pageSideAt(sheet, { left: 2, right: 3 }, 130, 50), 'right');
  assert.equal(pageSideAt(sheet, { left: 2, right: 3 }, 130, 30), undefined);
  assert.equal(pageSideAt(sheet, { right: 1 }, 30, 50), 'right');
  assert.equal(pageSideAt(sheet, { left: 4 }, 180, 50), 'left');
  assert.equal(pageSideAt(sheet, { number: 1 }, 180, 50), undefined);
  assert.equal(pageSelectionSide({ right: 1 }, 'left'), 'right');
  assert.equal(pageSelectionSide({ left: 4 }, 'right'), 'left');
  assert.equal(pageSelectionSide({ left: 2, right: 3 }), undefined);
  assert.equal(pageSelectionSide({ number: 1 }, 'right'), undefined);
  assert.equal(pageSelectionSide({}), undefined);
});
