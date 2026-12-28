import { sourcePath } from './source-locations';
import { z } from 'zod';
import type { TemplateInfo } from './desktop';
import type { PrintFormat } from './format';
import { newSpread, resolveEditPath, writeEdit } from './editing';
import type { EditTarget } from './editing';
import { describeLayoutChange, discardContent, dragContent, editorLayoutChoices, editorLayoutTarget, isKeptOutside, keptOutside, layoutChoices, layoutFootprint, swapContent, swapPages, switchLayout } from './layouts';
import { hasFacingPages, pageNumbers, pageSequence, spanAllowedAt, spanFits, spanRequiredAt } from './format';
import { isParameterValue, listProblems, newItemId, resolveValue, sameValue } from './parameters';
import type { ListItem, Parameter, Parameters } from './parameters';
import { boxBase, coverInstance, identifier, scopeState, storedBoxes } from './project';
import { appendSetItems, boxDeclaration, itemSet, removeSetItem, setRoom } from './photo-sets';
import { removeFromBook, storedLayouts } from './source-removal';
import { assetUsage } from './asset-usage';
import { closestIds } from './closest-ids';
import { discardKeptContent, keptItems, placeKeptContent } from './page-editor';
import { coverLayoutsFor } from './cover';
import { coverTemplate } from './cover-sheet';
import { storedCover, withDefaultCover } from './default-cover';
import type { LayoutState, PageSide, ProjectFiles, SpreadState, Values } from './project';
import { maxZoom, orientationOf, reorient, setPlacement, turn } from './spread';
import { insertionProblem, spreadOrder } from './spread-order';

const id = identifier.refine((value) => value.length <= 256, 'Identifiers must be at most 256 characters.');
const spreadReferenceMessage = 'Use a spread ID or a string such as "$chapter" for a batch reference.';
export const spreadReference = z.union([id, z.string().startsWith('$').refine((value) => id.safeParse(value.slice(1)).success,
  spreadReferenceMessage)], { error: spreadReferenceMessage });
const scalar = z.union([z.string(), z.boolean(), z.number()]);
// A list parameter's value is its whole array of items, each with its `id`.
const value = z.union([scalar, z.array(z.record(z.string(), scalar))])
  .describe('The new value, of the type the parameter declares. A list parameter takes its whole array of items, each with its id.');
const parameterValues = z.record(id, value).describe('Parameter values by parameter ID; omitted parameters take their defaults.');
const itemValues = z.record(id, scalar);
const unit = z.number().min(0).max(1);
const placement = {
  centerX: unit.describe('Horizontal centre of the visible region, 0 (left edge of the photo) to 1 (right edge).'),
  centerY: unit.describe('Vertical centre of the visible region, 0 (top) to 1 (bottom).'),
  zoom: z.number().min(1).max(maxZoom).describe('1 fills the box with the whole photo cropped to its shape; larger values zoom in.'),
};
const placementSchema = z.strictObject(placement);
const orientation = {
  rotation: z.literal([0, 90, 180, 270]).optional().describe('Turn the photo, degrees clockwise.'),
  mirror: z.boolean().optional().describe('Mirror left to right, before turning.'),
};
const focus = z.strictObject({ centerX: placement.centerX, centerY: placement.centerY })
  .describe('The point to keep visible when the photo is cropped to other layouts.');
const initialBox = z.strictObject({
  photo: id.optional().describe('Photo source ID.'), text: id.optional().describe('Markdown text source ID.'),
  params: parameterValues.default({}),
  crops: z.record(id, placementSchema).optional().describe('Saved crop per layout ID.'), focus: focus.optional(),
}).refine(({ photo, text, crops, focus }) => !(photo && text) && (!(crops || focus) || !!photo),
  'A box has one source, and only photos have crops or focus.');
const spreadTarget = spreadReference.describe('Exact spread ID, or a $ref defined earlier in this batch.');
const boxId = id.describe('Box ID, as the spread\'s layout declares it.');
const page = z.enum(['left', 'right']).optional().describe('Split-sheet page; omit for unsplit units.');
const address = {
  spread: spreadTarget.optional(), page,
  cover: z.literal(true).optional().describe('Target the exterior cover. Omit spread and page.'),
};
type LayoutAddress = { spread?: string; page?: PageSide; cover?: true };
const validAddress = ({ spread, page, cover }: LayoutAddress) =>
  cover ? spread === undefined && page === undefined : spread !== undefined;
const addressMessage = 'Choose a spread (with an optional page) or cover: true.';
const boxTarget = z.strictObject({ ...address, box: boxId }).refine(validAddress, addressMessage);
const parameterTarget = {
  ...address,
  scope: z.enum(['document', 'spread', 'cover', 'box', 'element'])
    .describe('Where the parameter is saved: document, spread, cover layout, box or element.'),
  owner: id.optional().describe('Box or element ID of a box or element parameter.'),
  key: id.describe('Parameter ID.'),
};
const after = spreadReference.nullable().optional()
  .describe('Insert after this spread ID or $ref; null inserts at the start; omitted appends at the end.');
const ref = id.optional().describe('Name for the new spread, usable as $name in later operations of this batch and in draft preview targets.');
const definition = id.describe('Layout ID from the target’s layout declarations.');
type ParameterAddress = z.infer<z.ZodObject<typeof parameterTarget>>;
function validParameterTarget(target: ParameterAddress) {
  if (target.scope === 'document' || target.scope === 'cover') {
    return target.spread === undefined && target.owner === undefined && target.page === undefined &&
      (target.scope === 'cover' || target.cover === undefined);
  }
  return target.scope === 'spread' ? target.spread !== undefined && target.cover === undefined && target.owner === undefined
    : validAddress(target) && target.owner !== undefined;
}

