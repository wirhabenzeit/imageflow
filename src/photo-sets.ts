// Photo sets (issue 423, book format 7). A layout may declare a box of type `photoSet`, an ordered list of photos. A
// state stores each set's items in `sets[setId]`, by box key, and each item as an ordinary photo box state in `boxes`
// (src/project.ts). Code that pairs a layout's declared boxes with a state reads them through `expandedBoxes`, which
// replaces each set by one photo box per item, so crops, focus, orientation and sources apply to an item as to a box.
// Membership comes from `sets` only: an item's key is never parsed.

import { boxBase } from './project';
import type { BoxState } from './project';

type Declaration = { type: string };
type SetDeclaration = { type: 'photoSet'; label?: string; min?: number; max?: number };
type Declared<D> = { boxes: Readonly<Record<string, D>> };
/** A set item as a box declaration: a photo box with the set's label (and its position) and parameters. */
export type SetItemDeclaration<D> = D extends { type: 'photoSet' } ? Omit<D, 'type' | 'min' | 'max'> & { type: 'photo'; set: string; index: number } : never;
/** A box `expandedBoxes` returns: a fixed box as declared, or a set item. */
export type ExpandedBox<D> = Exclude<D, { type: 'photoSet' }> | SetItemDeclaration<D>;
type WithSets = { sets?: Readonly<Record<string, readonly string[]>> };
/** Whether set items beyond the set's `max` count. A layout shows the first `max` items only; the rest stay stored and
 * the Book check warns, so commands that fix that warning must still address them (`beyondMax: true`). */
export type SetReach = { beyondMax?: boolean };

const own = <T,>(record: Readonly<Record<string, T>>, key: string) => Object.hasOwn(record, key) ? record[key] : undefined;
const isSet = (declared: Declaration): declared is Declaration & SetDeclaration => declared.type === 'photoSet';

function itemDeclaration<D extends Declaration>(set: D & SetDeclaration, id: string, index: number) {
  const { type: _type, min: _min, max: _max, ...rest } = set;
  // "Phone photos 3": what the editor names an item by, as it names a box by its label.
  return { ...rest, ...(set.label !== undefined ? { label: set.label + ' ' + (index + 1) } : {}), type: 'photo', set: id, index } as unknown as SetItemDeclaration<D>;
}

/** The set (by ID) whose items include the box key, if any. Tolerates a malformed `sets`, as sync merge reads raw JSON. */
export function itemSet(state: WithSets | undefined, key: string): string | undefined {
  const sets = state?.sets;
  if (!sets || typeof sets !== 'object') return undefined;
  return Object.keys(sets).find((id) => Array.isArray(sets[id]) && sets[id].includes(key));
}

/**
 * A layout's boxes for one state, keyed by box key: fixed boxes as declared, and in place of each photo set one photo
 * box per item of `state.sets[setId]`, in order. Items beyond the set's `max` are left out unless `beyondMax`. A fixed
 * box keeps its ID should an item key equal it (`newSetItemKey` never makes one). A layout without sets returns its own
 * `boxes`, so a book without sets reads exactly what it read before.
 */
export function expandedBoxes<D extends Declaration>(definition: Declared<D>, state: WithSets | undefined, { beyondMax = false }: SetReach = {}): Readonly<Record<string, ExpandedBox<D>>> {
  if (!Object.values(definition.boxes).some(isSet)) return definition.boxes as Readonly<Record<string, ExpandedBox<D>>>;
  const boxes: Record<string, ExpandedBox<D>> = {};
  for (const [id, declared] of Object.entries(definition.boxes)) {
    if (!isSet(declared)) { boxes[id] = declared as ExpandedBox<D>; continue; }
    const members = own(state?.sets ?? {}, id) ?? [];
    (beyondMax || declared.max === undefined ? members : members.slice(0, declared.max)).forEach((key, index) => {
      if (!Object.hasOwn(definition.boxes, key)) boxes[key] = itemDeclaration(declared, id, index);
    });
  }
  return boxes;
}

