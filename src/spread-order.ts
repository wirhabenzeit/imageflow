import { layoutFootprint } from './layouts';
import { spanAllowedAt } from './format';
import type { PrintFormat } from './format';
import type { TemplateInfo } from './template-info';
import type { SpreadState } from './project';

type Book = { spreads: TemplateInfo['spreads']; format: Pick<PrintFormat, 'structure'> };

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
