import type { LayoutState } from './project';
import { itemSet } from './photo-sets';
import type { SourceRef } from './source-items';

type Declared = { boxes: Readonly<Record<string, { type: string; label?: string; max?: number }>> };
/** A set a drop could not give all its photos to: its ID, label and `max`. */
export type FullSet = { set: string; label: string; max: number };
export type SourcePlan = { boxes: { box: string; source: SourceRef }[]; set?: { id: string; photos: string[] }; full?: FullSet };

/** The photo set a drop target stands for: a set's own ID (its PhotoSetTarget), or the key of one of its items. */
export function dropSet(definition: Declared, state: Pick<LayoutState, 'sets'>, target: string | undefined) {
  if (target === undefined) return undefined;
  const set = Object.hasOwn(definition.boxes, target) ? target : itemSet(state, target);
  return set !== undefined && Object.hasOwn(definition.boxes, set) && definition.boxes[set].type === 'photoSet' ? set : undefined;
}

/** How many sources a plan places. */
export const plannedCount = (plan: SourcePlan) => plan.boxes.length + (plan.set?.photos.length ?? 0);

/** The notice for a drop: what it placed of `total`, and the set it found full, or why it placed nothing. */
export function placementNotice(plan: SourcePlan, total: number, cover: boolean) {
  const full = plan.full && 'photo set ' + plan.full.label + ' is full';
  const placed = plannedCount(plan);
  if (!placed) return full ? 'Photo set ' + plan.full!.label + ' is full: it holds at most ' + plan.full!.max + (plan.full!.max === 1 ? ' photo.' : ' photos.')
    : 'There are no empty matching boxes ' + (cover ? 'on the cover.' : 'in the spread.');
  return 'Placed ' + placed + ' of ' + total + ' assets' + (full ? '; ' + full : '');
}
