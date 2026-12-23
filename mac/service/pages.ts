// The pages a book's template runs in for the service's own jobs: reading its declarations and sheet names
// (template-reader.ts), and rendering its Book check and PDF export (backend.ts). The template is code from whoever
// made the book, and this process never evaluates it (#538), so the pages are a browser's, one of two:
// - the app's hidden pages (app-frames.ts), where the app says in `hello` that it hosts them: the CEF build;
// - else a Chromium installed outside the app, driven by Playwright (chromium.ts): the headless checks, the unit tests
//   and the WebKit build. Only then is Playwright loaded (context.ts).
// This file is what the two share, and imports neither.
import type { RenderStatus, TitledRevision } from '../../src/desktop';

/** How long a template may take to load in its frame, and to name the sheets. */
export const declarationsLoadMs = 30_000;
export const titlesMs = 15_000;

/** An answer to a frame's request: the bytes, or the file that holds them. */
export type FrameResponse = { status: number; headers: Record<string, string> } & ({ body: Buffer } | { path: string });
/** Answers one request of a page that no server is behind, or refuses it with undefined. `upload` is what a page
 *  sends, which only a preview's page does. */
export type Serve = (url: URL, upload?: { body: Buffer; type: string }) => Promise<FrameResponse | undefined>;

/** One render of the book: a Book check's, or a print export's. */
export type RenderJob = {
  /** `/render/<id>`, with its view. */
  path: string;
  /** The idle budget a waiting render allows (src/render-budget.ts, by render mode). */
  budget: 'export' | 'check';
  /** The origins the book's template may reach (ADR 0006). */
  network: readonly string[];
  /** What a hidden page of the app is answered from; Playwright's Chromium asks the render server instead. */
  serve: Serve;
};
export type ReadyStatus = Extract<RenderStatus, { state: 'ready' }>;
/** The paper a print's caller derives from the ready status, in mm. */
export type PaperSize = { outputWidth: number; height: number };

/** Where a book's Book check and PDF export render. */
export type BookRenderer = {
  /** The status the render reports once every picture is drawn or failed: 'ready' with its units and findings,
   *  'error' with the render's message, or its own timeout error. */
  renderStatus(job: RenderJob, signal?: AbortSignal): Promise<RenderStatus>;
  /** The printed PDF of the render: its status once ready (an error status throws, as printBook does), the paper size
   *  `targetFor` derives from that status, then the bytes Chromium's print pipeline produced at that size. */
  printPdf(job: RenderJob, signal: AbortSignal | undefined, targetFor: (status: ReadyStatus) => PaperSize):
    Promise<{ status: ReadyStatus; bytes: Uint8Array }>;
  close(): Promise<void>;
};

/** A loaded `view=declarations` page. What it returns is JSON written by a page the template controls. */
export type DeclarationsFrame = {
  declarations: string;
  titles(data: TitledRevision): Promise<string>;
  alive(): boolean;
  close(): Promise<void>;
};

/** Where the frames that read a book's template are made. Every request of a frame `serve` answers or refuses. */
export type DeclarationFrames = {
  openDeclarations(url: string, serve: Serve): Promise<DeclarationsFrame>;
  close(): Promise<void>;
};

/** The render server and its session, for pages that load a render from it; the app's pages are served by
 *  `RenderJob.serve` instead. */
export type RenderServer = { origin: string; secret: string; cookieName: string };

/** One of the two browsers, as a book uses it: each call's pages are that book's own, and closing them closes no
 *  other's. */
export type PageHost = {
  frames(): DeclarationFrames;
  /** `server` is asked when a job starts. */
  renderer(server: () => RenderServer): BookRenderer;
};

/** How a book is printed, by both engines; the margins are zero, and there is no header, footer, outline or tag. */
export const printSettings = { preferCSSPageSize: true, printBackground: true, scale: 1 };
/** mm as Playwright's `page.pdf` turns them into inches, so that the app's engine gets the very same paper. */
export const paperInches = (mm: number) => mm * 3.78 / 96;
/** What an error status, or a ready one, is for a print. */
export function readyToPrint(status: RenderStatus): ReadyStatus {
  if (status.state !== 'ready') throw new Error(status.state === 'error' ? status.message : 'The book did not render.');
  return status;
}
export const renderTimedOut = (idleMs: number) =>
  'Timed out rendering the book: nothing finished drawing for ' + Math.round(idleMs / 1000) + ' s.';

/** The template did not finish loading in time. */
export class TemplateTimeout extends Error {}
export const declarationsTimeout = () =>
  new TemplateTimeout('Timed out loading the template: it did not finish within ' + declarationsLoadMs / 1000 + ' s.');

/** Run in a declarations page once it is ready or has failed: what is read of it. Passed to the page as source. */
export const reportDeclarations = () => {
  const status = window.imageflowRenderStatus;
  return JSON.stringify(window.imageflowSheetTitles ? { info: window.imageflowTemplate, defaultFormatId: window.imageflowDefaultFormat }
    : status?.state === 'error' ? { error: status.message, issue: status.declarationIssues?.[0] }
      : { error: 'The template did not load.' });
};

/** `work`, unless it takes longer than `ms`: template code can loop for ever. */
export async function within<T>(work: Promise<T>, ms: number, failure: Error): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([work, new Promise<never>((_, reject) => { timer = setTimeout(() => reject(failure), ms); })]);
  } finally {
    clearTimeout(timer);
  }
}
