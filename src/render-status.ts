// What a render page says of the book it drew.
import type { CoverResolution } from './cover';
import type { PrintSide } from './format';
import type { PageSide } from './project';
import type { TemplateInfo } from './template-info';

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
