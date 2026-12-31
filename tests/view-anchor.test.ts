import assert from 'node:assert/strict';
import { test } from 'node:test';
import { frameRange, refitBookGeometry } from '../src/view-anchor';
import type { BookGeometry } from '../src/desktop';
const sheets = [0, 1, 2].map((i) => ({ spread: 's' + i, x: 20, y: 20 + i * 240, width: 400, height: 200 }));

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
