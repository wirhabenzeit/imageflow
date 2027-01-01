// What the app asks of a page that draws a book (`/render/<book>?view=…`), as one schema. The page answers as `window.imageflowRender` (src/render-page.ts); the app evaluates a call of it in the
// page (`RenderAsk` of mac/Sources/Protocol/RenderPage.swift) and reads the answer as the Swift type that is generated from here. Template code runs in the same page and can answer in its
// place, so an answer decides only what becomes of this book.
//
// As with page-protocol.ts, only the types of this file are part of a page.
import { z } from 'zod';
import { asks, boolean, done, int, jsonValue, named, number, sheetPlaces, string } from './protocol-schema';
import type { Asks, AskTypes } from './protocol-schema';

/** Something found wrong with the book: `Issue` of src/render-status.ts. */
const finding = named('RenderFinding', z.object({
  message: string, code: string.optional(), spread: string.optional(), where: string.optional(), cover: boolean.optional(), box: string.optional(), element: string.optional(),
  source: string.optional(), parameter: string.optional(), page: string.optional(), details: z.record(string, jsonValue).optional(), suggestion: string.optional(),
  sourceKind: string.optional(), state: string.optional(), problem: string.optional(), away: string.optional(),
}));

/** What a page that drew the book for print says of its PDF (src/print-plan.ts). */
const printPlan = named('PrintPlan', z.object({
  /** The output sheet in mm. */
  outputWidth: number, height: number,
  pages: z.array(named('PrintPlanPage', z.object({
    /** How findings name the page. */
    where: string,
    /** In points, from the lower left corner. */
    trim: named('PrintPlanBox', z.object({ x: number, y: number, width: number, height: number })),
    /** An original that this page shows could not be read, so it is marked. */
    unavailable: boolean,
  }))),
  forbidTransparency: boolean,
  /** In bytes. */
  maxFileSize: int.optional(),
  warnings: z.array(finding), errors: z.array(finding),
}));

/** In CSS pixels of the page. */
const place = { x: number, y: number, width: number, height: number };
/** `navigate`: the page shows something else, and cannot draw this without being loaded for it. */
const outcome = { message: string.optional(), times: string.optional() };

export const renderAsks = {
  /** Whether the book is drawn, at once when it is and else after `waitMs`. */
  status: asks({ waitMs: int.optional(),
    /** What to say of a book that is drawn, or could not be: `findings` or the whole `report`. */
    saying: z.enum(['findings', 'report']).optional(),
  }, named('RenderState', z.object({
    state: z.enum(['drawing', 'ready', 'error']),
    /** While it draws: for how long nothing has started or finished (src/render-budget.ts). */
    quietMs: int.optional(),
    /** Why it could not be drawn. */
    message: string.optional(),
    findings: named('RenderFindingsReport', z.object({ units: int, warnings: z.array(finding), errors: z.array(finding) })).optional(),
    /** `RenderStatus` of src/render-status.ts, as it is, and `PreviewOutcome` of src/preview.ts for a page that draws one. */
    report: jsonValue.optional(), preview: jsonValue.optional(),
  }))),
  /** Of a page of `view=sheet`: waits until the sheet of `address` is drawn with its fonts and images, and up to `picturesMs` for the pictures that its template draws. `reusing`: the page
   * shows another sheet of the book, and goes to this one in place. */
  sheet: asks({ address: string, reusing: boolean, timeoutMs: int, picturesMs: int }, named('RenderedSheetReply', z.object({
    state: z.enum(['ready', 'error', 'navigate']), ...outcome,
    sheet: named('RenderedSheet', z.object({ ...place,
      /** What became of the pictures that the template draws: some may still be drawing, or have failed. */
      pictures: z.enum(['drawn', 'drawing', 'failed']),
      places: sheetPlaces.optional() })).optional(),
  }))),
  /** Of a page of `view=layouts`: waits until every choice of `address` is drawn. `reusing`: the page shows another batch, and draws this one without being loaded again, also of another
   * state of the book if its template is the same. */
  layouts: asks({ address: string, reusing: boolean, timeoutMs: int }, named('RenderedLayoutsReply', z.object({
    /** `pending`: it takes longer than `timeoutMs`. `stopped`: by `stop`, or for another batch. */
    state: z.enum(['ready', 'error', 'navigate', 'pending', 'stopped']), ...outcome,
    layouts: named('RenderedLayouts', z.object({ width: number, height: number,
      /** By the ID of the layout, or `__blank__` for the blank page that a full sheet can split off. */
      tiles: z.array(named('RenderedTile', z.object({ id: string, ...place }))),
      /** Some lack a picture that their template draws. */
      isOwed: boolean })).optional(),
  }))),
  /** Of a page that drew the book for print, once before it is printed: marks the pages whose originals could not be read. */
  print: asks({}, printPlan),
  /** Of the page of `view=declarations`: waits until the template has loaded or failed. */
  declarations: asks({}, named('ReportedDeclarations', z.object({
    /** `TemplateInfo` of src/template-info.ts, in the format of the book, and the ID of the template's default format. */
    info: jsonValue.optional(), defaultFormatId: string.optional(),
    error: string.optional(), issues: jsonValue.optional(),
  }))),
  /** Nobody waits any more for the layouts that the page draws. */
  stop: asks({}, done),
} satisfies Asks;

export type RenderAsks = AskTypes<typeof renderAsks>;
/** `window.imageflowRender`. */
export type RenderPage = { [K in keyof RenderAsks]: (params: RenderAsks[K]['params']) => Promise<RenderAsks[K]['result']> };
declare global {
  interface Window { imageflowRender?: RenderPage }
}
