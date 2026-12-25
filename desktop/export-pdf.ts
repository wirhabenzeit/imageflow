// The Electron-free half of print export: the PDF a Chromium print pipeline produces is checked, boxed and
// saved by pdf-lib alone. desktop/export.ts keeps the Electron half (the hidden BrowserWindow that renders
// and prints); the native document service (mac/service/backend.ts) prints the same PDFs in pages of the app's
// Chromium or, without them, Playwright's, and reuses exactly this code, so the two apps box and preflight identically.
import { mkdtemp, rename, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { PDFArray, PDFDict, PDFDocument, PDFName, PDFNumber, PDFRawStream, rgb } from 'pdf-lib';
import type { PDFObject } from 'pdf-lib';
import { pdfPoints } from '../src/format';
import type { Issue } from '../src/desktop';
import { unavailableMark } from '../src/print-plan';
import type { PrintPlan } from '../src/print-plan';

const name = PDFName.of;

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

/** Checks and boxes the PDF a print pipeline produced: page count and size, the media/crop/bleed/trim boxes the
 *  printer needs, the resource preflight, and the ORIGINAL UNAVAILABLE mark on pages whose sources could not be
 *  read. Returns the finished bytes with the render's warnings and the preflight's errors; the caller decides
 *  whether errors are worth stopping for. */
export async function finishBookPdf(plan: PrintPlan, printed: Uint8Array, fontNames: string[],
  progress: (message: string) => void): Promise<{ bytes: Uint8Array; warnings: Issue[]; errors: Issue[] }> {
  progress('Checking PDF…');
  const pdf = await PDFDocument.load(printed, { updateMetadata: false });
  if (pdf.getPageCount() !== plan.pages.length) throw new Error('Chromium did not produce the expected number of PDF pages.');
  const widthPt = pdfPoints(plan.outputWidth);
  const heightPt = pdfPoints(plan.height);
  const issues = new Set<string>();
  for (const [index, page] of pdf.getPages().entries()) {
    const { where, trim, unavailable } = plan.pages[index];
    const actual = page.getMediaBox();
    if (Math.abs(actual.width - widthPt) > 0.5 || Math.abs(actual.height - heightPt) > 0.5) {
      throw new Error('Chromium produced an unexpected size on PDF page ' + (index + 1) + '.');
    }
    page.setMediaBox(0, 0, widthPt, heightPt);
    page.setCropBox(0, 0, widthPt, heightPt);
    page.setBleedBox(0, 0, widthPt, heightPt);
    page.setTrimBox(trim.x, trim.y, trim.width, trim.height);
    for (const issue of preflightPage(page.node, page.node.Resources(), fontNames, plan.forbidTransparency)) {
      issues.add(where + ' · ' + issue[0].toUpperCase() + issue.slice(1) + '.');
    }
    if (unavailable) {
      page.drawRectangle({ x: 0, y: 0, width: widthPt, height: 22, color: rgb(1, .91, .86), opacity: .96 });
      page.drawText(unavailableMark, { x: 8, y: 7, size: 8, color: rgb(.65, .08, .05) });
    }
  }
  const errors: Issue[] = [...plan.errors, ...[...issues].map((message) => ({ message, code: 'pdf-resource' }))];
  const bytes = await pdf.save();
  if (plan.maxFileSize && bytes.length > plan.maxFileSize) {
    errors.push({ code: 'pdf-file-size', message: 'The PDF is ' + Math.ceil(bytes.length / 1e6) + ' MB; the format allows ' + Math.floor(plan.maxFileSize / 1e6) + ' MB.' });
  }
  // A usable PDF can be saved after the user reviews these findings. Rendering failures still abort above.
  return { bytes, warnings: plan.warnings, errors };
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
