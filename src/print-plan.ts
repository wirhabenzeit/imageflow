import { coverTrimBox, printSpecificationSchema, resolveCover } from './cover';
import type { Issue, RenderStatus } from './desktop';
import { formatSchema, pdfPoints, resolveFormat, trimBox } from './format';
import type { Rect } from './desktop';
import { parseDocument } from './project';
import { isUnavailableSource } from './source-diagnostics';

/**
 * What a finished PDF of the book has to be, worked out from what its render reports: the paper, each page's trim box and
 * the resources its format forbids. The Electron app and the document service ask with the status they waited for
 * (desktop/export-pdf.ts); the page that rendered the book for the native app answers itself (`window.imageflowPrintPlan`),
 * and Swift boxes and checks the PDF by it. Pure module: no host APIs.
 */
type ReadyStatus = Extract<RenderStatus, { state: 'ready' }>;

export type PrintPlan = {
  /** The output sheet in mm: what the print call sizes its paper from. */
  outputWidth: number;
  height: number;
  pages: {
    /** How findings name the page. */
    where: string;
    /** In points, from the lower left corner. */
    trim: Rect;
    /** An original this page shows could not be read, so it is marked. */
    unavailable: boolean;
  }[];
  forbidTransparency: boolean;
  /** In bytes. */
  maxFileSize?: number;
  warnings: Issue[];
  errors: Issue[];
};

/** What a page says at its foot when an original it shows could not be read. */
export const unavailableMark = 'ORIGINAL UNAVAILABLE - cached content or placeholder';

/** Refuses what a printer cannot take. */
export function printPlan(status: ReadyStatus, surface?: 'cover'): PrintPlan {
  const { template, units, errors, warnings } = status;
  const format = parseDocument(formatSchema, template.format, 'Print format');
  const resolved = resolveFormat(format);
  const cover = surface === 'cover' ? resolveCover(parseDocument(printSpecificationSchema,
    { interior: format, cover: template.coverFormats?.[template.formatId] }, 'Cover print specification'), status.pages) : undefined;
  if (cover && cover.status !== 'ready') throw new Error('The cover dimensions cannot be resolved for export.');
  if (!cover && !units.length) throw new Error('The book has no spreads yet. Add a spread before exporting.');
  const points = ({ x, y, width, height }: Rect): Rect => ({ x: pdfPoints(x), y: pdfPoints(y), width: pdfPoints(width), height: pdfPoints(height) });
  const missing = errors.filter(isUnavailableSource);
  const output = cover?.geometry.output ?? format.output;
  return {
    outputWidth: cover ? cover.geometry.sheet.width : resolved.outputWidth,
    height: cover ? cover.geometry.sheet.height : resolved.height,
    pages: cover ? [{ where: 'Cover', trim: points(coverTrimBox(cover)), unavailable: missing.some((issue) => issue.cover) }]
      : units.map(({ where, side, spread }) => ({ where, trim: points(trimBox(resolved, side)),
        unavailable: missing.some((issue) => !issue.spread || issue.spread === spread) })),
    forbidTransparency: output.transparency === 'forbid',
    ...(output.maxFileSize ? { maxFileSize: output.maxFileSize } : {}),
    warnings, errors,
  };
}
