import { scopeSpread } from './project';
import type { PageSide, SpreadState } from './project';

/** Canvas edits only apply to a state that is still shown when a queued save runs. */
export function editableSpread(sheet: SpreadState | undefined, page?: PageSide): SpreadState | undefined {
  if (!sheet || !!sheet.split !== !!page) return undefined;
  return scopeSpread(sheet, page);
}
