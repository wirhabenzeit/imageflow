// A book as the page that shows it knows it: what `ProjectSummary` of mac/Sources/BookPages/PageBook.swift writes, or the web viewer makes of a synced one (viewer/books.ts).
import type { ProvidedMetadata } from './asset-facts';
import { renderOrigin } from './origins';
import type { ProjectFiles } from './project';
import type { SourceStatus } from './source-locations';

export type ProjectSummary = ProjectFiles & {
  id: string; folder: string;
  history?: HistoryState; viewKey?: string;
  /** Of a book the native app edits itself: which state of it this is a drawing of (mac/web/sheet/hostEdits.ts). */
  followed?: { revision: string; order: number };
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

// Preview-sized URL for a photo in the editor UI: derived from `summary.photos[id]` so it shares the photo's stable
// rendition-key path across edits (#485).
export function photoPreviewUrl(summary: Pick<ProjectSummary, 'id' | 'photos'>, photoId: string) {
  const thumb = summary.photos[photoId];
  return thumb ? thumb.replace(/\/thumb\/([\w-]+)$/, '/photo/$1') : renderOrigin() + '/render/' + summary.id + '/photo/' + photoId;
}
