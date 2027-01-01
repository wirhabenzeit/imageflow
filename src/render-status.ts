// What a render page says of the book it drew.
import type { Rect, SheetMetadata } from './book-geometry';
import type { CoverResolution } from './cover';
import type { PrintSide } from './format';
import type { PageSide, RenderProject } from './project';
import type { TemplateInfo } from './template-info';
// Declares `window.imageflowPreview`.
import type {} from './preview';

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
    imageflowLayoutGeometry?: { width: number; height: number; sheets: (Rect & { spread: string })[] };
    imageflowSheetMetadata?: SheetMetadata[];
    imageflowTemplate?: TemplateInfo;
    imageflowRenderStatus?: RenderStatus;
    imageflowRenderReady?: Promise<{ status: RenderStatus; preview: Window['imageflowPreview'] }>;
    // Ends the batch that runs, also while it waits for pictures.
    imageflowStopPanelBatch?: () => void;
    imageflowRunPanelBatch?: (search: string, revisionData?: RenderProject, revisionId?: string) => Promise<{ status: RenderStatus; preview: Window['imageflowPreview'] }>;
    // Set by the native app's `view=declarations` page once the template has loaded: the template's
    // default format, whichever format the book is in.
    imageflowDefaultFormat?: string;
    imageflowPreparePrint?: () => Promise<import('./print-plan').PrintPlan>;
    // Set by the `view=sheet` frame, which is ready before its `<RenderedImage>` pictures are drawn: whether one still
    // is, and how many failed once all are done. The native app's sheet previews ask it, and by a
    // `sheet-pictures` message its live editor.
    imageflowSheetPictures?: { drawing: () => boolean; settle: () => Promise<number> };
  }
}
