// What a page that draws a book has to say of it, and how it answers the app (src/render-protocol.ts). src/render.tsx draws the book and keeps `drawn` up to date; nothing else of a page
// reads it. The app gets its pictures from the same page, so an answer waits until what it tells of is there to be pictured.
import type { LayoutPlaces, SheetMetadata } from './book-geometry';
import type { PreviewOutcome } from './preview';
import type { PrintPlan } from './print-plan';
import type { RenderProject } from './project';
import type { RenderAsks, RenderPage } from './render-protocol';
import type { RenderStatus } from './render-status';
import { sheetPlaces } from './sheet-places';
import type { TemplateInfo } from './template-info';

export const drawn: {
  /** Undefined while the page draws. */
  status?: RenderStatus;
  /** The artwork of a page that draws one for an agent. */
  preview?: PreviewOutcome;
  /** When something last started or finished drawing. */
  activeAt: number;
  /** What the template declares, of the page of `view=declarations`. */
  declarations?: { info: TemplateInfo; defaultFormatId: string };
  /** Of a copy that was drawn for print. */
  print?: () => Promise<PrintPlan>;
  /** Of the page of a sheet: where things are on it, and its `<RenderedImage>` pictures, which it is ready before: whether one still draws, and how many failed once all are done. */
  metadata?: SheetMetadata;
  pictures?: { drawing: () => boolean; settle: () => Promise<number> };
  /** Shows another sheet of the same book; false when it cannot. */
  showSheet?: (query: URLSearchParams) => Promise<boolean>;
  /** Of the page of layouts: where each is, and how it draws others, of another state of the book if it is given one. */
  layouts?: LayoutPlaces;
  showLayouts?: (query: URLSearchParams, next?: { book: RenderProject; revision: string }) => Promise<void>;
  stopLayouts?: () => void;
} = { activeAt: Date.now() };

let tellReady: () => void = () => {};
let ready = Promise.resolve();
/** The page draws something else from now on. */
export function beginDrawing() {
  drawn.status = drawn.preview = drawn.layouts = undefined;
  ready = new Promise((resolve) => { tellReady = resolve; });
}
export function finishDrawing(status: RenderStatus) {
  drawn.status = status;
  noteProgress();
  tellReady();
}
/** The app gives a page up that finishes nothing for a while (src/render-budget.ts). */
export function noteProgress() { drawn.activeAt = Date.now(); }

const wait = (ms: number) => new Promise<void>((resolve) => { setTimeout(resolve, ms); });
/** What ends first: a part of the drawing that says so, or a moment after which the caller looks again. */
const aMoment = (ms = 10) => drawn.status ? wait(ms) : Promise.race([wait(ms), ready]);

const isVisible = (node: Element) => { const { width, height } = node.getBoundingClientRect(); return width > 0 && height > 0; };
const visibleSheet = () => [...document.querySelectorAll('.if-view-sheet .if-sheet, .if-view-sheet .if-cover-sheet')].find((node) => !node.closest('[hidden]') && isVisible(node));

async function imagesDecoded() {
  const images = [...document.images];
  await Promise.all(images.map((image) => image.complete || new Promise((resolve) => {
    image.addEventListener('load', resolve, { once: true });
    image.addEventListener('error', resolve, { once: true });
  })));
  await Promise.all(images.map((image) => image.decode().catch(() => {})));
}
/** Two frames later what is there is painted. A page that is not shown has none, so it does not wait for long. */
const painted = () => Promise.race([wait(250), new Promise<void>((resolve) => { requestAnimationFrame(() => requestAnimationFrame(() => resolve())); })]);

/** Whether the page is at this address, as far as these parts of its query tell. */
function isAt(asked: URL, names: string[]) {
  const here = new URL(location.href);
  return here.origin === asked.origin && here.pathname === asked.pathname && names.every((name) => here.searchParams.get(name) === asked.searchParams.get(name));
}

async function sheet({ address, reusing, timeoutMs, picturesMs }: RenderAsks['sheet']['params']): Promise<RenderAsks['sheet']['result']> {
  const asked = new URL(address);
  if (reusing && !(asked.searchParams.get('view') === 'sheet' && isAt(asked, []) && await drawn.showSheet?.(asked.searchParams))) return { state: 'navigate' };
  if (!isAt(asked, ['view', 'spread'])) return { state: 'navigate' };
  const deadline = Date.now() + timeoutMs, times: string[] = [], note = (step: string, at = performance.now()) => { times.push(step + ' ' + Math.round(at)); };
  while (true) {
    if (drawn.status?.state === 'error') return { state: 'error', message: drawn.status.message };
    if (drawn.status && visibleSheet()) break;
    if (Date.now() >= deadline) return { state: 'error', message: drawn.status ? 'Timed out waiting for the sheet artwork.' : 'Timed out waiting for the renderer.' };
    await aMoment();
  }
  for (const step of ['data', 'template']) for (const mark of performance.getEntriesByName('tiles.' + step)) note(step, mark.startTime);
  note('ready');
  const { pictures } = drawn;
  let failed = pictures && picturesMs > 0 ? await Promise.race([pictures.settle(), wait(picturesMs).then(() => 0)]) : 0;
  note('drawn');
  await document.fonts.ready;
  await imagesDecoded();
  note('decoded');
  await painted();
  note('painted');
  const shown = visibleSheet();
  if (!shown) return { state: 'error', message: 'The rendered sheet is not visible.' };
  const { left: x, top: y, width, height } = shown.getBoundingClientRect(), isDrawing = !!pictures?.drawing();
  // None of them drawing, this answers at once, with those that failed.
  if (pictures && !isDrawing) failed ||= await pictures.settle();
  const metadata = drawn.metadata?.spread === asked.searchParams.get('spread') ? drawn.metadata : undefined;
  return { state: 'ready', times: times.join(', '), sheet: { x, y, width, height, pictures: isDrawing ? 'drawing' : failed ? 'failed' : 'drawn', ...(metadata ? { places: sheetPlaces(metadata) } : {}) } };
}

