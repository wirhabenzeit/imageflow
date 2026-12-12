import { spreadCommands } from './desktop';
import type { BookMenuState, SpreadCommand, TemplateInfo } from './desktop';
import { editorLayoutsAt, firstEditorLayouts } from './editing';
import { hasFacingPages, hasSingleEnds } from './format';
import type { pageSequence } from './format';
import { layoutFootprint } from './layouts';
import { canSwapPages } from './page-editor';
import type { SpreadState } from './project';
import { spreadSelectionOrder } from './spread-order';

export function isSpreadCommand(id: string): id is SpreadCommand {
  return (spreadCommands as readonly string[]).includes(id);
}

export function insertionAfter(item: SpreadState, list: SpreadState[], template: TemplateInfo) {
  const position = list.findIndex(entry => entry.id === item.id);
  const closing = hasSingleEnds(template.format) && list.length > 1 && position === list.length - 1 &&
    layoutFootprint(list[position], template.spreads).span === 'page';
  return closing ? position : position + 1;
}

type Book = { spreads: SpreadState[]; template?: TemplateInfo; sequence?: ReturnType<typeof pageSequence> };

export function canSwapPagesOf({ spreads, template, sequence }: Book, id: string) {
  const at = spreads.findIndex(item => item.id === id);
  return at >= 0 && !!template && hasFacingPages(template.format) && sequence?.spreads[at]?.span === 'spread' && canSwapPages(spreads[at], template.spreads);
}

// The anchor determines where New Spread inserts. A selected asset leaves that insertion point in place,
// but no spread is selected for deletion, duplication, moves or page swaps.
export function spreadCommandState(book: Book, anchor: SpreadState | undefined, ids: string[], cover = false) {
  const { spreads, template, sequence } = book;
  const selection = new Set(ids);
  const chosen = !cover && ids.length > 0 && spreads.filter(({ id }) => selection.has(id)).length === ids.length;
  const layouts = !cover && template && (anchor ? editorLayoutsAt(template.spreads, template.format,
    { index: insertionAfter(anchor, spreads, template), count: spreads.length + 1 }) : firstEditorLayouts(template.spreads, template.format));
  const fixedEnd = template && hasSingleEnds(template.format) && spreads.some(({ id }, i) =>
    selection.has(id) && ['left', 'right'].includes(sequence?.spreads[i]?.span ?? ''));
  const movable = (direction: 'up' | 'down' | 'start' | 'end') =>
    chosen && !!template && !!spreadSelectionOrder(spreads, ids, direction, template);
  const enabled: BookMenuState['enabled'] = {
    'add-spread': !!layouts && layouts.length > 0,
    'duplicate-spread': chosen && !!template && !fixedEnd,
    'delete-spread': chosen,
    'move-spread-up': movable('up'),
    'move-spread-down': movable('down'),
    'move-spread-start': movable('start'),
    'move-spread-end': movable('end'),
    'swap-pages': chosen && ids.length === 1 && canSwapPagesOf(book, ids[0]),
  };
  return { enabled, selectionCount: chosen ? ids.length : 0 };
}
