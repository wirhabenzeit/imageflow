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

export type OpeningPageInput = { layout?: string; params?: Values };
export type OpeningSpreadInput = { layout: string; params?: Values } | { pages: Partial<Record<PageSide, OpeningPageInput>> };

// Editor insertion can compose two page designs into a sheet, so a facing template needs no dummy spread
// layout just to create a book.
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
