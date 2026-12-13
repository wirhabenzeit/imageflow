import assert from 'node:assert/strict';
import { test } from 'node:test';
import { captureViewAnchor, frameRange, refitBookGeometry, restoreViewAnchor } from '../src/view-anchor';
import type { BookGeometry } from '../src/desktop';
const sheets = [0, 1, 2].map((i) => ({ spread: 's' + i, x: 20, y: 20 + i * 240, width: 400, height: 200 }));

test('format and zoom changes preserve a fractional position in the visible sheet', () => {
  const anchor = captureViewAnchor(sheets, { x: 0, y: 260, width: 440, height: 160 }, 's1')!;
  assert.equal(anchor.spread, 's1');
  assert.equal(anchor.y, .4);
  assert.deepEqual(restoreViewAnchor(anchor, sheets.map((sheet) => ({ ...sheet, y: sheet.y * 2, height: sheet.height * 2 })), { width: 440, height: 160 }),
    { left: 0, top: 600 });
});
test('a selection outside the viewport does not pull the user away from the visible spread', () => {
  assert.equal(captureViewAnchor(sheets, { x: 0, y: 260, width: 440, height: 160 }, 's0')!.spread, 's1');
});
test('removed spreads fall back to the page number after a format restructures the book', () => {
  const anchor = captureViewAnchor(sheets, { x: 0, y: 260, width: 440, height: 160 }, 's1', { s1: 3 })!;
  const replacements = [{ ...sheets[1], spread: 'new' }];
  assert.deepEqual(restoreViewAnchor(anchor, replacements, { width: 440, height: 160 }, { new: [2, 3] }), { left: 0, top: 260 });
  assert.equal(restoreViewAnchor(anchor, [], { width: 440, height: 160 }), undefined);
});
test('panel height changes retain the anchor at the same relative place in the viewport', () => {
  const anchor = captureViewAnchor(sheets, { x: 0, y: 260, width: 440, height: 160 })!;
  assert.deepEqual(restoreViewAnchor(anchor, sheets, { width: 440, height: 80 }), { left: 0, top: 300 });
});
test('a selected spread at the edge does not displace the canvas center during resizing', () => {
  const anchor = captureViewAnchor(sheets, { x: 0, y: 190, width: 440, height: 400 }, 's0')!;
  assert.equal(anchor.spread, 's1');
  assert.equal(anchor.viewportY, .5);
  assert.equal(anchor.y, .65);
  assert.deepEqual(restoreViewAnchor(anchor, sheets, { width: 440, height: 200 }), { left: 0, top: 290 });
});

test('pinch retains the point under the pointer instead of the viewport centre', () => {
  const anchor = captureViewAnchor(sheets, { x: 0, y: 260, width: 440, height: 160 }, 's1', {}, { x: 120, y: 300 })!;
  assert.equal(anchor.x, .25);
  assert.equal(anchor.y, .2);
  const restored = restoreViewAnchor(anchor, sheets.map(sheet => ({ ...sheet, width: sheet.width * 2, height: sheet.height * 2 })),
    { width: 440, height: 160 })!;
  assert.ok(Math.abs(restored.left - 100) < 1e-8);
  assert.ok(Math.abs(restored.top - 300) < 1e-8);
});

test('an anchor taken at the pointer stays under it when a scrollbar makes the viewport smaller', () => {
  const sheet = (zoom: number) => [{ spread: 'a', x: 0, y: 100 * zoom, width: 400 * zoom, height: 200 * zoom }] as never;
  const viewport = { x: 0, y: 50, width: 489, height: 394 };
  const pointer = captureViewAnchor(sheet(1), viewport, undefined, {}, { x: 277, y: 174 })!;
  const position = restoreViewAnchor(pointer, sheet(2), { width: 489, height: 379 })!;
  // The point of the sheet that was under the pointer, 277 and 124 px into the viewport, still is.
  assert.deepEqual([277 * 2 - position.left, 100 * 2 + 74 * 2 - position.top], [277, 124]);
  // Without a pointer it keeps its share of the viewport, as when a panel is resized.
  const centre = captureViewAnchor(sheet(1), viewport)!;
  assert.equal(centre.pointer, undefined);
  assert.equal(restoreViewAnchor(centre, sheet(1), { width: 489, height: 200 })!.top - restoreViewAnchor(centre, sheet(1), { width: 489, height: 394 })!.top, 97);
});