const targetMessage = 'Use document or cover for layout-wide settings, spread with a spread ID, or box/element with an owner and a spread or cover target.';
const itemId = id.describe('ID of an existing list item.');
// Photo sets (issue 423): a set is addressed like a box, by its ID, and each item by its own box key, which the box
// commands (assign_source, set_crop, clear_box, swap_content) also take.
const setTarget = { spread: spreadTarget, page, box: boxId };
// Content set aside is addressed as `inspect_book` lists it under `kept`: where it is stored, by which box, and what it is.
// The source makes a list that is out of date harmless: whatever is stored there by then is another item.
const keptAddress = z.strictObject({
  location: z.enum(['spread', 'left', 'right']).describe('Where it is stored: location of the kept record.'),
  box: id.describe('Box ID it is stored under: id of the kept record; a photo set kept as a whole has the ID of the set.'),
  source: id.describe('Its photo or text: source of the kept record.'),
  displaced: z.number().int().min(0).optional().describe('Only for a kept record with replaced: true: its index in the displaced list of the spread record.'),
}).describe('The content, from inspect_book kept.');
const keptTarget = { spread: address.spread, cover: address.cover, item: keptAddress };
const setItem = id.describe('Item key, from inspect_book photoSets.');
const initialBoxes = z.record(id, initialBox).default({}).describe('Initial box content by ID.');
const initialElements = z.record(id, z.strictObject({ params: parameterValues.default({}) })).default({}).describe('Initial element parameters by ID.');
const initialPage = z.strictObject({ definition: definition.optional(), params: parameterValues.default({}),
  boxes: initialBoxes,
  elements: initialElements,
});
export const projectOperationSchema = z.discriminatedUnion('op', [
  z.strictObject({ op: z.literal('set_title'), title: z.string().trim().min(1).describe('The book title.') })
    .describe('Rename the book.'),
  z.strictObject({ op: z.literal('select_format'), format: id.describe('Format ID from template.formats.') })
    .describe('Choose one of the template\'s print formats.'),
  z.strictObject({ op: z.literal('set_parameter'), ...parameterTarget, value }).refine(validParameterTarget, targetMessage)
    .describe('Set a document, spread, box or element parameter.'),
  z.strictObject({ op: z.literal('reset_parameter'), ...parameterTarget }).refine(validParameterTarget, targetMessage)
    .describe('Remove a saved parameter value, including one the template no longer declares.'),
  // Item operations on a list parameter, addressed by the item's stable id, so an agent does not resend the list.
  z.strictObject({ op: z.literal('insert_list_item'), ...parameterTarget, item: itemValues.describe('Field values; missing fields take their defaults. An id is generated unless given.'),
    after: id.nullable().optional().describe('Item id to insert after, null for the start; omitted appends.') }).refine(validParameterTarget, targetMessage)
    .describe('Add an item to a list parameter.'),
  z.strictObject({ op: z.literal('update_list_item'), ...parameterTarget, id: itemId,
    values: itemValues.describe('Field values to change; other fields keep their values.') }).refine(validParameterTarget, targetMessage)
    .describe('Change fields of one list item.'),
  z.strictObject({ op: z.literal('remove_list_item'), ...parameterTarget, id: itemId }).refine(validParameterTarget, targetMessage)
    .describe('Remove one list item.'),
  z.strictObject({ op: z.literal('move_list_item'), ...parameterTarget, id: itemId,
    after: id.nullable().describe('Item id to move after, or null to move to the start.') }).refine(validParameterTarget, targetMessage)
    .describe('Move one list item.'),
  z.strictObject({
    op: z.literal('insert_spread'), definition, ref, after,
    params: parameterValues.default({}),
    boxes: initialBoxes,
    elements: initialElements,
  }).describe('Add a spread with the given layout.'),
  z.strictObject({ op: z.literal('insert_page_pair'), ref, after,
    pages: z.strictObject({ left: initialPage.optional().describe('Left page; omitted is blank.'), right: initialPage.optional().describe('Right page; omitted is blank.') })
      .refine(pages => !!(pages.left || pages.right), 'Declare at least one page; use an empty object for a blank page.').describe('Facing page layouts and initial contents. A page without a layout is blank.'),
  }).describe('Insert a full facing sheet with independent page layouts. An omitted side is blank.'),
  z.strictObject({ op: z.literal('clear_page'), spread: spreadTarget, page: z.enum(['left', 'right']).describe('Page to clear.') })
    .describe('Show a blank page on one side of a full facing sheet, keeping its content for recovery.'),
  z.strictObject({ op: z.literal('swap_pages'), spread: spreadTarget })
    .describe('Exchange the complete left and right page states of a split sheet.'),
  z.strictObject({ op: z.literal('duplicate_spread'), spread: spreadTarget, ref, after })
    .describe('Copy a spread with its contents. after defaults to directly after the original.'),
  z.strictObject({ op: z.literal('move_spread'), spread: spreadTarget,
    after: spreadReference.nullable().describe('Required destination. Use null to move to the start, or an existing spread ID or $alias to move immediately after it.') })
    .describe('Move a spread.'),
  z.strictObject({ op: z.literal('remove_spread'), spread: spreadTarget }).describe('Remove a spread.'),
  z.strictObject({ op: z.literal('switch_layout'), ...address, definition }).refine(validAddress, addressMessage)
    .describe('Change a spread to another layout with the same page footprint, carrying over content with matching IDs. Also switches layout family variants.'),
  z.strictObject({ op: z.literal('assign_source'), ...boxTarget.shape,
    kind: z.enum(['photo', 'text']).describe('photo for photo boxes, text for Markdown boxes.'),
    source: id.describe('Source ID from inspect_book sources or import_sources.') })
    .refine(validAddress, addressMessage).describe('Put a photo or Markdown text into a box.'),
  z.strictObject({ op: z.literal('replace_source'), source: id.describe('Photo to replace.'), with: id.describe('Photo that takes its place.') })
    .describe('Swap a photo for another in every box, set aside or not. Crops stay if the shapes match; the change names each box with crop kept, crop reset or no crop saved.'),
  z.strictObject({ op: z.literal('remove_sources'), kind: z.enum(['photo', 'text', 'file']).describe('Kind of all of them.'), sources: z.array(id).min(1).max(1000).describe('Source IDs.') })
    .describe('Remove sources from the book and clear every use. Their files stay; dryRun counts the uses.'),
  z.strictObject({ op: z.literal('clear_box'), ...boxTarget.shape }).refine(validAddress, addressMessage).describe('Remove the content of a box.'),
  z.strictObject({ op: z.literal('place_kept'), ...keptTarget,
    to: z.strictObject({ page, box: boxId }).describe('Box of the same spread, or of the cover, that a shown layout declares.'),
    swap: z.literal(true).optional().describe('Exchange it with what the box holds, which is set aside instead. Without it a box with content is refused.') })
    .refine(validAddress, addressMessage).refine(({ cover, to }) => !(cover && to.page), 'The cover has no pages.')
    .describe('Put a photo or text that a layout change set aside into an empty box of its spread.'),
  z.strictObject({ op: z.literal('discard_kept'), ...keptTarget }).refine(validAddress, addressMessage)
    .describe('Remove content set aside by a layout change from its spread. The photo or text stays in the book.'),
  z.strictObject({ op: z.literal('swap_content'), from: boxTarget.describe('First box.'), to: boxTarget.describe('Second box.') })
    .describe('Exchange the contents of two boxes, on the same or different spreads.'),
  z.strictObject({ op: z.literal('set_crop'), ...boxTarget.shape, ...placement, ...orientation })
    .refine(validAddress, addressMessage)
    .describe('Set the crop of the photo in a box for the spread\'s current layout, measured on the photo as turned. A turn applies in every layout.'),
  z.strictObject({ op: z.literal('turn_photo'), ...boxTarget.shape,
    by: z.enum(['left', 'right', 'flip-horizontal', 'flip-vertical']).describe('A quarter turn to the left or right, or a flip, of the photo as it stands now.') })
    .refine(validAddress, addressMessage)
    .describe('Turn or flip the photo in a box from how it stands now. Its crops in every layout keep the same part of the picture in view. To set how it stands outright, use set_crop.'),
  z.strictObject({ op: z.literal('add_set_items'), ...setTarget,
    sources: z.array(id).min(1).max(100).describe('Photo IDs, each a new item.'),
    before: setItem.optional().describe('Insert before this item; omitted appends.') })
    .describe('Add photos to a photo set, within its max.'),
  z.strictObject({ op: z.literal('remove_set_item'), ...setTarget, item: setItem })
    .describe('Remove an item from a photo set.'),
  z.strictObject({ op: z.literal('move_set_item'), ...setTarget, item: setItem,
    before: setItem.nullable().describe('Move before this item; null moves to the end.') })
    .describe('Move an item of a photo set.'),
  z.strictObject({ op: z.literal('set_photo_metadata'), photo: id.describe('Photo source ID.'), values: z.strictObject({
    title: z.string().nullable().optional().describe('Short title of the photo.'),
    caption: z.string().nullable().optional().describe('Caption text that templates may print with the photo.'),
    credit: z.string().nullable().optional().describe('Photographer or source credit.'),
    altText: z.string().nullable().optional().describe('Description of the photo for accessibility.'),
  }).describe('Fields to change; null clears a field or reverts it to its source, omitted fields stay.') })
    .describe('Change the title, caption, credit or alt text saved with a photo.'),
]);
export const projectOperationsSchema = z.array(projectOperationSchema).min(1).max(100)
  .describe('Up to 100 operations, applied in order as one atomic step: either all succeed or none is saved.');
export const projectOperationNames = projectOperationSchema.options.map((schema) => schema.shape.op.value);
export type ProjectOperation = z.input<typeof projectOperationSchema>;
export type ProjectOperations = z.input<typeof projectOperationsSchema>;
export type ProjectCommandResult = {
  files: ProjectFiles; changes: string[];
  /** `assign_source` commands that assigned a source to the box that already holds it. */
  unchanged?: string[];
  /** The spreads the batch inserted, removed, moved or changed, in book order. A removed spread stands where it was. */
  affectedSpreads: string[]; affectedCover?: true; references: Record<string, string>; reflow: boolean;
  /**
   * Other spreads now on other pages, because spreads were inserted, removed or moved before them: how many, and the
   * pages they span, as "41 spreads, now pages 5–86" (API-022).
   */
  renumbered?: string;
  /** The batch takes sources out of the book. */
  removedSources?: true;
};
export type ProjectCommandErrorCode = 'INVALID_OPERATION' | 'SPREAD_SHOWN_AS_PAGES' | 'SPREAD_NOT_FOUND' | 'LAYOUT_NOT_FOUND' | 'BOX_NOT_FOUND' |
  'ELEMENT_NOT_FOUND' | 'PARAMETER_NOT_FOUND' | 'INVALID_PARAMETER_VALUE' | 'SOURCE_NOT_FOUND' | 'BOX_TYPE_MISMATCH' | 'INCOMPATIBLE_LAYOUT' |
  'REFERENCE_NOT_FOUND' | 'DUPLICATE_REFERENCE' | 'INVALID_SPREAD_ID' | 'FORMAT_NOT_FOUND' | 'EMPTY_BOX' | 'INVALID_POSITION' |
  'NOT_A_LIST' | 'ITEM_NOT_FOUND' | 'COVER_UNAVAILABLE' | 'COVER_LAYOUT_REQUIRED' | 'SET_FULL' | 'BOX_NOT_EMPTY';

