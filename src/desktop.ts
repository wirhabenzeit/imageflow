// What the pages share: the types of a book's summary, its template and its drawing, the origins of the pages, and what a page has of the app it is in
// (`PresentationHost`, `TextHost`). A page can call nothing of the app but what its host type has; what goes over the message channel is in page-protocol.ts.
import type { ProvidedMetadata } from './asset-facts';
import type { PhotoView } from './photo-view';
import type { PrintFormat, PrintSide, Span } from './format';
import type { Parameters } from './parameters';
import type { ControlItem } from './controls';
import type { PageSide, ProjectFiles, RenderProject } from './project';
import type { ImportMode, SourceStatus } from './source-locations';
import type { CoverFormat, CoverResolution } from './cover';
// Declares `window.imageflowPreview`.
import type {} from './preview';

// The native app answers its pages at addresses of their own (mac/README.md, "Pages of an open book"): `PageOrigins.https`, or `PageOrigins.app` in WebKit, which gives an app no `https`
// to answer. The viewer has its own (viewer/desktop-shim.ts), and a test in Node has no location.
const at = (globalThis as { location?: { protocol: string; hostname: string } }).location;
const nativeOrigins = [{ editor: 'https://editor', render: 'https://render' }, { editor: 'imageflow-editor://editor', render: 'imageflow-render://render' }];
const own = at && at.protocol + '//' + at.hostname;
const origins = nativeOrigins.find(({ editor, render }) => own === editor || own === render) ?? { editor: 'imageflow://editor', render: 'imageflow://render' };
export const editorURL = origins.editor + '/';
export const renderOrigin = origins.render;
// In WebKit a render page has an origin of its own that no page shares (`sandbox` in what `WebSchemes` answers): its messages come from 'null', and one to it can name no origin. Who listens
// looks at `event.source` as well, and `frame-src` lets a frame show nothing but render pages.
const isOpaque = renderOrigin.startsWith('imageflow-render:');
export const renderTarget = isOpaque ? '*' : renderOrigin;
export const isRenderOrigin = (origin: string) => origin === (isOpaque ? 'null' : renderOrigin);

// Preview-sized URL for a photo in the editor UI: derived from `summary.photos[id]` so it shares the photo's stable
// rendition-key path across edits (#485).
export function photoPreviewUrl(summary: Pick<ProjectSummary, 'id' | 'photos'>, photoId: string) {
  const thumb = summary.photos[photoId];
  return thumb ? thumb.replace(/\/thumb\/([\w-]+)$/, '/photo/$1') : renderOrigin + '/render/' + summary.id + '/photo/' + photoId;
}
// The main canvas shows spreads in one vertical column, or a row-by-row grid with this many columns.
export type CanvasLayout = { mode: 'vertical' | 'grid'; columns: number };
export const spreadCommands = ['add-spread', 'duplicate-spread', 'move-spread-up', 'move-spread-down', 'delete-spread', 'move-spread-start', 'move-spread-end', 'swap-pages'] as const;
export type SpreadCommand = typeof spreadCommands[number];
export type ActiveBookEditor = { label: string; spread?: string; page?: PageSide; field?: string };
export type LayoutBoxIds = Record<string, { boxes: Record<string, { type: 'photo' | 'markdown' } | { type: 'photoSet'; max?: number }> }>;
export type BookMenuState = { document: boolean; enabled: Record<SpreadCommand, boolean>; editing: boolean; textEditing: boolean;
  writable: boolean; busy: boolean; history?: HistoryState; canExport: boolean;
  // The design proof leaves the cover out: it needs only a rendered book with spreads, in either view.
  canProof?: boolean; activeEditor?: ActiveBookEditor;
  focusMode?: boolean; sidebar?: boolean; inspector?: boolean; sources?: boolean; guides?: boolean; layout?: CanvasLayout; zoom?: number; photoView?: PhotoView;
  selectionCount?: number; selectedSpread?: string; saving?: boolean; importMode?: ImportMode; pageLabels?: Record<string, string>;
  view?: 'content' | 'cover'; coverBoxIds?: string[]; layoutBoxes?: LayoutBoxIds;
  // Whether the canvas shows the cover (View > Show Cover); undefined when the book's format has none.
  coverShown?: boolean;
  // The providers of the book's photos (src/source-properties.ts, bookPhotoProviders): View shows a submenu of marks
  // for each of them that declares any (ADR 0014).
  photoProviders?: string[];
  // False while an inline editor, the crop, an element editor or Quick Look is open, which a presentation would cover.
  canPresent?: boolean;
  // Set by the app, not the editor: the book's window the menu bar serves when it is not the book window itself: its
  // Assets window, or another (a Markdown editor, a presentation).
  window?: 'assets' | 'other' };
