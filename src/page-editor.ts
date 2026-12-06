import { boxLabel, keptOutside, shownLayoutStates, stateLayout } from './layouts';
import type { KeptContent, Layouts } from './layouts';
import { itemSet, removeSetItem, setItemKeys } from './photo-sets';
import { boxBase, scopeSpread, scopeState, storedBoxes } from './project';
import type { BoxState, LayoutState, PageSide, SpreadState, StateLocation } from './project';

export const layoutMime = 'application/x-imageflow-layout';
// A photo set kept as a whole (issue 423) is one item: `id` is the set's ID, `items` its items' keys in order, and
// `source` the first item's photo, which stands for it.
export type KeptItem = KeptContent & { displaced?: number; items?: string[]; label?: string };
export type ContentTarget = { box: string; page?: PageSide };
export const locationLabel = (location: StateLocation) => location === 'spread' ? 'on the spread' : 'on the ' + location + ' page';

// Keep the replaced item's index as well as its source and location: two displaced boxes may have the same ID.
// The items of a photo set a state stores while no shown layout shows the set are one entry per set and state, where
// the first of them was. Items beyond the `max` of a set the shown layout does show are listed with the set itself (the
// Inspector's row for it), not here, though asset usage counts them as set aside (`keptOutside`).
export function keptItems(sheet: SpreadState, layouts: Layouts): KeptItem[] {
  const kept = keptOutside(sheet, layouts);
  const shown = shownLayoutStates(sheet).map(({ page }) => page ?? 'spread');
  const sets = new Map<string, KeptItem & { items: string[] }>();
  const memory = kept.filter((item) => !item.replaced).flatMap((item): KeptItem[] => {
    const state = scopeState(sheet, item.location === 'spread' ? undefined : item.location)!;
    const set = itemSet(state, item.id);
    if (set === undefined) return [item];
    if (shown.includes(item.location) && stateLayout(layouts, state.definition)?.boxes[set]?.type === 'photoSet') return [];
    const key = item.location + '\0' + set, entry = sets.get(key);
    if (entry) { entry.items.push(item.id); return []; }
    const whole = { ...item, id: set, items: [item.id], label: boxLabel(layouts, set)?.box ?? set };
    sets.set(key, whole);
    return [whole];
  });
  return [...memory, ...storedBoxes(sheet).flatMap(({ location, box: id, state, displaced }) => {
    if (displaced === undefined || (!state.photo && !state.text)) return [];
    return [{ id, location, kind: state.photo ? 'photo' as const : 'text' as const,
      source: (state.photo ?? state.text)!, replaced: true as const, displaced }];
  })];
}

/** What `inspect_book` reports as kept for a spread: `keptOutside`, where the items of a photo set are grouped as
 * `keptItems` groups them, one entry per set a shown layout does not show (items beyond the `max` of a set it shows are
 * reported with the set, `inspectedSets`). A spread without sets reports exactly what `keptOutside` does. */
export function inspectedKept(sheet: SpreadState, layouts: Layouts): KeptItem[] {
  const wholes = new Map(keptItems(sheet, layouts).flatMap((item) => item.items ? [[item.location + '\0' + item.items[0], item] as const] : []));
  return keptOutside(sheet, layouts).flatMap((item) => {
    if (item.replaced || itemSet(scopeState(sheet, item.location === 'spread' ? undefined : item.location), item.id) === undefined) return [item];
    const whole = wholes.get(item.location + '\0' + item.id);
    return whole ? [whole] : [];
  });
}

/** The photo sets the layouts a spread shows declare, for `inspect_book`: per set its label, `min` and `max`, and its
 * items in order, each as a box reports it (key, photo, crops, parameters) with whether the layout shows it or it is
 * beyond `max`. Empty sets are listed too; sets no shown layout declares are among the kept content instead. */
export function inspectedSets(sheet: SpreadState, layouts: Layouts) {
  return shownLayoutStates(sheet).flatMap(({ page, state }) => { const layout = stateLayout(layouts, state.definition); return Object.entries(layout?.boxes ?? {}).flatMap(([set, box]) => {
    if (box.type !== 'photoSet') return [];
    const items = setItemKeys(layout!, state, set, { beyondMax: true });
    return [{ set, ...(page ? { page } : {}), label: box.label, ...(box.min !== undefined ? { min: box.min } : {}), ...(box.max !== undefined ? { max: box.max } : {}),
      items: items.map((key, index) => ({ box: key, ...state.boxes[key], shown: box.max === undefined || index < box.max })) }];
  }); });
}

