import { coverInstance, scopeState, sheetIn, storedBoxes } from './project';
import type { LayoutState, PageSide, Project, ProjectFiles, SpreadState, Values } from './project';
import { resolveValue } from './parameters';
import type { Parameter, Parameters } from './parameters';
import { shownBoxes } from './layouts';
import { boxDeclaration } from './photo-sets';
import { hasFacingPages, spanAllowedAt, spanRequiredAt } from './format';
import type { PrintFormat } from './format';
import type { LayoutBoxes, Layouts } from './layouts';

/** An edit of the book's files, in place. */
export type Edit = (files: ProjectFiles) => void;

export function newSpread(definition: string): SpreadState {
  return { id: crypto.randomUUID(), definition, params: {}, boxes: {}, elements: {} };
}

export type OpeningPageInput = { layout?: string; params?: Values };
export type OpeningSpreadInput = { layout: string; params?: Values } | { pages: Partial<Record<PageSide, OpeningPageInput>> };
/** Materialize the template's starting units, with independent records and fresh sheet IDs. */
export function openingSpreadStates(template: { openingSpreads?: readonly OpeningSpreadInput[]; spreads: Layouts }): SpreadState[] {
  return (template.openingSpreads ?? []).map((entry) => {
    if ('layout' in entry) return { ...newSpread(entry.layout), params: structuredClone(entry.params ?? {}) };
    // A sheet shown as pages still needs a declared layout as its own `definition`, as `newEditorSpread` gives it.
    // It is not shown; it only names the state a later merge starts from, so a sheet of two blank pages takes the
    // template's first layout rather than an ID the template may not declare (or may declare for something else).
    const definition = entry.pages.left?.layout ?? entry.pages.right?.layout ?? Object.keys(template.spreads)[0];
    const pages = Object.fromEntries(Object.entries(entry.pages).map(([side, page]) => [side, {
      ...(page.layout ? { definition: page.layout } : {}), params: structuredClone(page.params ?? {}), boxes: {}, elements: {},
    }]));
    return { ...newSpread(definition), split: true, pages };
  });
}

/** The layouts that can be the first spread of an empty book: facing pages, or a single right page where the format allows one. */
export function firstSpreadLayouts(layouts: Layouts, format: PrintFormat) {
  // Counted as the first of several, so a closing left page is not offered as the start of a book.
  return Object.entries(layouts).filter(([, layout]) => spanAllowedAt(layout.span ?? 'spread', 0, 2, format, layout.sides)).map(([id]) => id);
}

// Editor insertion can compose two page designs into a sheet, so a facing template needs no dummy spread
// layout just to create a book. Commands keep their narrower `firstSpreadLayouts`/insert_spread contract.
export function editorLayoutsAt(layouts: Layouts, format: PrintFormat, position: { index: number; count: number }) {
  const required = spanRequiredAt(position.index, position.count, format);
  return Object.keys(layouts).filter((id) => {
    const layout = layouts[id];
    if (hasFacingPages(format) && required === 'spread' && layout.span === 'page') {
      return !layout.sides || layout.sides.includes('left') || layout.sides.includes('right');
    }
    return spanAllowedAt(layout.span, position.index, position.count, format, layout.sides);
  });
}

export const firstEditorLayouts = (layouts: Layouts, format: PrintFormat) => editorLayoutsAt(layouts, format, { index: 0, count: 2 });

/** A fresh editor unit at this position. Page designs on full sheets start on their first allowed side, facing a
 * blank page; end pages and formats without facing pages keep the ordinary, unsplit single-page representation. */
export function newEditorSpread(definition: string, layouts: Layouts, format: PrintFormat,
  position: { index: number; count: number }): SpreadState | undefined {
  if (!Object.hasOwn(layouts, definition) || !editorLayoutsAt(layouts, format, position).includes(definition)) return;
  const sheet = newSpread(definition);
  if (hasFacingPages(format) && spanRequiredAt(position.index, position.count, format) === 'spread' && layouts[definition].span === 'page') {
    const side = !layouts[definition].sides || layouts[definition].sides.includes('left') ? 'left' : 'right';
    sheet.split = true;
    sheet.pages = { [side]: { definition, params: {}, boxes: {}, elements: {} } };
  }
  return sheet;
}

/**
 * A new, empty sheet after `previous` that continues it, as New Spread makes: the same spread layout, or on a sheet
 * shown as two pages the same page layouts, so a sequence such as a route page beside its story goes on. Undefined
 * when that does not fit at `position`, and after a single opening or closing page, which a book has only once; the
 * caller then takes the first layout that fits.
 */
export function continuedSpread(previous: SpreadState, layouts: Layouts, format: PrintFormat,
  position: { index: number; count: number }): SpreadState | undefined {
  const required = spanRequiredAt(position.index, position.count, format);
  const declared = (id: string | undefined): id is string => id !== undefined && Object.hasOwn(layouts, id);
  if (!previous.split) {
    if (!declared(previous.definition)) return;
    const span = layouts[previous.definition].span ?? 'spread';
    // A page design in a full sheet continues as one; a single end page is not repeated in the middle of the book.
    if (hasFacingPages(format) && span !== 'spread' && required === 'spread') return;
    return newEditorSpread(previous.definition, layouts, format, position);
  }
  if (!hasFacingPages(format) || required !== 'spread') return;
  const pages: NonNullable<SpreadState['pages']> = {};
  for (const side of ['left', 'right'] as const) {
    const definition = previous.pages?.[side]?.definition;
    if (!declared(definition) || layouts[definition].span !== 'page') continue;
    if (layouts[definition].sides && !layouts[definition].sides.includes(side)) continue;
    pages[side] = { definition, params: {}, boxes: {}, elements: {} };
  }
  const first = pages.left?.definition ?? pages.right?.definition;
  if (!first) return;
  // As for opening sheets: the sheet's own definition names the state a later merge starts from, never shown here.
  return { ...newSpread(first), split: true, pages };
}

