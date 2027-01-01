// The geometry of the one sheet the page shows: the app lays the page out at the sheet's size, so the sheet is the
// whole stage and its boxes are its frame's normalized metadata projected onto it (src/canvas-geometry.ts). What is
// under a pointer is decided here, as `locate` does for the Electron canvas, with the one sheet in place of a stage of
// many.
import { measureStageSheets, projectStageGeometry } from '../../../src/canvas-geometry';
import type { StageSheetRect } from '../../../src/canvas-geometry';
import { pageSideAt } from '../../../src/page-selection';
import type { BookGeometry, Rect, SheetMetadata } from '../../../src/book-geometry';
import type { UnitPages } from '../../../src/format';
import type { PageSide } from '../../../src/project';

/** The stage's own size with its one sheet in it, as it was last measured. */
export type SheetMetrics = { width: number; height: number; sheets: StageSheetRect[] };

/** Reads the sheet's place in the stage. The stage is the whole page, so this is one rectangle at the origin. Without
 * the sheet's printed size the stage is measured all the same; the metadata names it once the frame has drawn. */
export function measureSheet(stage: HTMLElement | null, size: { widthMm: number; heightMm: number } | undefined): SheetMetrics | undefined {
  if (!stage) return undefined;
  const sheets = measureStageSheets(stage, size?.widthMm ?? 0, size?.heightMm ?? 0);
  if (!sheets.length) return undefined;
  return { width: stage.offsetWidth, height: stage.offsetHeight, sheets };
}

/** The sheet's metadata, drawn where it is. The metadata is what the frame on show last drew, and so where the boxes
 * are for the user: a book that has changed since keeps it until the frame has drawn the change, since an editor that is
 * open sits on it. What may be done there meanwhile is not said here (`interactive`). */
export function projectSheet(metrics: SheetMetrics | undefined, meta: SheetMetadata | undefined, spread: string | undefined): BookGeometry | undefined {
  if (!metrics || !meta || spread === undefined || meta.spread !== spread) return undefined;
  return projectStageGeometry(metrics.width, metrics.height, metrics.sheets, new Map([[spread, meta]]));
}

/** What a pointer is on: the sheet, the page of it, and the box, element or marked node, in the order the canvas picks them. */
export type Located = {
  sheet?: string;
  side?: PageSide;
  /** The box or element drawn on top, which its own editor opens on (App.tsx, `top`). */
  top?: BookGeometry['boxes'][number];
  /** The smallest marked node under the pointer, which a popover opens on. */
  target?: BookGeometry['targets'][number];
  /** The drop target of a photo set, where a smaller box does not sit on it. */
  setTarget?: NonNullable<BookGeometry['setTargets']>[number];
};

export function locate(geometry: BookGeometry | undefined, at: { x: number; y: number }, pages: UnitPages,
  interactive: boolean): Located {
  const inside = (rect: Rect) => at.x >= rect.x && at.x <= rect.x + rect.width && at.y >= rect.y && at.y <= rect.y + rect.height;
  const sheetRect = geometry?.sheets.find((rect) => inside(rect));
  const sheet = sheetRect?.spread;
  const side = sheetRect && pageSideAt(sheetRect, pages, at.x, at.y);
  // Nothing on a sheet that is still being drawn: only which of its pages is meant is said then.
  if (!interactive) return { sheet, side };
  const area = (rect: Rect) => rect.width * rect.height;
  // The boxes the template declares, the later of two at one place drawn on top.
  const boxes = geometry?.boxes ?? [];
  const top = boxes.findLast((rect) => inside(rect));
  // The smallest marked node wins, unless a smaller box sits on top of it; of equal size, the one drawn on top.
  const target = geometry?.targets.map((rect, order) => ({ rect, order })).filter(({ rect }) => inside(rect))
    .sort((a, b) => Math.abs(area(a.rect) - area(b.rect)) < 1 ? b.order - a.order : area(a.rect) - area(b.rect))[0]?.rect;
  const shelf = geometry?.setTargets?.findLast((rect) => inside(rect));
  const setTarget = shelf && (!top || area(shelf) <= area(top)) ? shelf : undefined;
  return { sheet, side, top: setTarget ? undefined : top,
    target: target && (!top || area(target) <= area(top)) ? target : undefined, setTarget };
}

/** Where a photo or text that is dragged over the sheet lands: on the box of its kind drawn on top, or for a photo on a
 * photo set as a whole, where a smaller box does not sit on it. */
export function dropAt(geometry: BookGeometry | undefined, at: { x: number; y: number }, kind: 'photo' | 'text'): Pick<Located, 'setTarget'> & { box?: BookGeometry['boxes'][number] } {
  const inside = (rect: Rect) => at.x >= rect.x && at.x <= rect.x + rect.width && at.y >= rect.y && at.y <= rect.y + rect.height;
  const box = geometry?.boxes.findLast((rect) => rect.type === (kind === 'photo' ? 'photo' : 'markdown') && inside(rect));
  const setTarget = kind === 'photo' ? geometry?.setTargets?.findLast((rect) => inside(rect)) : undefined;
  return setTarget && (!box || setTarget.width * setTarget.height <= box.width * box.height) ? { setTarget } : { box };
}
