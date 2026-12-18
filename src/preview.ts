import { z } from 'zod';
import { pageNumbers } from './format';
import type { pageSequence, PrintSide, UnitPages } from './format';
import type { SpreadState } from './project';
import { identifier } from './project';
import type { RenderStatus, TemplateInfo } from './desktop';

export const maxPreviewEdge = 1600;
export const previewTargets = 'Use {spread} for a spread, {spread, side} for one page, {page} with a positive page number and expectedRevision, {cover: true} for a cover, {spread, box} or {cover: true, box} for a close-up (also accepts element), {spreads: [...]} for a contact sheet, or {spread, picker: true} for a layout family\'s picker.';
const owner = identifier.refine((id) => id.length <= 256);
const paddingMm = z.number().min(0).max(20).default(2).describe('Margin around the box or element, in millimetres.');
// `spread` validates the spread target. Draft checks also accept `$alias` batch references, resolved before rendering.
export const makePreviewRequestSchema = (spread: z.ZodType<string, string>) => {
  // An ID may be given by its start (spreadByPrefix); commands need the exact ID.
  const spreadId = spread.describe('Spread ID or its unique start (6+ characters), or a $ref of a spread inserted by the draft.');
  return z.strictObject({
    target: z.union([
      z.strictObject({ spread: spreadId, side: z.enum(['left', 'right', 'page']).optional()
        .describe('One page of a facing spread (left, right), or page in a format without facing pages. Omit for the whole spread.') })
        .describe('A spread or one of its pages.'),
      z.strictObject({ page: z.int().positive().describe('Page number as printed in the book.') })
        .describe('The spread that holds this page. Requires expectedRevision.'),
      z.strictObject({ cover: z.literal(true), box: owner.optional().describe('Cover box ID.'),
        element: owner.optional().describe('Cover element ID.'), paddingMm: paddingMm.optional() })
        .refine(({ box, element }) => !(box && element), 'Choose either a cover box or a cover element.')
        .describe('The exterior cover. Name a box or element for a close-up.'),
      z.strictObject({ spread: spreadId, page: z.enum(['left', 'right']).optional().describe('Facing page of a split sheet.'), box: owner.describe('Box ID.'), paddingMm }).describe('A close-up of one box.'),
      z.strictObject({ spread: spreadId, page: z.enum(['left', 'right']).optional().describe('Facing page of a split sheet.'), element: owner.describe('Element ID.'), paddingMm }).describe('A close-up of one element.'),
      z.strictObject({ spread: spreadId, page: z.enum(['left', 'right']).optional().describe('Facing page of a split sheet.'), picker: z.literal(true),
        family: owner.optional().describe('Layout family; by default the shown layout\'s.'),
        current: owner.optional().describe('Variant to show as chosen; by default the saved layout.'),
        choose: z.string().min(1).max(200).optional().describe('Click the picker control with this label and report the variant chosen.') })
        .describe('A layout family\'s picker, as the settings show it. Nothing is saved.'),
      z.strictObject({ spreads: z.array(spreadId).min(1).max(12).describe('Up to 12 spreads, in order.'),
        columns: z.int().min(1).max(4).default(3).describe('Spreads per row.') })
        .describe('A labelled contact sheet of several spreads.'),
    ]).describe('Spread, page, cover, close-up, picker or contact sheet.'),
    bounds: z.enum(['trim', 'bleed']).default('trim').describe('Crop to the trimmed page, or include the bleed.'),
    maxEdge: z.int().min(1).max(maxPreviewEdge).default(1000).describe('Longest image edge in pixels. Contact sheets need at least 128.'),
    format: z.enum(['png', 'jpeg']).default('png').describe('Image encoding. JPEG is smaller for photo-heavy spreads.'),
    guides: z.boolean().default(false).describe('Draw trim (magenta) and safe-area (cyan, dashed) guides over the artwork.'),
    labels: z.boolean().default(false).describe('Outline every box and element and label it with its ID.'),
  }).refine((request) => !('spreads' in request.target) || request.maxEdge >= 128,
    'Contact sheets require maxEdge of at least 128 pixels.');
};
export const previewRequestSchema = makePreviewRequestSchema(identifier.refine((id) => id.length <= 256));

export type PreviewRequest = z.input<typeof previewRequestSchema>;
export type PagePreviewMetadata = {
  width: number;
  height: number;
  widthMm: number;
  heightMm: number;
  bounds: 'trim' | 'bleed';
  spread: string;
  side: PrintSide;
  page: { left?: number; right?: number; number?: number };
  // Axis-aligned crop, in millimetres from the full sheet's outer bleed corner.
  detail?: { box?: string; element?: string; xMm: number; yMm: number };
  // Present when the image carries requested guide or label overlays rather than clean artwork.
  guides?: true; labels?: true;
};
export type ContactSheetMetadata = {
  kind: 'contact-sheet'; width: number; height: number; bounds: 'trim' | 'bleed'; columns: number;
  // Present on synthetic fixture sheets: the banner text drawn across the top `height` pixels.
  banner?: { text: string; height: number };
  guides?: true; labels?: true;
  // Pixel positions address each image inside the contact sheet. Physical sizes belong to its cells, not the collage.
  cells: (PagePreviewMetadata & { x: number; y: number; label: string })[];
};
// A layout family's picker, drawn as the settings show it (API-008). `chosen` is the variant a `choose` click picked.
export type PickerPreviewMetadata = {
  kind: 'picker'; width: number; height: number; spread: string; page?: 'left' | 'right'; family: string; picker: 'choice' | 'choices' | 'component';
  variants: { id: string; label: string; variant: Record<string, string | number | boolean> }[];
  current: string; chosen?: string; notices?: string[];
};
export type CoverPreviewMetadata = Omit<PagePreviewMetadata, 'spread' | 'side' | 'page'> & {
  cover: true; interiorPages: number; previewPages?: number;
};
export type PreviewMetadata = PagePreviewMetadata | ContactSheetMetadata | CoverPreviewMetadata | PickerPreviewMetadata;