// The boxes a spread shows: its own layout's, or its pages' when it is shown as pages. Without the template (still
// loading), every box the spread stores counts, on its pages and among replaced content too.
function shown(spread: SpreadState, layouts?: Record<string, LayoutBoxes>) {
  if (!layouts) return storedBoxes(spread).map(({ state }) => state);
  const layout = (definition: string | undefined) => definition !== undefined && Object.hasOwn(layouts, definition) ? layouts[definition] : undefined;
  const states = spread.split ? Object.values(spread.pages ?? {}) : [spread];
  return states.flatMap((state) => shownBoxes(state, layout(state.definition)).map((id) => state.boxes[id]));
}

export type SourcePlace = { spread: string; pages: string; cover?: true };
export type SourcePlaces = Record<'photo' | 'text', Record<string, SourcePlace[]>>;
// `aside`: the places that store a source without showing it, such as content a layout change set aside (UI-016).
export type SourceUsage = SourcePlaces & { aside?: SourcePlaces };

// Lists the spreads that show each photo and Markdown source. `pages` holds a readable page range per spread.
export function sourceUsage(project: Project, pages: string[], layouts?: Record<string, LayoutBoxes>, coverBoxIds?: readonly string[]) {
  const usage: SourcePlaces = { photo: {}, text: {} };
  function record(boxes: ReturnType<typeof shown>, place: SourcePlace) {
    for (const box of boxes) {
      for (const [kind, id] of [['photo', box.photo], ['text', box.text]] as const) {
        if (!id) continue;
        const list = usage[kind][id] ??= [];
        if (!list.some((entry) => entry.spread === place.spread)) list.push(place);
      }
    }
  }
  project.spreads.forEach((spread, i) => record(shown(spread, layouts), { spread: spread.id, pages: pages[i] }));
  if (project.cover) {
    const boxes = project.cover.boxes;
    record(coverBoxIds ? coverBoxIds.flatMap((id) => Object.hasOwn(boxes, id) ? [boxes[id]] : []) : Object.values(boxes),
      { spread: coverInstance, pages: 'Cover', cover: true });
  }
  return usage;
}

// Templates mark rendered nodes with `ctx.edit(path, ...)` so the editor can edit those parameters in place.
// Paths: `heading` (spread), `document.paper`, `elements.grid.firstWeekday`, `boxes.hero.showCaption`, and for an item
// of a photo set `boxes.<item key>.caption`: an item is a box under its own key, with the set's parameters.
type EditableTemplate = {
  parameters: Parameters;
  editors?: Record<string, { parameters: readonly string[] }>;
  spreads: Record<string, {
    parameters: Parameters;
    boxes: Record<string, { type?: string; parameters: Parameters }>;
    elements: Record<string, { parameters: Parameters; editor?: { parameters: readonly string[]; spread?: readonly string[] } }>;
  }>;
};
export type EditTarget = { page?: PageSide; path: string; scope: 'spread' | 'document' | 'element' | 'box'; owner?: string; key: string; param: Parameter };

const own = <T,>(record: Record<string, T> | undefined, key: string) => record && Object.hasOwn(record, key) ? record[key] : undefined;

/** The parameter an edit path names in layout `definition`. A set item's path resolves only with the `state` whose `sets`
 * hold the item, beyond the set's `max` too, since commands still address those items. */
export function resolveEditPath(template: EditableTemplate, definition: string, path: string, page?: PageSide,
  state?: Pick<LayoutState, 'sets'>): EditTarget | undefined {
  const spread = own(template.spreads, definition);
  if (!spread) return;
  const parts = path.split('.');
  if (parts.length === 1) {
    const param = own(spread.parameters, parts[0]);
    return param && { ...(page ? { page } : {}), path, scope: 'spread', key: parts[0], param };
  }
  if (parts.length === 2 && parts[0] === 'document') {
    const param = own(template.parameters, parts[1]);
    return param && { ...(page ? { page } : {}), path, scope: 'document', key: parts[1], param };
  }
  if (parts.length === 3 && (parts[0] === 'elements' || parts[0] === 'boxes')) {
    const owner = parts[0] === 'elements' ? own(spread.elements, parts[1]) : boxDeclaration(spread as { boxes: Record<string, { type: string; parameters: Parameters }> }, state, parts[1], { beyondMax: true });
    const param = own(owner?.parameters, parts[2]);
    return param && { ...(page ? { page } : {}), path, scope: parts[0] === 'elements' ? 'element' : 'box', owner: parts[1], key: parts[2], param };
  }
}

function editValues(project: Project, state: ReturnType<typeof scopeState> | Project['cover'], target: EditTarget, create = false) {
  if (target.scope === 'document') return project.params;
  if (!state) return;
  if (target.scope === 'spread') return state.params;
  const group = target.scope === 'element' ? state.elements : state.boxes;
  if (create) group[target.owner!] ??= { params: {} };
  return group[target.owner!]?.params;
}

export function readEdit(project: Project, spread: SpreadState, target: EditTarget) {
  const value = editValues(project, scopeState(spread, target.page), target)?.[target.key];
  return resolveValue(target.param, value);
}

// Document parameters need no spread, so a book without spreads can still change them.
export function writeEdit(project: Project, spreadId: string | undefined, target: EditTarget, value: Values[string]) {
  if (target.scope === 'document') { project.params[target.key] = value; return; }
  const sheet = sheetIn(project, spreadId);
  const state = sheet && scopeState(sheet, target.page);
  const values = editValues(project, state, target, true);
  if (values) values[target.key] = value;
}
