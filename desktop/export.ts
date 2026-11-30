import { BrowserWindow } from 'electron';
import { mkdtemp, rename, rm, writeFile } from 'node:fs/promises';
import { dirname, join } from 'node:path';
import { PDFArray, PDFDict, PDFDocument, PDFName, PDFNumber, PDFRawStream, rgb } from 'pdf-lib';
import type { PDFObject } from 'pdf-lib';
import { formatSchema, pdfPoints, resolveFormat, trimBox } from '../src/format';
import { coverTrimBox, printSpecificationSchema, resolveCover } from '../src/cover';
import { parseDocument } from '../src/project';
import type { Issue, RenderStatus } from '../src/desktop';
import { isUnavailableSource } from '../src/source-diagnostics';
import { renderIdleMs } from '../src/render-budget';
import { proofCoverUnavailable } from '../src/export-errors';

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

// A hidden window that renders the book at `url` and the status it reports once every picture is drawn or failed.
async function renderOffscreen<T>(url: string, signal: AbortSignal, use: (window: BrowserWindow, status: RenderStatus) => Promise<T>) {
  signal.throwIfAborted();
  const window = new BrowserWindow({
    show: false,
    webPreferences: { sandbox: true, contextIsolation: true, nodeIntegration: false, backgroundThrottling: false },
  });
  const destroy = () => { if (!window.isDestroyed()) window.destroy(); };
  signal.addEventListener('abort', destroy, { once: true });
  window.webContents.on('will-navigate', (event) => event.preventDefault());
  window.webContents.setWindowOpenHandler(() => ({ action: 'deny' }));
  try {
    try {
      await window.loadURL(url);
    } catch (error) {
      signal.throwIfAborted();
      // A subresource can abort the load while the document is still usable.
      if (window.webContents.getURL() !== url) throw error;
    }
    // Waits while the book makes progress: every picture has its own timeout, so the export gives up only when
    // nothing has started or finished for longer than one picture may take (render-budget).
    const status: RenderStatus = await window.webContents.executeJavaScript(`
      new Promise((resolve) => {
        const start = Date.now();
        function check() {
          if (window.imageflowRenderStatus) resolve(window.imageflowRenderStatus);
          else if (Date.now() - Math.max(start, window.imageflowRenderActivity || 0) > ${renderIdleMs('export')}) {
            resolve({ state: 'error', message: 'Timed out rendering the book: nothing finished drawing for ${renderIdleMs('export') / 1000} s.' });
          } else setTimeout(check, 50);
        }
        check();
      })
    `);
    return await use(window, status);
  } finally {
    signal.removeEventListener('abort', destroy);
    destroy();
  }
}

/**
 * A design proof (src/proof-sheet): the render view lays the spreads out on A4 sheets itself, so this only prints them.
 * No print-format preflight: the proof is for reading, and its photos are screen renditions by design.
 */
export async function printProof(url: string, signal: AbortSignal, progress: (message: string) => void, coverUrl?: string) {
  progress('Laying out proof…');
  const interior = await renderOffscreen(url, signal, async (window, status) => {
    if (status.state === 'error') throw new Error(status.message);
    if (!status.units.length) throw new Error('The book has no spreads yet. Add a spread before exporting.');
    progress('Printing proof…');
    const bytes = await window.webContents.printToPDF({ preferCSSPageSize: true, printBackground: true,
      margins: { top: 0, bottom: 0, left: 0, right: 0 } });
    return { bytes: new Uint8Array(bytes), warnings: status.warnings satisfies Issue[], errors: status.errors satisfies Issue[] };
  });
  if (!coverUrl) return interior;
  // With the cover (F-061): its own A4 sheet, rendered on its own like Export Cover PDF, goes first. A cover that cannot be
  // drawn, such as one this format does not have, leaves the proof without it and says so.
  progress('Laying out cover…');
  const cover = await renderOffscreen(coverUrl, signal, async (window, status) => {
    if (status.state === 'error') return { drawn: false as const, message: status.message };
    const bytes = await window.webContents.printToPDF({ preferCSSPageSize: true, printBackground: true,
      margins: { top: 0, bottom: 0, left: 0, right: 0 } });
    return { drawn: true as const, bytes: new Uint8Array(bytes), warnings: status.warnings, errors: status.errors };
  });
  if (!cover.drawn) {
    return { ...interior, warnings: [...interior.warnings, { message: 'The proof has no cover: ' + cover.message, code: proofCoverUnavailable, cover: true as const, where: 'Cover' }] };
  }
  const pdf = await PDFDocument.load(interior.bytes, { updateMetadata: false });
  const [sheet] = await pdf.copyPages(await PDFDocument.load(cover.bytes, { updateMetadata: false }), [0]);
  pdf.insertPage(0, sheet);
  return { bytes: await pdf.save(), warnings: [...cover.warnings, ...interior.warnings], errors: [...cover.errors, ...interior.errors] };
}

export async function printBook(url: string, fontNames: string[], signal: AbortSignal, progress: (message: string) => void, surface?: 'cover') {
  progress(surface === 'cover' ? 'Rendering cover…' : 'Rendering spreads…');
  return renderOffscreen(url, signal, async (window, status) => {
    if (status.state === 'error') throw new Error(status.message);
    const format = parseDocument(formatSchema, status.template.format, 'Print format');
    const resolved = resolveFormat(format);
    const cover = surface === 'cover' ? resolveCover(parseDocument(printSpecificationSchema,
      { interior: format, cover: status.template.coverFormats?.[status.template.formatId] }, 'Cover print specification'), status.pages) : undefined;
    if (cover && cover.status !== 'ready') throw new Error('The cover dimensions cannot be resolved for export.');
    if (!cover && !status.units.length) throw new Error('The book has no spreads yet. Add a spread before exporting.');
    const outputWidth = cover ? cover.geometry.sheet.width : resolved.outputWidth;
    const height = cover ? cover.geometry.sheet.height : resolved.height;
    const output = cover?.geometry.output ?? format.output;
    progress('Printing PDF…');
    const pdf = await PDFDocument.load(await window.webContents.printToPDF({
      pageSize: { width: outputWidth / 25.4, height: height / 25.4 },
      preferCSSPageSize: true, printBackground: true, margins: { top: 0, bottom: 0, left: 0, right: 0 },
    }), { updateMetadata: false });
    if (pdf.getPageCount() !== (cover ? 1 : status.units.length)) throw new Error('Chromium did not produce the expected number of PDF pages.');
    progress('Checking PDF…');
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
    signal.throwIfAborted();
    const bytes = await pdf.save();
    const limit = cover ? cover.geometry.output.maximumFileSize ?? format.output.maximumFileSize?.cover : format.output.maximumFileSize?.pages;
    if (limit && bytes.length > limit) {
      errors.push({ code: 'pdf-file-size', message: 'The PDF is ' + Math.ceil(bytes.length / 1e6) + ' MB; the format allows ' + Math.floor(limit / 1e6) + ' MB.' });
    }
    // A usable PDF can be saved after the user reviews these findings. Rendering failures still abort above.
    return { bytes, warnings: status.warnings satisfies Issue[], errors };
  });
}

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
