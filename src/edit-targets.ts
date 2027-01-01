import type { BookGeometry, Rect } from './book-geometry';
import type { PageSide } from './project';

type EditTarget = BookGeometry['targets'][number];

// A visual edit target is named by its spread, its page (on a spread shown as pages), the fields it edits and which
// occurrence of those fields on that page it is. Two nodes that show the same heading edit the same saved field but
// are different targets, so the editor opens at the one clicked; the same field on two pages is two saved values. The
// name is only the app's: saved data never refers to it. A page follows the spread ID after `@`, which identifiers
// cannot contain, so targets without a page keep their names.
export const targetKey = (target: { spread: string; page?: PageSide; edits: string[]; occurrence?: number }) =>
  target.spread + (target.page ? '@' + target.page : '') + '|' + target.edits.join(' ') + '|' + (target.occurrence ?? 0);

// The nodes that are edit targets: those a template marked with fields (`ctx.edit`, ctx.Text, boxes and elements), and
// photo captions (ctx.Caption), which edit the photo rather than a field and so list none. The geometry, the book
// view's hiding of an edited occurrence and the text editor's frame all count occurrences over these, in this order.
export const markedNodes = '[data-edit], [data-caption]';
export const markedEdits = (node: HTMLElement) => (node.dataset.edit ?? '').split(' ').filter(Boolean);

// Where an open editor is anchored: the centre of the node it was last shown at, as a fraction of its sheet's width
// and height, so that resizing or scrolling the canvas, which moves and scales sheets, does not move the anchor.
export type TargetAnchor = { spread: string; page?: PageSide; edits: string; x: number; y: number };

const centreIn = (rect: Rect, sheet: Rect) =>
  [(rect.x + rect.width / 2 - sheet.x) / (sheet.width || 1), (rect.y + rect.height / 2 - sheet.y) / (sheet.height || 1)];

export const targetAnchor = (target: EditTarget, sheet: Rect): TargetAnchor => {
  const [x, y] = centreIn(target, sheet);
  return { spread: target.spread, ...(target.page ? { page: target.page } : {}), edits: target.edits.join(' '), x, y };
};

// The node an editor is shown at. It opens at the node its key names. Once open, occurrence numbers are no longer
// trusted: a conditional node with the same fields can appear before it and another disappear, leaving the count
// unchanged but every number after it shifted. So an open editor follows the node nearest to where it was last
// anchored on its sheet (the anchor moves with it on every render), and the key only breaks a tie.
export function resolveTarget(targets: readonly EditTarget[], key: string, anchor?: TargetAnchor, sheet?: Rect): EditTarget | undefined {
  if (!anchor || !sheet) return targets.find((target) => targetKey(target) === key);
  const distance = (rect: Rect) => {
    const [x, y] = centreIn(rect, sheet);
    return Math.hypot(x - anchor.x, y - anchor.y);
  };
  let best: EditTarget | undefined;
  for (const target of targets) {
    if (target.spread !== anchor.spread || target.page !== anchor.page || target.edits.join(' ') !== anchor.edits) continue;
    const d = !best ? -1 : distance(target) - distance(best);
    if (!best || d < -1e-3 || (Math.abs(d) <= 1e-3 && targetKey(target) === key)) best = target;
  }
  return best;
}

// Numbers nodes that edit the same fields on one page of a sheet (or the whole sheet without pages) in document
// order, the order `nodes` is given in.
export function numberOccurrences<T extends { edits: string[]; page?: PageSide }>(nodes: readonly T[]): (T & { occurrence: number })[] {
  const seen = new Map<string, number>();
  return nodes.map((node) => {
    const edits = (node.page ?? '') + '\u0000' + node.edits.join(' ');
    const occurrence = seen.get(edits) ?? 0;
    seen.set(edits, occurrence + 1);
    return { ...node, occurrence };
  });
}
