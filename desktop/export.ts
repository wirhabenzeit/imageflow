import { BrowserWindow } from 'electron';
import { PDFDocument } from 'pdf-lib';
import { renderIdleMs } from '../src/render-budget';
import { proofCoverUnavailable } from '../src/export-errors';
import { printTarget, finishBookPdf, savePdf } from './export-pdf';
import type { PrintTarget } from './export-pdf';
import type { Issue, RenderStatus } from '../src/desktop';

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
    const target: PrintTarget = printTarget(status, surface);
    progress('Printing PDF…');
    const printed = await window.webContents.printToPDF({
      pageSize: { width: target.outputWidth / 25.4, height: target.height / 25.4 },
      preferCSSPageSize: true, printBackground: true, margins: { top: 0, bottom: 0, left: 0, right: 0 },
    });
    return finishBookPdf(status, target, new Uint8Array(printed), fontNames, progress);
  });
}

// Saved and staged by the Electron-free half (export-pdf.ts), which the native document service shares.
export { savePdf };
