import { z } from 'zod';
import { identifier } from './project';
import type { PageSide } from './project';
import { maxZoom } from './spread';

// The form of the operations that agents and pages send: what the MCP contract and the Swift types are generated from. They are carried
// out by the app (mac/Sources/BookCore/Commands).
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
  // New operations go last: the surface check compares the list by position.
  z.strictObject({ op: z.literal('turn_photo'), ...boxTarget.shape,
    by: z.enum(['left', 'right', 'flip-horizontal', 'flip-vertical']).describe('A quarter turn, or a flip.') })
    .refine(validAddress, addressMessage)
    .describe('Turn or flip the photo in a box from how it stands now; its crops keep their part of the picture.'),
]);
export const projectOperationsSchema = z.array(projectOperationSchema).min(1).max(100)
  .describe('Up to 100 operations, applied in order as one atomic step: either all succeed or none is saved.');
export const projectOperationNames = projectOperationSchema.options.map((schema) => schema.shape.op.value);
export type ProjectOperation = z.input<typeof projectOperationSchema>;
export type ProjectOperations = z.input<typeof projectOperationsSchema>;
