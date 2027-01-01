// What the user does on the sheet, as the app is asked for it: the operations of a batch (mac/Sources/Agents/CommandSchemas.swift), what Undo
// calls the edit, and what it is meant for (`EditBasis`). An edit says what the user did and never what the book then
// is, so it holds for the book as the app has it by then; the app refuses it where the sheet, its layout, or what the
// box held is another one (docs/development/native/documents-and-window.md, "Edits from the page").
import type { CaptionRequest, EditOperation, OperationOnBox, TypedDraft } from '../../../src/edit-operations';
import type { EditBasis } from './hostEdits';
import type { EditTarget } from '../../../src/editing';
import { coverInstance, scopeSpread } from '../../../src/project';
import type { PageSide, Project, SpreadState } from '../../../src/project';
import { centered, getCrop, placementOf, turnNotice } from '../../../src/spread';
import type { Dimensions, Placement, Turn } from '../../../src/spread';

/** A sheet, or one of its pages, in the layout the user saw. */
export type Place = { spread: string; page?: PageSide; layout: string };
/** A box there, with the photo or text the user saw in it. */
export type BoxPlace = Place & { box: string; kind: 'photo' | 'text'; source: string };
/** `draft`: the backup of what was typed for it, which goes once it is in the book. `refusals`: what the user is told in place of the app's words, by the code of the refusal. */
export type SheetEdit = { label: string; draft?: TypedDraft; refusals?: Partial<Record<string, string>> } & ({ operations: EditOperation[]; expects: EditBasis } | { caption: CaptionRequest });

export const addressOf = ({ spread, page }: Omit<Place, 'layout'>) => spread === coverInstance ? { cover: true as const } : { spread, ...(page ? { page } : {}) };
export const basisOf = ({ spread, page, layout }: Place): EditBasis => ({ sheet: spread, ...(page ? { page } : {}), layout });
/** An operation on a box, which has the photo or text the user saw in it, or neither (no `source`). */
export const boxEdit = (at: Omit<BoxPlace, 'source'> & { source?: string }, label: string, operation: OperationOnBox): SheetEdit => ({ label,
  operations: [{ ...operation, ...addressOf(at), box: at.box } as EditOperation],
  expects: { ...basisOf(at), box: { id: at.box, kind: at.kind, ...(at.source === undefined ? {} : { source: at.source }) } } });

/** The crop a gesture left. One that fills the frame as a photo without a crop does is saved as that. */
export function cropEdit(at: BoxPlace, placement: Placement, photo: Dimensions, aspect: number, label = 'Crop updated'): SheetEdit {
  const drawn = (value: Placement) => JSON.stringify(placementOf(getCrop(photo, value, aspect), value.zoom));
  const { centerX, centerY, zoom } = drawn(placement) === drawn(centered) ? centered : placement;
  return boxEdit(at, label, { op: 'set_crop', centerX, centerY, zoom });
}
export const resetCropEdit = (at: BoxPlace) => boxEdit(at, 'Crop reset', { op: 'set_crop', ...centered });
export const turnEdit = (at: BoxPlace, by: Turn) => boxEdit(at, turnNotice[by], { op: 'turn_photo', by });
/** Takes the photo or text out of its box. `name` is what the layout calls the box. */
export const clearEdit = (at: BoxPlace, name: string) =>
  boxEdit(at, (at.kind === 'photo' ? 'Photo' : 'Text') + ' removed from ' + name, { op: 'clear_box' });

/** The value the book stores for a field; none where it has the template's default, which is not in the book. */
export function storedValue(project: Project, sheet: SpreadState, { scope, page, owner, key }: Pick<EditTarget, 'scope' | 'page' | 'owner' | 'key'>): unknown {
  const state = scopeSpread(sheet, page);
  const group = scope === 'element' ? state?.elements : state?.boxes;
  const values = scope === 'document' ? project.params : scope === 'spread' ? state?.params
    : group && Object.hasOwn(group, owner!) ? group[owner!].params : undefined;
  return values && Object.hasOwn(values, key) ? values[key] : undefined;
}
/** Text typed for a field over the value typing started from. */
export const fieldEdit = (at: Place, operations: EditOperation[], path: string, stored: unknown, label: string): SheetEdit => ({ label, operations,
  expects: { ...basisOf(at), values: [{ parameter: path, ...(stored === undefined ? {} : { value: stored }) }] } });