export class ProjectCommandError extends Error {
  constructor(readonly code: ProjectCommandErrorCode, message: string, readonly operationIndex?: number) {
    super(message);
    this.name = 'ProjectCommandError';
  }
}

export function applyProjectCommands(
  files: ProjectFiles, template: TemplateInfo, operations: unknown,
  options: { generateId?: () => string;
    /** What is known of a registered photo's original: its size, and the caption its source gives it. */
    photo?: (id: string) => { width: number; height: number; caption?: string } | undefined } = {},
): ProjectCommandResult {
  const parsed = projectOperationsSchema.safeParse(operations);
  if (!parsed.success) {
    const issue = parsed.error.issues[0];
    throw new ProjectCommandError('INVALID_OPERATION', issue.message,
      typeof issue.path[0] === 'number' ? issue.path[0] : undefined);
  }
  // A book whose format offers an exterior cover always has one (withDefaultCover): the commands see it, so cover commands
  // need no cover layout chosen first. What is returned goes through storedCover, so the cover is written only if a
  // command changed it.
  const next: ProjectFiles = { project: withDefaultCover(structuredClone(files.project), template), photoIndex: structuredClone(files.photoIndex) };
  const { project, photoIndex } = next;
  const references: Record<string, string> = {};
  const changes: string[] = [];
  // Commands that asked for what the book already had, such as assigning a photo to the box that holds it.
  const unchanged: string[] = [];
  const affected = new Set<string>();
  let affectedCover = false, removedSources = false;
  let reflow = false;
  let operationIndex = 0;
  const own = <T,>(record: Record<string, T>, key: string) => Object.hasOwn(record, key) ? record[key] : undefined;
  function fail(code: ProjectCommandErrorCode, message: string): never {
    throw new ProjectCommandError(code, message, operationIndex);
  }
  // The layouts, the cover among them, that store a photo.
  const usersOf = (photo: string) => storedLayouts(project).filter((layout) => storedBoxes(layout).some(({ state }) => state.photo === photo)).map(({ id }) => id);
  const allSpreads = () => project.spreads.map(({ id }) => id);
  // The book's format as the batch has changed it so far: a select_format earlier in the batch applies to the
  // commands after it.
  let format: Pick<PrintFormat, 'label' | 'structure'> = template.format;
  let formatId = template.formatId;
  function changed(message: string, spreads: string[], affectsFlow = false) {
    changes.push(message);
    for (const spread of spreads) {
      if (spread === coverInstance) affectedCover = true;
      else affected.add(spread);
    }
    reflow ||= affectsFlow && (spreads.length === 0 || spreads.some((id) => id !== coverInstance));
  }
  function resolveReference(reference: string) {
    if (!reference.startsWith('$')) return reference;
    return own(references, reference.slice(1)) ?? fail('REFERENCE_NOT_FOUND', 'Unknown batch reference ' + reference + '.');
  }
  function findSpread(reference: string) {
    const id = resolveReference(reference);
    return project.spreads.find((spread) => spread.id === id) ?? fail('SPREAD_NOT_FOUND', 'Spread ' + id + ' does not exist.');
  }
  // The layouts most like one that does not exist, with their labels, which tell siblings such as two grids apart.
  function didYouMean(definition: string, layouts: Record<string, { label: string }>) {
    const close = closestIds(definition, Object.keys(layouts));
    return close.length ? ' Did you mean ' + close.map((id) => id + ' (' + layouts[id].label + ')').join(', ') + '?' : ' Layouts are listed in the template declarations (get_authoring_context).';
  }
  function findLayout(definition: string) {
    return own(template.spreads, definition) ?? fail('LAYOUT_NOT_FOUND', 'The template has no layout ' + definition + '.' + didYouMean(definition, template.spreads));
  }
  function coverLayouts() {
    const layouts = coverLayoutsFor(template.coverLayouts, formatId);
    if (!template.coverFormats || !Object.hasOwn(template.coverFormats, formatId) || !Object.keys(layouts).length) {
      fail('COVER_UNAVAILABLE', 'The active format has no exterior cover.');
    }
    return layouts;
  }
  function coverLayout(definition: string) {
    return own(coverLayouts(), definition) ?? fail('LAYOUT_NOT_FOUND', 'The active format has no cover layout ' + definition + '.' + didYouMean(definition, coverLayouts()));
  }
  const layoutOf = (state: LayoutState) => state === project.cover ? coverLayout(state.definition ?? '') : findLayout(state.definition ?? '');
  // The items of a state's sets, closest first, for a key that names none (they are random, so easily mistyped).
  const closeItems = (state: LayoutState, key: string, among = Object.values(state.sets ?? {}).flat()) => {
    const close = closestIds(key, among);
    return close.length ? ' Did you mean ' + close.join(', ') + '?' : '';
  };
  // A box key of a state: a fixed box, or an item of one of its sets (also one beyond the set's `max`, so the
  // commands that fix photo-set-over-max reach it). A set's own ID names no box.
  function findBox(spread: LayoutState, box: string) {
    const layout = layoutOf(spread);
    const declared = own(layout.boxes, box);
    if (declared?.type === 'photoSet') fail('BOX_TYPE_MISMATCH', 'Box ' + box + ' is a photo set. Add photos to it with add_set_items, and address one of its items by its key (inspect_book photoSets).');
    return declared ?? boxDeclaration(layout, spread, box, { beyondMax: true }) ??
      fail('BOX_NOT_FOUND', 'Layout ' + spread.definition + ' has no box ' + box + '.' + closeItems(spread, box));
  }
  // A photo set the state's layout declares, for the set commands; `stored` also accepts one the state keeps for
  // another layout, which can still be emptied or reordered.
  function findSet(state: LayoutState, set: string, stored = false) {
    // A stored set outlives its layout: on a page cleared to blank, or once the template drops the layout, there is none
    // to find, and the set can still be emptied or reordered.
    const layout = stored ? (state.definition ? own(template.spreads, state.definition) : undefined) : layoutOf(state);
    const declared = layout && own(layout.boxes, set);
    if (declared && declared.type !== 'photoSet') fail('BOX_TYPE_MISMATCH', 'Box ' + set + ' is not a photo set. Use assign_source.');
    if (!declared && !(stored && own(state.sets ?? {}, set))) fail('BOX_NOT_FOUND', (layout ? 'Layout ' + state.definition : 'This state') + ' has no photo set ' + set + '.');
    return declared as { max?: number; label?: string } | undefined;
  }
  function findItem(state: LayoutState, set: string, key: string) {
    const items = own(state.sets ?? {}, set) ?? [];
    return items.includes(key) ? items.indexOf(key) : fail('ITEM_NOT_FOUND', 'Photo set ' + set + ' has no item ' + key + '.' + closeItems(state, key, items));
  }
  function requireSource(kind: 'photo' | 'text', source: string) {
    const registry = kind === 'photo' ? photoIndex : project.texts;
    if (!Object.hasOwn(registry, source)) fail('SOURCE_NOT_FOUND', 'Unknown ' + kind + ' source ' + source + '.');
  }
  // Where a source is stored: the layouts, with how many of their boxes show it and how many keep it set aside.
  function placesOf(kind: 'photo' | 'text', sources: ReadonlySet<string>) {
    return storedLayouts(project).flatMap((layout) => {
      const stored = storedBoxes(layout).filter(({ state }) => sources.has(state[kind] ?? ''));
      if (!stored.length) return [];
      const cover = layout.id === coverInstance;
      const shown = cover ? own(coverLayoutsFor(template.coverLayouts, formatId), layout.definition ?? '') : undefined;
      // Each box says whether it is set aside: on the cover, missing from the shown cover layout; on a spread, kept
      // where no shown layout shows it (displaced, in a state not shown, or in a box its layout does not draw).
      const outside = cover ? undefined : isKeptOutside(layout, template.spreads);
      const boxes = stored.map((item) => ({ ...item, aside: cover ? !shown || !own(shown.boxes, item.box) : outside!(item) }));
      const aside = boxes.filter((item) => item.aside).length;
      return [{ id: layout.id, boxes, shown: boxes.length - aside, aside }];
    });
  }
  // Groups of boxes named in a change, as many names as fit the checkpoint's 300 characters for a change with its
  // `tail` kept whole: `; crop kept: one hero, two left photo1 and 3 more`. Each group keeps at least its count.
  const listedPlaces = (head: string, groups: [what: string, places: string[]][], tail: string, limit = 280) => {
    const shown = groups.filter(([, places]) => places.length);
    // Room for the `and N more` of every group, so the names stop early enough for them.
    let room = limit - head.length - tail.length - shown.reduce((sum, [what, places]) => sum + what.length + 4 + (' and ' + places.length + ' more').length, 0);
    return head + shown.map(([what, places]) => {
      const names: string[] = [];
      for (const place of places) {
        const cost = place.length + (names.length ? 2 : 0);
        if (cost > room) break;
        names.push(place); room -= cost;
      }
      const more = places.length - names.length;
      return '; ' + what + ': ' + (names.length ? names.join(', ') + (more ? ' and ' + more + ' more' : '') : more + (more === 1 ? ' box' : ' boxes'));
    }).join('') + tail;
  };
  const counted = (places: ReturnType<typeof placesOf>) => {
    const shown = places.reduce((sum, place) => sum + place.shown, 0), aside = places.reduce((sum, place) => sum + place.aside, 0);
    return shown + (shown === 1 ? ' box' : ' boxes') + ' shown and ' + aside + ' set aside';
  };
  function validateValue(parameter: Parameter, value: Values[string], key: string) {
    if (parameter.type === 'list') {
      const problems = listProblems(parameter, value);
      if (problems.length) fail('INVALID_PARAMETER_VALUE', 'Parameter ' + key + ' rejects this value: it ' + problems.slice(0, 3).join('; ') + '.');
      for (const item of value as ListItem[]) for (const [field, declared] of Object.entries(parameter.item)) {
        if (Object.hasOwn(item, field)) validateValue(declared, item[field], key + ' item ' + item.id + ' field ' + field);
      }
      return;
    }
    if (!isParameterValue(parameter, value)) fail('INVALID_PARAMETER_VALUE', 'Parameter ' + key + ' rejects this value.');
    if (parameter.type === 'file' && value !== '') {
      const path = own(project.files, String(value));
      if (path === undefined) fail('SOURCE_NOT_FOUND', 'Unknown file source ' + value + '.');
      if (!parameter.accept.some((extension) => sourcePath(path).toLowerCase().endsWith(extension))) {
        fail('INVALID_PARAMETER_VALUE', 'File ' + value + ' has an unsupported extension for ' + key + '.');
      }
    }
  }
  function validateValues(parameters: Parameters, values: Values) {
    for (const [key, value] of Object.entries(values)) {
      const parameter = own(parameters, key) ?? fail('PARAMETER_NOT_FOUND', 'Unknown parameter ' + key + '.');
      validateValue(parameter, value, key);
    }
  }
  function requireBoxKind(spread: LayoutState, box: string, kind: 'photo' | 'text') {
    const expected = kind === 'photo' ? 'photo' : 'markdown';
    if (findBox(spread, box).type !== expected) fail('BOX_TYPE_MISMATCH', 'Box ' + box + ' does not accept ' + kind + ' content.');
  }
  function validateInitialSpread(spread: SpreadState) {
    const layout = findLayout(spread.definition ?? '');
    validateValues(layout.parameters, spread.params);
    for (const [box, state] of Object.entries(spread.boxes)) {
      validateValues(findBox(spread, box).parameters, state.params);
      const source = state.photo ?? state.text;
      if (source) {
        const kind = state.photo ? 'photo' : 'text';
        requireBoxKind(spread, box, kind);
        requireSource(kind, source);
      }
      for (const definition of Object.keys(state.crops ?? {})) {
        const cropLayout = findLayout(definition);
        if (!layoutChoices(template.spreads, spread.definition).includes(definition)) {
          fail('INCOMPATIBLE_LAYOUT', 'Crop layout ' + definition + ' has a different page footprint.');
        }
        if (own(cropLayout.boxes, box)?.type !== 'photo') {
          fail('BOX_TYPE_MISMATCH', 'Crop layout ' + definition + ' has no photo box ' + box + '.');
        }
      }
    }
    for (const [element, state] of Object.entries(spread.elements)) {
      const declaration = own(layout.elements, element) ?? fail('ELEMENT_NOT_FOUND', 'Layout ' + spread.definition + ' has no element ' + element + '.');
      validateValues(declaration.parameters, state.params);
    }
  }
  function registerSpread(spread: SpreadState, ref?: string) {
    if (ref && Object.hasOwn(references, ref)) fail('DUPLICATE_REFERENCE', 'Batch reference $' + ref + ' already exists.');
    if (options.generateId) spread.id = options.generateId();
    if (!id.safeParse(spread.id).success || project.spreads.some(({ id }) => id === spread.id)) {
      fail('INVALID_SPREAD_ID', 'The generated spread ID must be valid and unique.');
    }
    if (ref) references[ref] = spread.id;
  }
  function insertionAt(spread: SpreadState, position: number) {
    const { span, sides } = layoutFootprint(spread, template.spreads);
    return insertionProblem(project.spreads, position, span, { spreads: template.spreads, format }, sides);
  }
  // Without `after` a spread goes to the end: before the closing page, in a book that has to close on one (API-018).
  function insertionPosition(spread: SpreadState, after: string | null | undefined) {
    if (after === null) return 0;
    if (after !== undefined) return project.spreads.indexOf(findSpread(after)) + 1;
    const end = project.spreads.length;
    return end && insertionAt(spread, end) && !insertionAt(spread, end - 1) ? end - 1 : end;
  }
  function checkInsertion(spread: SpreadState, after: string | null | undefined) {
    const problem = insertionAt(spread, insertionPosition(spread, after));
    if (problem) fail('INVALID_POSITION', problem);
  }
  function insertAfter(spread: SpreadState, after: string | null | undefined) {
    project.spreads.splice(insertionPosition(spread, after), 0, spread);
  }
  function commandState({ spread, page, cover }: LayoutAddress) {
    if (cover) {
      const layouts = coverLayouts();
      const state = project.cover;
      if (!state || !Object.hasOwn(layouts, state.definition)) return fail('COVER_LAYOUT_REQUIRED', 'Choose a cover layout first.');
      // The cover has a layout state's shape, without photo sets.
      return { sheet: { id: coverInstance }, state: state as LayoutState };
    }
    const sheet = findSpread(spread!);
    if (page && !sheet.split) fail('INVALID_OPERATION', 'Page addressing requires a split sheet. Omit page for an unsplit unit.');
    if (!page && sheet.split) fail('SPREAD_SHOWN_AS_PAGES', 'Spread ' + sheet.id + ' is shown as pages. Specify page: left or right.');
    const state = scopeState(sheet, page);
    if (!state) fail('INVALID_OPERATION', 'The requested page is blank. Choose its layout first.');
    return { sheet, state };
  }
  // Content set aside, among what the editor lists (keptItems): items of a photo set no layout shows are one entry.
  function findKept({ spread, cover, item }: { spread?: string; cover?: true; item: z.infer<typeof keptAddress> }) {
    const sheet = cover ? commandState({ cover }).state as SpreadState : findSpread(spread!);
    const found = keptItems(sheet, (cover ? coverTemplate({ ...template, formatId }) : template).spreads).find((kept) => kept.location === item.location && kept.id === item.box &&
      kept.source === item.source && kept.displaced === item.displaced);
    return { id: cover ? coverInstance : sheet.id, sheet, kept: found ?? fail('ITEM_NOT_FOUND', (cover ? 'The cover' : 'Spread ' + sheet.id) + ' has no ' + item.source +
      ' set aside from box ' + item.box + (item.displaced === undefined ? '' : ' at ' + item.displaced) + ' (' + item.location + '). inspect_book lists what is set aside under kept.') };
  }
  function parameterLocation(operation: ParameterAddress) {
    const scoped = operation.scope === 'document' ? undefined : commandState(operation.scope === 'cover' ? { cover: true } : operation);
    const spread = scoped?.sheet, state = scoped?.state;
    const layoutScope = operation.scope === 'spread' || operation.scope === 'cover';
    const path = operation.scope === 'document' ? 'document.' + operation.key : layoutScope ? operation.key :
      (operation.scope === 'box' ? 'boxes.' : 'elements.') + operation.owner + '.' + operation.key;
    const group = operation.scope === 'box' ? state?.boxes : state?.elements;
    const values = operation.scope === 'document' ? project.params
      : layoutScope ? state?.params : group && own(group, operation.owner!)?.params;
    return { spread, state, path, values };
  }
  function parameterTarget(operation: ParameterAddress, location = parameterLocation(operation)) {
    const { state, path } = location;
    let target: EditTarget | undefined;
    if (operation.scope === 'document') {
      const parameter = own(template.parameters, operation.key);
      if (parameter) target = { scope: 'document', path, key: operation.key, param: parameter };
    } else {
      const scoped = state === project.cover ? { ...template, spreads: coverLayouts() } : template;
      target = resolveEditPath(scoped, state!.definition ?? '', path, operation.page, state && 'sets' in state ? state : undefined);
    }
    return { ...location, target: target ?? fail('PARAMETER_NOT_FOUND', 'The current template has no parameter at this location.') };
  }

  for (const operation of parsed.data) {
    switch (operation.op) {
      case 'set_title':
        if (project.title !== operation.title) {
          project.title = operation.title;
          changed('Updated book title', allSpreads());
        }
        break;
      case 'select_format':
        if (!Object.hasOwn(template.formats, operation.format)) fail('FORMAT_NOT_FOUND', 'Unknown print format ' + operation.format + '.');
        format = { label: template.formats[operation.format], structure: template.structures?.[operation.format] ?? template.format.structure };
        formatId = operation.format;
        if (project.format !== operation.format) {
          project.format = operation.format;
          changed('Selected print format ' + operation.format, allSpreads(), true);
        }
        // The new format's cover: one it offers gets an empty one if the book had none, and a cover in a layout this format
        // lacks shows its first, keeping its content. Where the result is what the saved book completes to, it stays unwritten.
        project.cover = withDefaultCover(project, template).cover;
        if (project.cover === undefined) delete project.cover;
        break;
      case 'set_parameter': {
        const { spread, target, values } = parameterTarget(operation);
        validateValue(target.param, operation.value, target.key);
        if (values && Object.hasOwn(values, target.key) && sameValue(values[target.key], operation.value)) break;
        writeEdit(project, spread?.id, target, operation.value);
        changed('Updated ' + target.path, target.scope === 'document' ? allSpreads() : [spread!.id], true);
        break;
      }
      case 'reset_parameter': {
        const location = parameterLocation(operation);
        const { spread, state, path, values } = location;
        if (!values || !Object.hasOwn(values, operation.key)) {
          // Nothing is saved here. Resetting is then only valid for a parameter the template declares, so a mistyped
          // key or owner fails with PARAMETER_NOT_FOUND instead of succeeding silently.
          parameterTarget(operation, location);
          break;
        }
        delete values[operation.key];
        // An element entry holds nothing but its params: drop it once empty, so no orphan owner remains for an element
        // the template no longer declares.
        if (operation.scope === 'element' && state && !Object.keys(values).length) delete state.elements[operation.owner!];
        changed('Reset ' + path, spread ? [spread.id] : allSpreads(), true);
        break;
      }
      case 'insert_list_item':
      case 'update_list_item':
      case 'remove_list_item':
      case 'move_list_item': {
        const { spread, target, values } = parameterTarget(operation);
        const param = target.param;
        if (param.type !== 'list') fail('NOT_A_LIST', 'Parameter ' + target.path + ' is not a list. Use set_parameter.');
        const saved = values && Object.hasOwn(values, target.key) ? values[target.key] : undefined;
        // Item operations start from the saved list, or the default when none is saved. A saved list the template no
        // longer allows is not rewritten item by item: replace it with set_parameter or reset_parameter.
        if (saved !== undefined && listProblems(param, saved).length) {
          fail('INVALID_PARAMETER_VALUE', 'The saved ' + target.path + ' is not a valid list (' + listProblems(param, saved)[0] +
            '). Replace it with set_parameter or reset_parameter first.');
        }
        const items = structuredClone(saved !== undefined ? saved as ListItem[] : resolveValue(param, undefined) as ListItem[]);
        const index = (item: string) => {
          const found = items.findIndex(({ id }) => id === item);
          return found >= 0 ? found : fail('ITEM_NOT_FOUND', target.path + ' has no item ' + item + '.');
        };
        const position = (after: string | null | undefined) => after === undefined ? items.length : after === null ? 0 : index(after) + 1;
        let message: string;
        if (operation.op === 'insert_list_item') {
          const { id: given, ...fields } = operation.item;
          if (given !== undefined && (typeof given !== 'string' || items.some(({ id }) => id === given))) {
            fail('INVALID_PARAMETER_VALUE', 'Item id ' + String(given) + ' must be a unique identifier in ' + target.path + '.');
          }
          const item: ListItem = { id: typeof given === 'string' ? given : newItemId(items), ...fields };
          items.splice(position(operation.after), 0, item);
          message = 'Added item ' + item.id + ' to ';
        } else if (operation.op === 'update_list_item') {
          if (Object.hasOwn(operation.values, 'id')) fail('INVALID_PARAMETER_VALUE', 'An item keeps its id; update its other fields.');
          const at = index(operation.id);
          items[at] = { ...items[at], ...operation.values };
          message = 'Updated item ' + operation.id + ' of ';
        } else if (operation.op === 'remove_list_item') {
          items.splice(index(operation.id), 1);
          message = 'Removed item ' + operation.id + ' from ';
        } else {
          const [item] = items.splice(index(operation.id), 1);
          if (operation.after === operation.id) fail('INVALID_POSITION', 'An item cannot move after itself.');
          items.splice(position(operation.after), 0, item);
          message = 'Moved item ' + operation.id + ' in ';
        }
        validateValue(param, items, target.key);
        if (saved !== undefined && sameValue(saved, items)) break;
        writeEdit(project, spread?.id, target, items);
        changed(message + target.path, target.scope === 'document' ? allSpreads() : [spread!.id], true);
        break;
      }
      case 'insert_spread': {
        const spread = { ...newSpread(operation.definition), params: operation.params, boxes: operation.boxes, elements: operation.elements };
        validateInitialSpread(spread);
        if (!spanFits(template.spreads[operation.definition].span, format)) {
          fail('INCOMPATIBLE_LAYOUT', 'Layout ' + operation.definition + ' does not fit the book\'s format ' + format.label + (hasFacingPages(format)
            ? ', which has facing pages. Insert a spread layout.' : ', which has no facing pages. Insert a single-page layout.'));
        }
        checkInsertion(spread, operation.after);
        registerSpread(spread, operation.ref);
        insertAfter(spread, operation.after);
        changed('Inserted spread ' + spread.id, [spread.id], true);
        break;
      }
      case 'insert_page_pair': {
        if (!hasFacingPages(format)) fail('INCOMPATIBLE_LAYOUT', 'Page pairs need a facing-pages format.');
        // The spread itself needs a layout too, which a later merge starts from: the first page's, or for two blank pages the
        // template's first, as in openingSpreadStates.
        const definition = operation.pages.left?.definition ?? operation.pages.right?.definition ?? Object.keys(template.spreads)[0];
        const spread: SpreadState = { ...newSpread(definition), split: true, pages: operation.pages };
        for (const side of ['left', 'right'] as const) {
          const state = spread.pages?.[side];
          if (!state) continue;
          if (!state.definition) {
            if (Object.keys(state.params).length || Object.keys(state.boxes).length || Object.keys(state.elements).length) {
              fail('INVALID_OPERATION', 'Initial content needs a page layout.');
            }
            continue;
          }
          const layout = findLayout(state.definition);
          if (layout.span !== 'page' || (layout.sides && !layout.sides.includes(side))) {
            fail('INCOMPATIBLE_LAYOUT', 'Layout ' + state.definition + ' is not allowed on the ' + side + ' page.');
          }
          validateInitialSpread({ ...state, definition: state.definition, id: spread.id });
        }
        checkInsertion(spread, operation.after);
        registerSpread(spread, operation.ref);
        insertAfter(spread, operation.after);
        changed('Inserted page pair ' + spread.id, [spread.id], true);
        break;
      }
      case 'clear_page': {
        const spread = findSpread(operation.spread);
        const position = { index: project.spreads.indexOf(spread), count: project.spreads.length };
        if (!hasFacingPages(format) || spanRequiredAt(position.index, position.count, format) !== 'spread') {
          fail('INCOMPATIBLE_LAYOUT', 'Blank pages require a full facing sheet.');
        }
        const plan = switchLayout(spread, { page: operation.page }, template.spreads);
        changed('Cleared ' + operation.page + ' page of ' + spread.id, [spread.id], plan.reflow);
        break;
      }
      case 'swap_pages': {
        const spread = findSpread(operation.spread);
        if (!spread.split) fail('INVALID_OPERATION', 'Only split sheets have pages to swap.');
        for (const side of ['left', 'right'] as const) {
          const definition = spread.pages?.[side]?.definition;
          const layout = definition ? findLayout(definition) : undefined;
          if (layout?.sides && !layout.sides.includes(side === 'left' ? 'right' : 'left')) {
            fail('INCOMPATIBLE_LAYOUT', 'A page layout is restricted to its current side.');
          }
        }
        swapPages(spread);
        changed('Swapped pages of ' + spread.id, [spread.id], true);
        break;
      }
      case 'duplicate_spread': {
        const source = findSpread(operation.spread);
        const spread = { ...structuredClone(source), id: newSpread(source.definition).id };
        checkInsertion(spread, operation.after === undefined ? source.id : operation.after);
        registerSpread(spread, operation.ref);
        insertAfter(spread, operation.after === undefined ? source.id : operation.after);
        changed('Duplicated spread ' + source.id + ' as ' + spread.id, [spread.id], true);
        break;
      }
      case 'move_spread': {
        const spread = findSpread(operation.spread);
        const after = operation.after === null ? undefined : findSpread(operation.after);
        if (spread === after) break;
        const before = project.spreads.indexOf(spread);
        const position = after ? project.spreads.filter((other) => other !== spread).indexOf(after) + 1 : 0;
        if (position === before) break;
        const ordered = spreadOrder(project.spreads, spread.id, position, { spreads: template.spreads, format });
        if (!ordered) {
          fail('INVALID_POSITION', 'This move would put a spread where ' + format.label + ' does not allow it: the book must open on a single ' +
            'right page and close on a single left page, with full spreads between them. Spreads cannot move into or out of those ends.');
        }
        project.spreads = ordered;
        changed('Moved spread ' + spread.id, [spread.id], true);
        break;
      }
      case 'remove_spread': {
        const spread = findSpread(operation.spread);
        project.spreads.splice(project.spreads.indexOf(spread), 1);
        changed('Removed spread ' + spread.id, [spread.id], true);
        break;
      }
      case 'switch_layout': {
        if (operation.cover) {
          const layout = coverLayout(operation.definition);
          if (project.cover?.definition === operation.definition) break;
          if (project.cover) project.cover.definition = operation.definition;
          else project.cover = { definition: operation.definition, params: {}, boxes: {}, elements: {} };
          changed('Selected cover layout ' + layout.label, [coverInstance]);
          break;
        }
        const spread = findSpread(operation.spread!);
        findLayout(operation.definition);
        const position = { index: project.spreads.indexOf(spread), count: project.spreads.length };
        if (operation.page) {
          if (!hasFacingPages(format) || spanRequiredAt(position.index, position.count, format) !== 'spread') {
            fail('INCOMPATIBLE_LAYOUT', 'Page layout changes require a full facing sheet. Omit page at book ends or in non-facing formats.');
          }
          if (!editorLayoutChoices(template.spreads, spread, format, position, operation.page).includes(operation.definition)) {
            fail('INCOMPATIBLE_LAYOUT', 'The layout is not allowed on the requested page.');
          }
          const plan = switchLayout(spread, editorLayoutTarget(template.spreads, operation.definition, format, position, operation.page), template.spreads);
          changed('Changed layout of ' + spread.id + ' ' + operation.page + '. ' + describeLayoutChange(plan), [spread.id], plan.reflow);
          break;
        }
        if (spread.split) {
          const layout = template.spreads[operation.definition];
          if (!spanAllowedAt(layout.span ?? 'spread', position.index, position.count, format, layout.sides)) {
            fail('INCOMPATIBLE_LAYOUT', 'Specify page to change an individual page, or choose a spread layout to merge the sheet.');
          }
        } else if (!layoutChoices(template.spreads, spread.definition, format, position).includes(operation.definition)) {
          const required = spanRequiredAt(position.index, position.count, format);
          if (template.spreads[operation.definition].span !== required && required !== own(template.spreads, spread.definition)?.span) {
            fail('INCOMPATIBLE_LAYOUT', required === 'left' || required === 'right'
              ? 'This position requires a page layout that allows the ' + required + ' side in ' + format.label + '.'
              : 'This position requires a layout with span: \'' + required + '\' in ' + format.label + '.');
          }
          fail('INCOMPATIBLE_LAYOUT', spanFits(template.spreads[operation.definition].span, format)
            ? 'A layout switch must keep the same page footprint.'
            : 'Layout ' + operation.definition + ' does not fit the book\'s format ' + format.label + (hasFacingPages(format)
              ? ', which has facing pages. Choose a spread layout.' : ', which has no facing pages. Choose a single-page layout.'));
        }
        if (!spread.split && spread.definition === operation.definition) break;
        const plan = switchLayout(spread, operation.definition, template.spreads);
        changed('Changed layout of ' + spread.id + '. ' + describeLayoutChange(plan), [spread.id], plan.reflow);
        break;
      }
      case 'assign_source': {
        const { sheet: spread, state } = commandState(operation);
        requireBoxKind(state, operation.box, operation.kind);
        requireSource(operation.kind, operation.source);
        const before = own(state.boxes, operation.box);
        const source = operation.kind === 'photo' ? before?.photo : before?.text;
        // It changes nothing, and says so in `unchanged`, so a batch's lists account for each of its commands (27 Nov).
        if (source === operation.source && !before?.crops && !before?.focus && !before?.rotation && !before?.mirror) {
          unchanged.push(operation.kind[0].toUpperCase() + operation.kind.slice(1) + ' ' + operation.source + ' was already in ' + operation.box + ' on ' + spread.id);
          break;
        }
        const replacement = { ...boxBase(before), ...(operation.kind === 'photo' ? { photo: operation.source } : { text: operation.source }) };
        state.boxes[operation.box] = replacement;
        changed('Assigned ' + operation.kind + ' ' + operation.source + ' to ' + operation.box, [spread.id], operation.kind === 'text');
        break;
      }
      case 'replace_source': {
        requireSource('photo', operation.source);
        requireSource('photo', operation.with);
        if (operation.source === operation.with) break;
        const places = placesOf('photo', new Set([operation.source]));
        const before = options.photo?.(operation.source), after = options.photo?.(operation.with);
        // A crop frames the same part of a photo of the same shape; of another one, or an unknown one, it is dropped.
        const sameShape = !!before && !!after && Math.abs(before.width / before.height - after.width / after.height) <= 0.01 * (before.width / before.height);
        // Each placement says what became of its crop (API-021, 26 Nov): kept, reset to a centred fill, or none was saved.
        const kept: string[] = [], reset: string[] = [], none: string[] = [];
        for (const { id, boxes } of places) for (const { state, location, box, aside } of boxes) {
          state.photo = operation.with;
          const where = (id === coverInstance ? 'cover' : id) + (location === 'spread' ? '' : ' ' + location) + ' ' + box + (aside ? ' (set aside)' : '');
          // How the box turned the photo belongs with its crop: kept for the same picture, dropped for another.
          if (!sameShape) { delete state.rotation; delete state.mirror; }
          if (!state.crops && !state.focus) { none.push(where); continue; }
          if (sameShape) { kept.push(where); continue; }
          delete state.crops; delete state.focus;
          reset.push(where);
        }
        const caption = own(photoIndex, operation.source)!.caption, replacement = own(photoIndex, operation.with)!;
        const captioned = !!caption && replacement.caption === undefined && !after?.caption;
        if (captioned) replacement.caption = caption;
        if (!places.length && !captioned) break;
        changed(listedPlaces('Replaced photo ' + operation.source + ' with ' + operation.with + ' in ' + counted(places),
          [['crop kept', kept], ['crop reset, as the shapes ' + (before && after ? 'differ' : 'are not known'), reset], ['no crop saved', none]],
          captioned ? '; caption copied' : ''), [...places.map((place) => place.id), ...(captioned ? usersOf(operation.with) : [])]);
        break;
      }
      case 'remove_sources': {
        const ids = [...new Set(operation.sources)];
        const registry = operation.kind === 'photo' ? photoIndex : operation.kind === 'text' ? project.texts : project.files;
        const unknown = ids.find((source) => !Object.hasOwn(registry, source));
        if (unknown !== undefined) fail('SOURCE_NOT_FOUND', 'Unknown ' + operation.kind + ' source ' + unknown + '.');
        const what = ids.length === 1 ? operation.kind + ' ' + ids[0] : ids.length + ' ' + operation.kind + 's';
        if (operation.kind === 'file') {
          const usage = assetUsage({ project, photoIndex }, project.spreads.map(({ id }) => id)).file;
          const used = ids.flatMap((source) => usage[source] ?? []);
          const everywhere = used.some(({ spread }) => !spread);
          removeFromBook(next, ids.map((source) => ({ kind: 'file', id: source })));
          changed('Removed ' + what + ' from the book' + (used.length ? '; cleared from ' + [...new Set(used.map(({ spread, cover }) => cover ? 'the cover' : spread || 'book settings'))].join(', ') : '; unused'),
            // A book setting may show anywhere, also on the cover.
            everywhere ? [...allSpreads(), ...(project.cover ? [coverInstance] : [])] : [...new Set(used.map(({ spread }) => spread))], used.length > 0);
        } else {
          const places = placesOf(operation.kind, new Set(ids));
          removeFromBook(next, ids.map((source) => ({ kind: operation.kind === 'photo' ? 'photo' : 'markdown', id: source })));
          changed('Removed ' + what + ' from the book; cleared ' + (places.length ? counted(places) : 'no boxes'), places.map((place) => place.id), operation.kind === 'text' && places.length > 0);
        }
        removedSources = true;
        break;
      }
      case 'clear_box': {
        const { sheet: spread, state } = commandState(operation);
        // A photo set's ID empties the set: every item goes, those beyond its max too, as Discard does for a set aside.
        // An item's key removes the item, as an item always holds a photo.
        if (own(state.sets ?? {}, operation.box) || (!own(state.boxes, operation.box) && own(layoutOf(state).boxes, operation.box)?.type === 'photoSet')) {
          const items = [...own(state.sets ?? {}, operation.box) ?? []];
          for (const key of items) removeSetItem(state, key);
          if (items.length) changed('Cleared photo set ' + operation.box + ' (' + items.length + (items.length === 1 ? ' photo)' : ' photos)'), [spread.id]);
          break;
        }
        const set = itemSet(state, operation.box);
        if (set !== undefined) {
          const photo = state.boxes[operation.box]?.photo;
          removeSetItem(state, operation.box);
          changed('Removed item ' + operation.box + (photo ? ' (photo ' + photo + ')' : '') + ' from photo set ' + set, [spread.id]);
          break;
        }
        const before = own(state.boxes, operation.box);
        // Saved content outside the current layout, including content no layout declares any more, can be cleared too.
        if (!before) findBox(state, operation.box);
        if (!before || (!before.photo && !before.text && !before.crops && !before.focus && !before.rotation && !before.mirror)) break;
        const layouts = operation.cover ? template.coverLayouts ?? {} : template.spreads;
        if (Object.values(layouts).some((layout) => own(layout.boxes, operation.box))) discardContent(state, operation.box);
        // No layout can show or edit this box, so its parameters go with its content.
        else delete state.boxes[operation.box];
        changed('Cleared box ' + operation.box, [spread.id], !!before.text);
        break;
      }
      case 'place_kept': {
        const { id: sheetId, sheet, kept } = findKept(operation);
        if (kept.items) fail('BOX_TYPE_MISMATCH', 'Photo set ' + kept.id + ' is set aside as a whole and goes in no box. It shows again in a layout with this set.');
        const { page, box } = operation.to;
        const { state } = commandState(operation.cover ? { cover: true } : { spread: sheet.id, page });
        requireBoxKind(state, box, kept.kind);
        if (!own(layoutOf(state).boxes, box)) fail('BOX_TYPE_MISMATCH', 'Box ' + box + ' is an item of photo set ' + itemSet(state, box) + '. Content set aside goes in a box of its own.');
        const before = own(state.boxes, box), held = before?.photo ?? before?.text;
        if (held && !operation.swap) fail('BOX_NOT_EMPTY', 'Box ' + box + ' holds ' + (before?.photo ? 'photo ' : 'text ') + held + '. Choose an empty box, or set swap to exchange the two.');
        placeKeptContent(sheet, kept, { box, page });
        changed('Placed ' + kept.kind + ' ' + kept.source + ', which was set aside, in ' + box + (held ? '; ' + (before?.photo ? 'photo ' : 'text ') + held + ' is set aside' : ''),
          [sheetId], kept.kind === 'text');
        break;
      }
      case 'discard_kept': {
        const { id: sheetId, sheet, kept } = findKept(operation);
        const count = kept.items?.length;
        discardKeptContent(sheet, kept);
        changed('Discarded ' + (count ? 'photo set ' + kept.id + ' (' + count + (count === 1 ? ' photo)' : ' photos)') : kept.kind + ' ' + kept.source) + ', which was set aside', [sheetId]);
        break;
      }
      case 'swap_content': {
        const { sheet: fromSheet, state: from } = commandState(operation.from);
        const { sheet: toSheet, state: to } = commandState(operation.to);
        const fromType = findBox(from, operation.from.box).type;
        if (findBox(to, operation.to.box).type !== fromType) fail('BOX_TYPE_MISMATCH', 'Swapped boxes must accept the same content type.');
        if (from === to && operation.from.box === operation.to.box) break;
        const moving = own(from.boxes, operation.from.box);
        const displaced = own(to.boxes, operation.to.box);
        if (!moving?.photo && !moving?.text) fail('EMPTY_BOX', 'The source box has no content to swap.');
        for (const state of [moving, displaced]) {
          const source = state?.photo ?? state?.text;
          if (!source) continue;
          const kind = state?.photo ? 'photo' : 'text';
          if ((kind === 'photo' ? 'photo' : 'markdown') !== fromType) fail('BOX_TYPE_MISMATCH', 'Stored box content has the wrong type.');
          requireSource(kind, source);
        }
        // Two items of one set change places in its order; their box states, parameters and crops stay with their keys.
        const fromSet = itemSet(from, operation.from.box);
        if (from === to && fromSet !== undefined && itemSet(to, operation.to.box) === fromSet) {
          dragContent(from, operation.from.box, to, { box: operation.to.box }, undefined, template.spreads, toSheet as SpreadState);
          changed('Swapped the places of ' + operation.from.box + ' and ' + operation.to.box + ' in photo set ' + fromSet, [fromSheet.id]);
          break;
        }
        if (moving.photo === displaced?.photo && moving.text === displaced?.text && !moving.crops && !displaced?.crops &&
            moving.focus?.centerX === displaced?.focus?.centerX && moving.focus?.centerY === displaced?.focus?.centerY &&
            moving.rotation === displaced?.rotation && moving.mirror === displaced?.mirror) break;
        if (!displaced) to.boxes[operation.to.box] = { params: {} };
        // An item moves as it is dragged (dragContent): into an empty fixed box it moves out of its set, which loses the
        // item, so no item is ever left without a photo; with a filled box, or an item of another set, it swaps content.
        // A filled fixed box and an item swap content either way round: both hold a photo afterwards.
        if (fromSet !== undefined) dragContent(from, operation.from.box, to, { box: operation.to.box }, undefined, template.spreads, toSheet as SpreadState);
        else swapContent(from, operation.from.box, to, operation.to.box);
        changed((fromSet !== undefined && !displaced?.photo ? 'Moved item ' + operation.from.box + ' of photo set ' + fromSet + ' to '
          : 'Swapped content between ' + operation.from.box + ' and ') + operation.to.box, [fromSheet.id, toSheet.id], fromType === 'markdown');
        break;
      }
      case 'set_crop': {
        const { sheet: spread, state } = commandState(operation);
        requireBoxKind(state, operation.box, 'photo');
        const box = own(state.boxes, operation.box);
        if (!box?.photo) fail('EMPTY_BOX', 'Assign a photo before setting its crop.');
        requireSource('photo', box.photo);
        const before = JSON.stringify(box);
        if (operation.rotation !== undefined || operation.mirror !== undefined) {
          const current = orientationOf(box);
          // The crops saved for the spread's other layouts, and the focus, follow the picture.
          reorient(box, { rotation: operation.rotation ?? current.rotation, mirror: operation.mirror ?? current.mirror });
        }
        setPlacement(box, state.definition!, { centerX: operation.centerX, centerY: operation.centerY, zoom: operation.zoom });
        if (before !== JSON.stringify(box)) changed('Updated crop of ' + operation.box, [spread.id]);
        break;
      }
      case 'turn_photo': {
        const { sheet: spread, state } = commandState(operation);
        requireBoxKind(state, operation.box, 'photo');
        const box = own(state.boxes, operation.box);
        if (!box?.photo) fail('EMPTY_BOX', 'Assign a photo before turning it.');
        requireSource('photo', box.photo);
        turn(box, operation.by);
        const how = { left: ['Turned', 'left'], right: ['Turned', 'right'], 'flip-horizontal': ['Flipped', 'horizontally'], 'flip-vertical': ['Flipped', 'vertically'] }[operation.by];
        changed(how[0] + ' photo of ' + operation.box + ' ' + how[1], [spread.id]);
        break;
      }
      // Item operations on a photo set, as the list item operations are on a list: the set takes no more than its
      // max, counting the items it keeps beyond it, and a batch is atomic, so a command that would overfill it is
      // refused as a whole rather than placing what fits.
      case 'add_set_items': {
        const { sheet: spread, state } = commandState(operation);
        const declared = findSet(state, operation.box)!;
        for (const source of operation.sources) requireSource('photo', source);
        const at = operation.before === undefined ? undefined : findItem(state, operation.box, operation.before);
        const room = setRoom(declared, state, operation.box);
        if (operation.sources.length > room) {
          const count = own(state.sets ?? {}, operation.box)?.length ?? 0, photos = (n: number) => n + (n === 1 ? ' photo' : ' photos');
          fail('SET_FULL', 'Photo set ' + operation.box + ' holds at most ' + photos(declared.max!) + ' and has ' + count + ', so ' +
            (room ? 'only ' + photos(room) + ' more ' + (room === 1 ? 'fits' : 'fit') : 'it takes no more') + '. Add fewer photos, or remove items first (remove_set_item).');
        }
        const keys = appendSetItems(state, operation.box, operation.sources.map((photo) => ({ photo })), template.spreads, spread as SpreadState);
        if (at !== undefined) {
          const order = state.sets![operation.box].filter((key) => !keys.includes(key));
          state.sets![operation.box] = [...order.slice(0, at), ...keys, ...order.slice(at)];
        }
        // The change names each new item's key, which later commands address it by.
        changed('Added ' + (keys.length === 1 ? 'photo ' + operation.sources[0] + ' to photo set ' + operation.box + ' as ' + keys[0]
          : keys.length + ' photos to photo set ' + operation.box + ': ' + keys.map((key, i) => key + ' (' + operation.sources[i] + ')').join(', ')), [spread.id]);
        break;
      }
      case 'remove_set_item': {
        const { sheet: spread, state } = commandState(operation);
        findSet(state, operation.box, true);
        findItem(state, operation.box, operation.item);
        const photo = state.boxes[operation.item]?.photo;
        removeSetItem(state, operation.item);
        changed('Removed item ' + operation.item + (photo ? ' (photo ' + photo + ')' : '') + ' from photo set ' + operation.box, [spread.id]);
        break;
      }
      case 'move_set_item': {
        const { sheet: spread, state } = commandState(operation);
        findSet(state, operation.box, true);
        const from = findItem(state, operation.box, operation.item);
        if (operation.before === operation.item) fail('INVALID_POSITION', 'An item cannot move before itself.');
        if (operation.before !== null) findItem(state, operation.box, operation.before);
        const order = state.sets![operation.box].filter((key) => key !== operation.item);
        order.splice(operation.before === null ? order.length : order.indexOf(operation.before), 0, operation.item);
        if (order.indexOf(operation.item) === from) break;
        state.sets![operation.box] = order;
        changed('Moved item ' + operation.item + ' in photo set ' + operation.box, [spread.id]);
        break;
      }
      case 'set_photo_metadata': {
        const photo = own(photoIndex, operation.photo) ?? fail('SOURCE_NOT_FOUND', 'Unknown photo source ' + operation.photo + '.');
        let updated = false;
        for (const [key, value] of Object.entries(operation.values)) {
          const field = key as keyof typeof operation.values;
          if (value === null && Object.hasOwn(photo, field)) { delete photo[field]; updated = true; }
          else if (value !== null && value !== undefined && photo[field] !== value) { photo[field] = value; updated = true; }
        }
        if (updated) changed('Updated photo metadata for ' + operation.photo,
          usersOf(operation.photo));
        break;
      }
    }
    operationIndex++;
  }
  const renumbered = renumberedSpreads(files.project.spreads, template.format, project.spreads, format, template.spreads, affected);
  next.project = storedCover(next.project, files.project, template);
  return { files: next, changes, ...(unchanged.length ? { unchanged } : {}), affectedSpreads: inBookOrder(affected, files.project.spreads, project.spreads),
    ...(renumbered ? { renumbered } : {}), ...(affectedCover ? { affectedCover: true as const } : {}),
    ...(removedSources ? { removedSources: true as const } : {}), references, reflow };
}

