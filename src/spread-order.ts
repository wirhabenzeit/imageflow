import { layoutFootprint } from './layouts';
import { hasSingleEnds, spanAllowedAt } from './format';
import type { PrintFormat, Span } from './format';
import type { TemplateInfo } from './desktop';
import type { SpreadState } from './project';

type Book = { spreads: TemplateInfo['spreads']; format: Pick<PrintFormat, 'structure'> };

// Why a new spread of this span cannot go at `position` (0 = before the first), or undefined when it can. Where the
// format requires a single opening and closing page, nothing goes before the opening page or after the closing page,
// and a page layout only goes first or last, on a side it allows; a book still missing an end page may get it. Other
// formats take any fitting span anywhere (layoutChoices and spanFits decide what fits).
export function insertionProblem(spreads: SpreadState[], position: number, span: Span, template: Book, sides?: readonly ('left' | 'right')[]) {
  if (!hasSingleEnds(template.format)) return undefined;
  const spanOf = (spread: SpreadState | undefined, side: 'left' | 'right') => {
    if (!spread) return undefined;
    const { span } = layoutFootprint(spread, template.spreads);
    return span === 'page' ? side : span;
  };
  const first = spanOf(spreads[0], 'right'), last = spanOf(spreads.at(-1), spreads.length === 1 ? 'right' : 'left');
  if (span === 'page') {
    if (position === 0 && first !== 'right' && (!sides || sides.includes('right'))) return undefined;
    if (spreads.length && position === spreads.length && last !== 'left' && (!sides || sides.includes('left'))) return undefined;
    return 'A page layout can only open or close this book on a side it allows.';
  }
  if (position === 0) return 'The book must open on a single right page, so nothing can go before ' + (first === 'right' ? 'it.' : 'its first spread.');
  if (position === spreads.length && last === 'left') return 'The book must close on a single left page, so nothing can go after it.';
  return undefined;
}

// Both the buttons and drag/drop use final indices (after removing the moving spread).
export function spreadOrder(spreads: SpreadState[], id: string, target: number, template: Book) {
  const start = spreads.findIndex((spread) => spread.id === id);
  if (start < 0 || !Number.isInteger(target) || target < 0 || target >= spreads.length || start === target) return;
  const ordered = [...spreads];
  const [item] = ordered.splice(start, 1);
  ordered.splice(target, 0, item);
  const allowed = (spread: SpreadState, index: number) =>
    spanAllowedAt(layoutFootprint(spread, template.spreads).span, index, spreads.length, template.format, layoutFootprint(spread, template.spreads).sides);
  const misplaced = new Set(spreads.filter((spread, index) => !allowed(spread, index)).map(({ id }) => id));
  // Existing problems must not freeze the book: allow partial repairs and unrelated moves. Track the affected
  // spreads, rather than just counting errors, so fixing one cannot displace a previously valid end page.
  // Page-count errors are unchanged by a move and do not affect its allowed destinations.
  if (ordered.some((spread, index) => !allowed(spread, index) && !misplaced.has(spread.id))) return;
  return ordered;
}

// Move a selection as a set, preserving book order within it. Existing invalid ends do not freeze unrelated moves.
export function spreadSelectionOrder(spreads: SpreadState[], ids: readonly string[], direction: 'up' | 'down' | 'start' | 'end', template: Book) {
  const selected = new Set(ids);
  const allowed = (spread: SpreadState, index: number) => spanAllowedAt(layoutFootprint(spread, template.spreads).span, index, spreads.length, template.format, layoutFootprint(spread, template.spreads).sides);
  const misplaced = new Set(spreads.filter((spread, i) => !allowed(spread, i)).map(({ id }) => id));
  const valid = (ordered: SpreadState[]) => !ordered.some((spread, i) => !allowed(spread, i) && !misplaced.has(spread.id));
  let ordered = [...spreads];
  if (direction === 'up') {
    for (let i = 1; i < ordered.length; i++) if (selected.has(ordered[i].id) && !selected.has(ordered[i - 1].id)) [ordered[i - 1], ordered[i]] = [ordered[i], ordered[i - 1]];
  } else if (direction === 'down') {
    for (let i = ordered.length - 2; i >= 0; i--) if (selected.has(ordered[i].id) && !selected.has(ordered[i + 1].id)) [ordered[i + 1], ordered[i]] = [ordered[i], ordered[i + 1]];
  } else {
    const moving = spreads.filter(({ id }) => selected.has(id)), remaining = spreads.filter(({ id }) => !selected.has(id));
    // Position rules distinguish only the opening, interior and closing. All interior insertions
    // leave the same two ends in place, so test only the nearest one, even for a long book.
    const last = remaining.length;
    const positions = direction === 'start' ? [0] : [last];
    if (last > 1) positions.push(direction === 'start' ? 1 : last - 1);
    for (const i of positions) {
      ordered = [...remaining.slice(0, i), ...moving, ...remaining.slice(i)];
      if (valid(ordered)) break;
    }
  }
  if (!valid(ordered) || ordered.every((spread, i) => spread.id === spreads[i].id)) return;
  return ordered;
}

/** What moving one spread can do: whether any other position takes it, and what `spreadSelectionOrder` does for it alone. */
export type SpreadMoves = { movable: boolean; up: boolean; down: boolean; start: boolean; end: boolean };

/**
 * The moves of every spread, by index, as asking `spreadOrder` for each target and `spreadSelectionOrder` for each
 * direction would tell, in time linear in the book's length. A position rule distinguishes only the opening, the interior
 * and the closing, and a move shifts the spreads between its two positions by one. So only the moved spread and the two at
 * either end of the book can come under another rule, and one interior target stands for all of them.
 */
export function spreadMoves(spreads: SpreadState[], template: Book): SpreadMoves[] {
  const count = spreads.length;
  const footprints = spreads.map((spread) => layoutFootprint(spread, template.spreads));
  const allowed = (spread: number, at: number) => spanAllowedAt(footprints[spread].span, at, count, template.format, footprints[spread].sides);
  const misplaced = footprints.map((_, index) => !allowed(index, index));
  const ends = [0, 1, count - 2, count - 1].filter((index) => index >= 0 && index < count);
  const valid = (from: number, to: number) => [from, ...ends].every((spread) => misplaced[spread] || allowed(spread,
    spread === from ? to : spread < from && spread >= to ? spread + 1 : spread > from && spread <= to ? spread - 1 : spread));
  return spreads.map((_, from) => {
    const can = (to: number) => to >= 0 && to < count && to !== from && valid(from, to);
    // The nearest position to that end which the format allows; where that is its own place, there is nothing to do.
    const nearest = (positions: number[]) => positions.find((to) => to === from || valid(from, to));
    const start = nearest(count > 2 ? [0, 1] : [0]), end = nearest(count > 2 ? [count - 1, count - 2] : [count - 1]);
    return { movable: [0, 1, 2, count - 2, count - 1].some(can), up: can(from - 1), down: can(from + 1),
      start: start !== undefined && start !== from, end: end !== undefined && end !== from };
  });
}
