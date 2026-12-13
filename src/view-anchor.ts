import type { BookGeometry, Rect } from './desktop';
type FrameLayout = { pad: number; gap: number; columns?: number; columnGap?: number };
import { coverInstance } from './project';

type Sheet = BookGeometry['sheets'][number];
export type ViewAnchor = { spread: string; page?: number; x: number; y: number; viewportX: number; viewportY: number;
  /** The pointer's place in the viewport, in pixels, for an anchor taken at one. */
  pointer?: { x: number; y: number } };
// The anchor is a position within a sheet, rather than a pixel scroll offset. It survives resizing and reflow. One taken at
// the pointer stays under it: zooming in may add a scrollbar, and the viewport it then is a part of is smaller.
export function captureViewAnchor(sheets: Sheet[], viewport: Rect, selected?: string, pages: Record<string, number> = {}, point?: { x: number; y: number }): ViewAnchor | undefined {
  const center = point ?? { x: viewport.x + viewport.width / 2, y: viewport.y + viewport.height / 2 };
  const containsCenter = (sheet: Sheet) => center.x >= sheet.x && center.x <= sheet.x + sheet.width && center.y >= sheet.y && center.y <= sheet.y + sheet.height;
  const sheet = sheets.find((sheet) => sheet.spread === selected && containsCenter(sheet)) ?? sheets.find(containsCenter) ?? [...sheets].sort((a, b) => {
    const distance = (sheet: Sheet) => Math.hypot(sheet.x + sheet.width / 2 - center.x, sheet.y + sheet.height / 2 - center.y);
    return distance(a) - distance(b);
  })[0];
  if (!sheet || !viewport.width || !viewport.height || !sheet.width || !sheet.height) return;
  const x = point?.x ?? Math.max(sheet.x, Math.min(sheet.x + sheet.width, center.x));
  const y = point?.y ?? Math.max(sheet.y, Math.min(sheet.y + sheet.height, center.y));
  return { spread: sheet.spread, page: pages[sheet.spread], x: (x - sheet.x) / sheet.width, y: (y - sheet.y) / sheet.height,
    viewportX: (x - viewport.x) / viewport.width, viewportY: (y - viewport.y) / viewport.height,
    ...(point ? { pointer: { x: point.x - viewport.x, y: point.y - viewport.y } } : {}) };
}
export function restoreViewAnchor(anchor: ViewAnchor, sheets: Sheet[], size: { width: number; height: number }, pages: Record<string, number[]> = {}) {
  const sheet = sheets.find(({ spread }) => spread === anchor.spread) ?? sheets.find(({ spread }) => anchor.page !== undefined && pages[spread]?.includes(anchor.page));
  return sheet && { left: sheet.x + sheet.width * anchor.x - (anchor.pointer?.x ?? size.width * anchor.viewportX),
    top: sheet.y + sheet.height * anchor.y - (anchor.pointer?.y ?? size.height * anchor.viewportY) };
}

/** The renderer lays out at Fit. Scale its measured rectangles for canvas overlays and hit testing. */
export function scaleBookGeometry(geometry: BookGeometry, zoom: number): BookGeometry {
  if (zoom === 1) return geometry;
  const scale = <T extends Rect>(rect: T): T => ({ ...rect, x: rect.x * zoom, y: rect.y * zoom,
    width: rect.width * zoom, height: rect.height * zoom });
  return { ...geometry, width: geometry.width * zoom, height: geometry.height * zoom,
    sheets: geometry.sheets.map(sheet => ({ ...scale(sheet), zoom: (sheet.zoom ?? 1) * zoom })),
    boxes: geometry.boxes.map(scale), targets: geometry.targets.map(scale), ...(geometry.setTargets ? { setTargets: geometry.setTargets.map(scale) } : {}) };
}

/** The geometry a book frame will report once it has laid out at another width: the book view and the thumbnails fit
 *  their sheets to the frame (render.tsx, render.css), so the app can tell where they go before the frame says so. A
 *  resized frame draws its new layout at once, but its report arrives a frame or more later; labels, outlines and the
 *  reading position that waited for it were out of step with the artwork meanwhile, by more the further down the book.
 *  `pad`, `gap` and the columns are the view's (bookLayout). Returns the geometry itself at the width it was made for, and nothing
 *  when it does not say which width that was. */