export type ProjectSummary = ProjectFiles & {
  id: string; folder: string;
  handle?: string; history?: HistoryState; viewKey?: string;
  /** Of a book the native app edits itself: which state of it this is a drawing of (mac/web/sheet/hostEdits.ts). */
  followed?: { revision: string; order: number };
  pageLabels?: Record<string, string>;
  coverBoxIds?: string[];
  // The boxes of each layout, from the editor's last render: what is stored for another box is set aside, not placed.
  layoutBoxes?: LayoutBoxIds;
  photoDates?: Record<string, { captured: string; capturedEstimated?: boolean }>;
  // The template's hash as loaded; network approvals hold for one hash (ADR 0006).
  templateHash?: string;
  // The network origins this book's frames may reach now (ADR 0006).
  network?: string[];
  // Thumbnail URL and pixel size per readable photo; Markdown source per readable text.
  photos: Record<string, string>;
  photoRevisions?: Record<string, string>;
  photoSizes: Record<string, { width: number; height: number }>;
  // The title, caption, credit and alt text a photo's provider reports (ADR 0011), which photos.json overrides field
  // by field: the Inspector shows them as placeholders and offers to revert an override.
  photoProvided?: Record<string, ProvidedMetadata>;
  // The curation marks a photo's provider declares (ADR 0014, src/source-properties.ts), as the keys of its `extra` that
  // hold them; photos without any are left out. Read through the provider's specs only, and never by a template.
  photoExtra?: Record<string, Record<string, unknown>>;
  texts: Record<string, string>;
  sources?: Record<string, SourceStatus>;
};
export type Result<T> = { value: T } | { error: string };
/**
 * The shared Undo history. `reset` says why it is empty although the book had steps (LOG-089): a sync pull from another
 * Mac (`sync-pull`) or a change made outside ImageFlow (`outside-change`) replaced the book, and the earlier steps,
 * whole snapshots of the book, would have reverted that change too. Shown until the next step.
 */
export type HistoryState = { undo?: string; redo?: string; reset?: 'sync-pull' | 'outside-change' };
// `stage` says what a reload the app started is doing, such as rendering previews of imported photos, with its count.
export type ProjectChange = Result<ProjectSummary> & {
  /** The spreads that are drawn differently, where the native app knows them; all without it. */
  redraw?: string[] } | { building: true; stage?: string; done?: number; total?: number;
  /** Photos changed in their source or their previews came: no file of the book changed. */
  photos?: true;
  /** Only texts, photos or files of the book changed, not its project, photo index or template: the editor's controls
   * stay as they are while it reloads, and what the user does meanwhile waits for the reload. */
  quiet?: true };
export type ContextMenuItem = import('./commands').RegisteredCommand | { command: import('./commands').RegisteredCommand; value?: string; label?: string; enabled?: boolean; checked?: boolean; items?: ContextMenuItem[] } | { type: 'separator' };
export type ContextMenuResult = { command: import('./commands').RegisteredCommand; value?: string };
/** Sheet-relative normalized (0..1) interactive geometry for one spread or cover. */
export type SheetMetadata = {
  spread: string;
  widthMm: number;
  heightMm: number;
  boxes: BookGeometry['boxes'];
  targets: BookGeometry['targets'];
  setTargets?: BookGeometry['setTargets'];
};
// The most sheets one thumbnail capture renders: a batch large enough for a sidebar's visible thumbnails, and small
// enough that its crops stay bounded.
export const maxThumbnailIds = 6;
// The most sheets one main-canvas capture renders in a single batch.
export const maxCanvasIds = 4;

