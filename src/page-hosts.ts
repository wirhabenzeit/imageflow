// What a page has of the app it is in. A page can call nothing of the app but what its host type has; what goes over the message channel is in page-protocol.ts.
import type { ProjectSummary, Result } from './book-summary';

/** What the page that presents a book has of the app, as `window.imageflow` (mac/web/presentation-bridge.ts), which src/main.tsx alone reads. The web viewer draws the same presentation without it. */
export type PresentationHost = {
  presentationState(): Promise<Result<{ summary: ProjectSummary; start: string }>>;
  /** The book is another one now: whole, for the presentation to show. */
  onProjectChanged(listener: (result: Result<ProjectSummary>) => void): () => void;
  /** A zoom command of the View menu, whose shortcuts reach the app before the page. */
  onCommand(listener: (command: 'zoom-in' | 'zoom-out' | 'zoom-fit') => void): () => void;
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
