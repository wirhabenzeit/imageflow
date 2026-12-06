import { boxBase, scopeState } from './project';
import type { LayoutState, PageSide, SpreadState } from './project';
import { appendSetItems, itemSet, setRoom } from './photo-sets';
import type { KeyLayouts, KeySpread } from './photo-sets';
import type { SourceRef } from './source-items';

// A drop may explicitly replace its target. Additional assets only fill empty compatible boxes.
export function sourcePlacements(boxes: Record<string, { type: string }>, saved: SpreadState['boxes'], sources: SourceRef[], firstBox?: string) {
  const available = Object.entries(boxes).filter(([id]) => id === firstBox || (!saved[id]?.photo && !saved[id]?.text));
  if (firstBox) available.sort(([a], [b]) => a === firstBox ? -1 : b === firstBox ? 1 : 0);
  return sources.flatMap((source) => {
    const at = available.findIndex(([, box]) => box.type === (source.kind === 'photo' ? 'photo' : 'markdown'));
    return at < 0 ? [] : [{ box: available.splice(at, 1)[0][0], source }];
  });
}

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

/**
 * Where a drop of sources on a layout goes (issue 423). A drop on a photo set, on one of its items or on its target,
 * appends the photos to it and never replaces an item; texts fill empty Markdown boxes. Any other drop places as before
 * (`sourcePlacements`: the box it landed on first, then empty matching boxes) and appends the photos left over to the
 * first set of the layout with room. A set takes photos up to its `max`, counting the items it keeps beyond it; what
 * does not fit is not placed, and `full` names the set. A layout without sets places exactly as before.
 */
export function sourcePlan(definition: Declared, state: Pick<LayoutState, 'boxes' | 'sets'>, sources: SourceRef[], target?: string): SourcePlan {
  const set = dropSet(definition, state, target);
  const photos = (refs: SourceRef[]) => refs.filter(({ kind }) => kind === 'photo').map(({ id }) => id);
  if (set !== undefined) return { boxes: sourcePlacements(definition.boxes, state.boxes, sources.filter(({ kind }) => kind !== 'photo')), ...fill(set, photos(sources)) };
  const boxes = sourcePlacements(definition.boxes, state.boxes, sources, target);
  const left = photos(sources.filter((source) => !boxes.some((placed) => placed.source === source)));
  const sets = Object.keys(definition.boxes).filter((id) => definition.boxes[id].type === 'photoSet');
  if (!left.length || !sets.length) return { boxes };
  return { boxes, ...fill(sets.find((id) => setRoom(definition.boxes[id], state, id) > 0) ?? sets[0], left) };

  function fill(id: string, wanted: string[]): Pick<SourcePlan, 'set' | 'full'> {
    const declared = definition.boxes[id], room = setRoom(declared, state, id);
    const taken = wanted.slice(0, room);
    return { ...(taken.length ? { set: { id, photos: taken } } : {}),
      ...(taken.length < wanted.length ? { full: { set: id, label: declared.label ?? id, max: declared.max! } } : {}) };
  }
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

/** Applies a plan to a state, in place (`spread` holds the state, for new item keys). */
export function applySourcePlan(state: LayoutState, plan: SourcePlan, layouts: KeyLayouts, spread: KeySpread) {
  for (const { box, source } of plan.boxes) state.boxes[box] = { ...boxBase(state.boxes[box]), ...(source.kind === 'photo' ? { photo: source.id } : { text: source.id }) };
  if (plan.set) appendSetItems(state, plan.set.id, plan.set.photos.map((photo) => ({ photo })), layouts, spread);
}

/**
 * Places what an import brought in a box it targeted (`Replace Photo…`, or files dropped on a box), in place: the first
 * source replaces the box's content, as ever, also an item's; a target that is a photo set of the state's layout (by
 * `layouts`, as the editor last rendered them) takes every imported photo as new items, up to its `max`. Returns how
 * many it placed and the set it appended to, or undefined without the state.
 */
export function placeImported(sheet: SpreadState, page: PageSide | undefined, box: string, kind: 'photo' | 'markdown', ids: readonly string[],
  layouts?: Readonly<Record<string, Declared>>): { placed: number; set?: string } | undefined {
  const state = scopeState(sheet, page);
  if (!state) return undefined;
  const layout = state.definition === undefined || !layouts || !Object.hasOwn(layouts, state.definition) ? undefined : layouts[state.definition];
  const set = kind === 'photo' && layout ? dropSet(layout, state, box) : undefined;
  if (set === undefined || set !== box) {
    state.boxes[box] = { ...boxBase(state.boxes[box]), ...(kind === 'photo' ? { photo: ids[0] } : { text: ids[0] }) };
    return { placed: 1 };
  }
  const photos = ids.slice(0, setRoom(layout!.boxes[set], state, set));
  appendSetItems(state, set, photos.map((photo) => ({ photo })), layouts!, sheet);
  return { placed: photos.length, set };
}
