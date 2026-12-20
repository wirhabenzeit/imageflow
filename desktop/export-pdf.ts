// The Electron-free half of print export: the PDF a Chromium print pipeline produces is checked, boxed and
// saved by pdf-lib alone. desktop/export.ts keeps the Electron half (the hidden BrowserWindow that renders
// and prints); the native document service (mac/service/backend.ts) prints the same PDFs in pages of the app's
// Chromium or, without them, Playwright's, and reuses exactly this code, so the two apps box and preflight identically.
import { mkdtemp, rename, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { PDFArray, PDFDict, PDFDocument, PDFName, PDFNumber, PDFRawStream, rgb } from 'pdf-lib';
import type { PDFObject } from 'pdf-lib';
import { formatSchema, pdfPoints, resolveFormat, trimBox } from '../src/format';
import type { PrintFormat } from '../src/format';
import { coverTrimBox, printSpecificationSchema, resolveCover } from '../src/cover';
import { parseDocument } from '../src/project';
import type { Issue, RenderStatus } from '../src/desktop';
import { isUnavailableSource } from '../src/source-diagnostics';

const name = PDFName.of;
type ReadyStatus = Extract<RenderStatus, { state: 'ready' }>;

function preflightPage(page: PDFDict, resources: PDFDict | undefined, fontNames: string[], forbidTransparency: boolean) {
  const visited = new Set<PDFObject>();
  const errors = new Set<string>();
  function walk(object: PDFObject | undefined) {
    if (!object || visited.has(object)) return;
    visited.add(object);
    if (object instanceof PDFArray) {
      for (let i = 0; i < object.size(); i++) walk(object.lookup(i));
      return;
    }
    const dict = object instanceof PDFRawStream ? object.dict : object;
    if (!(dict instanceof PDFDict)) return;
    const value = (key: string) => dict.get(name(key));
    if (value('Type') === name('Font')) {
      const font = (value('BaseFont')?.toString() ?? '/unnamed').slice(1).replace(/^[A-Z]{6}\+/, '');
      if (value('Subtype') === name('Type3')) errors.add('Type 3 font ' + font);
      else if (!fontNames.includes(font)) errors.add('font outside the template bundle: ' + font);
      const descriptor = dict.lookup(name('FontDescriptor'));
      if (value('Subtype') !== name('Type0') && value('Subtype') !== name('Type3') &&
          (!(descriptor instanceof PDFDict) || !['FontFile', 'FontFile2', 'FontFile3'].some((key) => descriptor.has(name(key))))) {
        errors.add('unembedded font ' + font);
      }
    }
    if (forbidTransparency && (value('S') === name('Transparency') ||
        (value('SMask') !== undefined && value('SMask') !== name('None')) ||
        (value('BM') !== undefined && value('BM') !== name('Normal') && value('BM') !== name('Compatible')) ||
        ['CA', 'ca'].some((key) => {
          const alpha = value(key);
          return alpha instanceof PDFNumber && alpha.asNumber() < 1;
        }))) errors.add('transparency is forbidden by the format');
    for (const key of dict.keys()) walk(dict.lookup(key));
  }
  walk(resources);
  walk(page.lookup(name('Group')));
  return [...errors];
}

/** What one print surface of the book is: the parsed format, the resolved cover when the surface is the cover,
 *  and the output sheet's size in mm. The print call sizes its paper from this; the PDF work below boxes it. */
export type PrintTarget = {
  format: PrintFormat;
  resolved: ReturnType<typeof resolveFormat>;
  cover: Extract<ReturnType<typeof resolveCover>, { status: 'ready' }> | undefined;
  outputWidth: number;
  height: number;
  /** The output spec that applies: the cover's own when the surface is the cover, the format's otherwise. */
  output: PrintFormat['output'];
};

/** Parses the printed surface out of a ready render status, refusing what a printer cannot take, exactly as
 *  desktop/export.ts's printBook always has. */
export function printTarget(status: ReadyStatus, surface?: 'cover'): PrintTarget {
  const format = parseDocument(formatSchema, status.template.format, 'Print format');
  const resolved = resolveFormat(format);
  const cover = surface === 'cover' ? resolveCover(parseDocument(printSpecificationSchema,
    { interior: format, cover: status.template.coverFormats?.[status.template.formatId] }, 'Cover print specification'), status.pages) : undefined;
  if (cover && cover.status !== 'ready') throw new Error('The cover dimensions cannot be resolved for export.');
  if (!cover && !status.units.length) throw new Error('The book has no spreads yet. Add a spread before exporting.');
  return {
    format,
    resolved,
    cover,
    outputWidth: cover ? cover.geometry.sheet.width : resolved.outputWidth,
    height: cover ? cover.geometry.sheet.height : resolved.height,
    output: cover?.geometry.output ?? format.output,
  };
}

/** Checks and boxes the PDF a print pipeline produced: page count and size, the media/crop/bleed/trim boxes the
 *  printer needs, the resource preflight, and the ORIGINAL UNAVAILABLE mark on pages whose sources could not be
 *  read. Returns the finished bytes with the render's warnings and the preflight's errors; the caller decides
 *  whether errors are worth stopping for. */
export async function finishBookPdf(status: ReadyStatus, target: PrintTarget, printed: Uint8Array, fontNames: string[],
  progress: (message: string) => void): Promise<{ bytes: Uint8Array; warnings: Issue[]; errors: Issue[] }> {
  const { cover, resolved, outputWidth, height, output } = target;
  progress('Checking PDF…');
  const pdf = await PDFDocument.load(printed, { updateMetadata: false });
  if (pdf.getPageCount() !== (cover ? 1 : status.units.length)) throw new Error('Chromium did not produce the expected number of PDF pages.');
  const widthPt = pdfPoints(outputWidth);
  const heightPt = pdfPoints(height);
  const issues = new Set<string>();
  for (const [index, page] of pdf.getPages().entries()) {
    const where = cover ? 'Cover' : status.units[index].where;
    const actual = page.getMediaBox();
    if (Math.abs(actual.width - widthPt) > 0.5 || Math.abs(actual.height - heightPt) > 0.5) {
      throw new Error('Chromium produced an unexpected size on PDF page ' + (index + 1) + '.');
    }
    const box = cover ? coverTrimBox(cover) : trimBox(resolved, status.units[index].side);
    page.setMediaBox(0, 0, widthPt, heightPt);
    page.setCropBox(0, 0, widthPt, heightPt);
    page.setBleedBox(0, 0, widthPt, heightPt);
    page.setTrimBox(pdfPoints(box.x), pdfPoints(box.y), pdfPoints(box.width), pdfPoints(box.height));
    for (const issue of preflightPage(page.node, page.node.Resources(), fontNames, output.transparency === 'forbid')) {
      issues.add(where + ' · ' + issue[0].toUpperCase() + issue.slice(1) + '.');
    }
    if (status.errors.some((issue) => isUnavailableSource(issue) &&
        (cover ? issue.cover : !issue.spread || issue.spread === status.units[index].spread))) {
      page.drawRectangle({ x: 0, y: 0, width: widthPt, height: 22, color: rgb(1, .91, .86), opacity: .96 });
      page.drawText('ORIGINAL UNAVAILABLE - cached content or placeholder', { x: 8, y: 7, size: 8, color: rgb(.65, .08, .05) });
    }
  }
  const errors: Issue[] = [...status.errors, ...[...issues].map((message) => ({ message, code: 'pdf-resource' }))];
  const bytes = await pdf.save();
  const limit = (cover ? cover.geometry.output : output).maxFileSize;
  if (limit && bytes.length > limit) {
    errors.push({ code: 'pdf-file-size', message: 'The PDF is ' + Math.ceil(bytes.length / 1e6) + ' MB; the format allows ' + Math.floor(limit / 1e6) + ' MB.' });
  }
  // A usable PDF can be saved after the user reviews these findings. Rendering failures still abort above.
  return { bytes, warnings: status.warnings satisfies Issue[], errors };
}

/** Saves the finished bytes at `path`, never leaving a partial file behind: written to a staging folder beside
 *  the destination, then renamed into place. */
export async function savePdf(path: string, bytes: Uint8Array, signal: AbortSignal) {
  const staging = await mkdtemp(join(dirname(path), '.imageflow-'));
  try {
    const file = join(staging, 'book.pdf');
    await writeFile(file, bytes, { signal });
    signal.throwIfAborted();
    await rename(file, path);
  } finally {
    await rm(staging, { recursive: true, force: true });
  }
}