/** The keys of the items of set `setId` a layout shows in a state, in order, as `expandedBoxes` expands them; none when
 * the layout declares no such set. */
export function setItemKeys(definition: Declared<Declaration>, state: WithSets | undefined, setId: string, { beyondMax = false }: SetReach = {}): readonly string[] {
  const declared = own(definition.boxes, setId);
  if (!declared || !isSet(declared)) return [];
  const members = own(state?.sets ?? {}, setId) ?? [];
  return (beyondMax || declared.max === undefined ? members : members.slice(0, declared.max)).filter((key) => !Object.hasOwn(definition.boxes, key));
}

/** The declaration of one box key in a state: a fixed box, or a set item (`expandedBoxes`, with the same reach). A set's
 * own ID is no box key, so it has none. */
export function boxDeclaration<D extends Declaration>(layout: Declared<D> | undefined, state: WithSets | undefined, boxId: string,
  { beyondMax = false }: SetReach = {}): ExpandedBox<D> | undefined {
  if (!layout) return undefined;
  const declared = own(layout.boxes, boxId);
  if (declared) return isSet(declared) ? undefined : declared as ExpandedBox<D>;
  const set = itemSet(state, boxId);
  const container = set === undefined ? undefined : own(layout.boxes, set);
  if (!container || !isSet(container)) return undefined;
  const index = state!.sets![set!].indexOf(boxId);
  return beyondMax || container.max === undefined || index < container.max ? itemDeclaration(container, set!, index) : undefined;
}

type KeyedState = { boxes: Readonly<Record<string, unknown>> } & WithSets;
/** The layouts and the spread a new item key must not collide with (`newSetItemKey`). */
export type KeyLayouts = Readonly<Record<string, { boxes: Readonly<Record<string, unknown>> }>>;
export type KeySpread = KeyedState & { pages?: { left?: KeyedState; right?: KeyedState }; displaced?: readonly { box: string }[] };
/**
 * A new item key for set `setId`: the set ID, a hyphen and 8 random base36 characters. It collides with no box ID any
 * layout declares and no key any state of the spread holds (its own and both pages', replaced content included), so
 * two Macs adding items at once do not collide in a sync merge and a merge of two pages can concatenate their sets
 * without re-keying. `taken` adds keys the caller is about to use, such as earlier items of one batch.
 */
export function newSetItemKey(setId: string, layouts: KeyLayouts, spread: KeySpread, taken: Iterable<string> = []): string {
  const used = new Set(taken);
  for (const layout of Object.values(layouts)) for (const id of Object.keys(layout.boxes)) used.add(id);
  for (const state of [spread, spread.pages?.left, spread.pages?.right]) if (state) {
    for (const key of Object.keys(state.boxes)) used.add(key);
    for (const members of Object.values(state.sets ?? {})) for (const key of members) used.add(key);
  }
  for (const { box } of spread.displaced ?? []) used.add(box);
  for (;;) {
    const key = setId + '-' + Array.from(crypto.getRandomValues(new Uint8Array(8)), (byte) => (byte % 36).toString(36)).join('');
    if (!used.has(key)) return key;
  }
}

/**
 * Removes a set item from a state, in place: its box state, its key from its set, the set's entry once it has no items
 * and `sets` once it has no entries. An item always holds a photo, so whatever takes an item's photo away calls this
 * rather than emptying the box. Returns whether the key was an item; a fixed box is left to the caller.
 */
export function removeSetItem(state: { boxes: Record<string, unknown>; sets?: Record<string, string[]> }, key: string): boolean {
  const set = itemSet(state, key);
  if (set === undefined) return false;
  delete state.boxes[key];
  const members = state.sets![set].filter((member) => member !== key);
  if (members.length) state.sets![set] = members;
  else delete state.sets![set];
  if (!Object.keys(state.sets!).length) delete state.sets;
  return true;
}

type ItemsState = { boxes: Record<string, BoxState>; sets?: Record<string, string[]> };