// An unknown spread has the code commands give it (SPREAD_NOT_FOUND); other targets a book does not have, such as a page,
// a side, a box that is not drawn or a picker control, are preview-target-not-found.
type PreviewErrorCode = 'invalid-preview-request' | 'spread-not-found' | 'preview-target-not-found' |
  'cover-unavailable' | 'render-failed' | 'render-timeout' | 'preview-capture-failed';

export class PreviewError extends Error {
  // Declarations of a template that loaded before the book failed to render, when available.
  readonly template?: TemplateInfo;
  // Where the render failed: spreads, declarations or a stack, as the renderer reported them.
  readonly failure?: Pick<Extract<RenderStatus, { state: 'error' }>, 'layoutFailures' | 'declarationIssues' | 'stack'>;
  constructor(readonly code: PreviewErrorCode, message: string, options?: ErrorOptions & { template?: TemplateInfo;
    failure?: PreviewError['failure'] }) {
    super(message, options);
    this.name = 'PreviewError';
    if (options?.template) this.template = options.template;
    const { layoutFailures, declarationIssues, stack } = options?.failure ?? {};
    if (layoutFailures?.length || declarationIssues?.length || stack) {
      this.failure = { ...(layoutFailures?.length ? { layoutFailures } : {}), ...(declarationIssues?.length ? { declarationIssues } : {}), ...(stack ? { stack } : {}) };
    }
  }
}

export function parsePreviewRequest(value: unknown) {
  const parsed = previewRequestSchema.safeParse(value);
  if (!parsed.success) {
    const issue = parsed.error.issues[0];
    const path = issue.path.join('.');
    throw new PreviewError('invalid-preview-request', 'Invalid preview request' + (path ? ' (' + path + ')' : '') + '. ' + issue.message);
  }
  return parsed.data;
}

/** The spread an ID names: itself, or the only one that starts with it, at least six characters long (API-023). */
export function spreadByPrefix(ids: readonly string[], id: string) {
  if (ids.includes(id)) return id;
  const matches = id.length >= 6 ? ids.filter((candidate) => candidate.startsWith(id)) : [];
  if (matches.length === 1) return matches[0];
  throw new PreviewError('spread-not-found', matches.length ? 'Several spreads start with ' + id + ': ' + matches.slice(0, 5).join(', ') + '.'
    : 'Spread ' + id + ' does not exist in this book. List spreads with inspect_book view spreads.');
}

export function artworkTarget(spreads: Pick<SpreadState, 'id'>[], sequence: ReturnType<typeof pageSequence>,
  target: Exclude<ReturnType<typeof parsePreviewRequest>['target'], { spreads: string[] } | { cover: true } | { picker: true }>): { index: number; side: PrintSide; page: UnitPages; spread: string } {
  if ('page' in target && !('spread' in target)) {
    const index = sequence.spreads.findIndex(({ page }) => pageNumbers(page).includes(target.page));
    if (index < 0) throw new PreviewError('preview-target-not-found', 'Page ' + target.page + ' does not exist in this book.');
    const { page } = sequence.spreads[index];
    const side = page.number !== undefined ? 'page' : page.left === target.page ? 'left' : 'right';
    return { index, side, page: side === 'page' ? { number: target.page } : { [side]: target.page }, spread: spreads[index].id };
  }
  const index = spreads.findIndex(({ id }) => id === target.spread);
  if (index < 0) throw new PreviewError('spread-not-found', 'Spread ' + target.spread + ' does not exist in this book.');
  const { span, page } = sequence.spreads[index];
  // A unit without facing pages is one page; a single-page layout in a facing format is drawn as a spread.
  const side = ('side' in target ? target.side : 'page' in target ? target.page : undefined) ?? (page.number !== undefined ? 'page' : span === 'page' ? 'spread' : span);
  if (page.number !== undefined) {
    if (side !== 'page') throw new PreviewError('preview-target-not-found', 'Page ' + target.spread + ' has no ' + side + ' side: this format has no facing pages.');
    return { index, side, page, spread: target.spread };
  }
  if (side === 'spread') return { index, side, page, spread: target.spread };
  if (side === 'page') throw new PreviewError('preview-target-not-found', 'Spread ' + target.spread + ' is in a facing-pages format; use left, right or omit side.');
  const number = page[side];
  if (!number) throw new PreviewError('preview-target-not-found', 'Spread ' + target.spread + ' has no ' + side + ' page.');
  return { index, side, page: { [side]: number }, spread: target.spread };
}

declare global {
  interface Window {
    imageflowPreview?: { state: 'ready'; metadata: PreviewMetadata } | { state: 'error'; code: PreviewErrorCode };
  }
}
