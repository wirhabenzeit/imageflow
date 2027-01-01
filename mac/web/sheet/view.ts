// What the editors that open on the sheet know of it: the book, the sheet that is open with its page, and where its
// boxes and marked nodes are drawn. The layouts of a sheet are read here, the cover's as the spreads' are.
import { sheetTemplate } from '../../../src/cover-sheet';
import { assetUsage } from '../../../src/asset-usage';
import { pageLabel } from '../../../src/format';
import { editableSpread } from '../../../src/page-editor';
import { boxDeclaration } from '../../../src/photo-sets';
import type { BookGeometry } from '../../../src/book-geometry';
import type { TemplateInfo } from '../../../src/template-info';
import type { PageSide, SpreadState } from '../../../src/project';
import { sheetOf } from './facts';
import type { BookFacts } from './facts';

/** `hidden`: made for a box or element that the sheet does not draw. */
export type Target = BookGeometry['targets'][number] & { hidden?: boolean };
/** A box of a sheet, with the page it is on where the sheet is shown as pages. */
export type BoxAt = { spread: string; page?: PageSide; box: string };

export type SheetView = {
  facts: BookFacts;
  template: TemplateInfo | undefined;
  /** The sheet that is open. */
  spread: string | undefined;
  /** Where the frame on show drew the sheet's boxes and nodes: the book of a moment ago while a change is being drawn. */
  geometry: BookGeometry | undefined;
  /** The sheet is drawn as the book has it, so what is clicked is what is there. */
  interactive: boolean;
};

/** The template with the layouts of this sheet as its `spreads`. */
export const templateOf = ({ template }: Pick<SheetView, 'template'>, spread: string) => template && sheetTemplate(template, spread);

/** The state of a sheet, or of one of its pages; none where the sheet is not shown that way (any more). */
export const stateOf = ({ facts }: Pick<SheetView, 'facts'>, spread: string, page?: PageSide): SpreadState | undefined =>
  editableSpread(sheetOf(facts, spread), page);

/** What the layout declares for a box, those a photo set makes included. */
export function declarationOf(view: SheetView, { spread, page, box }: BoxAt, beyondMax = false) {
  const state = stateOf(view, spread, page);
  return boxDeclaration(templateOf(view, spread)?.spreads[state?.definition ?? ''], state, box, { beyondMax });
}

/** The photo or text a box holds. */
export function sourceOf(view: SheetView, { spread, page, box }: BoxAt): { kind: 'photo' | 'text'; id: string } | undefined {
  const held = stateOf(view, spread, page)?.boxes[box];
  return held?.photo ? { kind: 'photo', id: held.photo } : held?.text ? { kind: 'text', id: held.text } : undefined;
}

/** Where each photo and text of the book is placed, for the hint that a caption changes there too. */
export function usageOf({ summary, sequence, coverGeometry, coverDefinition }: BookFacts, template: TemplateInfo | undefined) {
  if (!summary) return { photo: {}, text: {} };
  return assetUsage(summary, summary.project.spreads.map((_, at) => pageLabel(sequence?.spreads[at]?.page ?? {})),
    coverGeometry && coverDefinition ? Object.keys(coverDefinition.boxes) : null, template?.spreads);
}
