// The boxes and elements of a sheet as what an editor opens for, and the order in which Tab goes through its nodes.
import { textEditorOwner } from '../../../src/inline-text';
import { ownerEditPaths } from '../../../src/inspector-model';
import type { PageSide } from '../../../src/project';
import { declarationOf, stateOf, templateOf } from './view';
import type { SheetView, Target } from './view';

export type Owner = { type: 'photo' | 'markdown' | 'element'; id: string; page?: PageSide };

/** What the layout declares for a box or element. An item beyond its set's `max` has a declaration too, though it is not drawn. */
export function ownerDeclaration(view: SheetView, spread: string, { type, id, page }: Owner) {
  if (type !== 'element') return declarationOf(view, { spread, page, box: id }, true);
  const elements = templateOf(view, spread)?.spreads[stateOf(view, spread, page)?.definition ?? '']?.elements;
  return elements && Object.hasOwn(elements, id) ? elements[id] : undefined;
}

/** The node a box or element is edited through: its own mark, which others can share the place of; else its rectangle
 * with nothing marked, for what the app itself puts in a box. One that the layout does not draw is in the corner of the
 * sheet, with all it declares. */
export function ownerTarget(view: SheetView, spread: string, owner: Owner): Target | undefined {
  const { geometry } = view, { id, page } = owner, type = owner.type === 'element' ? 'element' as const : 'box' as const;
  const declared = ownerDeclaration(view, spread, owner);
  if (!declared) return undefined;
  const own = geometry?.targets.find((target) => target.spread === spread && target.page === page && target.owner?.type === type && target.owner.id === id);
  if (own) return own;
  const at = { spread, ...(page ? { page } : {}), occurrence: 0, owner: { type, id } };
  const rect = geometry?.boxes.find((box) => box.spread === spread && box.page === page && box.id === id && (box.type === 'element') === (type === 'element'));
  if (rect) return { ...at, x: rect.x, y: rect.y, width: rect.width, height: rect.height, edits: [] };
  const sheet = geometry?.sheets.find((item) => item.spread === spread);
  return sheet && { ...at, x: sheet.x + 12, y: sheet.y + 12, width: 0, height: 0, hidden: true, edits: ownerEditPaths(type, id, declared.parameters) };
}

/** The editor the template brings for an element. */
export const elementEditorOf = (view: SheetView, spread: string, element: string, page?: PageSide) => {
  const declared = ownerDeclaration(view, spread, { type: 'element', id: element, page });
  return declared && 'editor' in declared ? declared.editor : undefined;
};

/** The template's editor that is the only place a marked text is edited. */
export function textOwnerOf(view: SheetView, { spread, page, edits }: Target) {
  const template = templateOf(view, spread), layout = stateOf(view, spread, page)?.definition;
  return template && layout !== undefined && edits.length === 1 ? textEditorOwner(template, layout, edits[0]) : undefined;
}

/** The node that Tab goes to from the one with `key`, in reading order; around the end to the first. */
export function nextNode<T extends { x: number; y: number }>(nodes: readonly T[], isAt: (node: T) => boolean, direction: 1 | -1): T | undefined {
  const order = [...nodes].sort((a, b) => Math.abs(a.y - b.y) > 4 ? a.y - b.y : a.x - b.x);
  return order[(order.findIndex(isAt) + direction + order.length) % order.length];
}
