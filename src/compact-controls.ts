import type { Parameter } from './parameters';
// Inline controls fit a toolbar. Everything else keeps its full labelled control in the overflow panel.
export function compactParameter(param: Parameter) {
  return param.type === 'boolean' || param.type === 'integer' || param.type === 'number' || (param.type === 'enum' && param.options.length <= 4);
}

// A bar's row holds this many inline controls; the rest wait under More settings.
export const compactSlots = 4;

// The one rule for a bar's row (CompactRow, and the edit bar's description of it): the first `compactSlots` items that fit
// the row are drawn inline, in order, and every other item, those that fit beyond them included, goes to the overflow.
export function splitCompact<T>(items: readonly T[], fits: (item: T) => boolean): { inline: T[]; overflow: T[] } {
  const inline = items.filter(fits).slice(0, compactSlots);
  return { inline, overflow: items.filter((item) => !inline.includes(item)) };
}