/** One container for each choice, which holds the sheet that it draws. */
const areLayoutsDrawn = () => [...document.querySelectorAll('.if-view-layouts .if-spread-container[data-spread]')].filter((node) => !node.closest('[hidden]'))
  .every((node) => { const sheet = node.querySelector('.if-sheet, .if-cover-sheet'); return !!sheet && isVisible(sheet); });

async function layouts({ address, reusing, timeoutMs }: RenderAsks['layouts']['params']): Promise<RenderAsks['layouts']['result']> {
  const asked = new URL(address);
  if (reusing) {
    performance.clearMarks();
    performance.mark('tiles.start');
    if (!drawn.showLayouts || location.origin !== asked.origin) return { state: 'navigate' };
    let next: { book: RenderProject; revision: string } | undefined;
    if (location.pathname !== asked.pathname) {
      const response = await fetch(asked.pathname + '/data');
      if (!response.ok) return { state: 'navigate' };
      const book: RenderProject = await response.json();
      if (new URL('./', book.template.script).href !== document.baseURI) return { state: 'navigate' };
      next = { book, revision: asked.pathname.split('/').pop()! };
      performance.mark('tiles.data');
    }
    await drawn.showLayouts(asked.searchParams, next);
    if (!drawn.status) return { state: 'stopped' };
  }
  if (!isAt(asked, ['view', 'spread', 'page'])) return { state: 'navigate' };
  const deadline = Date.now() + timeoutMs;
  while (true) {
    if (drawn.status?.state === 'error') return { state: 'error', message: drawn.status.message };
    if (drawn.status && areLayoutsDrawn()) break;
    if (Date.now() >= deadline) return { state: 'pending' };
    await aMoment();
  }
  // The strip of colours tells the app whether they are painted, so this does not wait for it.
  await document.fonts.ready;
  const { width = 0, height = 0, sheets = [] } = drawn.layouts ?? {};
  // One that is out of the page is no picture of a layout, but a render that went wrong.
  const tiles = sheets.map(({ spread, x, y, width, height }) => ({ id: spread, x, y, width, height }))
    .filter((tile) => tile.x >= 0 && tile.y >= 0 && tile.width >= 1 && tile.height >= 1 && tile.x + tile.width <= width + 1 && tile.y + tile.height <= height + 1);
  if (!tiles.length) return { state: 'error', message: 'The rendered layouts are not visible.' };
  const marks = performance.getEntriesByType('mark').filter(({ name }) => name.startsWith('tiles.')), start = marks.find(({ name }) => name === 'tiles.start')?.startTime ?? 0;
  return { state: 'ready', times: marks.map(({ name, startTime }) => name.slice(6) + ' ' + Math.round(startTime - start)).join(', '),
    layouts: { width, height, tiles, isOwed: !!document.querySelector('.if-rendered-image[data-rendered="pending"]') } };
}

const answers: RenderPage = {
  async status({ waitMs = 0, saying }) {
    for (const until = Date.now() + waitMs; !drawn.status && Date.now() < until;) await aMoment(50);
    const { status, preview } = drawn;
    if (!status) return { state: 'drawing', quietMs: Date.now() - drawn.activeAt };
    return { state: status.state, ...(status.state === 'error' ? { message: status.message } : {}),
      ...(saying === 'report' ? { report: status, ...(preview ? { preview } : {}) } : {}),
      ...(saying === 'findings' && status.state === 'ready' ? { findings: { units: status.units.length, warnings: status.warnings, errors: status.errors } } : {}) };
  },
  sheet, layouts,
  async print() {
    if (!drawn.print) throw new Error('The book was not drawn for print.');
    return drawn.print();
  },
  async declarations() {
    while (!drawn.declarations && !drawn.status) await aMoment(20);
    if (drawn.declarations) return drawn.declarations;
    return drawn.status?.state === 'error' ? { error: drawn.status.message, ...(drawn.status.declarationIssues ? { issues: drawn.status.declarationIssues } : {}) } : { error: 'The template did not load.' };
  },
  async stop() {
    drawn.stopLayouts?.();
    return { ok: true };
  },
};

/** From here on the app can ask. */
export function answerApp() {
  beginDrawing();
  window.imageflowRender = answers;
}
