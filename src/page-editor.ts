import type { Layouts } from './layouts';
import { scopeSpread } from './project';
import type { PageSide, SpreadState } from './project';

export function canSwapPages(sheet: SpreadState, layouts: Layouts): boolean {
  if (!sheet.split) return false;
  return (['left', 'right'] as const).every((side) => {
    const definition = sheet.pages?.[side]?.definition;
    if (!definition) return true;
    const layout = Object.hasOwn(layouts, definition) ? layouts[definition] : undefined;
    const opposite = side === 'left' ? 'right' : 'left';
    return !!layout && layout.span === 'page' && (!layout.sides || layout.sides.includes(opposite));
  });
}

/** Canvas edits only apply to a state that is still shown when a queued save runs. */
export function editableSpread(sheet: SpreadState | undefined, page?: PageSide): SpreadState | undefined {
  if (!sheet || !!sheet.split !== !!page) return undefined;
  return scopeSpread(sheet, page);
}