/** Takes the photo out of box `key` of a state, in place: a set item is removed (an item always holds a photo), a fixed
 * box keeps its parameters and is left empty, as before sets. Every editor path that removes a photo goes through here. */
export function takePhotoOut(state: ItemsState, key: string) {
  if (!removeSetItem(state, key) && state.boxes[key]) state.boxes[key] = boxBase(state.boxes[key]);
}

/** How many more items set `setId` of a state takes: its `max` less every item it stores, those beyond `max` included,
 * so a set already over the limit takes none. Unlimited without a `max`. */
export function setRoom(declared: { max?: number } | undefined, state: WithSets | undefined, setId: string) {
  return declared?.max === undefined ? Infinity : Math.max(0, declared.max - (own(state?.sets ?? {}, setId)?.length ?? 0));
}

/**
 * Appends items to set `setId` of a state, in place, each an ordinary photo box state (`content`: the photo, and the
 * focus and orientation a moved photo brings), under a new key (`newSetItemKey`, against `layouts` and every state of
 * `spread`, which holds `state`). Returns the new keys in order. The caller has checked the room (`setRoom`).
 */
export function appendSetItems(state: ItemsState, setId: string, content: readonly (Partial<BoxState> & { photo: string })[],
  layouts: KeyLayouts, spread: KeySpread): string[] {
  const keys: string[] = [];
  for (const item of content) {
    const key = newSetItemKey(setId, layouts, spread, keys);
    state.boxes[key] = { params: {}, ...item };
    keys.push(key);
  }
  if (keys.length) (state.sets ??= {})[setId] = [...(state.sets[setId] ?? []), ...keys];
  return keys;
}

/** Swaps two items of one set in its order, in place; their box states, parameters and crops included, stay with their
 * keys. Returns false, changing nothing, unless both are items of the same set of the state. */
export function swapSetItems(state: WithSets & { sets?: Record<string, string[]> }, a: string, b: string) {
  const set = itemSet(state, a);
  if (set === undefined || a === b || itemSet(state, b) !== set) return false;
  const order = [...state.sets![set]], i = order.indexOf(a), j = order.indexOf(b);
  [order[i], order[j]] = [order[j], order[i]];
  state.sets![set] = order;
  return true;
}

/**
 * The Book check's findings about the photo sets of a layout in a state: a set with fewer items than its `min`, or more
 * than its `max`, counting the items beyond `max` that it keeps but does not show (as rejected values are kept). A set
 * never counts as an empty photo box. A finding names its set as `box`, as an empty photo box's names the box, so two sets
 * of a spread with the same warning stay apart and a finding can point at the set on the page. `place` names the spread or page in suggestions, as `on <spread>`.
 */
export function setCountFindings(definition: Declared<Declaration>, state: WithSets | undefined, place: string) {
  const findings: { code: 'photo-set-below-min' | 'photo-set-over-max'; box: string; message: string; details: Record<string, string | number>; suggestion: string }[] = [];
  const photos = (n: number) => n + (n === 1 ? ' photo' : ' photos');
  for (const [set, declared] of Object.entries(definition.boxes)) {
    if (!isSet(declared)) continue;
    const label = declared.label ?? set, count = setItemKeys(definition, state, set, { beyondMax: true }).length;
    if (declared.min !== undefined && count < declared.min) findings.push({ code: 'photo-set-below-min', box: set,
      message: 'Photo set ' + label + ' has ' + photos(count) + ', fewer than the ' + declared.min + ' it needs.',
      details: { set, count, min: declared.min }, suggestion: 'Add ' + photos(declared.min - count) + ' to photo set ' + set + ' ' + place + ', or choose a layout without it.' });
    if (declared.max !== undefined && count > declared.max) findings.push({ code: 'photo-set-over-max', box: set,
      message: 'Photo set ' + label + ' has ' + photos(count) + ', but the layout shows only the first ' + declared.max + '.',
      details: { set, count, max: declared.max }, suggestion: 'Remove ' + photos(count - declared.max) + ' from photo set ' + set + ' ' + place + ', or choose a layout that shows more.' });
  }
  return findings;
}
