import type { Rect } from './book-geometry';
import type { UnitPages } from './format';
import type { PageSide } from './project';

export function pageSelectionSide(pages: UnitPages, side?: PageSide): PageSide | undefined {
  if (pages.number !== undefined) return undefined;
  // Single end pages always select their printable half, regardless of how the sheet was reached.
  if (pages.left === undefined) return pages.right !== undefined ? 'right' : undefined;
  if (pages.right === undefined) return 'left';
  return side;
}
export function pageSideAt(sheet: Rect, pages: UnitPages, x: number, y: number): PageSide | undefined {
  if (y < sheet.y || pages.number !== undefined) return undefined;
  if (pages.left === undefined) return pages.right === undefined ? undefined : 'right';
  if (pages.right === undefined) return 'left';
  return x < sheet.x + sheet.width / 2 ? 'left' : 'right';
}