// Book order after the batch. A removed spread follows the nearest spread before it that is still in the book, and
// removed neighbours keep their former order; a spread both inserted and removed by the batch comes last.
function inBookOrder(ids: ReadonlySet<string>, before: SpreadState[], after: SpreadState[]) {
  const index = new Map(after.map(({ id }, at) => [id, at]));
  const formerly = before.map(({ id }) => id);
  const key = (id: string) => {
    const now = index.get(id);
    if (now !== undefined) return now;
    const was = formerly.indexOf(id);
    if (was < 0) return Infinity;
    for (let at = was - 1; at >= 0; at--) {
      const kept = index.get(formerly[at]);
      if (kept !== undefined) return kept + 0.5 + was / (formerly.length + 1) / 2;
    }
    return -0.5 + was / (formerly.length + 1) / 2;
  };
  return [...ids].sort((a, b) => key(a) - key(b));
}

// The spreads kept by the batch whose page numbers changed while their content did not.
export function renumberedSpreads(before: SpreadState[], beforeFormat: Pick<PrintFormat, 'label' | 'structure'>, after: SpreadState[],
  afterFormat: Pick<PrintFormat, 'label' | 'structure'>, layouts: TemplateInfo['spreads'], affected: ReadonlySet<string>) {
  const pagesOf = (spreads: SpreadState[], format: Pick<PrintFormat, 'label' | 'structure'>) => {
    const sequence = pageSequence(spreads.map((spread) => layoutFootprint(spread, layouts)), format).spreads;
    return new Map(spreads.map(({ id }, at) => [id, pageNumbers(sequence[at].page)]));
  };
  const was = pagesOf(before, beforeFormat);
  const moved = [...pagesOf(after, afterFormat)].filter(([id, pages]) =>
    !affected.has(id) && was.has(id) && was.get(id)!.join() !== pages.join());
  if (!moved.length) return undefined;
  // Runs of consecutive pages, so spreads that kept their numbers between two moved ones are not counted in.
  const numbers = [...new Set(moved.flatMap(([, pages]) => pages))].sort((a, b) => a - b);
  const runs: [number, number][] = [];
  for (const page of numbers) {
    const last = runs.at(-1);
    if (last && page === last[1] + 1) last[1] = page; else runs.push([page, page]);
  }
  const shown = runs.slice(0, 4).map(([first, last]) => first === last ? String(first) : first + '–' + last).join(', ') + (runs.length > 4 ? ', …' : '');
  return moved.length + (moved.length === 1 ? ' spread, now ' : ' spreads, now ') + (numbers.length === 1 ? 'page ' : 'pages ') + shown;
}