/** What the page that presents a book has of the app, as `window.imageflow` (mac/web/presentation-bridge.ts). The web viewer draws the same presentation without it. */
export type PresentationHost = {
  presentationState(): Promise<Result<{ summary: ProjectSummary; start: string }>>;
  /** The book is another one now: whole, for the presentation to show. */
  onProjectChanged(listener: (result: Result<ProjectSummary>) => void): () => void;
  /** A zoom command of the View menu, whose shortcuts reach the app before the page. */
  onCommand(listener: (command: 'zoom-in' | 'zoom-out' | 'zoom-actual' | 'zoom-fit') => void): () => void;
  setPresentationSpread(spread: string): Promise<void>;
  closePresentation(spread?: string): Promise<void>;
};
/** What the sheet editor's page has of the app for the text of a box (`createHostWindow` of mac/web/page-menus.ts). */
export type TextHost = {
  /** Opens the text in ImageFlow's Markdown editor. */
  showMarkdown(request: { id: string }): Promise<Result<void>>;
  /** Shows the file of a text, or opens it in another app; `key` is `markdown:` and its ID. */
  sourceAction(request: { action: 'open' | 'open-app' | 'reveal'; key: string }): Promise<Result<void>>;
};

// `editor` describes a template-supplied editor for some of the element's parameters, and for the layout (spread)
// parameters it lists in `spread` (the component itself stays in the render frame).
// `controls` arranges the generated controls of a scope's parameters; `bar` names those in the edit bar's row (src/controls.ts).
export type ElementDefinition = {
  label: string; parameters: Parameters; controls?: ControlItem[]; bar?: string[]; editor?: { label?: string; parameters: string[]; spread?: string[]; presentation: 'dialog' | 'inline' };
};
export type BoxDefinition = { type: 'photo' | 'markdown'; label: string; parameters: Parameters; flowOrder?: number; composition?: string; controls?: ControlItem[]; bar?: string[] };
// A photo set (issue 423): an ordered list of photos, each an item with the set's parameters (src/photo-sets.ts reads a
// layout's sets against a state). Templates cannot declare one yet; covers never do.
export type PhotoSetDefinition = { type: 'photoSet'; label: string; parameters: Parameters; min?: number; max?: number; controls?: ControlItem[]; bar?: string[] };
// `family` names the layout family this layout is a variant of; `variant` holds the template's tags for it.
export type SpreadDefinition = {
  sides?: PageSide[];
  label: string; span: Span; parameters: Parameters; controls?: ControlItem[];
  boxes: Record<string, BoxDefinition | PhotoSetDefinition>; elements: Record<string, ElementDefinition>;
  declaresAnchors?: boolean;
  declaresCredits?: boolean;
  family?: string; variant?: Record<string, string | number | boolean>;
};
export type CoverLayoutInfo = Pick<SpreadDefinition, 'label' | 'parameters' | 'controls' | 'elements'> & { boxes: Record<string, BoxDefinition>; formats?: string[] };
export type TemplateInfo = {
  // The template's identity and its library metadata; `id` is absent in summaries from apps that predate it.
  id?: string; label?: string; description?: string;
  // The template it was forked from (`basedOn` in defineTemplate).
  basedOn?: { id: string; version: string };
  // The template's own preview image, relative to the template folder (`preview` in defineTemplate).
  preview?: string;
  version: string; parameters: Parameters; spreads: Record<string, SpreadDefinition>;
  // Arranges the document parameters' controls in Book settings; all of them in declaration order when absent.
  controls?: ControlItem[];
  // Families of layouts, by ID. `picker` is set when the family supplies its own picker. `component: true` says it has a
  // component (which stays in the render frame): the editor draws that, with `choices` the fallback a host
  // without picker components is to draw (never `choice`: a component beside it fails 1.0's rule); a picker without a component is drawn from its axes.
  layoutFamilies?: Record<string, { label: string; picker?: { label?: string; component?: true; choice?: { tag: string; options: Record<string, string> }; choices?: { tag: string; label: string; options: Record<string, string> }[] } }>;
  // The spreads a new book from this template starts with; empty when it starts without spreads.
  openingSpreads?: import('./editing').OpeningSpreadInput[];
  // Editors of document parameters, by ID, with the parameters each owns (the components stay in the render frame).
  editors?: Record<string, { label?: string; parameters: string[]; presentation?: 'dialog' | 'inline' }>;
  // HTTPS origins the template's element editors may reach once the user allows them (ADR 0006).
  network?: string[];
  // The format in use, its ID, and the labels of all formats the template offers.
  format: PrintFormat; formatId: string; formats: Record<string, string>;
  // Each format's structure (facing pages, delivery, ends, page count), by format ID ('default' for a template with
  // one format), so commands and fixtures can check layouts against a format other than the current one. Absent in
  // summaries from apps that predate it.
  structures?: Record<string, PrintFormat['structure']>;
  // Every format the template offers, in full (trim, bleed, safe area, structure, page count and output), by format ID
  // ('default' for a template with one format), so an agent can compare presets without reading the template source.
  // Absent in summaries from apps that predate it.
  printFormats?: Record<string, PrintFormat>;
  coverFormats?: Record<string, CoverFormat>;
  coverLayouts?: Record<string, CoverLayoutInfo>;
};
export type BoxLocation = { id: string; type: 'photo' | 'markdown'; x: number; y: number; width: number; height: number };
// The canvas renders live. The panel views lay out sheets for capture at a fixed resolution.
// The layout picker renders one spread in every layout of the template.
export type BookView = 'book' | 'thumbs' | 'layouts' | 'present' | 'canvas' | 'sheet';
export const bookLayout: Record<Exclude<BookView, 'sheet'>, { pad: number; gap: number; columns?: number; columnGap?: number }> = {
  present: { pad: 0, gap: 0 },
  book: { pad: 32, gap: 40 },
  thumbs: { pad: 12, gap: 34 },
  canvas: { pad: 12, gap: 24 },
  layouts: { pad: 6, gap: 26, columns: 4, columnGap: 10 },
};
export type Rect = { x: number; y: number; width: number; height: number };
// Posted by a book frame after layout. Coordinates are relative to the frame document. `columns` is set when the
// book view is laid out as a grid; the frame fits the canvas width and reports the height of all rows.
export type BookGeometry = {
  type: 'geometry'; width: number; height: number; columns?: number; overview?: boolean;
  // The frame width this layout fits. While the window is resized the app keeps the frame at this width and scales it
  // (BookFrame); when it does give the frame a new width, it fits the last geometry to it itself (refitBookGeometry)
  // until the frame reports the layout it made for it.
  fitWidth?: number;
  // `zoom` is the preview's scale of the sheet: its rectangle here divided by its printed size in CSS pixels.
  // `units` is how many of the layout previews' columns a preview spans.
  sheets: (Rect & { spread: string; zoom?: number; units?: number })[];
  // `upright` is false when template CSS rotates or skews the box, so its rectangle is only a bounding box.
  // `custom` marks a photo box the template draws with a render callback; the crop editor then lets its artwork show.
  // `page` is the page a box or element is on when the spread is shown as page layouts (ADR 0009); IDs repeat across pages.
  boxes: (Rect & { spread: string; id: string; page?: PageSide; type: BoxLocation['type'] | 'element'; upright: boolean; rect?: Rect; custom?: boolean })[];
  // Nodes a template marked with `ctx.edit(...)`, and boxes and elements with parameters. `owner` is the box or
  // element the node is, so targets that share a rectangle stay apart; standalone marked nodes have none.
  // `occurrence` counts the earlier nodes on the sheet that edit the same fields, so repeated uses of a field, such
  // as a heading shown twice, are separate targets that edit the same saved value.
  // `page` is the page the node is on, for every target: occurrences are counted per page.
  targets: (Rect & { spread: string; page?: PageSide; edits: string[]; occurrence: number; owner?: { type: 'box' | 'element'; id: string }; upright?: boolean;
    inlineText?: boolean;
    // The photo box whose photo's caption a ctx.Caption node shows (UI-019). Such a target edits no parameter, so
    // `edits` is empty and it is numbered among the other caption nodes of its page; `inlineText` is set too.
    caption?: string;
    // True for text in a vertical writing mode, whose lines run down the rectangle.
    vertical?: boolean;
    textFallback?: { parameter: string; text: string; label: string } })[];
  // Where photo set `set` takes dropped photos (ctx.PhotoSetTarget), on the canvas only; absent without one.
  setTargets?: (Rect & { spread: string; page?: PageSide; set: string })[];
};
// A preflight finding. `spread` is the spread id and `where` its readable location, such as "Pages 6–7 · Photo grid".
// The optional fields give agents a stable `code`, the box/element/source involved, measured values and a repair hint.
export type Issue = {
  message: string; spread?: string; where?: string;
  cover?: true;
  code?: string; box?: string; element?: string; source?: string; parameter?: string;
  // The page of a spread shown as page layouts that the box or element is on.
  page?: PageSide;
  details?: Record<string, string | number>; suggestion?: string;
  // Of a finding about a source (`source` is its ID): its kind, its state and why it cannot be used, without the location
  // or the note a message adds, and, for an original that is elsewhere, where (#308).
  sourceKind?: import('./source-locations').SourceKind; state?: import('./source-locations').SourceState; problem?: string; away?: import('./source-locations').SourceAway;
};
export const issueText = ({ message, where, page }: Issue) => [where, page ? page + ' page' : undefined, message].filter(Boolean).join(' · ');
export type RenderStatus = {
  state: 'ready'; template: TemplateInfo; pages: number;
  units: { side: PrintSide; spread: string; where: string }[];
  errors: Issue[]; warnings: Issue[];
  flow: Record<string, { part: number; parts: number; title?: string }>;
  // Anchors the layouts declare, with the page each resolves to, in page order.
  anchors: { id: string; title?: string; spread: string; page: number; side: 'left' | 'right' | 'page' }[];
  // The names layouts give their sheets (`title`), such as a calendar page's month, by spread ID. A sheet without one
  // goes by its layout's label.
  titles?: Record<string, string>;
  inspection?: import('./inspection').ElementInspection;
  cover?: Exclude<CoverResolution, { status: 'unavailable' }>;
  photoResolution?: import('./photo-resolution').PhotoResolution;
} | {
  state: 'error'; message: string; template?: TemplateInfo;
  // Spreads whose layout threw or rendered no single <Spread> root, with the stack where template code threw.
  layoutFailures?: LayoutFailure[];
  // Declarations that violate the template contract, by path such as `spreads.chapter.parameters.heading.default`.
  declarationIssues?: { path: string; message: string }[];
  // Stack of any other failure, such as template module code that throws when imported.
  stack?: string;
};
export type LayoutFailure = { spread: string; page?: PageSide; message: string; stack?: string };