// The layout a book frame makes (render.tsx, render.css): sheets fitted to their column, rows `gap` apart.
function frameLayout(width: number, columns: number, spreads: { id: string; natural: number; ratio: number }[], pad = 32, gap = 40): BookGeometry {
  const count = columns || 1, column = (width - pad * 2 - gap * (count - 1)) / count;
  const sheets: BookGeometry['sheets'] = [];
  let y = pad, cell = 0, rowHeight = 0;
  for (const { id, natural, ratio } of spreads) {
    const cover = id === '.cover';
    if (cell === count || (cover && cell)) { y += rowHeight + gap; cell = 0; rowHeight = 0; }
    const zoom = Math.min(cover ? Math.min((width - pad * 2) / natural, column / 800) : column / natural, 1);
    const center = cover || count === 1 ? width / 2 : pad + cell * (column + gap) + column / 2;
    sheets.push({ spread: id, x: center - natural * zoom / 2, y, width: natural * zoom, height: natural * zoom * ratio, zoom });
    rowHeight = Math.max(rowHeight, natural * zoom * ratio);
    cell = cover ? count : cell + 1;
  }
  const box = (sheet: BookGeometry['sheets'][number]) => ({ spread: sheet.spread, id: 'photo', type: 'photo' as const, upright: true,
    x: sheet.x + sheet.width * .25, y: sheet.y + sheet.height * .5, width: sheet.width * .5, height: sheet.height * .25 });
  return { type: 'geometry', width, height: y + rowHeight + pad, fitWidth: width, ...(columns ? { columns } : {}), sheets, boxes: sheets.map(box), targets: [] };
}
const book = [{ id: '.cover', natural: 1700, ratio: .5 }, ...[0, 1, 2, 3, 4].map((i) => ({ id: 's' + i, natural: i === 4 ? 400 : 800, ratio: .5 }))];
const close = (actual: BookGeometry, expected: BookGeometry) => {
  const flat = (geometry: BookGeometry) => [geometry.width, geometry.height, ...[...geometry.sheets, ...geometry.boxes].flatMap((rect) => [rect.x, rect.y, rect.width, rect.height]),
    ...geometry.sheets.map((sheet) => sheet.zoom!)];
  flat(actual).forEach((value, i) => assert.ok(Math.abs(value - flat(expected)[i]) < 1e-6, i + ': ' + value + ' is not ' + flat(expected)[i]));
};
for (const columns of [0, 2, 3]) {
  test('a resized frame’s geometry is known before it reports it, in ' + (columns || 'one') + ' columns', () => {
    for (const [from, to] of [[900, 903], [900, 640], [640, 1400], [1400, 2600]]) {
      const fitted = refitBookGeometry(frameLayout(from, columns, book), to, { pad: 32, gap: 40 })!;
      close(fitted, frameLayout(to, columns, book));
      assert.equal(fitted.fitWidth, to);
    }
  });
}
test('geometry is not refitted at its own width, nor without one', () => {
  const geometry = frameLayout(900, 0, book);
  assert.equal(refitBookGeometry(geometry, 900, { pad: 32, gap: 40 }), geometry);
  assert.equal(refitBookGeometry({ ...geometry, fitWidth: undefined }, 800, { pad: 32, gap: 40 }), undefined);
});
test('a hidden cover keeps its place outside the rows', () => {
  const geometry = frameLayout(900, 0, book.slice(1));
  const hidden = { spread: '.cover', x: 0, y: 0, width: 600, height: 300, zoom: .4 };
  const fitted = refitBookGeometry({ ...geometry, sheets: [hidden, ...geometry.sheets] }, 700, { pad: 32, gap: 40 })!;
  assert.deepEqual(fitted.sheets[0], hidden);
  close({ ...fitted, sheets: fitted.sheets.slice(1) }, frameLayout(700, 0, book.slice(1)));
});
test('the visible area is told to a scaled frame in its own coordinates', () => {
  const range = { top: 8000, bottom: 8800, left: 0, right: 640, columns: 0, spreads: ['a'] };
  assert.equal(frameRange(range, 1), range);
  assert.deepEqual(frameRange(range, .8), { ...range, top: 10000, bottom: 11000, right: 800 });
  assert.equal(frameRange(range, 0), range);
});

// The layout previews (bookLayout.layouts): columns `columnGap` apart, rows `gap` apart, a spread's preview two columns.
function previewLayout(width: number, previews: { id: string; units: number; natural: number; ratio: number }[], columns: number,
  { pad = 6, gap = 26, columnGap = 10 } = {}): BookGeometry {
  const column = (width - pad * 2 - columnGap * (columns - 1)) / columns;
  const sheets: BookGeometry['sheets'] = [];
  let y = pad, cell = 0, rowHeight = 0;
  for (const { id, units: wanted, natural, ratio } of previews) {
    const units = Math.min(wanted, columns);
    if (cell + units > columns) { y += rowHeight + gap; cell = 0; rowHeight = 0; }
    const available = column * units + columnGap * (units - 1);
    const zoom = Math.min(available / natural, 1);
    const center = pad + cell * (column + columnGap) + available / 2;
    sheets.push({ spread: id, x: center - natural * zoom / 2, y, width: natural * zoom, height: natural * zoom * ratio, zoom, units });
    rowHeight = Math.max(rowHeight, natural * zoom * ratio);
    cell += units;
  }
  return { type: 'geometry', width, height: y + rowHeight + gap, fitWidth: width, sheets, boxes: [], targets: [] };
}
const previews = [
  { id: 'spread-a', units: 2, natural: 1600, ratio: .35 }, { id: 'spread-b', units: 2, natural: 1600, ratio: .35 },
  ...['p1', 'p2', 'p3', 'p4', 'p5'].map((id) => ({ id, units: 1, natural: 800, ratio: 1.4 })),
];
test('the Inspector’s layout previews are known at another width before the frame reports them', () => {
  for (const [from, to] of [[276, 280], [276, 420], [520, 260]]) {
    close(refitBookGeometry(previewLayout(from, previews, 4), to, { pad: 6, gap: 26, columns: 4, columnGap: 10 })!, previewLayout(to, previews, 4));
  }
  // In the compact Inspector's single column a spread's preview spans the one column.
  const compact = { pad: 4, gap: 8, columnGap: 0 };
  close(refitBookGeometry(previewLayout(59, previews, 1, compact), 80, { ...compact, columns: 1 })!, previewLayout(80, previews, 1, compact));
});
