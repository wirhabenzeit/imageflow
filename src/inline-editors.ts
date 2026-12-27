import type { BookGeometry, Rect } from './desktop';
import { resolveTarget } from './edit-targets';
import type { TargetAnchor } from './edit-targets';
import type { PageSide } from './project';
import type { EditorTarget } from './editor-session';
import type { InlineEditing } from './BookFrame';

// Where an open custom editor is shown (#102). An editor that asks for `presentation: 'inline'` edits on the page, in
// the rectangle of what it was opened from: its element, or for a document editor the marked node that was clicked
// (`at`, that node's target key). It opens in the panel instead when that rectangle is rotated or skewed (its
// on-screen box is only a bounding box, and transformed interaction geometry is out of scope), too small to use, or
// not on the page.
export type Presentation = 'dialog' | 'inline';
// `click` is the click on the page that opened an inline document editor, as a fraction of the clicked node's
// rectangle (0 to 1) with ⌥, passed on to the editor once it shows, so one click on a calendar day both opens the days
// and marks it. Relative to the node, it stays right when the page scrolls or resizes while the editor loads.
export type OpenEditor = EditorTarget & { presentation: Presentation; at?: string; click?: { x: number; y: number; alt: boolean } };

/** Where a click falls within a rectangle, as fractions of its size (both in the stage's coordinates). */
export const clickWithin = (rect: Rect, x: number, y: number) => ({
  x: Math.min(1, Math.max(0, (x - rect.x) / rect.width)), y: Math.min(1, Math.max(0, (y - rect.y) / rect.height)),
});
type Target = BookGeometry['targets'][number];

// Below this, in screen pixels, an inline editor is too small to use; it opens in the panel.
export const minimumInline = { width: 32, height: 32, area: 6000 };
export const inlineFits = ({ width, height }: Rect) =>
  width >= minimumInline.width && height >= minimumInline.height && width * height >= minimumInline.area;

/** The presentation an editor opens in: inline when it asks for it and its rectangle allows it. */
export function presentationFor(declared: Presentation | undefined, rect: (Rect & { upright?: boolean }) | undefined): Presentation {
  return declared === 'inline' && rect && rect.upright !== false && inlineFits(rect) ? 'inline' : 'dialog';
}

/** The element of an element editor, as the book frame last measured it. */
export const elementRect = (geometry: BookGeometry | undefined, spread: string, element: string, page?: PageSide) =>
  geometry?.boxes.find((box) => box.spread === spread && box.page === page && box.id === element && box.type === 'element');

/**
 * The marked node an inline document editor is drawn over. It opens at the node its key names; afterwards it follows
 * the nearest node with the same fields (see resolveTarget), since a re-render can renumber occurrences.
 */
export function anchoredTarget(geometry: BookGeometry | undefined, open: OpenEditor, anchor?: TargetAnchor): Target | undefined {
  if (!geometry || open.kind !== 'document' || !open.at) return undefined;
  const sheet = geometry.sheets.find(({ spread }) => spread === open.spread);
  return resolveTarget(geometry.targets.filter(({ spread }) => spread === open.spread), open.at, anchor, sheet);
}

/**
 * Where an inline editor's frame goes, in the stage's coordinates, with the sheet's preview scale; undefined while
 * what it edits is not on the page. `target` is the anchored node of a document editor.
 */
export function inlinePlacement(geometry: BookGeometry | undefined, open: OpenEditor, target?: Target) {
  if (!geometry || open.presentation !== 'inline') return undefined;
  const rect = open.kind === 'element' ? elementRect(geometry, open.spread, open.element, open.page) : target;
  if (!rect || rect.width <= 0 || rect.height <= 0) return undefined;
  const zoom = geometry.sheets.find(({ spread }) => spread === open.spread)?.zoom ?? 1;
  return { x: rect.x, y: rect.y, width: rect.width, height: rect.height, zoom };
}

/** Where on its sheet something being edited is, in parts of the sheet's size: what of it is on the sheet, or on its own page of a sheet of two. */
export function editedPlace(geometry: BookGeometry | undefined, spread: string | undefined,
  rect: { x: number; y: number; width: number; height: number; page?: Target['page']; hidden?: boolean } | undefined) {
  const sheet = geometry?.sheets.find((item) => item.spread === spread);
  if (!sheet?.width || !sheet.height || !rect || rect.hidden) return undefined;
  const from = rect.page === 'right' ? 0.5 : 0, to = rect.page === 'left' ? 0.5 : 1;
  const x = Math.max(from, (rect.x - sheet.x) / sheet.width), y = Math.max(0, (rect.y - sheet.y) / sheet.height);
  const width = Math.min(to, (rect.x + rect.width - sheet.x) / sheet.width) - x, height = Math.min(1, (rect.y + rect.height - sheet.y) / sheet.height) - y;
  return width > 0 && height > 0 ? { x, y, width, height } : undefined;
}

/** The occurrence whose artwork the book view hides while the inline editor shows in its place. */
export function hiddenOccurrence(open: OpenEditor, target?: Target): InlineEditing | undefined {
  if (open.presentation !== 'inline') return undefined;
  if (open.kind === 'element') return { spread: open.spread, ...(open.page ? { page: open.page } : {}), element: open.element };
  return target && { spread: open.spread, ...(target.page ? { page: target.page } : {}), edits: target.edits.join(' '), occurrence: target.occurrence };
}