export function refitBookGeometry(geometry: BookGeometry, width: number, { pad, gap, columns, columnGap }: FrameLayout): BookGeometry | undefined {
  const from = geometry.fitWidth;
  if (from === width) return geometry;
  // The book view's grid is `gap` apart both ways; the layout previews' columns are `columnGap` apart, rows `gap`.
  const count = geometry.columns || columns || 1, across = geometry.columns ? gap : columnGap ?? gap;
  const column = (frame: number) => (frame - pad * 2 - across * (count - 1)) / count;
  // A layout preview of a spread spans two of the previews' columns, as far as there are.
  const span = (sheet: Sheet) => Math.min(sheet.units ?? 1, count);
  const spanned = (one: number, sheet: Sheet) => one * span(sheet) + across * (span(sheet) - 1);
  const before = from ? column(from) : 0, after = column(width);
  if (!from || !(before > 0) || !(after > 0)) return undefined;
  // A hidden cover and spreads that are not laid out take no place; they keep theirs.
  const placed = (sheet: Sheet) => !!sheet.zoom && sheet.width > 0 && sheet.height > 0 && sheet.y >= pad - .5;
  const first = geometry.sheets.find((sheet) => sheet.spread !== coverInstance && placed(sheet));
  const spread = first && first.width / first.zoom!;
  const fitted = (sheet: Sheet) => {
    const natural = sheet.width / sheet.zoom!;
    if (sheet.spread !== coverInstance) return Math.max(.01, Math.min(spanned(after, sheet) / natural, 1));
    // The cover is as wide as its row, or at the spreads' scale where the row has room for that. A spread tells that
    // scale; without one, the cover stays as it is fitted now.
    const row = (frame: number) => (frame - pad * 2) / natural;
    const atSpreadScale = sheet.zoom! < Math.min(row(from), 1) - 1e-6;
    return Math.max(.01, Math.min(row(width), spread ? after / spread : atSpreadScale ? after * sheet.zoom! / before : Infinity, 1));
  };
  const center = (sheet: Sheet) => {
    if (count === 1 || sheet.spread === coverInstance) return width / 2;
    const cell = Math.max(0, Math.min(count - span(sheet), Math.round((sheet.x + sheet.width / 2 - pad - spanned(before, sheet) / 2) / (before + across))));
    return pad + cell * (after + across) + spanned(after, sheet) / 2;
  };
  // Rows keep the gaps between them; each is as tall as its tallest sheet.
  const sheets: Sheet[] = [];
  let row: { y: number; height: number } | undefined, next: { y: number; height: number } | undefined;
  for (const sheet of geometry.sheets) {
    if (!placed(sheet)) { sheets.push(sheet); continue; }
    const zoom = fitted(sheet), scale = zoom / sheet.zoom!;
    if (!row || !next) { row = { y: sheet.y, height: 0 }; next = { y: sheet.y, height: 0 }; }
    else if (Math.abs(sheet.y - row.y) > .5) {
      next = { y: next.y + next.height + sheet.y - row.y - row.height, height: 0 };
      row = { y: sheet.y, height: 0 };
    }
    row.height = Math.max(row.height, sheet.height);
    next.height = Math.max(next.height, sheet.height * scale);
    sheets.push({ ...sheet, x: center(sheet) - sheet.width * scale / 2, y: next.y, width: sheet.width * scale, height: sheet.height * scale, zoom });
  }
  const moved = new Map(geometry.sheets.map((sheet, i) => [sheet.spread, { from: sheet, to: sheets[i] }]));
  const within = <T extends Rect & { spread: string }>(rect: T): T => {
    const sheet = moved.get(rect.spread);
    if (!sheet || sheet.from === sheet.to) return rect;
    const scale = sheet.to.width / sheet.from.width;
    return { ...rect, x: sheet.to.x + (rect.x - sheet.from.x) * scale, y: sheet.to.y + (rect.y - sheet.from.y) * scale,
      width: rect.width * scale, height: rect.height * scale };
  };
  return { ...geometry, fitWidth: width, width: geometry.width + width - from,
    height: geometry.height + (row && next ? next.y + next.height - row.y - row.height : 0),
    sheets, boxes: geometry.boxes.map(within), targets: geometry.targets.map(within),
    ...(geometry.setTargets ? { setTargets: geometry.setTargets.map(within) } : {}) };
}

// The part of a frame on screen, in the frame's own coordinates: a frame scaled to fit its place (BookFrame) is laid
// out `scale` times smaller than it shows.
export function frameRange<Range extends { top: number; bottom: number; left: number; right: number }>(range: Range, scale: number): Range {
  if (!(scale > 0) || scale === 1) return range;
  return { ...range, top: range.top / scale, bottom: range.bottom / scale, left: range.left / scale, right: range.right / scale };
}