declare global {
  interface Window {
    /** On the page of a presentation only. */
    imageflow?: PresentationHost;
    imageflowLayoutGeometry?: BookGeometry;
    imageflowSheetMetadata?: SheetMetadata[];
    imageflowTemplate?: TemplateInfo;
    imageflowTemplateReady?: Promise<TemplateInfo>;
    imageflowRenderStatus?: RenderStatus;
    imageflowRenderReady?: Promise<{ status: RenderStatus; preview: Window['imageflowPreview'] }>;
    // Ends the batch that runs, also while it waits for pictures.
    imageflowStopPanelBatch?: () => void;
    imageflowRunPanelBatch?: (search: string, revisionData?: RenderProject, revisionId?: string) => Promise<{ status: RenderStatus; preview: Window['imageflowPreview'] }>;
    imageflowRunBookStatus?: (revisionData: RenderProject, revisionId: string) => Promise<{ status: RenderStatus; sheets?: SheetMetadata[]; superseded?: true }>;
    // Set by the native app's `view=declarations` page once the template has loaded: the template's
    // default format, whichever format the book is in.
    imageflowDefaultFormat?: string;
    /** The Book check's findings of this render, once it has a status (view=check). */
    imageflowCheckReport?: (found?: readonly import('./check-panel').PanelIssue[], cover?: import('./check-report').CoverStatus) => Promise<(import('./check-report').CheckReport & { panel: import('./check-panel').CheckPanelRow[] }) | undefined>;
    imageflowPreparePrint?: () => Promise<import('./print-plan').PrintPlan>;
    // Set by the `view=sheet` frame, which is ready before its `<RenderedImage>` pictures are drawn: whether one still
    // is, and how many failed once all are done. The native app's sheet previews ask it, and by a
    // `sheet-pictures` message its live editor.
    imageflowSheetPictures?: { drawing: () => boolean; settle: () => Promise<number> };
    imageflowNextPictures?: () => Promise<{ pending: number; errors: Issue[] } | null>;
  }
}

/** An operation of src/project-commands.ts. */
export type EditOperation = { op: string } & Record<string, unknown>;
/** A caption typed for the photo of a box, over the caption `before`: the host says what it changes (`saveCaption` of src/page-protocol.ts). */
export type CaptionRequest = { photo: string; caption: string; before: string; spread: string; page?: PageSide; layout: string; box: string;
  /** Typed for the photo itself, as in the caption field: saved whatever the box holds by then. */
  ofPhoto?: boolean };
/** An edit as an editor says it to a caller that asks an app for it: as operations, or as the caption that was typed. */
export type EditOperations = EditOperation[] | { caption: CaptionRequest };