// Fixed boxes only: a photo set takes photos by dropping them on it.
export function shownContentTargets(sheet: SpreadState, layouts: Layouts, kind: KeptItem['kind']) {
  return shownLayoutStates(sheet).flatMap(({ page, state }) => Object.entries(layouts[state.definition]?.boxes ?? {})
    .filter(([, box]) => box.type === (kind === 'photo' ? 'photo' : 'markdown'))
    .map(([box, declaration]) => ({ box, ...(page ? { page } : {}), label: declaration.label,
      source: kind === 'photo' ? state.boxes[box]?.photo : state.boxes[box]?.text })));
}

function sourceState(sheet: SpreadState, item: KeptItem): BoxState | undefined {
  const displaced = item.displaced === undefined ? undefined : sheet.displaced?.[item.displaced];
  if (item.displaced !== undefined && (!displaced || displaced.from !== item.location || displaced.box !== item.id)) return;
  const state = displaced?.state ?? scopeState(sheet, item.location === 'spread' ? undefined : item.location)?.boxes[item.id];
  return state && (item.kind === 'photo' ? state.photo : state.text) === item.source ? state : undefined;
}
const assignment = (state: BoxState) => state.photo ? { photo: state.photo, ...(state.focus ? { focus: structuredClone(state.focus) } : {}),
    ...(state.rotation ? { rotation: state.rotation } : {}), ...(state.mirror ? { mirror: state.mirror } : {}) }
  : state.text ? { text: state.text } : {};

// Place in... swaps assignments, as dragging content does. Box settings stay with their IDs; crops are reset for
// the destination's frame. A replaced item remains replaced only when it receives an occupied destination back.
export function placeKeptContent(sheet: SpreadState, from: KeptItem, to: ContentTarget): string | undefined {
  // A whole photo set has no box to go to: it shows again in a layout with the set.
  if (from.items) return;
  const source = sourceState(sheet, from);
  const destination = scopeState(sheet, to.page);
  if (!source || !destination || (from.displaced === undefined && from.location === (to.page ?? 'spread') && from.id === to.box)) return;
  const occupant = destination.boxes[to.box] ?? { params: {} };
  const outgoing = occupant.photo ?? occupant.text;
  destination.boxes[to.box] = { ...boxBase(occupant), ...assignment(source) };
  if (from.displaced !== undefined) {
    if (outgoing) sheet.displaced![from.displaced] = { from: to.page ?? 'spread', box: to.box, state: { ...boxBase(occupant), ...assignment(occupant) } };
    else {
      sheet.displaced!.splice(from.displaced, 1);
      if (!sheet.displaced!.length) delete sheet.displaced;
    }
  } else {
    const origin = scopeState(sheet, from.location === 'spread' ? undefined : from.location)!;
    origin.boxes[from.id] = { ...boxBase(source), ...assignment(occupant) };
  }
  return outgoing;
}

export function discardKeptContent(sheet: SpreadState, item: KeptItem): boolean {
  // A whole photo set: each of its items still in the set, in one edit (one Undo step).
  if (item.items) {
    const state = scopeState(sheet, item.location === 'spread' ? undefined : item.location);
    return !!state && item.items.filter((key) => itemSet(state, key) === item.id).map((key) => removeSetItem(state, key)).length > 0;
  }
  const source = sourceState(sheet, item);
  if (!source) return false;
  if (item.displaced !== undefined) {
    sheet.displaced!.splice(item.displaced, 1);
    if (!sheet.displaced!.length) delete sheet.displaced;
  } else scopeState(sheet, item.location === 'spread' ? undefined : item.location)!.boxes[item.id] = boxBase(source);
  return true;
}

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

/** `scopeSpread`'s view of a page is a copy, whose `sets` property is its own: a set the view adds, or removes last,
 * would not reach the page. This writes the view's `sets` back to the page it shows. */
export function keepSets(sheet: SpreadState | undefined, page: PageSide | undefined, view: Pick<LayoutState, 'sets'>) {
  const state = page && sheet?.pages?.[page];
  if (!state || state === view || state.sets === view.sets) return;
  if (view.sets) state.sets = view.sets;
  else delete state.sets;
}

/** Canvas edits only apply to a state that is still shown when a queued save runs. */
export function editableSpread(sheet: SpreadState | undefined, page?: PageSide): SpreadState | undefined {
  if (!sheet || !!sheet.split !== !!page) return undefined;
  return scopeSpread(sheet, page);
}
